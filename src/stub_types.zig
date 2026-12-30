//! Zig to Python type annotation mapping for stub generation.

const std = @import("std");
const fmt = std.fmt;
const mem = std.mem;

const types = @import("types.zig");

/// Validate an explicit `MethodOptions.returns` annotation and return it
/// unchanged.
///
/// Explicit annotations are emitted verbatim in generated stubs, so reject an
/// empty or multi-line value at compile time.
pub inline fn explicitReturnAnnotation(comptime text: []const u8) []const u8 {
    comptime {
        if (mem.trim(u8, text, " \t").len == 0) {
            @compileError("returns annotation must not be empty");
        }
        for (text) |ch| {
            if (ch == '\n' or ch == '\r') {
                @compileError("returns annotation must be a single-line Python type expression");
            }
        }
        return text;
    }
}

/// Return a Python type annotation for a Zig type as a comptime string.
///
/// Types that alloconda cannot convert in a given direction still produce a
/// valid annotation (`Any`) so stub generation never fails on unsupported
/// shapes. Error unions are unwrapped to their payload type. Byte slices
/// default to `str`; `annotationWithBytes` selects the opt-in `bytes` mapping.
pub inline fn annotation(comptime T: type) []const u8 {
    return annotationImpl(T, false, false);
}

/// Return a Python type annotation for a Zig type, with byte-slice mappings
/// selecting `bytes` when `bytes` is true and `str` otherwise.
pub inline fn annotationWithBytes(comptime T: type, comptime bytes: bool) []const u8 {
    return annotationImpl(T, false, bytes);
}

/// Return a Python type annotation for a Zig type accepted from Python.
///
/// Unlike return annotations, sequence-shaped parameters (`[N]T` fixed arrays
/// and non-byte slices) accept any Python iterable because argument conversion
/// materializes them through `PySequence_Fast`/`fromPyAlloc`.
pub inline fn paramAnnotation(comptime T: type) []const u8 {
    return annotationImpl(T, true, false);
}

/// Return a Python type annotation for a Zig type accepted from Python, with
/// byte-slice mappings selecting `bytes` when `bytes` is true and `str`
/// otherwise.
pub inline fn paramAnnotationWithBytes(comptime T: type, comptime bytes: bool) []const u8 {
    return annotationImpl(T, true, bytes);
}

