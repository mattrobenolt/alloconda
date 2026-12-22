//! Python bindings for fastproto.
//!
//! Exposes the Zig protobuf implementation to Python.

const py = @import("alloconda");

const decode = @import("decode.zig");
const encode = @import("encode.zig");
const field_mod = @import("Field.zig");
const reader_mod = @import("Reader.zig");
const writer_mod = @import("Writer.zig");

// ziglint-ignore: Z006
pub const MODULE = py.module("Fast protobuf wire format encoding/decoding.", .{
    .encode = py.function(encode.encode, .{
        .doc = "Serialize a Python dataclass to protobuf wire format bytes.",
        .args = &.{"obj"},
    }),
    .decode = py.function(decode.decode, .{
        .doc = "Deserialize protobuf wire format bytes into a dataclass instance.",
        .args = &.{ "cls", "data" },
    }),
    .encode_into = py.function(encode.encodeInto, .{
        .doc = "Encode a dataclass into a Writer stream.",
        .args = &.{ "writer", "obj" },
    }),
    .decode_from = py.function(decode.decodeFrom, .{
        .doc = "Decode a dataclass from a Reader stream.",
        .args = &.{ "cls", "reader" },
    }),
}).withTypes(.{
    .Field = field_mod.Field,
    .Reader = reader_mod.Reader,
    .Writer = writer_mod.Writer,
});
