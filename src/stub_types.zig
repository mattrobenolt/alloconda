//! Zig to Python type annotation mapping for stub generation.

const std = @import("std");
const fmt = std.fmt;

const types = @import("types.zig");

/// Return a Python type annotation for a Zig type as a comptime string.
///
/// Types that alloconda cannot convert in a given direction still produce a
/// valid annotation (`Any`) so stub generation never fails on unsupported
/// shapes. Error unions are unwrapped to their payload type.
pub inline fn annotation(comptime T: type) []const u8 {
    @setEvalBranchQuota(200000);
    if (comptime T == void or T == noreturn) return "None";
    if (comptime T == bool) return "bool";

    // Wrapper types must be matched before their underlying struct shape.
    if (comptime T == types.Object) return "Any";
    if (comptime T == types.Bytes) return "bytes";
    if (comptime T == types.BytesView) return "bytes | bytearray | memoryview";
    if (comptime T == types.Buffer) return "bytes | bytearray | memoryview";
    if (comptime T == types.StrOrBytes) return "str | bytes | bytearray | memoryview";
    if (comptime T == types.ByteArray) return "bytearray";
    if (comptime T == types.Long) return "int";
    if (comptime T == types.List) return "list[Any]";
    if (comptime T == types.Dict) return "dict[Any, Any]";
    if (comptime T == types.Tuple) return "tuple[Any, ...]";
    if (comptime T == types.Set) return "set[Any]";
    if (comptime T == types.FrozenSet) return "frozenset[Any]";
    if (comptime T == types.Sequence) return "list[Any]";
    if (comptime T == types.Iterator) return "Any";
    if (comptime T == types.DictIter) return "dict[Any, Any]";
    if (comptime T == types.IoReader or T == types.IoWriter) return "Any";
    if (comptime T == types.IoBufferedReader or T == types.IoUnbufferedReader) return "Any";
    if (comptime T == types.IoBufferedWriter or T == types.IoUnbufferedWriter) return "Any";

    return switch (@typeInfo(T)) {
        .optional => |opt| fmt.comptimePrint("{s} | None", .{annotation(opt.child)}),
        .error_union => |eu| annotation(eu.payload),
        .bool => "bool",
        .int => "int",
        .float => "float",
        .comptime_int => "int",
        .comptime_float => "float",
        .null => "None",
        .pointer => |ptr| blk: {
            if (ptr.size == .slice) {
                if (ptr.child == u8) break :blk "str";
                break :blk fmt.comptimePrint("list[{s}]", .{annotation(ptr.child)});
            }
            if (ptr.size == .one) {
                switch (@typeInfo(ptr.child)) {
                    .array => |arr| if (arr.child == u8) break :blk "str",
                    else => {},
                }
            }
            break :blk "Any";
        },
        .array => |arr| fmt.comptimePrint("list[{s}]", .{annotation(arr.child)}),
        .@"struct" => |st| blk: {
            if (st.is_tuple) {
                break :blk tupleAnnotation(T);
            }
            // Named structs convert to and from Python dicts.
            break :blk "dict[str, Any]";
        },
        else => "Any",
    };
}

inline fn tupleAnnotation(comptime T: type) []const u8 {
    comptime {
        const st = @typeInfo(T).@"struct";
        var out: []const u8 = "tuple[";
        var first = true;
        for (st.field_names, st.field_types, st.field_attrs) |_, FT, attrs| {
            if (!attrs.@"comptime") {
                if (first) {
                    out = fmt.comptimePrint("{s}{s}", .{ out, annotation(FT) });
                    first = false;
                } else {
                    out = fmt.comptimePrint("{s}, {s}", .{ out, annotation(FT) });
                }
            }
        }
        if (first) {
            return "tuple[()]";
        }
        return fmt.comptimePrint("{s}]", .{out});
    }
}

test "annotation maps scalar and wrapper types" {
    const t = std.testing;
    try t.expectEqualStrings("None", annotation(void));
    try t.expectEqualStrings("bool", annotation(bool));
    try t.expectEqualStrings("int", annotation(i64));
    try t.expectEqualStrings("int", annotation(u32));
    try t.expectEqualStrings("float", annotation(f64));
    try t.expectEqualStrings("str", annotation([]const u8));
    try t.expectEqualStrings("bytes", annotation(types.Bytes));
    try t.expectEqualStrings("bytearray", annotation(types.ByteArray));
    try t.expectEqualStrings("Any", annotation(types.Object));
    try t.expectEqualStrings("Any", annotation(types.IoBufferedReader));
    try t.expectEqualStrings("Any", annotation(types.IoUnbufferedWriter));
    try t.expectEqualStrings("list[int]", annotation([]const i64));
    try t.expectEqualStrings("int | None", annotation(?i64));
    const ErrUnion = error{Unexpected}!i64;
    try t.expectEqualStrings("int", annotation(ErrUnion));
    try t.expectEqualStrings("str | None", annotation(?[]const u8));
    try t.expectEqualStrings("str", annotation(*const [5:0]u8));
}

test "annotation maps composite types" {
    const t = std.testing;
    try t.expectEqualStrings("list[Any]", annotation(types.List));
    try t.expectEqualStrings("dict[Any, Any]", annotation(types.Dict));
    try t.expectEqualStrings("tuple[Any, ...]", annotation(types.Tuple));
    try t.expectEqualStrings(
        "bytes | bytearray | memoryview",
        annotation(types.Buffer),
    );
    try t.expectEqualStrings(
        "str | bytes | bytearray | memoryview",
        annotation(types.StrOrBytes),
    );
    const Pair = struct { i64, []const u8 };
    try t.expectEqualStrings("tuple[int, str]", annotation(Pair));
    const Record = struct { count: i64 };
    try t.expectEqualStrings("dict[str, Any]", annotation(Record));
    try t.expectEqualStrings("list[list[int]]", annotation([2][2]i64));
}