fn annotationImpl(comptime T: type, comptime is_param: bool, comptime bytes: bool) []const u8 {
    @setEvalBranchQuota(200000);
    if (comptime T == void or T == noreturn) return "None";
    if (comptime T == bool) return "bool";
    if (comptime types.isMaybeType(T)) {
        const Inner = types.MaybePayload(T);
        if (comptime types.isOptionalType(Inner) or types.isMaybeType(Inner)) {
            return annotationImpl(Inner, is_param, bytes);
        }
        return fmt.comptimePrint("{s} | None", .{
            comptime annotationImpl(Inner, is_param, bytes),
        });
    }

    // Wrapper types must be matched before their underlying struct shape.
    if (comptime T == types.Object or T == types.OwnedObject) return "Any";
    if (comptime T == types.Bytes or T == types.OwnedBytes) return "bytes";
    if (comptime T == types.BytesView) return "bytes | bytearray | memoryview";
    if (comptime T == types.Buffer) return "bytes | bytearray | memoryview";
    if (comptime T == types.StrOrBytes) return "str | bytes | bytearray | memoryview";
    if (comptime T == types.ByteArray or T == types.OwnedByteArray) return "bytearray";
    if (comptime T == types.Long) return "int";
    if (comptime T == types.List or T == types.OwnedList) return "list[Any]";
    if (comptime T == types.Dict or T == types.OwnedDict) return "dict[Any, Any]";
    if (comptime T == types.Tuple or T == types.OwnedTuple) return "tuple[Any, ...]";
    if (comptime T == types.Set or T == types.OwnedSet) return "set[Any]";
    if (comptime T == types.FrozenSet or T == types.OwnedFrozenSet) return "frozenset[Any]";
    if (comptime T == types.Sequence) return if (is_param) "Iterable[Any]" else "list[Any]";
    if (comptime T == types.Iterator) return "Any";
    if (comptime T == types.AsyncGenerator or T == types.OwnedAsyncGenerator) return "Any";
    if (comptime T == types.DictIter) return "dict[Any, Any]";
    if (comptime T == types.IoReader or T == types.IoWriter) return "Any";
    if (comptime T == types.IoBufferedReader or T == types.IoUnbufferedReader) return "Any";
    if (comptime T == types.IoBufferedWriter or T == types.IoUnbufferedWriter) return "Any";

    return switch (@typeInfo(T)) {
        .optional => |opt| fmt.comptimePrint("{s} | None", .{comptime annotationImpl(opt.child, is_param, bytes)}),
        .error_union => |eu| annotationImpl(eu.payload, is_param, bytes),
        .bool => "bool",
        .int => "int",
        .float => "float",
        .comptime_int => "int",
        .comptime_float => "float",
        .@"enum" => "str",
        .null => "None",
        .pointer => |ptr| blk: {
            if (ptr.size == .slice) {
                if (ptr.child == u8) break :blk if (bytes) "bytes" else "str";
                const inner = comptime annotationImpl(ptr.child, is_param, bytes);
                break :blk if (is_param)
                    fmt.comptimePrint("Iterable[{s}]", .{inner})
                else
                    fmt.comptimePrint("list[{s}]", .{inner});
            }
            if (ptr.size == .one) {
                switch (@typeInfo(ptr.child)) {
                    .array => |arr| if (arr.child == u8) break :blk if (bytes) "bytes" else "str",
                    else => {},
                }
            }
            break :blk "Any";
        },
        .array => |arr| blk: {
            const inner = comptime annotationImpl(arr.child, is_param, bytes);
            break :blk if (is_param)
                fmt.comptimePrint("Iterable[{s}]", .{inner})
            else
                fmt.comptimePrint("list[{s}]", .{inner});
        },
        .@"struct" => |st| blk: {
            if (st.is_tuple) {
                break :blk tupleAnnotation(T, is_param, bytes);
            }
            // Named structs convert to and from Python dicts.
            break :blk "dict[str, Any]";
        },
        else => "Any",
    };
}

inline fn tupleAnnotation(comptime T: type, comptime is_param: bool, comptime bytes: bool) []const u8 {
    comptime {
        const st = @typeInfo(T).@"struct";
        var out: []const u8 = "tuple[";
        var first = true;
        for (st.field_names, st.field_types, st.field_attrs) |_, FT, attrs| {
            if (!attrs.@"comptime") {
                const item = annotationImpl(FT, is_param, bytes);
                if (first) {
                    out = fmt.comptimePrint("{s}{s}", .{ out, item });
                    first = false;
                } else {
                    out = fmt.comptimePrint("{s}, {s}", .{ out, item });
                }
            }
        }
        if (first) {
            return "tuple[()]";
        }
        return fmt.comptimePrint("{s}]", .{out});
    }
}

/// Format a comptime Zig value as a Python literal for stub defaults.
///
/// Supports Python-compatible scalar defaults, optional values, strings,
/// arrays, tuples, and named structs. Unsupported types are rejected at
/// compile time so stub metadata cannot silently drift from runtime behavior.
pub inline fn formatDefaultValue(comptime T: type, comptime value: T) []const u8 {
    return formatDefaultValueWithBytes(T, value, false);
}

