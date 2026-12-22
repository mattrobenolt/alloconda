# Patterns & tips

## Module + class pattern

Attach classes to a module via `.withTypes`:

```zig
const py = @import("alloconda");

pub const MODULE = py.module("Example module", .{})
    .withTypes(.{ .Greeter = Greeter });

const Greeter = py.Class("Greeter", "A tiny class", .{
    .hello = py.method(hello, .{}),
});

fn hello(_: py.Object, name: []const u8) []const u8 {
    return name;
}
```

## Error handling patterns

Use error unions for fallible functions and raise Python exceptions explicitly:

```zig
fn parseCount(text: []const u8) py.PyError!usize {
    return std.fmt.parseInt(usize, text, 10) catch |err| {
        return py.raiseError(err, &.{
            .{ .err = error.Overflow, .kind = .OverflowError },
        });
    };
}
```

If you need a standard exception, `py.raise` is the shortest path:

```zig
fn needPositive(value: i64) py.PyError!void {
    if (value <= 0) return py.raise(.ValueError, "expected positive value");
}
```

## Custom exceptions

Define exceptions at module scope with `py.exception` and register them in
`.withExceptions`:

```zig
const MyError = py.exception("MyError", "Raised for bad requests.", .Exception);

pub const MODULE = py.module("Example module", .{
    .check = py.function(check, .{}),
}).withExceptions(.{ .MyError = MyError });

fn check(value: i64) py.PyError!void {
    if (value < 0) return MyError.raise("negative value");
}
```

For exceptions carrying structured data, construct an instance, set attributes,
and raise it with `raiseObject`:

```zig
fn fail(code: i64) py.PyError!void {
    const err = try MyError.new(.{"request failed", code});
    defer err.deinit();
    try err.setAttr("code", code);
    return MyError.raiseObject(err);
}
```

`MyError.typeObject()` returns an owned reference to the registered exception
type when you need to inspect or pass it to the C API. Before registration,
these methods raise a `RuntimeError` rather than crashing.

## Releasing the GIL

Do blocking or CPU-heavy work with the GIL released so other Python threads
keep running:

```zig
fn blockingSleep(ms: i64) py.PyError!void {
    var release = py.Gil.release();
    defer release.deinit();
    const io = std.Io.Threaded.global_single_threaded.io();
    io.sleep(std.Io.Duration.fromMilliseconds(ms), .awake) catch {};
}
```

Do not touch Python objects, CPython APIs, or borrowed Python slices while the
GIL is released. To deliver pending signals such as `KeyboardInterrupt` after
restoring the GIL, call `py.checkSignals()`:

```zig
fn waitAndCheck(ms: i64) py.PyError!void {
    var release = py.Gil.release();
    sleepWithoutPython(ms);
    release.restore();
    try py.checkSignals();
}
```

`restore()` consumes the guard, so a deferred `deinit()` after it is a safe
no-op.

## Ownership and lifetimes

Alloconda mirrors CPython refcount rules, but the wrappers hide most of the
boilerplate. These are the common patterns:

- `py.Object.borrowed` does not change refcounts; `py.Object.owned` wraps a
  reference you already own.
- `toPyObject()` returns an owned reference (increments if borrowed).
- `toObject()` returns an owned wrapper.
- `fromObject(...)` for `py.Bytes`/`py.List`/`py.Dict`/`py.Tuple` returns a
  borrowed wrapper.

Borrowed views (like `py.Bytes.slice`) are only valid while the backing Python
object is alive.

## Buffer protocol

Access buffer-backed data with `py.Buffer` and release the view when done:

```zig
fn bufferLen(obj: py.Object) py.PyError!usize {
    var view: py.Buffer = try .fromObject(obj);
    defer view.release();
    return view.len();
}
```

## Converting collections

Use the container helpers to build Python lists/tuples and read them back:

```zig
fn makeList() py.PyError!py.List {
    return .fromSlice(u8, &.{ 1, 2, 3 });
}

fn listToSlice(list: py.List, gpa: std.mem.Allocator) py.PyError![]u8 {
    return list.toSlice(u8, gpa);
}
```

`toSlice` allocates; the caller must free the buffer.

## Iterating dicts

`py.DictIter` yields borrowed key/value pairs:

```zig
fn keysUpper(dict: py.Dict) py.PyError!py.List {
    var out: py.List = try .init(0);
    errdefer out.deinit();
    var it = dict.iter();
    while (it.next()) |entry| {
        const key = try entry.key.as([]const u8);
        try out.append([]const u8, key);
    }
    return out;
}
```

## Override module name detection

If symbol detection picks the wrong `PyInit_*`, pass the module explicitly:

```bash
uvx alloconda build --module _my_module
```

## Control `__init__.py`

The CLI generates a re-exporting `__init__.py` by default. You can opt out or
overwrite:

- `--no-init` to skip generation
- `--force-init` to overwrite an existing file
