const std = @import("std");
const builtin = std.builtin;
const fmt = std.fmt;
const mem = std.mem;
const meta = std.meta;

const errors = @import("errors.zig");
const PyError = errors.PyError;
const ffi = @import("ffi.zig");
const c = ffi.c;
const cPtr = ffi.cPtr;
const cstr = ffi.cstr;
const PyBool = ffi.PyBool;
const PyDict = ffi.PyDict;
const PyErr = ffi.PyErr;
const PyFloat = ffi.PyFloat;
const PyLong = ffi.PyLong;
const pyNoneOwned = ffi.pyNoneOwned;
const pyNotImplementedOwned = ffi.pyNotImplementedOwned;
const PyObject = ffi.PyObject;
const PyTuple = ffi.PyTuple;
const PyUnicode = ffi.PyUnicode;
const types = @import("types.zig");
const fromPy = types.fromPy;
const isOptionalType = types.isOptionalType;
const Object = types.Object;
const toPy = types.toPy;

/// Kinds of Python method bindings.
pub const MethodKind = enum {
    function,
    instance,
    classmethod,
    staticmethod,

    pub fn includesSelf(kind: MethodKind) bool {
        return switch (kind) {
            .instance, .classmethod => true,
            .function, .staticmethod => false,
        };
    }
};

/// How the return value of a bound function is converted to Python.
const CallMode = enum {
    /// Standard Python return conversion (`?T` maps to `T` or `None`).
    python,
    /// Rich comparison conversion (`?bool` maps `null` to `NotImplemented`).
    compare,
};

/// A Python default value for a bound method parameter.
///
/// Create one with `default` (re-exported as `py.default`) and pass a trailing
/// array through `MethodOptions.defaults`. Supported comptime values are
/// `null` (Python `None`), booleans, signed and unsigned integers, floats, and
/// string slices.
pub const DefaultValue = union(enum) {
    none,
    boolean: bool,
    int: i64,
    uint: u64,
    float: f64,
    string: []const u8,

    /// Materialize this default as a new Python reference.
    fn toPyObject(self: DefaultValue) PyError!*c.PyObject {
        return switch (self) {
            .none => pyNoneOwned(),
            .boolean => |value| PyBool.fromBool(value),
            .int => |value| PyLong.fromLongLong(value),
            .uint => |value| PyLong.fromUnsignedLongLong(value),
            .float => |value| PyFloat.fromDouble(value),
            .string => |value| PyUnicode.fromSlice(value),
        };
    }
};

/// Create a default value for a bound method parameter.
///
/// `value` must be comptime-known: `null`, a bool, a signed or unsigned
/// integer, a float, or a string slice/literal. For example:
///
/// ```zig
/// .defaults = &.{ py.default("fallback"), py.default(3) }
/// ```
pub fn default(value: anytype) DefaultValue {
    const T = @TypeOf(value);
    if (T == DefaultValue) return value;
    return switch (@typeInfo(T)) {
        .null => .none,
        .bool => .{ .boolean = value },
        .int => |info| switch (info.signedness) {
            .signed => .{ .int = @intCast(value) },
            .unsigned => .{ .uint = @intCast(value) },
        },
        .comptime_int => blk: {
            if (value < 0) {
                if (value < std.math.minInt(i64)) {
                    @compileError("default integer value is out of range for i64");
                }
                break :blk .{ .int = @intCast(value) };
            }
            if (value <= std.math.maxInt(i64)) {
                break :blk .{ .int = @intCast(value) };
            }
            if (value <= std.math.maxInt(u64)) {
                break :blk .{ .uint = @intCast(value) };
            }
            @compileError("default integer value is out of range for u64");
        },
        .float => .{ .float = @floatCast(value) },
        .comptime_float => .{ .float = @floatCast(value) },
        .optional => if (value) |inner| default(inner) else .none,
        .pointer => |ptr| switch (ptr.size) {
            .slice => if (ptr.child == u8)
                .{ .string = value }
            else
                @compileError("default string values must be byte slices"),
            .one => blk: {
                const child = @typeInfo(ptr.child);
                if (child == .array and child.array.child == u8) {
                    break :blk .{ .string = value[0..value.len] };
                }
                @compileError(fmt.comptimePrint(
                    "unsupported default value type: {s}",
                    .{@typeName(T)},
                ));
            },
            else => @compileError(fmt.comptimePrint(
                "unsupported default value type: {s}",
                .{@typeName(T)},
            )),
        },
        else => @compileError(fmt.comptimePrint(
            "unsupported default value type: {s}",
            .{@typeName(T)},
        )),
    };
}

/// Options for configuring a Python method binding.
pub const MethodOptions = struct {
    name: ?[:0]const u8 = null,
    doc: ?[:0]const u8 = null,
    args: ?[]const [:0]const u8 = null,
    /// Default values for trailing parameters, excluding `self`/`cls`.
    /// The array maps to the last `defaults.len` parameters.
    defaults: ?[]const DefaultValue = null,

    pub const init: MethodOptions = .{};
};

/// Wrap a Zig function as a Python function.
pub fn function(
    comptime func: anytype,
    comptime options: MethodOptions,
) MethodSpec(@TypeOf(func), .function) {
    return .{
        .func = func,
        .options = options,
    };
}

/// Wrap a Zig function as a Python instance method.
pub fn method(
    comptime func: anytype,
    comptime options: MethodOptions,
) MethodSpec(@TypeOf(func), .instance) {
    return .{
        .func = func,
        .options = options,
    };
}

/// Wrap a Zig function as a Python classmethod.
pub fn classmethod(
    comptime func: anytype,
    comptime options: MethodOptions,
) MethodSpec(@TypeOf(func), .classmethod) {
    return .{
        .func = func,
        .options = options,
    };
}

/// Wrap a Zig function as a Python staticmethod.
pub fn staticmethod(
    comptime func: anytype,
    comptime options: MethodOptions,
) MethodSpec(@TypeOf(func), .staticmethod) {
    return .{
        .func = func,
        .options = options,
    };
}

fn MethodSpec(comptime Func: type, comptime method_kind: MethodKind) type {
    return struct {
        pub const is_method_spec = true;
        pub const kind = method_kind;
        func: Func,
        options: MethodOptions = .init,
    };
}

/// Property descriptor specification created with `property`.
pub const PropertySpec = struct {
    pub const is_property_spec = true;

    doc: ?[:0]const u8 = null,
    get: c.getter = null,
    set: c.setter = null,
};

/// Define a Python property (getset descriptor) for a class methods struct.
///
/// At least one of `get`, `set`, or `del` must be provided. All handlers must
/// be instance methods created with `py.method`. Assigning to a property
/// without a setter and deleting one without a deleter both raise
/// `AttributeError`.
pub fn property(comptime options: anytype) PropertySpec {
    const Options = @TypeOf(options);
    const info = @typeInfo(Options);
    if (info != .@"struct") {
        @compileError("property options must be a struct literal");
    }

    inline for (info.@"struct".field_names) |field_name| {
        if (!mem.eql(u8, field_name, "doc") and
            !mem.eql(u8, field_name, "get") and
            !mem.eql(u8, field_name, "set") and
            !mem.eql(u8, field_name, "del"))
        {
            @compileError(fmt.comptimePrint(
                "unknown property option '{s}'",
                .{field_name},
            ));
        }
    }

    const OptionsSpecs = struct {
        pub const get = if (@hasField(Options, "get")) options.get else null;
        pub const set = if (@hasField(Options, "set")) options.set else null;
        pub const del = if (@hasField(Options, "del")) options.del else null;
    };

    const has_get = comptime !isNullOption(OptionsSpecs.get);
    const has_set = comptime !isNullOption(OptionsSpecs.set);
    const has_del = comptime !isNullOption(OptionsSpecs.del);
    if (!has_get and !has_set and !has_del) {
        @compileError("property requires at least one of get, set, or del");
    }

    var spec: PropertySpec = .{};
    if (@hasField(Options, "doc")) {
        spec.doc = options.doc;
    }
    if (has_get) {
        spec.get = propertyGetterFromSpec(OptionsSpecs.get, "<property get>");
    }
    if (has_set or has_del) {
        spec.set = propertySetterFromSpecs(OptionsSpecs);
    }
    return spec;
}

fn isNullOption(comptime value: anytype) bool {
    return switch (@typeInfo(@TypeOf(value))) {
        .null => true,
        .optional => value == null,
        else => false,
    };
}

