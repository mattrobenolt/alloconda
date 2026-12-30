const std = @import("std");
const fmt = std.fmt;
const mem = std.mem;

const build_options = @import("alloconda_build_options");

const errors = @import("errors.zig");
const PyError = errors.PyError;
const raise = errors.raise;
const ffi = @import("ffi.zig");
const c = ffi.c;
const cstr = ffi.cstr;
const default_dict_offset: c.Py_ssize_t = ffi.default_dict_offset;
const limited_api = ffi.limited_api;
const managedDictGcEnabled = ffi.managedDictGcEnabled;
const PyBool = ffi.PyBool;
const PyDict = ffi.PyDict;
const PyErr = ffi.PyErr;
const PyGc = ffi.PyGc;
const PyImport = ffi.PyImport;
const PyList = ffi.PyList;
const PyLong = ffi.PyLong;
const PyManagedDict = ffi.PyManagedDict;
const PyModule = ffi.PyModule;
const PyObject = ffi.PyObject;
const PyTuple = ffi.PyTuple;
const PyType = ffi.PyType;
const PyUnicode = ffi.PyUnicode;
const VisitArg = ffi.VisitArg;
const VisitProc = ffi.VisitProc;
const method_mod = @import("method.zig");
const boolBinarySlotFromSpec = method_mod.boolBinarySlotFromSpec;
const buildMethodDefs = method_mod.buildMethodDefs;
const callSlotFromSpec = method_mod.callSlotFromSpec;
const delSlotFromSpec = method_mod.delSlotFromSpec;
const descrGetSlotFromSpec = method_mod.descrGetSlotFromSpec;
const descrSetSlotFromSpecs = method_mod.descrSetSlotFromSpecs;
const getAttrSlotFromSpecs = method_mod.getAttrSlotFromSpecs;
const hashSlotFromSpec = method_mod.hashSlotFromSpec;
const initSlotFromSpec = method_mod.initSlotFromSpec;
const mappingSlotsFromSpecs = method_mod.mappingSlotsFromSpecs;
const newSlotFromSpec = method_mod.newSlotFromSpec;
const numberSlotsFromSpecs = method_mod.numberSlotsFromSpecs;
const richCompareSlotFromSpecs = method_mod.richCompareSlotFromSpecs;
const seqAssItemSlotFromSpecs = method_mod.seqAssItemSlotFromSpecs;
const seqItemSlotFromSpec = method_mod.seqItemSlotFromSpec;
const seqRepeatSlotFromSpec = method_mod.seqRepeatSlotFromSpec;
const setAttrSlotFromSpecs = method_mod.setAttrSlotFromSpecs;
const unarySlotFromSpec = method_mod.unarySlotFromSpec;
const stubgen = @import("stubgen.zig");
const py_types = @import("types.zig");
const ExceptionDef = py_types.ExceptionDef;
const Object = py_types.Object;
const OwnedObject = py_types.OwnedObject;
const toPy = py_types.toPy;
const Visitor = py_types.Visitor;

/// `PyObject_CallFinalizerFromDealloc` joined the stable ABI in Python 3.15
/// (`Py_LIMITED_API >= 0x030F0000`). The `Py_tp_finalize` slot itself is a
/// stable slot on every supported version, but limited-API builds before 3.15
/// cannot invoke CPython's finalizer protocol for a custom `tp_dealloc`.
const has_stable_call_finalizer = !limited_api or
    (ffi.limitedApiAtLeast(0x030f0000) and @hasDecl(c, "PyObject_CallFinalizerFromDealloc"));

/// Limited-API targets before 3.15 must call the `__del__` wrapper manually
/// during dealloc and track completion with a trailing per-instance byte.
const uses_manual_finalizer = limited_api and !has_stable_call_finalizer;

/// Supported signatures for payload/module-state `traverse` hooks.
const TraverseHookKind = enum {
    /// `fn (*State, py.VisitProc, py.VisitArg) c_int`
    raw,
    /// `fn (*State, py.Visitor) bool` (`true` continues traversal)
    visitor_bool,
    /// `fn (*State, py.Visitor) py.VisitError!void` (or another `!void`)
    visitor_error,
};

fn isVisitorErrorTraverseHook(comptime State: type, comptime Actual: type) bool {
    const info = @typeInfo(Actual);
    if (info != .@"fn") return false;
    const fn_info = info.@"fn";
    if (fn_info.param_types.len != 2) return false;
    if (fn_info.param_types[0] != *State) return false;
    if (fn_info.param_types[1] != Visitor) return false;
    const ret = fn_info.return_type orelse return false;
    return switch (@typeInfo(ret)) {
        .error_union => |eu| eu.payload == void,
        else => false,
    };
}

fn validateTraverseHook(comptime State: type, comptime owner_kind: []const u8) TraverseHookKind {
    const Actual = @TypeOf(@field(State, "traverse"));
    if (Actual == fn (*State, VisitProc, VisitArg) c_int) return .raw;
    if (Actual == fn (*State, Visitor) bool) return .visitor_bool;
    if (comptime isVisitorErrorTraverseHook(State, Actual)) return .visitor_error;
    @compileError(fmt.comptimePrint(
        "{s} type {s} has invalid 'traverse' hook: expected " ++
            "`fn (*{s}, py.VisitProc, py.VisitArg) c_int`, " ++
            "`fn (*{s}, py.Visitor) bool`, or `fn (*{s}, py.Visitor) py.VisitError!void`, found `{s}`",
        .{
            owner_kind,
            @typeName(State),
            @typeName(State),
            @typeName(State),
            @typeName(State),
            @typeName(Actual),
        },
    ));
}

fn callTraverseHook(
    comptime State: type,
    comptime kind: TraverseHookKind,
    state_ptr: *State,
    visit: VisitProc,
    arg: VisitArg,
) c_int {
    return switch (kind) {
        .raw => state_ptr.traverse(visit, arg),
        .visitor_bool => if (state_ptr.traverse(.{ .visit_fn = visit, .arg = arg })) 0 else 1,
        .visitor_error => blk: {
            state_ptr.traverse(.{ .visit_fn = visit, .arg = arg }) catch break :blk 1;
            break :blk 0;
        },
    };
}

// ============================================================================
// Type storage for __dict__ support
// ============================================================================

// Manual definition of PyMemberDef since cimport marks it as opaque.
// This matches the C struct in structmember.h.
const PyMemberDef = extern struct {
    name: ?[*:0]const u8,
    type: c_int,
    offset: c.Py_ssize_t,
    flags: c_int,
    doc: ?[*:0]const u8,
};

// PyMemberDef for __dict__ on Python 3.11 (where MANAGED_DICT isn't available).
// T_OBJECT_EX = 16, READONLY would be 1 but we want read-write so flags = 0.
const t_object_ex: c_int = 16;
const t_py_ssizet: c_int = 19;
const member_readonly: c_int = 1;

// ABI3 builds cannot write tp_dictoffset directly, so PyType_FromSpec reads this
// synthetic member entry (removed from the public type dict) and applies the
// classic inline-dict offset. This works on CPython 3.11 through 3.15 without
// relying on the non-stable managed-dict flag.
const abi3_dictoffset_def: [2]PyMemberDef = .{
    .{
        .name = "__dictoffset__",
        .type = t_py_ssizet,
        .offset = default_dict_offset,
        .flags = member_readonly,
        .doc = null,
    },
    .{ .name = null, .type = 0, .offset = 0, .flags = 0, .doc = null },
};
const dict_member_def: [2]PyMemberDef = .{
    .{
        .name = "__dict__",
        .type = t_object_ex,
        .offset = default_dict_offset,
        .flags = 0,
        .doc = null,
    },
    .{ .name = null, .type = 0, .offset = 0, .flags = 0, .doc = null },
};

// ============================================================================
// Module definition
// ============================================================================

comptime {
    if (!ffi.has_module_def_init or !ffi.has_module_get_state or !ffi.has_module_exec_slot) {
        @compileError("alloconda requires Python headers with PEP 489 multi-phase module support");
    }
}

/// PEP 489 execution slot shared by every alloconda module.
fn moduleExec(module_obj_raw: ?*c.PyObject) callconv(.c) c_int {
    const module_obj = module_obj_raw orelse {
        errors.setError(.RuntimeError, "module exec received a null module object");
        return -1;
    };
    const storage = entryStorageForModule(module_obj) orelse {
        errors.setError(.RuntimeError, "module definition is not managed by alloconda");
        return -1;
    };
    storage.module.exec(module_obj) catch |err| {
        errors.setPythonError(err);
        return -1;
    };
    return 0;
}

fn moduleSlotCount() usize {
    return if (ffi.has_multiple_interpreters_slot) 3 else 2;
}

fn multipleInterpretersSlotValue() ?*anyopaque {
    return @ptrCast(c.Py_MOD_PER_INTERPRETER_GIL_SUPPORTED);
}

/// PEP 489 slots shared by every alloconda module.
///
/// Python 3.12+ and ABI3 builds targeting >= 3.12 expose
/// `Py_mod_multiple_interpreters`; alloconda reports
/// `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED`. After moving all Python object
/// caches and class/exception type registries into `PyInterpreterState_GetDict`,
/// alloconda's runtime has no mutable process-global state: comptime module
/// definitions, method/type slots, and metadata are read-only, each
/// interpreter creates independent heap types, and teardown of the
/// per-interpreter dictionary releases cached references. Subinterpreters with
/// their own GIL can therefore import alloconda modules (Python 3.12+'s
/// default `_interpreters`/`_xxsubinterpreters` configuration uses an own
/// GIL). Native Python 3.11 headers and ABI3 builds with a minimum below 3.12
/// lack the slot constants and omit the slot; see docs/zig-api.md for the
/// resulting behavior.
fn moduleSlots() [moduleSlotCount()]c.PyModuleDef_Slot {
    if (comptime ffi.has_multiple_interpreters_slot) {
        return .{
            .{ .slot = c.Py_mod_exec, .value = @ptrCast(@constCast(&moduleExec)) },
            .{
                .slot = c.Py_mod_multiple_interpreters,
                .value = multipleInterpretersSlotValue(),
            },
            .{ .slot = 0, .value = null },
        };
    }
    return .{
        .{ .slot = c.Py_mod_exec, .value = @ptrCast(@constCast(&moduleExec)) },
        .{ .slot = 0, .value = null },
    };
}

const module_slots = moduleSlots();

/// Mutable storage for a module definition passed to `PyModuleDef_Init`.
///
/// `def` must remain the first field so `PyModule_GetDef` results can recover
/// the owning `Module` with `@fieldParentPtr`.
pub const EntryStorage = struct {
    def: c.PyModuleDef,
    module: Module,
};

fn entryStorageForModule(module_obj: *c.PyObject) ?*EntryStorage {
    const def = PyModule.getDef(module_obj) orelse return null;
    return @alignCast(@fieldParentPtr("def", def));
}

/// Python extension module definition and constructor helpers.
pub const Module = struct {
    name: []const u8,
    doc: []const u8,
    inner: c.PyModuleDef,
    types: ?[]const PyClass = null,
    attrs: ?[]const Attribute = null,
    exceptions: ?[]const PyException = null,
    submodules: ?[]const NestedModule = null,
    lazy: bool = false,
    state_init: ?*const fn (*c.PyObject) PyError!void = null,
    // Comptime metadata used to render Python type stubs via `stub`.
    stub_methods: []const stubgen.Method = &.{},
    stub_attrs: []const stubgen.Attribute = &.{},
    stub_types: []const stubgen.Class = &.{},
    stub_exceptions: []const stubgen.ExceptionInfo = &.{},
    stub_submodules: []const stubgen.Submodule = &.{},

    /// Create a multi-phase module definition with name and docstring.
    pub fn init(comptime name: []const u8, comptime doc: []const u8) Module {
        return .{
            .name = name,
            .doc = doc,
            .inner = .{
                .m_base = ffi.py_module_def_head_init,
                .m_name = cstr(name),
                .m_doc = cstr(doc),
                .m_size = 0,
                .m_methods = null,
                .m_slots = @ptrCast(@constCast(&module_slots)),
                .m_traverse = null,
                .m_clear = null,
                .m_free = null,
            },
            .types = null,
            .exceptions = null,
            .submodules = null,
        };
    }

    /// Attach a static method table.
    pub fn withMethods(self: Module, comptime methods: [*c]const c.PyMethodDef) Module {
        var next = self;
        next.inner.m_methods = @constCast(methods);
        return next;
    }

    /// Build and attach methods from a struct literal.
    pub fn with(self: Module, comptime methods: anytype) Module {
        const defs = comptime moduleMethodDefs(methods);
        const stub_methods = comptime stubgen.buildMethods(methods);
        var next = self.withMethods(&defs);
        next.stub_methods = stub_methods;
        return next;
    }

    /// Attach module-level attributes to be registered when the module is created.
    pub fn withAttrs(self: Module, comptime attrs: anytype) Module {
        const defs = comptime buildAttributeDefs(attrs);
        const stub_attrs = comptime stubgen.buildAttrs(attrs);
        var next: Module = self;
        next.attrs = &defs;
        next.stub_attrs = stub_attrs;
        return next;
    }

    /// Attach classes to be registered when the module is created.
    pub fn withTypes(comptime self: Module, comptime types: anytype) Module {
        const defs = comptime buildClassDefs(self.name, types);
        const stub_types = comptime buildClassStubs(types);
        var next = self;
        next.types = &defs;
        next.stub_types = &stub_types;
        return next;
    }

    /// Attach custom exceptions to be registered when the module is created.
    pub fn withExceptions(comptime self: Module, comptime exceptions: anytype) Module {
        const defs = comptime buildExceptionDefs(exceptions);
        const stub_exceptions = comptime stubgen.buildExceptions(exceptions);
        var next = self;
        next.exceptions = &defs;
        next.stub_exceptions = stub_exceptions;
        return next;
    }

    /// Attach nested modules created with `py.submodule`.
    pub fn withSubmodules(comptime self: Module, comptime submodules: anytype) Module {
        const raw = comptime buildRawSubmoduleDefs(submodules);
        const defs = comptime buildSubmoduleDefs(self.name, &raw);
        const stub_defs = comptime buildSubmoduleStubInfos("", &raw);
        var next = self;
        next.submodules = &defs;
        next.stub_submodules = stub_defs;
        return next;
    }

    /// Opt into per-module state allocated and zeroed by CPython (`m_size`).
    ///
    /// `State` may define optional public hooks:
    /// - `init(self: *State, module_obj: *c.PyObject) PyError!void` (or a
    ///   borrowed `module_obj: py.Object`) runs during the exec slot before
    ///   attributes, exceptions, types, and submodules are populated.
    /// - `traverse` and `clear(self: *State) void` must be provided together
    ///   and enable module GC traversal/clearing for owned Python references.
    ///   Supported `traverse` forms are `fn (*State, py.Visitor) bool`,
    ///   `fn (*State, py.Visitor) py.VisitError!void`, and the raw
    ///   `fn (*State, py.VisitProc, py.VisitArg) c_int`.
    /// - `deinit(self: *State) void` runs during module deallocation.
    pub fn withState(self: Module, comptime State: type) Module {
        if (comptime @sizeOf(State) == 0) {
            @compileError(fmt.comptimePrint(
                "module state type {s} must have non-zero size",
                .{@typeName(State)},
            ));
        }
        if (comptime @alignOf(State) > @alignOf(std.c.max_align_t)) {
            @compileError(fmt.comptimePrint(
                "module state type {s} alignment exceeds max_align_t",
                .{@typeName(State)},
            ));
        }

        const hooks = comptime stateHooks(State);
        var next = self;
        next.inner.m_size = @intCast(@sizeOf(State));
        next.state_init = if (hooks.init) &StateRuntime(State).init else null;
        next.inner.m_traverse = if (hooks.traverse) &StateRuntime(State).traverse else null;
        next.inner.m_clear = if (hooks.clear) &StateRuntime(State).clear else null;
        next.inner.m_free = if (hooks.deinit or hooks.clear) &StateRuntime(State).free else null;
        return next;
    }

    /// Return a mutable storage value to initialize with `PyModuleDef_Init`.
    pub fn initEntryStorage(self: Module) EntryStorage {
        return .{ .def = self.inner, .module = self };
    }

    /// Initialize the static module definition for `PyInit_<name>`.
    pub fn entry(storage: *EntryStorage) PyError!*c.PyObject {
        return PyModule.defInit(&storage.def);
    }

    /// Return a typed pointer to a module's per-module state.
    pub fn state(comptime State: type, module_obj: *c.PyObject) PyError!*State {
        return moduleState(State, module_obj);
    }

    /// Render a Python type stub (`.pyi`) for this module.
    ///
    /// The caller owns the returned buffer. Build helpers use this from a
    /// host-side artifact so stub generation never loads the extension.
    pub fn stub(
        self: *const Module,
        allocator: mem.Allocator,
    ) mem.Allocator.Error![]u8 {
        return stubgen.render(.{
            .doc = self.doc,
            .methods = self.stub_methods,
            .attrs = self.stub_attrs,
            .classes = self.stub_types,
            .exceptions = self.stub_exceptions,
            .submodules = self.stub_submodules,
        }, allocator);
    }

    /// Execute module initialization for the PEP 489 exec slot.
    fn exec(self: *const Module, module_obj: *c.PyObject) PyError!void {
        if (self.state_init) |state_init| try state_init(module_obj);
        const runtime_name = moduleRuntimeName(module_obj, self.name);
        var generation: u64 = 0;
        if (self.submodules) |submodule_list| {
            if (submodule_list.len > 0) {
                generation = try nextSubmoduleGeneration();
                try ensureSubmoduleRuntime();
                try ensureRootModulePath(module_obj);
                try purgeSubmoduleEntries(runtime_name, submodule_list);
                try registerSubmoduleDefinitions(runtime_name, submodule_list, generation);
            }
        }
        try self.populateModule(module_obj, runtime_name, generation);
    }

    fn populateModule(
        self: *const Module,
        module_obj: *c.PyObject,
        runtime_name: []const u8,
        generation: u64,
    ) PyError!void {
        if (self.attrs) |attr_list| {
            for (attr_list) |attr| {
                const value = try attr.make();
                defer PyObject.decRef(value);
                try PyModule.addObjectRef(module_obj, attr.name, value);
            }
        }

        if (self.exceptions) |exception_list| {
            for (exception_list) |exception_def| {
                try exception_def.addToModule(module_obj, runtime_name);
            }
        }

        if (self.types) |type_list| {
            for (type_list) |class_def| {
                try class_def.addToModule(module_obj, runtime_name);
            }
        }

        if (self.submodules) |submodule_list| {
            for (submodule_list) |*nested| {
                try createSubmodule(module_obj, runtime_name, nested, generation);
            }
        }
    }
};

