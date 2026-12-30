const std = @import("std");
const builtin = std.builtin;
const fmt = std.fmt;
const mem = std.mem;
const meta = std.meta;

const errors = @import("errors.zig");
const PyError = errors.PyError;
const ffi = @import("ffi.zig");
const c = ffi.c;
const ClassLayout = ffi.ClassLayout;
const cPtr = ffi.cPtr;
const cstr = ffi.cstr;
const PyBool = ffi.PyBool;
const PyBytes = ffi.PyBytes;
const PyDict = ffi.PyDict;
const PyErr = ffi.PyErr;
const PyFloat = ffi.PyFloat;
const PyLong = ffi.PyLong;
const pyNoneOwned = ffi.pyNoneOwned;
const pyNotImplementedOwned = ffi.pyNotImplementedOwned;
const PyObject = ffi.PyObject;
const PyTuple = ffi.PyTuple;
const PyUnicode = ffi.PyUnicode;
const stub_types = @import("stub_types.zig");
const types = @import("types.zig");
const fromPy = types.fromPy;
const isMaybeType = types.isMaybeType;
const isOptionalType = types.isOptionalType;
const MaybePayload = types.MaybePayload;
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
/// Create one with `default` (re-exported as `py.default`) or `defaultBytes`
/// (re-exported as `py.defaultBytes`) and pass a trailing array through
/// `MethodOptions.defaults`. Supported comptime values are `null` (Python
/// `None`), booleans, signed and unsigned integers, floats, string slices and
/// literals, explicit byte slices/arrays (`defaultBytes` or non-sentinel byte
/// pointers), Zig enum values (mapped to Python `str` tag names), and Zig tuple
/// literals (mapped to Python tuples).
pub const DefaultValue = union(enum) {
    none,
    boolean: bool,
    int: i64,
    uint: u64,
    float: f64,
    string: []const u8,
    /// Explicit Python `bytes` default, created with `defaultBytes` (or a
    /// byte-array literal/default).
    bytes: []const u8,
    /// Python `str` tag name for a Zig enum literal default.
    enum_literal: []const u8,
    /// Python tuple default, built recursively from tuple-literal elements.
    tuple: []const DefaultValue,

    /// Materialize this default as a new Python reference. String defaults
    /// materialize as `bytes` when the target parameter uses `.bytes = true`.
    fn toPyObject(comptime self: DefaultValue, comptime T: type, comptime bytes: bool) PyError!*c.PyObject {
        if (comptime isMaybeType(T)) {
            return switch (self) {
                .none => pyNoneOwned(),
                else => self.toPyObject(MaybePayload(T), bytes),
            };
        }
        return switch (self) {
            .none => pyNoneOwned(),
            .boolean => |value| PyBool.fromBool(value),
            .int => |value| PyLong.fromLongLong(value),
            .uint => |value| PyLong.fromUnsignedLongLong(value),
            .float => |value| PyFloat.fromDouble(value),
            .string => |value| if (comptime defaultBytesMode(T, bytes))
                PyBytes.fromSlice(value)
            else
                PyUnicode.fromSlice(value),
            .bytes => |value| PyBytes.fromSlice(value),
            .enum_literal => |name| PyUnicode.fromSlice(name),
            .tuple => |items| blk: {
                const tuple_obj = try PyTuple.new(items.len);
                errdefer PyObject.decRef(tuple_obj);
                inline for (items, 0..) |item, i| {
                    const item_obj = try item.toPyObject(DefaultTupleElementType(T, i), bytes);
                    // PyTuple_SetItem steals the reference, including on error.
                    try PyTuple.setItem(tuple_obj, i, item_obj);
                }
                break :blk tuple_obj;
            },
        };
    }
};

fn DefaultUnwrapOptional(comptime T: type) type {
    return if (comptime isOptionalType(T)) @typeInfo(T).optional.child else T;
}

/// Target type for tuple element `index` when materializing a tuple default.
/// Unknown or wrapper target types use an untyped `Object` target.
fn DefaultTupleElementType(comptime T: type, comptime index: usize) type {
    const U = DefaultUnwrapOptional(T);
    return switch (@typeInfo(U)) {
        .@"struct" => |st| if (st.is_tuple and index < st.field_names.len)
            st.field_types[index]
        else
            Object,
        .array => |arr| if (index < arr.len) arr.child else Object,
        else => Object,
    };
}

fn defaultTupleValues(comptime value: anytype) []const DefaultValue {
    const T = @TypeOf(value);
    const st = @typeInfo(T).@"struct";
    const count = st.field_names.len;
    const Holder = struct {
        const values: [count]DefaultValue = blk: {
            var out: [count]DefaultValue = undefined;
            for (st.field_names, 0..) |field_name, i| {
                out[i] = default(@field(value, field_name));
            }
            break :blk out;
        };
    };
    return &Holder.values;
}