fn propertyGetterFromSpec(comptime spec: anytype, comptime name: []const u8) c.getter {
    if (!hasSpec(spec)) {
        @compileError(fmt.comptimePrint("{s} must be defined with alloconda.method", .{name}));
    }
    const Func = @TypeOf(spec.func);
    const kind = @TypeOf(spec).kind;
    validateUnarySpec(Func, kind, spec, name);

    const Wrapper = struct {
        fn call(self: ?*c.PyObject, _: ?*anyopaque) callconv(.c) ?*c.PyObject {
            return callSlotUnary(spec.func, self) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
    return @ptrCast(&Wrapper.call);
}

fn propertySetterFromSpecs(comptime Specs: type) c.setter {
    const has_set = comptime !isNullOption(Specs.set);
    const has_del = comptime !isNullOption(Specs.del);

    if (has_set) {
        if (!comptime hasSpec(Specs.set)) {
            @compileError("property set must be defined with alloconda.method");
        }
        const spec = Specs.set;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "<property set>");
    }
    if (has_del) {
        if (!comptime hasSpec(Specs.del)) {
            @compileError("property del must be defined with alloconda.method");
        }
        const spec = Specs.del;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "<property del>");
    }

    const Wrapper = struct {
        fn call(
            self: ?*c.PyObject,
            value: ?*c.PyObject,
            _: ?*anyopaque,
        ) callconv(.c) c_int {
            if (value == null) {
                if (comptime has_del) {
                    const result = callSlotUnary(Specs.del.func, self) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    if (result) |obj| PyObject.decRef(obj);
                    return 0;
                }
                errors.setError(.AttributeError, "attribute cannot be deleted");
                return -1;
            }

            if (comptime has_set) {
                const result = callSlotBinary(Specs.set.func, self, value) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                if (result) |obj| PyObject.decRef(obj);
                return 0;
            }

            errors.setError(.AttributeError, "attribute is not writable");
            return -1;
        }
    };
    return @ptrCast(&Wrapper.call);
}

/// Build an array of PyMethodDef from a struct of methods.
/// Property specs in the struct are skipped; they are emitted as getset slots.
pub fn buildMethodDefs(comptime methods: anytype) [methodCount(methods) + 1]c.PyMethodDef {
    @setEvalBranchQuota(100000);
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }

    const field_names = info.@"struct".field_names;
    var defs: [methodCount(methods) + 1]c.PyMethodDef = undefined;
    var index: usize = 0;

    inline for (field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime isPropertySpec(spec)) continue;
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        defs[index] = buildMethodDef(Func, field_name, kind, spec);
        index += 1;
    }

    defs[index] = .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null };
    return defs;
}

/// Return true if a methods-struct field is a property spec.
pub fn isPropertySpec(comptime value: anytype) bool {
    const info = @typeInfo(@TypeOf(value));
    return info == .@"struct" and @hasDecl(@TypeOf(value), "is_property_spec");
}

/// Return the number of property specs in a methods struct.
pub fn propertyCount(comptime methods: anytype) usize {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    var count: usize = 0;
    inline for (info.@"struct".field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime isPropertySpec(spec)) count += 1;
    }
    return count;
}

/// Build a tp_call slot for a __call__ method spec.
pub fn callSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
) ?*anyopaque {
    if (kind != .instance) {
        @compileError("__call__ must be defined with alloconda.method");
    }

    const func = spec.func;
    const options = spec.options;
    validateArgNames(func, options.args, kind, null);
    validateDefaultsFor(func, options.defaults, kind, options.args, options.name orelse "__call__");

    const Wrapper = CallWrapperType(func, options.args, options.defaults, true);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_new slot for a __new__ method spec.
pub fn newSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
) ?*anyopaque {
    validateNewSpec(Func, kind, spec, "__new__");
    const Wrapper = NewWrapperType(spec.func, spec.options.args, spec.options.defaults);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_finalize/tp_del slot for a __del__ method spec.
pub fn delSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, "__del__");
    const Wrapper = DelWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_init slot for a __init__ method spec.
pub fn initSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
) ?*anyopaque {
    validateInitSpec(Func, kind, spec, "__init__");
    const Wrapper = InitWrapperType(spec.func, spec.options.args, spec.options.defaults);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_getattro slot from __getattribute__/__getattr__ specs.
pub fn getAttrSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.getattribute) or hasSpec(Specs.getattr);
    if (!has_any) return null;
    validateGetAttrSpecs(Specs);
    const Wrapper = GetAttrWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_setattro slot from __setattr__/__delattr__ specs.
pub fn setAttrSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateSetAttrSpecs(Specs);
    const Wrapper = SetAttrWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_descr_get slot for a __get__ method spec.
pub fn descrGetSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateTernarySpec(Func, kind, spec, name);
    const Wrapper = DescrGetWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_descr_set slot from __set__/__delete__ specs.
pub fn descrSetSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateDescrSpecs(Specs);
    const Wrapper = DescrSetWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a unary slot (self) that returns a Python object.
pub fn unarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = UnaryWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a binary slot (self, arg) that returns a Python object.
pub fn binarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = BinaryWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __len__-style slot (self) that returns Py_ssize_t.
pub fn lenSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = LenWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __hash__-style slot (self) that returns Py_hash_t.
pub fn hashSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = HashWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __bool__-style slot (self) that returns c_int.
pub fn boolSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = BoolWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __contains__-style slot (self, value) that returns c_int.
pub fn boolBinarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = BoolBinaryWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a ternary slot (self, arg0, arg1) that returns a Python object.
pub fn powSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateTernarySpec(Func, kind, spec, name);
    const Wrapper = PowWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence item slot (self, index) that returns a Python object.
pub fn seqItemSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = SeqItemWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence repeat slot (self, count) that returns a Python object.
pub fn seqRepeatSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = SeqRepeatWrapperType(spec.func);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence assign slot (self, index, value) for set/del.
pub fn seqAssItemSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateSequenceSpecs(Specs);
    const Wrapper = SeqAssItemWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_richcompare slot from a set of comparison method specs.
pub fn richCompareSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.eq) or hasSpec(Specs.ne) or hasSpec(Specs.lt) or
        hasSpec(Specs.le) or hasSpec(Specs.gt) or hasSpec(Specs.ge);
    if (!has_any) return null;
    validateCompareSpecs(Specs);
    const Wrapper = RichCompareWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

fn buildBinarySlot(comptime Specs: type, comptime decl: []const u8, comptime name: []const u8) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return binarySlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name);
}

fn buildUnarySlot(comptime Specs: type, comptime decl: []const u8, comptime name: []const u8) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return unarySlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name);
}

fn buildPowSlot(comptime Specs: type, comptime decl: []const u8, comptime name: []const u8) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return powSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name);
}

fn buildBoolSlot(comptime Specs: type, comptime decl: []const u8, comptime name: []const u8) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return boolSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name);
}

fn buildLenSlot(comptime Specs: type, comptime decl: []const u8, comptime name: []const u8) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return lenSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name);
}

pub const MappingSlots = struct {
    length: ?*anyopaque = null,
    subscript: ?*anyopaque = null,
    ass_subscript: ?*anyopaque = null,
};

pub const NumberSlots = struct {
    add: ?*anyopaque = null,
    sub: ?*anyopaque = null,
    mul: ?*anyopaque = null,
    truediv: ?*anyopaque = null,
    floordiv: ?*anyopaque = null,
    mod: ?*anyopaque = null,
    pow: ?*anyopaque = null,
    divmod: ?*anyopaque = null,
    matmul: ?*anyopaque = null,
    neg: ?*anyopaque = null,
    pos: ?*anyopaque = null,
    abs: ?*anyopaque = null,
    invert: ?*anyopaque = null,
    and_op: ?*anyopaque = null,
    or_op: ?*anyopaque = null,
    xor_op: ?*anyopaque = null,
    lshift: ?*anyopaque = null,
    rshift: ?*anyopaque = null,
    as_int: ?*anyopaque = null,
    as_float: ?*anyopaque = null,
    as_index: ?*anyopaque = null,
    bool_slot: ?*anyopaque = null,
    inplace_add: ?*anyopaque = null,
    inplace_sub: ?*anyopaque = null,
    inplace_mul: ?*anyopaque = null,
    inplace_truediv: ?*anyopaque = null,
    inplace_floordiv: ?*anyopaque = null,
    inplace_mod: ?*anyopaque = null,
    inplace_pow: ?*anyopaque = null,
    inplace_and: ?*anyopaque = null,
    inplace_or: ?*anyopaque = null,
    inplace_xor: ?*anyopaque = null,
    inplace_lshift: ?*anyopaque = null,
    inplace_rshift: ?*anyopaque = null,
    inplace_matmul: ?*anyopaque = null,
};

/// Build mapping slots from subscript specs.
pub fn mappingSlotsFromSpecs(comptime Specs: type) MappingSlots {
    const has_any = comptime hasSpec(Specs.get) or hasSpec(Specs.set) or hasSpec(Specs.del) or
        hasSpec(Specs.len);
    if (!has_any) return .{};
    validateMappingSpecs(Specs);

    return .{
        .length = buildLenSlot(Specs, "len", "__len__"),
        .subscript = buildBinarySlot(Specs, "get", "__getitem__"),
        .ass_subscript = if (comptime hasSpec(Specs.set) or hasSpec(Specs.del))
            assSubscriptSlotFromSpecs(Specs)
        else
            null,
    };
}

