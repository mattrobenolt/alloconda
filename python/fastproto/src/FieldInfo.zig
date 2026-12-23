//! Metadata extracted from a dataclass field.
//!
//! Ownership: `name_obj` and `type_obj` are borrowed views into references
//! owned by the `List` returned from `List.init()` and released via
//! `List.deinit()`. Derived copies created with `withType` borrow a caller-held
//! temporary reference.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const py = @import("alloconda");
const Object = py.Object;
const fastproto = @import("fastproto");
const wire = fastproto.wire;

const FieldInfo = @This();

pub const DecodeError = error{ OutOfMemory, PythonError };

name: []const u8,
name_obj: Object,
proto_field: u32,
proto_type: ?[]const u8,
type_obj: Object,

pub const List = struct {
    items: []FieldInfo,
    owned_refs: []py.OwnedObject,

    /// Initialize by introspecting a Python dataclass.
    pub fn init(allocator: Allocator, cls: Object) !List {
        const dataclasses_mod = py.dataclasses();

        const fields_func = try dataclasses_mod.getAttr("fields");
        defer fields_func.deinit();

        const fields_tuple_obj = try fields_func.call(.{cls});
        defer fields_tuple_obj.deinit();

        const fields_tuple: py.Tuple = try .fromObject(fields_tuple_obj.borrow());
        const count = try fields_tuple.len();

        const result = try allocator.alloc(FieldInfo, count);
        errdefer allocator.free(result);
        const owned_refs = try allocator.alloc(py.OwnedObject, count * 2);
        errdefer allocator.free(owned_refs);
        var owned_count: usize = 0;
        errdefer for (owned_refs[0..owned_count]) |ref| ref.deinit();

        for (0..count) |i| {
            const field = try fields_tuple.get(i);

            const name_obj = try field.getAttr("name");
            owned_refs[owned_count] = name_obj;
            owned_count += 1;
            const name = try name_obj.unicodeSlice();

            const metadata_obj = try field.getAttr("metadata");
            defer metadata_obj.deinit();

            const proto_field_obj = try getFromMapping(metadata_obj.borrow(), "proto_field") orelse {
                return py.raise(.ValueError, "field missing 'proto_field' metadata");
            };
            defer proto_field_obj.deinit();
            const proto_field: u32 = try proto_field_obj.as(u32);

            var proto_type: ?[]const u8 = null;
            if (try getFromMapping(metadata_obj.borrow(), "proto_type")) |proto_type_obj| {
                defer proto_type_obj.deinit();
                proto_type = try proto_type_obj.unicodeSlice();
            }

            const type_obj = try field.getAttr("type");
            owned_refs[owned_count] = type_obj;
            owned_count += 1;

            result[i] = .{
                .name = name,
                .name_obj = name_obj.borrow(),
                .proto_field = proto_field,
                .proto_type = proto_type,
                .type_obj = type_obj.borrow(),
            };
        }

        return .{ .items = result, .owned_refs = owned_refs };
    }

    /// Release all Python references and free memory.
    pub fn deinit(self: *List, allocator: Allocator) void {
        for (self.owned_refs) |ref| ref.deinit();
        allocator.free(self.owned_refs);
        allocator.free(self.items);
        self.* = undefined;
    }

    pub fn len(self: List) usize {
        return self.items.len;
    }
};

/// Check if the field type is int.
pub fn isInt(self: FieldInfo) bool {
    return self.checkBuiltinType("int");
}

/// Check if the field type is float.
pub fn isFloat(self: FieldInfo) bool {
    return self.checkBuiltinType("float");
}

/// Check if the field type is bool.
pub fn isBool(self: FieldInfo) bool {
    return self.checkBuiltinType("bool");
}

/// Check if the field type is str.
pub fn isStr(self: FieldInfo) bool {
    return self.checkBuiltinType("str");
}

/// Check if the field type is bytes.
pub fn isBytes(self: FieldInfo) bool {
    return self.checkBuiltinType("bytes");
}

