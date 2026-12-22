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

## Property descriptors

Use `py.property` in the class methods struct for Python `@property`-style
attributes. Handlers are ordinary instance `py.method` specs:

```zig
const PointState = struct {
    x: i64,
};

const Point = py.Class("Point", "A point with a property.", .{
    .x = py.property(.{
        .doc = "X coordinate.",
        .get = py.method(pointGetX, .{}),
        .set = py.method(pointSetX, .{}),
        .del = py.method(pointDeleteX, .{}),
    }),
    .magnitude = py.property(.{
        .doc = "Read-only Manhattan magnitude.",
        .get = py.method(pointMagnitude, .{}),
    }),
}).withPayload(PointState);

fn pointGetX(self: py.Object) !i64 {
    return (try Point.payloadFrom(self)).x;
}

fn pointSetX(self: py.Object, value: i64) !void {
    (try Point.payloadFrom(self)).x = value;
}

fn pointDeleteX(self: py.Object) !void {
    (try Point.payloadFrom(self)).x = 0;
}

fn pointMagnitude(self: py.Object) !i64 {
    const x = (try Point.payloadFrom(self)).x;
    return if (x < 0) -x else x;
}
```

Getter, setter, and deleter are validated at comptime and must be instance
methods with signatures `(self)`, `(self, value)`, and `(self)`. At least one
is required; get-only, set-only, and delete-only properties are allowed. The
property field name becomes the Python attribute name, and `.doc` is exposed as
the descriptor `__doc__`. Assigning to a property without a setter, deleting
one without a deleter, or reading a delete-only property raises
`AttributeError`. Properties are only valid in class methods structs; using
`py.property` in module methods is a compile error.

## Async protocol slots

`py.Class` and `py.BaseClass` support `__await__`, `__aiter__`, and `__anext__`
methods, wired to CPython's `Py_am_await`, `Py_am_aiter`, and `Py_am_anext`
slots. These are the protocol slots only: any event-loop integration stays
explicit through normal Python calls.

```zig
const AwaitableState = struct {
    value: i64,
    done: bool = false,
};

const AwaitableValue = py.Class("AwaitableValue", "A value that can be awaited.", .{
    .__init__ = py.method(awaitableInit, .{ .args = &.{"value"} }),
    .__await__ = py.method(awaitableAwait, .{}),
    .__iter__ = py.method(awaitableIter, .{}),
    .__next__ = py.method(awaitableNext, .{}),
}).withPayload(AwaitableState);

fn awaitableInit(self: py.Object, value: i64) !void {
    const state = try AwaitableValue.payloadFrom(self);
    state.* = .{ .value = value };
}

fn awaitableAwait(self: py.Object) !py.Object {
    return self.incref();
}

fn awaitableIter(self: py.Object) !py.Object {
    return self.incref();
}

fn awaitableNext(self: py.Object) !i64 {
    const state = try AwaitableValue.payloadFrom(self);
    if (state.done) return py.raise(.StopIteration, "");
    state.done = true;
    const value_obj: py.Object = try .from(state.value);
    defer value_obj.deinit();
    return py.raiseObject(.StopIteration, value_obj.ptr);
}
```

`__await__` must return an iterator; returning `self` from a class that also
implements `__iter__`/`__next__` is the shortest path. Raise `StopIteration`
with `py.raiseObject` to deliver the awaited value. For async iteration,
`__aiter__` returns `self` (or another async iterator) and `__anext__` returns
an awaitable:

```zig
fn counterAiter(self: py.Object) !py.Object {
    return self.incref();
}

fn counterAnext(self: py.Object) !py.Object {
    const state = try AsyncCounter.payloadFrom(self);
    if (state.current >= state.limit) {
        return py.raise(.StopAsyncIteration, "exhausted");
    }
    const value = state.current;
    state.current += 1;
    return AwaitableValue.newWithPayload(.{ .value = value });
}
```

`__aiter__` and `__anext__` work with `aiter()`, `anext()`, and `async for`.
`__await__`, `__aiter__`, and `__anext__` must be instance `py.method` specs;
invalid kinds or signatures fail at comptime. Alloconda does not ship an async
runtime or event loop, and `am_send` / async generators are not implemented.

## Payload resources and reference cycles

Payload types can manage native resources and owned Python references with
optional public hooks. Define both `traverse` and `clear` whenever the payload
holds a Python reference so the GC can see and break cycles:

```zig
const State = struct {
    stream: ?py.IoWriter = null,
    owner: ?py.Object = null,

    pub fn init(self: *State) void {
        self.* = .{};
    }

    pub fn deinit(self: *State) void {
        var stream = self.stream;
        const owner = self.owner;
        self.stream = null;
        self.owner = null;
        if (stream) |*writer| writer.deinit();
        if (owner) |obj| obj.deinit();
        self.* = undefined;
    }

    pub fn traverse(self: *State, visit: py.c.visitproc, arg: ?*anyopaque) c_int {
        return py.visitOptional(self.owner, visit, arg);
    }

    pub fn clear(self: *State) void {
        const owner = self.owner;
        self.owner = null;
        if (owner) |obj| obj.deinit();
    }
};
```

Hooks must be `pub`, and `init`/`deinit`/`traverse`/`clear` are reserved names
with validated signatures. `init` runs after the payload is allocated and
zeroed on the `tp_new` path (and `Class.new()`), but not from
`Class.newWithPayload`, which installs an already-initialized value. A payload
`init` cannot be combined with a custom `__new__`; initialize the payload in
`__new__` or remove `init`. `deinit` runs in `tp_dealloc` after finalizers and
dict cleanup; make it safe for zero-initialized state because construction can
fail before `init`. If `traverse`/`clear` are present the class is GC-tracked
on every supported Python version, including 3.11, and participates in cycles
alongside `__dict__` attributes. A payload holding Python references needs both
`deinit` and `traverse`/`clear`; `traverse`/`clear` without `deinit` leaks on
ordinary deallocation. Clear or replace owned reference fields before releasing
the old reference (`Py_CLEAR`/`Py_SETREF` order) so a reentrant `__del__` cannot
observe a dangling reference. `clear` should release owned references and
leave the payload safe for a later `deinit`.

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
- `deinit()` on a borrowed wrapper is a no-op, so `defer value.deinit()` works
  uniformly for owned and borrowed values.
- `py.Object.from(value)` creates a new owned reference and never consumes an
  owned wrapper argument. `toPyObject()` returns a raw pointer for returning to
  Python (transferring an owned wrapper's reference, or incref'ing a borrowed
  one), and `toObject()` returns a new owned wrapper that increments the
  refcount without consuming the source. `intoObject()` consumes the wrapper
  and returns an owned `Object`, transferring an owned reference without
  incref or incref'ing a borrowed one.
- `fromObject(...)` for `py.Bytes`/`py.List`/`py.Dict`/`py.Tuple` returns a
  borrowed wrapper.
- Helper methods (`setAttr`, `call`, `List.set`, `List.append`, `Dict.setItem`,
  `Tuple.set`, and similar) never consume wrapper arguments. They take their own
  reference, so you can keep using and `deinit()` an owned wrapper afterwards,
  even if the helper fails.
- Returning an owned wrapper from a Python-bound function is the one transfer to
  Python: don't `deinit()` it after returning.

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

`List.init(n)` preallocates `n` NULL slots for fixed-size construction; fill
every slot with `set` before exposing the list. To build a list by appending,
use `List.init(0)` with `append`, or `List.fromSlice` / `List.from`.
`Tuple.init(n)` similarly preallocates `n` NULL slots for `set`.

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