/// Build number slots from arithmetic specs.
pub fn numberSlotsFromSpecs(comptime Specs: type) NumberSlots {
    const has_any = comptime hasSpec(Specs.add) or hasSpec(Specs.sub) or hasSpec(Specs.mul) or
        hasSpec(Specs.truediv) or hasSpec(Specs.floordiv) or hasSpec(Specs.mod) or
        hasSpec(Specs.pow) or hasSpec(Specs.divmod) or hasSpec(Specs.matmul) or
        hasSpec(Specs.neg) or hasSpec(Specs.pos) or hasSpec(Specs.abs) or
        hasSpec(Specs.invert) or hasSpec(Specs.and_op) or hasSpec(Specs.or_op) or
        hasSpec(Specs.xor_op) or hasSpec(Specs.lshift) or hasSpec(Specs.rshift) or
        hasSpec(Specs.as_int) or hasSpec(Specs.as_float) or hasSpec(Specs.as_index) or
        hasSpec(Specs.bool_method) or hasSpec(Specs.iadd) or hasSpec(Specs.isub) or
        hasSpec(Specs.imul) or hasSpec(Specs.itruediv) or hasSpec(Specs.ifloordiv) or
        hasSpec(Specs.imod) or hasSpec(Specs.ipow) or hasSpec(Specs.iand) or
        hasSpec(Specs.ior) or hasSpec(Specs.ixor) or hasSpec(Specs.ilshift) or
        hasSpec(Specs.irshift) or hasSpec(Specs.imatmul);
    if (!has_any) return .{};
    validateNumberSpecs(Specs);

    return .{
        .add = buildBinarySlot(Specs, "add", "__add__"),
        .sub = buildBinarySlot(Specs, "sub", "__sub__"),
        .mul = buildBinarySlot(Specs, "mul", "__mul__"),
        .truediv = buildBinarySlot(Specs, "truediv", "__truediv__"),
        .floordiv = buildBinarySlot(Specs, "floordiv", "__floordiv__"),
        .mod = buildBinarySlot(Specs, "mod", "__mod__"),
        .pow = buildPowSlot(Specs, "pow", "__pow__"),
        .divmod = buildBinarySlot(Specs, "divmod", "__divmod__"),
        .matmul = buildBinarySlot(Specs, "matmul", "__matmul__"),
        .neg = buildUnarySlot(Specs, "neg", "__neg__"),
        .pos = buildUnarySlot(Specs, "pos", "__pos__"),
        .abs = buildUnarySlot(Specs, "abs", "__abs__"),
        .invert = buildUnarySlot(Specs, "invert", "__invert__"),
        .and_op = buildBinarySlot(Specs, "and_op", "__and__"),
        .or_op = buildBinarySlot(Specs, "or_op", "__or__"),
        .xor_op = buildBinarySlot(Specs, "xor_op", "__xor__"),
        .lshift = buildBinarySlot(Specs, "lshift", "__lshift__"),
        .rshift = buildBinarySlot(Specs, "rshift", "__rshift__"),
        .as_int = buildUnarySlot(Specs, "as_int", "__int__"),
        .as_float = buildUnarySlot(Specs, "as_float", "__float__"),
        .as_index = buildUnarySlot(Specs, "as_index", "__index__"),
        .bool_slot = buildBoolSlot(Specs, "bool_method", "__bool__"),
        .inplace_add = buildBinarySlot(Specs, "iadd", "__iadd__"),
        .inplace_sub = buildBinarySlot(Specs, "isub", "__isub__"),
        .inplace_mul = buildBinarySlot(Specs, "imul", "__imul__"),
        .inplace_truediv = buildBinarySlot(Specs, "itruediv", "__itruediv__"),
        .inplace_floordiv = buildBinarySlot(Specs, "ifloordiv", "__ifloordiv__"),
        .inplace_mod = buildBinarySlot(Specs, "imod", "__imod__"),
        .inplace_pow = buildPowSlot(Specs, "ipow", "__ipow__"),
        .inplace_and = buildBinarySlot(Specs, "iand", "__iand__"),
        .inplace_or = buildBinarySlot(Specs, "ior", "__ior__"),
        .inplace_xor = buildBinarySlot(Specs, "ixor", "__ixor__"),
        .inplace_lshift = buildBinarySlot(Specs, "ilshift", "__ilshift__"),
        .inplace_rshift = buildBinarySlot(Specs, "irshift", "__irshift__"),
        .inplace_matmul = buildBinarySlot(Specs, "imatmul", "__imatmul__"),
    };
}

fn buildMethodDef(
    comptime Func: type,
    comptime field_name: []const u8,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
) c.PyMethodDef {
    const func = spec.func;
    const options = spec.options;
    if (@typeInfo(@TypeOf(func)) != .@"fn") {
        @compileError("method func must be a function");
    }

    const name = options.name orelse cstr(field_name);
    const include_self = kind.includesSelf();
    validateArgNames(func, options.args, kind, null);
    validateDefaultsFor(func, options.defaults, kind, options.args, name);
    const mode = comptime compareMethodMode(field_name);
    const Wrapper = WrapperType(func, options.args, options.defaults, include_self, mode);

    return .{
        .ml_name = name,
        .ml_meth = @ptrCast(&Wrapper.call),
        .ml_flags = methodFlags(func, options.args, kind),
        .ml_doc = cPtr(options.doc),
    };
}

fn CallWrapperType(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
    comptime include_self: bool,
) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            if (arg_names) |names| {
                return callImplKw(func, self, args, kwargs, names, include_self, defaults, .python) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            rejectUnexpectedKwargs(kwargs) catch |err| {
                errors.setPythonError(err);
                return null;
            };

            return callImpl(func, self, args, include_self, defaults, .python, null) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn WrapperType(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
    comptime include_self: bool,
    comptime mode: CallMode,
) type {
    const has_keywords = arg_names != null;
    if (has_keywords) {
        return struct {
            fn call(
                self: ?*c.PyObject,
                args: ?*c.PyObject,
                kwargs: ?*c.PyObject,
            ) callconv(.c) ?*c.PyObject {
                return callImplKw(func, self, args, kwargs, arg_names.?, include_self, defaults, mode) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }
        };
    }
    return struct {
        fn call(
            self: ?*c.PyObject,
            args: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            return callImpl(func, self, args, include_self, defaults, mode, null) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn InitWrapperType(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) c_int {
            const result = if (arg_names) |names|
                callImplKw(func, self, args, kwargs, names, true, defaults, .python) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                }
            else blk: {
                rejectUnexpectedKwargs(kwargs) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                break :blk callImpl(func, self, args, true, defaults, .python, null) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
            };

            const obj = result orelse return -1;
            defer PyObject.decRef(obj);
            if (obj != ffi.pyNone()) {
                errors.setError(.TypeError, "__init__() must return None");
                return -1;
            }
            return 0;
        }
    };
}

fn NewWrapperType(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
) type {
    return struct {
        fn call(
            type_obj: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            if (arg_names) |names| {
                return callImplKw(func, type_obj, args, kwargs, names, true, defaults, .python) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            rejectUnexpectedKwargs(kwargs) catch |err| {
                errors.setPythonError(err);
                return null;
            };

            return callImpl(func, type_obj, args, true, defaults, .python, null) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn tupleFromArgs(comptime N: usize, args: [N]?*c.PyObject) PyError!*c.PyObject {
    const tuple = try PyTuple.new(N);
    errdefer PyObject.decRef(tuple);

    inline for (args, 0..) |item, i| {
        const obj = item orelse return errors.raise(.TypeError, "missing argument");
        PyObject.incRef(obj);
        try PyTuple.setItem(tuple, i, obj);
    }

    return tuple;
}

fn tupleFromArgsAllowNulls(comptime N: usize, args: [N]?*c.PyObject) PyError!*c.PyObject {
    const tuple = try PyTuple.new(N);
    errdefer PyObject.decRef(tuple);

    inline for (args, 0..) |item, i| {
        if (item) |obj| {
            PyObject.incRef(obj);
            try PyTuple.setItem(tuple, i, obj);
        } else {
            const none_obj = pyNoneOwned();
            try PyTuple.setItem(tuple, i, none_obj);
        }
    }

    return tuple;
}

/// Call a unary slot (self) by forwarding to the Zig method (__repr__, __len__, etc.).
/// Python passes raw PyObject* slot arguments; we reuse the normal method dispatch.
fn callSlotUnary(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
) PyError!?*c.PyObject {
    return callImpl(func, self_obj, null, true, null, .python, 0);
}

/// Call a binary slot (self, arg) by packing args into a tuple and dispatching.
/// This matches slots like __add__, __getattr__, __contains__, etc.
fn callSlotBinary(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(1, .{arg0});
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, null, .python, 1);
}

/// Call a ternary slot (self, arg0, arg1) using a positional tuple.
/// Used for slots like __setitem__ and descriptor __set__.
fn callSlotTernary(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
    arg1: ?*c.PyObject,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(2, .{ arg0, arg1 });
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, null, .python, 2);
}

/// Call an index-based slot where Python passes a Py_ssize_t index.
/// We box the index into a Python int before dispatching to the Zig method.
fn callSlotBinaryIndex(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    index: c.Py_ssize_t,
) PyError!?*c.PyObject {
    var index_obj: ?*c.PyObject = try PyLong.fromLongLong(index);
    errdefer if (index_obj) |obj| PyObject.decRef(obj);

    const args_obj = try PyTuple.new(1);
    errdefer PyObject.decRef(args_obj);

    try PyTuple.setItem(args_obj, 0, index_obj.?);
    index_obj = null;

    return callImpl(func, self_obj, args_obj, true, null, .python, 1);
}

fn tupleFromIndexValue(
    index: c.Py_ssize_t,
    value: ?*c.PyObject,
) PyError!*c.PyObject {
    var index_obj: ?*c.PyObject = try PyLong.fromLongLong(index);
    errdefer if (index_obj) |obj| PyObject.decRef(obj);

    const count: usize = if (value == null) 1 else 2;
    const tuple = try PyTuple.new(count);
    errdefer PyObject.decRef(tuple);

    try PyTuple.setItem(tuple, 0, index_obj.?);
    index_obj = null;

    if (value) |item| {
        PyObject.incRef(item);
        try PyTuple.setItem(tuple, 1, item);
    }

    return tuple;
}

fn UnaryWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return callSlotUnary(func, self) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn BinaryWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject, arg: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return callSlotBinary(func, self, arg) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn LenWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c.Py_ssize_t {
            const result = callSlotUnary(func, self) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            const obj = result orelse return -1;
            defer PyObject.decRef(obj);

            const len = c.PyLong_AsSsize_t(obj);
            if (len < 0 and errors.errorOccurred()) return -1;
            if (len < 0) {
                errors.setError(.ValueError, "length must be non-negative");
                return -1;
            }
            return len;
        }
    };
}

fn HashWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c.Py_hash_t {
            const result = callSlotUnary(func, self) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            const obj = result orelse return -1;
            defer PyObject.decRef(obj);

            const value = c.PyLong_AsSsize_t(obj);
            if (value == -1 and errors.errorOccurred()) return -1;
            var hash_val: c.Py_hash_t = @intCast(value);
            if (hash_val == -1) hash_val = -2;
            return hash_val;
        }
    };
}