/// Check if the field type is a list (typing.List or list).
pub fn isList(self: FieldInfo) !bool {
    const list_type = getListType();
    defer list_type.deinit();
    const origin = self.type_obj.getAttrOrNull("__origin__") catch return false;
    if (origin) |orig| {
        defer orig.deinit();
        return orig.ptr == list_type.ptr;
    }
    return self.type_obj.ptr == list_type.ptr;
}

/// Get the element type for a List[T] type annotation.
pub fn getListElementType(self: FieldInfo) !?py.OwnedObject {
    const args = self.type_obj.getAttrOrNull("__args__") catch return null;
    if (args) |args_tuple| {
        defer args_tuple.deinit();
        const tuple: py.Tuple = try .fromObject(args_tuple.borrow());
        if (try tuple.len() > 0) {
            return (try tuple.get(0)).incref();
        }
    }
    return null;
}

/// Check if this is an Optional[T] type (Union with None).
/// Returns the inner type T if so, otherwise null.
pub fn getOptionalInnerType(self: FieldInfo) !?py.OwnedObject {
    return py.unwrapOptional(self.type_obj);
}

/// Check if this field type is a packed scalar (int, float, or bool).
pub fn isPackedScalar(self: FieldInfo) bool {
    return self.isInt() or self.isFloat() or self.isBool();
}

/// Create a copy of this FieldInfo with a different type_obj.
/// Useful for unwrapping Optional[T] or getting list element type.
pub fn withType(self: FieldInfo, new_type: Object) FieldInfo {
    return .{
        .name = self.name,
        .name_obj = self.name_obj,
        .proto_field = self.proto_field,
        .proto_type = self.proto_type,
        .type_obj = new_type,
    };
}

/// Get the wire.Scalar for this field, with a default for unspecified proto_type.
pub fn scalarType(self: FieldInfo, default: wire.Scalar) wire.Scalar {
    return wire.Scalar.fromProtoType(self.proto_type) orelse default;
}

/// Decode a varint wire value to a Python object.
pub fn decodeVarint(self: FieldInfo, value: u64) DecodeError!py.OwnedObject {
    if (self.isBool()) return .from(value != 0);

    const scalar = self.scalarType(.i64);
    return switch (scalar) {
        .sint32 => .from(wire.zigzagDecode(u32, @truncate(value))),
        .sint64 => .from(wire.zigzagDecode(u64, value)),
        .u32, .u64 => .from(value),
        else => .from(@as(i64, @bitCast(value))),
    };
}

/// Decode a fixed-width wire value (32 or 64 bit) to a Python object.
pub fn decodeFixed(self: FieldInfo, comptime T: type, value: T) DecodeError!py.OwnedObject {
    assert(T == u32 or T == u64);

    if (self.isFloat()) {
        const F = if (T == u32) f32 else f64;
        return .from(@as(F, @bitCast(value)));
    }

    const default: wire.Scalar = if (T == u32) .fixed32 else .fixed64;
    const scalar = self.scalarType(default);

    const is_signed = (T == u32 and scalar == .sfixed32) or (T == u64 and scalar == .sfixed64);
    if (is_signed) {
        const S = if (T == u32) i32 else i64;
        return .from(@as(S, @bitCast(value)));
    }

    return .from(value);
}

fn checkBuiltinType(self: FieldInfo, comptime type_name: [:0]const u8) bool {
    const builtins_mod = py.builtins();
    const builtin_type = builtins_mod.getAttrOrNull(type_name) catch {
        return false;
    } orelse {
        return false;
    };
    defer builtin_type.deinit();
    return self.type_obj.ptr == builtin_type.ptr;
}

fn getListType() py.OwnedObject {
    const builtins_mod = py.builtins();
    const list_type = builtins_mod.getAttr("list") catch unreachable;
    return list_type;
}

fn getFromMapping(mapping: Object, key: [:0]const u8) !?py.OwnedObject {
    const get_method = try mapping.getAttr("get");
    defer get_method.deinit();
    const result = try get_method.call(.{key});
    if (result.isNone()) {
        result.deinit();
        return null;
    }
    return result;
}
