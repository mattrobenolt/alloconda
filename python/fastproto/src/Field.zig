const std = @import("std");
const fmt = std.fmt;
const mem = std.mem;

const py = @import("alloconda");
const fastproto = @import("fastproto");
const wire = fastproto.wire;

const wrap = @import("errors.zig").wrap;
const Reader = @import("Reader.zig");

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
pub const Field = py.Class("Field", "Represents a single field from a protobuf message.", .{
    .expect = py.method(
        fieldExpect,
        .{ .doc = "Assert the wire type and return this field.", .args = &.{"wire_type"} },
    ),
    .as_scalar = py.method(
        fieldAsScalar,
        .{ .doc = "Read this field as the requested scalar type.", .args = &.{"scalar"} },
    ),
    .bytes = py.method(fieldBytes, .{ .doc = "Read as raw bytes." }),
    .string = py.method(fieldString, .{ .doc = "Read as UTF-8 string." }),
    .message = py.method(fieldMessage, .{ .doc = "Read as embedded message, returning a new Reader." }),
    .skip = py.method(fieldSkip, .{ .doc = "Skip this length-delimited field." }),
    .repeated = py.method(
        fieldRepeated,
        .{ .doc = "Read packed repeated values for this field.", .args = &.{"scalar"} },
    ),
    .__del__ = py.method(deinit, .{ .doc = "Release held field resources." }),
}).withPayload(State);

const State = struct {
    field: fastproto.Field,
    owner: ?py.OwnedObject = null,

    fn require(self: *const State, expected: wire.WireType) !void {
        const actual = fieldWireType(self.field);
        if (actual == expected) return;
        var buf: [96]u8 = undefined;
        const msg = mem.printSentinel(
            &buf,
            "wire type mismatch: expected {f}, got {f}",
            .{ expected, actual },
            0,
        ) catch "wire type mismatch";
        return py.raise(.ValueError, msg);
    }

    fn deinit(self: *State) void {
        if (self.owner) |obj| {
            obj.deinit();
            self.owner = null;
        }
        self.* = undefined;
    }
};

pub fn init(field: fastproto.Field, owner: py.Object) !py.OwnedObject {
    var obj = try Field.new();
    errdefer obj.deinit();
    const state = try Field.payloadFrom(obj.borrow());
    state.* = .{ .field = field, .owner = owner.incref() };

    const number = field.fieldNumber();
    const wire_type = fieldWireType(field);
    try obj.setAttr("number", number);
    try obj.setAttr("wire_type", @backingInt(wire_type));
    return obj;
}

fn fieldWireType(field: fastproto.Field) wire.WireType {
    return switch (field) {
        .varint => .varint,
        .fixed64 => .fixed64,
        .len => .len,
        .fixed32 => .fixed32,
    };
}

fn parseWireType(value: i64) !wire.WireType {
    return std.enums.fromInt(wire.WireType, @as(u3, @intCast(value))) orelse error.InvalidEnumTag;
}

fn parseScalar(value: i64) !wire.Scalar {
    return std.enums.fromInt(wire.Scalar, value) orelse error.InvalidEnumTag;
}

fn fieldExpect(self: py.Object, wire_type_raw: i64) !py.OwnedObject {
    const state = try Field.payloadFrom(self);
    const expected = parseWireType(wire_type_raw) catch {
        return py.raise(.ValueError, "invalid wire type");
    };
    try state.require(expected);
    return self.incref();
}

fn fieldAsScalar(self: py.Object, scalar_raw: i64) !py.OwnedObject {
    const state = try Field.payloadFrom(self);
    const scalar = parseScalar(scalar_raw) catch {
        return py.raise(.ValueError, "invalid scalar type");
    };
    return switch (scalar) {
        inline .i32, .i64, .u32, .u64, .sint32, .sint64, .bool => |s| blk: {
            try state.require(.varint);
            const value = switch (state.field) {
                .varint => |f| s.fromVarint(f.value),
                else => unreachable,
            };
            break :blk .from(value);
        },
        inline .fixed32, .sfixed32, .float => |s| blk: {
            try state.require(.fixed32);
            const value = switch (state.field) {
                .fixed32 => |f| s.fromFixedBits(f.value),
                else => unreachable,
            };
            break :blk .from(value);
        },
        inline .fixed64, .sfixed64, .double => |s| blk: {
            try state.require(.fixed64);
            const value = switch (state.field) {
                .fixed64 => |f| s.fromFixedBits(f.value),
                else => unreachable,
            };
            break :blk .from(value);
        },
    };
}