/// Builder for a nested module attached with `Module.withSubmodules`.
pub const Submodule = struct {
    doc: [:0]const u8,
    methods: [*c]const c.PyMethodDef = null,
    types: ?[]const PyClass = null,
    attrs: ?[]const Attribute = null,
    exceptions: ?[]const PyException = null,
    submodules: ?[]const RawSubmodule = null,
    is_lazy: bool = false,
    // Comptime stub metadata mirroring the runtime definitions above.
    stub_methods: []const stubgen.Method = &.{},
    stub_attrs: []const stubgen.Attribute = &.{},
    stub_types: []const stubgen.Class = &.{},
    stub_exceptions: []const stubgen.ExceptionInfo = &.{},

    /// Create a submodule definition with docstring and methods.
    pub fn init(comptime doc: [:0]const u8, comptime methods: anytype) Submodule {
        const base: Submodule = .{ .doc = doc };
        return base.with(methods);
    }

    /// Attach a static method table.
    pub fn withMethods(self: Submodule, comptime methods: [*c]const c.PyMethodDef) Submodule {
        var next = self;
        next.methods = methods;
        return next;
    }

    /// Build and attach methods from a struct literal.
    pub fn with(self: Submodule, comptime methods: anytype) Submodule {
        const defs = comptime moduleMethodDefs(methods);
        const stub_methods = comptime stubgen.buildMethods(methods);
        var next = self.withMethods(&defs);
        next.stub_methods = stub_methods;
        return next;
    }

    /// Attach module-level attributes to be registered when the module is created.
    pub fn withAttrs(self: Submodule, comptime attrs: anytype) Submodule {
        const defs = comptime buildAttributeDefs(attrs);
        const stub_attrs = comptime stubgen.buildAttrs(attrs);
        var next = self;
        next.attrs = &defs;
        next.stub_attrs = stub_attrs;
        return next;
    }

    /// Attach classes to be registered when the module is created.
    pub fn withTypes(self: Submodule, comptime types: anytype) Submodule {
        const defs = comptime buildRawClassDefs(types);
        const stub_types = comptime buildClassStubs(types);
        var next = self;
        next.types = &defs;
        next.stub_types = &stub_types;
        return next;
    }

    /// Attach custom exceptions to be registered when the module is created.
    pub fn withExceptions(self: Submodule, comptime exceptions: anytype) Submodule {
        const defs = comptime buildExceptionDefs(exceptions);
        const stub_exceptions = comptime stubgen.buildExceptions(exceptions);
        var next = self;
        next.exceptions = &defs;
        next.stub_exceptions = stub_exceptions;
        return next;
    }

    /// Attach nested modules created with `py.submodule`.
    pub fn withSubmodules(comptime self: Submodule, comptime submodules: anytype) Submodule {
        const defs = comptime buildRawSubmoduleDefs(submodules);
        var next = self;
        next.submodules = &defs;
        return next;
    }

    /// Defer populating this child module until first attribute access or import.
    ///
    /// The module object, metadata, import spec, and loader are still created
    /// eagerly. Methods, attributes, classes, exceptions, and descendant
    /// submodules are populated on demand through PEP 562 module `__getattr__`.
    pub fn lazy(self: Submodule) Submodule {
        var next = self;
        next.is_lazy = true;
        return next;
    }
};

/// Return a typed pointer to a module's per-module state.
///
/// Raises TypeError when `module_obj` is not a module, has no alloconda
/// state, or its state size does not match `@sizeOf(State)`.
pub fn moduleState(comptime State: type, module_obj: *c.PyObject) PyError!*State {
    return ffi.moduleState(State, module_obj);
}

const StateHooks = struct {
    init: bool = false,
    deinit: bool = false,
    clear: bool = false,
    traverse: bool = false,
    traverse_kind: TraverseHookKind = .raw,
};

fn validateStateHook(
    comptime State: type,
    comptime Expected: type,
    comptime name: []const u8,
    comptime expected_text: []const u8,
) void {
    const Actual = @TypeOf(@field(State, name));
    if (Actual != Expected) {
        @compileError(fmt.comptimePrint(
            "module state type {s} has invalid '{s}' hook: expected `{s}`, found `{s}`",
            .{ @typeName(State), name, expected_text, @typeName(Actual) },
        ));
    }
}

fn validateStateInit(comptime State: type) void {
    const Actual = @TypeOf(@field(State, "init"));
    const ExpectedRaw = fn (*State, *c.PyObject) PyError!void;
    const ExpectedObject = fn (*State, Object) PyError!void;
    if (Actual != ExpectedRaw and Actual != ExpectedObject) {
        @compileError(fmt.comptimePrint(
            "module state type {s} has invalid 'init' hook: expected " ++
                "`fn (*{s}, *py.c.PyObject) py.PyError!void` or " ++
                "`fn (*{s}, py.Object) py.PyError!void`, found `{s}`",
            .{ @typeName(State), @typeName(State), @typeName(State), @typeName(Actual) },
        ));
    }
}

fn stateHooks(comptime State: type) StateHooks {
    switch (@typeInfo(State)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => {},
        else => return .{},
    }

    var hooks: StateHooks = .{};
    if (@hasDecl(State, "init")) {
        validateStateInit(State);
        hooks.init = true;
    }
    if (@hasDecl(State, "deinit")) {
        validateStateHook(
            State,
            fn (*State) void,
            "deinit",
            fmt.comptimePrint("fn (*{s}) void", .{@typeName(State)}),
        );
        hooks.deinit = true;
    }

    const has_traverse = @hasDecl(State, "traverse");
    const has_clear = @hasDecl(State, "clear");
    if (has_traverse and !has_clear) {
        @compileError(fmt.comptimePrint(
            "module state type {s} defines traverse without clear; define both together",
            .{@typeName(State)},
        ));
    }
    if (has_clear and !has_traverse) {
        @compileError(fmt.comptimePrint(
            "module state type {s} defines clear without traverse; define both together",
            .{@typeName(State)},
        ));
    }
    if (has_traverse and has_clear) {
        hooks.traverse_kind = validateTraverseHook(State, "module state");
        validateStateHook(
            State,
            fn (*State) void,
            "clear",
            fmt.comptimePrint("fn (*{s}) void", .{@typeName(State)}),
        );
        hooks.traverse = true;
        hooks.clear = true;
    }
    return hooks;
}

fn StateRuntime(comptime State: type) type {
    const hooks = comptime stateHooks(State);
    return struct {
        fn getState(module_obj: *c.PyObject) PyError!*State {
            return moduleState(State, module_obj);
        }

        fn init(module_obj: *c.PyObject) PyError!void {
            if (comptime hooks.init) {
                const state_ptr = try getState(module_obj);
                if (comptime @TypeOf(State.init) == fn (*State, *c.PyObject) PyError!void) {
                    try state_ptr.init(module_obj);
                } else {
                    try state_ptr.init(Object.borrowed(module_obj));
                }
            }
        }

        fn traverse(
            module_obj: [*c]c.PyObject,
            visit: VisitProc,
            arg: VisitArg,
        ) callconv(.c) c_int {
            if (comptime !hooks.traverse) return 0;
            if (module_obj == null) return 0;
            const state_ptr = getState(@ptrCast(module_obj)) catch {
                PyErr.clear();
                return 0;
            };
            return callTraverseHook(State, hooks.traverse_kind, state_ptr, visit, arg);
        }

        fn clear(module_obj: [*c]c.PyObject) callconv(.c) c_int {
            if (comptime !hooks.clear) return 0;
            if (module_obj == null) return 0;
            const state_ptr = getState(@ptrCast(module_obj)) catch {
                PyErr.clear();
                return 0;
            };
            state_ptr.clear();
            return 0;
        }

        fn free(module_raw: ?*anyopaque) callconv(.c) void {
            const raw = module_raw orelse return;
            const module_obj: *c.PyObject = @ptrCast(@alignCast(raw));
            const state_ptr = getState(module_obj) catch {
                PyErr.clear();
                return;
            };
            // CPython can call m_free after m_clear (normal GC clearing) or
            // directly on failed exec / deallocation without m_clear. Run
            // clear first so owned references are released in both cases and
            // states that only provide GC hooks still clean up; hooks must be
            // idempotent and deinit must be safe after clear.
            if (comptime hooks.clear) state_ptr.clear();
            if (comptime hooks.deinit) state_ptr.deinit();
        }
    };
}

/// Runtime module name as imported, with the build-time name as fallback.
fn moduleRuntimeName(module_obj: *c.PyObject, fallback: []const u8) []const u8 {
    return PyModule.getName(module_obj) catch {
        PyErr.clear();
        return fallback;
    };
}

fn moduleName() []const u8 {
    if (!@hasDecl(build_options, "module_name")) {
        @compileError("Module name not set. Set .name in addPythonLibrary.");
    }
    const name = build_options.module_name;
    if (name.len == 0) {
        @compileError("Module name cannot be empty. Set .name in addPythonLibrary.");
    }
    return name;
}

/// Convenience submodule builder. The field name in `withSubmodules`
/// determines the child module's Python attribute and dotted name.
pub fn submodule(
    comptime doc: [:0]const u8,
    comptime methods: anytype,
) Submodule {
    return .init(doc, methods);
}

fn moduleMethodDefs(comptime methods: anytype) [method_mod.methodCount(methods) + 1]c.PyMethodDef {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    inline for (info.@"struct".field_names) |field_name| {
        if (method_mod.isSlotOnlyField(field_name)) {
            @compileError(fmt.comptimePrint(
                "slot-only method field '{s}' is only valid on a py.Class or py.BaseClass",
                .{field_name},
            ));
        }
        if (method_mod.isPropertySpec(@field(methods, field_name))) {
            @compileError(fmt.comptimePrint(
                "py.property '{s}' cannot be used in module methods; " ++
                    "define properties on a py.Class or py.BaseClass",
                .{field_name},
            ));
        }
    }
    return buildMethodDefs(methods, ffi.default_class_layout);
}

fn submoduleRuntimeName(
    parent_name: []const u8,
    attr_name: [:0]const u8,
) PyError![:0]u8 {
    return ffi.allocator.printSentinel(
        "{s}.{s}",
        .{ parent_name, attr_name[0..attr_name.len] },
        0,
    );
}

const submodule_capsule_name = cstr("alloconda.submodule_definition");
const submodule_state_capsule_name = cstr("alloconda.submodule_state");
const submodule_state_attr_name = "__alloconda_submodule_state__";

const PopulationState = struct {
    const unpopulated: u8 = 0;
    const populating: u8 = 1;
    const populated: u8 = 2;
};

const SubmoduleRuntimeState = extern struct {
    state: u8,
    generation: u64,
};

const SubmoduleLoaderObject = extern struct {
    head: c.PyObject,
    module_def: *const Module,
    generation: u64,
};

const SubmoduleCreated = struct {
    module: *c.PyObject,
    loader: *c.PyObject,
};

const ExistingSubmodule = struct {
    module: *c.PyObject,
    loader: *SubmoduleLoaderObject,
    generation: u64,
};

const RegisteredSubmodule = struct {
    module_def: *const Module,
    generation: u64,
};

// Submodule runtime state is per-interpreter: definition registries, generation
// counters, spec/loader/finder types, and the meta-path finder instance are
// cached in the current interpreter's `PyInterpreterState_GetDict` dictionary.
// CPython owns those references and releases them when the interpreter is torn
// down, so no Python object is shared between interpreters. Keys are
// namespaced with the runtime address of a non-exported function so separately
// compiled alloconda extensions sharing an interpreter do not collide.

fn submoduleStateKeyAnchor() callconv(.c) void {}

fn submoduleStateKey(buf: []u8, comptime suffix: []const u8) [:0]const u8 {
    return mem.printSentinel(
        buf,
        "__alloconda__.{x}.submodule.{s}",
        .{ @intFromPtr(&submoduleStateKeyAnchor), suffix },
        0,
    ) catch unreachable;
}

fn submoduleInterpreterDict() ?*c.PyObject {
    const interp = ffi.PyInterpreterState.get() orelse return null;
    return ffi.PyInterpreterState.getDict(interp);
}

fn submoduleInterpreterDictOrRaise() PyError!*c.PyObject {
    return submoduleInterpreterDict() orelse
        return raise(.RuntimeError, "current interpreter does not expose a per-interpreter dictionary");
}

/// Borrowed cached object for `suffix` in the current interpreter, or null.
fn getCachedSubmoduleObject(comptime suffix: []const u8) ?*c.PyObject {
    const dict = submoduleInterpreterDict() orelse return null;
    var buf: [128]u8 = undefined;
    const key = submoduleStateKey(&buf, suffix);
    return PyDict.getItemString(dict, key);
}

/// Store `value` in the current interpreter's dictionary under `suffix`; the
/// interpreter dictionary takes its own reference and releases it at teardown.
fn setCachedSubmoduleObject(comptime suffix: []const u8, value: *c.PyObject) PyError!void {
    const dict = try submoduleInterpreterDictOrRaise();
    var buf: [128]u8 = undefined;
    const key = submoduleStateKey(&buf, suffix);
    try PyDict.setItemString(dict, key, value);
}

fn nextSubmoduleGeneration() PyError!u64 {
    const dict = try submoduleInterpreterDictOrRaise();
    var buf: [128]u8 = undefined;
    const key = submoduleStateKey(&buf, "generation");
    var current: u64 = 0;
    if (PyDict.getItemString(dict, key)) |raw| {
        current = try PyLong.asUnsignedLongLong(raw);
    }
    var next = current +% 1;
    if (next == 0) next = 1;
    const next_obj = try PyLong.fromUnsignedLongLong(next);
    defer PyObject.decRef(next_obj);
    try PyDict.setItemString(dict, key, next_obj);
    return next;
}

fn childModuleHasSubmodules(module_def: *const Module) bool {
    const submodules = module_def.submodules orelse return false;
    return submodules.len > 0;
}

fn parentNameFromChildName(name: []const u8) []const u8 {
    if (mem.findScalarLast(u8, name, '.')) |idx| return name[0..idx];
    return "";
}

fn nameSentinel(name: []const u8) PyError![:0]u8 {
    return ffi.allocator.printSentinel("{s}", .{name}, 0) catch return error.OutOfMemory;
}

fn memberNameSlice(name: []const u8) []const u8 {
    if (name.len > 0 and name[name.len - 1] == 0) return name[0 .. name.len - 1];
    return name;
}

fn getAttrOptional(obj: *c.PyObject, name: [:0]const u8) PyError!?*c.PyObject {
    return PyObject.getAttrString(obj, name) catch |err| {
        if (err == error.PythonError and PyErr.exceptionMatches(.AttributeError)) {
            PyErr.clear();
            return null;
        }
        return err;
    };
}

fn sortAndDedupe(names: [][]const u8) usize {
    if (names.len == 0) return 0;
    var i: usize = 1;
    while (i < names.len) : (i += 1) {
        const key = names[i];
        var j = i;
        while (j > 0 and mem.lessThan(u8, key, names[j - 1])) : (j -= 1) {
            names[j] = names[j - 1];
        }
        names[j] = key;
    }
    var write: usize = 0;
    for (names) |name| {
        if (write == 0 or !mem.eql(u8, names[write - 1], name)) {
            names[write] = name;
            write += 1;
        }
    }
    return write;
}

fn collectModuleMemberNames(
    allocator: mem.Allocator,
    module_def: *const Module,
    out: *std.ArrayList([]const u8),
) PyError!void {
    if (module_def.attrs) |attrs| {
        for (attrs) |attr| {
            out.append(allocator, memberNameSlice(attr.name)) catch return error.OutOfMemory;
        }
    }
    if (module_def.exceptions) |exceptions| {
        for (exceptions) |exception| {
            out.append(allocator, memberNameSlice(exception.attr_name)) catch return error.OutOfMemory;
        }
    }
    if (module_def.types) |types| {
        for (types) |typ| {
            out.append(allocator, memberNameSlice(typ.attr_name)) catch return error.OutOfMemory;
        }
    }
    const methods_ptr = module_def.inner.m_methods;
    if (methods_ptr != null) {
        var i: usize = 0;
        while (methods_ptr[i].ml_name != null) : (i += 1) {
            const raw_name = methods_ptr[i].ml_name;
            if (raw_name == null) break;
            out.append(allocator, mem.span(raw_name)) catch return error.OutOfMemory;
        }
    }
    if (module_def.submodules) |submodules| {
        for (submodules) |nested| {
            out.append(allocator, memberNameSlice(nested.attr_name)) catch return error.OutOfMemory;
        }
    }
}

fn moduleDefHasMember(module_def: *const Module, name: []const u8) bool {
    if (module_def.attrs) |attrs| {
        for (attrs) |attr| {
            if (mem.eql(u8, memberNameSlice(attr.name), name)) return true;
        }
    }
    if (module_def.exceptions) |exceptions| {
        for (exceptions) |exception| {
            if (mem.eql(u8, memberNameSlice(exception.attr_name), name)) return true;
        }
    }
    if (module_def.types) |types| {
        for (types) |typ| {
            if (mem.eql(u8, memberNameSlice(typ.attr_name), name)) return true;
        }
    }
    const methods_ptr = module_def.inner.m_methods;
    if (methods_ptr != null) {
        var i: usize = 0;
        while (methods_ptr[i].ml_name != null) : (i += 1) {
            const raw_name = methods_ptr[i].ml_name;
            if (raw_name == null) break;
            if (mem.eql(u8, mem.span(raw_name), name)) return true;
        }
    }
    if (module_def.submodules) |submodules| {
        for (submodules) |nested| {
            if (mem.eql(u8, memberNameSlice(nested.attr_name), name)) return true;
        }
    }
    return false;
}

fn buildNameList(names: [][]const u8, count: usize) PyError!*c.PyObject {
    const list = try PyList.new(count);
    errdefer PyObject.decRef(list);
    for (names[0..count], 0..) |name, index| {
        const item = try PyUnicode.fromSlice(name);
        try PyList.setItem(list, index, item);
    }
    return list;
}

fn setSubmoduleAll(module_obj: *c.PyObject, module_def: *const Module) PyError!void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(ffi.allocator);
    try collectModuleMemberNames(ffi.allocator, module_def, &names);
    const count = sortAndDedupe(names.items);
    const list = try buildNameList(names.items, count);
    defer PyObject.decRef(list);
    try PyObject.setAttrString(module_obj, cstr("__all__"), list);
}

fn setSubmodulePath(
    module_obj: *c.PyObject,
    spec_obj: *c.PyObject,
) PyError!void {
    const locations = try getAttrOptional(spec_obj, cstr("submodule_search_locations"));
    if (locations) |locs| {
        defer PyObject.decRef(locs);
        if (locs != ffi.pyNone()) {
            try PyObject.setAttrString(module_obj, cstr("__path__"), locs);
            return;
        }
    }
    const path_list = try PyList.new(0);
    defer PyObject.decRef(path_list);
    try PyObject.setAttrString(spec_obj, cstr("submodule_search_locations"), path_list);
    try PyObject.setAttrString(module_obj, cstr("__path__"), path_list);
}

fn setSubmoduleHooks(module_obj: *c.PyObject, lazy: bool) PyError!void {
    try PyModule.addFunctions(module_obj, @ptrCast(&submodule_dir_methods));
    if (lazy) {
        try PyModule.addFunctions(module_obj, @ptrCast(&lazy_submodule_getattr_methods));
    }
}

