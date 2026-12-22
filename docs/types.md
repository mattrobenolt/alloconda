# Working with Python types

Alloconda wraps common Python container types so you can stay in Zig without
reaching for the raw C API.

Available wrappers include:

- `py.Object` for owned and borrowed objects.
- `py.Bytes` for byte strings.
- `py.List`, `py.Dict`, and `py.Tuple` for containers.
- `py.Sequence` for `PySequence_Fast` materialization and `py.Iterator` for
  Python iteration.
- `py.DictIter` for iterating dictionaries (yields `py.DictIter.Entry` key/value pairs).

Use these wrappers to construct values, inspect contents, and manage ownership.
If you need lower-level access, `py.ffi.c` exposes the CPython API.

## Ownership: borrowed vs owned

Every `py.Object` tracks whether it owns its reference:

```zig
pub const Object = struct {
    ptr: *c.PyObject,
    owns_ref: bool,  // true = owned, false = borrowed
};
```

**Borrowed references** point to objects owned by someone else (Python, a
container, or another Object). Calling `deinit()` on a borrowed wrapper is a
no-op, so `defer value.deinit()` works uniformly; it never decrements the
owner's refcount.

**Owned references** are yours to manage. You must call `deinit()` when done,
or transfer ownership to something else.

### Creating Objects

```zig
// Borrow from an existing PyObject* (no refcount change)
const borrowed = py.Object.borrowed(raw_ptr);

// Take ownership of an existing PyObject* (you already own it)
const owned = py.Object.owned(raw_ptr);

// Create a new owned Object from a Zig value
const obj = try py.Object.from(42);
defer obj.deinit();  // You own it, so you must release it
```

### Releasing ownership

```zig
// Release an owned reference
const obj = try py.Object.from("hello");
defer obj.deinit();

// Borrowed wrappers can defer deinit() too; it is a no-op
const item = try list.get(0);  // Borrowed
defer item.deinit();          // No refcount change
```

`deinit()` on a borrowed wrapper is a no-op, so `defer value.deinit()` works
for both owned and borrowed values. The same applies to `py.Bytes`, `py.List`,
`py.Dict`, `py.Tuple`, `py.Sequence`, and `py.Iterator` wrappers.

### Converting between borrowed and owned

```zig
// Increment refcount to get an owned reference from a borrowed one
const borrowed = try list.get(0);
const owned = borrowed.incref();
defer owned.deinit();

// Consume a wrapper and get an owned Object (borrowed wrappers are incref'd)
const moved = borrowed.intoObject();
defer moved.deinit();

// toPyObject() returns an owned raw pointer (increments if borrowed)
const raw_ptr = try obj.toPyObject();  // Always owned

// toObject() returns a new owned Object without consuming the wrapper
const same = try list.toObject();
defer same.deinit();

// intoObject() consumes the wrapper and transfers ownership without incref
const bytes = try py.Bytes.fromSlice("data");
return bytes.intoObject();
```

`toObject()` on `py.Bytes`, `py.List`, `py.Dict`, and `py.Tuple` returns a new
owned `Object` referencing the same object and does not consume the source
wrapper; an owned source still needs `deinit()`. `intoObject()` on `py.Object`
and those wrappers consumes the source wrapper: an owned reference is
transferred to the returned `Object` without an incref, and a borrowed wrapper
is incref'd. The returned `Object` is always owned. After `intoObject()`, do not
use or `deinit()` the source wrapper.

### Common patterns

```zig
// Pattern 1: Create, use, release
const result = try py.Object.from(value);
defer result.deinit();
try self.setAttr("value", result);

// Pattern 2: Return ownership to Python (no defer)
fn compute(self: py.Object) !py.Object {
    const result = try py.Object.from(42);
    // Don't defer - we're transferring ownership to Python
    return result;
}

// Pattern 3: Borrow from container, use without deinit
const item = try list.get(0);  // Borrowed
const value = try item.as(i64);  // Use it
// No deinit needed; defer item.deinit() is also a safe no-op
```

## Type conversions

Alloconda automatically converts between Zig and Python types in function
arguments and return values.

### Conversion table