fn BoolWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c_int {
            const result = callSlotUnary(func, self) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            const obj = result orelse return -1;
            defer PyObject.decRef(obj);

            const is_true = PyObject.isTrue(obj) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            return if (is_true) 1 else 0;
        }
    };
}

fn BoolBinaryWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject, arg: ?*c.PyObject) callconv(.c) c_int {
            const result = callSlotBinary(func, self, arg) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            const obj = result orelse return -1;
            defer PyObject.decRef(obj);

            const is_true = PyObject.isTrue(obj) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            return if (is_true) 1 else 0;
        }
    };
}

fn DelWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) void {
            const result = callSlotUnary(func, self) catch |err| {
                errors.setPythonError(err);
                if (errors.errorOccurred()) {
                    PyErr.writeUnraisable(self orelse ffi.pyNone());
                }
                return;
            };
            if (result) |obj| PyObject.decRef(obj);
            if (errors.errorOccurred()) {
                PyErr.writeUnraisable(self orelse ffi.pyNone());
            }
        }
    };
}

fn SeqItemWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject, index: c.Py_ssize_t) callconv(.c) ?*c.PyObject {
            return callSlotBinaryIndex(func, self, index) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn SeqRepeatWrapperType(comptime func: anytype) type {
    return struct {
        fn call(self: ?*c.PyObject, count: c.Py_ssize_t) callconv(.c) ?*c.PyObject {
            return callSlotBinaryIndex(func, self, count) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn SeqAssItemWrapperType(comptime Specs: type) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            index: c.Py_ssize_t,
            value: ?*c.PyObject,
        ) callconv(.c) c_int {
            if (value) |val| {
                if (comptime hasSpec(Specs.set)) {
                    const spec = Specs.set;
                    const func = spec.func;
                    const args_obj = tupleFromIndexValue(index, val) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    defer PyObject.decRef(args_obj);
                    const result = callImpl(func, self, args_obj, true, null, .python, 2) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    if (result) |obj| PyObject.decRef(obj);
                    return 0;
                }
                errors.setError(.TypeError, "item assignment not supported");
                return -1;
            }

            if (comptime hasSpec(Specs.del)) {
                const spec = Specs.del;
                const func = spec.func;
                const args_obj = tupleFromIndexValue(index, null) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                defer PyObject.decRef(args_obj);
                const result = callImpl(func, self, args_obj, true, null, .python, 1) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                if (result) |obj| PyObject.decRef(obj);
                return 0;
            }

            errors.setError(.TypeError, "item deletion not supported");
            return -1;
        }
    };
}

fn tupleFromArgsAllowNoneLast(arg0: ?*c.PyObject, arg1: ?*c.PyObject) PyError!*c.PyObject {
    const first = arg0 orelse return errors.raise(.TypeError, "missing argument");
    const tuple = try PyTuple.new(2);
    errdefer PyObject.decRef(tuple);

    PyObject.incRef(first);
    try PyTuple.setItem(tuple, 0, first);

    if (arg1) |obj| {
        PyObject.incRef(obj);
        try PyTuple.setItem(tuple, 1, obj);
    } else {
        const none_obj = pyNoneOwned();
        try PyTuple.setItem(tuple, 1, none_obj);
    }

    return tuple;
}

/// Call the pow slot (self, exp, mod) where mod may be NULL; map NULL to None.
fn callSlotPow(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
    arg1: ?*c.PyObject,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgsAllowNoneLast(arg0, arg1);
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, null, .python, 2);
}

fn PowWrapperType(comptime func: anytype) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            arg0: ?*c.PyObject,
            arg1: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            return callSlotPow(func, self, arg0, arg1) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn returnNotImplemented() ?*c.PyObject {
    return pyNotImplementedOwned();
}

/// Call a rich comparison handler, mapping a null `?bool` result to Python
/// `NotImplemented` during return conversion.
fn callSlotCompare(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(1, .{arg0});
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, null, .compare, 1);
}

fn RichCompareWrapperType(comptime Specs: type) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            other: ?*c.PyObject,
            op: c_int,
        ) callconv(.c) ?*c.PyObject {
            return switch (op) {
                c.Py_EQ => compareCall(Specs.eq, self, other),
                c.Py_NE => compareCall(Specs.ne, self, other),
                c.Py_LT => compareCall(Specs.lt, self, other),
                c.Py_LE => compareCall(Specs.le, self, other),
                c.Py_GT => compareCall(Specs.gt, self, other),
                c.Py_GE => compareCall(Specs.ge, self, other),
                else => returnNotImplemented(),
            };
        }
    };
}

fn compareCall(
    comptime spec: anytype,
    self_obj: ?*c.PyObject,
    other_obj: ?*c.PyObject,
) ?*c.PyObject {
    if (comptime !hasSpec(spec)) return returnNotImplemented();
    const func = spec.func;
    return callSlotCompare(func, self_obj, other_obj) catch |err| {
        errors.setPythonError(err);
        return null;
    };
}

fn AssSubscriptWrapperType(comptime Specs: type) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            key: ?*c.PyObject,
            value: ?*c.PyObject,
        ) callconv(.c) c_int {
            if (value) |val| {
                if (comptime hasSpec(Specs.set)) {
                    const spec = Specs.set;
                    const func = spec.func;
                    const result = callSlotTernary(func, self, key, val) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    if (result) |obj| PyObject.decRef(obj);
                    return 0;
                }
                errors.setError(.TypeError, "item assignment not supported");
                return -1;
            }

            if (comptime hasSpec(Specs.del)) {
                const spec = Specs.del;
                const func = spec.func;
                const result = callSlotBinary(func, self, key) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                if (result) |obj| PyObject.decRef(obj);
                return 0;
            }

            errors.setError(.TypeError, "item deletion not supported");
            return -1;
        }
    };
}

fn GetAttrWrapperType(comptime Specs: type) type {
    return struct {
        fn call(self: ?*c.PyObject, name: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            if (comptime hasSpec(Specs.getattribute)) {
                const spec = Specs.getattribute;
                const result = callSlotBinary(spec.func, self, name) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
                if (result) |obj| return obj;
                if (comptime hasSpec(Specs.getattr)) {
                    if (PyErr.exceptionMatches(.AttributeError)) {
                        PyErr.clear();
                        return callSlotBinary(Specs.getattr.func, self, name) catch |err| {
                            errors.setPythonError(err);
                            return null;
                        };
                    }
                }
                return null;
            }

            if (comptime hasSpec(Specs.getattr)) {
                const self_ptr = self orelse {
                    errors.setError(.TypeError, "missing self");
                    return null;
                };
                const name_ptr = name orelse {
                    errors.setError(.TypeError, "missing attribute name");
                    return null;
                };
                const self_obj: Object = .borrowed(self_ptr);
                const name_obj: Object = .borrowed(name_ptr);
                const result = self_obj.genericGetAttr(name_obj) catch {
                    if (PyErr.exceptionMatches(.AttributeError)) {
                        PyErr.clear();
                        return callSlotBinary(Specs.getattr.func, self, name) catch |err| {
                            errors.setPythonError(err);
                            return null;
                        };
                    }
                    return null;
                };
                return result.ptr;
            }

            return null;
        }
    };
}