fn destroySubmoduleRuntimeState(capsule: [*c]c.PyObject) callconv(.c) void {
    if (capsule == null) return;
    const raw = c.PyCapsule_GetPointer(capsule, @ptrCast(submodule_state_capsule_name.ptr)) orelse {
        if (errors.errorOccurred()) PyErr.clear();
        return;
    };
    const state: *SubmoduleRuntimeState = @ptrCast(@alignCast(raw));
    ffi.allocator.destroy(state);
}

fn getModuleRuntimeState(module_obj: *c.PyObject) PyError!?*SubmoduleRuntimeState {
    const dict = try PyModule.getDict(module_obj);
    const key = try PyUnicode.fromSlice(submodule_state_attr_name);
    defer PyObject.decRef(key);
    const capsule = (try PyDict.getItemWithError(dict, key)) orelse return null;
    if (c.PyCapsule_IsValid(capsule, @ptrCast(submodule_state_capsule_name.ptr)) == 0) {
        if (errors.errorOccurred()) PyErr.clear();
        return null;
    }
    const raw = c.PyCapsule_GetPointer(capsule, @ptrCast(submodule_state_capsule_name.ptr)) orelse {
        if (errors.errorOccurred()) PyErr.clear();
        return null;
    };
    return @ptrCast(@alignCast(raw));
}

fn ensureModuleRuntimeState(module_obj: *c.PyObject) PyError!*SubmoduleRuntimeState {
    if (try getModuleRuntimeState(module_obj)) |state| return state;
    const state = ffi.allocator.create(SubmoduleRuntimeState) catch return error.OutOfMemory;
    errdefer ffi.allocator.destroy(state);
    state.* = .{ .state = PopulationState.unpopulated, .generation = 0 };
    const capsule = c.PyCapsule_New(
        @ptrCast(state),
        @ptrCast(submodule_state_capsule_name.ptr),
        &destroySubmoduleRuntimeState,
    );
    if (capsule == null) return error.PythonError;
    const capsule_obj: *c.PyObject = @ptrCast(capsule);
    defer PyObject.decRef(capsule_obj);
    try PyObject.setAttrString(module_obj, cstr(submodule_state_attr_name), capsule_obj);
    return state;
}

fn setModuleGeneration(module_obj: *c.PyObject, generation: u64) PyError!void {
    const state = try ensureModuleRuntimeState(module_obj);
    state.generation = generation;
}

fn applySubmoduleMetadata(
    module_obj: *c.PyObject,
    parent_name: []const u8,
    module_def: *const Module,
    spec_obj: *c.PyObject,
    loader_obj: *c.PyObject,
) PyError!void {
    const doc_obj = try PyUnicode.fromSlice(module_def.doc);
    defer PyObject.decRef(doc_obj);
    try PyObject.setAttrString(module_obj, cstr("__doc__"), doc_obj);

    const package_obj = try PyUnicode.fromSlice(parent_name);
    defer PyObject.decRef(package_obj);
    try PyObject.setAttrString(module_obj, cstr("__package__"), package_obj);

    try PyObject.setAttrString(module_obj, cstr("__spec__"), spec_obj);
    try PyObject.setAttrString(module_obj, cstr("__loader__"), loader_obj);
    if (childModuleHasSubmodules(module_def)) {
        try setSubmodulePath(module_obj, spec_obj);
    }
    try setSubmoduleAll(module_obj, module_def);
    _ = try ensureModuleRuntimeState(module_obj);
    try setSubmoduleHooks(module_obj, module_def.lazy);
}

/// Return a borrowed reference to `importlib.machinery.ModuleSpec` cached in
/// the current interpreter.
fn moduleSpecClass() PyError!*c.PyObject {
    if (getCachedSubmoduleObject("module_spec_class")) |cls| return cls;
    const machinery = try PyImport.importModule("importlib.machinery");
    defer PyObject.decRef(machinery);
    const cls = try PyObject.getAttrString(machinery, cstr("ModuleSpec"));
    defer PyObject.decRef(cls);
    try setCachedSubmoduleObject("module_spec_class", cls);
    return cls;
}

fn createSubmoduleSpec(
    name: []const u8,
    parent_name: []const u8,
    loader_obj: *c.PyObject,
    is_package: bool,
) PyError!*c.PyObject {
    const spec_cls = try moduleSpecClass();
    const args = try PyTuple.new(2);
    defer PyObject.decRef(args);
    const name_obj = try PyUnicode.fromSlice(name);
    try PyTuple.setItem(args, 0, name_obj);
    PyObject.incRef(loader_obj);
    try PyTuple.setItem(args, 1, loader_obj);

    const kwargs = try PyDict.new();
    defer PyObject.decRef(kwargs);
    const origin_name = cstr("origin");
    const origin_obj = try PyUnicode.fromSlice(parent_name);
    defer PyObject.decRef(origin_obj);
    try PyDict.setItemString(kwargs, origin_name, origin_obj);
    if (is_package) {
        const is_package_obj = try PyBool.fromBool(true);
        defer PyObject.decRef(is_package_obj);
        try PyDict.setItemString(kwargs, cstr("is_package"), is_package_obj);
    }
    return PyObject.call(spec_cls, args, kwargs);
}

fn registerVirtualSubclass(
    abc_attr: [:0]const u8,
    subclass: *c.PyObject,
) PyError!void {
    const abc = try PyImport.importModule(cstr("importlib.abc"));
    defer PyObject.decRef(abc);
    const base_cls = try PyObject.getAttrString(abc, abc_attr);
    defer PyObject.decRef(base_cls);
    const register_name = try PyUnicode.fromSlice("register");
    defer PyObject.decRef(register_name);
    const result = try PyObject.callMethodOneArg(base_cls, register_name, subclass);
    PyObject.decRef(result);
}

/// Return a borrowed reference to the current interpreter's submodule loader
/// heap type, creating and registering it on first use.
fn ensureSubmoduleLoaderType() PyError!*c.PyObject {
    if (getCachedSubmoduleObject("loader_type")) |type_obj| return type_obj;
    var spec: c.PyType_Spec = .{
        .name = @ptrCast(cstr("alloconda._SubmoduleLoader").ptr),
        .basicsize = @intCast(@sizeOf(SubmoduleLoaderObject)),
        .itemsize = 0,
        .flags = @intCast(c.Py_TPFLAGS_DEFAULT),
        .slots = @ptrCast(@constCast(&submodule_loader_type_slots)),
    };
    const type_obj = try PyType.fromSpec(&spec);
    errdefer PyObject.decRef(type_obj);
    try registerVirtualSubclass(cstr("Loader"), type_obj);
    try setCachedSubmoduleObject("loader_type", type_obj);
    PyObject.decRef(type_obj);
    return type_obj;
}

/// Return a borrowed reference to the current interpreter's submodule finder
/// heap type, creating and registering it on first use.
fn ensureSubmoduleFinderType() PyError!*c.PyObject {
    if (getCachedSubmoduleObject("finder_type")) |type_obj| return type_obj;
    var spec: c.PyType_Spec = .{
        .name = @ptrCast(cstr("alloconda._SubmoduleFinder").ptr),
        .basicsize = @intCast(@sizeOf(c.PyObject)),
        .itemsize = 0,
        .flags = @intCast(c.Py_TPFLAGS_DEFAULT),
        .slots = @ptrCast(@constCast(&submodule_finder_type_slots)),
    };
    const type_obj = try PyType.fromSpec(&spec);
    errdefer PyObject.decRef(type_obj);
    try registerVirtualSubclass(cstr("MetaPathFinder"), type_obj);
    try setCachedSubmoduleObject("finder_type", type_obj);
    PyObject.decRef(type_obj);
    return type_obj;
}

fn createSubmoduleLoader(module_def: *const Module, generation: u64) PyError!*c.PyObject {
    const type_obj = try ensureSubmoduleLoaderType();
    const raw_obj = try PyObject.callNoArgs(type_obj);
    errdefer PyObject.decRef(raw_obj);
    const loader: *SubmoduleLoaderObject = @ptrCast(@alignCast(raw_obj));
    loader.module_def = module_def;
    loader.generation = generation;
    return raw_obj;
}

/// Check `obj` against the current interpreter's loader type. Never compare
/// against a type cached in another interpreter.
fn isSubmoduleLoader(obj: *c.PyObject) bool {
    const type_obj = getCachedSubmoduleObject("loader_type") orelse return false;
    const type_ptr: *c.PyTypeObject = @ptrCast(type_obj);
    return c.PyObject_TypeCheck(obj, type_ptr) != 0;
}

fn createSubmoduleModuleWithSpec(
    name: []const u8,
    parent_name: []const u8,
    module_def: *const Module,
    loader_obj: *c.PyObject,
    spec_obj: *c.PyObject,
    generation: u64,
) PyError!*c.PyObject {
    const name_z = try nameSentinel(name);
    defer ffi.allocator.free(name_z);
    const module_obj = try PyModule.new(name_z);
    errdefer PyObject.decRef(module_obj);
    try applySubmoduleMetadata(module_obj, parent_name, module_def, spec_obj, loader_obj);
    try setModuleGeneration(module_obj, generation);
    return module_obj;
}

fn createSubmoduleObject(
    child_name: [:0]const u8,
    parent_name: []const u8,
    module_def: *const Module,
    generation: u64,
) PyError!SubmoduleCreated {
    const loader_obj = try createSubmoduleLoader(module_def, generation);
    errdefer PyObject.decRef(loader_obj);
    const spec_obj = try createSubmoduleSpec(
        child_name,
        parent_name,
        loader_obj,
        childModuleHasSubmodules(module_def),
    );
    defer PyObject.decRef(spec_obj);
    const module_obj = try PyModule.new(child_name);
    errdefer PyObject.decRef(module_obj);
    try applySubmoduleMetadata(module_obj, parent_name, module_def, spec_obj, loader_obj);
    try setModuleGeneration(module_obj, generation);
    return .{ .module = module_obj, .loader = loader_obj };
}

fn populateSubmoduleModule(
    module_obj: *c.PyObject,
    loader: *SubmoduleLoaderObject,
) PyError!void {
    const state = try ensureModuleRuntimeState(module_obj);
    if (state.state == PopulationState.populated or state.state == PopulationState.populating) return;
    state.state = PopulationState.populating;
    errdefer state.state = PopulationState.unpopulated;
    const runtime_name = try PyModule.getName(module_obj);
    if (loader.module_def.inner.m_methods != null) {
        try PyModule.addFunctions(module_obj, loader.module_def.inner.m_methods);
    }
    try loader.module_def.populateModule(module_obj, runtime_name, state.generation);
    state.state = PopulationState.populated;
}

fn loaderFromModule(module_obj: *c.PyObject) PyError!?*SubmoduleLoaderObject {
    const loader_obj = (try getAttrOptional(module_obj, cstr("__loader__"))) orelse return null;
    defer PyObject.decRef(loader_obj);
    if (!isSubmoduleLoader(loader_obj)) return null;
    return @ptrCast(@alignCast(loader_obj));
}

fn existingSubmoduleModule(
    child_name: [:0]const u8,
    module_def: *const Module,
) PyError!?ExistingSubmodule {
    const modules = try PyImport.getModuleDict();
    const key = try PyUnicode.fromSlice(child_name);
    defer PyObject.decRef(key);
    const item = (try PyDict.getItemWithError(modules, key)) orelse return null;
    const loader = (try loaderFromModule(item)) orelse return null;
    if (loader.module_def != module_def) return null;
    const state = (try getModuleRuntimeState(item)) orelse return null;
    PyObject.incRef(item);
    return .{ .module = item, .loader = loader, .generation = state.generation };
}

fn createSubmodule(
    parent_obj: *c.PyObject,
    parent_runtime_name: []const u8,
    nested: *const NestedModule,
    generation: u64,
) PyError!void {
    const child_name = try submoduleRuntimeName(parent_runtime_name, nested.attr_name);
    defer ffi.allocator.free(child_name);
    const modules = try PyImport.getModuleDict();

    var child_obj: *c.PyObject = undefined;
    var child_loader: *SubmoduleLoaderObject = undefined;
    var owned_loader_obj: ?*c.PyObject = null;
    var register_in_sys_modules = true;

    if (try existingSubmoduleModule(child_name, &nested.module)) |existing| {
        var keep_existing = false;
        defer if (!keep_existing) PyObject.decRef(existing.module);
        if (existing.generation == generation) {
            child_obj = existing.module;
            child_loader = existing.loader;
            keep_existing = true;
        } else {
            const created = try createSubmoduleObject(
                child_name,
                parent_runtime_name,
                &nested.module,
                generation,
            );
            child_obj = created.module;
            owned_loader_obj = created.loader;
            child_loader = @ptrCast(@alignCast(created.loader));
            // A newer root import already owns this sys.modules name; keep
            // the older generation's child private to its parent instead of
            // clobbering the newer module.
            if (existing.generation > generation) register_in_sys_modules = false;
        }
    } else {
        const created = try createSubmoduleObject(
            child_name,
            parent_runtime_name,
            &nested.module,
            generation,
        );
        child_obj = created.module;
        owned_loader_obj = created.loader;
        child_loader = @ptrCast(@alignCast(created.loader));
    }
    defer PyObject.decRef(child_obj);
    defer if (owned_loader_obj) |obj| PyObject.decRef(obj);

    try PyModule.addObjectRef(parent_obj, nested.attr_name, child_obj);
    if (register_in_sys_modules) {
        try PyDict.setItemString(modules, child_name, child_obj);
    }
    if (!nested.module.lazy) {
        try populateSubmoduleModule(child_obj, child_loader);
    }
}

fn ensureRootModulePath(module_obj: *c.PyObject) PyError!void {
    if (try getAttrOptional(module_obj, cstr("__path__"))) |existing| {
        PyObject.decRef(existing);
        return;
    }
    const path_list = try PyList.new(0);
    defer PyObject.decRef(path_list);
    try PyObject.setAttrString(module_obj, cstr("__path__"), path_list);
}

fn purgeSubmoduleEntries(
    parent_runtime_name: []const u8,
    submodules: []const NestedModule,
) PyError!void {
    const modules = try PyImport.getModuleDict();
    for (submodules) |*nested| {
        const child_name = try submoduleRuntimeName(parent_runtime_name, nested.attr_name);
        defer ffi.allocator.free(child_name);
        if (nested.module.submodules) |children| {
            try purgeSubmoduleEntries(child_name, children);
        }
        if (c.PyDict_DelItemString(modules, @ptrCast(child_name.ptr)) != 0) {
            if (errors.errorOccurred()) PyErr.clear();
        }
    }
}

/// Return the current interpreter's submodule definition registry, creating
/// it when `create` is true. The returned dictionary is borrowed from the
/// interpreter dictionary.
fn submoduleDefinitions(create: bool) PyError!?*c.PyObject {
    if (getCachedSubmoduleObject("definitions")) |dict| return dict;
    if (!create) return null;
    const created = try PyDict.new();
    errdefer PyObject.decRef(created);
    try setCachedSubmoduleObject("definitions", created);
    PyObject.decRef(created);
    return created;
}

fn registerSubmoduleDefinition(
    full_name: []const u8,
    module_def: *const Module,
    generation: u64,
) PyError!void {
    const dict = (try submoduleDefinitions(true)).?;
    const key = try PyUnicode.fromSlice(full_name);
    defer PyObject.decRef(key);
    const capsule = c.PyCapsule_New(
        @ptrCast(@constCast(module_def)),
        @ptrCast(submodule_capsule_name.ptr),
        null,
    );
    if (capsule == null) return error.PythonError;
    const capsule_obj: *c.PyObject = @ptrCast(capsule);
    defer PyObject.decRef(capsule_obj);
    const generation_obj = try PyLong.fromUnsignedLongLong(generation);
    defer PyObject.decRef(generation_obj);
    const value = try PyTuple.new(2);
    defer PyObject.decRef(value);
    PyObject.incRef(capsule_obj);
    try PyTuple.setItem(value, 0, capsule_obj);
    PyObject.incRef(generation_obj);
    try PyTuple.setItem(value, 1, generation_obj);
    try PyDict.setItem(dict, key, value);
}

fn registerSubmoduleDefinitions(
    parent_runtime_name: []const u8,
    submodules: []const NestedModule,
    generation: u64,
) PyError!void {
    for (submodules) |*nested| {
        const child_name = try submoduleRuntimeName(parent_runtime_name, nested.attr_name);
        defer ffi.allocator.free(child_name);
        try registerSubmoduleDefinition(child_name, &nested.module, generation);
        if (nested.module.submodules) |children| {
            try registerSubmoduleDefinitions(child_name, children, generation);
        }
    }
}

fn lookupSubmoduleDefinition(name: []const u8) PyError!?RegisteredSubmodule {
    const dict = (try submoduleDefinitions(false)) orelse return null;
    const key = try PyUnicode.fromSlice(name);
    defer PyObject.decRef(key);
    const value = (try PyDict.getItemWithError(dict, key)) orelse return null;
    const count = try PyTuple.size(value);
    if (count < 2) return null;
    const capsule = try PyTuple.getItem(value, 0);
    if (c.PyCapsule_IsValid(capsule, @ptrCast(submodule_capsule_name.ptr)) == 0) {
        if (errors.errorOccurred()) PyErr.clear();
        return null;
    }
    const raw = c.PyCapsule_GetPointer(capsule, @ptrCast(submodule_capsule_name.ptr)) orelse {
        if (errors.errorOccurred()) PyErr.clear();
        return null;
    };
    const generation_obj = try PyTuple.getItem(value, 1);
    const generation = try PyLong.asUnsignedLongLong(generation_obj);
    return .{
        .module_def = @ptrCast(@alignCast(raw)),
        .generation = generation,
    };
}

fn installMetaPathFinder(finder: *c.PyObject) PyError!void {
    const sys_mod = try PyImport.importModule("sys");
    defer PyObject.decRef(sys_mod);
    const meta_path = try PyObject.getAttrString(sys_mod, cstr("meta_path"));
    defer PyObject.decRef(meta_path);
    const count = try PyList.size(meta_path);
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = try PyList.getItem(meta_path, i);
        if (item == finder) return;
    }
    try PyList.insert(meta_path, 0, finder);
}

/// Return a borrowed reference to the current interpreter's finder instance,
/// creating and caching it on first use.
fn ensureSubmoduleFinderInstance() PyError!*c.PyObject {
    if (getCachedSubmoduleObject("finder_instance")) |finder| return finder;
    const type_obj = try ensureSubmoduleFinderType();
    const finder = try PyObject.callNoArgs(type_obj);
    errdefer PyObject.decRef(finder);
    try setCachedSubmoduleObject("finder_instance", finder);
    PyObject.decRef(finder);
    return finder;
}

fn ensureSubmoduleRuntime() PyError!void {
    _ = try ensureSubmoduleLoaderType();
    const finder = try ensureSubmoduleFinderInstance();
    try installMetaPathFinder(finder);
}

