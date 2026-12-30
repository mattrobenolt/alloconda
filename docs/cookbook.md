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

## Nested module tree

Group related functions, classes, attributes, and exceptions under child
modules with `py.submodule` and `Module.withSubmodules`:

```zig
pub const MODULE = py.module("Example package module", .{
    .top_level = py.function(topLevel, .{}),
}).withSubmodules(.{
    .math = py.submodule("Math helpers.", .{
        .add = py.function(add, .{}),
    }).withAttrs(.{
        .VERSION = "1.0",
    }),
    .errors = py.submodule("Error types.", .{})
        .withExceptions(.{ .MathError = math_error }),
});
```

Python can then use `example.math.add(1, 2)` and
`from example.math import add` without any extra packaging setup. Children are
created eagerly during module initialization, registered in `sys.modules`, and
expose import specs, loaders, package metadata (`__path__` when they have
descendants), `__all__`, and working `importlib.util.find_spec` /
`importlib.reload`; see
[Writing modules](zig-api.md#nested-modules-submodules) for metadata and
limitations.

Add `.lazy()` to a child definition when a large child module (including
classes, exceptions, and nested descendants) should only be populated on first
attribute access or import-attribute load:

```zig
pub const MODULE = py.module("Example package module", .{})
    .withSubmodules(.{
        .math = py.submodule("Math helpers.", .{
            .add = py.function(add, .{}),
        }).lazy(),
    });
```

Lazy children still expose metadata, specs, `dir()`, and `__all__` eagerly;
`from example.math import add`, `import example.math`, and
`importlib.import_module("example.math")` work as usual.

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
slots, plus a slot-only `.__send__` field wired to `Py_am_send` (the
`sendfunc` slot used by `PyIter_Send` and asyncio). These are protocol/plumbing
only: any event-loop integration stays explicit through normal Python calls.
Use the `.__send__` field with a handler returning `py.SendResult(T)`
(`.yielded` -> `PYGEN_NEXT`, `.returned` -> `PYGEN_RETURN`, errors ->
`PYGEN_ERROR`):

```zig
fn sendStep(state: *State, _: py.Object) py.PyError!py.SendResult(?i64) {
    if (state.done) return .{ .returned = state.value };
    state.done = true;
    return .{ .yielded = null };
}
```

`.__send__` is slot-only and is not added to the Python method table or stubs.
For direct stepping, `Object.send(value)` / `py.ffi.PyIter.send` return
`py.SendOutcome` (`.yielded` or `.returned`, both owning new references).
`py.AsyncGenerator` / `py.OwnedAsyncGenerator` wrap Python async generators with
`asend`/`athrow`/`aclose`/`aiter`/`anext` helpers, and
`Object.isAsyncGenerator()` performs the type check; the returned awaitables
are still driven by Python asyncio.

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

fn awaitableAwait(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableNext(self: py.Object) !i64 {
    const state = try AwaitableValue.payloadFrom(self);
    if (state.done) return py.raise(.StopIteration, "");
    state.done = true;
    const value_obj: py.OwnedObject = try .from(state.value);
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
fn counterAiter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn counterAnext(self: py.Object) !py.OwnedObject {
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
invalid kinds or signatures fail at comptime. `.__send__` is also an instance
`py.method` spec but is slot-only and skipped in generated stubs.

Alloconda implements the protocol slots and plumbing (including `Py_am_send`
and `py.AsyncGenerator`) but deliberately does not ship an async runtime or
event loop: asyncio integration stays explicit through normal Python calls.
For an event-loop recipe using asyncio's `add_reader`/`add_writer`,
`call_later`, and `Future.set_exception`, see
[Asyncio I/O integration](#asyncio-io-integration).

Generated stubs render `__await__` and `__anext__` handlers that return
`py.Object` or `py.OwnedObject` as `Any` unless the handler sets `.returns`, and
`__aiter__` as `Self`. An explicit `.returns = "Awaitable[bytes]"` is emitted
verbatim, but generated stubs do not synthesize `Awaitable`/`AsyncIterator`
imports or custom type aliases. For typed async APIs that need imported types
or aliases, keep a hand-written `.pyi` stub with the precise awaitable and
iterator types plus an empty `py.typed` marker. See [Custom aliases, generics,
unions, and async types](zig-api.md#custom-aliases-generics-unions-and-async-types).

## Asyncio I/O integration

Alloconda provides async protocol slots (`__await__`, `__aiter__`, `__anext__`,
`Py_am_send`) and async generator plumbing but no event loop or async runtime.
Asyncio integration is ordinary Python calls on the running loop:

- `asyncio.get_running_loop()` returns the loop for the current thread (and
  raises `RuntimeError` when no loop is running; only use `asyncio.run()` from
  entry points that know no loop is active).
- `loop.create_task(coro)` / `asyncio.create_task(coro)` schedules a coroutine
  and returns a cancellable `Task`; awaiting a cancelled task raises
  `asyncio.CancelledError`.
- `loop.call_soon(callback)` schedules a callback on the next loop turn;
  `loop.call_later(delay, callback)` returns a cancellable `TimerHandle`.
- `loop.create_future()` creates the Future returned to the awaiting coroutine.
- `loop.add_reader(fd, callback)` / `loop.add_writer(fd, callback)` register
  readiness callbacks; remove them with `remove_reader(fd)` /
  `remove_writer(fd)` before closing the fd.
- `loop.call_later(delay, callback)` returns a `TimerHandle` for timeouts; call
  `cancel()` on it when the operation completes or is torn down.
- `future.set_result(value)` resolves the Future; `future.set_exception(exc)`
  fails it with an exception instance. Check `future.done()` / `cancelled()`
  before resolving, or swallow `InvalidStateError` if the awaiter cancelled.
  Cancelling a Task that is awaiting a Future also cancels that Future; plan
  payload teardown so pending futures, timers, and readers/writers are cleaned
  up when cancellation wins.

A class can store the loop, pending Future, timer handle, and owned socket in
its inline payload, start the registration in a synchronous method that returns
the Future, and resolve the Future from `_on_io` / `_on_timer`:

```zig
const StreamState = struct {
    loop: ?py.OwnedObject = null,
    future: ?py.OwnedObject = null,
    timer: ?py.OwnedObject = null,
    socket: ?py.OwnedObject = null,
    fd: i64 = -1,

    pub fn deinit(self: *StreamState) void {
        self.teardown();
    }

    pub fn traverse(self: *StreamState, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.loop) and
            visitor.visitOptional(self.future) and
            visitor.visitOptional(self.timer) and
            visitor.visitOptional(self.socket);
    }

    pub fn clear(self: *StreamState) void {
        py.clearOptional(&self.loop);
        py.clearOptional(&self.future);
        py.clearOptional(&self.timer);
        py.clearOptional(&self.socket);
    }

    fn teardown(self: *StreamState) void {
        // Unregister from the loop before closing the socket/fd. The loop may
        // already be closed during interpreter shutdown.
        if (self.loop) |*loop| {
            if (self.fd >= 0) {
                loop.callMethod("remove_reader", .{self.fd}) catch py.clearError();
                loop.callMethod("remove_writer", .{self.fd}) catch py.clearError();
            }
        }
        if (self.timer) |*timer| {
            timer.callMethod("cancel", .{}) catch py.clearError();
        }
        if (self.socket) |*socket| {
            socket.callMethod("close", .{}) catch py.clearError();
        }
        self.clear();
        self.fd = -1;
    }
};

const Stream = py.Class("Stream", "Async socket reader.", .{
    .__init__ = py.method(streamInit, .{ .args = &.{"socket"} }),
    .read = py.method(streamRead, .{ .args = &.{"timeout"} }),
    .close = py.method(streamClose, .{}),
    ._on_io = py.method(streamOnIo, .{}),
    ._on_timer = py.method(streamOnTimer, .{}),
}).withPayload(StreamState);

fn streamInit(self: py.Object, socket: py.Object) py.PyError!void {
    const state = try Stream.payloadFrom(self);
    state.socket = socket.incref();
    const fileno = try socket.callMethod("fileno", .{});
    defer fileno.deinit();
    state.fd = try fileno.as(i64);
}

fn streamRead(self: py.Object, timeout: f64) py.PyError!py.OwnedObject {
    const state = try Stream.payloadFrom(self);
    if (state.future != null) return py.raise(.RuntimeError, "read already pending");

    const asyncio = try py.importModule("asyncio");
    defer asyncio.deinit();
    const loop = try asyncio.callMethod("get_running_loop", .{});
    errdefer loop.deinit();
    const future = try loop.callMethod("create_future", .{});
    errdefer future.deinit();

    const on_io = try self.getAttr("_on_io");
    defer on_io.deinit();
    const on_timer = try self.getAttr("_on_timer");
    defer on_timer.deinit();

    const timer = try loop.callMethod("call_later", .{ timeout, on_timer });
    errdefer {
        timer.callMethod("cancel", .{}) catch py.clearError();
        timer.deinit();
    }
    try loop.callMethod("add_reader", .{ state.fd, on_io });
    // Writes use loop.callMethod("add_writer", .{ state.fd, on_io })
    // and remove_writer(state.fd) in teardown.

    state.loop = loop;
    state.future = future;
    state.timer = timer;
    return future.incref();
}

fn streamOnIo(self: py.Object) py.PyError!void {
    const state = try Stream.payloadFrom(self);

    // Take owned references out of the payload before resolving so a
    // reentrant callback or cancellation sees empty slots.
    const future = state.future orelse return;
    state.future = null;
    defer future.deinit();

    const loop = state.loop orelse return;
    state.loop = null;
    defer loop.deinit();

    var timer = state.timer;
    state.timer = null;
    defer if (timer) |*handle| handle.deinit();

    const fd = state.fd;
    state.fd = -1;
    loop.callMethod("remove_reader", .{fd}) catch py.clearError();
    if (timer) |*handle| handle.callMethod("cancel", .{}) catch py.clearError();

    // Release the GIL only for native work that touches no Python objects.
    var release = py.Gil.release();
    defer release.deinit(); // no-op after restore()
    const outcome = nativeRead(fd);
    release.restore();
    try py.checkSignals();

    // Check for cancellation before resolving to avoid InvalidStateError.
    const done = try future.callMethod("done", .{});
    defer done.deinit();
    if (try done.isTrue()) return;

    switch (outcome) {
        .data => |bytes| {
            const value = try py.Bytes.fromSlice(bytes);
            defer value.deinit();
            try future.callMethod("set_result", .{value});
        },
        .failed => |message| {
            const exc = try py.newException(.OSError, .{message});
            defer exc.deinit();
            try future.callMethod("set_exception", .{exc});
        },
    }
}

fn streamOnTimer(self: py.Object) py.PyError!void {
    const state = try Stream.payloadFrom(self);

    const future = state.future orelse return;
    state.future = null;
    defer future.deinit();

    const loop = state.loop orelse return;
    state.loop = null;
    defer loop.deinit();

    const fd = state.fd;
    state.fd = -1;
    py.clearOptional(&state.timer);
    loop.callMethod("remove_reader", .{fd}) catch py.clearError();

    const timeout_type = try py.builtins().getAttr("TimeoutError");
    defer timeout_type.deinit();
    const exc = try timeout_type.call(.{"read timed out"});
    defer exc.deinit();
    try future.callMethod("set_exception", .{exc});
}

fn streamClose(self: py.Object) py.PyError!void {
    const state = try Stream.payloadFrom(self);
    if (state.future) |*slot| {
        const future = slot.*;
        slot.* = null;
        defer future.deinit();
        const exc = try py.newException(.RuntimeError, .{"stream closed"});
        defer exc.deinit();
        future.callMethod("set_exception", .{exc}) catch py.clearError();
    }
    state.teardown();
}
```

### Bound-method cycles and teardown

`self.getAttr("_on_io")` returns a bound method holding a strong reference to
`self`. `add_reader` stores that bound method in the loop's selector callback
map until `remove_reader`/`remove_writer`, and `call_later` stores `_on_timer`
in the loop's timer heap until it fires or `cancel()` is called. If the payload
also owns the loop, Future, timer handle, or socket, the result is the cycle
`loop -> bound method -> self -> payload -> loop`. Reference counting cannot
break it. Implement payload `traverse` and `clear` with `py.Visitor` /
`py.visitOptional` and `py.clearOptional` (as shown) so the cyclic GC can see
and break the payload's owned references; without hooks, payload fields are invisible to GC and the
loop/callback/instance cycle can survive until the loop is closed.

GC hooks are necessary but not sufficient for timely cleanup: a running loop is
reachable, so a registered bound method keeps `self` alive until the callback
is unregistered. Always remove reader/writer registrations, cancel timer
handles, and fail or cancel the pending Future on completion and in `close()`.
Make teardown idempotent and tolerate an already-closed loop: `remove_reader`,
`remove_writer`, and `socket.close` can raise `RuntimeError` after shutdown, so
swallow that error with `py.clearError()` or check `loop.is_closed()` first. Do
not close a loop obtained from `get_running_loop()`; asyncio owns it. Only
unregister callbacks, cancel timers, close the socket if the payload owns it,
and clear the payload's owned references in `Py_CLEAR` order.

If the class supports weak references, register a weak callback instead of a
bound method so the loop does not keep `self` alive. Plain alloconda classes do
not expose `__weakref__`; Python subclasses (for example of a `py.BaseClass`)
do. A weakref approach needs a wrapper around `weakref.WeakMethod` or
`weakref.ref` that handles a dead referent by cleaning up the registration or
timer and failing any pending Future, and it requires a separate strong owner
(the application or awaiting task) to keep `self` alive while the operation is
in flight.

### GIL, signals, and blocking work

All loop, Future, and socket calls require the GIL held. Use `py.Gil.release()`
only around pure Zig/native work that touches no Python objects, and reacquire
with `restore()` before calling `set_result`, `set_exception`, or any loop
method. Do not block inside `_on_io`/`_on_timer`. For blocking work, use a
native thread that acquires the GIL with `py.Gil.acquire()` and schedules
completion with `loop.call_soon_threadsafe(...)`; clean up callback references
from that path as well. Call `py.checkSignals()` with the GIL held after
restoring it in long-running work. If `checkSignals()` raises, deliver the
error through `Future.set_exception` or let it propagate, but do not leave the
Future pending.

## Payload resources and reference cycles

Payload types can manage native resources and owned Python references with
optional public hooks. Define `deinit`, `traverse`, and `clear` whenever the
payload holds an owned `py.Object` or other owning wrapper so the GC can see
and break cycles. See [Class payloads holding Python
references](types.md#class-payloads-holding-python-references) for the complete
lifecycle rules and `module.zig` deallocation order.

```zig
const State = struct {
    stream: ?py.IoWriter = null,
    owner: ?py.OwnedObject = null,

    pub fn init(self: *State) void {
        self.* = .{};
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.stream);
        py.clearOptional(&self.owner);
    }

    pub fn traverse(self: *State, visitor: py.Visitor) bool {
        if (self.stream) |stream| {
            if (!visitor.visit(stream.obj)) return false;
        }
        return visitor.visitOptional(self.owner);
    }

    pub fn clear(self: *State) void {
        // Release owned references in Py_CLEAR order; safe to run before deinit.
        py.clearOptional(&self.stream);
        py.clearOptional(&self.owner);
    }
};
```

Hooks must be `pub`, and `init`/`deinit`/`traverse`/`clear` are reserved names
with validated signatures. `init` runs after the payload is allocated and
zeroed on the `tp_new` path (and in `Class.new()`), but not from
`Class.newWithPayload`, which installs an already-initialized value; payload
`init` and a custom `__new__` are mutually exclusive. `deinit` runs in
`tp_dealloc` after the `__del__` finalizer and instance-dict cleanup; write it
so it is safe on a zero-initialized payload if construction failed before
`init`, and safe after `clear()` has nulled fields. CPython can call `clear()`
before `deinit()` when collecting a cycle, so `clear` must be idempotent and
leave the payload safe for a later `deinit`. Clear owned reference fields
before releasing the old reference (`Py_CLEAR`/`Py_SETREF` order) with
`py.clearOptional` so a reentrant `__del__` cannot observe a dangling field;
`clear` and `deinit` must never release borrowed references. If
`traverse`/`clear` are present the class is GC-tracked on every supported Python
version, including 3.11, and `traverse` must visit every owned Python reference.
Use `py.Visitor` (`visitor.visit`/`visitor.visitOptional` returning `bool`, or
`try visitor.visitOrError`/`visitOptionalOrError` in a
`py.VisitError!void`-returning hook); the raw
`fn (*State, py.VisitProc, py.VisitArg) c_int` form with
`py.visit`/`py.visitOptional` remains supported. A payload holding Python
references needs both `deinit` and `traverse`/`clear`; `traverse`/`clear`
without `deinit` leaks on ordinary deallocation, while `deinit` without
`traverse`/`clear` leaves cycles hidden from GC.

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

Alloconda mirrors CPython refcount rules with a compile-time split between
borrowed and owned wrapper types, so the wrappers hide most of the boilerplate.
See [Ownership cheatsheet](types.md#ownership-cheatsheet) for the full table;
common patterns:

- `py.Object` (and `py.Bytes`, `py.List`, `py.Dict`, `py.Tuple`, `py.Set`,
  `py.FrozenSet`, `py.ByteArray`) is the borrowed wrapper type; `py.OwnedObject`
  and the `py.Owned*` container aliases are the owned types.
- `deinit()` exists only on owned wrappers; calling `deinit()` on a borrowed
  wrapper is a compile error rather than a runtime no-op.
- `py.Object.borrowed(ptr)` does not change refcounts; `py.OwnedObject.owned(ptr)`
  wraps a reference you already own; `owned.borrow()` returns a borrowed view
  without changing refcounts.
- `py.Object.from(value)` creates a new owned `py.OwnedObject` reference and
  never consumes an owned wrapper argument. `toPyObject()` returns a raw pointer
  for returning to Python (transferring an owned wrapper's reference, or
  incref'ing a borrowed one), and `toObject()` returns a new owned wrapper that
  increments the refcount without consuming the source. `intoObject()` consumes
  the wrapper and returns an owned `py.OwnedObject`, transferring an owned
  reference without incref or incref'ing a borrowed one.
- Constructors (`Info.from`, `List.init`, `List.fromSlice`, `Tuple.from`,
  `Set.from`, `Bytes.fromSlice`, `ByteArray.fromSlice`, `Dict.init`, ...)
  return owned wrappers. `fromObject(...)` returns a borrowed wrapper.
  `fromPy` converts Python arguments to borrowed wrappers.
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

Export a buffer from a class with `py.buffer(.{ .get = ..., .release = ... })`:

```zig
const BytesState = struct {
    data: [16]u8 = @splat(0),
    len: usize = 0,
    readonly: bool = false,
};

const BytesBox = py.Class("BytesBox", "Exports a byte buffer.", .{
    .__buffer__ = py.buffer(.{
        .get = bytesGet,
        .release = bytesRelease,
    }),
}).withPayload(BytesState);

fn bytesGet(state: *BytesState, flags: py.BufferFlags) py.PyError!py.BufferView {
    if (flags.isWritable() and state.readonly) {
        return py.raise(.BufferError, "Object is not writable.");
    }
    return py.BufferView.fromSlice(state.data[0..state.len]).withInternal(state);
}

fn bytesRelease(state: *BytesState, view: py.BufferRef) void {
    _ = state;
    _ = view;
}
```

`py.BufferView` carries `buf`, `len`, `itemsize`, `readonly`, `format`,
`ndim`, `shape`, `strides`, `suboffsets`, and `internal`; use `fromConstSlice`
for read-only views and `withFormat`/`withItemsize`/`withShape`/`withStrides`
for typed or multi-dimensional buffers. The wrapper fills only metadata allowed
by the requested flags, defaults a 1-D byte view to format `"B"`, and enforces
`PyBUF_WRITABLE` against readonly exports. Keep `buf`, `format`, shape, and
stride memory valid until release (payload arrays and module constants are
safe because exports increment the exporting object's refcount). Release
receives a `py.BufferRef` with the exported fields and `internal` pointer;
errors raised by a release handler are reported as unraisable exceptions.

## Typed IO adapters

Bind Python binary streams as typed parameters with `py.IoBufferedReader`,
`py.IoUnbufferedReader`, `py.IoBufferedWriter`, or `py.IoUnBufferedWriter`.
The dispatcher converts them through `py.fromPy`, owns the wrapper during the
call, and releases the Python reference and adapter state automatically on both
success and error:

```zig
fn copyStream(
    source: py.IoBufferedReader,
    sink: py.IoBufferedWriter,
) py.PyError!u64 {
    var buf: [4096]u8 = undefined;
    var total: u64 = 0;
    while (true) {
        const chunk = try source.readAll(&buf);
        if (chunk.len == 0) break;
        try sink.writeAll(chunk);
        total += chunk.len;
    }
    return total;
}

fn readAllText(stream: py.IoUnbufferedReader) py.PyError!py.OwnedBytes {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(py.allocator);
    try stream.appendRemainingUnlimited(py.allocator, &list);
    return .fromSlice(list.items);
}
```

- Buffered adapters own an 8 KiB internal buffer and read ahead; unbuffered
  adapters forward `readinto`/`write` directly. For custom sizing, construct a
  wrapper manually with `IoBufferedReader.initWithBuffer(stream, &buf)` (or the
  writer equivalent) and call `deinit()` yourself.
- A managed `IoBufferedWriter` flushes buffered bytes automatically on a
  successful return; a flush error (for example `OSError` from Python `write`)
  propagates to the caller. On handler error, buffered writer bytes are
  discarded.
- Calling `deinit()` explicitly inside the handler is safe and does not
  double-free; call `flush()` first if you need buffered output. Do not keep
  the wrapper, its `*std.Io.Reader`/`*std.Io.Writer`, or its buffer past the
  call.
- Use `reader.reader()` / `writer.writer()` for `std.Io` operations. Raw
  interface errors leave the Python exception set; propagate it with
  `py.reraise()` or use the convenience methods, which do it for you.
- Adapters are not thread-safe and call Python, so keep the GIL held while
  using or releasing them. Each thread should wrap its own stream.

## Converting collections

Use the container helpers to build Python lists/tuples and read them back:

```zig
fn makeList() py.PyError!py.OwnedList {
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
fn keysUpper(dict: py.Dict) py.PyError!py.OwnedList {
    var out: py.OwnedList = try .init(0);
    errdefer out.deinit();
    var it = dict.iter();
    while (it.next()) |entry| {
        const key = try entry.key.as([]const u8);
        try out.append(key);
    }
    return out;
}
```

## Override module name detection

If symbol detection picks the wrong `PyInit_*`, pass the module explicitly:

```bash
uvx alloconda build --module _my_module
# Pinned: uvx alloconda==0.1.2 build --module _my_module
```

## Control `__init__.py`

The CLI generates a re-exporting `__init__.py` by default. You can opt out or
overwrite:

- `--no-init` to skip generation
- `--force-init` to overwrite an existing file