fn SetAttrWrapperType(comptime Specs: type) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            name: ?*c.PyObject,
            value: ?*c.PyObject,
        ) callconv(.c) c_int {
            if (value) |val| {
                if (comptime hasSpec(Specs.set)) {
                    const spec = Specs.set;
                    const func = spec.func;
                    const result = callSlotTernary(func, self, name, val) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    if (result) |obj| PyObject.decRef(obj);
                    return 0;
                }
                const self_ptr = self orelse {
                    errors.setError(.TypeError, "missing self");
                    return -1;
                };
                const name_ptr = name orelse {
                    errors.setError(.TypeError, "missing attribute name");
                    return -1;
                };
                const self_obj: Object = .borrowed(self_ptr);
                const name_obj: Object = .borrowed(name_ptr);
                const value_obj: Object = .borrowed(val);
                self_obj.genericSetAttr(name_obj, value_obj) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                return 0;
            }

            if (comptime hasSpec(Specs.del)) {
                const spec = Specs.del;
                const func = spec.func;
                const result = callSlotBinary(func, self, name) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                if (result) |obj| PyObject.decRef(obj);
                return 0;
            }

            const self_ptr = self orelse {
                errors.setError(.TypeError, "missing self");
                return -1;
            };
            const name_ptr = name orelse {
                errors.setError(.TypeError, "missing attribute name");
                return -1;
            };
            const self_obj: Object = .borrowed(self_ptr);
            const name_obj: Object = .borrowed(name_ptr);
            self_obj.genericDelAttr(name_obj) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            return 0;
        }
    };
}

fn DescrGetWrapperType(comptime func: anytype) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            obj: ?*c.PyObject,
            type_obj: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            const args_obj = tupleFromArgsAllowNulls(2, .{ obj, type_obj }) catch |err| {
                errors.setPythonError(err);
                return null;
            };
            defer PyObject.decRef(args_obj);
            return callImpl(func, self, args_obj, true, null, .python, 2) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn DescrSetWrapperType(comptime Specs: type) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            obj: ?*c.PyObject,
            value: ?*c.PyObject,
        ) callconv(.c) c_int {
            if (value) |val| {
                if (comptime hasSpec(Specs.set)) {
                    const spec = Specs.set;
                    const func = spec.func;
                    const args_obj = tupleFromArgsAllowNulls(2, .{ obj, val }) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    defer PyObject.decRef(args_obj);
                    const result = callImpl(func, self, args_obj, true, null, .python, 2) catch |err| {
                        errors.setPythonError(err);
                        return -1;
                    };
                    if (result) |obj_result| PyObject.decRef(obj_result);
                    return 0;
                }
                errors.setError(.TypeError, "descriptor assignment not supported");
                return -1;
            }

            if (comptime hasSpec(Specs.del)) {
                const spec = Specs.del;
                const func = spec.func;
                const args_obj = tupleFromArgsAllowNulls(1, .{obj}) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                defer PyObject.decRef(args_obj);
                const result = callImpl(func, self, args_obj, true, null, .python, 1) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                if (result) |obj_result| PyObject.decRef(obj_result);
                return 0;
            }

            errors.setError(.TypeError, "descriptor deletion not supported");
            return -1;
        }
    };
}

fn assSubscriptSlotFromSpecs(comptime Specs: type) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    const Wrapper = AssSubscriptWrapperType(Specs);
    return @ptrCast(@constCast(&Wrapper.call));
}

fn methodFlags(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime kind: MethodKind,
) c_int {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const hidden = comptime receiverInfo(func, kind, arg_names, null).hidden;
    const arg_count = fn_info.param_types.len - hidden;
    const base = if (arg_count == 0 and arg_names == null) c.METH_NOARGS else c.METH_VARARGS;
    var flags: c_int = if (arg_names == null) base else base | c.METH_KEYWORDS;
    switch (kind) {
        .classmethod => flags |= c.METH_CLASS,
        .staticmethod => flags |= c.METH_STATIC,
        else => {},
    }
    return flags;
}

fn callImpl(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    args: ?*c.PyObject,
    comptime include_self: bool,
    comptime defaults: ?[]const DefaultValue,
    comptime mode: CallMode,
    comptime fixed_visible: ?usize,
) PyError!?*c.PyObject {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = fn_info.param_types;

    const param_type_list = comptime paramTypes(params);
    const arg_offset = comptime if (fixed_visible) |visible|
        hiddenReceiverCountForArity(func, include_self, null, visible)
    else
        hiddenReceiverCount(func, include_self, null);
    const arg_count = params.len - arg_offset;

    if (arg_count == 0) {
        var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
        try assignReceiver(func, include_self, arg_offset == 2, self_obj, &tuple);
        return callAndConvert(func, tuple, mode);
    }

    const arg_type_list = comptime argTypes(param_type_list, arg_offset);
    const min_args = comptime requiredArgCount(arg_type_list, defaults);
    const max_args = arg_type_list.len;
    const defaults_len = comptime defaultsCount(defaults);
    const first_default = max_args - defaults_len;

    const args_obj = args;
    const got: usize = if (args_obj) |obj| try PyTuple.size(obj) else 0;

    if (got < min_args or got > max_args) {
        return setArgCountError(min_args, max_args, got);
    }

    var default_objs: [defaults_len]?*c.PyObject = undefined;
    inline for (&default_objs) |*slot| slot.* = null;
    defer {
        inline for (&default_objs) |*slot| {
            if (slot.*) |obj| PyObject.decRef(obj);
        }
    }

    var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
    try assignReceiver(func, include_self, arg_offset == 2, self_obj, &tuple);

    inline for (arg_type_list, 0..) |T, i| {
        const param_index = i + arg_offset;
        if (i < got) {
            const item = try PyTuple.getItem(args_obj.?, i);
            const value = try fromPy(T, item);
            tuple[param_index] = value;
        } else if (comptime hasDefault(defaults, arg_count, i)) {
            const default_value = comptime defaultForParam(defaults, arg_count, i).?;
            const default_obj = try default_value.toPyObject();
            default_objs[i - first_default] = default_obj;
            tuple[param_index] = try fromPy(T, default_obj);
        } else if (comptime isOptionalType(T)) {
            tuple[param_index] = null;
        } else {
            return setArgCountError(min_args, max_args, got);
        }
    }

    return callAndConvert(func, tuple, mode);
}

fn callImplKw(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    args: ?*c.PyObject,
    kwargs: ?*c.PyObject,
    comptime arg_names: []const [:0]const u8,
    comptime include_self: bool,
    comptime defaults: ?[]const DefaultValue,
    comptime mode: CallMode,
) PyError!?*c.PyObject {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = fn_info.param_types;

    const param_type_list = comptime paramTypes(params);
    const arg_offset = comptime hiddenReceiverCount(func, include_self, arg_names);
    const arg_type_list = comptime argTypes(param_type_list, arg_offset);
    const min_args = comptime requiredArgCount(arg_type_list, defaults);
    const defaults_len = comptime defaultsCount(defaults);
    const first_default = arg_type_list.len - defaults_len;

    if (arg_type_list.len != arg_names.len) {
        @compileError("arg_names must match parameter count");
    }

    var default_objs: [defaults_len]?*c.PyObject = undefined;
    inline for (&default_objs) |*slot| slot.* = null;
    defer {
        inline for (&default_objs) |*slot| {
            if (slot.*) |obj| PyObject.decRef(obj);
        }
    }

    var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
    try assignReceiver(func, include_self, arg_offset == 2, self_obj, &tuple);

    var values: [arg_type_list.len]?*c.PyObject = @splat(null);
    var filled: [arg_type_list.len]bool = @splat(false);

    const args_obj = args;
    const got: usize = if (args_obj) |obj| try PyTuple.size(obj) else 0;

    if (got > arg_type_list.len) {
        return setArgCountError(min_args, arg_type_list.len, got);
    }

    for (values[0..got], 0..) |*slot, i| {
        const item = try PyTuple.getItem(args_obj.?, i);
        slot.* = item;
        filled[i] = true;
    }

    if (kwargs) |kw| {
        var pos: c.Py_ssize_t = 0;
        while (PyDict.next(kw, &pos)) |entry| {
            const key_slice = try PyUnicode.slice(entry.key);
            var matched = false;

            inline for (arg_names, 0..) |name, i| {
                if (mem.eql(u8, key_slice, name)) {
                    if (filled[i]) {
                        return setDuplicateArgError(name);
                    }
                    values[i] = entry.value;
                    filled[i] = true;
                    matched = true;
                    break;
                }
            }

            if (!matched) {
                return setUnexpectedKeywordError(key_slice);
            }
        }
    }

    inline for (arg_type_list, 0..) |T, i| {
        const param_index = i + arg_offset;
        if (filled[i]) {
            const item = values[i].?;
            const value = try fromPy(T, item);
            tuple[param_index] = value;
        } else if (comptime hasDefault(defaults, arg_type_list.len, i)) {
            const default_value = comptime defaultForParam(defaults, arg_type_list.len, i).?;
            const default_obj = try default_value.toPyObject();
            default_objs[i - first_default] = default_obj;
            tuple[param_index] = try fromPy(T, default_obj);
        } else if (comptime isOptionalType(T)) {
            tuple[param_index] = null;
        } else {
            return setMissingArgError(arg_names[i]);
        }
    }

    return callAndConvert(func, tuple, mode);
}

