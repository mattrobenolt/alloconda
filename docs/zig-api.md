# Writing modules

Alloconda exposes a small, Zig-first API for defining Python modules.

The generated API reference is published alongside this book at
[zig-docs/index.html](zig-docs/index.html).

To generate it locally:

```bash
zig build docs -Dpython-include=/path/to/python/include -p docs
```

## Module definition

Export a single module definition named `MODULE`:

```zig
const py = @import("alloconda");

pub const MODULE = py.module("Example module", .{
    .hello = py.function(hello, .{}),
});

fn hello(name: []const u8) []const u8 {
    return name;
}
```

The module name comes from `addPythonLibrary(.name=...)`.

## Module attributes

Attach constants to the module with `withAttrs`:

```zig
const VERSION: []const u8 = "0.1.0";
const DEFAULT_SIZE: i64 = 256;

pub const MODULE = py.module("Example module", .{
    .hello = py.function(hello, .{}),
}).withAttrs(.{
    .VERSION = VERSION,
    .DEFAULT_SIZE = DEFAULT_SIZE,
});
```

## Method options

`py.function`/`py.method`/`py.classmethod`/`py.staticmethod` always take an
explicit options struct. You can attach docstrings and argument names:

```zig
.hello = py.function(hello, .{
    .doc = "Echo back the provided name.",
    .args = &.{ "name" },
}),
```

If a method is defined on a class and needs `self`, use `py.method` and include
`self: py.Object` as the first parameter. For class methods, use `py.classmethod`
and accept `cls: py.Object`. For static methods, use `py.staticmethod` and omit
`self`/`cls`.

## Classes

Define classes with `py.Class` and attach them via `.withTypes`:

```zig
const Greeter = py.Class("Greeter", "A tiny class", .{
    .hello = py.method(hello, .{}),
});

pub const MODULE = py.module("Example module", .{})
    .withTypes(.{ .Greeter = Greeter });

fn hello(_: py.Object, name: []const u8) []const u8 {
    return name;
}
```

To allow Python subclassing, use `py.BaseClass` instead of `py.Class`.

Attach inline payload storage with `.withPayload`, then access it with
the typed class wrapper:

```zig
const BoxState = struct {
    value: i64,
};

const Box = py.Class("Box", "Payload-backed class", .{
    .__init__ = py.method(box_init, .{ .args = &.{"value"} }),
    .get = py.method(box_get, .{}),
}).withPayload(BoxState);

fn box_init(self: py.Object, value: i64) !void {
    var state = try Box.payloadFrom(self);
    state.value = value;
}

fn box_get(self: py.Object) !i64 {
    const state = try Box.payloadFrom(self);
    return state.value;
}
```

To create an instance from Zig, use `Class.new()`:

```zig
const obj = try Box.new();
const state = try Box.payloadFrom(obj);
state.value = 42;
```

## Custom exceptions

Declare custom exceptions with `py.exception(name, doc, base)` and attach them
with `.withExceptions`:

```zig
const ParseError = py.exception("ParseError", "Invalid input payload.", .ValueError);

pub const MODULE = py.module("Example module", .{
    .parse = py.function(parse, .{}),
}).withExceptions(.{
    .ParseError = ParseError,
});

fn parse() py.PyError!void {
    return ParseError.raise("unexpected token");
}
```

Registration creates the exception type under the fully qualified name
`<module>.<Name>` with the docstring and exposes it on the module. Use
`ParseError.new(.{msg})` to construct an instance, `ParseError.raiseObject(obj)`
to raise an instance with attributes, and `ParseError.typeObject()` for an
owned reference to the registered type. Calling these before registration
raises a safe `RuntimeError`.

## Releasing the GIL and checking signals

Use `py.Gil.release()` to let other Python threads run during blocking or
CPU-heavy native work, and `py.checkSignals()` to deliver pending signals.
Release the GIL in chunks and check signals between them so long-running work
stays responsive:

```zig
fn compute(iterations: usize, chunk_size: usize) py.PyError!u64 {
    var total: u64 = 0;
    var remaining: usize = iterations;
    while (remaining > 0) {
        const chunk = @min(chunk_size, remaining);
        var release = py.Gil.release();
        defer release.deinit(); // no-op if restore() already reacquired the GIL

        var i: usize = 0;
        while (i < chunk) : (i += 1) {
            total += nativeWorkStep();
            // Only pure Zig here: do not touch Python objects with the GIL released.
        }

        release.restore();
        try py.checkSignals(); // deliver SIGINT between chunks
        remaining -= chunk;
    }
    return total;
}
```

`release.restore()` explicitly reacquires the GIL and consumes the guard's
saved thread state. A later `deinit()` (including one scheduled with `defer`)
is a no-op, so calling `restore()` inside a deferred guard's scope is safe.
Never touch Python objects or borrow Python slices while the GIL is released.

## Wrapper types

Prefer the alloconda wrapper types (`py.Object`, `py.List`, `py.Dict`, `py.Tuple`,
`py.Bytes`, `py.BytesView`) instead of raw CPython calls. Use `py.ffi.c` only when
the wrappers do not expose what you need. For bytes-like inputs, `py.Bytes.fromObjectOwned`
accepts bytes or buffer-capable objects, copying when needed to return owned bytes.
Use `py.BytesView` for zero-copy access to bytes or buffer-backed inputs.

## IO Adapters

Use `py.IoReader` and `py.IoWriter` to wrap Python binary streams (`readinto`/`write`)
with the Zig 0.17 `std.Io.Reader`/`std.Io.Writer` interfaces. For direct reads into
your buffers, initialize with `initUnbuffered`:

```zig
var reader: py.IoReader = try .initUnbufffered(stream);
defer reader.deinit();

var buf: [1024]u8 = undefined;
const data = try reader.readAll(&buf);
const bytes: py.Bytes = try .fromSlice(data);
```

For larger reads, allocate and free through the helper:

```zig
const result = try reader.readAllAlloc(py.allocator, size);
defer result.deinit(py.allocator);
const bytes: py.Bytes = try .fromSlice(result.slice());
```

To read until EOF:

```zig
var list: std.ArrayList(u8) = .empty;
defer list.deinit(py.allocator);
try reader.appendRemainingUnlimited(py.allocator, &list);
const bytes: py.Bytes = try .fromSlice(list.items);
```

For writing, call `writeAll` and flush:

```zig
var out_buf: [1024]u8 = undefined;
var writer: py.IoWriter = try .init(stream, &out_buf);
defer writer.deinit();
try writer.writeAll(payload);
try writer.flush();
```