fn allocondaModuleSpec(module_obj: *c.PyObject) PyError!?*c.PyObject {
    const spec_obj = (try getAttrOptional(module_obj, cstr("__spec__"))) orelse return null;
    var keep = false;
    defer if (!keep) PyObject.decRef(spec_obj);
    if (spec_obj == ffi.pyNone()) return null;
    const loader_obj = (try getAttrOptional(module_obj, cstr("__loader__"))) orelse return null;
    defer PyObject.decRef(loader_obj);
    if (!isSubmoduleLoader(loader_obj)) return null;
    keep = true;
    return spec_obj;
}

fn raiseMissingAttribute(module_obj: *c.PyObject, name: []const u8) PyError {
    const module_name = PyModule.getName(module_obj) catch blk: {
        if (errors.errorOccurred()) PyErr.clear();
        break :blk "module";
    };
    return errors.raiseFmt(.AttributeError, "module '{s}' has no attribute '{s}'", .{ module_name, name });
}

fn submoduleGetattrImpl(
    self_c: [*c]c.PyObject,
    name_c: [*c]c.PyObject,
) PyError!*c.PyObject {
    if (self_c == null or name_c == null) {
        return raise(.TypeError, "module __getattr__ requires an attribute name");
    }
    const module_obj: *c.PyObject = @ptrCast(self_c);
    const name_obj: *c.PyObject = @ptrCast(name_c);
    const name = try PyUnicode.slice(name_obj);
    const loader_obj = (try getAttrOptional(module_obj, cstr("__loader__"))) orelse
        return raiseMissingAttribute(module_obj, name);
    defer PyObject.decRef(loader_obj);
    if (!isSubmoduleLoader(loader_obj)) return raiseMissingAttribute(module_obj, name);
    const loader: *SubmoduleLoaderObject = @ptrCast(@alignCast(loader_obj));
    if (try getModuleRuntimeState(module_obj)) |state| {
        if (state.state == PopulationState.unpopulated) {
            if (!moduleDefHasMember(loader.module_def, name)) {
                return raiseMissingAttribute(module_obj, name);
            }
            try populateSubmoduleModule(module_obj, loader);
        } else if (state.state == PopulationState.populating) {
            return raiseMissingAttribute(module_obj, name);
        }
    } else {
        try populateSubmoduleModule(module_obj, loader);
    }
    const dict = try PyModule.getDict(module_obj);
    if (try PyDict.getItemWithError(dict, name_obj)) |item| {
        PyObject.incRef(item);
        return @ptrCast(item);
    }
    return raiseMissingAttribute(module_obj, name);
}

fn submoduleGetattrCallback(
    self_c: [*c]c.PyObject,
    name_c: [*c]c.PyObject,
) callconv(.c) [*c]c.PyObject {
    return submoduleGetattrImpl(self_c, name_c) catch |err| {
        if (!errors.errorOccurred()) errors.setPythonError(err);
        return null;
    };
}

fn submoduleDirImpl(self_c: [*c]c.PyObject) PyError!*c.PyObject {
    if (self_c == null) return raise(.TypeError, "module __dir__ requires a module");
    const module_obj: *c.PyObject = @ptrCast(self_c);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(ffi.allocator);

    const dict = try PyModule.getDict(module_obj);
    var pos: c.Py_ssize_t = 0;
    while (PyDict.next(dict, &pos)) |entry| {
        if (PyUnicode.slice(entry.key)) |key| {
            if (mem.eql(u8, key, submodule_state_attr_name)) continue;
            names.append(ffi.allocator, key) catch return error.OutOfMemory;
        } else |_| {
            if (errors.errorOccurred()) PyErr.clear();
        }
    }

    if (try loaderFromModule(module_obj)) |loader| {
        try collectModuleMemberNames(ffi.allocator, loader.module_def, &names);
    }
    const count = sortAndDedupe(names.items);
    return buildNameList(names.items, count);
}

fn submoduleDirCallback(
    self_c: [*c]c.PyObject,
    _: [*c]c.PyObject,
) callconv(.c) [*c]c.PyObject {
    return submoduleDirImpl(self_c) catch |err| {
        if (!errors.errorOccurred()) errors.setPythonError(err);
        return null;
    };
}

fn submoduleLoaderCreateModule(
    self_c: [*c]c.PyObject,
    spec_c: [*c]c.PyObject,
) callconv(.c) [*c]c.PyObject {
    return submoduleLoaderCreateModuleImpl(self_c, spec_c) catch |err| {
        if (!errors.errorOccurred()) errors.setPythonError(err);
        return null;
    };
}

fn submoduleLoaderCreateModuleImpl(
    self_c: [*c]c.PyObject,
    spec_c: [*c]c.PyObject,
) PyError!*c.PyObject {
    if (self_c == null or spec_c == null) {
        return raise(.TypeError, "create_module requires a module spec");
    }
    const loader_obj: *c.PyObject = @ptrCast(self_c);
    if (!isSubmoduleLoader(loader_obj)) {
        return raise(.TypeError, "invalid alloconda submodule loader");
    }
    const loader: *SubmoduleLoaderObject = @ptrCast(@alignCast(loader_obj));
    const spec_obj: *c.PyObject = @ptrCast(spec_c);
    const name_obj = (try getAttrOptional(spec_obj, cstr("name"))) orelse
        return raise(.TypeError, "module spec has no name");
    defer PyObject.decRef(name_obj);
    const name = try PyUnicode.slice(name_obj);
    const parent_name = parentNameFromChildName(name);
    return createSubmoduleModuleWithSpec(
        name,
        parent_name,
        loader.module_def,
        loader_obj,
        spec_obj,
        loader.generation,
    );
}

fn submoduleLoaderExecModule(
    self_c: [*c]c.PyObject,
    module_c: [*c]c.PyObject,
) callconv(.c) [*c]c.PyObject {
    return submoduleLoaderExecModuleImpl(self_c, module_c) catch |err| {
        if (!errors.errorOccurred()) errors.setPythonError(err);
        return null;
    };
}

fn submoduleLoaderExecModuleImpl(
    self_c: [*c]c.PyObject,
    module_c: [*c]c.PyObject,
) PyError!*c.PyObject {
    if (self_c == null or module_c == null) {
        return raise(.TypeError, "exec_module requires a module");
    }
    const loader_obj: *c.PyObject = @ptrCast(self_c);
    if (!isSubmoduleLoader(loader_obj)) {
        return raise(.TypeError, "invalid alloconda submodule loader");
    }
    const loader: *SubmoduleLoaderObject = @ptrCast(@alignCast(loader_obj));
    const module_obj: *c.PyObject = @ptrCast(module_c);
    const name = try PyModule.getName(module_obj);
    const parent_name = parentNameFromChildName(name);
    const spec_obj = (try getAttrOptional(module_obj, cstr("__spec__"))) orelse
        try createSubmoduleSpec(name, parent_name, loader_obj, childModuleHasSubmodules(loader.module_def));
    defer PyObject.decRef(spec_obj);
    try applySubmoduleMetadata(module_obj, parent_name, loader.module_def, spec_obj, loader_obj);
    const state = try ensureModuleRuntimeState(module_obj);
    if (state.generation == 0) state.generation = loader.generation;
    if (!loader.module_def.lazy) {
        try populateSubmoduleModule(module_obj, loader);
    }
    return ffi.pyNoneOwned();
}

fn submoduleFinderFindSpec(
    self_c: [*c]c.PyObject,
    args_c: [*c]c.PyObject,
) callconv(.c) [*c]c.PyObject {
    return submoduleFinderFindSpecImpl(self_c, args_c) catch |err| {
        if (!errors.errorOccurred()) errors.setPythonError(err);
        return null;
    };
}

fn submoduleFinderFindSpecImpl(
    self_c: [*c]c.PyObject,
    args_c: [*c]c.PyObject,
) PyError!*c.PyObject {
    _ = self_c;
    if (args_c == null) return raise(.TypeError, "find_spec() requires a module name");
    const args: *c.PyObject = @ptrCast(args_c);
    const arg_count = try PyTuple.size(args);
    if (arg_count < 1) return raise(.TypeError, "find_spec() requires a module name");
    const name_obj = try PyTuple.getItem(args, 0);
    const name = try PyUnicode.slice(name_obj);

    const modules = try PyImport.getModuleDict();
    if (try PyDict.getItemWithError(modules, name_obj)) |module_obj| {
        if (try allocondaModuleSpec(module_obj)) |spec_obj| return spec_obj;
        return ffi.pyNoneOwned();
    }

    const registered = (try lookupSubmoduleDefinition(name)) orelse return ffi.pyNoneOwned();
    const loader_obj = try createSubmoduleLoader(registered.module_def, registered.generation);
    defer PyObject.decRef(loader_obj);
    const parent_name = parentNameFromChildName(name);
    return createSubmoduleSpec(
        name,
        parent_name,
        loader_obj,
        childModuleHasSubmodules(registered.module_def),
    );
}

const lazy_submodule_getattr_methods = [_]c.PyMethodDef{
    .{
        .ml_name = "__getattr__",
        .ml_meth = @ptrCast(&submoduleGetattrCallback),
        .ml_flags = c.METH_O,
        .ml_doc = "Populate and return a lazily defined submodule attribute.",
    },
    .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
};

const submodule_dir_methods = [_]c.PyMethodDef{
    .{
        .ml_name = "__dir__",
        .ml_meth = @ptrCast(&submoduleDirCallback),
        .ml_flags = c.METH_NOARGS,
        .ml_doc = "List module attributes, including lazily defined names.",
    },
    .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
};

const submodule_loader_methods = [_]c.PyMethodDef{
    .{
        .ml_name = "create_module",
        .ml_meth = @ptrCast(&submoduleLoaderCreateModule),
        .ml_flags = c.METH_O,
        .ml_doc = "Create a synthetic alloconda child module for a module spec.",
    },
    .{
        .ml_name = "exec_module",
        .ml_meth = @ptrCast(&submoduleLoaderExecModule),
        .ml_flags = c.METH_O,
        .ml_doc = "Populate a synthetic alloconda child module if needed.",
    },
    .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
};

const submodule_loader_type_slots = [_]c.PyType_Slot{
    .{ .slot = c.Py_tp_methods, .pfunc = @ptrCast(@constCast(&submodule_loader_methods)) },
    .{ .slot = 0, .pfunc = null },
};

const submodule_finder_methods = [_]c.PyMethodDef{
    .{
        .ml_name = "find_spec",
        .ml_meth = @ptrCast(&submoduleFinderFindSpec),
        .ml_flags = c.METH_VARARGS,
        .ml_doc = "Return import specs for registered alloconda submodules.",
    },
    .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
};

const submodule_finder_type_slots = [_]c.PyType_Slot{
    .{ .slot = c.Py_tp_methods, .pfunc = @ptrCast(@constCast(&submodule_finder_methods)) },
    .{ .slot = 0, .pfunc = null },
};

/// Convenience module builder.
pub fn module(
    comptime doc: [:0]const u8,
    comptime methods: anytype,
) Module {
    return Module.init(moduleName(), doc).with(methods);
}

// ============================================================================
// Module attribute helpers
// ============================================================================

const Attribute = struct {
    name: [:0]const u8,
    make: *const fn () PyError!*c.PyObject,
};

