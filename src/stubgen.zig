//! Comptime Python stub (.pyi) generation from alloconda module metadata.
//!
//! The generator reads the same method/class/exception definitions that drive
//! runtime module creation, so stubs stay in sync with exported signatures.

const std = @import("std");
const fmt = std.fmt;
const mem = std.mem;

const method_mod = @import("method.zig");
const DefaultValue = method_mod.DefaultValue;
const MethodKind = method_mod.MethodKind;
const PropertySpec = method_mod.PropertySpec;
const stub_types = @import("stub_types.zig");
const types = @import("types.zig");

/// A module-level constant exported with `Module.withAttrs`.
pub const Attribute = struct {
    name: []const u8,
    annotation: []const u8,
};

/// One entry in a Python-visible signature.
pub const ParamKind = enum {
    positional_only,
    positional_or_keyword,
    keyword_only,
    varargs,
    varkw,
    positional_only_marker,
    keyword_only_marker,
};

pub const Param = struct {
    kind: ParamKind = .positional_or_keyword,
    name: []const u8 = "",
    annotation: []const u8 = "",
    default: ?[]const u8 = null,
};

/// A Python-visible method/function specification.
pub const Method = struct {
    name: []const u8,
    kind: MethodKind = .function,
    doc: []const u8 = "",
    params: []const Param = &.{},
    returns: []const u8 = "None",
};

/// A Python property descriptor.
pub const Property = struct {
    name: []const u8,
    doc: []const u8 = "",
    get_annotation: ?[]const u8 = null,
    set_annotation: ?[]const u8 = null,
};

/// Class member preserving declaration order.
pub const Member = union(enum) {
    method: Method,
    property: Property,
};

/// A custom exception registered with `Module.withExceptions`.
pub const ExceptionInfo = struct {
    name: []const u8,
    doc: []const u8 = "",
    base: []const u8 = "Exception",
};

/// A Python class registered with `Module.withTypes`.
pub const Class = struct {
    name: []const u8,
    doc: []const u8 = "",
    members: []const Member = &.{},
};

/// A nested module attached with `Module.withSubmodules`.
pub const Submodule = struct {
    name: []const u8,
    doc: []const u8 = "",
    methods: []const Method = &.{},
    attrs: []const Attribute = &.{},
    classes: []const Class = &.{},
    exceptions: []const ExceptionInfo = &.{},
    submodules: []const Submodule = &.{},
};

/// Complete metadata passed to `render`.
pub const ModuleInfo = struct {
    doc: []const u8 = "",
    methods: []const Method = &.{},
    attrs: []const Attribute = &.{},
    classes: []const Class = &.{},
    exceptions: []const ExceptionInfo = &.{},
    submodules: []const Submodule = &.{},
};

// ============================================================================
// Metadata extraction
// ============================================================================

/// Build method metadata for a module methods struct.
pub fn buildMethods(comptime methods: anytype) []const Method {
    const Holder = struct {
        const value = buildMethodArray(methods, method_mod.methodCount(methods));
    };
    return &Holder.value;
}

fn buildMethodArray(comptime methods: anytype, comptime count: usize) [count]Method {
    @setEvalBranchQuota(200000);
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    var out: [count]Method = undefined;
    var index: usize = 0;
    inline for (info.@"struct".field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime method_mod.isPropertySpec(spec) or method_mod.isBufferSpec(spec)) continue;
        if (comptime method_mod.isSlotOnlyField(field_name)) continue;
        out[index] = methodMeta(field_name, spec);
        index += 1;
    }
    return out;
}

/// Build attribute metadata for a `withAttrs` struct.
pub fn buildAttrs(comptime attrs: anytype) []const Attribute {
    const info = @typeInfo(@TypeOf(attrs));
    if (info != .@"struct") {
        @compileError("attrs must be a struct literal");
    }
    const Holder = struct {
        const value = buildAttrArray(attrs);
    };
    return &Holder.value;
}

fn buildAttrArray(comptime attrs: anytype) [@typeInfo(@TypeOf(attrs)).@"struct".field_names.len]Attribute {
    const info = @typeInfo(@TypeOf(attrs));
    var out: [info.@"struct".field_names.len]Attribute = undefined;
    inline for (info.@"struct".field_names, 0..) |field_name, i| {
        const value = @field(attrs, field_name);
        out[i] = .{
            .name = field_name,
            .annotation = stub_types.annotation(@TypeOf(value)),
        };
    }
    return out;
}

/// Build exception metadata for a `withExceptions` struct.
pub fn buildExceptions(comptime exceptions: anytype) []const ExceptionInfo {
    const info = @typeInfo(@TypeOf(exceptions));
    if (info != .@"struct") {
        @compileError("exceptions must be a struct literal");
    }
    const Holder = struct {
        const value = buildExceptionArray(exceptions);
    };
    return &Holder.value;
}

fn buildExceptionArray(
    comptime exceptions: anytype,
) [@typeInfo(@TypeOf(exceptions)).@"struct".field_names.len]ExceptionInfo {
    const info = @typeInfo(@TypeOf(exceptions));
    var out: [info.@"struct".field_names.len]ExceptionInfo = undefined;
    inline for (info.@"struct".field_names, 0..) |field_name, i| {
        const value = @field(exceptions, field_name);
        if (@TypeOf(value) != types.ExceptionDef) {
            @compileError(fmt.comptimePrint(
                "withExceptions field '{s}' expects a definition from py.exception",
                .{field_name},
            ));
        }
        const raw_name: []const u8 = value.name[0..value.name.len];
        out[i] = .{
            .name = shortName(raw_name),
            .doc = sentinelSlice(value.doc),
            .base = @tagName(value.base),
        };
    }
    return out;
}

/// Build class metadata from a `py.Class`/`py.BaseClass` definition.
pub fn buildClass(
    comptime name: [:0]const u8,
    comptime doc: ?[:0]const u8,
    comptime methods: anytype,
) Class {
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    const Holder = struct {
        const value = buildMemberArray(methods);
    };
    return .{
        .name = shortName(name[0..name.len]),
        .doc = optSlice(doc),
        .members = &Holder.value,
    };
}

fn buildMemberArray(
    comptime methods: anytype,
) [method_mod.methodCount(methods) + method_mod.propertyCount(methods)]Member {
    @setEvalBranchQuota(200000);
    const info = @typeInfo(@TypeOf(methods));
    if (info != .@"struct") {
        @compileError("methods must be a struct literal");
    }
    const count = method_mod.methodCount(methods) + method_mod.propertyCount(methods);
    var out: [count]Member = undefined;
    var index: usize = 0;
    inline for (info.@"struct".field_names) |field_name| {
        const spec = @field(methods, field_name);
        if (comptime method_mod.isBufferSpec(spec)) continue;
        if (comptime method_mod.isPropertySpec(spec)) {
            out[index] = .{ .property = propertyMeta(field_name, spec) };
        } else {
            if (comptime method_mod.isSlotOnlyField(field_name)) continue;
            out[index] = .{ .method = methodMeta(field_name, spec) };
        }
        index += 1;
    }
    return out;
}