/// Create a default value for a bound method parameter.
///
/// `value` must be comptime-known: `null`, a bool, a signed or unsigned
/// integer, a float, a string slice/literal, a Zig enum value, or a Zig tuple
/// literal. Byte arrays (`[N]u8` / non-sentinel `*const [N]u8`) become Python
/// `bytes`; use `defaultBytes` for an explicit byte slice or when a byte slice
/// variable would otherwise map to `str`. For example:
///
/// ```zig
/// .defaults = &.{ py.default("fallback"), py.default(3), py.default(.{ 1, "x" }) }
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
        .@"enum" => .{ .enum_literal = @tagName(value) },
        .@"struct" => |st| blk: {
            if (!st.is_tuple) {
                @compileError(fmt.comptimePrint(
                    "unsupported default value type: {s}",
                    .{@typeName(T)},
                ));
            }
            break :blk .{ .tuple = defaultTupleValues(value) };
        },
        .array => |arr| blk: {
            if (arr.child != u8) {
                @compileError(fmt.comptimePrint(
                    "unsupported default value type: {s}",
                    .{@typeName(T)},
                ));
            }
            break :blk .{ .bytes = value[0..] };
        },
        .pointer => |ptr| switch (ptr.size) {
            .slice => if (ptr.child == u8)
                .{ .string = value }
            else
                @compileError("default string values must be byte slices"),
            .one => blk: {
                const child = @typeInfo(ptr.child);
                if (child == .array and child.array.child == u8) {
                    const data = value[0..value.len];
                    // String literals carry a sentinel (`*const [N:0]u8`);
                    // non-sentinel byte pointers (`&[_]u8{...}`) are bytes.
                    if (child.array.sentinel_ptr != null) {
                        break :blk .{ .string = data };
                    }
                    break :blk .{ .bytes = data };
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

/// Create an explicit Python `bytes` default for a bound method parameter.
///
/// Use this when the parameter type is a bytes-like wrapper (such as
/// `py.Bytes`) or when `.bytes = true` is set on the binding but a string
/// slice default should materialize as `bytes` regardless of context.
pub fn defaultBytes(value: []const u8) DefaultValue {
    return .{ .bytes = value };
}

/// Options for configuring a Python method binding.
pub const MethodOptions = struct {
    name: ?[:0]const u8 = null,
    doc: ?[:0]const u8 = null,
    /// Explicit Python return type annotation for generated stubs, emitted
    /// verbatim in the `.pyi` file with no runtime effect. When null, stub
    /// generation derives the annotation from the Zig return type and
    /// built-in dunder rules.
    ///
    /// Use a standard Python type expression such as `"str | None"` or a
    /// class name from the same module, for example `"Token"`. For property
    /// getters, set `.returns` on the getter's `py.method` options to override
    /// the property's generated return annotation.
    returns: ?[]const u8 = null,
    /// Python-visible parameter names in declaration order. When omitted, the
    /// binding accepts positional arguments only and rejects keyword arguments.
    ///
    /// Entries may use Python-style signature markers:
    /// - `"/"` marks the parameters before it as positional-only.
    /// - `"*"` marks the parameters after it as keyword-only.
    /// - `"*name"` captures extra positional arguments as a `py.Tuple` (or
    ///   `?py.Tuple`, which receives `null` when no extra arguments are passed).
    /// - `"**name"` captures extra keyword arguments as a `py.Dict` (or
    ///   `?py.Dict`, which receives `null` when no extra keywords are passed).
    ///
    /// Marker entries do not consume a Zig handler parameter. Each named or
    /// capture entry maps to the next Python-visible handler parameter,
    /// excluding hidden `self`/`cls` and `py_self` receivers. For example,
    /// `.args = &.{ "a", "/", "b", "*", "c", "**kwargs" }` binds
    /// `fn(a, b, c, kwargs)` like `def f(a, /, b, *, c, **kwargs)`.
    args: ?[]const [:0]const u8 = null,
    /// Treat the trailing Python-visible handler parameter as an options
    /// struct. When true, the handler's last parameter (after `self`/`cls`
    /// and `py_self` receivers) must be a named struct; its non-`comptime`
    /// fields become keyword-only Python arguments in declaration order.
    ///
    /// Field types drive `fromPy` conversion, Zig field defaults supply
    /// Python defaults, and optional fields without a default default to
    /// `None`. `.args`, `.defaults`, signature markers, and variadic captures
    /// continue to describe the fixed parameters before the options struct;
    /// `**kwargs` captures keywords not matched by fixed parameters or
    /// options fields. The options struct is built from the supplied keywords
    /// (or field defaults) and appended to the handler arguments.
    options_param: bool = false,
    /// Allow options-struct fields to be supplied positionally in declaration
    /// order as well as by keyword. Requires `.options_param = true`; the
    /// default `false` preserves keyword-only options fields.
    ///
    /// Fields become positional-or-keyword parameters appended after the fixed
    /// positional parameters and before any fixed `*`/`*args` keyword-only
    /// section (or `**kwargs` capture). Positional and keyword values for the
    /// same field raise `TypeError` (duplicate argument), and required/default
    /// ordering follows Python rules: a required positional parameter may not
    /// follow an optional or defaulted one. Passing positional arguments beyond
    /// all fixed positional parameters and options fields is captured by a
    /// fixed `*args` when present, otherwise rejected.
    options_positional: bool = false,
    /// Default values for trailing named parameters, excluding `self`/`cls`,
    /// `py_self`, and variadic capture parameters. The array maps to the last
    /// `defaults.len` named parameters in declaration order (including
    /// positional-only and keyword-only parameters). Build values with
    /// `py.default(...)` (none, bool, int, uint, float, string, enum, tuple) or
    /// `py.defaultBytes(...)` (explicit bytes).
    defaults: ?[]const DefaultValue = null,
    /// Opt into mapping byte slices (`[]u8`, `[]const u8`, and sentinel
    /// variants) to and from Python `bytes` for this binding instead of the
    /// default `str` mapping.
    ///
    /// Applies to parameters, return values, nested tuple/array/struct
    /// fields, options-struct fields, string defaults for byte-slice
    /// parameters, and generated stub annotations for the binding. Defaults to
    /// `false`, which preserves the existing `str` behavior.
    bytes: bool = false,
    /// Inject the Python `self` object as a hidden second parameter. Only
    /// valid for instance methods whose first parameter is a `*Payload`
    /// receiver: `fn(self: *Payload, py_self: py.Object, ...)`. The hidden
    /// parameter must be `py.Object` or `?py.Object` and is excluded from
    /// `.args`, `.defaults`, and Python-visible arguments.
    py_self: bool = false,
    /// Inject the module's per-module state pointer as a hidden first
    /// parameter. Only valid for module-level `py.function` bindings on a
    /// module built with `Module.withState(State)`: `fn(state: *State, ...)`.
    /// The hidden parameter is excluded from `.args`, `.defaults`, and
    /// Python-visible arguments.
    module_state: bool = false,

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
    // Layout-specific wrappers for no-dict classes on Python <3.12, where the
    // inline payload offset differs from dict-enabled classes.
    get_no_dict: c.getter = null,
    set_no_dict: c.setter = null,
    /// Python return annotation for stub generation, resolved from the
    /// getter's `.returns` override when present or derived from its Zig
    /// return type.
    get_annotation: ?[]const u8 = null,
    /// Python value annotation for stub generation, derived from the setter.
    set_annotation: ?[]const u8 = null,

    /// Select the getter for a class layout.
    pub fn getFor(self: PropertySpec, has_dict: bool) c.getter {
        return if (has_dict) self.get else self.get_no_dict;
    }

    /// Select the setter/deleter for a class layout.
    pub fn setFor(self: PropertySpec, has_dict: bool) c.setter {
        return if (has_dict) self.set else self.set_no_dict;
    }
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
        spec.get = propertyGetterFromSpec(OptionsSpecs.get, "<property get>", ffi.classLayout(true));
        spec.get_no_dict = propertyGetterFromSpec(OptionsSpecs.get, "<property get>", ffi.classLayout(false));
        spec.get_annotation = propertyGetterAnnotation(OptionsSpecs.get);
    }
    if (has_set or has_del) {
        spec.set = propertySetterFromSpecs(OptionsSpecs, ffi.classLayout(true));
        spec.set_no_dict = propertySetterFromSpecs(OptionsSpecs, ffi.classLayout(false));
        if (has_set) {
            spec.set_annotation = propertySetterAnnotation(OptionsSpecs.set);
        }
    }
    return spec;
}

fn propertyGetterAnnotation(comptime spec: anytype) []const u8 {
    if (spec.options.returns) |annotation| {
        return stub_types.explicitReturnAnnotation(annotation);
    }
    const Func = @TypeOf(spec.func);
    const fn_info = @typeInfo(Func).@"fn";
    const ret_type = fn_info.return_type orelse
        @compileError("property getter must return a value");
    return stub_types.annotationWithBytes(ret_type, spec.options.bytes);
}

fn propertySetterAnnotation(comptime spec: anytype) []const u8 {
    const Func = @TypeOf(spec.func);
    const fn_info = @typeInfo(Func).@"fn";
    const kind = @TypeOf(spec).kind;
    const info = comptime receiverInfo(spec.func, kind, false, false);
    const all_types = comptime paramTypes(fn_info.param_types);
    const visible_types = comptime argTypes(all_types, info.hidden);
    if (visible_types.len == 0) {
        @compileError("property setter requires a value parameter");
    }
    return stub_types.paramAnnotationWithBytes(visible_types[0], spec.options.bytes);
}

fn isNullOption(comptime value: anytype) bool {
    return switch (@typeInfo(@TypeOf(value))) {
        .null => true,
        .optional => value == null,
        else => false,
    };
}

fn propertyGetterFromSpec(
    comptime spec: anytype,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) c.getter {
    if (!hasSpec(spec)) {
        @compileError(fmt.comptimePrint("{s} must be defined with alloconda.method", .{name}));
    }
    const Func = @TypeOf(spec.func);
    const kind = @TypeOf(spec).kind;
    validateUnarySpec(Func, kind, spec, name);

    const Wrapper = struct {
        fn call(self: ?*c.PyObject, _: ?*anyopaque) callconv(.c) ?*c.PyObject {
            return callSlotUnary(spec.func, self, layout, spec.options.bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
    return @ptrCast(&Wrapper.call);
}

fn propertySetterFromSpecs(comptime Specs: type, comptime layout: ClassLayout) c.setter {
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
                    const result = callSlotUnary(Specs.del.func, self, layout, Specs.del.options.bytes) catch |err| {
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
                const result = callSlotBinary(
                    Specs.set.func,
                    self,
                    value,
                    layout,
                    Specs.set.options.bytes,
                ) catch |err| {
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

/// Buffer protocol slot specification created with `py.buffer`.
///
/// Handlers are plain functions (not wrapped with `py.method`):
///
/// - `get`: `fn (self: py.Object, flags: py.BufferFlags) py.PyError!py.BufferView`
///   or `fn (state: *Payload, flags: py.BufferFlags) py.PyError!py.BufferView`.
///   A non-error `py.BufferView` return is also accepted.
/// - `release` (optional): `fn (self: py.Object, view: py.BufferRef) void` or
///   `fn (state: *Payload, view: py.BufferRef) void`, optionally returning
///   `py.PyError!void`. Errors are reported through `PyErr_WriteUnraisable`.
///
/// The wrapper owns `Py_buffer.obj` and increments the exporting object's
/// reference count on success. The release handler runs before CPython drops
/// that reference, so object-owned payload storage remains valid while the
/// export is alive.
pub const BufferSpec = struct {
    pub const is_buffer_spec = true;

    get: ffi.GetBufferProc = null,
    release: ffi.ReleaseBufferProc = null,
    get_no_dict: ffi.GetBufferProc = null,
    release_no_dict: ffi.ReleaseBufferProc = null,

    /// Select the getbuffer callback for a class layout.
    pub fn getFor(self: BufferSpec, has_dict: bool) ffi.GetBufferProc {
        return if (has_dict) self.get else self.get_no_dict;
    }

    /// Select the releasebuffer callback for a class layout.
    pub fn releaseFor(self: BufferSpec, has_dict: bool) ffi.ReleaseBufferProc {
        return if (has_dict) self.release else self.release_no_dict;
    }
};

/// Define buffer protocol slots for a class methods struct.
pub fn buffer(comptime options: anytype) BufferSpec {
    const Options = @TypeOf(options);
    const info = @typeInfo(Options);
    if (info != .@"struct") {
        @compileError("buffer options must be a struct literal");
    }

    inline for (info.@"struct".field_names) |field_name| {
        if (!mem.eql(u8, field_name, "get") and !mem.eql(u8, field_name, "release")) {
            @compileError(fmt.comptimePrint(
                "unknown buffer option '{s}'",
                .{field_name},
            ));
        }
    }
    if (!@hasField(Options, "get")) {
        @compileError("buffer requires a get handler");
    }

    const get_func = options.get;
    validateBufferGet(get_func, "<buffer get>");

    var spec: BufferSpec = .{};
    spec.get = bufferGetProc(get_func, ffi.classLayout(true));
    spec.get_no_dict = bufferGetProc(get_func, ffi.classLayout(false));
    if (comptime @hasField(Options, "release")) {
        const release_func = options.release;
        if (comptime !isNullOption(release_func)) {
            validateBufferRelease(release_func, "<buffer release>");
            spec.release = bufferReleaseProc(release_func, ffi.classLayout(true));
            spec.release_no_dict = bufferReleaseProc(release_func, ffi.classLayout(false));
        }
    }
    return spec;
}

fn bufferGetProc(comptime func: anytype, comptime layout: ClassLayout) ffi.GetBufferProc {
    const Wrapper = BufferGetWrapperType(func, layout);
    return @ptrCast(&Wrapper.call);
}

fn bufferReleaseProc(comptime func: anytype, comptime layout: ClassLayout) ffi.ReleaseBufferProc {
    const Wrapper = BufferReleaseWrapperType(func, layout);
    return @ptrCast(&Wrapper.call);
}

/// Return true if a methods-struct field is a buffer spec.
pub fn isBufferSpec(comptime value: anytype) bool {
    const info = @typeInfo(@TypeOf(value));
    return info == .@"struct" and @hasDecl(@TypeOf(value), "is_buffer_spec");
}

/// Find a buffer spec in a methods struct, rejecting multiple declarations.
pub fn findBufferSpec(comptime methods: anytype) ?BufferSpec {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") return null;
    var found: ?BufferSpec = null;
    inline for (info.@"struct".field_names) |field_name| {
        const value = @field(methods, field_name);
        if (comptime isBufferSpec(value)) {
            if (found != null) {
                @compileError("methods struct may contain at most one py.buffer spec");
            }
            found = value;
        }
    }
    return found;
}

fn bufferReceiverInfo(comptime func: anytype, comptime name: []const u8) struct { payload: bool } {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len == 0) {
        @compileError(fmt.comptimePrint("{s} handler must take a receiver parameter", .{name}));
    }
    const first = fn_info.param_types[0] orelse
        @compileError(fmt.comptimePrint("{s} receiver must have a type", .{name}));
    if (isPayloadSelfParam(first)) return .{ .payload = true };
    if (first == Object) return .{ .payload = false };
    @compileError(fmt.comptimePrint(
        "{s} receiver must be py.Object or *Payload, found {s}",
        .{ name, @typeName(first) },
    ));
}

fn validateBufferGet(comptime func: anytype, comptime name: []const u8) void {
    if (@typeInfo(@TypeOf(func)) != .@"fn") {
        @compileError(fmt.comptimePrint("{s} handler must be a function", .{name}));
    }
    _ = bufferReceiverInfo(func, name);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len != 2) {
        @compileError(fmt.comptimePrint("{s} handler must take (self, flags)", .{name}));
    }
    const flags_type = fn_info.param_types[1] orelse @compileError("flags parameter must have a type");
    if (flags_type != types.BufferFlags) {
        @compileError(fmt.comptimePrint(
            "{s} flags parameter must be py.BufferFlags, found {s}",
            .{ name, @typeName(flags_type) },
        ));
    }
    const ret_type = fn_info.return_type orelse
        @compileError(fmt.comptimePrint("{s} handler must return py.BufferView", .{name}));
    const payload = switch (@typeInfo(ret_type)) {
        .error_union => |eu| eu.payload,
        else => ret_type,
    };
    if (payload != types.BufferView) {
        @compileError(fmt.comptimePrint(
            "{s} handler must return py.BufferView or py.PyError!py.BufferView, found {s}",
            .{ name, @typeName(ret_type) },
        ));
    }
}

fn validateBufferRelease(comptime func: anytype, comptime name: []const u8) void {
    if (@typeInfo(@TypeOf(func)) != .@"fn") {
        @compileError(fmt.comptimePrint("{s} handler must be a function", .{name}));
    }
    _ = bufferReceiverInfo(func, name);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len != 2) {
        @compileError(fmt.comptimePrint("{s} handler must take (self, view)", .{name}));
    }
    const view_type = fn_info.param_types[1] orelse @compileError("view parameter must have a type");
    if (view_type != types.BufferRef) {
        @compileError(fmt.comptimePrint(
            "{s} view parameter must be py.BufferRef, found {s}",
            .{ name, @typeName(view_type) },
        ));
    }
    const ret_type = fn_info.return_type orelse
        @compileError(fmt.comptimePrint("{s} handler must return void", .{name}));
    const payload = switch (@typeInfo(ret_type)) {
        .error_union => |eu| eu.payload,
        else => ret_type,
    };
    if (payload != void) {
        @compileError(fmt.comptimePrint(
            "{s} handler must return void or py.PyError!void, found {s}",
            .{ name, @typeName(ret_type) },
        ));
    }
}

/// Build an array of PyMethodDef from a struct of methods.
/// Property specs in the struct are skipped; they are emitted as getset slots.
pub fn buildMethodDefs(
    comptime methods: anytype,
    comptime layout: ClassLayout,
) [methodCount(methods) + 1]c.PyMethodDef {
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
        if (comptime isPropertySpec(spec) or isBufferSpec(spec) or isSlotOnlyField(field_name)) continue;
        const Func = @TypeOf(spec.func);
        const kind = @TypeOf(spec).kind;
        defs[index] = buildMethodDef(Func, field_name, kind, spec, layout);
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

/// Return true for slot-only class methods-struct fields that are wired as
/// CPython slots but not emitted as Python methods (currently `__send__` for
/// `Py_am_send`).
///
/// These fields are only valid in `py.Class` / `py.BaseClass` methods structs.
pub fn isSlotOnlyField(comptime field_name: []const u8) bool {
    return mem.eql(u8, field_name, "__send__");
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
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (kind != .instance) {
        @compileError("__call__ must be defined with alloconda.method");
    }

    const func = spec.func;
    const options = spec.options;
    rejectModuleState(options, "__call__");
    validateArgNames(
        func,
        options.args,
        kind,
        options.py_self,
        false,
        options.options_param,
        options.options_positional,
    );
    validateDefaultsFor(
        func,
        options.args,
        options.defaults,
        kind,
        options.py_self,
        false,
        options.name orelse "__call__",
        options.options_param,
        options.options_positional,
        options.bytes,
    );

    const Wrapper = CallWrapperType(
        func,
        options.args,
        options.defaults,
        true,
        options.py_self,
        options.options_param,
        options.options_positional,
        layout,
        options.bytes,
    );
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_new slot for a __new__ method spec.
pub fn newSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateNewSpec(Func, kind, spec, "__new__");
    const Wrapper = NewWrapperType(
        spec.func,
        spec.options.args,
        spec.options.defaults,
        spec.options.py_self,
        spec.options.options_param,
        spec.options.options_positional,
        layout,
        spec.options.bytes,
    );
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_finalize/tp_del slot for a __del__ method spec.
pub fn delSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, "__del__");
    const Wrapper = DelWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_init slot for a __init__ method spec.
pub fn initSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateInitSpec(Func, kind, spec, "__init__");
    const Wrapper = InitWrapperType(
        spec.func,
        spec.options.args,
        spec.options.defaults,
        spec.options.py_self,
        spec.options.options_param,
        spec.options.options_positional,
        layout,
        spec.options.bytes,
    );
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_getattro slot from __getattribute__/__getattr__ specs.
pub fn getAttrSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.getattribute) or hasSpec(Specs.getattr);
    if (!has_any) return null;
    validateGetAttrSpecs(Specs);
    const Wrapper = GetAttrWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_setattro slot from __setattr__/__delattr__ specs.
pub fn setAttrSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateSetAttrSpecs(Specs);
    const Wrapper = SetAttrWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_descr_get slot for a __get__ method spec.
pub fn descrGetSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateTernarySpec(Func, kind, spec, name);
    const Wrapper = DescrGetWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_descr_set slot from __set__/__delete__ specs.
pub fn descrSetSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateDescrSpecs(Specs);
    const Wrapper = DescrSetWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a unary slot (self) that returns a Python object.
pub fn unarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = UnaryWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a `Py_am_send` slot from a slot-only `.__send__` method spec.
///
/// The handler must be an instance `py.method` with a `py.Object`,
/// `?py.Object`, or `*Payload` receiver plus one sent-value parameter, and must
/// return `py.SendResult(T)` or `py.PyError!py.SendResult(T)`.
pub fn sendSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateSendSpec(Func, kind, spec, name);
    const Wrapper = SendWrapperType(spec.func, layout, spec.options.bytes);
    comptime {
        const typed: ffi.SendFunc = &Wrapper.call;
        _ = typed;
    }
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a binary slot (self, arg) that returns a Python object.
pub fn binarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = BinaryWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __len__-style slot (self) that returns Py_ssize_t.
pub fn lenSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = LenWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __hash__-style slot (self) that returns Py_hash_t.
pub fn hashSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = HashWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __bool__-style slot (self) that returns c_int.
pub fn boolSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateUnarySpec(Func, kind, spec, name);
    const Wrapper = BoolWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a __contains__-style slot (self, value) that returns c_int.
pub fn boolBinarySlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = BoolBinaryWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a ternary slot (self, arg0, arg1) that returns a Python object.
pub fn powSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateTernarySpec(Func, kind, spec, name);
    const Wrapper = PowWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence item slot (self, index) that returns a Python object.
pub fn seqItemSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = SeqItemWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence repeat slot (self, count) that returns a Python object.
pub fn seqRepeatSlotFromSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    validateBinarySpec(Func, kind, spec, name);
    const Wrapper = SeqRepeatWrapperType(spec.func, layout, spec.options.bytes);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a sequence assign slot (self, index, value) for set/del.
pub fn seqAssItemSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    validateSequenceSpecs(Specs);
    const Wrapper = SeqAssItemWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

/// Build a tp_richcompare slot from a set of comparison method specs.
pub fn richCompareSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.eq) or hasSpec(Specs.ne) or hasSpec(Specs.lt) or
        hasSpec(Specs.le) or hasSpec(Specs.gt) or hasSpec(Specs.ge);
    if (!has_any) return null;
    validateCompareSpecs(Specs);
    const Wrapper = RichCompareWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

fn buildBinarySlot(
    comptime Specs: type,
    comptime decl: []const u8,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return binarySlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name, layout);
}

fn buildUnarySlot(
    comptime Specs: type,
    comptime decl: []const u8,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return unarySlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name, layout);
}

fn buildPowSlot(
    comptime Specs: type,
    comptime decl: []const u8,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return powSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name, layout);
}

fn buildBoolSlot(
    comptime Specs: type,
    comptime decl: []const u8,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return boolSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name, layout);
}