/// Format a default value with byte slices rendered as `b"..."` when `bytes`
/// is true (matching the opt-in bytes mapping) and as `"..."` otherwise.
pub inline fn formatDefaultValueWithBytes(
    comptime T: type,
    comptime value: T,
    comptime bytes: bool,
) []const u8 {
    comptime {
        @setEvalBranchQuota(200000);
        if (T == bool) return if (value) "True" else "False";
        if (T == []const u8 or T == [:0]const u8) {
            return if (bytes) formatPythonBytes(value) else formatPythonString(value);
        }
        if (types.isMaybeType(T)) {
            return switch (value) {
                .unset, .none => "None",
                .value => |inner| formatDefaultValueWithBytes(
                    types.MaybePayload(T),
                    inner,
                    bytes,
                ),
            };
        }
        if (@typeInfo(T) == .optional) {
            const Inner = @typeInfo(T).optional.child;
            if (value) |inner| return formatDefaultValueWithBytes(Inner, inner, bytes);
            return "None";
        }
        return switch (@typeInfo(T)) {
            .int, .comptime_int => fmt.comptimePrint("{d}", .{value}),
            .float, .comptime_float => formatFloat(@floatCast(value)),
            .@"enum" => formatPythonString(@tagName(value)),
            .array => |arr| blk: {
                var out: []const u8 = "[";
                for (0..arr.len) |i| {
                    if (i > 0) out = fmt.comptimePrint("{s}, ", .{out});
                    out = fmt.comptimePrint("{s}{s}", .{
                        out,
                        formatDefaultValueWithBytes(arr.child, value[i], bytes),
                    });
                }
                break :blk fmt.comptimePrint("{s}]", .{out});
            },
            .pointer => |ptr| blk: {
                if (ptr.size == .slice and ptr.child == u8) {
                    break :blk if (bytes) formatPythonBytes(value) else formatPythonString(value);
                }
                if (ptr.size == .one and @typeInfo(ptr.child) == .array and
                    @typeInfo(ptr.child).array.child == u8)
                {
                    const data: []const u8 = value[0..value.len];
                    break :blk if (bytes) formatPythonBytes(data) else formatPythonString(data);
                }
                @compileError(fmt.comptimePrint(
                    "unsupported default value type for Python stub: {s}",
                    .{@typeName(T)},
                ));
            },
            .@"struct" => |st| blk: {
                if (st.is_tuple) {
                    // Anonymous tuple literals mark every field comptime;
                    // include them all, while typed tuple structs keep
                    // skipping explicitly declared comptime fields.
                    const all_comptime = blk2: {
                        var all = st.field_names.len > 0;
                        for (st.field_attrs) |attrs| {
                            if (!attrs.@"comptime") {
                                all = false;
                                break;
                            }
                        }
                        break :blk2 all;
                    };
                    var out: []const u8 = "(";
                    var count: usize = 0;
                    for (st.field_names, 0..) |field_name, i| {
                        if (all_comptime or !st.field_attrs[i].@"comptime") {
                            if (count > 0) out = fmt.comptimePrint("{s}, ", .{out});
                            out = fmt.comptimePrint("{s}{s}", .{
                                out,
                                formatDefaultValueWithBytes(st.field_types[i], @field(value, field_name), bytes),
                            });
                            count += 1;
                        }
                    }
                    if (count == 1) break :blk fmt.comptimePrint("{s},)", .{out});
                    break :blk fmt.comptimePrint("{s})", .{out});
                }
                var out: []const u8 = "{";
                var count: usize = 0;
                for (st.field_names, 0..) |field_name, i| {
                    if (!st.field_attrs[i].@"comptime") {
                        if (count > 0) out = fmt.comptimePrint("{s}, ", .{out});
                        out = fmt.comptimePrint("{s}{s}: {s}", .{
                            out,
                            formatPythonString(field_name[0..field_name.len]),
                            formatDefaultValueWithBytes(st.field_types[i], @field(value, field_name), bytes),
                        });
                        count += 1;
                    }
                }
                break :blk fmt.comptimePrint("{s}}}", .{out});
            },
            .null => "None",
            else => @compileError(fmt.comptimePrint(
                "unsupported default value type for Python stub: {s}",
                .{@typeName(T)},
            )),
        };
    }
}

/// Format a float as a Python float literal.
pub inline fn formatFloat(comptime value: f64) []const u8 {
    if (std.math.isNan(value)) return "float('nan')";
    if (std.math.isInf(value)) {
        return if (value > 0) "float('inf')" else "float('-inf')";
    }
    const raw = fmt.comptimePrint("{d}", .{value});
    if (mem.findScalar(u8, raw, '.') == null and
        mem.findScalar(u8, raw, 'e') == null and
        mem.findScalar(u8, raw, 'E') == null)
    {
        return fmt.comptimePrint("{s}.0", .{raw});
    }
    return raw;
}