fn buildAttributeDefs(comptime attrs: anytype) [attrCount(attrs)]Attribute {
    const info = @typeInfo(@TypeOf(attrs));
    if (info != .@"struct") {
        @compileError("attrs must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]Attribute = undefined;

    inline for (field_names, 0..) |field_name, i| {
        defs[i] = buildAttributeDef(field_name, @field(attrs, field_name));
    }

    return defs;
}

fn buildAttributeDef(comptime field_name: []const u8, comptime value: anytype) Attribute {
    const Value = @TypeOf(value);
    const Wrapper = struct {
        const stored: Value = value;

        fn make() PyError!*c.PyObject {
            return toPy(Value, stored);
        }
    };
    return .{
        .name = cstr(field_name),
        .make = &Wrapper.make,
    };
}

fn attrCount(comptime attrs: anytype) usize {
    const info = @typeInfo(@TypeOf(attrs));
    if (info != .@"struct") {
        @compileError("attrs must be a struct literal");
    }
    return info.@"struct".field_names.len;
}

// ============================================================================
// Exception registration
// ============================================================================

const PyException = struct {
    def: ExceptionDef,
    qualified_name: ?[:0]const u8,
    attr_name: [:0]const u8,

    fn addToModule(self: PyException, module_obj: *c.PyObject, module_name: []const u8) PyError!void {
        if (self.qualified_name) |full_name| {
            return self.def.addToModule(module_obj, full_name, self.attr_name);
        }
        const full_name = try ffi.allocator.printSentinel(
            "{s}.{s}",
            .{ module_name, self.def.name[0..self.def.name.len] },
            0,
        );
        defer ffi.allocator.free(full_name);
        return self.def.addToModule(module_obj, full_name, self.attr_name);
    }
};

fn buildExceptionDefs(
    comptime exceptions: anytype,
) [exceptionCount(exceptions)]PyException {
    const info = @typeInfo(@TypeOf(exceptions));
    if (info != .@"struct") {
        @compileError("exceptions must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]PyException = undefined;

    inline for (field_names, 0..) |field_name, i| {
        const def = resolveException(field_name, @field(exceptions, field_name));
        defs[i] = qualifyException(def);
    }
    return defs;
}

fn resolveException(comptime field_name: []const u8, comptime value: anytype) ExceptionDef {
    if (@TypeOf(value) != ExceptionDef) {
        @compileError(fmt.comptimePrint(
            "withExceptions field '{s}' expects a definition from py.exception",
            .{field_name},
        ));
    }
    return value;
}

fn exceptionCount(comptime exceptions: anytype) usize {
    const info = @typeInfo(@TypeOf(exceptions));
    if (info != .@"struct") {
        @compileError("exceptions must be a struct literal");
    }
    return info.@"struct".field_names.len;
}

fn qualifyException(comptime def: ExceptionDef) PyException {
    const raw_name = def.name[0..def.name.len];
    // Pre-qualified names are used as-is; unqualified names are prefixed with
    // the runtime module name when the module is created.
    const qualified_name: ?[:0]const u8 = if (mem.findScalarLast(u8, raw_name, '.')) |_| def.name else null;

    return .{
        .def = def,
        .qualified_name = qualified_name,
        .attr_name = shortTypeName(def.name),
    };
}

// ============================================================================
// Class definition
// ============================================================================

/// Python class definition used with Module.withTypes.
const PyClass = struct {
    name: [:0]const u8,
    attr_name: [:0]const u8,
    slots: [*c]const c.PyType_Slot = null,
    slot_config: SlotConfig = .{},
    doc: ?[:0]const u8,
    is_basetype: bool = false,
    no_dict: bool = false,
    definition_key: u64 = 0,
    payload: ?PayloadInfo = null,

    fn create(self: *const PyClass) PyError!*c.PyObject {
        const layout = layoutFor(self.*);
        var spec: c.PyType_Spec = .{
            .name = @ptrCast(self.name.ptr),
            .basicsize = @intCast(classBasicSize(self.payload, layout, self.slot_config.del != null)),
            .itemsize = 0,
            .flags = self.classFlags(),
            .slots = @constCast(self.slots),
        };
        return PyType.fromSpec(&spec);
    }

    fn addToModule(self: *const PyClass, module_obj: *c.PyObject, module_name: []const u8) PyError!void {
        const type_obj = try self.create();
        errdefer PyObject.decRef(type_obj);

        try setTypeModule(type_obj, module_name);

        // For Python <3.12, we need to set tp_dictoffset manually after type
        // creation for dict-enabled classes. The slot API doesn't support
        // setting tp_dictoffset directly, so we modify the type object here.
        if (comptime !managedDictGcEnabled()) {
            // PyTypeObject is opaque under Py_LIMITED_API; ABI3 classes store
            // their dict inline and expose it through a getset descriptor.
            if (comptime !limited_api) {
                const tp: *c.PyTypeObject = @ptrCast(type_obj);
                if (!self.no_dict) {
                    tp.tp_dictoffset = default_dict_offset;
                }
            }
            // Set __doc__ via the attribute API for heap types on Python <3.12.
            // For heap types, Python stores __doc__ in the type dict, not tp_doc.
            // Setting tp_doc directly doesn't update the dict entry.
            if (self.doc) |doc_text| {
                const doc_obj = PyUnicode.fromSlice(doc_text[0..doc_text.len]) catch null;
                if (doc_obj) |doc| {
                    defer PyObject.decRef(doc);
                    PyObject.setAttrString(type_obj, cstr("__doc__"), doc) catch PyErr.clear();
                }
                // If creating the string fails, we silently leave __doc__ as None.
            }
        }
        try PyModule.addObjectRef(module_obj, self.attr_name, type_obj);
        try py_types.registerType(self.definition_key, type_obj);
        // The module and the per-interpreter registry each own a reference;
        // release the temporary new reference from PyType_FromSpec.
        PyObject.decRef(type_obj);
    }

    fn classFlags(self: *const PyClass) c_uint {
        var flags: c_uint = @intCast(c.Py_TPFLAGS_DEFAULT);
        if (self.is_basetype) flags |= @intCast(c.Py_TPFLAGS_BASETYPE);

        if (self.no_dict) {
            // No managed dict and no inline dict storage, so only GC-track the
            // type when the payload itself participates in GC. ABI3 dealloc
            // reads tp_free through PyType_GetSlot, so non-GC no-dict classes
            // do not need forced GC tracking.
            if (self.payload) |payload| {
                if (payload.has_gc) flags |= @intCast(c.Py_TPFLAGS_HAVE_GC);
            }
        } else if (comptime managedDictGcEnabled()) {
            // Only use MANAGED_DICT when we have the GC helpers to support it.
            // Python 3.11 has the flag but lacks PyObject_VisitManagedDict/ClearManagedDict,
            // so we must not set it there or we get segfaults during GC.
            flags |= @intCast(c.Py_TPFLAGS_MANAGED_DICT);
            flags |= @intCast(c.Py_TPFLAGS_HAVE_GC);
        } else if (comptime limited_api) {
            // ABI3 classes keep an inline __dict__ pointer and must traverse it.
            flags |= @intCast(c.Py_TPFLAGS_HAVE_GC);
        } else if (self.payload) |payload| {
            // Payloads with traverse/clear are GC-tracked on Python 3.11 too.
            if (payload.has_gc) flags |= @intCast(c.Py_TPFLAGS_HAVE_GC);
        }
        return flags;
    }
};

fn layoutFor(class_def: PyClass) ffi.ClassLayout {
    return ffi.classLayout(!class_def.no_dict);
}

fn ClassImpl(
    comptime Payload: type,
    comptime base: PyClass,
    comptime methods: anytype,
) type {
    const layout = comptime layoutFor(base);
    return struct {
        const Self = @This();
        const definition_key: u64 = py_types.definitionKey(Self);

        pub const class: PyClass = finalizeClass(Payload, base, methods, definition_key);
        /// Comptime metadata used to render this class in Python stubs.
        pub const stub_class: stubgen.Class = stubgen.buildClass(base.attr_name, base.doc, methods);

        /// Typed instance wrapper for this class.
        pub const Ref = struct {
            obj: Object,

            /// Return the inline payload pointer for this instance.
            pub fn payload(self: Ref) *Payload {
                if (Payload == void) @compileError("class has no payload");
                return payloadPtr(self.obj.ptr);
            }
        };

        /// Return a new class wrapper with inline payload storage.
        pub fn withPayload(comptime Next: type) type {
            if (Payload != void) @compileError("withPayload already set for this class");
            _ = comptime payloadHooks(Next);
            return ClassImpl(Next, base, methods);
        }

        /// Return a new class wrapper that disables instance dictionaries.
        ///
        /// Instances reject dynamic attributes and `__dict__`; methods,
        /// properties, payloads, and GC hooks continue to work.
        pub fn withNoDict() type {
            var next_base = base;
            next_base.no_dict = true;
            return ClassImpl(Payload, next_base, methods);
        }

        /// Alias for `withNoDict`: treat the class as slots-only.
        pub fn withSlots() type {
            var next_base = base;
            next_base.no_dict = true;
            return ClassImpl(Payload, next_base, methods);
        }

        /// Create a new instance of this class via PyType_GenericNew.
        /// Payload `init` hooks run for payloads that define one.
        pub fn new() PyError!OwnedObject {
            const type_obj = try registeredType();
            defer PyObject.decRef(@ptrCast(@alignCast(type_obj)));
            if (comptime Payload != void and payloadHooks(Payload).init) {
                const obj = PayloadRuntime(Payload, layout).new(type_obj, null, null) orelse
                    return error.PythonError;
                return .owned(obj);
            }
            const obj = typeNewImpl(layout, type_obj, null, null) orelse return error.PythonError;
            return .owned(obj);
        }

        /// Create a new instance directly from an initialized payload.
        /// Payload `init` hooks are not called because the value is already initialized.
        pub fn newWithPayload(payload: Payload) PyError!OwnedObject {
            if (Payload == void) @compileError("class has no payload");
            var obj = try rawNew();
            errdefer obj.deinit();
            const state = try payloadFrom(obj.borrow());
            state.* = payload;
            return obj;
        }

        fn rawNew() PyError!OwnedObject {
            const type_obj = try registeredType();
            defer PyObject.decRef(@ptrCast(@alignCast(type_obj)));
            const obj = typeNewImpl(layout, type_obj, null, null) orelse return error.PythonError;
            return .owned(obj);
        }

        /// Return a checked instance wrapper (accepts subclasses).
        pub fn fromPy(obj: Object) PyError!Ref {
            return fromPyInner(obj, false);
        }

        /// Return a checked instance wrapper (exact type only).
        pub fn fromPyExact(obj: Object) PyError!Ref {
            return fromPyInner(obj, true);
        }

        /// Return true if `obj` is an instance of this class or a subclass.
        pub fn isInstance(obj: Object) bool {
            const type_obj = py_types.registeredType(definition_key) orelse return false;
            defer PyObject.decRef(@ptrCast(@alignCast(type_obj)));
            const type_ptr: *c.PyTypeObject = @ptrCast(type_obj);
            return PyType.isSubtype(obj.ptr, type_ptr);
        }

        /// Return the payload pointer after type-checking the object.
        pub fn payloadFrom(obj: Object) PyError!*Payload {
            if (Payload == void) @compileError("class has no payload");
            const inst = try fromPy(obj);
            return inst.payload();
        }

        /// Return the payload pointer when `obj` is an instance of this class
        /// or a subclass, or null otherwise without raising an exception.
        ///
        /// Only compiles for classes declared with `.withPayload`.
        pub fn payloadFromOrNull(obj: Object) ?*Payload {
            if (Payload == void) @compileError("class has no payload");
            if (!isInstance(obj)) return null;
            return payloadPtr(obj.ptr);
        }

        fn fromPyInner(obj: Object, comptime exact: bool) PyError!Ref {
            const type_obj = try registeredType();
            defer PyObject.decRef(@ptrCast(@alignCast(type_obj)));
            const type_ptr: *c.PyTypeObject = @ptrCast(type_obj);
            const matches = if (exact)
                PyType.isExact(obj.ptr, type_ptr)
            else
                PyType.isSubtype(obj.ptr, type_ptr);
            if (!matches) return raise(.TypeError, fmt.comptimePrint(
                "expected {s}",
                .{base.attr_name[0..base.attr_name.len]},
            ));
            return .{ .obj = .borrowed(obj.ptr) };
        }

        fn registeredType() PyError!*c.PyTypeObject {
            const raw = py_types.registeredType(definition_key) orelse
                return errors.raiseFmt(
                    .RuntimeError,
                    "class {s} is not registered; add it with Module.withTypes",
                    .{base.attr_name[0..base.attr_name.len]},
                );
            return @ptrCast(raw);
        }

        fn payloadPtr(obj: *c.PyObject) *Payload {
            if (Payload == void) @compileError("class has no payload");
            return payloadPtrFor(Payload, obj, layout);
        }
    };
}

const SlotConfig = struct {
    methods: ?*anyopaque = null,
    getset: ?*anyopaque = null,
    bf_getbuffer: ?*anyopaque = null,
    bf_releasebuffer: ?*anyopaque = null,
    call: ?*anyopaque = null,
    init: ?*anyopaque = null,
    new: ?*anyopaque = null,
    del: ?*anyopaque = null,
    repr: ?*anyopaque = null,
    str: ?*anyopaque = null,
    hash: ?*anyopaque = null,
    richcompare: ?*anyopaque = null,
    iter: ?*anyopaque = null,
    iternext: ?*anyopaque = null,
    am_await: ?*anyopaque = null,
    am_aiter: ?*anyopaque = null,
    am_anext: ?*anyopaque = null,
    am_send: ?*anyopaque = null,
    getattro: ?*anyopaque = null,
    setattro: ?*anyopaque = null,
    descr_get: ?*anyopaque = null,
    descr_set: ?*anyopaque = null,
    mp_length: ?*anyopaque = null,
    mp_subscript: ?*anyopaque = null,
    mp_ass_subscript: ?*anyopaque = null,
    sq_length: ?*anyopaque = null,
    sq_item: ?*anyopaque = null,
    sq_ass_item: ?*anyopaque = null,
    sq_contains: ?*anyopaque = null,
    sq_concat: ?*anyopaque = null,
    sq_repeat: ?*anyopaque = null,
    sq_inplace_concat: ?*anyopaque = null,
    sq_inplace_repeat: ?*anyopaque = null,
    nb_add: ?*anyopaque = null,
    nb_subtract: ?*anyopaque = null,
    nb_multiply: ?*anyopaque = null,
    nb_true_divide: ?*anyopaque = null,
    nb_floor_divide: ?*anyopaque = null,
    nb_remainder: ?*anyopaque = null,
    nb_power: ?*anyopaque = null,
    nb_divmod: ?*anyopaque = null,
    nb_matrix_multiply: ?*anyopaque = null,
    nb_negative: ?*anyopaque = null,
    nb_positive: ?*anyopaque = null,
    nb_absolute: ?*anyopaque = null,
    nb_invert: ?*anyopaque = null,
    nb_and: ?*anyopaque = null,
    nb_or: ?*anyopaque = null,
    nb_xor: ?*anyopaque = null,
    nb_lshift: ?*anyopaque = null,
    nb_rshift: ?*anyopaque = null,
    nb_int: ?*anyopaque = null,
    nb_float: ?*anyopaque = null,
    nb_index: ?*anyopaque = null,
    nb_bool: ?*anyopaque = null,
    nb_inplace_add: ?*anyopaque = null,
    nb_inplace_subtract: ?*anyopaque = null,
    nb_inplace_multiply: ?*anyopaque = null,
    nb_inplace_true_divide: ?*anyopaque = null,
    nb_inplace_floor_divide: ?*anyopaque = null,
    nb_inplace_remainder: ?*anyopaque = null,
    nb_inplace_power: ?*anyopaque = null,
    nb_inplace_and: ?*anyopaque = null,
    nb_inplace_or: ?*anyopaque = null,
    nb_inplace_xor: ?*anyopaque = null,
    nb_inplace_lshift: ?*anyopaque = null,
    nb_inplace_rshift: ?*anyopaque = null,
    nb_inplace_matrix_multiply: ?*anyopaque = null,
};

fn buildSlotConfig(comptime methods: anytype, comptime layout: ffi.ClassLayout) SlotConfig {
    const MethodsType = @TypeOf(methods);
    const call_slot = comptime findCallSlot(methods, layout);
    const buffer_spec = comptime method_mod.findBufferSpec(methods);

    const init_slot = if (comptime @hasField(MethodsType, "__init__")) blk: {
        const spec = @field(methods, "__init__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk initSlotFromSpec(Func, kind, spec, layout);
    } else null;

    const new_slot = if (comptime @hasField(MethodsType, "__new__")) blk: {
        const spec = @field(methods, "__new__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk newSlotFromSpec(Func, kind, spec, layout);
    } else null;

    const del_slot = if (comptime @hasField(MethodsType, "__del__")) blk: {
        const spec = @field(methods, "__del__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk delSlotFromSpec(Func, kind, spec, layout);
    } else null;

    const repr_slot = if (comptime @hasField(MethodsType, "__repr__")) blk: {
        const spec = @field(methods, "__repr__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__repr__", layout);
    } else null;

    const str_slot = if (comptime @hasField(MethodsType, "__str__")) blk: {
        const spec = @field(methods, "__str__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__str__", layout);
    } else null;

    const hash_slot = if (comptime @hasField(MethodsType, "__hash__")) blk: {
        const spec = @field(methods, "__hash__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk hashSlotFromSpec(Func, kind, spec, "__hash__", layout);
    } else null;

    const iter_slot = if (comptime @hasField(MethodsType, "__iter__")) blk: {
        const spec = @field(methods, "__iter__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__iter__", layout);
    } else null;

    const iternext_slot = if (comptime @hasField(MethodsType, "__next__")) blk: {
        const spec = @field(methods, "__next__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__next__", layout);
    } else null;

    const am_await_slot = if (comptime @hasField(MethodsType, "__await__")) blk: {
        const spec = @field(methods, "__await__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__await__", layout);
    } else null;

    const am_aiter_slot = if (comptime @hasField(MethodsType, "__aiter__")) blk: {
        const spec = @field(methods, "__aiter__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__aiter__", layout);
    } else null;

    const am_anext_slot = if (comptime @hasField(MethodsType, "__anext__")) blk: {
        const spec = @field(methods, "__anext__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk unarySlotFromSpec(Func, kind, spec, "__anext__", layout);
    } else null;

    const am_send_slot = if (comptime @hasField(MethodsType, "__send__")) blk: {
        const spec = @field(methods, "__send__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk method_mod.sendSlotFromSpec(Func, kind, spec, "__send__", layout);
    } else null;

    const GetAttrSpecs = struct {
        pub const getattribute = if (@hasField(MethodsType, "__getattribute__"))
            @field(methods, "__getattribute__")
        else
            null;
        pub const getattr = if (@hasField(MethodsType, "__getattr__"))
            @field(methods, "__getattr__")
        else
            null;
    };

    const getattro_slot = getAttrSlotFromSpecs(GetAttrSpecs, layout);

    const SetAttrSpecs = struct {
        pub const set = if (@hasField(MethodsType, "__setattr__"))
            @field(methods, "__setattr__")
        else
            null;
        pub const del = if (@hasField(MethodsType, "__delattr__"))
            @field(methods, "__delattr__")
        else
            null;
    };

    const setattro_slot = setAttrSlotFromSpecs(SetAttrSpecs, layout);

    const descr_get_slot = if (comptime @hasField(MethodsType, "__get__")) blk: {
        const spec = @field(methods, "__get__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk descrGetSlotFromSpec(Func, kind, spec, "__get__", layout);
    } else null;

    const DescrSetSpecs = struct {
        pub const set = if (@hasField(MethodsType, "__set__")) @field(methods, "__set__") else null;
        pub const del = if (@hasField(MethodsType, "__delete__")) @field(methods, "__delete__") else null;
    };

    const descr_set_slot = descrSetSlotFromSpecs(DescrSetSpecs, layout);

    const contains_slot = if (comptime @hasField(MethodsType, "__contains__")) blk: {
        const spec = @field(methods, "__contains__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk boolBinarySlotFromSpec(Func, kind, spec, "__contains__", layout);
    } else null;

    const RichCompareSpecs = struct {
        pub const eq = if (@hasField(MethodsType, "__eq__")) @field(methods, "__eq__") else null;
        pub const ne = if (@hasField(MethodsType, "__ne__")) @field(methods, "__ne__") else null;
        pub const lt = if (@hasField(MethodsType, "__lt__")) @field(methods, "__lt__") else null;
        pub const le = if (@hasField(MethodsType, "__le__")) @field(methods, "__le__") else null;
        pub const gt = if (@hasField(MethodsType, "__gt__")) @field(methods, "__gt__") else null;
        pub const ge = if (@hasField(MethodsType, "__ge__")) @field(methods, "__ge__") else null;
    };

    const richcompare_slot = richCompareSlotFromSpecs(RichCompareSpecs, layout);

    const MappingSpecs = struct {
        pub const get = if (@hasField(MethodsType, "__getitem__"))
            @field(methods, "__getitem__")
        else
            null;
        pub const set = if (@hasField(MethodsType, "__setitem__"))
            @field(methods, "__setitem__")
        else
            null;
        pub const del = if (@hasField(MethodsType, "__delitem__"))
            @field(methods, "__delitem__")
        else
            null;
        pub const len = if (@hasField(MethodsType, "__len__"))
            @field(methods, "__len__")
        else
            null;
    };

    const mapping_slots = mappingSlotsFromSpecs(MappingSpecs, layout);

    const SequenceSpecs = struct {
        pub const get = if (@hasField(MethodsType, "__getitem__")) @field(methods, "__getitem__") else null;
        pub const set = if (@hasField(MethodsType, "__setitem__")) @field(methods, "__setitem__") else null;
        pub const del = if (@hasField(MethodsType, "__delitem__")) @field(methods, "__delitem__") else null;
        pub const contains = if (@hasField(MethodsType, "__contains__")) @field(methods, "__contains__") else null;
        pub const concat = if (@hasField(MethodsType, "__add__")) @field(methods, "__add__") else null;
        pub const repeat = if (@hasField(MethodsType, "__mul__")) @field(methods, "__mul__") else null;
        pub const inplace_concat = if (@hasField(MethodsType, "__iadd__")) @field(methods, "__iadd__") else null;
        pub const inplace_repeat = if (@hasField(MethodsType, "__imul__")) @field(methods, "__imul__") else null;
    };

    const NumberSpecs = struct {
        pub const add = if (@hasField(MethodsType, "__add__")) @field(methods, "__add__") else null;
        pub const sub = if (@hasField(MethodsType, "__sub__")) @field(methods, "__sub__") else null;
        pub const mul = if (@hasField(MethodsType, "__mul__")) @field(methods, "__mul__") else null;
        pub const truediv = if (@hasField(MethodsType, "__truediv__"))
            @field(methods, "__truediv__")
        else
            null;
        pub const floordiv = if (@hasField(MethodsType, "__floordiv__"))
            @field(methods, "__floordiv__")
        else
            null;
        pub const mod = if (@hasField(MethodsType, "__mod__")) @field(methods, "__mod__") else null;
        pub const pow = if (@hasField(MethodsType, "__pow__")) @field(methods, "__pow__") else null;
        pub const divmod = if (@hasField(MethodsType, "__divmod__")) @field(methods, "__divmod__") else null;
        pub const matmul = if (@hasField(MethodsType, "__matmul__")) @field(methods, "__matmul__") else null;
        pub const neg = if (@hasField(MethodsType, "__neg__")) @field(methods, "__neg__") else null;
        pub const pos = if (@hasField(MethodsType, "__pos__")) @field(methods, "__pos__") else null;
        pub const abs = if (@hasField(MethodsType, "__abs__")) @field(methods, "__abs__") else null;
        pub const invert = if (@hasField(MethodsType, "__invert__")) @field(methods, "__invert__") else null;
        pub const and_op = if (@hasField(MethodsType, "__and__")) @field(methods, "__and__") else null;
        pub const or_op = if (@hasField(MethodsType, "__or__")) @field(methods, "__or__") else null;
        pub const xor_op = if (@hasField(MethodsType, "__xor__")) @field(methods, "__xor__") else null;
        pub const lshift = if (@hasField(MethodsType, "__lshift__")) @field(methods, "__lshift__") else null;
        pub const rshift = if (@hasField(MethodsType, "__rshift__")) @field(methods, "__rshift__") else null;
        pub const as_int = if (@hasField(MethodsType, "__int__")) @field(methods, "__int__") else null;
        pub const as_float = if (@hasField(MethodsType, "__float__")) @field(methods, "__float__") else null;
        pub const as_index = if (@hasField(MethodsType, "__index__")) @field(methods, "__index__") else null;
        pub const bool_method = if (@hasField(MethodsType, "__bool__")) @field(methods, "__bool__") else null;
        pub const iadd = if (@hasField(MethodsType, "__iadd__")) @field(methods, "__iadd__") else null;
        pub const isub = if (@hasField(MethodsType, "__isub__")) @field(methods, "__isub__") else null;
        pub const imul = if (@hasField(MethodsType, "__imul__")) @field(methods, "__imul__") else null;
        pub const itruediv = if (@hasField(MethodsType, "__itruediv__"))
            @field(methods, "__itruediv__")
        else
            null;
        pub const ifloordiv = if (@hasField(MethodsType, "__ifloordiv__"))
            @field(methods, "__ifloordiv__")
        else
            null;
        pub const imod = if (@hasField(MethodsType, "__imod__")) @field(methods, "__imod__") else null;
        pub const ipow = if (@hasField(MethodsType, "__ipow__")) @field(methods, "__ipow__") else null;
        pub const iand = if (@hasField(MethodsType, "__iand__")) @field(methods, "__iand__") else null;
        pub const ior = if (@hasField(MethodsType, "__ior__")) @field(methods, "__ior__") else null;
        pub const ixor = if (@hasField(MethodsType, "__ixor__")) @field(methods, "__ixor__") else null;
        pub const ilshift = if (@hasField(MethodsType, "__ilshift__")) @field(methods, "__ilshift__") else null;
        pub const irshift = if (@hasField(MethodsType, "__irshift__")) @field(methods, "__irshift__") else null;
        pub const imatmul = if (@hasField(MethodsType, "__imatmul__")) @field(methods, "__imatmul__") else null;
    };

    const number_slots = numberSlotsFromSpecs(NumberSpecs, layout);

    const seq_item_slot = if (comptime @hasField(MethodsType, "__getitem__")) blk: {
        const spec = @field(methods, "__getitem__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk seqItemSlotFromSpec(Func, kind, spec, "__getitem__", layout);
    } else null;

    const seq_ass_item_slot = seqAssItemSlotFromSpecs(SequenceSpecs, layout);

    const seq_concat_slot = if (comptime @hasField(MethodsType, "__add__")) blk: {
        const spec = @field(methods, "__add__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk method_mod.binarySlotFromSpec(Func, kind, spec, "__add__", layout);
    } else null;

    const seq_repeat_slot = if (comptime @hasField(MethodsType, "__mul__")) blk: {
        const spec = @field(methods, "__mul__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk seqRepeatSlotFromSpec(Func, kind, spec, "__mul__", layout);
    } else null;

    const seq_inplace_concat_slot = if (comptime @hasField(MethodsType, "__iadd__")) blk: {
        const spec = @field(methods, "__iadd__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk method_mod.binarySlotFromSpec(Func, kind, spec, "__iadd__", layout);
    } else null;

    const seq_inplace_repeat_slot = if (comptime @hasField(MethodsType, "__imul__")) blk: {
        const spec = @field(methods, "__imul__");
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        break :blk seqRepeatSlotFromSpec(Func, kind, spec, "__imul__", layout);
    } else null;

    const buffer_get = if (buffer_spec) |spec| slotPtr(spec.getFor(layout.has_dict)) else null;
    const buffer_release = if (buffer_spec) |spec| slotPtr(spec.releaseFor(layout.has_dict)) else null;

    return .{
        .bf_getbuffer = buffer_get,
        .bf_releasebuffer = buffer_release,
        .call = call_slot,
        .init = init_slot,
        .new = new_slot,
        .del = del_slot,
        .repr = repr_slot,
        .str = str_slot,
        .hash = hash_slot,
        .richcompare = richcompare_slot,
        .iter = iter_slot,
        .iternext = iternext_slot,
        .am_await = am_await_slot,
        .am_aiter = am_aiter_slot,
        .am_anext = am_anext_slot,
        .am_send = am_send_slot,
        .getattro = getattro_slot,
        .setattro = setattro_slot,
        .descr_get = descr_get_slot,
        .descr_set = descr_set_slot,
        .mp_length = mapping_slots.length,
        .mp_subscript = mapping_slots.subscript,
        .mp_ass_subscript = mapping_slots.ass_subscript,
        .sq_length = mapping_slots.length,
        .sq_item = seq_item_slot,
        .sq_ass_item = seq_ass_item_slot,
        .sq_contains = contains_slot,
        .sq_concat = seq_concat_slot,
        .sq_repeat = seq_repeat_slot,
        .sq_inplace_concat = seq_inplace_concat_slot,
        .sq_inplace_repeat = seq_inplace_repeat_slot,
        .nb_add = number_slots.add,
        .nb_subtract = number_slots.sub,
        .nb_multiply = number_slots.mul,
        .nb_true_divide = number_slots.truediv,
        .nb_floor_divide = number_slots.floordiv,
        .nb_remainder = number_slots.mod,
        .nb_power = number_slots.pow,
        .nb_divmod = number_slots.divmod,
        .nb_matrix_multiply = number_slots.matmul,
        .nb_negative = number_slots.neg,
        .nb_positive = number_slots.pos,
        .nb_absolute = number_slots.abs,
        .nb_invert = number_slots.invert,
        .nb_and = number_slots.and_op,
        .nb_or = number_slots.or_op,
        .nb_xor = number_slots.xor_op,
        .nb_lshift = number_slots.lshift,
        .nb_rshift = number_slots.rshift,
        .nb_int = number_slots.as_int,
        .nb_float = number_slots.as_float,
        .nb_index = number_slots.as_index,
        .nb_bool = number_slots.bool_slot,
        .nb_inplace_add = number_slots.inplace_add,
        .nb_inplace_subtract = number_slots.inplace_sub,
        .nb_inplace_multiply = number_slots.inplace_mul,
        .nb_inplace_true_divide = number_slots.inplace_truediv,
        .nb_inplace_floor_divide = number_slots.inplace_floordiv,
        .nb_inplace_remainder = number_slots.inplace_mod,
        .nb_inplace_power = number_slots.inplace_pow,
        .nb_inplace_and = number_slots.inplace_and,
        .nb_inplace_or = number_slots.inplace_or,
        .nb_inplace_xor = number_slots.inplace_xor,
        .nb_inplace_lshift = number_slots.inplace_lshift,
        .nb_inplace_rshift = number_slots.inplace_rshift,
        .nb_inplace_matrix_multiply = number_slots.inplace_matmul,
    };
}

/// Define a Python class with methods and an optional docstring.
/// Returns a typed class wrapper with helpers like `fromPy` and `withPayload`.
pub fn Class(
    comptime name: [:0]const u8,
    comptime doc: ?[:0]const u8,
    comptime methods: anytype,
) type {
    return DefineClassRef(false, name, doc, methods);
}

/// Define a Python base class that can be subclassed in Python.
/// Returns a typed class wrapper with helpers like `fromPy` and `withPayload`.
pub fn BaseClass(
    comptime name: [:0]const u8,
    comptime doc: ?[:0]const u8,
    comptime methods: anytype,
) type {
    return DefineClassRef(true, name, doc, methods);
}

fn DefineClassRef(
    comptime is_basetype: bool,
    comptime name: [:0]const u8,
    comptime doc: ?[:0]const u8,
    comptime methods: anytype,
) type {
    const base = defineClass(is_basetype, name, doc);
    return ClassImpl(void, base, methods);
}

fn defineClass(
    comptime is_basetype: bool,
    comptime name: [:0]const u8,
    comptime doc: ?[:0]const u8,
) PyClass {
    return .{
        .name = name,
        .attr_name = shortTypeName(name),
        .doc = doc,
        .is_basetype = is_basetype,
    };
}

fn finalizeClass(
    comptime Payload: type,
    comptime base: PyClass,
    comptime methods: anytype,
    definition_key: u64,
) PyClass {
    const layout = comptime layoutFor(base);
    const hooks = comptime payloadHooks(Payload);
    const assembled = comptime blk: {
        const defs = buildMethodDefs(methods, layout);
        const methods_ptr: ?*anyopaque = @ptrCast(@constCast(&defs));
        var slot_config = buildSlotConfig(methods, layout);
        slot_config.methods = methods_ptr;
        slot_config.getset = getSetDefsPointer(methods, layout);
        if (Payload != void and hooks.init and slot_config.new != null) {
            @compileError(fmt.comptimePrint(
                "payload type {s} defines 'init', but class '{s}' defines a custom __new__; " ++
                    "payload init cannot be combined with custom __new__: " ++
                    "initialize the payload in __new__ or remove init",
                .{ @typeName(Payload), base.name },
            ));
        }
        var next = base;
        next.slot_config = slot_config;
        next.payload = if (Payload != void) .{
            .size = @sizeOf(Payload),
            .alignment = @alignOf(Payload),
            .has_gc = hooks.gc,
        } else null;
        next.slots = classSlotsFor(Payload, slot_config, base.doc, layout);
        break :blk next;
    };
    var result = assembled;
    result.definition_key = definition_key;
    return result;
}

fn getSetDefsPointer(comptime methods: anytype, comptime layout: ffi.ClassLayout) ?*anyopaque {
    if (comptime getSetDefCount(methods, layout) == 1) return null;
    const wrapper = struct {
        const value = buildGetSetDefs(methods, layout);
    };
    return @ptrCast(@constCast(&wrapper.value));
}

// Managed-dict heap types created through PyType_FromSpec do not get an
// implicit __dict__ descriptor on Python 3.12+, unlike the tp_dictoffset path
// on Python 3.11. Expose the dict as a getset descriptor so pickle, vars(),
// copy, and direct __dict__ access can see instance attributes.
// ABI3 builds use their inline dict pointer with custom accessors.
fn shouldAddDictGetSet(comptime methods: anytype) bool {
    if (comptime !managedDictGcEnabled() and !limited_api) return false;
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") return false;
    // Respect an explicit __dict__ member instead of creating a duplicate.
    return !@hasField(@TypeOf(methods), "__dict__");
}

fn abi3DictGet(obj: [*c]c.PyObject, _: ?*anyopaque) callconv(.c) [*c]c.PyObject {
    if (obj == null) return null;
    const obj_ptr: *c.PyObject = @ptrCast(obj);
    const slot = inlineDictSlot(obj_ptr);
    const dict = slot.* orelse blk: {
        const created = PyDict.new() catch return null;
        slot.* = created;
        break :blk created;
    };
    PyObject.incRef(dict);
    return dict;
}

fn abi3DictSet(
    obj: [*c]c.PyObject,
    value: [*c]c.PyObject,
    _: ?*anyopaque,
) callconv(.c) c_int {
    if (obj == null) return -1;
    if (value == null) {
        errors.setError(.TypeError, "cannot delete __dict__");
        return -1;
    }
    if (c.PyDict_Check(value) == 0) {
        errors.setError(.TypeError, "__dict__ must be set to a dictionary");
        return -1;
    }
    const obj_ptr: *c.PyObject = @ptrCast(obj);
    const slot = inlineDictSlot(obj_ptr);
    const new_dict: *c.PyObject = @ptrCast(value);
    PyObject.incRef(new_dict);
    const old = slot.*;
    slot.* = new_dict;
    if (old) |old_dict| PyObject.decRef(old_dict);
    return 0;
}

// Python 3.13's PyObject_GenericSetDict writes the dict pointer without
// updating the inline values array used by managed-dict instances. Delegate
// validation and errors to the generic setter, but update both representations
// through _PyObject_SetManagedDict when the value is a real dict.
fn setManagedDictDescriptor(
    obj: [*c]c.PyObject,
    value: [*c]c.PyObject,
    context: ?*anyopaque,
) callconv(.c) c_int {
    const needs_inline_values_fix = comptime @hasDecl(c, "_PyObject_SetManagedDict") and c.PY_MINOR_VERSION == 13;
    if (needs_inline_values_fix and value != null and c.PyDict_Check(value) != 0) {
        return c._PyObject_SetManagedDict(obj, value);
    }
    return c.PyObject_GenericSetDict(obj, value, context);
}

fn getSetDefCount(comptime methods: anytype, comptime layout: ffi.ClassLayout) usize {
    const dict_count: usize = if (layout.has_dict and shouldAddDictGetSet(methods)) 1 else 0;
    return method_mod.propertyCount(methods) + dict_count + 1;
}

fn buildGetSetDefs(
    comptime methods: anytype,
    comptime layout: ffi.ClassLayout,
) [getSetDefCount(methods, layout)]c.PyGetSetDef {
    @setEvalBranchQuota(100000);
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [getSetDefCount(methods, layout)]c.PyGetSetDef = undefined;
    var index: usize = 0;

    inline for (field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime method_mod.isPropertySpec(spec)) {
            defs[index] = .{
                .name = @ptrCast(cstr(field_name).ptr),
                .get = spec.getFor(layout.has_dict),
                .set = spec.setFor(layout.has_dict),
                .doc = ffi.cPtr(spec.doc),
                .closure = null,
            };
            index += 1;
        }
    }

    if (comptime layout.has_dict and shouldAddDictGetSet(methods)) {
        if (comptime managedDictGcEnabled()) {
            defs[index] = .{
                .name = @ptrCast(cstr("__dict__").ptr),
                .get = &c.PyObject_GenericGetDict,
                .set = &setManagedDictDescriptor,
                .doc = null,
                .closure = null,
            };
        } else {
            defs[index] = .{
                .name = @ptrCast(cstr("__dict__").ptr),
                .get = &abi3DictGet,
                .set = &abi3DictSet,
                .doc = null,
                .closure = null,
            };
        }
        index += 1;
    }

    defs[index] = .{
        .name = null,
        .get = null,
        .set = null,
        .doc = null,
        .closure = null,
    };
    return defs;
}

fn classSlotsFor(
    comptime Payload: type,
    comptime slot_config: SlotConfig,
    comptime doc: ?[:0]const u8,
    comptime layout: ffi.ClassLayout,
) [*c]const c.PyType_Slot {
    // For Python 3.12+ dict-enabled classes use managed dict with GC support.
    // For Python 3.11 dict-enabled classes use tp_dictoffset for __dict__
    // support. No-dict classes omit both and only track GC when payload hooks
    // require it.
    const managed_gc = comptime managedDictGcEnabled();
    const hooks = comptime payloadHooks(Payload);
    // Dict-enabled ABI3 classes traverse their inline dict pointer and must be
    // GC-tracked; no-dict classes follow the same payload-hook rule as
    // non-ABI3 builds now that ABI3 dealloc can resolve tp_free via
    // PyType_GetSlot.
    const has_gc = (layout.has_dict and (managed_gc or limited_api)) or hooks.gc;
    const Runtime = PayloadRuntime(Payload, layout);

    const new_fn: ?*anyopaque = if (slot_config.new) |custom|
        custom
    else
        @ptrCast(@constCast(&Runtime.new));
    const finalizer: ?*anyopaque = if (comptime uses_manual_finalizer) slot_config.del else null;
    const Dealloc = DeallocRuntime(Payload, layout, finalizer);
    const dealloc_fn: ?*anyopaque = @ptrCast(@constCast(&Dealloc.call));
    const traverse_fn: ?*anyopaque = if (!has_gc)
        null
    else
        @ptrCast(@constCast(&Runtime.traverse));
    const clear_fn: ?*anyopaque = if (!has_gc)
        null
    else
        @ptrCast(@constCast(&Runtime.clear));
    const free_fn: ?*anyopaque = if (has_gc)
        @ptrCast(@constCast(&PyGc.del))
    else
        null;

    // For non-managed-dict types (Python <3.12), we use Py_tp_members with a
    // __dict__ member to enable attribute storage on dict-enabled instances.
    // ABI3 builds pass a synthetic __dictoffset__ member so PyType_FromSpec
    // sets the classic inline tp_dictoffset.
    const members_ptr: ?*anyopaque = if (comptime limited_api)
        @ptrCast(@constCast(&abi3_dictoffset_def))
    else
        @ptrCast(@constCast(&dict_member_def));

    const slot_array = buildSlotArray(
        slot_config,
        doc,
        managed_gc,
        has_gc,
        layout.has_dict,
        new_fn,
        dealloc_fn,
        traverse_fn,
        clear_fn,
        free_fn,
        members_ptr,
    );
    const slots_wrapper = struct {
        const value = slot_array;
    };
    return @ptrCast(&slots_wrapper.value);
}

fn slotCount(
    comptime slot_config: SlotConfig,
    comptime doc: ?[:0]const u8,
    comptime managed_gc: bool,
    comptime has_gc: bool,
    comptime has_dict: bool,
) usize {
    var count: usize = 0;
    count += 1; // Py_tp_methods
    if (slot_config.getset != null) count += 1;
    if (slot_config.bf_getbuffer != null) count += 1;
    if (slot_config.bf_releasebuffer != null) count += 1;
    if (slot_config.call != null) count += 1;
    if (slot_config.init != null) count += 1;
    if (comptime !uses_manual_finalizer) {
        if (slot_config.del != null) count += 1;
    }
    if (slot_config.repr != null) count += 1;
    if (slot_config.str != null) count += 1;
    if (slot_config.hash != null) count += 1;
    if (slot_config.richcompare != null) count += 1;
    if (slot_config.iter != null) count += 1;
    if (slot_config.iternext != null) count += 1;
    if (slot_config.am_await != null) count += 1;
    if (slot_config.am_aiter != null) count += 1;
    if (slot_config.am_anext != null) count += 1;
    if (slot_config.am_send != null) count += 1;
    if (slot_config.getattro != null) count += 1;
    if (slot_config.setattro != null) count += 1;
    if (slot_config.descr_get != null) count += 1;
    if (slot_config.descr_set != null) count += 1;
    if (slot_config.mp_length != null) count += 1;
    if (slot_config.mp_subscript != null) count += 1;
    if (slot_config.mp_ass_subscript != null) count += 1;
    if (slot_config.sq_length != null) count += 1;
    if (slot_config.sq_item != null) count += 1;
    if (slot_config.sq_ass_item != null) count += 1;
    if (slot_config.sq_contains != null) count += 1;
    if (slot_config.sq_concat != null) count += 1;
    if (slot_config.sq_repeat != null) count += 1;
    if (slot_config.sq_inplace_concat != null) count += 1;
    if (slot_config.sq_inplace_repeat != null) count += 1;
    if (slot_config.nb_add != null) count += 1;
    if (slot_config.nb_subtract != null) count += 1;
    if (slot_config.nb_multiply != null) count += 1;
    if (slot_config.nb_true_divide != null) count += 1;
    if (slot_config.nb_floor_divide != null) count += 1;
    if (slot_config.nb_remainder != null) count += 1;
    if (slot_config.nb_power != null) count += 1;
    if (slot_config.nb_divmod != null) count += 1;
    if (slot_config.nb_matrix_multiply != null) count += 1;
    if (slot_config.nb_negative != null) count += 1;
    if (slot_config.nb_positive != null) count += 1;
    if (slot_config.nb_absolute != null) count += 1;
    if (slot_config.nb_invert != null) count += 1;
    if (slot_config.nb_and != null) count += 1;
    if (slot_config.nb_or != null) count += 1;
    if (slot_config.nb_xor != null) count += 1;
    if (slot_config.nb_lshift != null) count += 1;
    if (slot_config.nb_rshift != null) count += 1;
    if (slot_config.nb_int != null) count += 1;
    if (slot_config.nb_float != null) count += 1;
    if (slot_config.nb_index != null) count += 1;
    if (slot_config.nb_bool != null) count += 1;
    if (slot_config.nb_inplace_add != null) count += 1;
    if (slot_config.nb_inplace_subtract != null) count += 1;
    if (slot_config.nb_inplace_multiply != null) count += 1;
    if (slot_config.nb_inplace_true_divide != null) count += 1;
    if (slot_config.nb_inplace_floor_divide != null) count += 1;
    if (slot_config.nb_inplace_remainder != null) count += 1;
    if (slot_config.nb_inplace_power != null) count += 1;
    if (slot_config.nb_inplace_and != null) count += 1;
    if (slot_config.nb_inplace_or != null) count += 1;
    if (slot_config.nb_inplace_xor != null) count += 1;
    if (slot_config.nb_inplace_lshift != null) count += 1;
    if (slot_config.nb_inplace_rshift != null) count += 1;
    if (slot_config.nb_inplace_matrix_multiply != null) count += 1;

    count += 2; // Py_tp_new + Py_tp_dealloc
    if (has_gc) count += 3; // traverse/clear/free
    if (!managed_gc and has_dict) count += 1; // Py_tp_members
    if (managed_gc and doc != null) count += 1;
    count += 1; // sentinel
    return count;
}

fn buildSlotArray(
    comptime slot_config: SlotConfig,
    comptime doc: ?[:0]const u8,
    comptime managed_gc: bool,
    comptime has_gc: bool,
    comptime has_dict: bool,
    comptime new_fn: ?*anyopaque,
    comptime dealloc_fn: ?*anyopaque,
    comptime traverse_fn: ?*anyopaque,
    comptime clear_fn: ?*anyopaque,
    comptime free_fn: ?*anyopaque,
    comptime members_ptr: ?*anyopaque,
) [slotCount(slot_config, doc, managed_gc, has_gc, has_dict)]c.PyType_Slot {
    var slots: [slotCount(slot_config, doc, managed_gc, has_gc, has_dict)]c.PyType_Slot = undefined;
    var i: usize = 0;

    slots[i] = .{ .slot = c.Py_tp_methods, .pfunc = slot_config.methods };
    i += 1;

    if (slot_config.bf_getbuffer) |get_fn| {
        slots[i] = .{ .slot = c.Py_bf_getbuffer, .pfunc = get_fn };
        i += 1;
    }
    if (slot_config.bf_releasebuffer) |release_fn| {
        slots[i] = .{ .slot = c.Py_bf_releasebuffer, .pfunc = release_fn };
        i += 1;
    }

    if (slot_config.getset) |getset_fn| {
        slots[i] = .{ .slot = c.Py_tp_getset, .pfunc = getset_fn };
        i += 1;
    }

    if (slot_config.call) |call_fn| {
        slots[i] = .{ .slot = c.Py_tp_call, .pfunc = call_fn };
        i += 1;
    }
    if (slot_config.init) |init_fn| {
        slots[i] = .{ .slot = c.Py_tp_init, .pfunc = init_fn };
        i += 1;
    }
    if (comptime !uses_manual_finalizer) {
        if (slot_config.del) |del_fn| {
            slots[i] = .{ .slot = c.Py_tp_finalize, .pfunc = del_fn };
            i += 1;
        }
    }
    if (slot_config.repr) |repr_fn| {
        slots[i] = .{ .slot = c.Py_tp_repr, .pfunc = repr_fn };
        i += 1;
    }
    if (slot_config.str) |str_fn| {
        slots[i] = .{ .slot = c.Py_tp_str, .pfunc = str_fn };
        i += 1;
    }
    if (slot_config.hash) |hash_fn| {
        slots[i] = .{ .slot = c.Py_tp_hash, .pfunc = hash_fn };
        i += 1;
    }
    if (slot_config.richcompare) |rc_fn| {
        slots[i] = .{ .slot = c.Py_tp_richcompare, .pfunc = rc_fn };
        i += 1;
    }
    if (slot_config.iter) |iter_fn| {
        slots[i] = .{ .slot = c.Py_tp_iter, .pfunc = iter_fn };
        i += 1;
    }
    if (slot_config.iternext) |next_fn| {
        slots[i] = .{ .slot = c.Py_tp_iternext, .pfunc = next_fn };
        i += 1;
    }
    if (slot_config.am_await) |await_fn| {
        slots[i] = .{ .slot = c.Py_am_await, .pfunc = await_fn };
        i += 1;
    }
    if (slot_config.am_aiter) |aiter_fn| {
        slots[i] = .{ .slot = c.Py_am_aiter, .pfunc = aiter_fn };
        i += 1;
    }
    if (slot_config.am_anext) |anext_fn| {
        slots[i] = .{ .slot = c.Py_am_anext, .pfunc = anext_fn };
        i += 1;
    }
    if (slot_config.am_send) |send_fn| {
        if (comptime !@hasDecl(c, "Py_am_send")) {
            @compileError("alloconda requires Python headers with the Py_am_send slot constant");
        }
        slots[i] = .{ .slot = c.Py_am_send, .pfunc = send_fn };
        i += 1;
    }
    if (slot_config.getattro) |getattr_fn| {
        slots[i] = .{ .slot = c.Py_tp_getattro, .pfunc = getattr_fn };
        i += 1;
    }
    if (slot_config.setattro) |setattr_fn| {
        slots[i] = .{ .slot = c.Py_tp_setattro, .pfunc = setattr_fn };
        i += 1;
    }
    if (slot_config.descr_get) |get_fn| {
        slots[i] = .{ .slot = c.Py_tp_descr_get, .pfunc = get_fn };
        i += 1;
    }
    if (slot_config.descr_set) |set_fn| {
        slots[i] = .{ .slot = c.Py_tp_descr_set, .pfunc = set_fn };
        i += 1;
    }
    if (slot_config.mp_length) |len_fn| {
        slots[i] = .{ .slot = c.Py_mp_length, .pfunc = len_fn };
        i += 1;
    }
    if (slot_config.mp_subscript) |sub_fn| {
        slots[i] = .{ .slot = c.Py_mp_subscript, .pfunc = sub_fn };
        i += 1;
    }
    if (slot_config.mp_ass_subscript) |ass_fn| {
        slots[i] = .{ .slot = c.Py_mp_ass_subscript, .pfunc = ass_fn };
        i += 1;
    }
    if (slot_config.sq_length) |len_fn| {
        slots[i] = .{ .slot = c.Py_sq_length, .pfunc = len_fn };
        i += 1;
    }
    if (slot_config.sq_item) |item_fn| {
        slots[i] = .{ .slot = c.Py_sq_item, .pfunc = item_fn };
        i += 1;
    }
    if (slot_config.sq_ass_item) |ass_fn| {
        slots[i] = .{ .slot = c.Py_sq_ass_item, .pfunc = ass_fn };
        i += 1;
    }
    if (slot_config.sq_contains) |contains_fn| {
        slots[i] = .{ .slot = c.Py_sq_contains, .pfunc = contains_fn };
        i += 1;
    }
    if (slot_config.sq_concat) |concat_fn| {
        slots[i] = .{ .slot = c.Py_sq_concat, .pfunc = concat_fn };
        i += 1;
    }
    if (slot_config.sq_repeat) |repeat_fn| {
        slots[i] = .{ .slot = c.Py_sq_repeat, .pfunc = repeat_fn };
        i += 1;
    }
    if (slot_config.sq_inplace_concat) |concat_fn| {
        slots[i] = .{ .slot = c.Py_sq_inplace_concat, .pfunc = concat_fn };
        i += 1;
    }
    if (slot_config.sq_inplace_repeat) |repeat_fn| {
        slots[i] = .{ .slot = c.Py_sq_inplace_repeat, .pfunc = repeat_fn };
        i += 1;
    }
    if (slot_config.nb_add) |add_fn| {
        slots[i] = .{ .slot = c.Py_nb_add, .pfunc = add_fn };
        i += 1;
    }
    if (slot_config.nb_subtract) |sub_fn| {
        slots[i] = .{ .slot = c.Py_nb_subtract, .pfunc = sub_fn };
        i += 1;
    }
    if (slot_config.nb_multiply) |mul_fn| {
        slots[i] = .{ .slot = c.Py_nb_multiply, .pfunc = mul_fn };
        i += 1;
    }
    if (slot_config.nb_true_divide) |div_fn| {
        slots[i] = .{ .slot = c.Py_nb_true_divide, .pfunc = div_fn };
        i += 1;
    }
    if (slot_config.nb_floor_divide) |div_fn| {
        slots[i] = .{ .slot = c.Py_nb_floor_divide, .pfunc = div_fn };
        i += 1;
    }
    if (slot_config.nb_remainder) |mod_fn| {
        slots[i] = .{ .slot = c.Py_nb_remainder, .pfunc = mod_fn };
        i += 1;
    }
    if (slot_config.nb_power) |pow_fn| {
        slots[i] = .{ .slot = c.Py_nb_power, .pfunc = pow_fn };
        i += 1;
    }
    if (slot_config.nb_divmod) |divmod_fn| {
        slots[i] = .{ .slot = c.Py_nb_divmod, .pfunc = divmod_fn };
        i += 1;
    }
    if (slot_config.nb_matrix_multiply) |matmul_fn| {
        slots[i] = .{ .slot = c.Py_nb_matrix_multiply, .pfunc = matmul_fn };
        i += 1;
    }
    if (slot_config.nb_negative) |neg_fn| {
        slots[i] = .{ .slot = c.Py_nb_negative, .pfunc = neg_fn };
        i += 1;
    }
    if (slot_config.nb_positive) |pos_fn| {
        slots[i] = .{ .slot = c.Py_nb_positive, .pfunc = pos_fn };
        i += 1;
    }
    if (slot_config.nb_absolute) |abs_fn| {
        slots[i] = .{ .slot = c.Py_nb_absolute, .pfunc = abs_fn };
        i += 1;
    }
    if (slot_config.nb_invert) |invert_fn| {
        slots[i] = .{ .slot = c.Py_nb_invert, .pfunc = invert_fn };
        i += 1;
    }
    if (slot_config.nb_and) |and_fn| {
        slots[i] = .{ .slot = c.Py_nb_and, .pfunc = and_fn };
        i += 1;
    }
    if (slot_config.nb_or) |or_fn| {
        slots[i] = .{ .slot = c.Py_nb_or, .pfunc = or_fn };
        i += 1;
    }
    if (slot_config.nb_xor) |xor_fn| {
        slots[i] = .{ .slot = c.Py_nb_xor, .pfunc = xor_fn };
        i += 1;
    }
    if (slot_config.nb_lshift) |shift_fn| {
        slots[i] = .{ .slot = c.Py_nb_lshift, .pfunc = shift_fn };
        i += 1;
    }
    if (slot_config.nb_rshift) |shift_fn| {
        slots[i] = .{ .slot = c.Py_nb_rshift, .pfunc = shift_fn };
        i += 1;
    }
    if (slot_config.nb_int) |int_fn| {
        slots[i] = .{ .slot = c.Py_nb_int, .pfunc = int_fn };
        i += 1;
    }
    if (slot_config.nb_float) |float_fn| {
        slots[i] = .{ .slot = c.Py_nb_float, .pfunc = float_fn };
        i += 1;
    }
    if (slot_config.nb_index) |index_fn| {
        slots[i] = .{ .slot = c.Py_nb_index, .pfunc = index_fn };
        i += 1;
    }
    if (slot_config.nb_bool) |bool_fn| {
        slots[i] = .{ .slot = c.Py_nb_bool, .pfunc = bool_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_add) |add_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_add, .pfunc = add_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_subtract) |sub_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_subtract, .pfunc = sub_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_multiply) |mul_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_multiply, .pfunc = mul_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_true_divide) |div_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_true_divide, .pfunc = div_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_floor_divide) |div_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_floor_divide, .pfunc = div_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_remainder) |mod_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_remainder, .pfunc = mod_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_power) |pow_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_power, .pfunc = pow_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_and) |and_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_and, .pfunc = and_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_or) |or_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_or, .pfunc = or_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_xor) |xor_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_xor, .pfunc = xor_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_lshift) |shift_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_lshift, .pfunc = shift_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_rshift) |shift_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_rshift, .pfunc = shift_fn };
        i += 1;
    }
    if (slot_config.nb_inplace_matrix_multiply) |matmul_fn| {
        slots[i] = .{ .slot = c.Py_nb_inplace_matrix_multiply, .pfunc = matmul_fn };
        i += 1;
    }

    slots[i] = .{ .slot = c.Py_tp_new, .pfunc = new_fn };
    i += 1;
    slots[i] = .{ .slot = c.Py_tp_dealloc, .pfunc = dealloc_fn };
    i += 1;

    if (has_gc) {
        slots[i] = .{ .slot = c.Py_tp_traverse, .pfunc = traverse_fn };
        i += 1;
        slots[i] = .{ .slot = c.Py_tp_clear, .pfunc = clear_fn };
        i += 1;
        slots[i] = .{ .slot = c.Py_tp_free, .pfunc = free_fn };
        i += 1;
    }
    if (managed_gc) {
        if (doc) |doc_text| {
            slots[i] = .{ .slot = c.Py_tp_doc, .pfunc = @ptrCast(@constCast(doc_text.ptr)) };
            i += 1;
        }
    } else if (has_dict) {
        // Non-managed-dict types (Python <3.12 and ABI3): use Py_tp_members
        // with the __dict__/__dictoffset__ member for attribute support.
        // NOTE: We intentionally omit Py_tp_doc for these types because
        // Python tries to free() the tp_doc string on heap types, which
        // crashes with static strings.
        slots[i] = .{ .slot = c.Py_tp_members, .pfunc = members_ptr };
        i += 1;
    }

    slots[i] = .{ .slot = 0, .pfunc = null };
    return slots;
}

fn slotPtr(proc: anytype) ?*anyopaque {
    if (proc == null) return null;
    return @ptrCast(@constCast(proc.?));
}

fn findCallSlot(comptime methods: anytype, comptime layout: ffi.ClassLayout) ?*anyopaque {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    inline for (field_names) |field_name| {
        if (mem.eql(u8, field_name, "__call__")) {
            const spec = @field(methods, field_name);
            const Func = @TypeOf(spec.func);
            const kind = @TypeOf(spec).kind;
            return callSlotFromSpec(Func, kind, spec, layout);
        }
    }
    return null;
}

const PayloadInfo = struct {
    size: usize,
    alignment: usize,
    has_gc: bool = false,
};

const PayloadHooks = struct {
    init: bool = false,
    deinit: bool = false,
    gc: bool = false,
    traverse_kind: TraverseHookKind = .raw,
};

fn validatePayloadHook(
    comptime Payload: type,
    comptime Expected: type,
    comptime name: []const u8,
    comptime expected_text: []const u8,
) void {
    const Actual = @TypeOf(@field(Payload, name));
    if (Actual != Expected) {
        @compileError(fmt.comptimePrint(
            "payload type {s} has invalid '{s}' hook: expected `{s}`, found `{s}`",
            .{ @typeName(Payload), name, expected_text, @typeName(Actual) },
        ));
    }
}

fn payloadHooks(comptime Payload: type) PayloadHooks {
    if (Payload == void) return .{};

    // Only containers can declare hooks. Payloads like integers or pointers
    // have no declarations and keep the default lifecycle path.
    switch (@typeInfo(Payload)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => {},
        else => return .{},
    }

    var hooks: PayloadHooks = .{};

    if (@hasDecl(Payload, "init")) {
        validatePayloadHook(
            Payload,
            fn (*Payload) void,
            "init",
            fmt.comptimePrint("fn (*{s}) void", .{@typeName(Payload)}),
        );
        hooks.init = true;
    }
    if (@hasDecl(Payload, "deinit")) {
        validatePayloadHook(
            Payload,
            fn (*Payload) void,
            "deinit",
            fmt.comptimePrint("fn (*{s}) void", .{@typeName(Payload)}),
        );
        hooks.deinit = true;
    }

    const has_traverse = @hasDecl(Payload, "traverse");
    const has_clear = @hasDecl(Payload, "clear");
    if (has_traverse and !has_clear) {
        @compileError(fmt.comptimePrint(
            "payload type {s} defines traverse without clear; define both together",
            .{@typeName(Payload)},
        ));
    }
    if (has_clear and !has_traverse) {
        @compileError(fmt.comptimePrint(
            "payload type {s} defines clear without traverse; define both together",
            .{@typeName(Payload)},
        ));
    }
    if (has_traverse and has_clear) {
        hooks.traverse_kind = validateTraverseHook(Payload, "payload");
        validatePayloadHook(
            Payload,
            fn (*Payload) void,
            "clear",
            fmt.comptimePrint("fn (*{s}) void", .{@typeName(Payload)}),
        );
        hooks.gc = true;
    }
    return hooks;
}

fn payloadOffset(info: PayloadInfo, layout: ffi.ClassLayout) usize {
    return ffi.payloadOffsetFor(info.alignment, layout);
}

fn payloadPtrFor(comptime Payload: type, obj: *c.PyObject, comptime layout: ffi.ClassLayout) *Payload {
    return ffi.payloadPtrForLayout(Payload, obj, layout);
}

fn classBasicSize(payload_info: ?PayloadInfo, layout: ffi.ClassLayout, has_finalizer: bool) usize {
    const base = if (payload_info) |info| payloadOffset(info, layout) + info.size else layout.base_size;
    // Limited-API targets before Python 3.15 reserve one trailing byte for
    // classes with __del__ to remember whether the manually invoked finalizer
    // already ran.
    if (comptime uses_manual_finalizer) return base + @intFromBool(has_finalizer);
    return base;
}

fn finalizedFlagPtr(comptime Payload: type, comptime layout: ffi.ClassLayout, obj: *c.PyObject) *u8 {
    const offset = comptime ffi.payloadOffsetFor(@alignOf(Payload), layout) + @sizeOf(Payload);
    const base: [*]u8 = @ptrCast(obj);
    return @ptrCast(base + offset);
}

// ============================================================================
// Type lifecycle functions
// ============================================================================

fn inlineDictSlot(obj: *c.PyObject) *?*c.PyObject {
    const offset: usize = @intCast(default_dict_offset);
    const base: [*]u8 = @ptrCast(obj);
    return @ptrCast(@alignCast(base + offset));
}

fn typeNewImpl(
    comptime layout: ffi.ClassLayout,
    type_obj: ?*c.PyTypeObject,
    args: ?*c.PyObject,
    kwargs: ?*c.PyObject,
) ?*c.PyObject {
    const obj = PyType.genericNew(type_obj, args, kwargs) catch return null;
    // For non-managed-dict types (Python <3.12 and ABI3), dict-enabled classes
    // initialize the dict slot with an empty dict. On 3.12+, MANAGED_DICT
    // handles this automatically and no-dict classes never allocate dict storage.
    // We need a real dict (not NULL) because T_OBJECT_EX raises AttributeError for NULL.
    if (comptime layout.has_dict and !managedDictGcEnabled()) {
        const slot = inlineDictSlot(obj);
        slot.* = PyDict.new() catch {
            PyObject.decRef(obj);
            return null;
        };
    }
    return obj;
}

fn deallocObject(
    obj_opt: ?*c.PyObject,
    comptime Payload: type,
    comptime layout: ffi.ClassLayout,
    comptime finalizer: ?*anyopaque,
) void {
    const obj = obj_opt orelse return;

    // Run finalizers before touching instance state. Limited-API builds
    // targeting Python 3.15+ call PyObject_CallFinalizerFromDealloc, which
    // invokes the Py_tp_finalize slot through CPython's standard finalizer
    // protocol. Limited-API targets 3.11-3.14 lack that stable-ABI function,
    // so ABI3 invokes the __del__ wrapper directly and tracks completion in a
    // trailing per-instance byte. Python subclasses have their own
    // slot_tp_finalize run by subtype_dealloc before our base dealloc; the
    // stable PyObject_GC_IsFinalized check prevents a second call and respects
    // a subclass __del__ override.
    if (comptime uses_manual_finalizer) {
        if (finalizer) |finalizer_ptr| {
            const finalized = finalizedFlagPtr(Payload, layout, obj);
            if (c.PyObject_GC_IsFinalized(obj) == 0 and finalized.* == 0) {
                finalized.* = 1;
                const finalize: *const fn (?*c.PyObject) callconv(.c) void = @ptrCast(@alignCast(finalizer_ptr));
                finalize(obj);
                // __del__ may resurrect the object by storing a new reference.
                if (ffi.refCount(obj) > 0) return;
            }
        }
    } else if (c.PyObject_CallFinalizerFromDealloc(obj) < 0) {
        return;
    }

    // IMPORTANT: For heap types, we must save the type reference before freeing,
    // then DECREF the type AFTER freeing the object. This is critical for Python 3.11+
    // where heap type lifecycle management changed.
    const type_obj = PyType.typePtr(obj);
    defer PyObject.decRef(@ptrCast(@alignCast(type_obj)));

    // CRITICAL: If this type is GC-tracked, we must untrack BEFORE any cleanup.
    // Failing to do this causes the GC to find dangling pointers during collection,
    // which manifests as segfaults during interpreter shutdown (especially on 3.11).
    const type_flags = c.PyType_GetFlags(type_obj);
    if ((type_flags & c.Py_TPFLAGS_HAVE_GC) != 0) {
        PyGc.untrack(obj);
    }

    // Clear the instance dict before freeing the object. On Python 3.12+ this
    // uses the managed-dict helpers; older versions and ABI3 store the dict
    // inline. No-dict classes never install either representation.
    if (comptime layout.has_dict) {
        if (comptime managedDictGcEnabled()) {
            PyManagedDict.clear(obj);
        } else {
            const slot = inlineDictSlot(obj);
            if (slot.*) |dict| {
                PyObject.decRef(dict);
                slot.* = null;
            }
        }
    }

    // Run payload deinit after finalizer and dict cleanup, before freeing memory.
    // The payload must tolerate zero-initialized state if construction failed.
    const hooks = comptime payloadHooks(Payload);
    if (comptime hooks.deinit) {
        payloadPtrFor(Payload, obj, layout).deinit();
    }

    // Free the object memory using the type's tp_free slot.
    // This handles both GC and non-GC types correctly:
    // - For non-GC types: tp_free = PyObject_Free
    // - For GC types: tp_free = PyObject_GC_Del
    if (comptime limited_api) {
        // PyTypeObject is opaque under Py_LIMITED_API, but PyType_GetSlot is
        // part of the stable ABI and exposes the type's tp_free callback
        // (PyObject_Free for non-GC types, PyObject_GC_Del for GC types).
        if (c.PyType_GetSlot(type_obj, c.Py_tp_free)) |free_ptr| {
            const free_fn: *const fn (?*c.PyObject) callconv(.c) void =
                @ptrCast(@alignCast(free_ptr));
            free_fn(obj);
        } else if ((type_flags & c.Py_TPFLAGS_HAVE_GC) != 0) {
            PyGc.del(obj);
        } else {
            c.PyObject_Free(@ptrCast(obj));
        }
    } else if (type_obj.tp_free) |free_fn| {
        free_fn(obj);
    }
}

fn traverseObject(
    comptime Payload: type,
    comptime layout: ffi.ClassLayout,
    self: ?*c.PyObject,
    visit: VisitProc,
    arg: VisitArg,
) c_int {
    const obj = self orelse return 0;
    const visit_fn = visit orelse return 0;
    const hooks = comptime payloadHooks(Payload);

    // CPython requires heap types to visit their type object. Without this
    // edge, cycles through a Python subclass are not collected and the type
    // can be freed while a base traverse still references it.
    const type_obj: *c.PyObject = @ptrCast(@alignCast(PyType.typePtr(obj)));
    const type_rc = visit_fn(type_obj, arg);
    if (type_rc != 0) return type_rc;

    if (comptime layout.has_dict) {
        if (comptime managedDictGcEnabled()) {
            const rc = PyManagedDict.visit(obj, visit_fn, arg);
            if (rc != 0) return rc;
        } else if (comptime limited_api or hooks.gc) {
            // Python <3.12 and ABI3 store the instance dict inline in the object.
            if (inlineDictSlot(obj).*) |dict| {
                const rc = visit_fn(dict, arg);
                if (rc != 0) return rc;
            }
        }
    }

    if (comptime hooks.gc) {
        return callTraverseHook(
            Payload,
            hooks.traverse_kind,
            payloadPtrFor(Payload, obj, layout),
            visit_fn,
            arg,
        );
    }
    return 0;
}

fn clearObject(comptime Payload: type, comptime layout: ffi.ClassLayout, self: ?*c.PyObject) c_int {
    const obj = self orelse return 0;
    const hooks = comptime payloadHooks(Payload);

    if (comptime layout.has_dict) {
        if (comptime managedDictGcEnabled()) {
            PyManagedDict.clear(obj);
        } else if (comptime limited_api or hooks.gc) {
            const slot = inlineDictSlot(obj);
            if (slot.*) |dict| {
                slot.* = null;
                PyObject.decRef(dict);
            }
        }
    }

    if (comptime hooks.gc) {
        payloadPtrFor(Payload, obj, layout).clear();
    }
    return 0;
}

fn PayloadRuntime(comptime Payload: type, comptime layout: ffi.ClassLayout) type {
    const hooks = payloadHooks(Payload);
    return struct {
        fn new(
            type_obj: ?*c.PyTypeObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            const obj = typeNewImpl(layout, type_obj, args, kwargs) orelse return null;
            if (comptime hooks.init) {
                payloadPtrFor(Payload, obj, layout).init();
            }
            return obj;
        }

        fn traverse(
            self: ?*c.PyObject,
            visit: VisitProc,
            arg: VisitArg,
        ) callconv(.c) c_int {
            return traverseObject(Payload, layout, self, visit, arg);
        }

        fn clear(self: ?*c.PyObject) callconv(.c) c_int {
            return clearObject(Payload, layout, self);
        }
    };
}

fn DeallocRuntime(comptime Payload: type, comptime layout: ffi.ClassLayout, comptime finalizer: ?*anyopaque) type {
    return struct {
        fn call(obj: ?*c.PyObject) callconv(.c) void {
            deallocObject(obj, Payload, layout, finalizer);
        }
    };
}

// ============================================================================
// Class building helpers
// ============================================================================

// ============================================================================
// Submodule building helpers
// ============================================================================

const RawSubmodule = struct {
    attr_name: [:0]const u8,
    sub: Submodule,
};

const NestedModule = struct {
    attr_name: [:0]const u8,
    module: Module,
};

fn buildRawSubmoduleDefs(
    comptime submodules: anytype,
) [submoduleCount(submodules)]RawSubmodule {
    const info = @typeInfo(@TypeOf(submodules));
    if (info != .@"struct") {
        @compileError("submodules must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]RawSubmodule = undefined;

    inline for (field_names, 0..) |field_name, i| {
        const value = @field(submodules, field_name);
        if (@TypeOf(value) != Submodule) {
            @compileError(fmt.comptimePrint(
                "withSubmodules field '{s}' expects a definition from py.submodule",
                .{field_name},
            ));
        }
        defs[i] = .{
            .attr_name = fmt.comptimePrint("{s}", .{field_name}),
            .sub = value,
        };
    }

    return defs;
}

fn buildSubmoduleDefs(
    comptime module_name: []const u8,
    comptime raw: []const RawSubmodule,
) [raw.len]NestedModule {
    var defs: [raw.len]NestedModule = undefined;
    inline for (raw, 0..) |entry, i| {
        const field_name = entry.attr_name[0..entry.attr_name.len];
        const full_name = fmt.comptimePrint("{s}.{s}", .{ module_name, field_name });
        defs[i] = .{
            .attr_name = entry.attr_name,
            .module = finalizeSubmodule(full_name, entry.sub),
        };
    }
    return defs;
}

fn buildSubmoduleStubInfos(
    comptime parent_path: []const u8,
    comptime raw: []const RawSubmodule,
) []const stubgen.Submodule {
    @setEvalBranchQuota(200000);
    const Holder = struct {
        const value: [raw.len]stubgen.Submodule = blk: {
            var out: [raw.len]stubgen.Submodule = undefined;
            for (raw, 0..) |entry, i| {
                const field_name = entry.attr_name[0..entry.attr_name.len];
                const child_path = if (parent_path.len == 0)
                    field_name
                else
                    fmt.comptimePrint("{s}.{s}", .{ parent_path, field_name });
                const sub = entry.sub;
                out[i] = .{
                    .name = field_name,
                    .doc = sub.doc[0..sub.doc.len],
                    .methods = sub.stub_methods,
                    .attrs = sub.stub_attrs,
                    .classes = sub.stub_types,
                    .exceptions = sub.stub_exceptions,
                    .submodules = if (sub.submodules) |nested|
                        buildSubmoduleStubInfos(child_path, nested)
                    else
                        &.{},
                };
            }
            break :blk out;
        };
    };
    return &Holder.value;
}

fn submoduleCount(comptime submodules: anytype) usize {
    const info = @typeInfo(@TypeOf(submodules));
    if (info != .@"struct") {
        @compileError("submodules must be a struct literal");
    }
    return info.@"struct".field_names.len;
}

fn finalizeSubmodule(comptime full_name: []const u8, comptime sub: Submodule) Module {
    var result: Module = .init(full_name, sub.doc);
    result.lazy = sub.is_lazy;
    if (sub.methods != null) result.inner.m_methods = @constCast(sub.methods);
    if (sub.types) |types| result.types = qualifyClassDefs(full_name, types);
    result.attrs = sub.attrs;
    result.exceptions = sub.exceptions;
    result.stub_methods = sub.stub_methods;
    result.stub_attrs = sub.stub_attrs;
    result.stub_types = sub.stub_types;
    result.stub_exceptions = sub.stub_exceptions;
    if (sub.submodules) |submodules| {
        result.submodules = finalizeSubmodules(full_name, submodules);
        result.stub_submodules = buildSubmoduleStubInfos("", submodules);
    }
    return result;
}

fn finalizeSubmodules(
    comptime parent_name: []const u8,
    comptime raw: []const RawSubmodule,
) []const NestedModule {
    const Holder = struct {
        const defs: [raw.len]NestedModule = blk: {
            var out: [raw.len]NestedModule = undefined;
            for (raw, 0..) |entry, i| {
                const field_name = entry.attr_name[0..entry.attr_name.len];
                const full_name = fmt.comptimePrint("{s}.{s}", .{ parent_name, field_name });
                out[i] = .{
                    .attr_name = entry.attr_name,
                    .module = finalizeSubmodule(full_name, entry.sub),
                };
            }
            break :blk out;
        };
    };
    return &Holder.defs;
}

fn buildClassDefs(
    comptime module_name: []const u8,
    comptime types: anytype,
) [classCount(types)]PyClass {
    const info = @typeInfo(@TypeOf(types));
    if (info != .@"struct") {
        @compileError("types must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]PyClass = undefined;

    inline for (field_names, 0..) |field_name, i| {
        const class_def = resolveClass(@field(types, field_name));
        defs[i] = qualifyClass(module_name, class_def);
    }

    return defs;
}

fn buildRawClassDefs(comptime types: anytype) [classCount(types)]PyClass {
    const info = @typeInfo(@TypeOf(types));
    if (info != .@"struct") {
        @compileError("types must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]PyClass = undefined;

    inline for (field_names, 0..) |field_name, i| {
        defs[i] = resolveClass(@field(types, field_name));
    }

    return defs;
}

fn qualifyClassDefs(
    comptime module_name: []const u8,
    comptime defs: []const PyClass,
) []const PyClass {
    const Holder = struct {
        const values: [defs.len]PyClass = blk: {
            var out: [defs.len]PyClass = undefined;
            for (defs, 0..) |def, i| out[i] = qualifyClass(module_name, def);
            break :blk out;
        };
    };
    return &Holder.values;
}

fn resolveClass(comptime value: anytype) PyClass {
    const ValueType = @TypeOf(value);
    if (ValueType == PyClass) return value;
    if (ValueType == type and @hasDecl(value, "class")) {
        const class_def = value.class;
        if (@TypeOf(class_def) == PyClass) return class_def;
    }
    @compileError("withTypes expects class definitions from py.Class/py.BaseClass");
}

fn buildClassStubs(comptime types: anytype) [classCount(types)]stubgen.Class {
    const info = @typeInfo(@TypeOf(types));
    if (info != .@"struct") {
        @compileError("types must be a struct literal");
    }
    const field_names = info.@"struct".field_names;
    var defs: [field_names.len]stubgen.Class = undefined;
    inline for (field_names, 0..) |field_name, i| {
        const value = @field(types, field_name);
        const class_def = resolveClass(value);
        defs[i] = resolveClassStub(value, class_def);
    }
    return defs;
}

fn resolveClassStub(comptime value: anytype, comptime class_def: PyClass) stubgen.Class {
    const ValueType = @TypeOf(value);
    if (ValueType == type and @hasDecl(value, "stub_class")) {
        const meta = value.stub_class;
        if (@TypeOf(meta) == stubgen.Class) return meta;
    }
    return .{
        .name = class_def.attr_name[0..class_def.attr_name.len],
        .doc = if (class_def.doc) |doc| doc[0..doc.len] else "",
        .members = &.{},
    };
}

fn classCount(comptime types: anytype) usize {
    const info = @typeInfo(@TypeOf(types));
    if (info != .@"struct") {
        @compileError("types must be a struct literal");
    }
    return info.@"struct".field_names.len;
}

fn qualifyClass(comptime module_name: []const u8, comptime class_def: PyClass) PyClass {
    const raw_name = class_def.name[0..class_def.name.len];
    const full_name = if (mem.findScalarLast(u8, raw_name, '.')) |idx| blk: {
        const prefix = raw_name[0..idx];
        if (!mem.eql(u8, prefix, module_name)) {
            @compileError(fmt.comptimePrint(
                "class name '{s}' must match module '{s}'",
                .{ raw_name, module_name },
            ));
        }
        break :blk class_def.name;
    } else fmt.comptimePrint("{s}.{s}", .{ module_name, raw_name });

    var result = class_def;
    result.name = full_name;
    return result;
}

fn shortTypeName(comptime name: [:0]const u8) [:0]const u8 {
    const plain = name[0..name.len];
    if (mem.findScalarLast(u8, plain, '.')) |idx| {
        if (idx + 1 >= plain.len) {
            @compileError("class name cannot end with '.'");
        }
        return cstr(plain[idx + 1 ..]);
    }
    return name;
}

fn setTypeModule(type_obj: *c.PyObject, module_name: []const u8) PyError!void {
    const mod_obj = try PyUnicode.fromSlice(module_name);
    defer PyObject.decRef(mod_obj);
    try PyObject.setAttrString(type_obj, cstr("__module__"), mod_obj);
}

test "module slots include multiple interpreter support when headers expose it" {
    const slots = moduleSlots();
    if (comptime ffi.has_multiple_interpreters_slot) {
        try std.testing.expectEqual(@as(usize, 3), slots.len);
        try std.testing.expectEqual(@as(c_int, c.Py_mod_exec), slots[0].slot);
        try std.testing.expectEqual(@as(c_int, c.Py_mod_multiple_interpreters), slots[1].slot);
        try std.testing.expectEqual(multipleInterpretersSlotValue(), slots[1].value);
        try std.testing.expectEqual(@as(c_int, 0), slots[2].slot);
    } else {
        try std.testing.expectEqual(@as(usize, 2), slots.len);
        try std.testing.expectEqual(@as(c_int, c.Py_mod_exec), slots[0].slot);
        try std.testing.expectEqual(@as(c_int, 0), slots[1].slot);
    }
}

test "traverse hook forms validate for payloads and module state" {
    const Raw = struct {
        const Self = @This();
        fn traverse(_: *Self, _: VisitProc, _: VisitArg) c_int {
            return 0;
        }
        fn clear(_: *Self) void {}
    };
    const BoolVisitor = struct {
        const Self = @This();
        fn traverse(_: *Self, _: Visitor) bool {
            return true;
        }
        fn clear(_: *Self) void {}
    };
    const ErrorVisitor = struct {
        const Self = @This();
        fn traverse(_: *Self, _: Visitor) py_types.VisitError!void {}
        fn clear(_: *Self) void {}
    };
    const InferredErrorVisitor = struct {
        const Self = @This();
        fn traverse(_: *Self, _: Visitor) !void {}
        fn clear(_: *Self) void {}
    };

    try std.testing.expectEqual(TraverseHookKind.raw, comptime payloadHooks(Raw).traverse_kind);
    try std.testing.expectEqual(
        TraverseHookKind.visitor_bool,
        comptime payloadHooks(BoolVisitor).traverse_kind,
    );
    try std.testing.expectEqual(
        TraverseHookKind.visitor_error,
        comptime payloadHooks(ErrorVisitor).traverse_kind,
    );
    try std.testing.expectEqual(
        TraverseHookKind.visitor_error,
        comptime payloadHooks(InferredErrorVisitor).traverse_kind,
    );
    try std.testing.expectEqual(TraverseHookKind.raw, comptime stateHooks(Raw).traverse_kind);
    try std.testing.expectEqual(
        TraverseHookKind.visitor_bool,
        comptime stateHooks(BoolVisitor).traverse_kind,
    );
    try std.testing.expectEqual(
        TraverseHookKind.visitor_error,
        comptime stateHooks(ErrorVisitor).traverse_kind,
    );
    try std.testing.expectEqual(
        TraverseHookKind.visitor_error,
        comptime stateHooks(InferredErrorVisitor).traverse_kind,
    );
}

test "callTraverseHook maps bool and error results to visit status" {
    const RawFail = struct {
        const Self = @This();
        fn traverse(_: *Self, _: VisitProc, _: VisitArg) c_int {
            return 5;
        }
        fn clear(_: *Self) void {}
    };
    const BoolFail = struct {
        const Self = @This();
        result: bool = false,
        fn traverse(self: *Self, _: Visitor) bool {
            return self.result;
        }
        fn clear(_: *Self) void {}
    };
    const ErrorFail = struct {
        const Self = @This();
        should_fail: bool = false,
        fn traverse(self: *Self, _: Visitor) py_types.VisitError!void {
            if (self.should_fail) return error.VisitFailed;
        }
        fn clear(_: *Self) void {}
    };

    var raw_state: RawFail = .{};
    try std.testing.expectEqual(
        @as(c_int, 5),
        callTraverseHook(RawFail, .raw, &raw_state, null, null),
    );

    var bool_state: BoolFail = .{ .result = false };
    try std.testing.expectEqual(
        @as(c_int, 1),
        callTraverseHook(BoolFail, .visitor_bool, &bool_state, null, null),
    );
    bool_state.result = true;
    try std.testing.expectEqual(
        @as(c_int, 0),
        callTraverseHook(BoolFail, .visitor_bool, &bool_state, null, null),
    );

    var err_state: ErrorFail = .{ .should_fail = false };
    try std.testing.expectEqual(
        @as(c_int, 0),
        callTraverseHook(ErrorFail, .visitor_error, &err_state, null, null),
    );
    err_state.should_fail = true;
    try std.testing.expectEqual(
        @as(c_int, 1),
        callTraverseHook(ErrorFail, .visitor_error, &err_state, null, null),
    );
}