fn fieldLen(state: *const State) !fastproto.reader.Field.Len {
    try state.require(.len);
    return switch (state.field) {
        .len => |len| len,
        else => unreachable,
    };
}

fn fieldString(self: py.Object) !py.OwnedObject {
    const state = try Field.payloadFrom(self);
    const len_field = try fieldLen(state);
    const data = try wrap(len_field.bytesAlloc(py.allocator));
    defer py.allocator.free(data);
    return .from(data);
}

fn fieldBytes(self: py.Object) !py.OwnedBytes {
    const state = try Field.payloadFrom(self);
    const len_field = try fieldLen(state);
    const data = try wrap(len_field.bytesAlloc(py.allocator));
    defer py.allocator.free(data);
    return .fromSlice(data);
}

fn fieldMessage(self: py.Object) !py.OwnedObject {
    const state = try Field.payloadFrom(self);
    const len_field = try fieldLen(state);
    const owner = state.owner orelse return py.raise(.RuntimeError, "field missing owner");
    const nested = len_field.message();
    return Reader.newFromReader(nested, owner.borrow());
}

fn fieldSkip(self: py.Object) !void {
    const state = try Field.payloadFrom(self);
    const len_field = try fieldLen(state);
    try wrap(len_field.skip());
}

fn fieldRepeated(self: py.Object, scalar_raw: i64) !py.OwnedList {
    const state = try Field.payloadFrom(self);
    const scalar = parseScalar(scalar_raw) catch {
        return py.raise(.ValueError, "invalid scalar type");
    };
    const len_field = try fieldLen(state);
    const data = try wrap(len_field.bytesAlloc(py.allocator));
    defer py.allocator.free(data);
    return switch (scalar) {
        inline else => |s| decodePackedSlice(data, s),
    };
}

fn decodePackedSlice(slice: []const u8, comptime scalar: wire.Scalar) !py.OwnedList {
    switch (comptime scalar.wireType()) {
        .varint => {
            var list: py.OwnedList = try .init(0);
            errdefer list.deinit();
            var offset: usize = 0;
            while (offset < slice.len) {
                const value, const bytes_read = try wrap(wire.decodeVarint(u64, slice[offset..]));
                offset += bytes_read;
                const out = scalar.fromVarint(value);
                try list.append(out);
            }
            return list;
        },
        .fixed32, .fixed64 => {
            const length_error = comptime switch (scalar) {
                .fixed32 => "packed fixed32 data length not a multiple of 4",
                .sfixed32 => "packed sfixed32 data length not a multiple of 4",
                .float => "packed float data length not a multiple of 4",
                .fixed64 => "packed fixed64 data length not a multiple of 8",
                .sfixed64 => "packed sfixed64 data length not a multiple of 8",
                .double => "packed double data length not a multiple of 8",
                else => @compileError(fmt.comptimePrint(
                    "decodePackedSlice expects a fixed scalar, got: {any}",
                    .{scalar},
                )),
            };
            const chunk: usize = comptime scalar.size();
            if (slice.len % chunk != 0) return py.raise(.ValueError, length_error);

            const count = slice.len / chunk;
            var list: py.OwnedList = try .init(count);
            errdefer list.deinit();
            var i: usize = 0;
            while (i < count) : (i += 1) {
                const start = i * chunk;
                const raw = slice[start .. start + chunk];
                const raw_ptr: *const [chunk]u8 = @ptrCast(raw.ptr);
                const value = scalar.readInt(raw_ptr);
                try list.set(i, value);
            }
            return list;
        },
        else => @compileError("decodePackedSlice expects a packed scalar"),
    }
}

fn deinit(self: py.Object) void {
    const state = Field.payloadFrom(self) catch return;
    state.deinit();
}