fn propertyMeta(comptime field_name: []const u8, comptime spec: PropertySpec) Property {
    return .{
        .name = field_name,
        .doc = optSlice(spec.doc),
        .get_annotation = spec.get_annotation,
        .set_annotation = spec.set_annotation,
    };
}

fn methodMeta(comptime field_name: []const u8, comptime spec: anytype) Method {
    @setEvalBranchQuota(200000);
    const Func = @TypeOf(spec.func);
    const kind = @TypeOf(spec).kind;
    const options = spec.options;
    if (@typeInfo(Func) != .@"fn") {
        @compileError("method func must be a function");
    }
    const fn_info = @typeInfo(Func).@"fn";
    const name: []const u8 = if (options.name) |custom| custom[0..custom.len] else field_name;
    const hidden = comptime method_mod.receiverInfo(spec.func, kind, options.py_self, options.module_state).hidden;
    const all_types = comptime method_mod.paramTypes(fn_info.param_types);
    const visible_types = comptime method_mod.argTypes(all_types, hidden);
    method_mod.validateArgNames(
        spec.func,
        options.args,
        kind,
        options.py_self,
        options.module_state,
        options.options_param,
        options.options_positional,
    );
    method_mod.validateDefaultsFor(
        spec.func,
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

    const param_count = comptime paramCount(options, visible_types);
    const ParamsHolder = ParamArrayHolder(name, kind, options, spec.func, param_count);
    return .{
        .name = name,
        .kind = kind,
        .doc = optSlice(options.doc),
        .params = &ParamsHolder.value,
        .returns = returnAnnotation(name, fn_info, options.returns, options.bytes),
    };
}

fn paramCount(comptime options: anytype, comptime visible_types: []const type) usize {
    if (comptime options.options_param) {
        const options_type = visible_types[visible_types.len - 1];
        const opt_count = comptime method_mod.optionsFieldCount(options_type);
        const fixed_len = visible_types.len - 1;
        if (comptime options.args) |names| {
            if (opt_count == 0 or comptime options.options_positional) return names.len + opt_count;
            const sig = comptime method_mod.parseSignature(names);
            const keyword_context = sig.keyword_only_count > 0 or sig.varargs_entry != null;
            return names.len + opt_count + @intFromBool(!keyword_context);
        }
        const fixed_count = fixed_len + @intFromBool(fixed_len > 0);
        if (opt_count == 0) return fixed_count;
        if (comptime options.options_positional) return fixed_count + opt_count;
        return fixed_count + 1 + opt_count;
    }
    if (comptime options.args) |names| return names.len;
    return visible_types.len + @intFromBool(visible_types.len > 0);
}

fn ParamArrayHolder(
    comptime name: []const u8,
    comptime kind: MethodKind,
    comptime options: anytype,
    comptime func: anytype,
    comptime count: usize,
) type {
    return struct {
        const value = buildParamArray(name, kind, options, func, count);
    };
}

fn buildParamArray(
    comptime name: []const u8,
    comptime kind: MethodKind,
    comptime options: anytype,
    comptime func: anytype,
    comptime count: usize,
) [count]Param {
    @setEvalBranchQuota(200000);
    const fn_info = @typeInfo(@TypeOf(func)).@"fn";
    const hidden = comptime method_mod.receiverInfo(func, kind, options.py_self, options.module_state).hidden;
    const all_types = comptime method_mod.paramTypes(fn_info.param_types);
    const visible_types = comptime method_mod.argTypes(all_types, hidden);
    if (comptime options.options_param) {
        return buildOptionsParamArray(name, options, visible_types, count);
    }
    var out: [count]Param = undefined;
    var index: usize = 0;
    const defaults = options.defaults;
    const defaults_len: usize = if (defaults) |list| list.len else 0;
    if (comptime options.args) |arg_names| {
        const sig = comptime method_mod.parseSignature(arg_names);
        const first_default = sig.named_count - defaults_len;
        inline for (sig.entries) |entry| {
            if (!entry.is_param) {
                out[index] = .{
                    .kind = switch (entry.marker) {
                        .positional_only => .positional_only_marker,
                        .keyword_only => .keyword_only_marker,
                        .none => .positional_only_marker,
                    },
                };
                index += 1;
                continue;
            }
            const visible_type = visible_types[entry.param_index];
            const is_capture = entry.kind == .varargs or entry.kind == .varkw;
            var default_text: ?[]const u8 = null;
            if (entry.kind == .positional_only or
                entry.kind == .positional_or_keyword or
                entry.kind == .keyword_only)
            {
                if (defaults) |list| {
                    if (entry.named_index >= first_default) {
                        default_text = formatDefaultWithBytes(
                            visible_type,
                            list[entry.named_index - first_default],
                            options.bytes,
                        );
                    }
                }
                if (default_text == null and isDefaultNoneType(visible_type)) {
                    default_text = "None";
                }
            }
            out[index] = .{
                .kind = switch (entry.kind) {
                    .positional_only => .positional_only,
                    .positional_or_keyword => .positional_or_keyword,
                    .keyword_only => .keyword_only,
                    .varargs => .varargs,
                    .varkw => .varkw,
                },
                .name = entry.name,
                .annotation = if (is_capture)
                    "Any"
                else
                    stub_types.paramAnnotationWithBytes(visible_type, options.bytes),
                .default = default_text,
            };
            index += 1;
        }
    } else {
        const first_default = visible_types.len - defaults_len;
        inline for (visible_types, 0..) |visible_type, i| {
            var default_text: ?[]const u8 = null;
            if (defaults) |list| {
                if (i >= first_default) {
                    default_text = formatDefaultWithBytes(visible_type, list[i - first_default], options.bytes);
                }
            }
            if (default_text == null and isDefaultNoneType(visible_type)) {
                default_text = "None";
            }
            out[index] = .{
                .kind = .positional_only,
                .name = fallbackParamName(name, i),
                .annotation = stub_types.paramAnnotationWithBytes(visible_type, options.bytes),
                .default = default_text,
            };
            index += 1;
        }
        if (visible_types.len > 0) {
            out[index] = .{ .kind = .positional_only_marker };
            index += 1;
        }
    }
    if (index != count) {
        @compileError("alloconda stubgen: parameter metadata count mismatch");
    }
    return out;
}

fn markerParam(comptime marker: method_mod.SignatureMarker) Param {
    return .{
        .kind = switch (marker) {
            .positional_only => .positional_only_marker,
            .keyword_only => .keyword_only_marker,
            .none => .positional_only_marker,
        },
    };
}

fn appendFixedEntry(
    out: anytype,
    index: *usize,
    comptime entry: method_mod.SignatureEntry,
    comptime fixed_types: []const type,
    comptime defaults: ?[]const DefaultValue,
    comptime first_default: usize,
    comptime bytes: bool,
) void {
    if (comptime !entry.is_param) {
        out[index.*] = markerParam(entry.marker);
        index.* += 1;
        return;
    }
    const visible_type = fixed_types[entry.param_index];
    const is_capture = comptime (entry.kind == .varargs or entry.kind == .varkw);
    var default_text: ?[]const u8 = null;
    if (comptime (entry.kind == .positional_only or
        entry.kind == .positional_or_keyword or
        entry.kind == .keyword_only))
    {
        if (defaults) |list| {
            if (entry.named_index >= first_default) {
                default_text = formatDefaultWithBytes(
                    visible_type,
                    list[entry.named_index - first_default],
                    bytes,
                );
            }
        }
        if (default_text == null and comptime isDefaultNoneType(visible_type)) {
            default_text = "None";
        }
    }
    out[index.*] = .{
        .kind = switch (entry.kind) {
            .positional_only => .positional_only,
            .positional_or_keyword => .positional_or_keyword,
            .keyword_only => .keyword_only,
            .varargs => .varargs,
            .varkw => .varkw,
        },
        .name = entry.name,
        .annotation = if (is_capture)
            "Any"
        else
            stub_types.paramAnnotationWithBytes(visible_type, bytes),
        .default = default_text,
    };
    index.* += 1;
}

fn appendOptionFields(
    out: anytype,
    index: *usize,
    comptime st: anytype,
    comptime options: anytype,
    comptime kind: ParamKind,
) void {
    inline for (st.field_names, st.field_types, st.field_attrs) |field_name, FT, attrs| {
        if (comptime !attrs.@"comptime") {
            var default_text: ?[]const u8 = null;
            const default_value = comptime attrs.defaultValue(FT);
            if (default_value) |value| {
                default_text = comptime stub_types.formatDefaultValueWithBytes(FT, value, options.bytes);
            } else if (comptime isDefaultNoneType(FT)) {
                default_text = "None";
            }
            out[index.*] = .{
                .kind = kind,
                .name = field_name[0..field_name.len],
                .annotation = stub_types.paramAnnotationWithBytes(FT, options.bytes),
                .default = default_text,
            };
            index.* += 1;
        }
    }
}

/// Index in `.args` entries where positional-or-keyword options fields are
/// inserted: after fixed positional parameters (and `/`) and before `*`,
/// `*args`, keyword-only fixed parameters, and `**kwargs`.
fn positionalOptionsInsertionIndex(comptime sig: anytype) usize {
    return comptime blk: {
        var boundary: usize = 0;
        for (sig.entries, 0..) |entry, idx| {
            if (entry.is_param and (entry.kind == .varargs or entry.kind == .varkw)) break;
            if (!entry.is_param and entry.marker == .keyword_only) break;
            if (entry.is_param and entry.kind == .keyword_only) break;
            boundary = idx + 1;
        }
        break :blk boundary;
    };
}

fn buildOptionsParamArray(
    comptime name: []const u8,
    comptime options: anytype,
    comptime visible_types: []const type,
    comptime count: usize,
) [count]Param {
    @setEvalBranchQuota(200000);
    const fixed_len = visible_types.len - 1;
    const fixed_types = visible_types[0..fixed_len];
    const options_type = visible_types[visible_types.len - 1];
    const st = @typeInfo(options_type).@"struct";
    const defaults = options.defaults;
    const defaults_len: usize = if (defaults) |list| list.len else 0;
    const opt_count = comptime method_mod.optionsFieldCount(options_type);
    const options_positional = comptime options.options_positional;
    var out: [count]Param = undefined;
    var index: usize = 0;

    if (comptime options.args) |arg_names| {
        const sig = comptime method_mod.parseSignature(arg_names);
        const first_default = sig.named_count - defaults_len;
        if (comptime options_positional) {
            const insert_index = comptime positionalOptionsInsertionIndex(sig);
            inline for (sig.entries[0..insert_index]) |entry| {
                appendFixedEntry(
                    &out,
                    &index,
                    entry,
                    fixed_types,
                    defaults,
                    first_default,
                    options.bytes,
                );
            }
            appendOptionFields(&out, &index, st, options, .positional_or_keyword);
            inline for (sig.entries[insert_index..]) |entry| {
                if (comptime entry.is_param and entry.kind == .varkw) continue;
                appendFixedEntry(
                    &out,
                    &index,
                    entry,
                    fixed_types,
                    defaults,
                    first_default,
                    options.bytes,
                );
            }
        } else {
            const keyword_context = sig.keyword_only_count > 0 or sig.varargs_entry != null;
            inline for (sig.entries) |entry| {
                if (comptime entry.is_param and entry.kind == .varkw) continue;
                appendFixedEntry(
                    &out,
                    &index,
                    entry,
                    fixed_types,
                    defaults,
                    first_default,
                    options.bytes,
                );
            }
            if (opt_count > 0 and !keyword_context) {
                out[index] = .{ .kind = .keyword_only_marker };
                index += 1;
            }
            appendOptionFields(&out, &index, st, options, .keyword_only);
        }
    } else {
        const first_default = fixed_len - defaults_len;
        inline for (fixed_types, 0..) |visible_type, i| {
            var default_text: ?[]const u8 = null;
            if (defaults) |list| {
                if (i >= first_default) {
                    default_text = formatDefaultWithBytes(visible_type, list[i - first_default], options.bytes);
                }
            }
            if (default_text == null and isDefaultNoneType(visible_type)) {
                default_text = "None";
            }
            out[index] = .{
                .kind = .positional_only,
                .name = fallbackParamName(name, i),
                .annotation = stub_types.paramAnnotationWithBytes(visible_type, options.bytes),
                .default = default_text,
            };
            index += 1;
        }
        if (fixed_len > 0) {
            out[index] = .{ .kind = .positional_only_marker };
            index += 1;
        }
        if (comptime options_positional) {
            appendOptionFields(&out, &index, st, options, .positional_or_keyword);
        } else {
            if (opt_count > 0) {
                out[index] = .{ .kind = .keyword_only_marker };
                index += 1;
            }
            appendOptionFields(&out, &index, st, options, .keyword_only);
        }
    }
    if (comptime options.args) |arg_names| {
        const sig = comptime method_mod.parseSignature(arg_names);
        if (sig.varkw_entry) |vidx| {
            const entry = sig.entries[vidx];
            out[index] = .{
                .kind = .varkw,
                .name = entry.name,
                .annotation = "Any",
                .default = null,
            };
            index += 1;
        }
    }
    if (index != count) {
        @compileError("alloconda stubgen: parameter metadata count mismatch");
    }
    return out;
}

fn returnAnnotation(
    comptime name: []const u8,
    comptime fn_info: anytype,
    comptime override: ?[]const u8,
    comptime bytes: bool,
) []const u8 {
    if (override) |annotation| {
        return stub_types.explicitReturnAnnotation(annotation);
    }
    const ret_type = fn_info.return_type orelse
        @compileError("method must return a value");
    const payload = switch (@typeInfo(ret_type)) {
        .error_union => |eu| eu.payload,
        else => ret_type,
    };
    if (mem.eql(u8, name, "__new__")) return "Self";
    if (mem.eql(u8, name, "__init__") or mem.eql(u8, name, "__del__")) return "None";
    if (isCompareName(name) and (payload == bool or isOptionalBool(payload))) return "bool";
    if ((payload == types.Object or payload == types.OwnedObject) and returnsStringDunder(name)) return "str";
    if ((payload == types.Object or payload == types.OwnedObject) and returnsSelfDunder(name)) return "Self";
    return stub_types.annotationWithBytes(payload, bytes);
}

fn returnsStringDunder(comptime name: []const u8) bool {
    return mem.eql(u8, name, "__repr__") or mem.eql(u8, name, "__str__");
}

fn returnsSelfDunder(comptime name: []const u8) bool {
    return mem.eql(u8, name, "__enter__") or
        mem.eql(u8, name, "__aenter__") or
        mem.eql(u8, name, "__iter__") or
        mem.eql(u8, name, "__aiter__") or
        isInplaceOpName(name);
}

fn isOptionalBool(comptime T: type) bool {
    if (@typeInfo(T) != .optional) return false;
    return @typeInfo(T).optional.child == bool;
}

fn isCompareName(comptime name: []const u8) bool {
    return mem.eql(u8, name, "__eq__") or
        mem.eql(u8, name, "__ne__") or
        mem.eql(u8, name, "__lt__") or
        mem.eql(u8, name, "__le__") or
        mem.eql(u8, name, "__gt__") or
        mem.eql(u8, name, "__ge__");
}

fn isBinaryOpName(comptime name: []const u8) bool {
    const names = [_][]const u8{
        "__add__",      "__sub__",       "__mul__",    "__truediv__",
        "__floordiv__", "__mod__",       "__divmod__", "__matmul__",
        "__and__",      "__or__",        "__xor__",    "__lshift__",
        "__rshift__",   "__iadd__",      "__isub__",   "__imul__",
        "__itruediv__", "__ifloordiv__", "__imod__",   "__imatmul__",
        "__iand__",     "__ior__",       "__ixor__",   "__ilshift__",
        "__irshift__",
    };
    inline for (names) |candidate| {
        if (mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

fn isInplaceOpName(comptime name: []const u8) bool {
    const names = [_][]const u8{
        "__iadd__",      "__isub__", "__imul__",    "__itruediv__",
        "__ifloordiv__", "__imod__", "__imatmul__", "__iand__",
        "__ior__",       "__ixor__", "__ilshift__", "__irshift__",
        "__ipow__",
    };
    inline for (names) |candidate| {
        if (mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

fn fallbackParamName(comptime name: []const u8, comptime index: usize) []const u8 {
    if (index == 0) {
        if (isCompareName(name) or isBinaryOpName(name)) return "other";
        if (mem.eql(u8, name, "__pow__") or mem.eql(u8, name, "__ipow__")) return "exponent";
        if (mem.eql(u8, name, "__getitem__") or mem.eql(u8, name, "__delitem__")) return "key";
        if (mem.eql(u8, name, "__setitem__")) return "key";
        if (mem.eql(u8, name, "__contains__")) return "value";
        if (mem.eql(u8, name, "__getattr__") or
            mem.eql(u8, name, "__getattribute__") or
            mem.eql(u8, name, "__setattr__") or
            mem.eql(u8, name, "__delattr__"))
        {
            return "name";
        }
        if (mem.eql(u8, name, "__get__") or
            mem.eql(u8, name, "__set__") or
            mem.eql(u8, name, "__delete__"))
        {
            return "obj";
        }
        return fmt.comptimePrint("arg{d}", .{index});
    }
    if (index == 1) {
        if (mem.eql(u8, name, "__pow__") or mem.eql(u8, name, "__ipow__")) return "mod";
        if (mem.eql(u8, name, "__setitem__") or
            mem.eql(u8, name, "__setattr__") or
            mem.eql(u8, name, "__set__"))
        {
            return "value";
        }
        if (mem.eql(u8, name, "__get__")) return "owner";
    }
    return fmt.comptimePrint("arg{d}", .{index});
}

fn shortName(comptime name: []const u8) []const u8 {
    if (mem.findScalarLast(u8, name, '.')) |idx| {
        if (idx + 1 < name.len) return name[idx + 1 ..];
    }
    return name;
}

fn optSlice(comptime opt: ?[:0]const u8) []const u8 {
    return if (opt) |value| value[0..value.len] else "";
}

fn sentinelSlice(comptime value: [:0]const u8) []const u8 {
    return value[0..value.len];
}

// ============================================================================
// Default value formatting
// ============================================================================

inline fn formatDefault(comptime value: DefaultValue) []const u8 {
    return formatDefaultWithBytes(types.Object, value, false);
}

fn isDefaultNoneType(comptime T: type) bool {
    return @typeInfo(T) == .optional or types.isMaybeType(T);
}

fn defaultBytesMode(comptime T: type, comptime bytes: bool) bool {
    if (!bytes) return false;
    if (comptime types.isMaybeType(T)) {
        return defaultBytesMode(types.MaybePayload(T), bytes);
    }
    if (comptime @typeInfo(T) == .optional) {
        return defaultBytesMode(@typeInfo(T).optional.child, bytes);
    }
    return T == []const u8 or T == [:0]const u8;
}

fn DefaultTupleElementType(comptime T: type, comptime index: usize) type {
    const U = if (comptime @typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
    return switch (@typeInfo(U)) {
        .@"struct" => |st| if (st.is_tuple and index < st.field_names.len)
            st.field_types[index]
        else
            types.Object,
        .array => |arr| if (index < arr.len) arr.child else types.Object,
        else => types.Object,
    };
}

inline fn formatDefaultWithBytes(
    comptime T: type,
    comptime value: DefaultValue,
    comptime bytes: bool,
) []const u8 {
    comptime {
        if (types.isMaybeType(T)) {
            return switch (value) {
                .none => "None",
                else => formatDefaultWithBytes(types.MaybePayload(T), value, bytes),
            };
        }
        return switch (value) {
            .none => "None",
            .boolean => |flag| if (flag) "True" else "False",
            .int => |number| fmt.comptimePrint("{d}", .{number}),
            .uint => |number| fmt.comptimePrint("{d}", .{number}),
            .float => |number| stub_types.formatFloat(number),
            .string => |text| if (defaultBytesMode(T, bytes))
                stub_types.formatPythonBytes(text)
            else
                stub_types.formatPythonString(text),
            .bytes => |data| stub_types.formatPythonBytes(data),
            .enum_literal => |name| stub_types.formatPythonString(name),
            .tuple => |items| blk: {
                var out: []const u8 = "(";
                var count: usize = 0;
                for (items, 0..) |item, i| {
                    if (count > 0) out = fmt.comptimePrint("{s}, ", .{out});
                    out = fmt.comptimePrint("{s}{s}", .{
                        out,
                        formatDefaultWithBytes(DefaultTupleElementType(T, i), item, bytes),
                    });
                    count += 1;
                }
                if (count == 1) break :blk fmt.comptimePrint("{s},)", .{out});
                break :blk fmt.comptimePrint("{s})", .{out});
            },
        };
    }
}

// ============================================================================
// Rendering
// ============================================================================

const Out = struct {
    list: std.ArrayList(u8) = .empty,
    allocator: mem.Allocator,
    uses_any: bool = false,
    uses_self: bool = false,
    uses_iterable: bool = false,
    uses_types: bool = false,

    fn append(self: *Out, text: []const u8) mem.Allocator.Error!void {
        try self.list.appendSlice(self.allocator, text);
    }

    fn appendByte(self: *Out, byte: u8) mem.Allocator.Error!void {
        try self.list.append(self.allocator, byte);
    }

    fn annotation(self: *Out, text: []const u8) mem.Allocator.Error!void {
        if (mem.find(u8, text, "Any") != null) self.uses_any = true;
        if (mem.find(u8, text, "Self") != null) self.uses_self = true;
        if (mem.find(u8, text, "Iterable") != null) self.uses_iterable = true;
        try self.append(text);
    }
};

/// Return a valid synthetic `ModuleType` subclass identifier for a nested
/// module path (for example `"sub.deep"` becomes `"_SubDeepModule"`).
pub fn moduleClassName(allocator: mem.Allocator, path: []const u8) mem.Allocator.Error![]u8 {
    var name: std.ArrayList(u8) = .empty;
    errdefer name.deinit(allocator);
    try name.append(allocator, '_');
    var upper = true;
    for (path) |ch| {
        if (ch == '.' or ch == '_' or !std.ascii.isAlphanumeric(ch)) {
            upper = true;
            continue;
        }
        if (upper and std.ascii.isLower(ch)) {
            try name.append(allocator, std.ascii.toUpper(ch));
        } else {
            try name.append(allocator, ch);
        }
        upper = false;
    }
    if (name.items.len == 1) try name.append(allocator, 'N');
    try name.appendSlice(allocator, "Module");
    return name.toOwnedSlice(allocator);
}

/// Render a complete `.pyi` stub for the given module metadata.
pub fn render(info: ModuleInfo, allocator: mem.Allocator) mem.Allocator.Error![]u8 {
    var body: Out = .{ .allocator = allocator };
    defer body.list.deinit(allocator);

    for (info.attrs) |attr| {
        try beginBlock(&body);
        try body.append(attr.name);
        try body.append(": ");
        try body.annotation(attr.annotation);
        try body.append("\n");
    }

    for (info.methods) |item| {
        try beginBlock(&body);
        try writeMethod(&body, "", "    ", item, false);
    }

    for (info.exceptions) |exception| {
        try beginBlock(&body);
        try writeException(&body, "", "    ", exception);
    }

    for (info.classes) |class| {
        try beginBlock(&body);
        try writeClass(&body, "", "    ", "        ", class);
    }

    if (info.submodules.len > 0) {
        try writeSubmoduleDeclarations(&body, "", info.submodules);
        for (info.submodules) |sub| {
            try beginBlock(&body);
            const class_name = try moduleClassName(allocator, sub.name);
            defer allocator.free(class_name);
            try body.append(sub.name);
            try body.append(": ");
            try body.append(class_name);
            try body.append("\n");
        }
    }

    try writeAll(&body, info);

    var out: Out = .{ .allocator = allocator };
    errdefer out.list.deinit(allocator);
    try out.append("# Generated by alloconda. Do not edit.\n");
    if (info.doc.len > 0) {
        try out.append("\n");
        try writeDocstring(&out, "", info.doc);
        try out.append("\n");
    }
    const has_imports = body.uses_types or body.uses_iterable or body.uses_any or body.uses_self;
    if (body.uses_types) try out.append("import types\n");
    if (body.uses_iterable) try out.append("from collections.abc import Iterable\n");
    if (body.uses_any or body.uses_self) {
        try out.append("from typing import ");
        if (body.uses_any) try out.append("Any");
        if (body.uses_any and body.uses_self) try out.append(", ");
        if (body.uses_self) try out.append("Self");
        try out.append("\n");
    }
    if (has_imports) try out.append("\n");
    try out.list.appendSlice(allocator, body.list.items);
    return out.list.toOwnedSlice(allocator);
}

fn beginBlock(out: *Out) mem.Allocator.Error!void {
    if (out.list.items.len > 0) try out.append("\n");
}

fn writeDocstring(
    out: *Out,
    indent: []const u8,
    doc: []const u8,
) mem.Allocator.Error!void {
    if (doc.len == 0) return;
    try out.append(indent);
    try out.append("\"\"\"");
    for (doc) |ch| {
        switch (ch) {
            '\\' => try out.append("\\\\"),
            '"' => try out.append("\\\""),
            '\r' => try out.append("\\r"),
            else => if (ch < 0x20 and ch != '\n' and ch != '\t') {
                var buf: [8]u8 = undefined;
                const escaped = mem.print(&buf, "\\x{X:0>2}", .{ch}) catch unreachable;
                try out.append(escaped);
            } else {
                try out.appendByte(ch);
            },
        }
    }
    try out.append("\"\"\"\n");
}

fn appendPythonString(out: *Out, text: []const u8) mem.Allocator.Error!void {
    try out.append("\"");
    for (text) |ch| {
        switch (ch) {
            '\\' => try out.append("\\\\"),
            '"' => try out.append("\\\""),
            '\n' => try out.append("\\n"),
            '\r' => try out.append("\\r"),
            '\t' => try out.append("\\t"),
            else => if (ch < 0x20 or ch == 0x7f) {
                var buf: [8]u8 = undefined;
                const escaped = mem.print(&buf, "\\x{X:0>2}", .{ch}) catch unreachable;
                try out.append(escaped);
            } else {
                try out.appendByte(ch);
            },
        }
    }
    try out.append("\"");
}

fn writeMethod(
    out: *Out,
    indent: []const u8,
    body_indent: []const u8,
    item: Method,
    in_class: bool,
) mem.Allocator.Error!void {
    const is_new = mem.eql(u8, item.name, "__new__");
    var self_param: ?[]const u8 = null;
    if (in_class) {
        switch (item.kind) {
            .instance => self_param = "self",
            .classmethod => self_param = "cls",
            .staticmethod => {},
            .function => {},
        }
    } else {
        switch (item.kind) {
            .instance => self_param = "self",
            .classmethod => self_param = "cls",
            .staticmethod, .function => {},
        }
    }

    if (in_class) {
        if (item.kind == .classmethod and !is_new) {
            try out.append(indent);
            try out.append("@classmethod\n");
        } else if (item.kind == .staticmethod or item.kind == .function) {
            try out.append(indent);
            try out.append("@staticmethod\n");
        }
    }

    try writeDef(out, indent, body_indent, item.name, item.params, self_param, item.returns, item.doc);
}

/// Render a module-level function inside a synthetic `ModuleType` subclass.
///
/// Module objects expose functions as plain attributes, so the stub models
/// them as bound methods with a leading `self` parameter. Calling
/// `module.func(...)` therefore balances the instance binding exactly like
/// runtime attribute lookup.
fn writeSubmoduleMethod(
    out: *Out,
    indent: []const u8,
    body_indent: []const u8,
    item: Method,
) mem.Allocator.Error!void {
    if (item.kind == .staticmethod) {
        try out.append(indent);
        try out.append("@staticmethod\n");
        try writeDef(out, indent, body_indent, item.name, item.params, null, item.returns, item.doc);
        return;
    }
    if (item.kind == .classmethod) {
        try out.append(indent);
        try out.append("@classmethod\n");
        try writeDef(out, indent, body_indent, item.name, item.params, "cls", item.returns, item.doc);
        return;
    }
    try writeDef(out, indent, body_indent, item.name, item.params, "self", item.returns, item.doc);
}

fn writeDef(
    out: *Out,
    indent: []const u8,
    body_indent: []const u8,
    name: []const u8,
    params: []const Param,
    self_param: ?[]const u8,
    returns: []const u8,
    doc: []const u8,
) mem.Allocator.Error!void {
    try out.append(indent);
    try out.append("def ");
    try out.append(name);
    try out.append("(");
    try writeParams(out, params, self_param);
    try out.append(") -> ");
    try out.annotation(returns);
    if (doc.len == 0) {
        try out.append(": ...\n");
        return;
    }
    try out.append(":\n");
    try writeDocstring(out, body_indent, doc);
    try out.append(body_indent);
    try out.append("...\n");
}

fn writeParams(
    out: *Out,
    params: []const Param,
    self_param: ?[]const u8,
) mem.Allocator.Error!void {
    var first = true;
    if (self_param) |prefix| {
        try out.append(prefix);
        first = false;
    }
    for (params) |param| {
        if (!first) try out.append(", ");
        first = false;
        switch (param.kind) {
            .positional_only_marker => try out.append("/"),
            .keyword_only_marker => try out.append("*"),
            .varargs => {
                try out.append("*");
                try out.append(param.name);
                try out.append(": ");
                try out.annotation(param.annotation);
            },
            .varkw => {
                try out.append("**");
                try out.append(param.name);
                try out.append(": ");
                try out.annotation(param.annotation);
            },
            .positional_only, .positional_or_keyword, .keyword_only => {
                try out.append(param.name);
                try out.append(": ");
                try out.annotation(param.annotation);
                if (param.default) |default_text| {
                    try out.append(" = ");
                    try out.append(default_text);
                }
            },
        }
    }
}

fn writeProperty(
    out: *Out,
    indent: []const u8,
    body_indent: []const u8,
    prop: Property,
) mem.Allocator.Error!void {
    if (prop.get_annotation) |get_annotation| {
        try out.append(indent);
        try out.append("@property\n");
        try writeDef(
            out,
            indent,
            body_indent,
            prop.name,
            &.{},
            "self",
            get_annotation,
            prop.doc,
        );
        if (prop.set_annotation) |set_annotation| {
            try out.append("\n");
            try out.append(indent);
            try out.append("@");
            try out.append(prop.name);
            try out.append(".setter\n");
            const setter_params = [_]Param{
                .{
                    .kind = .positional_or_keyword,
                    .name = "value",
                    .annotation = set_annotation,
                },
            };
            try writeDef(
                out,
                indent,
                body_indent,
                prop.name,
                &setter_params,
                "self",
                "None",
                "",
            );
        }
        return;
    }
    try out.append(indent);
    try out.append(prop.name);
    try out.append(": ");
    if (prop.set_annotation) |set_annotation| {
        try out.annotation(set_annotation);
    } else {
        try out.annotation("Any");
    }
    try out.append("\n");
}

fn writeClass(
    out: *Out,
    indent: []const u8,
    member_indent: []const u8,
    body_indent: []const u8,
    class: Class,
) mem.Allocator.Error!void {
    try out.append(indent);
    try out.append("class ");
    try out.append(class.name);
    if (class.doc.len == 0 and class.members.len == 0) {
        try out.append(": ...\n");
        return;
    }
    try out.append(":\n");
    if (class.doc.len > 0) {
        try writeDocstring(out, member_indent, class.doc);
    }
    if (class.members.len > 0) {
        if (class.doc.len > 0) try out.append("\n");
        for (class.members, 0..) |member, i| {
            if (i > 0) try out.append("\n");
            switch (member) {
                .method => |item| try writeMethod(out, member_indent, body_indent, item, true),
                .property => |prop| try writeProperty(out, member_indent, body_indent, prop),
            }
        }
    }
}

fn writeException(
    out: *Out,
    indent: []const u8,
    doc_indent: []const u8,
    exception: ExceptionInfo,
) mem.Allocator.Error!void {
    try out.append(indent);
    try out.append("class ");
    try out.append(exception.name);
    try out.append("(");
    try out.append(exception.base);
    try out.append(")");
    if (exception.doc.len == 0) {
        try out.append(": ...\n");
        return;
    }
    try out.append(":\n");
    try writeDocstring(out, doc_indent, exception.doc);
}

fn writeSubmoduleDeclarations(
    out: *Out,
    parent_path: []const u8,
    submodules: []const Submodule,
) mem.Allocator.Error!void {
    for (submodules) |sub| {
        const path = if (parent_path.len == 0)
            try out.allocator.dupe(u8, sub.name)
        else
            try out.allocator.print("{s}.{s}", .{ parent_path, sub.name });
        defer out.allocator.free(path);
        // Emit children before parents so annotation references resolve in
        // declaration order.
        try writeSubmoduleDeclarations(out, path, sub.submodules);
        try beginBlock(out);
        try writeSubmoduleClass(out, path, sub);
    }
}

fn writeSubmoduleClass(
    out: *Out,
    path: []const u8,
    sub: Submodule,
) mem.Allocator.Error!void {
    out.uses_types = true;
    const class_name = try moduleClassName(out.allocator, path);
    defer out.allocator.free(class_name);

    const has_members = sub.attrs.len > 0 or
        sub.classes.len > 0 or
        sub.exceptions.len > 0 or
        sub.methods.len > 0 or
        sub.submodules.len > 0;

    try out.append("class ");
    try out.append(class_name);
    try out.append("(types.ModuleType)");
    if (sub.doc.len == 0 and !has_members) {
        try out.append(": ...\n");
        return;
    }
    try out.append(":\n");
    if (sub.doc.len > 0) {
        try writeDocstring(out, "    ", sub.doc);
    }
    if (!has_members) return;
    if (sub.doc.len > 0) try out.append("\n");

    var first = true;
    for (sub.attrs) |attr| {
        if (!first) try out.append("\n");
        first = false;
        try out.append("    ");
        try out.append(attr.name);
        try out.append(": ");
        try out.annotation(attr.annotation);
        try out.append("\n");
    }
    for (sub.classes) |class| {
        if (!first) try out.append("\n");
        first = false;
        try writeClass(out, "    ", "        ", "            ", class);
    }
    for (sub.exceptions) |exception| {
        if (!first) try out.append("\n");
        first = false;
        try writeException(out, "    ", "        ", exception);
    }
    for (sub.methods) |item| {
        if (!first) try out.append("\n");
        first = false;
        try writeSubmoduleMethod(out, "    ", "        ", item);
    }
    for (sub.submodules) |child| {
        if (!first) try out.append("\n");
        first = false;
        const child_path = try out.allocator.print("{s}.{s}", .{ path, child.name });
        defer out.allocator.free(child_path);
        const child_class = try moduleClassName(out.allocator, child_path);
        defer out.allocator.free(child_class);
        try out.append("    ");
        try out.append(child.name);
        try out.append(": ");
        try out.append(child_class);
        try out.append("\n");
    }
}

fn writeAll(out: *Out, info: ModuleInfo) mem.Allocator.Error!void {
    const count = info.attrs.len + info.methods.len + info.exceptions.len +
        info.classes.len + info.submodules.len;
    if (count == 0) return;
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(out.allocator);
    try names.ensureTotalCapacity(out.allocator, count);
    for (info.attrs) |attr| names.appendAssumeCapacity(attr.name);
    for (info.methods) |item| names.appendAssumeCapacity(item.name);
    for (info.exceptions) |exception| names.appendAssumeCapacity(exception.name);
    for (info.classes) |class| names.appendAssumeCapacity(class.name);
    for (info.submodules) |sub| names.appendAssumeCapacity(sub.name);

    const items = names.items;
    // Insertion sort keeps output deterministic and matches Python's sorted().
    for (1..items.len) |i| {
        var j = i;
        while (j > 0 and mem.lessThan(u8, items[j], items[j - 1])) : (j -= 1) {
            const tmp = items[j];
            items[j] = items[j - 1];
            items[j - 1] = tmp;
        }
    }
    try beginBlock(out);
    try out.append("__all__ = [\n");
    for (items) |name| {
        try out.append("    ");
        try appendPythonString(out, name);
        try out.append(",\n");
    }
    try out.append("]\n");
}

// ============================================================================
// Tests
// ============================================================================

test "render emits functions, classes, properties, exceptions, and attrs" {
    const add_params = [_]Param{
        .{ .kind = .positional_only, .name = "a", .annotation = "int" },
        .{ .kind = .positional_only, .name = "b", .annotation = "int", .default = "2" },
        .{ .kind = .positional_only_marker },
    };
    const method_params = [_]Param{
        .{ .kind = .positional_only, .name = "a", .annotation = "int" },
        .{ .kind = .positional_only_marker },
        .{ .kind = .keyword_only_marker },
        .{ .kind = .keyword_only, .name = "flag", .annotation = "bool", .default = "True" },
    };
    const members = [_]Member{
        .{ .property = .{
            .name = "value",
            .doc = "Current value.",
            .get_annotation = "int",
            .set_annotation = "int",
        } },
        .{ .method = .{
            .name = "__init__",
            .kind = .instance,
            .params = &.{},
            .returns = "None",
        } },
        .{ .method = .{
            .name = "compute",
            .kind = .instance,
            .doc = "Compute a value.",
            .params = &method_params,
            .returns = "int",
        } },
        .{ .method = .{
            .name = "make",
            .kind = .classmethod,
            .params = &.{},
            .returns = "Self",
        } },
    };
    const classes = [_]Class{
        .{
            .name = "Widget",
            .doc = "A sample widget.",
            .members = &members,
        },
    };
    const exceptions = [_]ExceptionInfo{
        .{ .name = "WidgetError", .doc = "Raised on widget failure.", .base = "ValueError" },
    };
    const attrs = [_]Attribute{
        .{ .name = "VERSION", .annotation = "str" },
    };
    const methods = [_]Method{
        .{
            .name = "add",
            .doc = "Add two integers.",
            .params = &add_params,
            .returns = "int",
        },
    };
    const stub = try render(.{
        .doc = "Sample module.",
        .methods = &methods,
        .attrs = &attrs,
        .classes = &classes,
        .exceptions = &exceptions,
    }, std.testing.allocator);
    defer std.testing.allocator.free(stub);

    const expected =
        \\# Generated by alloconda. Do not edit.
        \\
        \\"""Sample module."""
        \\
        \\from typing import Self
        \\
        \\VERSION: str
        \\
        \\def add(a: int, b: int = 2, /) -> int:
        \\    """Add two integers."""
        \\    ...
        \\
        \\class WidgetError(ValueError):
        \\    """Raised on widget failure."""
        \\
        \\class Widget:
        \\    """A sample widget."""
        \\
        \\    @property
        \\    def value(self) -> int:
        \\        """Current value."""
        \\        ...
        \\
        \\    @value.setter
        \\    def value(self, value: int) -> None: ...
        \\
        \\    def __init__(self) -> None: ...
        \\
        \\    def compute(self, a: int, /, *, flag: bool = True) -> int:
        \\        """Compute a value."""
        \\        ...
        \\
        \\    @classmethod
        \\    def make(cls) -> Self: ...
        \\
        \\__all__ = [
        \\    "VERSION",
        \\    "Widget",
        \\    "WidgetError",
        \\    "add",
        \\]
        \\
    ;
    try std.testing.expectEqualStrings(expected, stub);
}

test "render emits staticmethod, default omit, and variadic params" {
    const params = [_]Param{
        .{ .kind = .positional_or_keyword, .name = "a", .annotation = "int" },
        .{ .kind = .varargs, .name = "args", .annotation = "Any" },
        .{ .kind = .keyword_only_marker },
        .{ .kind = .keyword_only, .name = "label", .annotation = "str", .default = "\"x\"" },
        .{ .kind = .varkw, .name = "kwargs", .annotation = "Any" },
    };
    const members = [_]Member{
        .{ .method = .{
            .name = "run",
            .kind = .staticmethod,
            .params = &params,
            .returns = "None",
        } },
    };
    const stub = try render(.{
        .classes = &.{.{
            .name = "Runner",
            .members = &members,
        }},
    }, std.testing.allocator);
    defer std.testing.allocator.free(stub);
    const expected = "@staticmethod\n    def run(a: int, *args: Any, *, " ++
        "label: str = \"x\", **kwargs: Any) -> None: ...";
    try std.testing.expect(mem.find(u8, stub, expected) != null);
}

test "default formatting escapes strings and floats" {
    try std.testing.expectEqualStrings("None", formatDefault(.none));
    try std.testing.expectEqualStrings("True", formatDefault(.{ .boolean = true }));
    try std.testing.expectEqualStrings("-7", formatDefault(.{ .int = -7 }));
    try std.testing.expectEqualStrings("2.0", formatDefault(.{ .float = 2.0 }));
    try std.testing.expectEqualStrings("1.5", formatDefault(.{ .float = 1.5 }));
    try std.testing.expectEqualStrings(
        "\"a\\\"b\\n\\\\\"",
        formatDefault(.{ .string = "a\"b\n\\" }),
    );
}

test "moduleClassName normalizes nested submodule paths" {
    const allocator = std.testing.allocator;
    const leaf = try moduleClassName(allocator, "sub.deep.leaf");
    defer allocator.free(leaf);
    try std.testing.expectEqualStrings("_SubDeepLeafModule", leaf);
    const top = try moduleClassName(allocator, "extra");
    defer allocator.free(top);
    try std.testing.expectEqualStrings("_ExtraModule", top);
    const snake = try moduleClassName(allocator, "my_sub.inner_part");
    defer allocator.free(snake);
    try std.testing.expectEqualStrings("_MySubInnerPartModule", snake);
}

test "render emits nested submodule module types" {
    const sub_params = [_]Param{
        .{ .kind = .positional_only, .name = "a", .annotation = "int" },
        .{ .kind = .keyword_only_marker },
        .{ .kind = .keyword_only, .name = "b", .annotation = "int", .default = "2" },
        .{ .kind = .varkw, .name = "kwargs", .annotation = "Any" },
    };
    const sub_methods = [_]Method{
        .{
            .name = "child_add",
            .doc = "Add in a child.",
            .params = &sub_params,
            .returns = "int",
        },
    };
    const sub_attrs = [_]Attribute{
        .{ .name = "CHILD_VERSION", .annotation = "str" },
    };
    const property_members = [_]Member{
        .{ .property = .{
            .name = "value",
            .doc = "Child value.",
            .get_annotation = "int",
            .set_annotation = "int",
        } },
    };
    const sub_classes = [_]Class{
        .{
            .name = "ChildBox",
            .doc = "A child class.",
            .members = &property_members,
        },
    };
    const sub_exceptions = [_]ExceptionInfo{
        .{ .name = "ChildError", .doc = "A child error.", .base = "ValueError" },
    };
    const leaf_attrs = [_]Attribute{
        .{ .name = "LEAF_TAG", .annotation = "int" },
    };
    const leaf: Submodule = .{
        .name = "leaf",
        .doc = "Leaf module.",
        .attrs = &leaf_attrs,
    };
    const leaf_submodules = [_]Submodule{leaf};
    const deep_methods = [_]Method{
        .{ .name = "deep_ping", .doc = "Ping.", .returns = "str" },
    };
    const deep: Submodule = .{
        .name = "deep",
        .doc = "Deep module.",
        .methods = &deep_methods,
        .submodules = &leaf_submodules,
    };
    const deep_submodules = [_]Submodule{deep};
    const child: Submodule = .{
        .name = "child",
        .doc = "Child module.",
        .methods = &sub_methods,
        .attrs = &sub_attrs,
        .classes = &sub_classes,
        .exceptions = &sub_exceptions,
        .submodules = &deep_submodules,
    };
    const root_submodules = [_]Submodule{child};
    const attrs = [_]Attribute{
        .{ .name = "VERSION", .annotation = "str" },
    };

    const stub = try render(.{
        .doc = "Root module.",
        .attrs = &attrs,
        .submodules = &root_submodules,
    }, std.testing.allocator);
    defer std.testing.allocator.free(stub);

    try std.testing.expectStringStartsWith(stub, "# Generated by alloconda. Do not edit.\n");
    try std.testing.expect(mem.find(u8, stub, "import types\n") != null);
    try std.testing.expect(mem.find(u8, stub, "from typing import Any") != null);
    try std.testing.expect(mem.find(u8, stub, "class _ChildDeepLeafModule(types.ModuleType):") != null);
    try std.testing.expect(mem.find(u8, stub, "class _ChildDeepModule(types.ModuleType):") != null);
    try std.testing.expect(mem.find(u8, stub, "class _ChildModule(types.ModuleType):") != null);
    try std.testing.expect(mem.find(u8, stub, "\"\"\"Child module.\"\"\"") != null);
    try std.testing.expect(mem.find(u8, stub, "    class ChildBox:") != null);
    try std.testing.expect(mem.find(u8, stub, "    class ChildError(ValueError):") != null);
    try std.testing.expect(
        mem.find(u8, stub, "    def child_add(self, a: int, *, b: int = 2, **kwargs: Any) -> int:") != null,
    );
    try std.testing.expect(mem.find(u8, stub, "    deep: _ChildDeepModule") != null);
    try std.testing.expect(mem.find(u8, stub, "    leaf: _ChildDeepLeafModule") != null);
    try std.testing.expect(mem.find(u8, stub, "child: _ChildModule") != null);
    try std.testing.expect(mem.find(u8, stub, "    \"child\",\n") != null);
    // Nested declarations must precede the parent annotation that references them.
    const leaf_index = mem.find(u8, stub, "class _ChildDeepLeafModule").?;
    const deep_index = mem.find(u8, stub, "class _ChildDeepModule").?;
    const child_index = mem.find(u8, stub, "class _ChildModule").?;
    const attr_index = mem.find(u8, stub, "child: _ChildModule").?;
    try std.testing.expect(leaf_index < deep_index);
    try std.testing.expect(deep_index < child_index);
    try std.testing.expect(child_index < attr_index);
}

test "default formatting supports bytes, enum, and tuples" {
    try std.testing.expectEqualStrings("b\"hi\"", formatDefault(.{ .bytes = "hi" }));
    try std.testing.expectEqualStrings("\"fast\"", formatDefault(.{ .enum_literal = "fast" }));
    const items = [_]DefaultValue{
        .{ .int = 1 },
        .{ .string = "x" },
        .{ .enum_literal = "fast" },
    };
    try std.testing.expectEqualStrings(
        "(1, \"x\", \"fast\")",
        formatDefault(.{ .tuple = &items }),
    );
    const one = [_]DefaultValue{.{ .int = 7 }};
    try std.testing.expectEqualStrings("(7,)", formatDefault(.{ .tuple = &one }));
    const none: []const DefaultValue = &.{};
    try std.testing.expectEqualStrings("()", formatDefault(.{ .tuple = none }));
    const byte_items = [_]DefaultValue{ .{ .string = "a" }, .{ .bytes = "b" } };
    try std.testing.expectEqualStrings(
        "(b\"a\", b\"b\")",
        formatDefaultWithBytes(struct { []const u8, []const u8 }, .{ .tuple = &byte_items }, true),
    );
}