fn buildLenSlot(
    comptime Specs: type,
    comptime decl: []const u8,
    comptime name: []const u8,
    comptime layout: ClassLayout,
) ?*anyopaque {
    if (!@hasDecl(Specs, decl)) return null;
    const spec = @field(Specs, decl);
    if (!hasSpec(spec)) return null;
    return lenSlotFromSpec(@TypeOf(spec.func), @TypeOf(spec).kind, spec, name, layout);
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
pub fn mappingSlotsFromSpecs(comptime Specs: type, comptime layout: ClassLayout) MappingSlots {
    const has_any = comptime hasSpec(Specs.get) or hasSpec(Specs.set) or hasSpec(Specs.del) or
        hasSpec(Specs.len);
    if (!has_any) return .{};
    validateMappingSpecs(Specs);

    return .{
        .length = buildLenSlot(Specs, "len", "__len__", layout),
        .subscript = buildBinarySlot(Specs, "get", "__getitem__", layout),
        .ass_subscript = if (comptime hasSpec(Specs.set) or hasSpec(Specs.del))
            assSubscriptSlotFromSpecs(Specs, layout)
        else
            null,
    };
}

/// Build number slots from arithmetic specs.
pub fn numberSlotsFromSpecs(comptime Specs: type, comptime layout: ClassLayout) NumberSlots {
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
        .add = buildBinarySlot(Specs, "add", "__add__", layout),
        .sub = buildBinarySlot(Specs, "sub", "__sub__", layout),
        .mul = buildBinarySlot(Specs, "mul", "__mul__", layout),
        .truediv = buildBinarySlot(Specs, "truediv", "__truediv__", layout),
        .floordiv = buildBinarySlot(Specs, "floordiv", "__floordiv__", layout),
        .mod = buildBinarySlot(Specs, "mod", "__mod__", layout),
        .pow = buildPowSlot(Specs, "pow", "__pow__", layout),
        .divmod = buildBinarySlot(Specs, "divmod", "__divmod__", layout),
        .matmul = buildBinarySlot(Specs, "matmul", "__matmul__", layout),
        .neg = buildUnarySlot(Specs, "neg", "__neg__", layout),
        .pos = buildUnarySlot(Specs, "pos", "__pos__", layout),
        .abs = buildUnarySlot(Specs, "abs", "__abs__", layout),
        .invert = buildUnarySlot(Specs, "invert", "__invert__", layout),
        .and_op = buildBinarySlot(Specs, "and_op", "__and__", layout),
        .or_op = buildBinarySlot(Specs, "or_op", "__or__", layout),
        .xor_op = buildBinarySlot(Specs, "xor_op", "__xor__", layout),
        .lshift = buildBinarySlot(Specs, "lshift", "__lshift__", layout),
        .rshift = buildBinarySlot(Specs, "rshift", "__rshift__", layout),
        .as_int = buildUnarySlot(Specs, "as_int", "__int__", layout),
        .as_float = buildUnarySlot(Specs, "as_float", "__float__", layout),
        .as_index = buildUnarySlot(Specs, "as_index", "__index__", layout),
        .bool_slot = buildBoolSlot(Specs, "bool_method", "__bool__", layout),
        .inplace_add = buildBinarySlot(Specs, "iadd", "__iadd__", layout),
        .inplace_sub = buildBinarySlot(Specs, "isub", "__isub__", layout),
        .inplace_mul = buildBinarySlot(Specs, "imul", "__imul__", layout),
        .inplace_truediv = buildBinarySlot(Specs, "itruediv", "__itruediv__", layout),
        .inplace_floordiv = buildBinarySlot(Specs, "ifloordiv", "__ifloordiv__", layout),
        .inplace_mod = buildBinarySlot(Specs, "imod", "__imod__", layout),
        .inplace_pow = buildPowSlot(Specs, "ipow", "__ipow__", layout),
        .inplace_and = buildBinarySlot(Specs, "iand", "__iand__", layout),
        .inplace_or = buildBinarySlot(Specs, "ior", "__ior__", layout),
        .inplace_xor = buildBinarySlot(Specs, "ixor", "__ixor__", layout),
        .inplace_lshift = buildBinarySlot(Specs, "ilshift", "__ilshift__", layout),
        .inplace_rshift = buildBinarySlot(Specs, "irshift", "__irshift__", layout),
        .inplace_matmul = buildBinarySlot(Specs, "imatmul", "__imatmul__", layout),
    };
}

fn buildMethodDef(
    comptime Func: type,
    comptime field_name: []const u8,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime layout: ClassLayout,
) c.PyMethodDef {
    const func = spec.func;
    const options = spec.options;
    if (@typeInfo(@TypeOf(func)) != .@"fn") {
        @compileError("method func must be a function");
    }

    const name = options.name orelse cstr(field_name);
    const include_self = kind.includesSelf();
    validateArgNames(
        func,
        options.args,
        kind,
        options.py_self,
        options.module_state,
        options.options_param,
        options.options_positional,
    );
    validateDefaultsFor(
        func,
        options.args,
        options.defaults,
        kind,
        options.py_self,
        options.module_state,
        name,
        options.options_param,
        options.options_positional,
        options.bytes,
    );
    const mode = comptime compareMethodMode(field_name);
    const Wrapper = WrapperType(
        func,
        options.args,
        options.defaults,
        include_self,
        options.py_self,
        options.module_state,
        options.options_param,
        options.options_positional,
        mode,
        layout,
        options.bytes,
    );

    return .{
        .ml_name = name,
        .ml_meth = @ptrCast(&Wrapper.call),
        .ml_flags = methodFlags(func, options.args, kind, options.py_self, options.module_state, options.options_param),
        .ml_doc = cPtr(options.doc),
    };
}