/// Format bytes as a double-quoted Python bytes literal.
pub inline fn formatPythonBytes(comptime data: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100000);
        var out: []const u8 = "b\"";
        for (data) |ch| {
            out = switch (ch) {
                '\\' => fmt.comptimePrint("{s}\\\\", .{out}),
                '"' => fmt.comptimePrint("{s}\\\"", .{out}),
                '\n' => fmt.comptimePrint("{s}\\n", .{out}),
                '\r' => fmt.comptimePrint("{s}\\r", .{out}),
                '\t' => fmt.comptimePrint("{s}\\t", .{out}),
                else => if (ch < 0x20 or ch >= 0x7f)
                    fmt.comptimePrint("{s}\\x{X:0>2}", .{ out, ch })
                else
                    fmt.comptimePrint("{s}{c}", .{ out, ch }),
            };
        }
        return fmt.comptimePrint("{s}\"", .{out});
    }
}

/// Format a string as a double-quoted Python string literal.
pub inline fn formatPythonString(comptime text: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100000);
        var out: []const u8 = "\"";
        for (text) |ch| {
            out = switch (ch) {
                '\\' => fmt.comptimePrint("{s}\\\\", .{out}),
                '"' => fmt.comptimePrint("{s}\\\"", .{out}),
                '\n' => fmt.comptimePrint("{s}\\n", .{out}),
                '\r' => fmt.comptimePrint("{s}\\r", .{out}),
                '\t' => fmt.comptimePrint("{s}\\t", .{out}),
                else => if (ch < 0x20 or ch == 0x7f)
                    fmt.comptimePrint("{s}\\x{X:0>2}", .{ out, ch })
                else
                    fmt.comptimePrint("{s}{c}", .{ out, ch }),
            };
        }
        return fmt.comptimePrint("{s}\"", .{out});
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
    try t.expectEqualStrings("Any", annotation(types.OwnedObject));
    try t.expectEqualStrings("bytes", annotation(types.OwnedBytes));
    try t.expectEqualStrings("Any", annotation(types.IoBufferedReader));
    try t.expectEqualStrings("Any", annotation(types.IoUnbufferedWriter));
    try t.expectEqualStrings("list[int]", annotation([]const i64));
    try t.expectEqualStrings("int | None", annotation(?i64));
    const ErrUnion = error{Unexpected}!i64;
    try t.expectEqualStrings("int", annotation(ErrUnion));
    try t.expectEqualStrings("str | None", annotation(?[]const u8));
    try t.expectEqualStrings("str", annotation(*const [5:0]u8));
    try t.expectEqualStrings("int | None", annotation(types.Maybe(i64)));
    try t.expectEqualStrings("Any | None", annotation(types.Maybe(types.Object)));
    try t.expectEqualStrings("str | None", annotation(types.Maybe(?[]const u8)));
}

test "Maybe defaults format as None or the payload literal" {
    const t = std.testing;
    const MaybeInt = types.Maybe(i64);
    try t.expectEqualStrings("None", formatDefaultValue(MaybeInt, .unset));
    try t.expectEqualStrings("None", formatDefaultValue(MaybeInt, .none));
    try t.expectEqualStrings("7", formatDefaultValue(MaybeInt, .{ .value = 7 }));
    const MaybeStr = types.Maybe([]const u8);
    try t.expectEqualStrings("\"hi\"", formatDefaultValue(MaybeStr, .{ .value = "hi" }));
    try t.expectEqualStrings(
        "b\"hi\"",
        formatDefaultValueWithBytes(MaybeStr, .{ .value = "hi" }, true),
    );
    try t.expectEqualStrings("None", formatDefaultValueWithBytes(MaybeStr, .unset, true));
}