| Zig Type | Python Type | Direction | Notes |
|----------|-------------|-----------|-------|
| `py.Object` | any | both | Borrowed when receiving, owned when returning |
| `py.Bytes` | `bytes` | both | Borrowed wrapper |
| `py.List` | `list` | both | Borrowed wrapper |
| `py.Dict` | `dict` | both | Borrowed wrapper |
| `py.Tuple` | `tuple` | both | Borrowed wrapper |
| `py.Buffer` | buffer protocol | from Python | Must call `release()` |
| `[]const u8` | `str` | from Python | Borrowed view into UTF-8 data |
| `[:0]const u8` | `str` | from Python | Null-terminated borrowed view |
| `[]const u8` | `str` | to Python | Creates new str object |
| `bool` | `bool` | both | |
| `i8`–`i64` | `int` | both | OverflowError if out of range |
| `u8`–`u64` | `int` | both | OverflowError if out of range |
| `f32`, `f64` | `float` | both | |
| `?T` | `T` or `None` | both | Optional types map to None |

### The toPy/fromPy contract

There are two separate ownership rules depending on where a value goes.

**Helper arguments are never consumed.** Passing an owned wrapper (`py.Object`,
`py.List`, `py.Tuple`, `py.Dict`, `py.Bytes`, etc.) to `setAttr`, `call`,
`List.set`, `List.append`, `Dict.setItem`, `Tuple.set`, or any other helper
keeps your wrapper valid. The helper takes its own reference, even if the
operation fails. You still own and must release your wrapper:

```zig
const new_obj = try py.Object.from(value);
defer new_obj.deinit();
try self.setAttr("x", new_obj);
// setAttr kept its own reference; new_obj is still valid until deinit().
```

Borrowed wrappers work the same way without needing `deinit()`: helpers
increment the refcount for their own reference and leave the borrower alone.

```zig
const item = try list.get(0);  // Borrowed from list
try self.setAttr("copy", item);
// setAttr took its own reference; list still owns the original.
// deinit() on the borrowed wrapper would be a no-op.
```

**Returning to Python transfers ownership.** When a Zig function bound to Python
returns a value, the return conversion (`toPy`) hands an owned wrapper's
reference to Python, and increments a borrowed wrapper's refcount. Do not
`deinit()` an owned wrapper that you return:

```zig
fn compute(self: py.Object) !py.Object {
    const result: py.Object = try .from(42);
    // Don't defer - returning result transfers its reference to Python.
    return result;
}
```

`py.Object.from(value)` always creates a new owned reference, even when `value`
is an owned wrapper; it never consumes its argument. `py.Object.owned(ptr)`
wraps a raw pointer you already own, while `py.Object.borrowed(ptr)` wraps one
you do not own. `toPyObject()` returns a raw pointer for return conversion
(transferring an owned wrapper's reference, or incref'ing a borrowed one), and
`toObject()` on container and bytes wrappers returns a new owned wrapper that
increments the refcount without consuming the source. `intoObject()` consumes
the wrapper and returns an owned `Object`, transferring an owned reference
without incref or incref'ing a borrowed one.

**Important:** Helper methods never consume wrapper arguments. After passing an
owned `Object` to `setAttr`, `append`, `set`, `setItem`, or `call`, you still
own it and must call `deinit()` yourself. Only returning an owned wrapper from a
Python-bound function transfers ownership to Python.

## Releasing the GIL

Use `py.Gil.release()` around blocking or CPU-heavy native work so other Python
threads can run. The returned guard reacquires the GIL with `restore()` or
`deinit()`:

```zig
fn blockingWork(ms: i64) py.PyError!void {
    var release = py.Gil.release();
    defer release.deinit();  // reacquires before returning to Python
    sleepWithoutPython(ms);
}
```

`restore()` is useful when the GIL must be back before the function returns or
before checking signals:

```zig
fn workThenCheckSignals(ms: i64) py.PyError!void {
    var release = py.Gil.release();
    sleepWithoutPython(ms);
    release.restore();
    try py.checkSignals();
}
```

`restore()` consumes the guard's saved thread state, and `deinit()` is a no-op
afterwards. It is safe to defer `deinit()` and call `restore()` explicitly
before the scope ends.

**Important:** While the GIL is released, do not touch Python objects, call
CPython APIs, allocate through Python, or use borrowed Python slices. Keep the
released section to pure Zig and native work. `py.checkSignals()` must be
called with the GIL held; it returns `error.PythonError` when a pending signal
handler raises (for example `KeyboardInterrupt` on `SIGINT`).

The existing `py.Gil.acquire()` / `deinit()` pair remains available for native
threads that need to acquire the GIL from outside Python.

## Slice lifetime hazards

`unicodeSlice()`, `bytesSlice()`, and `fromPy([]const u8, ...)` return
**borrowed views** into Python-owned memory. The slice is only valid while:

1. The underlying Python object is alive
2. You hold the GIL
3. You haven't called `deinit()` on the Object

```zig
// CORRECT: use slice while object is alive
const obj = try self.getAttr("name");
defer obj.deinit();
const slice = try obj.unicodeSlice();
// Use slice here - obj is still alive
try writer.writeAll(slice);

// WRONG: slice outlives object
fn dangerous(self: py.Object) ![]const u8 {
    const obj = try self.getAttr("name");
    defer obj.deinit();
    return try obj.unicodeSlice();  // BUG! Dangling pointer
}

// CORRECT: copy if you need to keep it
fn safe(self: py.Object, allocator: Allocator) ![]u8 {
    const obj = try self.getAttr("name");
    defer obj.deinit();
    const slice = try obj.unicodeSlice();
    return try allocator.dupe(u8, slice);
}
```

For longer-lived access to bytes, consider `py.Buffer` which explicitly
manages the lifetime via `release()`.

## Container element ownership

Container helpers never consume the caller's wrappers:

- `py.List.set`, `py.Tuple.set`, and `py.List.append` convert the value and
  store their own reference. The caller's wrapper remains valid (and must be
  released if owned), even when `set` fails.
- `py.Dict.setItem` takes its own references for key and value; `py.Dict.getItem`
  only borrows the key.
- `py.List.fromSlice`, `py.List.from`, `py.Tuple.fromSlice`, `py.Tuple.from`, and
  `py.Dict.fromEntries` follow the same rule for wrapper elements.
- `py.List.get` / `py.Tuple.get` / `py.Dict.getItem` return borrowed references.
- `py.Sequence.get` and `py.Iterator.next` return owned references; release
  them with `deinit()`.
- `py.DictIter` yields borrowed key/value pairs.

`py.List.init(n)` preallocates `n` NULL slots for fixed-size construction: fill
every slot with `set` before exposing the list to Python. To build a list by
appending, start with `py.List.init(0)` and call `append`, or construct it in
one step with `py.List.fromSlice` / `py.List.from`. `py.Tuple.init(n)` similarly
preallocates `n` NULL slots for `set`.

## Class payloads holding Python references

Inline class payloads (`.withPayload(State)`) can hold owned `py.Object`
references, but the GC needs to see those edges. Opt into payload lifecycle hooks
by adding public `init`, `deinit`, `traverse`, and/or `clear` functions to the
payload type:

```zig
const State = struct {
    child: ?py.Object = null,

    pub fn init(self: *State) void {
        self.child = null;
    }

    pub fn deinit(self: *State) void {
        const child = self.child;
        self.child = null;
        if (child) |obj| obj.deinit();
        self.* = undefined;
    }

    pub fn traverse(self: *State, visit: py.c.visitproc, arg: ?*anyopaque) c_int {
        return py.visitOptional(self.child, visit, arg);
    }

    pub fn clear(self: *State) void {
        const child = self.child;
        self.child = null;
        if (child) |obj| obj.deinit();
    }
};
```

- Hooks must be `pub`; private declarations are ignored. `init`, `deinit`,
  `traverse`, and `clear` are reserved names on payload types, and a hook with
  the wrong signature is a compile error (`fn (*Payload) void` for
  `init`/`deinit`/`clear`, and
  `fn (*Payload, c.visitproc, ?*anyopaque) c_int` for `traverse`).
- `init` runs after new payload storage is allocated and zeroed on the `tp_new`
  path (and in `Class.new()`). `Class.newWithPayload(value)` skips `init` because
  the value is already initialized. A payload `init` cannot be combined with a
  custom `__new__`; that combination is a compile error. Initialize the payload
  in `__new__` or remove `init`.
- `deinit` runs during `tp_dealloc` after finalizers and instance-dict cleanup.
  Write it so it is safe on a zero-initialized payload if construction failed
  before `init` (for example, avoid assuming owned references are non-null).
- `traverse` and `clear` must be provided together. Their presence makes the
  type GC-tracked, even on Python 3.11, and they run alongside instance-dict
  traversal/clearing. Traversal visits the type object first, as CPython
  requires for heap types, so cycles through Python subclasses collect safely.
  `clear` must release the payload's owned references and leave the payload
  safe for a later `deinit`.
- `py.visit(obj, visit, arg)` and `py.visitOptional(obj, visit, arg)` handle the
  null `visitproc` check and call `visit(obj.ptr, arg)`; they return 0 when the
  visit function is null or the optional object is absent, and otherwise
  propagate the visit return code.