fn CallWrapperType(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
    comptime include_self: bool,
    comptime py_self: bool,
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            if (comptime options_param) {
                return callImplOptions(
                    func,
                    self,
                    args,
                    kwargs,
                    arg_names,
                    include_self,
                    py_self,
                    false,
                    defaults,
                    options_positional,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            if (arg_names) |names| {
                return callImplKw(
                    func,
                    self,
                    args,
                    kwargs,
                    names,
                    include_self,
                    py_self,
                    false,
                    defaults,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            rejectUnexpectedKwargs(kwargs) catch |err| {
                errors.setPythonError(err);
                return null;
            };

            return callImpl(
                func,
                self,
                args,
                include_self,
                py_self,
                false,
                defaults,
                .python,
                layout,
                bytes,
            ) catch |err| {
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
    comptime py_self: bool,
    comptime module_state: bool,
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime mode: CallMode,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) type {
    if (comptime options_param) {
        return struct {
            fn call(
                self: ?*c.PyObject,
                args: ?*c.PyObject,
                kwargs: ?*c.PyObject,
            ) callconv(.c) ?*c.PyObject {
                return callImplOptions(
                    func,
                    self,
                    args,
                    kwargs,
                    arg_names,
                    include_self,
                    py_self,
                    module_state,
                    defaults,
                    options_positional,
                    mode,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }
        };
    }
    const has_keywords = arg_names != null;
    if (has_keywords) {
        return struct {
            fn call(
                self: ?*c.PyObject,
                args: ?*c.PyObject,
                kwargs: ?*c.PyObject,
            ) callconv(.c) ?*c.PyObject {
                return callImplKw(
                    func,
                    self,
                    args,
                    kwargs,
                    arg_names.?,
                    include_self,
                    py_self,
                    module_state,
                    defaults,
                    mode,
                    layout,
                    bytes,
                ) catch |err| {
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
            return callImpl(
                func,
                self,
                args,
                include_self,
                py_self,
                module_state,
                defaults,
                mode,
                layout,
                bytes,
            ) catch |err| {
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
    comptime py_self: bool,
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) c_int {
            const result = if (comptime options_param)
                callImplOptions(
                    func,
                    self,
                    args,
                    kwargs,
                    arg_names,
                    true,
                    py_self,
                    false,
                    defaults,
                    options_positional,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                }
            else if (arg_names) |names|
                callImplKw(
                    func,
                    self,
                    args,
                    kwargs,
                    names,
                    true,
                    py_self,
                    false,
                    defaults,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                }
            else blk: {
                rejectUnexpectedKwargs(kwargs) catch |err| {
                    errors.setPythonError(err);
                    return -1;
                };
                break :blk callImpl(
                    func,
                    self,
                    args,
                    true,
                    py_self,
                    false,
                    defaults,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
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
    comptime py_self: bool,
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) type {
    return struct {
        fn call(
            type_obj: ?*c.PyObject,
            args: ?*c.PyObject,
            kwargs: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            if (comptime options_param) {
                return callImplOptions(
                    func,
                    type_obj,
                    args,
                    kwargs,
                    arg_names,
                    true,
                    py_self,
                    false,
                    defaults,
                    options_positional,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            if (arg_names) |names| {
                return callImplKw(
                    func,
                    type_obj,
                    args,
                    kwargs,
                    names,
                    true,
                    py_self,
                    false,
                    defaults,
                    .python,
                    layout,
                    bytes,
                ) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
            }

            rejectUnexpectedKwargs(kwargs) catch |err| {
                errors.setPythonError(err);
                return null;
            };

            return callImpl(func, type_obj, args, true, py_self, false, defaults, .python, layout, bytes) catch |err| {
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
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    return callImpl(func, self_obj, null, true, false, false, null, .python, layout, bytes);
}

const SendSlotStep = struct {
    kind: enum { yielded, returned },
    /// New reference owned by the caller.
    value: *c.PyObject,
};

fn sendPayloadToPy(comptime T: type, value: T, comptime bytes: bool) PyError!*c.PyObject {
    if (comptime T == void) return pyNoneOwned();
    return types.toPyMode(T, value, types.conversionMode(bytes));
}

/// Call a send slot (self, value) and convert `SendResult(T)` to a raw
/// `PYGEN_NEXT`/`PYGEN_RETURN` step plus a new-reference value.
fn callSlotSend(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    value_obj: ?*c.PyObject,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!SendSlotStep {
    const byte_mode = comptime types.conversionMode(bytes);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = comptime paramTypes(fn_info.param_types);
    const info = comptime receiverInfo(func, .instance, false, false);
    const value_type = params[info.hidden];
    const ret_type = fn_info.return_type orelse
        @compileError("__send__ handler must return py.SendResult(T) or py.PyError!py.SendResult(T)");
    const ret_is_error_union = @typeInfo(ret_type) == .error_union;
    const ret_payload = switch (@typeInfo(ret_type)) {
        .error_union => |eu| eu.payload,
        else => ret_type,
    };
    const send_payload = comptime types.sendResultPayload(ret_payload) orelse
        @compileError("__send__ handler must return py.SendResult(T) or py.PyError!py.SendResult(T)");

    var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
    var auto_done: [params.len]bool = @splat(false);
    defer cleanupAutoAdapters(func, &tuple, auto_done[0..]);
    try assignReceiver(func, true, false, false, self_obj, &tuple, layout);
    tuple[info.hidden] = try types.fromPyMode(value_type, value_obj, byte_mode);
    if (markAutoAdapter(value_type, &tuple[info.hidden])) auto_done[info.hidden] = true;

    const handler_result = if (comptime ret_is_error_union) blk: {
        const value = @call(.auto, func, tuple) catch |err| {
            errors.setPythonError(err);
            return error.PythonError;
        };
        break :blk value;
    } else @call(.auto, func, tuple);

    const converted = switch (handler_result) {
        .yielded => |payload| blk: {
            const py_value = sendPayloadToPy(send_payload, payload, bytes) catch |err| {
                errors.setPythonError(err);
                return error.PythonError;
            };
            break :blk SendSlotStep{ .kind = .yielded, .value = py_value };
        },
        .returned => |payload| blk: {
            const py_value = sendPayloadToPy(send_payload, payload, bytes) catch |err| {
                errors.setPythonError(err);
                return error.PythonError;
            };
            break :blk SendSlotStep{ .kind = .returned, .value = py_value };
        },
    };
    finishAutoAdapters(func, &tuple, auto_done[0..]) catch |err| {
        PyObject.decRef(converted.value);
        errors.setPythonError(err);
        return error.PythonError;
    };
    return converted;
}

/// Call a binary slot (self, arg) by packing args into a tuple and dispatching.
/// This matches slots like __add__, __getattr__, __contains__, etc.
fn callSlotBinary(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(1, .{arg0});
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, false, false, null, .python, layout, bytes);
}

/// Call a ternary slot (self, arg0, arg1) using a positional tuple.
/// Used for slots like __setitem__ and descriptor __set__.
fn callSlotTernary(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    arg0: ?*c.PyObject,
    arg1: ?*c.PyObject,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(2, .{ arg0, arg1 });
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, false, false, null, .python, layout, bytes);
}

/// Call an index-based slot where Python passes a Py_ssize_t index.
/// We box the index into a Python int before dispatching to the Zig method.
fn callSlotBinaryIndex(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    index: c.Py_ssize_t,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    var index_obj: ?*c.PyObject = try PyLong.fromLongLong(index);
    errdefer if (index_obj) |obj| PyObject.decRef(obj);

    const args_obj = try PyTuple.new(1);
    errdefer PyObject.decRef(args_obj);

    try PyTuple.setItem(args_obj, 0, index_obj.?);
    index_obj = null;

    return callImpl(func, self_obj, args_obj, true, false, false, null, .python, layout, bytes);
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

fn SendWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(
            self: [*c]c.PyObject,
            value: [*c]c.PyObject,
            result: [*c][*c]c.PyObject,
        ) callconv(.c) c.PySendResult {
            if (result != null) result[0] = null;
            const self_obj: ?*c.PyObject = if (self == null) null else @as(*c.PyObject, @ptrCast(self));
            const value_obj: ?*c.PyObject = if (value == null) null else @as(*c.PyObject, @ptrCast(value));
            const step = callSlotSend(func, self_obj, value_obj, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return c.PYGEN_ERROR;
            };
            if (result == null) {
                PyObject.decRef(step.value);
                errors.setError(.RuntimeError, "Py_am_send called with a null result pointer");
                return c.PYGEN_ERROR;
            }
            result[0] = step.value;
            return if (step.kind == .yielded) c.PYGEN_NEXT else c.PYGEN_RETURN;
        }
    };
}

fn UnaryWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return callSlotUnary(func, self, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn BinaryWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject, arg: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return callSlotBinary(func, self, arg, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn LenWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c.Py_ssize_t {
            const result = callSlotUnary(func, self, layout, bytes) catch |err| {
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

fn HashWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c.Py_hash_t {
            const result = callSlotUnary(func, self, layout, bytes) catch |err| {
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

fn BoolWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) c_int {
            const result = callSlotUnary(func, self, layout, bytes) catch |err| {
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

fn BoolBinaryWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject, arg: ?*c.PyObject) callconv(.c) c_int {
            const result = callSlotBinary(func, self, arg, layout, bytes) catch |err| {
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

fn DelWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject) callconv(.c) void {
            // Finalizers can run while another exception is active (for
            // example during error unwinding). Save and restore it so only
            // exceptions from __del__ itself are reported as unraisable,
            // matching CPython's slot_tp_finalize behavior.
            const saved = errors.saveError();
            defer saved.restore();
            const result = callSlotUnary(func, self, layout, bytes) catch |err| {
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

fn SeqItemWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject, index: c.Py_ssize_t) callconv(.c) ?*c.PyObject {
            return callSlotBinaryIndex(func, self, index, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn SeqRepeatWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(self: ?*c.PyObject, count: c.Py_ssize_t) callconv(.c) ?*c.PyObject {
            return callSlotBinaryIndex(func, self, count, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn SeqAssItemWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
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
                    const result = callImpl(
                        func,
                        self,
                        args_obj,
                        true,
                        false,
                        false,
                        null,
                        .python,
                        layout,
                        spec.options.bytes,
                    ) catch |err| {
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
                const result = callImpl(
                    func,
                    self,
                    args_obj,
                    true,
                    false,
                    false,
                    null,
                    .python,
                    layout,
                    spec.options.bytes,
                ) catch |err| {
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
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgsAllowNoneLast(arg0, arg1);
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, false, false, null, .python, layout, bytes);
}

fn PowWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            arg0: ?*c.PyObject,
            arg1: ?*c.PyObject,
        ) callconv(.c) ?*c.PyObject {
            return callSlotPow(func, self, arg0, arg1, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn callBufferGet(
    comptime func: anytype,
    self_obj: *c.PyObject,
    flags: types.BufferFlags,
    comptime layout: ClassLayout,
) anyerror!types.BufferView {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const receiver_type = fn_info.param_types[0].?;
    const receiver = try receiverValue(receiver_type, self_obj, layout);
    const ret_type = fn_info.return_type.?;
    if (@typeInfo(ret_type) == .error_union) {
        return @call(.auto, func, .{ receiver, flags });
    }
    return @call(.auto, func, .{ receiver, flags });
}

fn BufferGetWrapperType(comptime func: anytype, comptime layout: ClassLayout) type {
    return struct {
        fn call(
            obj_ptr: [*c]c.PyObject,
            view_ptr: [*c]c.Py_buffer,
            raw_flags: c_int,
        ) callconv(.c) c_int {
            if (obj_ptr == null) {
                errors.setError(.BufferError, "buffer export requires an object");
                return -1;
            }
            if (view_ptr == null) return 0;
            const obj: *c.PyObject = @ptrCast(obj_ptr);
            const view: *c.Py_buffer = @ptrCast(view_ptr);
            const flags: types.BufferFlags = .{ .raw = raw_flags };
            const desc = callBufferGet(func, obj, flags, layout) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            desc.fillPyBuffer(view, obj, raw_flags) catch |err| {
                errors.setPythonError(err);
                return -1;
            };
            return 0;
        }
    };
}

fn callBufferRelease(
    comptime func: anytype,
    self_obj: *c.PyObject,
    raw: *const c.Py_buffer,
    comptime layout: ClassLayout,
) anyerror!void {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const receiver_type = fn_info.param_types[0].?;
    const receiver = try receiverValue(receiver_type, self_obj, layout);
    const ref: types.BufferRef = .{ .raw = raw };
    const ret_type = fn_info.return_type.?;
    if (@typeInfo(ret_type) == .error_union) {
        return @call(.auto, func, .{ receiver, ref });
    }
    @call(.auto, func, .{ receiver, ref });
    return;
}

fn BufferReleaseWrapperType(comptime func: anytype, comptime layout: ClassLayout) type {
    return struct {
        fn call(obj_ptr: [*c]c.PyObject, view_ptr: [*c]c.Py_buffer) callconv(.c) void {
            if (obj_ptr == null or view_ptr == null) return;
            const obj: *c.PyObject = @ptrCast(obj_ptr);
            const view: *const c.Py_buffer = @ptrCast(view_ptr);
            const saved = errors.saveError();
            defer saved.restore();
            callBufferRelease(func, obj, view, layout) catch |err| {
                errors.setPythonError(err);
                if (errors.errorOccurred()) {
                    PyErr.writeUnraisable(obj);
                }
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
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const args_obj = try tupleFromArgs(1, .{arg0});
    defer PyObject.decRef(args_obj);
    return callImpl(func, self_obj, args_obj, true, false, false, null, .compare, layout, bytes);
}

fn RichCompareWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
    return struct {
        fn call(
            self: ?*c.PyObject,
            other: ?*c.PyObject,
            op: c_int,
        ) callconv(.c) ?*c.PyObject {
            return switch (op) {
                c.Py_EQ => compareCall(Specs.eq, self, other, layout),
                c.Py_NE => compareCall(Specs.ne, self, other, layout),
                c.Py_LT => compareCall(Specs.lt, self, other, layout),
                c.Py_LE => compareCall(Specs.le, self, other, layout),
                c.Py_GT => compareCall(Specs.gt, self, other, layout),
                c.Py_GE => compareCall(Specs.ge, self, other, layout),
                else => returnNotImplemented(),
            };
        }
    };
}

fn compareCall(
    comptime spec: anytype,
    self_obj: ?*c.PyObject,
    other_obj: ?*c.PyObject,
    comptime layout: ClassLayout,
) ?*c.PyObject {
    if (comptime !hasSpec(spec)) return returnNotImplemented();
    const func = spec.func;
    return callSlotCompare(func, self_obj, other_obj, layout, spec.options.bytes) catch |err| {
        errors.setPythonError(err);
        return null;
    };
}

fn AssSubscriptWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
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
                    const result = callSlotTernary(func, self, key, val, layout, spec.options.bytes) catch |err| {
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
                const result = callSlotBinary(func, self, key, layout, spec.options.bytes) catch |err| {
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

fn GetAttrWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
    return struct {
        fn call(self: ?*c.PyObject, name: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            if (comptime hasSpec(Specs.getattribute)) {
                const spec = Specs.getattribute;
                const result = callSlotBinary(spec.func, self, name, layout, spec.options.bytes) catch |err| {
                    errors.setPythonError(err);
                    return null;
                };
                if (result) |obj| return obj;
                if (comptime hasSpec(Specs.getattr)) {
                    if (PyErr.exceptionMatches(.AttributeError)) {
                        PyErr.clear();
                        return callSlotBinary(
                            Specs.getattr.func,
                            self,
                            name,
                            layout,
                            Specs.getattr.options.bytes,
                        ) catch |err| {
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
                        return callSlotBinary(
                            Specs.getattr.func,
                            self,
                            name,
                            layout,
                            Specs.getattr.options.bytes,
                        ) catch |err| {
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

fn SetAttrWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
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
                    const result = callSlotTernary(func, self, name, val, layout, spec.options.bytes) catch |err| {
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
                const result = callSlotBinary(func, self, name, layout, spec.options.bytes) catch |err| {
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

fn DescrGetWrapperType(comptime func: anytype, comptime layout: ClassLayout, comptime bytes: bool) type {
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
            return callImpl(func, self, args_obj, true, false, false, null, .python, layout, bytes) catch |err| {
                errors.setPythonError(err);
                return null;
            };
        }
    };
}

fn DescrSetWrapperType(comptime Specs: type, comptime layout: ClassLayout) type {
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
                    const result = callImpl(
                        func,
                        self,
                        args_obj,
                        true,
                        false,
                        false,
                        null,
                        .python,
                        layout,
                        spec.options.bytes,
                    ) catch |err| {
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
                const result = callImpl(
                    func,
                    self,
                    args_obj,
                    true,
                    false,
                    false,
                    null,
                    .python,
                    layout,
                    spec.options.bytes,
                ) catch |err| {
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

fn assSubscriptSlotFromSpecs(comptime Specs: type, comptime layout: ClassLayout) ?*anyopaque {
    const has_any = comptime hasSpec(Specs.set) or hasSpec(Specs.del);
    if (!has_any) return null;
    const Wrapper = AssSubscriptWrapperType(Specs, layout);
    return @ptrCast(@constCast(&Wrapper.call));
}

fn methodFlags(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime kind: MethodKind,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime options_param: bool,
) c_int {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const hidden = comptime receiverInfo(func, kind, py_self, module_state).hidden;
    const arg_count = fn_info.param_types.len - hidden;
    const base = if (!options_param and arg_count == 0 and arg_names == null) c.METH_NOARGS else c.METH_VARARGS;
    var flags: c_int = if (arg_names == null and !options_param) base else base | c.METH_KEYWORDS;
    switch (kind) {
        .classmethod => flags |= c.METH_CLASS,
        .staticmethod => flags |= c.METH_STATIC,
        else => {},
    }
    return flags;
}

/// Return true for the alloconda typed IO adapter parameter types, including
/// optional parameters of those types. Auto-cleanup is intentionally limited
/// to these types and never inspects arbitrary user structs for `deinit`.
fn isIoAdapterType(comptime T: type) bool {
    if (comptime isOptionalType(T)) {
        return isIoAdapterType(@typeInfo(T).optional.child);
    }
    return T == types.IoBufferedReader or
        T == types.IoUnbufferedReader or
        T == types.IoBufferedWriter or
        T == types.IoUnbufferedWriter;
}

fn isBufferedWriterType(comptime T: type) bool {
    if (comptime isOptionalType(T)) {
        return isBufferedWriterType(@typeInfo(T).optional.child);
    }
    return T == types.IoBufferedWriter;
}

/// Mark a converted adapter as owned by the binding call. Returns true when
/// the parameter is one of the managed adapter types.
fn markAutoAdapter(comptime T: type, value: *T) bool {
    if (comptime !isIoAdapterType(T)) return false;
    if (comptime isOptionalType(T)) {
        if (value.*) |*inner| {
            _ = markAutoAdapter(@typeInfo(T).optional.child, inner);
        }
        return true;
    }
    switch (T) {
        types.IoBufferedReader => value.markManaged(),
        types.IoUnbufferedReader => value.markManaged(),
        types.IoBufferedWriter => value.markManaged(),
        types.IoUnbufferedWriter => value.markManaged(),
        else => unreachable,
    }
    return true;
}

fn deinitAutoAdapter(comptime T: type, value: *T) void {
    if (comptime isOptionalType(T)) {
        if (value.*) |*inner| {
            deinitAutoAdapter(@typeInfo(T).optional.child, inner);
        }
        return;
    }
    switch (T) {
        types.IoBufferedReader, types.IoUnbufferedReader => value.deinitManaged(),
        types.IoBufferedWriter, types.IoUnbufferedWriter => value.deinitManaged(),
        else => {},
    }
}

fn finishAutoAdapter(comptime T: type, value: *T) PyError!void {
    if (comptime isOptionalType(T)) {
        if (value.*) |*inner| {
            return finishAutoAdapter(@typeInfo(T).optional.child, inner);
        }
        return;
    }
    if (comptime T == types.IoBufferedWriter) {
        try value.flushForFinish();
    }
}

fn cleanupAutoAdapters(
    comptime func: anytype,
    tuple: *meta.ArgsTuple(@TypeOf(func)),
    done: []const bool,
) void {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = comptime paramTypes(fn_info.param_types);
    inline for (params, 0..) |T, i| {
        if (comptime isIoAdapterType(T)) {
            if (done[i]) deinitAutoAdapter(T, &tuple[i]);
        }
    }
}

fn finishAutoAdapters(
    comptime func: anytype,
    tuple: *meta.ArgsTuple(@TypeOf(func)),
    done: []const bool,
) PyError!void {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = comptime paramTypes(fn_info.param_types);
    inline for (params, 0..) |T, i| {
        if (comptime isBufferedWriterType(T)) {
            if (done[i]) try finishAutoAdapter(T, &tuple[i]);
        }
    }
}

/// Flush buffered writers on a successful handler return, then release the
/// result when finalization fails so the Python exception can win.
fn finishAutoResult(
    comptime func: anytype,
    tuple: *meta.ArgsTuple(@TypeOf(func)),
    done: []const bool,
    result: ?*c.PyObject,
) ?*c.PyObject {
    if (result == null) return null;
    finishAutoAdapters(func, tuple, done) catch |err| {
        PyObject.decRef(result.?);
        errors.setPythonError(err);
        return null;
    };
    return result;
}

fn defaultBytesMode(comptime T: type, comptime bytes: bool) bool {
    if (!bytes) return false;
    if (comptime isMaybeType(T)) return defaultBytesMode(MaybePayload(T), bytes);
    if (comptime isOptionalType(T)) return defaultBytesMode(@typeInfo(T).optional.child, bytes);
    return T == []const u8 or T == [:0]const u8;
}

fn isOptionalLike(comptime T: type) bool {
    return isOptionalType(T) or isMaybeType(T);
}

/// Convert a comptime default value for parameter type `T`, preserving the
/// three-state `py.Maybe(T)` representation (`.none` for a Python None default
/// and `.value` for any other default).
fn convertDefaultValue(
    comptime T: type,
    comptime default_value: DefaultValue,
    comptime bytes: bool,
    comptime byte_mode: types.ByteMode,
    default_obj: *?*c.PyObject,
) PyError!T {
    if (comptime isMaybeType(T)) {
        return switch (default_value) {
            .none => @as(T, .none),
            else => blk: {
                const Payload = MaybePayload(T);
                const obj = try default_value.toPyObject(Payload, bytes);
                default_obj.* = obj;
                break :blk @as(T, .{ .value = try types.fromPyMode(Payload, obj, byte_mode) });
            },
        };
    }
    const obj = try default_value.toPyObject(T, bytes);
    default_obj.* = obj;
    const value = try types.fromPyMode(T, obj, byte_mode);
    return value;
}

fn callImpl(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    args: ?*c.PyObject,
    comptime include_self: bool,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime defaults: ?[]const DefaultValue,
    comptime mode: CallMode,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const byte_mode = comptime types.conversionMode(bytes);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = fn_info.param_types;

    const param_type_list = comptime paramTypes(params);
    const arg_offset = comptime hiddenReceiverCount(func, include_self, py_self, module_state);
    const arg_count = params.len - arg_offset;

    if (arg_count == 0) {
        var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
        try assignReceiver(func, include_self, py_self, module_state, self_obj, &tuple, layout);
        return callAndConvert(func, tuple, mode, bytes);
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
    var auto_done: [params.len]bool = @splat(false);
    defer cleanupAutoAdapters(func, &tuple, auto_done[0..]);
    try assignReceiver(func, include_self, py_self, module_state, self_obj, &tuple, layout);

    inline for (arg_type_list, 0..) |T, i| {
        const param_index = i + arg_offset;
        if (i < got) {
            const item = try PyTuple.getItem(args_obj.?, i);
            const value = try types.fromPyMode(T, item, byte_mode);
            tuple[param_index] = value;
            if (markAutoAdapter(T, &tuple[param_index])) auto_done[param_index] = true;
        } else if (comptime hasDefault(defaults, arg_count, i)) {
            const default_value = comptime defaultForParam(defaults, arg_count, i).?;
            tuple[param_index] = try convertDefaultValue(
                T,
                default_value,
                bytes,
                byte_mode,
                &default_objs[i - first_default],
            );
            if (markAutoAdapter(T, &tuple[param_index])) auto_done[param_index] = true;
        } else if (comptime isMaybeType(T)) {
            tuple[param_index] = .unset;
        } else if (comptime isOptionalType(T)) {
            tuple[param_index] = null;
        } else {
            return setArgCountError(min_args, max_args, got);
        }
    }

    const result = callAndConvert(func, tuple, mode, bytes);
    return finishAutoResult(func, &tuple, auto_done[0..], result);
}

fn callImplKw(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    args: ?*c.PyObject,
    kwargs: ?*c.PyObject,
    comptime arg_names: []const [:0]const u8,
    comptime include_self: bool,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime defaults: ?[]const DefaultValue,
    comptime mode: CallMode,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const byte_mode = comptime types.conversionMode(bytes);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = fn_info.param_types;
    const sig = comptime parseSignature(arg_names);

    const param_type_list = comptime paramTypes(params);
    const arg_offset = comptime hiddenReceiverCount(func, include_self, py_self, module_state);
    const arg_type_list = comptime argTypes(param_type_list, arg_offset);
    if (sig.param_count != arg_type_list.len) {
        @compileError("arg_names must match parameter count");
    }

    const defaults_len = comptime defaultsCount(defaults);
    const first_default = sig.named_count - defaults_len;
    const min_args = comptime minRequiredPositional(arg_type_list, sig, defaults);
    const max_positional = sig.positional_count;

    var default_objs: [defaults_len]?*c.PyObject = undefined;
    inline for (&default_objs) |*slot| slot.* = null;
    defer {
        inline for (&default_objs) |*slot| {
            if (slot.*) |obj| PyObject.decRef(obj);
        }
    }

    var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
    var auto_done: [params.len]bool = @splat(false);
    defer cleanupAutoAdapters(func, &tuple, auto_done[0..]);
    try assignReceiver(func, include_self, py_self, module_state, self_obj, &tuple, layout);

    var values: [sig.param_count]?*c.PyObject = @splat(null);
    var filled: [sig.param_count]bool = @splat(false);

    const args_obj = args;
    const got: usize = if (args_obj) |obj| try PyTuple.size(obj) else 0;

    if (got > max_positional and sig.varargs_entry == null) {
        if (comptime sig.keyword_only_count > 0) {
            return setKeywordOnlyPositionalError(firstKeywordOnlyName(sig));
        }
        return setArgCountError(min_args, max_positional, got);
    }

    const positional_take = @min(got, max_positional);
    for (0..positional_take) |i| {
        const item = try PyTuple.getItem(args_obj.?, i);
        values[i] = item;
        filled[i] = true;
    }

    var capture: ?*c.PyObject = null;
    defer if (capture) |obj| PyObject.decRef(obj);
    if (kwargs) |kw| {
        var pos: c.Py_ssize_t = 0;
        while (PyDict.next(kw, &pos)) |entry| {
            const key_slice = try PyUnicode.slice(entry.key);
            var matched = false;

            inline for (sig.entries) |param| {
                if (comptime (param.is_param and isKeywordMatchableKind(param.kind))) {
                    if (mem.eql(u8, key_slice, param.name)) {
                        if (filled[param.param_index]) {
                            return setDuplicateArgError(param.name);
                        }
                        values[param.param_index] = entry.value;
                        filled[param.param_index] = true;
                        matched = true;
                        break;
                    }
                }
            }

            if (!matched) {
                inline for (sig.entries) |param| {
                    if (comptime (param.is_param and param.kind == .positional_only)) {
                        if (mem.eql(u8, key_slice, param.name)) {
                            if (comptime sig.varkw_entry == null) {
                                return setPositionalOnlyKeywordError(param.name);
                            }
                            if (capture == null) capture = try PyDict.new();
                            try PyDict.setItem(capture.?, entry.key, entry.value);
                            matched = true;
                            break;
                        }
                    }
                }
            }

            if (!matched) {
                if (comptime sig.varkw_entry != null) {
                    if (capture == null) capture = try PyDict.new();
                    try PyDict.setItem(capture.?, entry.key, entry.value);
                } else {
                    return setUnexpectedKeywordError(key_slice);
                }
            }
        }
    }

    var varargs_obj: ?*c.PyObject = null;
    defer if (varargs_obj) |obj| PyObject.decRef(obj);

    inline for (sig.entries) |param| {
        if (comptime !param.is_param) continue;
        const param_type = arg_type_list[param.param_index];
        const tuple_index = arg_offset + param.param_index;
        switch (comptime param.kind) {
            .positional_only, .positional_or_keyword, .keyword_only => {
                if (filled[param.param_index]) {
                    tuple[tuple_index] = try types.fromPyMode(param_type, values[param.param_index].?, byte_mode);
                    if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                        auto_done[tuple_index] = true;
                    }
                } else if (comptime param.named_index >= first_default) {
                    const default_index = comptime param.named_index - first_default;
                    const default_value = comptime defaults.?[default_index];
                    tuple[tuple_index] = try convertDefaultValue(
                        param_type,
                        default_value,
                        bytes,
                        byte_mode,
                        &default_objs[default_index],
                    );
                    if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                        auto_done[tuple_index] = true;
                    }
                } else if (comptime isMaybeType(param_type)) {
                    tuple[tuple_index] = .unset;
                } else if (comptime isOptionalType(param_type)) {
                    tuple[tuple_index] = null;
                } else if (comptime param.kind == .keyword_only) {
                    return setMissingKeywordOnlyArgError(param.name);
                } else {
                    return setMissingArgError(param.name);
                }
            },
            .varargs => {
                const extra_count = if (got > max_positional) got - max_positional else 0;
                if (extra_count == 0 and comptime isOptionalType(param_type)) {
                    tuple[tuple_index] = null;
                } else {
                    varargs_obj = try PyTuple.new(extra_count);
                    for (0..extra_count) |i| {
                        const item = try PyTuple.getItem(args_obj.?, max_positional + i);
                        PyObject.incRef(item);
                        try PyTuple.setItem(varargs_obj.?, i, item);
                    }
                    tuple[tuple_index] = types.Tuple.borrowed(varargs_obj.?);
                }
            },
            .varkw => {
                if (capture) |captured| {
                    tuple[tuple_index] = types.Dict.borrowed(captured);
                } else if (comptime isOptionalType(param_type)) {
                    tuple[tuple_index] = null;
                } else {
                    capture = try PyDict.new();
                    tuple[tuple_index] = types.Dict.borrowed(capture.?);
                }
            },
        }
    }

    const result = callAndConvert(func, tuple, mode, bytes);
    return finishAutoResult(func, &tuple, auto_done[0..], result);
}

fn requiredPositionalCountWithOptions(
    options_type: type,
    comptime fixed_types: []const type,
    comptime sig: anytype,
    comptime defaults: ?[]const DefaultValue,
) usize {
    const defaults_len = comptime defaultsCount(defaults);
    const first_default = sig.named_count - defaults_len;
    const st = @typeInfo(options_type).@"struct";
    var count: usize = 0;
    var seen_defaultable = false;
    inline for (sig.entries) |entry| {
        if (comptime (entry.is_param and
            (entry.kind == .positional_only or entry.kind == .positional_or_keyword)))
        {
            const param_type = fixed_types[entry.param_index];
            const defaultable = comptime (isOptionalLike(param_type) or
                entry.named_index >= first_default);
            if (defaultable) {
                seen_defaultable = true;
            } else if (!seen_defaultable) {
                count += 1;
            }
        }
    }
    inline for (st.field_types, st.field_attrs) |FT, attrs| {
        if (comptime !attrs.@"comptime") {
            const default_value = comptime attrs.defaultValue(FT);
            const defaultable = comptime (isOptionalLike(FT) or default_value != null);
            if (defaultable) {
                seen_defaultable = true;
            } else if (!seen_defaultable) {
                count += 1;
            }
        }
    }
    return count;
}

fn requiredArgCountWithOptions(
    options_type: type,
    comptime fixed_types: []const type,
    comptime defaults: ?[]const DefaultValue,
) usize {
    const defaults_len = comptime defaultsCount(defaults);
    const first_default = fixed_types.len - defaults_len;
    const st = @typeInfo(options_type).@"struct";
    var count: usize = 0;
    var seen_defaultable = false;
    inline for (fixed_types, 0..) |T, i| {
        const defaultable = comptime (isOptionalLike(T) or i >= first_default);
        if (defaultable) {
            seen_defaultable = true;
        } else if (!seen_defaultable) {
            count += 1;
        }
    }
    inline for (st.field_types, st.field_attrs) |FT, attrs| {
        if (comptime !attrs.@"comptime") {
            const default_value = comptime attrs.defaultValue(FT);
            const defaultable = comptime (isOptionalLike(FT) or default_value != null);
            if (defaultable) {
                seen_defaultable = true;
            } else if (!seen_defaultable) {
                count += 1;
            }
        }
    }
    return count;
}

fn callImplOptions(
    comptime func: anytype,
    self_obj: ?*c.PyObject,
    args: ?*c.PyObject,
    kwargs: ?*c.PyObject,
    comptime arg_names: ?[]const [:0]const u8,
    comptime include_self: bool,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime defaults: ?[]const DefaultValue,
    comptime options_positional: bool,
    comptime mode: CallMode,
    comptime layout: ClassLayout,
    comptime bytes: bool,
) PyError!?*c.PyObject {
    const byte_mode = comptime types.conversionMode(bytes);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = fn_info.param_types;
    const all_types = comptime paramTypes(params);
    const arg_offset = comptime hiddenReceiverCount(func, include_self, py_self, module_state);
    const visible_types = comptime argTypes(all_types, arg_offset);
    if (comptime visible_types.len == 0) {
        @compileError("options_param requires a trailing options struct parameter");
    }
    const options_type = visible_types[visible_types.len - 1];
    const fixed_types = visible_types[0 .. visible_types.len - 1];
    const st = @typeInfo(options_type).@"struct";
    const option_count = comptime optionsFieldCount(options_type);

    const args_obj = args;
    const got: usize = if (args_obj) |obj| try PyTuple.size(obj) else 0;

    var option_values: [st.field_names.len]?*c.PyObject = undefined;
    inline for (&option_values) |*slot| slot.* = null;

    var tuple: meta.ArgsTuple(@TypeOf(func)) = undefined;
    var auto_done: [params.len]bool = @splat(false);
    defer cleanupAutoAdapters(func, &tuple, auto_done[0..]);
    try assignReceiver(func, include_self, py_self, module_state, self_obj, &tuple, layout);

    if (comptime arg_names) |names| {
        const sig = comptime parseSignature(names);
        if (comptime sig.param_count != fixed_types.len) {
            @compileError("arg_names must match the fixed parameter count");
        }

        const defaults_len = comptime defaultsCount(defaults);
        const first_default = sig.named_count - defaults_len;
        const fixed_positional_count = sig.positional_count;
        const max_positional = fixed_positional_count +
            (if (comptime options_positional) option_count else 0);
        const min_positional = if (comptime options_positional)
            comptime requiredPositionalCountWithOptions(options_type, fixed_types, sig, defaults)
        else
            comptime minRequiredPositional(fixed_types, sig, defaults);

        var default_objs: [defaults_len]?*c.PyObject = undefined;
        inline for (&default_objs) |*slot| slot.* = null;
        defer {
            inline for (&default_objs) |*slot| {
                if (slot.*) |obj| PyObject.decRef(obj);
            }
        }

        var values: [sig.param_count]?*c.PyObject = undefined;
        inline for (&values) |*slot| slot.* = null;
        var filled: [sig.param_count]bool = undefined;
        inline for (&filled) |*slot| slot.* = false;

        if (got > max_positional and sig.varargs_entry == null) {
            if (comptime firstKeywordOnlyNameWithOptions(sig, options_type, options_positional)) |kw_name| {
                return setKeywordOnlyPositionalError(kw_name);
            }
            return setArgCountError(min_positional, max_positional, got);
        }

        const fixed_positional_take = @min(got, fixed_positional_count);
        for (0..fixed_positional_take) |i| {
            const item = try PyTuple.getItem(args_obj.?, i);
            values[i] = item;
            filled[i] = true;
        }
        if (comptime options_positional) {
            const option_take = if (got > fixed_positional_count)
                @min(got - fixed_positional_count, option_count)
            else
                0;
            var option_index: usize = 0;
            inline for (st.field_names, st.field_attrs, 0..) |_, attrs, fi| {
                if (comptime !attrs.@"comptime") {
                    if (option_index < option_take) {
                        const item = try PyTuple.getItem(
                            args_obj.?,
                            fixed_positional_count + option_index,
                        );
                        option_values[fi] = item;
                    }
                    option_index += 1;
                }
            }
        }

        var capture: ?*c.PyObject = null;
        defer if (capture) |obj| PyObject.decRef(obj);
        if (kwargs) |kw| {
            var pos: c.Py_ssize_t = 0;
            while (PyDict.next(kw, &pos)) |entry| {
                const key_slice = try PyUnicode.slice(entry.key);
                var matched = false;

                inline for (sig.entries) |param| {
                    if (comptime (param.is_param and isKeywordMatchableKind(param.kind))) {
                        if (mem.eql(u8, key_slice, param.name)) {
                            if (filled[param.param_index]) {
                                return setDuplicateArgError(param.name);
                            }
                            values[param.param_index] = entry.value;
                            filled[param.param_index] = true;
                            matched = true;
                            break;
                        }
                    }
                }

                if (!matched) {
                    inline for (st.field_names, st.field_attrs, 0..) |field_name, attrs, fi| {
                        if (comptime !attrs.@"comptime") {
                            if (mem.eql(u8, key_slice, field_name)) {
                                if (option_values[fi] != null) {
                                    return setDuplicateArgError(field_name);
                                }
                                option_values[fi] = entry.value;
                                matched = true;
                                break;
                            }
                        }
                    }
                }

                if (!matched) {
                    inline for (sig.entries) |param| {
                        if (comptime (param.is_param and param.kind == .positional_only)) {
                            if (mem.eql(u8, key_slice, param.name)) {
                                if (comptime sig.varkw_entry == null) {
                                    return setPositionalOnlyKeywordError(param.name);
                                }
                                if (capture == null) capture = try PyDict.new();
                                try PyDict.setItem(capture.?, entry.key, entry.value);
                                matched = true;
                                break;
                            }
                        }
                    }
                }

                if (!matched) {
                    if (comptime sig.varkw_entry != null) {
                        if (capture == null) capture = try PyDict.new();
                        try PyDict.setItem(capture.?, entry.key, entry.value);
                    } else {
                        return setUnexpectedKeywordError(key_slice);
                    }
                }
            }
        }

        var varargs_obj: ?*c.PyObject = null;
        defer if (varargs_obj) |obj| PyObject.decRef(obj);

        inline for (sig.entries) |param| {
            if (comptime !param.is_param) continue;
            const param_type = fixed_types[param.param_index];
            const tuple_index = arg_offset + param.param_index;
            switch (comptime param.kind) {
                .positional_only, .positional_or_keyword, .keyword_only => {
                    if (filled[param.param_index]) {
                        tuple[tuple_index] = try types.fromPyMode(param_type, values[param.param_index].?, byte_mode);
                        if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                            auto_done[tuple_index] = true;
                        }
                    } else if (comptime param.named_index >= first_default) {
                        const default_index = comptime param.named_index - first_default;
                        const default_value = comptime defaults.?[default_index];
                        tuple[tuple_index] = try convertDefaultValue(
                            param_type,
                            default_value,
                            bytes,
                            byte_mode,
                            &default_objs[default_index],
                        );
                        if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                            auto_done[tuple_index] = true;
                        }
                    } else if (comptime isMaybeType(param_type)) {
                        tuple[tuple_index] = .unset;
                    } else if (comptime isOptionalType(param_type)) {
                        tuple[tuple_index] = null;
                    } else if (comptime param.kind == .keyword_only) {
                        return setMissingKeywordOnlyArgError(param.name);
                    } else {
                        return setMissingArgError(param.name);
                    }
                },
                .varargs => {
                    const extra_count = if (got > max_positional) got - max_positional else 0;
                    if (extra_count == 0 and comptime isOptionalType(param_type)) {
                        tuple[tuple_index] = null;
                    } else {
                        varargs_obj = try PyTuple.new(extra_count);
                        for (0..extra_count) |i| {
                            const item = try PyTuple.getItem(args_obj.?, max_positional + i);
                            PyObject.incRef(item);
                            try PyTuple.setItem(varargs_obj.?, i, item);
                        }
                        tuple[tuple_index] = types.Tuple.borrowed(varargs_obj.?);
                    }
                },
                .varkw => {
                    if (capture) |captured| {
                        tuple[tuple_index] = types.Dict.borrowed(captured);
                    } else if (comptime isOptionalType(param_type)) {
                        tuple[tuple_index] = null;
                    } else {
                        capture = try PyDict.new();
                        tuple[tuple_index] = types.Dict.borrowed(capture.?);
                    }
                },
            }
        }

        const options_index = arg_offset + fixed_types.len;
        tuple[options_index] = try buildOptionsValue(options_type, option_values, bytes, options_positional);
        const result = callAndConvert(func, tuple, mode, bytes);
        return finishAutoResult(func, &tuple, auto_done[0..], result);
    }

    const min_args = comptime requiredArgCount(fixed_types, defaults);
    const max_fixed = fixed_types.len;
    const max_positional = max_fixed + (if (comptime options_positional) option_count else 0);
    if (got > max_positional) {
        if (comptime !options_positional) {
            if (comptime firstOptionFieldName(options_type)) |field_name| {
                return setKeywordOnlyPositionalError(field_name);
            }
        }
        const error_min = if (comptime options_positional)
            comptime requiredArgCountWithOptions(options_type, fixed_types, defaults)
        else
            min_args;
        return setArgCountError(error_min, max_positional, got);
    }

    if (comptime options_positional) {
        const option_take = if (got > max_fixed) @min(got - max_fixed, option_count) else 0;
        var option_index: usize = 0;
        inline for (st.field_names, st.field_attrs, 0..) |_, attrs, fi| {
            if (comptime !attrs.@"comptime") {
                if (option_index < option_take) {
                    const item = try PyTuple.getItem(args_obj.?, max_fixed + option_index);
                    option_values[fi] = item;
                }
                option_index += 1;
            }
        }
    }

    if (kwargs) |kw| {
        var pos: c.Py_ssize_t = 0;
        while (PyDict.next(kw, &pos)) |entry| {
            const key_slice = try PyUnicode.slice(entry.key);
            var matched = false;
            inline for (st.field_names, st.field_attrs, 0..) |field_name, attrs, fi| {
                if (comptime !attrs.@"comptime") {
                    if (mem.eql(u8, key_slice, field_name)) {
                        if (option_values[fi] != null) {
                            return setDuplicateArgError(field_name);
                        }
                        option_values[fi] = entry.value;
                        matched = true;
                        break;
                    }
                }
            }
            if (!matched) {
                return setUnexpectedKeywordError(key_slice);
            }
        }
    }

    const defaults_len = comptime defaultsCount(defaults);
    const first_default = max_fixed - defaults_len;
    var default_objs: [defaults_len]?*c.PyObject = undefined;
    inline for (&default_objs) |*slot| slot.* = null;
    defer {
        inline for (&default_objs) |*slot| {
            if (slot.*) |obj| PyObject.decRef(obj);
        }
    }

    inline for (fixed_types, 0..) |param_type, i| {
        const tuple_index = arg_offset + i;
        if (i < got) {
            const item = try PyTuple.getItem(args_obj.?, i);
            tuple[tuple_index] = try types.fromPyMode(param_type, item, byte_mode);
            if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                auto_done[tuple_index] = true;
            }
        } else if (comptime hasDefault(defaults, max_fixed, i)) {
            const default_value = comptime defaultForParam(defaults, max_fixed, i).?;
            tuple[tuple_index] = try convertDefaultValue(
                param_type,
                default_value,
                bytes,
                byte_mode,
                &default_objs[i - first_default],
            );
            if (markAutoAdapter(param_type, &tuple[tuple_index])) {
                auto_done[tuple_index] = true;
            }
        } else if (comptime isMaybeType(param_type)) {
            tuple[tuple_index] = .unset;
        } else if (comptime isOptionalType(param_type)) {
            tuple[tuple_index] = null;
        } else {
            return setArgCountError(min_args, max_fixed, got);
        }
    }

    const options_index = arg_offset + fixed_types.len;
    tuple[options_index] = try buildOptionsValue(options_type, option_values, bytes, options_positional);
    const result = callAndConvert(func, tuple, mode, bytes);
    return finishAutoResult(func, &tuple, auto_done[0..], result);
}

fn buildOptionsValue(
    comptime T: type,
    values: [@typeInfo(T).@"struct".field_names.len]?*c.PyObject,
    comptime bytes: bool,
    comptime options_positional: bool,
) PyError!T {
    const st = @typeInfo(T).@"struct";
    var result: T = undefined;
    var initialized: usize = 0;
    errdefer {
        var field_index: usize = 0;
        inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
            if (comptime !attrs.@"comptime") {
                if (field_index < initialized) {
                    types.deinitConverted(FT, @field(result, name));
                }
                field_index += 1;
            }
        }
    }
    inline for (st.field_names, st.field_types, st.field_attrs, 0..) |name, FT, attrs, fi| {
        if (comptime !attrs.@"comptime") {
            if (values[fi]) |obj| {
                @field(result, name) = try types.fromPyMode(FT, obj, types.conversionMode(bytes));
            } else {
                const default_value = comptime attrs.defaultValue(FT);
                if (default_value) |default_field_value| {
                    @field(result, name) = default_field_value;
                } else if (comptime isMaybeType(FT)) {
                    @field(result, name) = .unset;
                } else if (comptime isOptionalType(FT)) {
                    @field(result, name) = null;
                } else if (comptime options_positional) {
                    return setMissingArgError(name);
                } else {
                    return setMissingOptionsKeywordError(name);
                }
            }
            initialized += 1;
        }
    }
    return result;
}

fn callAndConvert(
    comptime func: anytype,
    args_tuple: anytype,
    comptime mode: CallMode,
    comptime bytes: bool,
) ?*c.PyObject {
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
        return types.toPyMode(payload, value, types.conversionMode(bytes)) catch |err| {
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
    return types.toPyMode(ret_type, value, types.conversionMode(bytes)) catch |err| {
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

/// Kinds of Python-visible parameters described by `.args`.
pub const ParamKind = enum {
    positional_only,
    positional_or_keyword,
    keyword_only,
    varargs,
    varkw,
};

fn isNamedParamKind(comptime kind: ParamKind) bool {
    return switch (kind) {
        .positional_only, .positional_or_keyword, .keyword_only => true,
        .varargs, .varkw => false,
    };
}

fn isKeywordMatchableKind(comptime kind: ParamKind) bool {
    return kind == .positional_or_keyword or kind == .keyword_only;
}

pub const SignatureMarker = enum { none, positional_only, keyword_only };

pub const SignatureEntry = struct {
    /// Underlying name without leading `*`/`**`; empty for separator markers.
    name: []const u8 = "",
    kind: ParamKind = .positional_or_keyword,
    /// Index into the Python-visible handler parameter list.
    param_index: usize = 0,
    /// Index among named parameters in declaration order.
    named_index: usize = 0,
    marker: SignatureMarker = .none,
    is_param: bool = true,
};

pub fn Signature(comptime count: usize) type {
    return struct {
        entries: [count]SignatureEntry,
        param_count: usize,
        positional_only_count: usize,
        positional_count: usize,
        keyword_only_count: usize,
        named_count: usize,
        varargs_entry: ?usize,
        varkw_entry: ?usize,
    };
}

pub fn parseSignature(comptime args: []const [:0]const u8) Signature(args.len) {
    var posonly_marker_index: ?usize = null;
    inline for (args, 0..) |raw, i| {
        if (mem.eql(u8, raw, "/")) {
            if (posonly_marker_index != null) {
                @compileError(".args may contain at most one '/' marker");
            }
            posonly_marker_index = i;
        }
    }

    var entries: [args.len]SignatureEntry = undefined;
    var param_count: usize = 0;
    var positional_count: usize = 0;
    var positional_only_count: usize = 0;
    var keyword_only_count: usize = 0;
    var named_count: usize = 0;
    var varargs_entry: ?usize = null;
    var varkw_entry: ?usize = null;
    var seen_star = false;
    var seen_bare_star = false;
    var seen_varkw = false;

    inline for (args, 0..) |raw, i| {
        if (seen_varkw) {
            @compileError("'**' capture must be the last entry in .args");
        }
        if (mem.eql(u8, raw, "/")) {
            if (seen_star) {
                @compileError("'/' must appear before '*' or '*args'");
            }
            if (positional_count == 0) {
                @compileError("'/' must follow at least one positional parameter");
            }
            positional_only_count = positional_count;
            entries[i] = .{ .is_param = false, .marker = .positional_only };
            continue;
        }
        if (mem.eql(u8, raw, "*")) {
            if (seen_star) {
                @compileError(".args may contain at most one '*' or '*args' separator");
            }
            seen_star = true;
            seen_bare_star = true;
            entries[i] = .{ .is_param = false, .marker = .keyword_only };
            continue;
        }
        if (mem.startsWith(u8, raw, "**")) {
            const name = raw[2..];
            if (name.len == 0 or name[0] == '*') {
                @compileError("'**' capture name must be a non-empty identifier");
            }
            entries[i] = .{
                .name = name,
                .kind = .varkw,
                .param_index = param_count,
                .is_param = true,
            };
            varkw_entry = i;
            param_count += 1;
            seen_varkw = true;
            continue;
        }
        if (mem.startsWith(u8, raw, "*")) {
            if (seen_star) {
                @compileError(".args may contain at most one '*' or '*args' separator");
            }
            const name = raw[1..];
            if (name.len == 0 or name[0] == '*') {
                @compileError("'*' capture name must be a non-empty identifier");
            }
            entries[i] = .{
                .name = name,
                .kind = .varargs,
                .param_index = param_count,
                .is_param = true,
            };
            varargs_entry = i;
            param_count += 1;
            seen_star = true;
            continue;
        }
        if (raw.len == 0) {
            @compileError("arg_names entries must be non-empty");
        }
        const kind: ParamKind = if (seen_star)
            .keyword_only
        else if (posonly_marker_index != null and i < posonly_marker_index.?)
            .positional_only
        else
            .positional_or_keyword;
        entries[i] = .{
            .name = raw,
            .kind = kind,
            .param_index = param_count,
            .named_index = named_count,
            .is_param = true,
        };
        param_count += 1;
        named_count += 1;
        switch (kind) {
            .keyword_only => keyword_only_count += 1,
            else => positional_count += 1,
        }
    }

    if (seen_bare_star and keyword_only_count == 0) {
        @compileError("'*' must be followed by at least one keyword-only parameter");
    }

    return .{
        .entries = entries,
        .param_count = param_count,
        .positional_only_count = positional_only_count,
        .positional_count = positional_count,
        .keyword_only_count = keyword_only_count,
        .named_count = named_count,
        .varargs_entry = varargs_entry,
        .varkw_entry = varkw_entry,
    };
}

fn signatureHasSpecialEntries(comptime sig: anytype) bool {
    inline for (sig.entries) |entry| {
        if (comptime (entry.marker != .none or entry.kind == .varargs or entry.kind == .varkw)) {
            return true;
        }
    }
    return false;
}

fn firstKeywordOnlyName(comptime sig: anytype) []const u8 {
    inline for (sig.entries) |entry| {
        if (comptime (entry.is_param and entry.kind == .keyword_only)) {
            return entry.name;
        }
    }
    @compileError("signature has no keyword-only parameter");
}

fn firstKeywordOnlyNameWithOptions(
    comptime sig: anytype,
    comptime options_type: type,
    comptime options_positional: bool,
) ?[]const u8 {
    inline for (sig.entries) |entry| {
        if (comptime (entry.is_param and entry.kind == .keyword_only)) {
            return entry.name;
        }
    }
    if (comptime options_positional) return null;
    return firstOptionFieldName(options_type);
}

fn firstOptionFieldName(comptime T: type) ?[]const u8 {
    const st = @typeInfo(T).@"struct";
    inline for (st.field_names, st.field_attrs) |name, attrs| {
        if (comptime !attrs.@"comptime") return name;
    }
    return null;
}

/// Count the runtime fields of an options struct (skipping `comptime` fields).
pub fn optionsFieldCount(comptime T: type) usize {
    const st = @typeInfo(T).@"struct";
    var count: usize = 0;
    inline for (st.field_attrs) |attrs| {
        if (comptime !attrs.@"comptime") count += 1;
    }
    return count;
}

fn isTupleCaptureType(comptime T: type) bool {
    if (T == types.Tuple) return true;
    if (isOptionalType(T)) return @typeInfo(T).optional.child == types.Tuple;
    return false;
}

fn isDictCaptureType(comptime T: type) bool {
    if (T == types.Dict) return true;
    if (isOptionalType(T)) return @typeInfo(T).optional.child == types.Dict;
    return false;
}

fn minRequiredPositional(
    comptime arg_types: []const type,
    comptime sig: anytype,
    comptime defaults: ?[]const DefaultValue,
) usize {
    const defaults_len = comptime defaultsCount(defaults);
    const first_default = sig.named_count - defaults_len;
    var required: usize = 0;
    var seen_defaultable = false;
    inline for (sig.entries) |entry| {
        if (comptime (entry.is_param and (entry.kind == .positional_only or entry.kind == .positional_or_keyword))) {
            const param_type = arg_types[entry.param_index];
            const defaultable = comptime (isOptionalLike(param_type) or entry.named_index >= first_default);
            if (defaultable) {
                seen_defaultable = true;
            } else if (!seen_defaultable) {
                required += 1;
            }
        }
    }
    return required;
}

fn validateDefaultsForSig(
    comptime arg_types: []const type,
    comptime sig: anytype,
    comptime defaults: ?[]const DefaultValue,
    comptime name: []const u8,
    comptime bytes: bool,
) void {
    const defaults_len = comptime defaultsCount(defaults);
    if (defaults_len > sig.named_count) {
        @compileError(fmt.comptimePrint(
            "{s}: defaults length ({d}) exceeds argument count ({d})",
            .{ name, defaults_len, sig.named_count },
        ));
    }
    const first = sig.named_count - defaults_len;
    var seen_defaultable = false;
    inline for (sig.entries) |entry| {
        if (comptime (entry.is_param and isNamedParamKind(entry.kind))) {
            const param_type = arg_types[entry.param_index];
            const defaultable = comptime (isOptionalLike(param_type) or entry.named_index >= first);
            if (defaultable) {
                seen_defaultable = true;
            } else if (seen_defaultable) {
                @compileError(fmt.comptimePrint(
                    "{s}: optional or defaulted parameters must be trailing",
                    .{name},
                ));
            }
            if (comptime entry.named_index >= first) {
                const default_list = defaults orelse @compileError(fmt.comptimePrint(
                    "{s}: missing defaults for parameter '{s}'",
                    .{ name, entry.name },
                ));
                const default_value = default_list[entry.named_index - first];
                validateDefaultForType(param_type, default_value, name, entry.named_index, bytes);
            }
        }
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

fn rejectPySelf(comptime options: MethodOptions, comptime name: []const u8) void {
    if (options.py_self) {
        @compileError(fmt.comptimePrint("{s} does not support py_self", .{name}));
    }
}

fn rejectModuleState(comptime options: MethodOptions, comptime name: []const u8) void {
    if (options.module_state) {
        @compileError(fmt.comptimePrint(
            "{s} does not support module_state; use module-level py.function",
            .{name},
        ));
    }
}

fn rejectOptionsParam(
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime name: []const u8,
) void {
    if (options_param or options_positional) {
        @compileError(fmt.comptimePrint(
            "{s} does not support options_param; use py.function, py.method, " ++
                "__init__, __new__, or __call__",
            .{name},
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
    rejectPySelf(spec.options, name);
    rejectModuleState(spec.options, name);
    rejectOptionsParam(spec.options.options_param, spec.options.options_positional, name);
    const info = comptime receiverInfo(spec.func, kind, false, false);
    requireParamCount(Func, info.hidden, name);
    validateArgNames(spec.func, spec.options.args, kind, false, false, false, false);
    rejectSignatureFeatures(spec.options.args, name);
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
    rejectPySelf(spec.options, name);
    rejectModuleState(spec.options, name);
    rejectOptionsParam(spec.options.options_param, spec.options.options_positional, name);
    const info = comptime receiverInfo(spec.func, kind, false, false);
    requireParamCount(Func, info.hidden + 1, name);
    validateArgNames(spec.func, spec.options.args, kind, false, false, false, false);
    rejectSignatureFeatures(spec.options.args, name);
    rejectDefaults(spec.options.defaults, name);
}

fn validateSendSpec(
    comptime Func: type,
    comptime kind: MethodKind,
    comptime spec: MethodSpec(Func, kind),
    comptime name: []const u8,
) void {
    validateBinarySpec(Func, kind, spec, name);
    const ret_type = @typeInfo(Func).@"fn".return_type orelse
        @compileError(fmt.comptimePrint(
            "{s} must return py.SendResult(T) or py.PyError!py.SendResult(T)",
            .{name},
        ));
    const payload = switch (@typeInfo(ret_type)) {
        .error_union => |eu| eu.payload,
        else => ret_type,
    };
    if (comptime types.sendResultPayload(payload) == null) {
        @compileError(fmt.comptimePrint(
            "{s} must return py.SendResult(T) or py.PyError!py.SendResult(T), got {s}",
            .{ name, @typeName(ret_type) },
        ));
    }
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
    rejectPySelf(spec.options, name);
    rejectModuleState(spec.options, name);
    rejectOptionsParam(spec.options.options_param, spec.options.options_positional, name);
    const info = comptime receiverInfo(spec.func, kind, false, false);
    requireParamCount(Func, info.hidden + 2, name);
    validateArgNames(spec.func, spec.options.args, kind, false, false, false, false);
    rejectSignatureFeatures(spec.options.args, name);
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
    rejectModuleState(spec.options, name);
    const py_self = spec.options.py_self;
    const info = comptime receiverInfo(spec.func, kind, py_self, false);
    requireMinParamCount(Func, info.hidden, name);
    validateArgNames(
        spec.func,
        spec.options.args,
        kind,
        py_self,
        false,
        spec.options.options_param,
        spec.options.options_positional,
    );
    validateDefaultsFor(
        spec.func,
        spec.options.args,
        spec.options.defaults,
        kind,
        py_self,
        false,
        name,
        spec.options.options_param,
        spec.options.options_positional,
        spec.options.bytes,
    );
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
    rejectModuleState(spec.options, name);
    const py_self = spec.options.py_self;
    const info = comptime receiverInfo(spec.func, kind, py_self, false);
    requireMinParamCount(Func, info.hidden, name);
    validateArgNames(
        spec.func,
        spec.options.args,
        kind,
        py_self,
        false,
        spec.options.options_param,
        spec.options.options_positional,
    );
    validateDefaultsFor(
        spec.func,
        spec.options.args,
        spec.options.defaults,
        kind,
        py_self,
        false,
        name,
        spec.options.options_param,
        spec.options.options_positional,
        spec.options.bytes,
    );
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

pub fn paramTypes(comptime params: []const ?type) []const type {
    var result: [params.len]type = undefined;
    inline for (params, 0..) |param, i| {
        result[i] = param orelse @compileError("method parameters must have a type");
    }
    return result[0..];
}

pub fn argTypes(comptime all_types: []const type, comptime offset: usize) []const type {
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

pub const ReceiverInfo = struct {
    kind: enum { none, object, payload, module_state } = .none,
    hidden: usize = 0,
};

pub fn receiverInfo(
    comptime func: anytype,
    comptime kind: MethodKind,
    comptime py_self: bool,
    comptime module_state: bool,
) ReceiverInfo {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (module_state) {
        if (kind != .function) {
            @compileError("module_state is only valid for module-level py.function bindings");
        }
        if (py_self) {
            @compileError("module_state cannot be combined with py_self");
        }
        if (fn_info.param_types.len == 0) {
            @compileError("module_state requires a first parameter of type *State");
        }
        const first = fn_info.param_types[0] orelse
            @compileError("module_state parameter must have a type");
        if (!isPayloadSelfParam(first)) {
            @compileError("module_state requires a first parameter of type *State");
        }
        return .{ .kind = .module_state, .hidden = 1 };
    }
    if (!kind.includesSelf()) {
        if (py_self) {
            @compileError("py_self requires an instance method with a *Payload receiver");
        }
        if (fn_info.param_types.len > 0) {
            const first = fn_info.param_types[0] orelse @compileError("method parameters must have a type");
            if (isPayloadSelfParam(first)) {
                @compileError("payload receiver requires an instance method (py.method)");
            }
        }
        return .{};
    }
    if (fn_info.param_types.len == 0) {
        if (py_self) {
            @compileError("py_self requires a *Payload receiver as the first parameter");
        }
        @compileError("include_self requires a self parameter");
    }
    const first = fn_info.param_types[0] orelse @compileError("self parameter must have a type");
    if (kind == .classmethod) {
        if (py_self) {
            @compileError("py_self requires an instance method with a *Payload receiver");
        }
        if (!isPyObjectSelfParam(first)) {
            @compileError("classmethod cls parameter must be alloconda.Object or ?alloconda.Object");
        }
        return .{ .kind = .object, .hidden = 1 };
    }
    if (isPayloadSelfParam(first)) {
        if (!py_self) {
            return .{ .kind = .payload, .hidden = 1 };
        }
        if (fn_info.param_types.len < 2) {
            @compileError("py_self requires a second parameter of type alloconda.Object or ?alloconda.Object");
        }
        const second = fn_info.param_types[1] orelse
            @compileError("py_self parameter must have a type");
        if (!isPyObjectSelfParam(second)) {
            @compileError("py_self must have type alloconda.Object or ?alloconda.Object");
        }
        return .{ .kind = .payload, .hidden = 2 };
    }
    if (py_self) {
        @compileError("py_self requires the first parameter to be a *Payload receiver");
    }
    if (isPyObjectSelfParam(first)) {
        return .{ .kind = .object, .hidden = 1 };
    }
    @compileError("self parameter must be alloconda.Object, ?alloconda.Object, or *Payload");
}

fn hiddenReceiverCount(
    comptime func: anytype,
    comptime include_self: bool,
    comptime py_self: bool,
    comptime module_state: bool,
) usize {
    if (module_state) return 1;
    if (!include_self) return 0;
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    if (fn_info.param_types.len == 0) return 0;
    const first = fn_info.param_types[0] orelse return 0;
    if (py_self and isPayloadSelfParam(first)) return 2;
    return 1;
}

fn receiverValue(comptime T: type, self_obj: ?*c.PyObject, comptime layout: ClassLayout) PyError!T {
    if (comptime isPayloadSelfParam(T)) {
        const Payload = @typeInfo(T).pointer.child;
        const obj = self_obj orelse return errors.raise(.TypeError, "missing self");
        return ffi.checkedPayloadPtrWithLayout(Payload, obj, layout);
    }
    return fromPy(T, self_obj);
}

fn assignReceiver(
    comptime func: anytype,
    comptime include_self: bool,
    comptime has_py_self: bool,
    comptime module_state: bool,
    self_obj: ?*c.PyObject,
    tuple: *meta.ArgsTuple(@TypeOf(func)),
    comptime layout: ClassLayout,
) PyError!void {
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const params = comptime paramTypes(fn_info.param_types);
    if (comptime module_state) {
        const State = @typeInfo(params[0]).pointer.child;
        const module_obj = self_obj orelse return errors.raise(.TypeError, "missing module object");
        tuple[0] = try ffi.moduleState(State, module_obj);
        return;
    }
    if (!include_self) return;
    tuple[0] = try receiverValue(params[0], self_obj, layout);
    if (has_py_self) {
        tuple[1] = try fromPy(params[1], self_obj);
    }
}

pub fn validateArgNames(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime kind: MethodKind,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime options_param: bool,
    comptime options_positional: bool,
) void {
    if (comptime options_positional and !options_param) {
        @compileError(".options_positional requires .options_param = true");
    }
    @setEvalBranchQuota(200000);
    const params = @typeInfo(@TypeOf(func)).@"fn".param_types;
    const info = comptime receiverInfo(func, kind, py_self, module_state);
    const all_types = comptime paramTypes(params);
    const visible_types = comptime argTypes(all_types, info.hidden);

    if (comptime options_param) {
        if (comptime visible_types.len == 0) {
            @compileError("options_param requires a trailing options struct parameter");
        }
        validateOptionsStruct(visible_types[visible_types.len - 1]);
    }
    const fixed_types = if (comptime options_param)
        visible_types[0 .. visible_types.len - 1]
    else
        visible_types;

    const names = arg_names orelse return;
    const sig = comptime parseSignature(names);
    if (sig.param_count != fixed_types.len) {
        if (comptime options_param) {
            @compileError(
                "arg_names must match the fixed parameter count " ++
                    "(options_param excludes the trailing options struct)",
            );
        }
        @compileError("arg_names must match parameter count");
    }

    inline for (sig.entries, 0..) |entry, i| {
        if (comptime !entry.is_param) continue;
        inline for (sig.entries[0..i]) |prev| {
            if (comptime (prev.is_param and mem.eql(u8, entry.name, prev.name))) {
                @compileError("arg_names entries must be unique");
            }
        }
    }

    if (comptime options_param) {
        const options_type = visible_types[visible_types.len - 1];
        const st = @typeInfo(options_type).@"struct";
        inline for (st.field_names, st.field_attrs) |field_name, attrs| {
            if (comptime !attrs.@"comptime") {
                inline for (sig.entries) |entry| {
                    if (comptime entry.is_param and mem.eql(u8, field_name, entry.name)) {
                        @compileError(fmt.comptimePrint(
                            "options field '{s}' duplicates method argument '{s}'",
                            .{ field_name, entry.name },
                        ));
                    }
                }
            }
        }
    }

    if (sig.varargs_entry) |idx| {
        const param_type = fixed_types[sig.entries[idx].param_index];
        if (!isTupleCaptureType(param_type)) {
            @compileError(fmt.comptimePrint(
                "variadic '*{s}' parameter must have type alloconda.Tuple or ?alloconda.Tuple, got {s}",
                .{ sig.entries[idx].name, @typeName(param_type) },
            ));
        }
    }
    if (sig.varkw_entry) |idx| {
        const param_type = fixed_types[sig.entries[idx].param_index];
        if (!isDictCaptureType(param_type)) {
            @compileError(fmt.comptimePrint(
                "variadic '**{s}' parameter must have type alloconda.Dict or ?alloconda.Dict, got {s}",
                .{ sig.entries[idx].name, @typeName(param_type) },
            ));
        }
    }
}

fn validateOptionsStruct(comptime T: type) void {
    @setEvalBranchQuota(200000);
    const info = @typeInfo(T);
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError(fmt.comptimePrint(
            "options_param requires a trailing named struct parameter, got {s}",
            .{@typeName(T)},
        ));
    }
    const st = info.@"struct";
    inline for (st.field_names, st.field_types, st.field_attrs) |field_name, FT, attrs| {
        if (comptime !attrs.@"comptime") {
            validateOptionsFieldName(field_name);
            validateConvertibleFieldType(FT, field_name);
            const default_value = comptime attrs.defaultValue(FT);
            if (default_value) |value| {
                _ = comptime stub_types.formatDefaultValue(FT, value);
            }
        }
    }
}

fn validateOptionsFieldName(comptime raw_name: [:0]const u8) void {
    const name: []const u8 = raw_name;
    if (!isPythonIdentifier(name)) {
        @compileError(fmt.comptimePrint(
            "options field '{s}' is not a valid Python identifier",
            .{name},
        ));
    }
    if (isPythonKeyword(name)) {
        @compileError(fmt.comptimePrint(
            "options field '{s}' is a reserved Python keyword",
            .{name},
        ));
    }
}

fn isPythonIdentifier(comptime name: []const u8) bool {
    if (name.len == 0) return false;
    const first = name[0];
    if (!(first == '_' or isAsciiAlpha(first))) return false;
    for (name[1..]) |ch| {
        if (!(ch == '_' or isAsciiAlpha(ch) or isAsciiDigit(ch))) return false;
    }
    return true;
}

fn isAsciiAlpha(ch: u8) bool {
    return (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z');
}

fn isAsciiDigit(ch: u8) bool {
    return ch >= '0' and ch <= '9';
}

fn isPythonKeyword(comptime name: []const u8) bool {
    const keywords = [_][]const u8{
        "False",  "None",     "True",  "and",    "as",       "assert",
        "async",  "await",    "break", "class",  "continue", "def",
        "del",    "elif",     "else",  "except", "finally",  "for",
        "from",   "global",   "if",    "import", "in",       "is",
        "lambda", "nonlocal", "not",   "or",     "pass",     "raise",
        "return", "try",      "while", "with",   "yield",
    };
    inline for (keywords) |keyword| {
        if (comptime mem.eql(u8, name, keyword)) return true;
    }
    return false;
}

fn isSupportedFromPyWrapper(comptime T: type) bool {
    return T == Object or
        T == types.OwnedObject or
        T == types.AsyncGenerator or
        T == types.OwnedAsyncGenerator or
        T == types.Bytes or
        T == types.OwnedBytes or
        T == types.BytesView or
        T == types.StrOrBytes or
        T == types.Long or
        T == types.Buffer or
        T == types.List or
        T == types.OwnedList or
        T == types.Tuple or
        T == types.OwnedTuple or
        T == types.Dict or
        T == types.OwnedDict or
        T == types.Set or
        T == types.OwnedSet or
        T == types.FrozenSet or
        T == types.OwnedFrozenSet or
        T == types.ByteArray or
        T == types.OwnedByteArray;
}

fn isUnsupportedWrapperType(comptime T: type) bool {
    return T == types.IoReader or
        T == types.IoWriter or
        T == types.BufferFlags or
        T == types.BufferView or
        T == types.BufferRef or
        T == types.Sequence or
        T == types.Iterator or
        T == types.DictIter or
        T == types.Gil or
        T == types.ExceptionDef;
}

fn validateConvertibleFieldType(comptime T: type, comptime field_name: []const u8) void {
    @setEvalBranchQuota(200000);
    if (comptime isMaybeType(T)) {
        validateConvertibleFieldType(MaybePayload(T), field_name);
        return;
    }
    if (comptime isSupportedFromPyWrapper(T)) return;
    if (comptime T == []const u8 or T == [:0]const u8) return;
    if (comptime T == bool) return;
    if (comptime isUnsupportedWrapperType(T)) {
        @compileError(fmt.comptimePrint(
            "options field '{s}' has unsupported wrapper type {s}",
            .{ field_name, @typeName(T) },
        ));
    }
    switch (@typeInfo(T)) {
        .optional => |opt| validateConvertibleFieldType(opt.child, field_name),
        .int, .float, .@"enum" => return,
        .array => |arr| validateConvertibleFieldType(arr.child, field_name),
        .@"struct" => |st| {
            inline for (st.field_types, st.field_attrs) |FT, attrs| {
                if (comptime !attrs.@"comptime") {
                    validateConvertibleFieldType(FT, field_name);
                }
            }
        },
        .pointer => @compileError(fmt.comptimePrint(
            "options field '{s}' has unsupported type {s}: " ++
                "pointer/reference fields cannot be converted from Python",
            .{ field_name, @typeName(T) },
        )),
        else => @compileError(fmt.comptimePrint(
            "options field '{s}' has unsupported type {s}",
            .{ field_name, @typeName(T) },
        )),
    }
}

fn rejectSignatureFeatures(comptime arg_names: ?[]const [:0]const u8, comptime name: []const u8) void {
    const names = arg_names orelse return;
    const sig = comptime parseSignature(names);
    if (comptime signatureHasSpecialEntries(sig)) {
        @compileError(fmt.comptimePrint(
            "{s} does not support variadic arguments or '/'/'*' markers; " ++
                "use py.function, py.method, __init__, __new__, or __call__",
            .{name},
        ));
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
        const defaultable = isOptionalLike(T) or i >= first_default;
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

pub fn validateDefaultsFor(
    comptime func: anytype,
    comptime arg_names: ?[]const [:0]const u8,
    comptime defaults: ?[]const DefaultValue,
    comptime kind: MethodKind,
    comptime py_self: bool,
    comptime module_state: bool,
    comptime name: []const u8,
    comptime options_param: bool,
    comptime options_positional: bool,
    comptime bytes: bool,
) void {
    if (comptime options_positional and !options_param) {
        @compileError(".options_positional requires .options_param = true");
    }
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const all_types = comptime paramTypes(fn_info.param_types);
    const offset = comptime receiverInfo(func, kind, py_self, module_state).hidden;
    const visible_types = comptime argTypes(all_types, offset);
    if (comptime options_param and visible_types.len == 0) {
        @compileError("options_param requires a trailing options struct parameter");
    }
    const arg_type_list = if (comptime options_param)
        visible_types[0 .. visible_types.len - 1]
    else
        visible_types;
    if (arg_names) |names| {
        const sig = comptime parseSignature(names);
        validateDefaultsForSig(arg_type_list, sig, defaults, name, bytes);
        if (comptime options_positional) {
            const options_type = visible_types[visible_types.len - 1];
            const st = @typeInfo(options_type).@"struct";
            const defaults_len = comptime defaultsCount(defaults);
            const first_default = sig.named_count - defaults_len;
            var seen_defaultable = false;
            inline for (sig.entries) |entry| {
                if (comptime (entry.is_param and
                    (entry.kind == .positional_only or entry.kind == .positional_or_keyword)))
                {
                    const param_type = arg_type_list[entry.param_index];
                    const defaultable = comptime (isOptionalLike(param_type) or
                        entry.named_index >= first_default);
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
            inline for (st.field_names, st.field_types, st.field_attrs) |_, FT, attrs| {
                if (comptime !attrs.@"comptime") {
                    const default_value = comptime attrs.defaultValue(FT);
                    const defaultable = comptime (isOptionalLike(FT) or default_value != null);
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
        }
    } else {
        validateDefaultsForTypes(arg_type_list, defaults, name, bytes);
        if (comptime options_positional) {
            const options_type = visible_types[visible_types.len - 1];
            const st = @typeInfo(options_type).@"struct";
            const defaults_len = comptime defaultsCount(defaults);
            const first_default = arg_type_list.len - defaults_len;
            var seen_defaultable = false;
            inline for (arg_type_list, 0..) |T, i| {
                const defaultable = comptime (isOptionalLike(T) or i >= first_default);
                if (defaultable) {
                    seen_defaultable = true;
                } else if (seen_defaultable) {
                    @compileError(fmt.comptimePrint(
                        "{s}: optional or defaulted parameters must be trailing",
                        .{name},
                    ));
                }
            }
            inline for (st.field_names, st.field_types, st.field_attrs) |_, FT, attrs| {
                if (comptime !attrs.@"comptime") {
                    const default_value = comptime attrs.defaultValue(FT);
                    const defaultable = comptime (isOptionalLike(FT) or default_value != null);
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
        }
    }
}

fn validateDefaultsForTypes(
    comptime arg_type_list: []const type,
    comptime defaults: ?[]const DefaultValue,
    comptime name: []const u8,
    comptime bytes: bool,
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
            validateDefaultForType(arg_type_list[first + j], list[j], name, first + j, bytes);
        }
    }

    var seen_defaultable = false;
    inline for (arg_type_list, 0..) |T, i| {
        const defaultable = isOptionalLike(T) or i >= first;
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
    comptime bytes: bool,
) void {
    if (comptime isMaybeType(T)) {
        switch (value) {
            .none => return,
            else => return validateDefaultForType(MaybePayload(T), value, name, index, bytes),
        }
    }
    const optional = comptime isOptionalType(T);
    const param_type = comptime if (optional) @typeInfo(T).optional.child else T;
    if (param_type == Object or param_type == types.OwnedObject) return;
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
        .bytes => {
            if (comptime isBytesDefaultTarget(param_type, bytes)) return;
            incompatibleDefault(T, name, index, "bytes");
        },
        .enum_literal => {
            if (comptime isEnumDefaultTarget(param_type, bytes)) return;
            incompatibleDefault(T, name, index, "enum");
        },
        .tuple => |items| {
            if (comptime param_type == types.Tuple or param_type == types.OwnedTuple) return;
            if (comptime @typeInfo(param_type) == .@"struct" and
                @typeInfo(param_type).@"struct".is_tuple)
            {
                const st = @typeInfo(param_type).@"struct";
                if (items.len != st.field_names.len) {
                    @compileError(fmt.comptimePrint(
                        "{s}: default tuple for argument {d} has {d} elements, expected {d} for parameter type {s}",
                        .{ name, index, items.len, st.field_names.len, @typeName(T) },
                    ));
                }
                inline for (items, 0..) |item, i| {
                    validateDefaultForType(st.field_types[i], item, name, index, bytes);
                }
                return;
            }
            if (comptime @typeInfo(param_type) == .array) {
                const arr = @typeInfo(param_type).array;
                if (items.len != arr.len) {
                    @compileError(fmt.comptimePrint(
                        "{s}: default tuple for argument {d} has {d} elements, expected {d} for parameter type {s}",
                        .{ name, index, items.len, arr.len, @typeName(T) },
                    ));
                }
                inline for (items) |item| {
                    validateDefaultForType(arr.child, item, name, index, bytes);
                }
                return;
            }
            incompatibleDefault(T, name, index, "tuple");
        },
    }
}

fn isBytesDefaultTarget(comptime T: type, comptime bytes: bool) bool {
    if (comptime T == []const u8 or T == [:0]const u8) return bytes;
    return switch (T) {
        types.Bytes,
        types.OwnedBytes,
        types.BytesView,
        types.Buffer,
        types.StrOrBytes,
        types.OwnedByteArray,
        => true,
        else => false,
    };
}

fn isEnumDefaultTarget(comptime T: type, comptime bytes: bool) bool {
    if (comptime @typeInfo(T) == .@"enum") return true;
    if (comptime T == []const u8 or T == [:0]const u8) return !bytes;
    return false;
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
    @setEvalBranchQuota(200000);
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    var count: usize = 0;
    inline for (info.@"struct".field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime isPropertySpec(spec) or isBufferSpec(spec) or isSlotOnlyField(field_name)) continue;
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

fn setPositionalOnlyKeywordError(name: []const u8) PyError {
    return errors.raiseFmt(
        .TypeError,
        "positional-only argument '{s}' cannot be passed as a keyword argument",
        .{name},
    );
}

fn setKeywordOnlyPositionalError(name: []const u8) PyError {
    return errors.raiseFmt(
        .TypeError,
        "keyword-only argument '{s}' cannot be passed positionally",
        .{name},
    );
}

fn setMissingKeywordOnlyArgError(name: []const u8) PyError {
    return errors.raiseFmt(
        .TypeError,
        "missing required keyword-only argument '{s}'",
        .{name},
    );
}

fn setMissingOptionsKeywordError(name: []const u8) PyError {
    return errors.raiseFmt(
        .TypeError,
        "missing required keyword argument '{s}'",
        .{name},
    );
}

test "parseSignature classifies signature markers and variadics" {
    const sig = comptime parseSignature(&.{ "a", "/", "b", "*args", "c", "**kwargs" });
    try std.testing.expectEqual(@as(usize, 5), sig.param_count);
    try std.testing.expectEqual(@as(usize, 1), sig.positional_only_count);
    try std.testing.expectEqual(@as(usize, 2), sig.positional_count);
    try std.testing.expectEqual(@as(usize, 1), sig.keyword_only_count);
    try std.testing.expectEqual(@as(usize, 3), sig.named_count);
    try std.testing.expect(sig.varargs_entry != null);
    try std.testing.expect(sig.varkw_entry != null);
    try std.testing.expectEqual(ParamKind.positional_only, sig.entries[0].kind);
    try std.testing.expectEqual(ParamKind.positional_or_keyword, sig.entries[2].kind);
    try std.testing.expectEqual(ParamKind.varargs, sig.entries[3].kind);
    try std.testing.expectEqual(ParamKind.keyword_only, sig.entries[4].kind);
    try std.testing.expectEqual(ParamKind.varkw, sig.entries[5].kind);
    try std.testing.expectEqualStrings("args", sig.entries[3].name);
    try std.testing.expectEqualStrings("kwargs", sig.entries[5].name);
}

test "options struct validation and field count" {
    const Options = struct {
        host: []const u8,
        port: i64 = 5432,
        note: ?[]const u8 = null,
        required_note: ?[]const u8,
    };
    comptime validateOptionsStruct(Options);
    try std.testing.expectEqual(@as(usize, 4), comptime optionsFieldCount(Options));
    const Empty = struct {};
    comptime validateOptionsStruct(Empty);
    try std.testing.expectEqual(@as(usize, 0), comptime optionsFieldCount(Empty));
}

test "buffer spec uses API-safe callback types" {
    const Handlers = struct {
        fn get(_: [*c]c.PyObject, _: [*c]c.Py_buffer, _: c_int) callconv(.c) c_int {
            return 0;
        }

        fn release(_: [*c]c.PyObject, _: [*c]c.Py_buffer) callconv(.c) void {}
    };

    const spec: BufferSpec = .{
        .get = &Handlers.get,
        .release = &Handlers.release,
        .get_no_dict = &Handlers.get,
        .release_no_dict = &Handlers.release,
    };
    try std.testing.expect(spec.getFor(true) == &Handlers.get);
    try std.testing.expect(spec.releaseFor(false) == &Handlers.release);
}

test "parseSignature accepts bare star and capture-only signatures" {
    const kwonly = comptime parseSignature(&.{ "a", "/", "*", "c" });
    try std.testing.expectEqual(@as(usize, 2), kwonly.param_count);
    try std.testing.expectEqual(@as(usize, 1), kwonly.positional_only_count);
    try std.testing.expectEqual(@as(usize, 1), kwonly.positional_count);
    try std.testing.expectEqual(@as(usize, 1), kwonly.keyword_only_count);
    try std.testing.expectEqual(@as(usize, 2), kwonly.named_count);
    try std.testing.expect(kwonly.varargs_entry == null);
    try std.testing.expect(kwonly.varkw_entry == null);

    const captures = comptime parseSignature(&.{ "*items", "**options" });
    try std.testing.expectEqual(@as(usize, 2), captures.param_count);
    try std.testing.expectEqual(@as(usize, 0), captures.named_count);
    try std.testing.expectEqual(@as(usize, 0), captures.positional_count);
    try std.testing.expectEqual(ParamKind.varargs, captures.entries[0].kind);
    try std.testing.expectEqual(ParamKind.varkw, captures.entries[1].kind);
}

test "default builds bytes, enum, and tuple literals" {
    const Mode = enum { fast, slow };
    const bytes_default = comptime default(&[_]u8{ 0x00, 0xff });
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0xff }, bytes_default.bytes);
    const explicit_bytes = comptime defaultBytes("hi\x00");
    try std.testing.expectEqualStrings("hi\x00", explicit_bytes.bytes);
    const string_default = comptime default("hello");
    try std.testing.expectEqualStrings("hello", string_default.string);

    const enum_default = comptime default(Mode.fast);
    try std.testing.expectEqualStrings("fast", enum_default.enum_literal);
    const optional_enum = comptime default(@as(?Mode, .slow));
    try std.testing.expectEqualStrings("slow", optional_enum.enum_literal);
    const optional_none = comptime default(@as(?Mode, null));
    try std.testing.expect(optional_none == .none);

    const tuple_default = comptime default(.{ 1, "x", true });
    try std.testing.expectEqual(@as(usize, 3), tuple_default.tuple.len);
    try std.testing.expectEqual(@as(i64, 1), tuple_default.tuple[0].int);
    try std.testing.expectEqualStrings("x", tuple_default.tuple[1].string);
    try std.testing.expectEqual(true, tuple_default.tuple[2].boolean);

    const nested = comptime default(.{ .{ 2, Mode.slow }, defaultBytes("raw") });
    try std.testing.expectEqual(@as(usize, 2), nested.tuple.len);
    try std.testing.expectEqual(@as(i64, 2), nested.tuple[0].tuple[0].int);
    try std.testing.expectEqualStrings("slow", nested.tuple[0].tuple[1].enum_literal);
    try std.testing.expectEqualStrings("raw", nested.tuple[1].bytes);

    const Pair = struct { i64, []const u8 };
    const typed_tuple = comptime default(Pair{ 4, "y" });
    try std.testing.expectEqual(@as(usize, 2), typed_tuple.tuple.len);
    try std.testing.expectEqual(@as(i64, 4), typed_tuple.tuple[0].int);
    try std.testing.expectEqualStrings("y", typed_tuple.tuple[1].string);

    const empty_tuple = comptime default(.{});
    try std.testing.expectEqual(@as(usize, 0), empty_tuple.tuple.len);
}

test "validateDefaultsFor accepts extended default categories" {
    const Mode = enum { fast, slow };
    const Pair = struct { i64, []const u8 };
    const Funcs = struct {
        fn extended(mode: Mode, pair: Pair, data: []const u8) void {
            _ = mode;
            _ = pair;
            _ = data;
        }
    };
    comptime validateDefaultsFor(
        Funcs.extended,
        &.{ "mode", "pair", "data" },
        &.{
            default(Mode.fast),
            default(.{ 1, "x" }),
            defaultBytes("ok"),
        },
        .function,
        false,
        false,
        "extended",
        false,
        false,
        true,
    );
}