fn callAndConvert(comptime func: anytype, args_tuple: anytype, comptime mode: CallMode) ?*c.PyObject {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const ret_type = fn_info.return_type orelse @compileError("method must return a value");
    const ret_info = @typeInfo(ret_type);

    if (ret_info == .error_union) {
        const payload = ret_info.error_union.payload;
        if (comptime mode == .compare and isOptionalBoolType(payload)) {
            const value = @call(.auto, func, args_tuple) catch |err| {
                errors.setPythonError(err);
                return null;
            };
            return optionalBoolToPy(value) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
        if (payload == void) {
            _ = @call(.auto, func, args_tuple) catch |err| {
                errors.setPythonError(err);
                return null;
            };
            return pyNoneOwned();
        }

        const value = @call(.auto, func, args_tuple) catch |err| {
            errors.setPythonError(err);
            return null;
        };
        return toPy(payload, value) catch |err| {
            errors.setPythonError(err);
            return null;
        };
    }

    if (ret_info == .error_set) {
        const err = @call(.auto, func, args_tuple);
        errors.setPythonError(err);
        return null;
    }

    if (ret_type == void) {
        _ = @call(.auto, func, args_tuple);
        return pyNoneOwned();
    }

    const value = @call(.auto, func, args_tuple);
    if (comptime mode == .compare and isOptionalBoolType(ret_type)) {
        if (value == null and errors.errorOccurred()) {
            PyErr.clear();
            errors.setError(.RuntimeError, "optional returns cannot signal errors; use PyError!T");
            return null;
        }
        return optionalBoolToPy(value) catch |err| {
            errors.setPythonError(err);
            return null;
        };
    }
    // Optional return values cannot signal errors; enforce error unions instead.
    if (comptime isOptionalType(ret_type)) {
        if (value == null and errors.errorOccurred()) {
            PyErr.clear();
            errors.setError(.RuntimeError, "optional returns cannot signal errors; use PyError!T");
            return null;
        }
    }
    return toPy(ret_type, value) catch |err| {
        errors.setPythonError(err);
        return null;
    };
}

fn optionalBoolToPy(value: ?bool) PyError!*c.PyObject {
    const flag = value orelse return pyNotImplementedOwned();
    return PyBool.fromBool(flag);
}

fn isOptionalBoolType(comptime T: type) bool {
    if (isOptionalType(T)) return @typeInfo(T).optional.child == bool;
    return false;
}

fn compareMethodMode(comptime field_name: []const u8) CallMode {
    if (mem.eql(u8, field_name, "__eq__") or
        mem.eql(u8, field_name, "__ne__") or
        mem.eql(u8, field_name, "__lt__") or
        mem.eql(u8, field_name, "__le__") or
        mem.eql(u8, field_name, "__gt__") or
        mem.eql(u8, field_name, "__ge__"))
    {
        return .compare;
    }
    return .python;
}

// ============================================================================
// Compile-time helpers
// ============================================================================

fn rejectUnexpectedKwargs(kwargs: ?*c.PyObject) PyError!void {
    const kw = kwargs orelse return;
    var pos: c.Py_ssize_t = 0;
    if (PyDict.next(kw, &pos)) |entry| {
        const key_slice = try PyUnicode.slice(entry.key);
        return setUnexpectedKeywordError(key_slice);
    }
}

fn hasSpec(comptime value: anytype) bool {
    const info = @typeInfo(@TypeOf(value));
    return info == .@"struct" and @hasDecl(@TypeOf(value), "is_method_spec");
}

fn requireInstanceMethod(comptime kind: MethodKind, comptime name: []const u8) void {
    if (kind != .instance) {
        @compileError(fmt.comptimePrint(
            "{s} must be defined with alloconda.method",
            .{name},
        ));
    }
}

fn requireClassMethod(comptime kind: MethodKind, comptime name: []const u8) void {
    if (kind != .classmethod) {
        @compileError(fmt.comptimePrint(
            "{s} must be defined with alloconda.classmethod",
            .{name},
        ));
    }
}

fn requireParamCount(comptime Func: type, comptime expected: usize, comptime name: []const u8) void {
    const params = @typeInfo(Func).@"fn".param_types;
    if (params.len != expected) {
        @compileError(fmt.comptimePrint(
            "{s} expects {d} parameters (got {d})",
            .{ name, expected, params.len },
        ));
    }
}

fn requireMinParamCount(comptime Func: type, comptime expected: usize, comptime name: []const u8) void {
    const params = @typeInfo(Func).@"fn".param_types;
    if (params.len < expected) {
        @compileError(fmt.comptimePrint(
            "{s} expects at least {d} parameters (got {d})",
            .{ name, expected, params.len },
        ));
    }
}

fn validateUnarySpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    requireInstanceMethod(kind, name);
    const info = comptime receiverInfo(spec.func, kind, spec.options.args, 0);
    requireParamCount(Func, info.hidden, name);
    validateArgNames(spec.func, spec.options.args, kind, 0);
    rejectDefaults(spec.options.defaults, name);
}

fn validateBinarySpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    requireInstanceMethod(kind, name);
    const info = comptime receiverInfo(spec.func, kind, spec.options.args, 1);
    requireParamCount(Func, info.hidden + 1, name);
    validateArgNames(spec.func, spec.options.args, kind, 1);
    rejectDefaults(spec.options.defaults, name);
}

fn validateTernarySpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    requireInstanceMethod(kind, name);
    const info = comptime receiverInfo(spec.func, kind, spec.options.args, 2);
    requireParamCount(Func, info.hidden + 2, name);
    validateArgNames(spec.func, spec.options.args, kind, 2);
    rejectDefaults(spec.options.defaults, name);
}

fn validateInitSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    requireInstanceMethod(kind, name);
    const info = comptime receiverInfo(spec.func, kind, spec.options.args, null);
    requireMinParamCount(Func, info.hidden, name);
    validateArgNames(spec.func, spec.options.args, kind, null);
    validateDefaultsFor(spec.func, spec.options.defaults, kind, spec.options.args, name);
}

fn validateNewSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    requireClassMethod(kind, name);
    const info = comptime receiverInfo(spec.func, kind, spec.options.args, null);
    requireMinParamCount(Func, info.hidden, name);
    validateArgNames(spec.func, spec.options.args, kind, null);
    validateDefaultsFor(spec.func, spec.options.defaults, kind, spec.options.args, name);
}

fn validateCompareReturnType(comptime Func: type, comptime name: []const u8) void {
    const ret_type = @typeInfo(Func).@"fn".return_type orelse
        @compileError(fmt.comptimePrint("{s} must return a value", .{name}));
    const payload = switch (@typeInfo(ret_type)) {
        .error_union => |info| info.payload,
        else => ret_type,
    };
    if (payload != bool and !isOptionalBoolType(payload)) {
        @compileError(fmt.comptimePrint(
            "{s} must return bool or ?bool (optionally with an error union), got {s}",
            .{ name, @typeName(ret_type) },
        ));
    }
}

fn validateCompareSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.eq)) {
        const spec = Specs.eq;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__eq__");
        validateCompareReturnType(@TypeOf(spec.func), "__eq__");
    }
    if (comptime hasSpec(Specs.ne)) {
        const spec = Specs.ne;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ne__");
        validateCompareReturnType(@TypeOf(spec.func), "__ne__");
    }
    if (comptime hasSpec(Specs.lt)) {
        const spec = Specs.lt;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__lt__");
        validateCompareReturnType(@TypeOf(spec.func), "__lt__");
    }
    if (comptime hasSpec(Specs.le)) {
        const spec = Specs.le;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__le__");
        validateCompareReturnType(@TypeOf(spec.func), "__le__");
    }
    if (comptime hasSpec(Specs.gt)) {
        const spec = Specs.gt;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__gt__");
        validateCompareReturnType(@TypeOf(spec.func), "__gt__");
    }
    if (comptime hasSpec(Specs.ge)) {
        const spec = Specs.ge;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ge__");
        validateCompareReturnType(@TypeOf(spec.func), "__ge__");
    }
}

fn validateMappingSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.get)) {
        const spec = Specs.get;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__getitem__");
    }
    if (comptime hasSpec(Specs.set)) {
        const spec = Specs.set;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__setitem__");
    }
    if (comptime hasSpec(Specs.del)) {
        const spec = Specs.del;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__delitem__");
    }
    if (comptime hasSpec(Specs.len)) {
        const spec = Specs.len;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__len__");
    }
}

fn validateGetAttrSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.getattribute)) {
        const spec = Specs.getattribute;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__getattribute__");
    }
    if (comptime hasSpec(Specs.getattr)) {
        const spec = Specs.getattr;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__getattr__");
    }
}

fn validateSetAttrSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.set)) {
        const spec = Specs.set;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__setattr__");
    }
    if (comptime hasSpec(Specs.del)) {
        const spec = Specs.del;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__delattr__");
    }
}

fn validateDescrSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.set)) {
        const spec = Specs.set;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__set__");
    }
    if (comptime hasSpec(Specs.del)) {
        const spec = Specs.del;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__delete__");
    }
}