- A payload that owns Python references needs both `deinit` and
  `traverse`/`clear`; defining `traverse`/`clear` without `deinit` leaks on
  ordinary deallocation because GC hooks are not called on refcount teardown.
- Do not store borrowed Python objects in a payload across calls; hold owned
  references (`.incref()`) and release them in both `clear` and `deinit`.
- Release owned references in `Py_CLEAR`/`Py_SETREF` order: clear or replace the
  payload field before decrementing the old reference. A reentrant `__del__`
  can otherwise re-enter the object and observe a dangling field.
- Payloads without hooks keep the existing non-GC behavior with no extra
  callbacks. Non-container payload types such as `i64` or pointers are
  supported and treated as hook-free.

## Creating containers

Use tuple literals for ergonomic container creation:

```zig
// Create a list from values
const list = try py.List.from(.{1, 2, 3});
defer list.deinit();

// Create a list from a slice
const from_slice = try py.List.fromSlice(i64, &.{4, 5, 6});
defer from_slice.deinit();

// Create a tuple from values
const tuple = try py.Tuple.from(.{"hello", 42, true});
defer tuple.deinit();
```

For incremental construction, start with `List.init(0)` and append:

```zig
// Build incrementally: init(0) creates an empty list.
var list = try py.List.init(0);
errdefer list.deinit();
try list.append(1);
try list.append(2);
try list.append(3);
```

`List.init(n)` / `Tuple.init(n)` with `n > 0` preallocate `n` NULL slots for
fixed-size construction; fill every slot with `set` before returning the
container to Python:

```zig
// Fixed-size construction: init(n) already has length n.
var fixed = try py.List.init(2);
errdefer fixed.deinit();
try fixed.set(0, "left");
try fixed.set(1, "right");
```

## Sequences, iterators, and mappings

`py.Sequence` wraps `PySequence_Fast`, which materializes any iterable as a
list or tuple without copying exact lists and tuples:

```zig
fn sumSequence(obj: py.Object) py.PyError!i64 {
    var seq: py.Sequence = try .fast(obj, "expected a sequence");
    defer seq.deinit();
    var total: i64 = 0;
    for (0..try seq.len()) |i| {
        const item = try seq.get(i);  // Owned reference
        defer item.deinit();
        total += try item.as(i64);
    }
    return total;
}
```

`Sequence.get()` returns an owned `py.Object` because `PySequence_GetItem`
returns a new reference. `Object.fastSequence(message)` is shorthand for
`py.Sequence.fast(obj, message)`. If the input cannot be iterated, the supplied
message becomes the `TypeError` message.

`py.Iterator` wraps `PyObject_GetIter` and `PyIter_Next`:

```zig
fn collect(obj: py.Object) py.PyError!py.List {
    var iter: py.Iterator = try .fromObject(obj);  // or try obj.iter()
    defer iter.deinit();
    var out: py.List = try .init(0);
    errdefer out.deinit();
    while (try iter.next()) |item| {
        defer item.deinit();
        try out.append(item);
    }
    return out;
}
```

`Iterator.next()` returns an owned item, or null when the iterator is
exhausted. A Python exception raised by `__next__` (including from a generator)
propagates as `error.PythonError` with the exception set.

`Object.mappingItems()` wraps `PyMapping_Items` and returns an owned `py.List`
of `(key, value)` tuples:

```zig
fn items(obj: py.Object) py.PyError!py.List {
    return obj.mappingItems();
}
```

## Object helpers: repr, equality, and NotImplemented

`Object.repr()` calls `PyObject_Repr` and returns an owned `py.Object` holding
the representation string. `Object.equals(other)` calls
`PyObject_RichCompareBool` with `Py_EQ` and returns a `bool`. `py.notImplemented()`
borrows Python's `NotImplemented` singleton, similar to `py.none()`:

```zig
const repr_obj = try value.repr();
defer repr_obj.deinit();

if (try value.equals(other)) {
    // equal according to Python's == operator
}

const not_impl = py.notImplemented();  // borrowed; do not deinit
```

## Calling Python objects

```zig
// Call with no arguments
const result = try callable.call(.{});
defer result.deinit();

// Call with arguments
const result = try callable.call(.{"arg1", 42});
defer result.deinit();

// Call a method
const upper = try obj.callMethod("upper", .{});
defer upper.deinit();

// Call a method with arguments
const result = try obj.callMethod("format", .{value1, value2});
defer result.deinit();
```