test "formatDefaultValue formats scalar, optional, collection, and struct defaults" {
    const t = std.testing;
    try t.expectEqualStrings("True", formatDefaultValue(bool, true));
    try t.expectEqualStrings("42", formatDefaultValue(i64, 42));
    try t.expectEqualStrings("2.0", formatDefaultValue(f64, 2.0));
    try t.expectEqualStrings("1.5", formatDefaultValue(f64, 1.5));
    try t.expectEqualStrings("None", formatDefaultValue(?i64, null));
    try t.expectEqualStrings("7", formatDefaultValue(?i64, 7));
    try t.expectEqualStrings("\"hi\"", formatDefaultValue([]const u8, "hi"));
    try t.expectEqualStrings("[1, 2]", formatDefaultValue([2]i64, .{ 1, 2 }));
    const Pair = struct { i64, []const u8 };
    try t.expectEqualStrings("(4, \"x\")", formatDefaultValue(Pair, .{ 4, "x" }));
    const Point = struct {
        x: i64,
        y: i64 = 3,
    };
    try t.expectEqualStrings(
        "{\"x\": 1, \"y\": 3}",
        formatDefaultValue(Point, .{ .x = 1 }),
    );
}

test "annotation maps composite types" {
    const t = std.testing;
    try t.expectEqualStrings("list[Any]", annotation(types.List));
    try t.expectEqualStrings("list[Any]", annotation(types.OwnedList));
    try t.expectEqualStrings("dict[Any, Any]", annotation(types.Dict));
    try t.expectEqualStrings("dict[Any, Any]", annotation(types.OwnedDict));
    try t.expectEqualStrings("tuple[Any, ...]", annotation(types.Tuple));
    try t.expectEqualStrings("tuple[Any, ...]", annotation(types.OwnedTuple));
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

test "bytes annotations and defaults switch byte slices to bytes" {
    const t = std.testing;
    try t.expectEqualStrings("bytes", annotationWithBytes([]const u8, true));
    try t.expectEqualStrings("str", annotationWithBytes([]const u8, false));
    try t.expectEqualStrings(
        "bytes | None",
        paramAnnotationWithBytes(?[:0]const u8, true),
    );
    const Pair = struct { []const u8, []const u8 };
    try t.expectEqualStrings(
        "tuple[bytes, bytes]",
        annotationWithBytes(Pair, true),
    );
    try t.expectEqualStrings(
        "Iterable[bytes]",
        paramAnnotationWithBytes([2][]const u8, true),
    );
    try t.expectEqualStrings(
        "b\"hi\\x00\\xFF\"",
        formatDefaultValueWithBytes([]const u8, "hi\x00\xff", true),
    );
    try t.expectEqualStrings(
        "\"hi\"",
        formatDefaultValueWithBytes([]const u8, "hi", false),
    );
}

test "paramAnnotation widens sequence inputs to Iterable" {
    const t = std.testing;
    try t.expectEqualStrings("Iterable[int]", paramAnnotation([4]i64));
    try t.expectEqualStrings("Iterable[Iterable[int]]", paramAnnotation([2][2]i64));
    try t.expectEqualStrings("Iterable[str]", paramAnnotation([2][]const u8));
    try t.expectEqualStrings("Iterable[Any]", paramAnnotation([2]types.Object));
    try t.expectEqualStrings("Iterable[int] | None", paramAnnotation(?[4]i64));
    try t.expectEqualStrings("int", paramAnnotation(i64));
    try t.expectEqualStrings("str", paramAnnotation([]const u8));
    const Pair = struct { i64, []const u8 };
    try t.expectEqualStrings("tuple[int, str]", paramAnnotation(Pair));
}

test "formatDefaultValue and annotation support enums and tuple literals" {
    const t = std.testing;
    const Mode = enum { fast, slow };
    try t.expectEqualStrings("str", annotation(Mode));
    try t.expectEqualStrings("str | None", annotation(?Mode));
    try t.expectEqualStrings("\"fast\"", formatDefaultValue(Mode, .fast));
    try t.expectEqualStrings("\"slow\"", formatDefaultValue(?Mode, .slow));
    try t.expectEqualStrings("None", formatDefaultValue(?Mode, null));
    try t.expectEqualStrings(
        "(1, \"x\", True)",
        formatDefaultValue(@TypeOf(.{ 1, "x", true }), .{ 1, "x", true }),
    );
    try t.expectEqualStrings(
        "(7,)",
        formatDefaultValue(@TypeOf(.{7}), .{7}),
    );
    try t.expectEqualStrings(
        "()",
        formatDefaultValue(@TypeOf(.{}), .{}),
    );
}