fn validateSequenceSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.get)) {
        const spec = Specs.get;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__getitem__");
    }
    if (comptime hasSpec(Specs.set)) {
        const spec = Specs.set;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__setitem__");
    }
    if (comptime hasSpec(Specs.del)) {
        const spec = Specs.del;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__delitem__");
    }
    if (comptime hasSpec(Specs.contains)) {
        const spec = Specs.contains;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__contains__");
    }
    if (comptime hasSpec(Specs.concat)) {
        const spec = Specs.concat;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__add__");
    }
    if (comptime hasSpec(Specs.repeat)) {
        const spec = Specs.repeat;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__mul__");
    }
    if (comptime hasSpec(Specs.inplace_concat)) {
        const spec = Specs.inplace_concat;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__iadd__");
    }
    if (comptime hasSpec(Specs.inplace_repeat)) {
        const spec = Specs.inplace_repeat;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__imul__");
    }
}

fn validateNumberSpecs(comptime Specs: type) void {
    if (comptime hasSpec(Specs.add)) {
        const spec = Specs.add;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__add__");
    }
    if (comptime hasSpec(Specs.sub)) {
        const spec = Specs.sub;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__sub__");
    }
    if (comptime hasSpec(Specs.mul)) {
        const spec = Specs.mul;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__mul__");
    }
    if (comptime hasSpec(Specs.truediv)) {
        const spec = Specs.truediv;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__truediv__");
    }
    if (comptime hasSpec(Specs.floordiv)) {
        const spec = Specs.floordiv;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__floordiv__");
    }
    if (comptime hasSpec(Specs.mod)) {
        const spec = Specs.mod;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__mod__");
    }
    if (comptime hasSpec(Specs.pow)) {
        const spec = Specs.pow;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__pow__");
    }
    if (comptime hasSpec(Specs.divmod)) {
        const spec = Specs.divmod;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__divmod__");
    }
    if (comptime hasSpec(Specs.matmul)) {
        const spec = Specs.matmul;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__matmul__");
    }
    if (comptime hasSpec(Specs.neg)) {
        const spec = Specs.neg;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__neg__");
    }
    if (comptime hasSpec(Specs.pos)) {
        const spec = Specs.pos;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__pos__");
    }
    if (comptime hasSpec(Specs.abs)) {
        const spec = Specs.abs;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__abs__");
    }
    if (comptime hasSpec(Specs.invert)) {
        const spec = Specs.invert;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__invert__");
    }
    if (comptime hasSpec(Specs.and_op)) {
        const spec = Specs.and_op;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__and__");
    }
    if (comptime hasSpec(Specs.or_op)) {
        const spec = Specs.or_op;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__or__");
    }
    if (comptime hasSpec(Specs.xor_op)) {
        const spec = Specs.xor_op;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__xor__");
    }
    if (comptime hasSpec(Specs.lshift)) {
        const spec = Specs.lshift;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__lshift__");
    }
    if (comptime hasSpec(Specs.rshift)) {
        const spec = Specs.rshift;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__rshift__");
    }
    if (comptime hasSpec(Specs.as_int)) {
        const spec = Specs.as_int;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__int__");
    }
    if (comptime hasSpec(Specs.as_float)) {
        const spec = Specs.as_float;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__float__");
    }
    if (comptime hasSpec(Specs.as_index)) {
        const spec = Specs.as_index;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__index__");
    }
    if (comptime hasSpec(Specs.bool_method)) {
        const spec = Specs.bool_method;
        validateUnarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__bool__");
    }
    if (comptime hasSpec(Specs.iadd)) {
        const spec = Specs.iadd;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__iadd__");
    }
    if (comptime hasSpec(Specs.isub)) {
        const spec = Specs.isub;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__isub__");
    }
    if (comptime hasSpec(Specs.imul)) {
        const spec = Specs.imul;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__imul__");
    }
    if (comptime hasSpec(Specs.itruediv)) {
        const spec = Specs.itruediv;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__itruediv__");
    }
    if (comptime hasSpec(Specs.ifloordiv)) {
        const spec = Specs.ifloordiv;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ifloordiv__");
    }
    if (comptime hasSpec(Specs.imod)) {
        const spec = Specs.imod;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__imod__");
    }
    if (comptime hasSpec(Specs.ipow)) {
        const spec = Specs.ipow;
        validateTernarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ipow__");
    }
    if (comptime hasSpec(Specs.iand)) {
        const spec = Specs.iand;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__iand__");
    }
    if (comptime hasSpec(Specs.ior)) {
        const spec = Specs.ior;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ior__");
    }
    if (comptime hasSpec(Specs.ixor)) {
        const spec = Specs.ixor;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ixor__");
    }
    if (comptime hasSpec(Specs.ilshift)) {
        const spec = Specs.ilshift;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__ilshift__");
    }
    if (comptime hasSpec(Specs.irshift)) {
        const spec = Specs.irshift;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__irshift__");
    }
    if (comptime hasSpec(Specs.imatmul)) {
        const spec = Specs.imatmul;
        validateBinarySpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, "__imatmul__");
    }
}

fn paramTypes(comptime params: []const ?type) []const type {
    var result: [params.len]type = undefined;
    inline for (params, 0..) |param, i| {
        result[i] = param orelse @compileError("method parameters must have a type");
    }
    return result[0..];
}

fn argTypes(comptime all_types: []const type, comptime offset: usize) []const type {
    if (offset > all_types.len) {
        @compileError("argument offset out of range");
    }
    return all_types[offset..];
}

fn isPyObjectSelfParam(comptime T: type) bool {
    if (T == Object) return true;
    if (isOptionalType(T)) return @typeInfo(T).optional.child == Object;
    return false;
}

fn isPayloadSelfParam(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer) return false;
    if (info.pointer.size != .one) return false;
    return info.pointer.child != Object;
}

const ReceiverInfo = struct {
    kind: enum { none, object, payload } = .none,
    hidden: usize = 0,
};

/// Return true when a payload receiver has a hidden `py_self` parameter.
///
/// Newer Zig compilers expose parameter names through `param_names`, which is
/// checked here when available. On Zig 0.17.1 parameter names are unavailable,
/// so a second parameter typed `py.Object` or `?py.Object` identifies the
/// hidden parameter; `.args` length disambiguates visible object arguments.
fn hasHiddenPySelf(comptime func: anytype, comptime arg_names: ?[]const [:0]const u8) bool {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len < 2) return false;
    const first = fn_info.param_types[0] orelse return false;
    if (!isPayloadSelfParam(first)) return false;
    const second = fn_info.param_types[1] orelse return false;
    const FnInfo = @TypeOf(fn_info);
    if (comptime @hasField(FnInfo, "param_names")) {
        const names = @field(fn_info, "param_names");
        const name = names[1] orelse return false;
        if (!mem.eql(u8, name, "py_self")) return false;
        if (!isPyObjectSelfParam(second)) {
            @compileError("py_self must have type alloconda.Object or ?alloconda.Object");
        }
        return true;
    }
    if (!isPyObjectSelfParam(second)) return false;
    if (arg_names) |names| {
        return names.len != fn_info.param_types.len - 1;
    }
    return true;
}

fn receiverInfo(
    comptime func: anytype,
    comptime kind: MethodKind,
    comptime arg_names: ?[]const [:0]const u8,
    comptime fixed_visible: ?usize,
) ReceiverInfo {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (!kind.includesSelf()) {
        if (fn_info.param_types.len > 0) {
            const first = fn_info.param_types[0] orelse @compileError("method parameters must have a type");
            if (isPayloadSelfParam(first)) {
                @compileError("payload receiver requires an instance method (py.method)");
            }
        }
        return .{};
    }
    if (fn_info.param_types.len == 0) {
        @compileError("include_self requires a self parameter");
    }
    const first = fn_info.param_types[0] orelse @compileError("self parameter must have a type");
    if (kind == .classmethod) {
        if (!isPyObjectSelfParam(first)) {
            @compileError("classmethod cls parameter must be alloconda.Object or ?alloconda.Object");
        }
        return .{ .kind = .object, .hidden = 1 };
    }
    if (isPayloadSelfParam(first)) {
        if (fixed_visible) |visible| {
            return .{
                .kind = .payload,
                .hidden = comptime hiddenReceiverCountForArity(func, true, arg_names, visible),
            };
        }
        const has_py_self = comptime hasHiddenPySelf(func, arg_names);
        return .{
            .kind = .payload,
            .hidden = if (has_py_self) 2 else 1,
        };
    }
    if (isPyObjectSelfParam(first)) {
        return .{ .kind = .object, .hidden = 1 };
    }
    @compileError("self parameter must be alloconda.Object, ?alloconda.Object, or *Payload");
}

fn hiddenReceiverCount(
    comptime func: anytype,
    comptime include_self: bool,
    comptime arg_names: ?[]const [:0]const u8,
) usize {
    if (!include_self) return 0;
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len == 0) return 0;
    const first = fn_info.param_types[0] orelse return 0;
    if (!isPayloadSelfParam(first)) return 1;
    return if (hasHiddenPySelf(func, arg_names)) 2 else 1;
}

/// Resolve the hidden receiver count for a fixed-arity slot.
///
/// Total parameter count disambiguates a hidden `py_self` from a visible
/// `py.Object` argument when parameter names are unavailable.
fn hiddenReceiverCountForArity(
    comptime func: anytype,
    comptime include_self: bool,
    comptime arg_names: ?[]const [:0]const u8,
    comptime visible: usize,
) usize {
    if (!include_self) return 0;
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len == 0) return 0;
    const first = fn_info.param_types[0] orelse return 0;
    if (!isPayloadSelfParam(first)) return 1;
    if (fn_info.param_types.len < 2) return 1;
    const second = fn_info.param_types[1] orelse return 1;
    const FnInfo = @TypeOf(fn_info);
    if (comptime @hasField(FnInfo, "param_names")) {
        return if (hasHiddenPySelf(func, arg_names)) 2 else 1;
    }
    if (isPyObjectSelfParam(second) and fn_info.param_types.len == visible + 2) return 2;
    return 1;
}

fn receiverValue(comptime T: type, self_obj: ?*c.PyObject) PyError!T {
    if (comptime isPayloadSelfParam(T)) {
        const Payload = @typeInfo(T).pointer.child;
        const obj = self_obj orelse return errors.raise(.TypeError, "missing self");
        return ffi.checkedPayloadPtr(Payload, obj);
    }
    return fromPy(T, self_obj);
}

fn assignReceiver(
    comptime func: anytype,
    comptime include_self: bool,
    comptime has_py_self: bool,
    self_obj: ?*c.PyObject,
    tuple: *meta.ArgsTuple(@TypeOf(func)),
) PyError!void {
    if (!include_self) return;
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = comptime paramTypes(fn_info.param_types);
    tuple[0] = try receiverValue(params[0], self_obj);
    if (has_py_self) {
        tuple[1] = try fromPy(params[1], self_obj);
    }
}

fn validateArgNames(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime kind: MethodKind,
    comptime fixed_visible: ?usize,
) void {
    const params = @typeInfo(@TypeOf(func)).@"fn".param_types;
    const info = comptime receiverInfo(func, kind, arg_names, fixed_visible);

    if (arg_names) |names| {
        const expected = params.len - info.hidden;
        if (names.len != expected) {
            @compileError("arg_names must match parameter count");
        }

        inline for (names, 0..) |name, i| {
            if (name.len == 0) {
                @compileError("arg_names entries must be non-empty");
            }
            inline for (names[0..i]) |prev| {
                if (mem.eql(u8, name, prev)) {
                    @compileError("arg_names entries must be unique");
                }
            }
        }
    }
}

pub fn requiredParamCount(comptime param_types: []const type) usize {
    return requiredArgCount(param_types, null);
}

fn requiredArgCount(
    comptime param_types: []const type,
    comptime defaults: ?[]const DefaultValue,
) usize {
    const defaults_len = comptime defaultsCount(defaults);
    if (defaults_len > param_types.len) {
        @compileError(fmt.comptimePrint(
            "defaults length ({d}) exceeds argument count ({d})",
            .{ defaults_len, param_types.len },
        ));
    }
    const first_default = param_types.len - defaults_len;
    var first_optional: ?usize = null;
    inline for (param_types, 0..) |T, i| {
        const defaultable = isOptionalType(T) or i >= first_default;
        if (defaultable) {
            if (first_optional == null) {
                first_optional = i;
            }
        } else if (first_optional != null) {
            @compileError("optional or defaulted parameters must be trailing");
        }
    }
    return first_optional orelse param_types.len;
}

fn defaultsCount(comptime defaults: ?[]const DefaultValue) usize {
    if (defaults) |list| return list.len;
    return 0;
}

fn hasDefault(
    comptime defaults: ?[]const DefaultValue,
    comptime param_count: usize,
    comptime index: usize,
) bool {
    const list = defaults orelse return false;
    return index >= param_count - list.len;
}

fn defaultForParam(
    comptime defaults: ?[]const DefaultValue,
    comptime param_count: usize,
    comptime index: usize,
) ?DefaultValue {
    const list = defaults orelse return null;
    const first = param_count - list.len;
    if (index < first) return null;
    return list[index - first];
}

fn rejectDefaults(comptime defaults: ?[]const DefaultValue, comptime name: []const u8) void {
    if (defaults) |list| {
        if (list.len != 0) {
            @compileError(fmt.comptimePrint(
                "{s} does not support default values; use py.function, py.method, " ++
                    "__init__, __new__, or __call__",
                .{name},
            ));
        }
    }
}

fn validateDefaultsFor(
    comptime func: anytype,
    comptime defaults: ?[]const DefaultValue,
    comptime kind: MethodKind,
    comptime arg_names: ?[]const [:0]const u8,
    comptime name: []const u8,
) void {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const all_types = comptime paramTypes(fn_info.param_types);
    const offset = comptime receiverInfo(func, kind, arg_names, null).hidden;
    const arg_type_list = comptime argTypes(all_types, offset);
    validateDefaultsForTypes(arg_type_list, defaults, name);
}

fn validateDefaultsForTypes(
    comptime arg_type_list: []const type,
    comptime defaults: ?[]const DefaultValue,
    comptime name: []const u8,
) void {
    const defaults_len = comptime defaultsCount(defaults);
    if (defaults_len > arg_type_list.len) {
        @compileError(fmt.comptimePrint(
            "{s}: defaults length ({d}) exceeds argument count ({d})",
            .{ name, defaults_len, arg_type_list.len },
        ));
    }
    const first = arg_type_list.len - defaults_len;

    if (defaults) |list| {
        inline for (0..defaults_len) |j| {
            validateDefaultForType(arg_type_list[first + j], list[j], name, first + j);
        }
    }

    var seen_defaultable = false;
    inline for (arg_type_list, 0..) |T, i| {
        const defaultable = isOptionalType(T) or i >= first;
        if (defaultable) {
            seen_defaultable = true;
        } else if (seen_defaultable) {
            @compileError(fmt.comptimePrint(
                "{s}: optional or defaulted parameters must be trailing",
                .{name},
            ));
        }
    }
}

fn validateDefaultForType(
    comptime T: type,
    comptime value: DefaultValue,
    comptime name: []const u8,
    comptime index: usize,
) void {
    const optional = comptime isOptionalType(T);
    const param_type = comptime if (optional) @typeInfo(T).optional.child else T;
    if (param_type == Object) return;
    switch (value) {
        .none => {
            if (optional) return;
            incompatibleDefault(T, name, index, "None");
        },
        .boolean => {
            if (param_type == bool or param_type == types.Long or isNumericType(param_type)) return;
            incompatibleDefault(T, name, index, "bool");
        },
        .int, .uint => {
            if (param_type == bool or param_type == types.Long or isNumericType(param_type)) return;
            incompatibleDefault(T, name, index, "integer");
        },
        .float => {
            if (param_type == bool or isFloatType(param_type)) return;
            incompatibleDefault(T, name, index, "float");
        },
        .string => {
            if (param_type == []const u8 or param_type == [:0]const u8) return;
            incompatibleDefault(T, name, index, "string");
        },
    }
}

fn incompatibleDefault(
    comptime T: type,
    comptime name: []const u8,
    comptime index: usize,
    comptime kind: []const u8,
) noreturn {
    @compileError(fmt.comptimePrint(
        "{s}: default value for argument {d} ({s}) is incompatible with parameter type {s}",
        .{ name, index, kind, @typeName(T) },
    ));
}

fn isNumericType(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float => true,
        else => false,
    };
}

fn isFloatType(comptime T: type) bool {
    return @typeInfo(T) == .float;
}

pub fn methodCount(comptime methods: anytype) usize {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    var count: usize = 0;
    inline for (info.@"struct".field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime isPropertySpec(spec)) continue;
        count += 1;
    }
    return count;
}

// ============================================================================
// Error message helpers
// ============================================================================

fn setArgCountError(min_expected: usize, max_expected: usize, got: usize) PyError {
    var buf: [128]u8 = undefined;
    const fallback: [:0]const u8 = "argument count mismatch";
    const msg = if (min_expected == max_expected)
        mem.printSentinel(
            &buf,
            "expected {d} arguments, got {d}",
            .{ min_expected, got },
            0,
        ) catch fallback
    else
        mem.printSentinel(
            &buf,
            "expected {d} to {d} arguments, got {d}",
            .{ min_expected, max_expected, got },
            0,
        ) catch fallback;
    return errors.raise(.TypeError, msg);
}

fn setDuplicateArgError(name: []const u8) PyError {
    var buf: [128]u8 = undefined;
    const fallback: [:0]const u8 = "duplicate argument";
    const msg = mem.printSentinel(
        &buf,
        "got multiple values for argument '{s}'",
        .{name},
        0,
    ) catch fallback;
    return errors.raise(.TypeError, msg);
}

fn setMissingArgError(name: []const u8) PyError {
    var buf: [128]u8 = undefined;
    const fallback: [:0]const u8 = "missing required argument";
    const msg = mem.printSentinel(
        &buf,
        "missing required argument '{s}'",
        .{name},
        0,
    ) catch fallback;
    return errors.raise(.TypeError, msg);
}

fn setUnexpectedKeywordError(name: []const u8) PyError {
    var buf: [128]u8 = undefined;
    const fallback: [:0]const u8 = "unexpected keyword argument";
    const msg = mem.printSentinel(
        &buf,
        "got unexpected keyword argument '{s}'",
        .{name},
        0,
    ) catch fallback;
    return errors.raise(.TypeError, msg);
}
