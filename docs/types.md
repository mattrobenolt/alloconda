# Working with Python types

Alloconda wraps common Python container types so you can stay in Zig without
reaching for the raw C API.

Available wrappers include:

- `py.Object` (borrowed) and `py.OwnedObject` (owned) for Python objects.
- `py.Bytes` / `py.OwnedBytes` for byte strings and `py.ByteArray` /
  `py.OwnedByteArray` for mutable `bytearray` objects.
- `py.List` / `py.OwnedList`, `py.Dict` / `py.OwnedDict`, `py.Tuple` /
  `py.OwnedTuple`, `py.Set` / `py.OwnedSet`, and `py.FrozenSet` /
  `py.OwnedFrozenSet` for containers.
- `py.Sequence` for `PySequence_Fast` materialization, `py.Iterator` for
  Python iteration, and `py.AsyncGenerator` / `py.OwnedAsyncGenerator` for
  Python async generator objects.
- `py.SendResult(T)` for `Py_am_send` slot handlers and `py.SendOutcome` for
  `Object.send()` / `PyIter_Send` results (`.yielded` vs `.returned`).
- `py.DictIter` for iterating dictionaries (yields `py.DictIter.Entry` key/value pairs).
- `py.Maybe(T)` (three-state `.unset` / `.none` / `.value`) and `py.Unset` /
  `py.unset` for omitted-vs-explicit-`None` handling; see
  [Omitted vs explicit `None`](#omitted-vs-explicit-none).

Use these wrappers to construct values, inspect contents, and manage ownership.
If you need lower-level access, `py.ffi.c` exposes the CPython API.

## Ownership: borrowed vs owned

Ownership is tracked at compile time; there is no runtime `owns_ref` flag.
`py.ObjectBase(comptime owns: bool)` produces the two concrete wrapper types:

```zig
pub fn ObjectBase(comptime owns: bool) type {
    return struct {
        ptr: *c.PyObject,
        pub const is_owned = owns;
        // ...
    };
}

pub const OwnedObject = ObjectBase(true);
pub const BorrowedObject = ObjectBase(false);
pub const Object = BorrowedObject;  // borrowed view / parameter type
```

**Borrowed wrappers** (`py.Object`, `py.Bytes`, `py.List`, `py.Dict`,
`py.Tuple`, `py.Set`, `py.FrozenSet`, `py.ByteArray`, `py.AsyncGenerator`)
point to objects owned by
someone else (Python, a container, or another wrapper). They are zero-cost
views: `fromPy` produces borrowed wrappers for Python arguments, and
`list.get()`, `tuple.get()`, `dict.getItem()`, and `DictIter` entries return
borrowed wrappers. Borrowed wrappers have no callable `deinit()`; calling
`deinit()` on one is a compile error.

**Owned wrappers** (`py.OwnedObject`, `py.OwnedBytes`, `py.OwnedList`,
`py.OwnedDict`, `py.OwnedTuple`, `py.OwnedSet`, `py.OwnedFrozenSet`,
`py.OwnedByteArray`, `py.OwnedAsyncGenerator`) own a reference. You must call
`deinit()` when done, or
transfer ownership by returning the wrapper from a Python-bound function or
calling `toPyObject()` / `intoObject()`. `py.InternedName` is a separate owning
handle for interned method names; see [Interned method names and fast
calls](#interned-method-names-and-fast-calls).

### Creating Objects

```zig
// Borrow from an existing PyObject* (no refcount change)
const borrowed = py.Object.borrowed(raw_ptr);

// Take ownership of an existing PyObject* (you already own the reference)
const owned = py.OwnedObject.owned(raw_ptr);

// Create a new owned Object from a Zig value
const obj = try py.Object.from(42);
defer obj.deinit();  // You own it, so you must release it

// Get an owned reference from a borrowed view
const view = py.Object.borrowed(raw_ptr);
const owned_copy = view.incref();
defer owned_copy.deinit();
```

### Releasing ownership

```zig
// Release an owned reference
const obj = try py.Object.from("hello");
defer obj.deinit();

// Borrowed views do not own a reference and cannot be deinit'ed
const item = try list.get(0);  // py.Object (borrowed)
const value = try item.as(i64);
// No cleanup needed for item.
```

Borrowed wrappers have no callable `deinit()`; owned wrappers and
`py.InternedName` do. The same split applies to the container wrappers:
constructors such as `py.Bytes.fromSlice`,
`py.List.fromSlice`, `py.Tuple.from`, `py.Dict.init`, `py.Set.init`, and
`py.ByteArray.fromSlice` return the matching `py.Owned*` type; `fromObject`
and `borrowed` return the borrowed wrapper type.

### Converting between borrowed and owned

```zig
// Increment refcount to get an owned reference from a borrowed one
const borrowed = try list.get(0);  // py.Object
const owned = borrowed.incref();   // py.OwnedObject
defer owned.deinit();

// Consume a wrapper and get an owned Object (borrowed wrappers are incref'd)
const moved = borrowed.intoObject();  // py.OwnedObject
defer moved.deinit();

// Borrow an owned wrapper as a borrowed view without changing refcounts
const view = owned.borrow();  // py.Object
try self.setAttr("copy", view);

// toPyObject() returns an owned raw pointer (increments if borrowed)
const raw_ptr = try owned.toPyObject();  // Transfers owned reference

// toObject() returns a new owned Object without consuming the wrapper
const same = try list.toObject();
defer same.deinit();

// intoObject() consumes the wrapper and transfers ownership without incref
const bytes = try py.Bytes.fromSlice("data");  // py.OwnedBytes
return bytes.intoObject();  // py.OwnedObject
```

`toObject()` on borrowed and owned container/bytes wrappers returns a new
owned `py.OwnedObject` referencing the same object and does not consume the
source wrapper; an owned source still needs `deinit()`. `incref()` is an alias
that returns a new owned `py.OwnedObject`. `intoObject()` on any wrapper
consumes the source wrapper: an owned reference is transferred to the returned
`py.OwnedObject` without an incref, and a borrowed wrapper is incref'd. After
`intoObject()`, do not use or `deinit()` the source wrapper. `borrow()` on any
owned wrapper (and container wrappers) returns the corresponding borrowed view
without changing the refcount and without consuming the source.

### Common patterns

```zig
// Pattern 1: Create, use, release
const result = try py.Object.from(value);
defer result.deinit();
try self.setAttr("value", result);

// Pattern 2: Return ownership to Python (no defer)
fn compute(self: py.Object) !py.OwnedObject {
    const result = try py.Object.from(42);
    // Don't defer - returning owned transfers its reference to Python.
    return result;
}

// Pattern 3: Borrow from container, use without deinit
const item = try list.get(0);  // Borrowed py.Object
const value = try item.as(i64);  // Use it
// No deinit needed; borrowed wrappers cannot be deinit'ed.
```

## Ownership cheatsheet

This table summarizes reference ownership for the public wrappers and helpers.
Borrowed wrapper types have no callable `deinit()`; calling it is a compile
error. `py.OwnedObject`, the other `py.Owned*` aliases, and `py.InternedName`
are the owning types that require `deinit()`.

| API | Returns / ownership | Transfer, consume, or incref | Required cleanup |
|-----|---------------------|-----------------------------|------------------|
| `py.Object.borrowed(ptr)` | Borrowed `py.Object` | No refcount change | None (borrowed; `deinit()` is a compile error) |
| `py.OwnedObject.owned(ptr)` | Owned `py.OwnedObject` | Takes ownership of an existing reference; no incref | `deinit()` |
| `Object.incref()` / `OwnedObject.incref()` | Owned `py.OwnedObject` | Increfs | `deinit()` |
| `Object.borrow()` / `OwnedObject.borrow()` | Borrowed `py.Object` | No refcount change | None |
| `py.Object.from(value)` | Owned `py.OwnedObject` | Creates a new reference; never consumes an owned wrapper argument (increfs it) | `deinit()` |
| `Object.call(args)` | Owned `py.OwnedObject` | New reference | `deinit()` |
| `Object.callKw(args, kwargs)` | Owned `py.OwnedObject` | New reference; arguments and keyword containers are not consumed | `deinit()` |
| `Object.callMethod(name, args)` | Owned `py.OwnedObject` | New reference | `deinit()` |
| `Object.callMethodKw(name, args, kwargs)` | Owned `py.OwnedObject` | New reference; method receiver and arguments are not consumed | `deinit()` |
| `Object.callMethodObj(name, args)` | Owned `py.OwnedObject` | New reference; `name` is a `py.InternedName`, `py.Object`/`py.OwnedObject` holding a `str`, or raw `*py.c.PyObject`, borrowed and not consumed; no temporary name `str` is allocated | `deinit()` |
| `Object.callMethodObjNoArgs(name)`, `Object.callMethodObjOneArg(name, arg)` | Owned `py.OwnedObject` | Fast new-reference paths backed by `PyObject_VectorcallMethod` (or `PyObject_CallMethodObjArgs` under the Python 3.11 limited API); `name` is borrowed and `arg` is not consumed | `deinit()` |
| `py.InternedName.init(name)` | Owning `py.InternedName` handle holding one strong reference to the interned `str` | Requires the GIL; move-only handle; `borrow()` returns a borrowed `py.Object`, `incref()` returns an owned one, and `intoObject()` transfers ownership while consuming the handle | `deinit()` exactly once with the GIL held; keep long-lived handles in module state or another owning payload |
| `Object.getAttr(name)`, `Object.genericGetAttr(name)`, `Object.getAttrOrNull(name)` | Owned `py.OwnedObject` (`?OwnedObject` for `getAttrOrNull`) | New reference | `deinit()` when non-null |
| `Object.str()`, `Object.repr()` | Owned `py.OwnedObject` | New reference | `deinit()` |
| `Object.toPyObject()` (and `Owned*`/borrowed container `.toPyObject()`) | Raw `*c.PyObject` | Owned wrapper transfers its reference without incref; borrowed wrapper is incref'd so the result is an owned reference | Do not use or `deinit()` an owned wrapper after transfer; a borrowed wrapper is unchanged |
| `Object.intoObject()` (and container wrappers) | Owned `py.OwnedObject` | Consumes the wrapper: transfers an owned reference without incref, or increfs a borrowed wrapper | Source wrapper must not be used afterwards |
| `py.OwnedBytes` / `OwnedByteArray` / `OwnedList` / `OwnedDict` / `OwnedTuple` / `OwnedSet` / `OwnedFrozenSet.toObject()` | New owned `py.OwnedObject` | Increfs without consuming the source | `deinit()` the returned object; an owned source still needs `deinit()`. `py.OwnedObject` has no `toObject()`; use `incref()` |
| `py.none()`, `py.notImplemented()` | Borrowed singleton `py.Object` | No refcount change | None (borrowed) |
| `py.builtins()`, `py.typing()`, `py.dataclasses()`, `py.noneType()` | Borrowed cached `py.Object` | Per-interpreter cache reference owned by the interpreter state (`PyInterpreterState_GetDict`); no refcount change | None (borrowed); valid while the current interpreter is alive |
| `py.List.get`, `py.Tuple.get`, `py.Dict.getItem` | Borrowed `py.Object` (`?Object` for `Dict.getItem`) | No incref | None; keep the container alive |
| `py.DictIter.next()` entries | Borrowed `Entry.key` / `Entry.value` `py.Object`s | No incref; `DictIter` itself borrows the dict pointer | None; keep the dict alive while iterating; `DictIter` has no `deinit` |
| `py.Sequence.fast(obj, msg)` / `Object.fastSequence(msg)` | Owned `py.Sequence` | New reference from `PySequence_Fast` (exact list/tuple is incref'd) | `Sequence.deinit()` |
| `Sequence.get(index)` | Owned `py.OwnedObject` | New reference (`PySequence_GetItem`) | `deinit()` each item |
| `py.Iterator.fromObject(obj)` / `Object.iter()` | Owned `py.Iterator` | New reference (`PyObject_GetIter`) | `Iterator.deinit()` |
| `Iterator.next()` | Owned `?py.OwnedObject` | New reference per item (`PyIter_Next`); null at exhaustion | `deinit()` each non-null item |
| `Object.send(value)` / `py.ffi.PyIter.send(iter, value)` | `py.PyError!py.SendOutcome` (`.yielded` / `.returned`, each owning `py.OwnedObject`) | New reference in the result out-parameter (`PYGEN_NEXT` / `PYGEN_RETURN`); `value` is borrowed or converted with a temporary reference, never consumed; errors propagate as `error.PythonError` | `deinit()` the owned payload in either variant |
| `py.AsyncGenerator.fromObject(obj)` / `fromObjectOwned(obj)` | Borrowed `py.AsyncGenerator` / owned `py.OwnedAsyncGenerator` | Validates `types.AsyncGeneratorType`; `fromObject` does not incref, `fromObjectOwned` increfs | `deinit()` owned wrappers; keep source alive for borrowed wrappers |
| `AsyncGenerator.asend(value)`, `athrow(exc)`, `athrowWithTraceback(typ, value, tb)`, `aclose()`, `aiter()`, `anext()` | Owned `py.OwnedObject` awaitable/iterator | Calls the async generator's Python method; returns the resulting awaitable/iterator as a new reference; arguments are not consumed | `deinit()`; await/schedule the result with Python `asyncio` (alloconda does not run a loop) |
| `py.Bytes.fromObject`, `List.fromObject`, `Tuple.fromObject`, `Dict.fromObject`, `Set.fromObject`, `FrozenSet.fromObject`, `ByteArray.fromObject` | Borrowed wrapper | No refcount change | None; keep the source alive. `fromObjectOwned` (on Bytes/ByteArray and the owned aliases) returns an owned wrapper and must be `deinit`'ed |
| `py.List.fromSlice`/`List.from`, `Tuple.fromSlice`/`Tuple.from`, `Dict.init`/`fromEntries`, `Set.init`/`fromSlice`/`from`, `FrozenSet.init`/`fromSlice`/`from`, `Bytes.fromSlice`, `ByteArray.fromSlice` | Owned wrapper (`py.Owned*`) | Non-consuming for element wrappers; creates its own references | `deinit()` the returned wrapper; caller wrappers stay valid |
| `Set.contains`/`add`/`discard`/`clear`, `FrozenSet.contains`, `ByteArray.resize`/`appendSlice`/`clear` | Mutates or inspects container; keys/bytes are not consumed | Helper takes its own reference(s) | Caller still owns any wrapper arguments; keys are converted via `toPyNewRef` |
| `ByteArray.slice()` | Borrowed mutable `[]u8` | No refcount change | Valid until the bytearray is resized, deinit'ed, or the GIL is released |
| `Set.toSlice`, `FrozenSet.toSlice` | Owned `[]T` slice allocated with the supplied allocator | Copies elements via `fromPy` | Free with the same allocator; borrowed element views require the set to stay alive |
| Helper arguments (`Object.setAttr`, `Object.call`, `callMethod`, `List.set`, `List.append`, `Tuple.set`, `Dict.setItem`, etc.) | Void or new result; arguments are not consumed | Helper takes its own reference(s) even when the call fails | Caller still owns and must `deinit()` its wrapper if owned |
| `List.set`, `List.append`, `Tuple.set`, `Dict.setItem` | Void (mutates container) | Non-consuming; container takes its own reference(s), including on failure | Release the caller's own wrapper if owned |
| `List.setOwned(index, value)`, `Tuple.setOwned(index, value)` | Void (mutates container) | Consumes wrapper values via `intoObject()` (owned transfers without incref; borrowed incref'd once); non-wrapper values convert with a fresh reference; the reference is consumed on success and error | Do not use or `deinit()` a consumed wrapper argument afterwards; `set` remains non-consuming |
| `py.BytesView.fromObject(obj)` | Owning view (incref'd bytes reference or exported buffer view) | Increfs bytes or exports a buffer view | `deinit()` once (releases the buffer or reference) |
| `py.Buffer.fromObject(obj)` / `Buffer.init(obj)` | Exported buffer view pinning the exporter | No `Object` incref; `PyObject_GetBuffer` exports a view | `release()` once when done; slice valid until released; `Buffer` has no `deinit()` |
| `py.StrOrBytes.fromObject(obj)` | Borrowed UTF-8 slice for `str`; owning `BytesView` for bytes-like inputs | Unicode: no reference held; bytes-like: owns a `BytesView` | `deinit()` for bytes-like; safe no-op for unicode, but the source `str` must outlive the wrapper |
| `py.IoBufferedReader` / `py.IoUnbufferedReader` | Owning reader adapter over a Python binary reader (`readinto`) | `init`/`fromObject`/`py.fromPy` incref the Python object; buffered adapters also own an internal buffer (default 8 KiB or caller-provided via `initWithBuffer`) | Manual: `deinit()` once. Binding parameter: automatically cleaned up by dispatch after the call on success and error; explicit handler `deinit()` is safe and does not double-free |
| `py.IoBufferedWriter` / `py.IoUnbufferedWriter` | Owning writer adapter over a Python binary writer (`write`) | `init`/`fromObject`/`py.fromPy` incref the Python object; buffered adapters own an internal buffer; on successful binding return `IoBufferedWriter` flushes buffered bytes | Manual: `flush()` as needed and `deinit()` once. Binding parameter: auto-flushed on success and auto-cleaned on success/error; explicit handler `deinit()` is safe and does not double-free |
| `py.saveError()` / `SavedError` | Owns saved exception state after clearing the pending error | Captures the pending exception | Call `restore()` once to put it back (transfers the saved references to Python; consumed), or `discard()` once to release them; never both. Both are no-ops when nothing was saved |
| `py.clearOptional(&slot)` | Void; clears an owning optional slot | Copies the old value, sets the slot to null, then calls the old value's `deinit()` (`Py_CLEAR` order) | Slot is null afterwards; requires an owning wrapper or other type with a callable `deinit` (`?py.OwnedObject`, `?py.OwnedList`, `?py.OwnedBytes`, `?py.InternedName`, etc.); borrowed wrapper optionals are rejected at compile time; safe on null |
| `py.visit(obj, visit, arg)` / `py.visitOptional(opt, visit, arg)` | Returns the visit callback code, or 0 when the callback is null or the optional is absent | No ownership change; accepts borrowed or owned wrappers | Raw traverse-hook helpers; call for owned references only, never borrowed references |
| `py.Visitor.visit(obj)` / `visitOptional(opt)` | `bool` (`true` continues traversal, `false` when the callback failed) | No ownership change; accepts borrowed or owned wrappers | Preferred inside `fn (*State, py.Visitor) bool` traverse hooks; handles null callbacks and `null` optionals |
| `py.Visitor.visitOrError(obj)` / `visitOptionalOrError(opt)` | `py.VisitError!void` (`error.VisitFailed` when the callback failed) | No ownership change; accepts borrowed or owned wrappers | Use with `try` inside `fn (*State, py.Visitor) py.VisitError!void` hooks |
| Payload/module-state `traverse` | No ownership transfer; GC traversal callback | Supported forms: `fn (*State, py.Visitor) bool`, `fn (*State, py.Visitor) py.VisitError!void`, or raw `fn (*State, py.VisitProc, py.VisitArg) c_int` | Define together with `clear`; makes a payload type GC-tracked. Must visit every owned Python reference; never visit borrowed references |
| Payload `clear(self)` | Void; GC cleanup | Releases owned references in `Py_CLEAR` order (`py.clearOptional`); can run before `deinit()` | Must be idempotent and leave the payload safe for `deinit()`; never release borrowed references |
| Payload `deinit(self)` | Void; `tp_dealloc` cleanup | Releases remaining owned references and native resources | Must tolerate zero-initialized state and fields already nulled by `clear()`; never deinit borrowed references |

## Type conversions

Alloconda automatically converts between Zig and Python types in function
arguments and return values.

### Conversion table

| Zig Type | Python Type | Direction | Notes |
|----------|-------------|-----------|-------|
| `py.Object` | any | both | Borrowed view: `fromPy` borrows and `toPy` increfs |
| `py.OwnedObject` | any | both | Owned reference: `toPy` transfers and `fromPy` takes a new reference |
| `py.Bytes` / `py.OwnedBytes` | `bytes` | both | Borrowed / owned wrapper |
| `py.ByteArray` / `py.OwnedByteArray` | `bytearray` | both | Borrowed / owned wrapper |
| `py.List` / `py.OwnedList` | `list` | both | Borrowed / owned wrapper |
| `py.Dict` / `py.OwnedDict` | `dict` | both | Borrowed / owned wrapper |
| `py.Tuple` / `py.OwnedTuple` | `tuple` | both | Borrowed / owned wrapper |
| `py.Set` / `py.OwnedSet` | `set` | both | Borrowed / owned wrapper |
| `py.FrozenSet` / `py.OwnedFrozenSet` | `frozenset` | both | Borrowed / owned wrapper |
| `py.AsyncGenerator` / `py.OwnedAsyncGenerator` | `types.AsyncGeneratorType` | both | Borrowed / owned async generator wrapper |
| `py.Buffer` | buffer protocol | from Python | Must call `release()` |
| `py.IoBufferedReader`, `py.IoUnbufferedReader` | binary reader (`readinto`) | from Python | Owning, call-scoped adapter; buffered version has an internal buffer, unbuffered forwards directly; auto-cleaned binding parameter |
| `py.IoBufferedWriter`, `py.IoUnbufferedWriter` | binary writer (`write`) | from Python | Owning, call-scoped adapter; buffered version buffers and auto-flushes on successful return; auto-cleaned binding parameter |
| `[]const u8` | `str` (default) or `bytes` (opt-in) | from Python | Borrowed view; opt-in `bytes` requires a Python `bytes` object |
| `[:0]const u8` | `str` (default) or `bytes` (opt-in) | from Python | Null-terminated borrowed view; opt-in `bytes` requires `bytes` |
| `[]const u8`, `[]u8`, `[:0]const u8`, `[:0]u8` | `str` (default) or `bytes` (opt-in) | to Python | Creates a new `str` by default or `bytes` with `MethodOptions.bytes` / `toPyBytes` |
| Zig tuple `struct { T1, T2, ... }` | `tuple` | both | Python tuple; length and element types must match exactly |
| `[N]T` | `list` | both | Accepts any Python sequence of length `N`; returns a list |
| `[]const T`, `[]T` (`T != u8`) | `list` | to Python | Creates a list; use `py.fromPyAlloc` with an allocator in the other direction |
| named `struct { ... }` | `dict` | both | Keys are field names; missing fields use Zig defaults when present |
| `[]const T`, `[]T` (`T != u8`) | `list` | from Python | Requires `py.fromPyAlloc`; nested slices inside arrays, tuples, and structs are allocated recursively |
| `bool` | `bool` | both | |
| `i8`–`i64` | `int` | both | OverflowError if out of range |
| `u8`–`u64` | `int` | both | OverflowError if out of range |
| `f32`, `f64` | `float` | both | |
| Zig `enum` | `str` | both | Tag name via `@tagName`/`std.meta.stringToEnum`; unknown names raise `TypeError` |
| `?T` | `T` or `None` | both | Optional types map to None; omission and explicit None both become `null` |
| `py.Maybe(T)` | `T` or `None` | both | Three-state omitted-vs-explicit-`None` wrapper; see [Omitted vs explicit `None`](#omitted-vs-explicit-none) |

`Zig` enum values map to Python `str` tag names (`@tagName` on the way out,
`std.meta.stringToEnum` on the way in); unknown Python names raise `TypeError`.
Tuple literals and enum/bytes defaults in `MethodOptions.defaults` are
validated at compile time and rendered into generated stubs; see [Default
argument values](zig-api.md#default-argument-values).

### Omitted vs explicit `None`

`py.Maybe(T)` is a three-state tagged union that keeps omission separate from
an explicitly passed Python `None`:

```zig
switch (opts.server_name) {
    .unset => {},             // keyword/argument omitted
    .none => {},              // explicit Python None
    .value => |name| _ = name,
}
```

- `.unset`: not supplied. In bindings, omission without a default produces
  `.unset`; in manual conversions, a null object pointer passed to
  `py.fromPy`/`py.fromPyAlloc` produces `.unset`.
- `.none`: Python `None` supplied explicitly. This maps to `.none` even when a
  `py.Maybe(T)` parameter has `.defaults` or an options field has a Zig default.
- `.value: T`: a non-`None` value converted with the normal `fromPy` rules for
  `T`.

Helpers on `py.Maybe(T)`: `isUnset()`, `isNone()`, `get()`, `getOr(fallback)`,
`fromOptional(?T)` (null becomes `.none`), and `toOptional()` (both `.unset`
and `.none` become null). The exported `py.Unset` type and `py.unset` value
provide the standalone unset sentinel for manual code.

Binding behavior:

- Fixed parameters and options fields of type `py.Maybe(T)` without a default
  are optional-like for positional ordering and produce `.unset` when
  omitted, `.none` for explicit `None`, and `.value` for other inputs.
- A fixed `py.Maybe(T)` parameter with `.defaults` uses the default on
  omission (`py.default(null)` produces `.none`, other defaults produce
  `.value`), while explicit `None` still produces `.none`. An options field
  Zig default can be `.unset`, `.none`, or `.{ .value = ... }`; explicit
  `None` still produces `.none`.
- `py.Maybe(py.Object)` stores a borrowed `py.Object` in `.value` for any
  non-`None` object, `.none` for explicit `None`, and `.unset` for omission,
  replacing the `??py.Object` non-null default binder workaround.
- Return values convert `.unset` and `.none` to Python `None` and `.value`
  through the normal conversion for `T`. Generated stubs annotate
  `py.Maybe(T)` as `T | None`, with `= None` when no explicit default is set
  (`py.Maybe(py.Object)` renders `Any | None`).
- Manual binders can call `py.fromPy(py.Maybe(T), obj)` (and the `Bytes`/*Alloc*
  variants): a null pointer yields `.unset`, Python `None` yields `.none`, and
  any other object yields `.value`. `py.toPy(py.Maybe(T), value)` maps `.unset`
  and `.none` to Python `None` and `.value` to the converted payload.
  `py.fromPyAlloc` allocates nested payload slices normally, and `py.freePyAlloc`
  frees payload allocations held in `.value`.

Limitations:

- Existing `?T` optional types remain two-state; only `py.Maybe(T)` tracks
  omitted vs explicit `None`.
- `py.Maybe(T)` is a Zig-side conversion shape, not a Python runtime sentinel
  object; Python stubs can only express it as `T | None`.
- The payload type `T` is normally non-optional. `py.Maybe(?T)` is accepted,
  but explicit `None` is still classified as `.none` and only non-`None`
  values become `.value`.
- Variadic capture parameters (`*args`/`**kwargs`) and fixed-arity dunder slot
  parameters retain their existing types and do not use `py.Maybe(T)`.
- `py.Maybe(T)` fields/parameters work with positional-or-keyword options
  (`MethodOptions.options_positional = true`); see
  [Struct-based options parameters](zig-api.md#struct-based-options-parameters).

### Opt-in `bytes` mapping for byte slices

By default `[]const u8`, `[]u8`, `[:0]const u8`, and `[:0]u8` map to Python
`str` exactly as before. To map those byte-slice types to Python `bytes`
instead, opt in per binding with `MethodOptions.bytes = true`:

```zig
fn echoBytes(data: []const u8) []const u8 {
    return data;
}

const echo_bytes = py.function(echoBytes, .{ .bytes = true });
```

With `.bytes = true`, the binding converts byte slices in parameters, return
values, byte-slice string defaults, nested tuple/array/struct fields,
options-struct fields, and generated stub annotations as `bytes` instead of
`str`. Python
`bytes` inputs are required for byte-slice parameters in this mode (and `str`
inputs raise `TypeError`); `str` remains the default when `.bytes` is omitted.
Mutable slice parameters still require `py.fromPyAlloc`/`py.fromPyAllocBytes`
in the handler because they cannot borrow mutable Zig memory from Python.

The flag is available on functions, methods, class methods, static methods,
`__init__`, `__new__`, `__call__`, options-parameter bindings, and fixed-arity
dunder slots. Property handlers opt in on their `py.method` options, just like
`.returns` (`.get = py.method(getter, .{ .bytes = true })`). The generated stub
for the example above is `def echo_bytes(arg0: bytes, /) -> bytes: ...`.

For conversions outside a binding, use the public companion helpers:

- `py.fromPyBytes(T, obj)` converts a Python object with byte slices requiring
  `bytes` instead of `str`.
- `py.fromPyAllocBytes(T, obj, allocator)` is the allocating variant for
  recursive slices and byte-slice copies.
- `py.toPyBytes(T, value)` converts a Zig value with byte slices becoming
  Python `bytes`.

`py.fromPy`, `py.fromPyAlloc`, and `py.toPy` continue to use the default `str`
mapping.

### Typed IO call-boundary adapters

`py.IoBufferedReader`, `py.IoUnbufferedReader`, `py.IoBufferedWriter`, and
`py.IoUnBufferedWriter` wrap Python binary streams as binding parameters:

```zig
fn copy(input: py.IoBufferedReader, output: py.IoBufferedWriter) py.PyError!void {
    var buf: [4096]u8 = undefined;
    while (true) {
        const chunk = try input.readAll(&buf);
        if (chunk.len == 0) break;
        try output.writeAll(chunk);
    }
}
```

These types convert from Python through `py.fromPy` and take their own
reference to the stream. When used as top-level binding parameters, method
dispatch marks them managed and releases the Python reference, buffer, and
adapter state after the call on both success and error. Auto-cleanup applies
only to these four alloconda adapter types, not to arbitrary user structs with
a `deinit` method. On a successful return, a managed `IoBufferedWriter` flushes
buffered bytes before release; a flush error propagates to Python, and on a
handler error buffered writer bytes are discarded.

Handlers may call `deinit()` explicitly (for example after `flush()`). Managed
adapters share an idempotent state with the dispatcher cleanup, so explicit
handler deinit does not double-free; do not use a wrapper after `deinit()`, and
do not retain adapters, `*std.Io` interface pointers, or borrowed buffer slices
after the binding call returns. Manual construction (`init`, `initWithBuffer`,
`fromObject`, or `fromPy` outside a binding) returns a normal owning wrapper
that must be released with `deinit()`. `init`/`fromObject` for buffered
adapters allocate the default 8 KiB internal buffer; `initWithBuffer` borrows a
caller-provided buffer for custom sizing, and the unbuffered types use no
buffer. Buffered readers may read ahead, so unconsumed prefetched bytes are
lost when the adapter is released; use the unbuffered variants when the Python
stream position must stay exact.

All adapter methods call Python (`readinto`/`write`) and require the GIL.
Underlying Python exceptions, including `OSError`, propagate unchanged through
the convenience helpers and auto-flush; raw `std.Io` interface calls return
`error.ReadFailed`/`error.WriteFailed` with the Python exception still set
(propagate with `py.reraise()`). See [IO adapters](zig-api.md#io-adapters) for
the full API.

### The toPy/fromPy contract

There are two separate ownership rules depending on where a value goes.
Parameters converted with `fromPy` arrive as borrowed wrappers
(`py.Object`, `py.List`, `py.Dict`, ...), or as owning call-scoped adapters
(`py.BytesView`, `py.StrOrBytes`, `py.Buffer`, `py.Io*`). Return values
converted with `toPy` transfer an owned wrapper's reference and incref a
borrowed wrapper's reference.

**Helper arguments are never consumed.** Passing an owned wrapper
(`py.OwnedObject`, `py.OwnedList`, `py.OwnedTuple`, `py.OwnedDict`,
`py.OwnedBytes`, etc.) to `setAttr`, `call`, `List.set`, `List.append`,
`Dict.setItem`, `Tuple.set`, or any other helper keeps your wrapper valid.
The helper takes its own reference via `toPyNewRef`, even if the operation
fails. You still own and must release your wrapper. The deliberate exceptions
are the consuming container setters `List.setOwned` / `Tuple.setOwned`, which
consume wrapper arguments with `intoObject()` semantics as documented below.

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
// Borrowed wrappers have no callable deinit().
```

**Returning to Python transfers ownership.** When a Zig function bound to Python
returns a value, the return conversion (`toPy`) hands an owned wrapper's
reference to Python, and increments a borrowed wrapper's refcount. Do not
`deinit()` an owned wrapper that you return:

```zig
fn compute(self: py.Object) !py.OwnedObject {
    const result = try py.Object.from(42);
    // Don't defer - returning an owned wrapper transfers its reference to Python.
    return result;
}
```

`py.Object.from(value)` always creates a new owned reference, even when `value`
is an owned wrapper; it never consumes its argument. `py.OwnedObject.owned(ptr)`
takes ownership of a raw pointer you already own, while
`py.Object.borrowed(ptr)` wraps one you do not own. `toPyObject()` returns a raw
pointer for return conversion (transferring an owned wrapper's reference, or
incref'ing a borrowed one), and `toObject()` on container and bytes wrappers
returns a new owned wrapper that increments the refcount without consuming the
source. `borrow()` returns a borrowed view of an owned wrapper without changing
refcounts. `intoObject()` consumes the wrapper and returns an owned
`py.OwnedObject`, transferring an owned reference without incref or incref'ing a
borrowed one.

**Important:** Helper methods never consume wrapper arguments. After passing an
owned wrapper to `setAttr`, `append`, `set`, `setItem`, or `call`, you still own
it and must call `deinit()` yourself. Only returning an owned wrapper from a
Python-bound function transfers ownership to Python.

## Tuple, array, slice, and struct conversions

In addition to scalars and wrappers, `fromPy`/`toPy` understand Zig tuple
structs, fixed arrays, non-byte slices (on return), and named structs:

- **Zig tuples <-> Python tuples.** A tuple type such as
  `struct { i64, []const u8 }` converts to and from Python `tuple`. The Python
  tuple must have exactly the same length and element types convertible by
  `fromPy`/`toPy`.
- **Fixed arrays `[N]T` <-> Python lists.** On input, any Python sequence
  (list, tuple, range, generator, etc.) is materialized with `PySequence_Fast`
  and must have length `N`; wrong lengths raise `TypeError`. On return, a fixed
  array becomes a Python `list`.
- **Slices `[]const T` / `[]T`.** A returned slice with element type other than
  `u8` becomes a Python `list`. Incoming slices need an allocator because Python
  containers do not store contiguous Zig values, so `fromPy` rejects slice
  parameter types at compile time with a pointer to `py.fromPyAlloc`.
- **Named structs <-> Python dicts.** A named struct converts to a Python
  `dict` keyed by field names in declaration order, and converts back from a
  `dict` by looking up each field name. Missing dict keys use the Zig field's
  default value when one is declared; otherwise they raise `TypeError`. Extra
  dict keys are ignored. Field values convert recursively, so structs can hold
  tuples, arrays, optionals, strings, and other structs. `comptime` fields are
  skipped. A Python `dict` (or subclass) is required; arbitrary mappings are not
  accepted.

> **`str` remains the default.** Without opting in, `[]const u8`, `[]u8`,
> `[:0]const u8`, and `[:0]u8` still map to/from Python `str`; they do **not**
> become `bytes`. Use `MethodOptions.bytes = true` on a binding (or
> `py.fromPyBytes`/`py.fromPyAllocBytes`/`py.toPyBytes` outside a binding) for
> the opt-in `bytes` mapping described above. Explicit byte wrappers
> (`py.Bytes`, `py.BytesView`, `py.StrOrBytes`, `py.Buffer`, and
> `py.ByteArray`) remain available for byte-oriented data.

```zig
const Pair = struct { i64, []const u8 };

fn transformPair(pair: Pair) Pair {
    return .{ pair[0] * 2, pair[1] };
}

fn sumArray(values: [4]i64) i64 {
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

const Point = struct {
    x: i64,
    y: i64,
    label: []const u8 = "origin",
};

fn echoPoint(point: Point) Point {
    return point;
}
```

With these bindings, `transform_pair((21, "x"))` returns `(42, "x")`,
`sum_array([1, 2, 3, 4])` returns `10`, and
`echo_point({"x": 1, "y": 2})` returns
`{"x": 1, "y": 2, "label": "origin"}`.

### Allocating slices with `fromPyAlloc`

`py.fromPyAlloc(T, obj, allocator)` is the allocator-aware companion to
`fromPy`. It is the way to accept a Zig slice parameter from a Python sequence,
and it can be called from helpers that receive a `py.Object` or from any code
holding a raw `PyObject*`:

```zig
fn sumValues(obj: py.Object) py.PyError!i64 {
    const values = try py.fromPyAlloc([]const i64, obj.ptr, py.memAllocator);
    defer py.freePyAlloc([]const i64, values, py.memAllocator);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}
```

`fromPyAlloc` supports:

- `[]const T` / `[]T` for any element type `T`: the Python input must be a
  sequence (list, tuple, range, generator, or other iterable). The returned
  slice is newly allocated and owned by the caller. Elements are converted
  recursively, so slices of slices, arrays of slices, tuples containing slices,
  and structs containing slices are all allocated in one call.
- `[]const u8` / `[]u8` and `[:0]const u8` / `[:0]u8`: by default the input
  may be a Python `str` or any bytes-like object (`bytes`, `bytearray`,
  `memoryview`), and the bytes are copied into a new allocation (UTF-8 for
  `str`). `py.fromPyAllocBytes` opts into requiring Python `bytes` for
  byte-slice fields instead.
- Fixed arrays `[N]T`, tuple structs, named structs, and optionals of the above
  recursively allocate any nested slices they contain; `None` maps to `null`
  for optionals.
- Scalars and wrapper types delegate to `fromPy`/`fromPyBytes` with the same
  byte-slice mode.

Every slice allocated by `fromPyAlloc`/`fromPyAllocBytes` must be released with
`py.freePyAlloc(T, value, allocator)` using the same `T` and allocator.
`freePyAlloc` recursively frees slices inside arrays, tuples, structs, and
optionals and releases owned wrappers/adapters produced during conversion.
Slice defaults used for missing struct keys are copied into allocations too, so
the same free helper applies uniformly. If conversion fails partway through,
already allocated nested slices are cleaned up before the error is returned.

```zig
const Config = struct {
    name: []const u8,
    tags: []const []const u8,
    values: [2][]const i64,
};

fn echoConfig(obj: py.Object) py.PyError!py.OwnedObject {
    const config = try py.fromPyAlloc(Config, obj.ptr, py.memAllocator);
    defer py.freePyAlloc(Config, config, py.memAllocator);
    return .{ .ptr = try py.toPy(Config, config) };
}
```

With the opt-in byte mapping, use `py.fromPyAllocBytes` for the allocating
conversion and `py.toPyBytes` for the return conversion; `freePyAlloc` is
shared by both modes.

## Set, frozenset, and bytearray wrappers

`py.Set` wraps Python `set`, `py.FrozenSet` wraps `frozenset`, and
`py.ByteArray` wraps mutable `bytearray`. Constructors return owned wrappers
(`py.OwnedSet`, `py.OwnedFrozenSet`, `py.OwnedByteArray`); `fromPy` parameters
and `fromObject` return the borrowed aliases:

```zig
var set: py.OwnedSet = try .init();
defer set.deinit();
try set.add(1);
try set.add("two");
_ = try set.contains(1);       // true
_ = try set.len();             // 2
try set.discard("two");
```

```zig
const numbers: py.OwnedSet = try .fromSlice(i64, &.{ 1, 2, 3 });
defer numbers.deinit();
const frozen: py.OwnedFrozenSet = try .from(.{ 4, "five", true });
defer frozen.deinit();
if (try frozen.contains("five")) {
    // ...
}
```

- `py.Set`: `init()`, `fromSlice`, `from` (Zig tuple literal), `len`,
  `contains`, `add`, `discard`, `clear`, `iter` (returns `py.Iterator`), and
  `toSlice` (allocates with the supplied allocator). `add`, `discard`, and
  `contains` convert their key argument with `toPyNewRef` without consuming it.
- `py.FrozenSet`: `init()`, `fromSlice`, `from`, `len`, `contains`, `iter`, and
  `toSlice`; it intentionally exposes no mutators.
- `py.ByteArray`: `fromSlice`, `fromObjectOwned` (copies from a bytes-like
  object, or increfs an existing `bytearray`), `len`, `slice` (borrowed mutable
  `[]u8`), `resize`, `appendSlice`, `clear`, and `iter`. A `slice()` view is
  valid only until the bytearray is resized, deinit'ed, or the GIL is released.

All three support the same ownership helpers as the other containers:
`borrowed`/`owned`/`fromObject`, `toPyObject`, `toObject`, `incref`,
`borrow`, `intoObject`, and `deinit` on the owned aliases. `fromPy`/`toPy`
convert borrowed wrappers on input and transfer owned wrappers on return.
`Object.isSet`, `Object.isFrozenSet`, and `Object.isByteArray` check types
(including subclasses).

```zig
fn bump(result: py.ByteArray) py.PyError!py.ByteArray {
    // `result` is a borrowed wrapper; mutating it updates the Python object.
    // Returning a borrowed wrapper increfs it for Python.
    const bytes = try result.slice();
    if (bytes.len > 0) bytes[0] +%= 1;
    try result.appendSlice("!");
    return result;
}
```

## Python memory allocators

`py.allocator` remains the default libc `malloc`/`free` allocator and
`py.arenaAllocator()` is backed by it. To route Zig allocations through
CPython's allocator domains, use:

| Allocator | CPython domain | GIL requirement |
|-----------|----------------|-----------------|
| `py.memAllocator` | `PyMem_Malloc` / `PyMem_Realloc` / `PyMem_Free` (MEM) | GIL must be held |
| `py.rawAllocator` | `PyMem_RawMalloc` / `PyMem_RawRealloc` / `PyMem_RawFree` (RAW) | No GIL required; thread-safe |
| `py.objAllocator` | `PyObject_Malloc` / `PyObject_Realloc` / `PyObject_Free` (OBJ) | GIL must be held |

`py.domainAllocator(domain)` returns the allocator for a `py.PyMemDomain`
value (`.raw`, `.mem`, or `.obj`) when the domain is selected at runtime.

Each is a `std.mem.Allocator` implementing the Zig 0.17 vtable:

- `alloc` honors the requested alignment. Requests up to `max_align_t` use the
  domain backend directly; over-aligned requests overallocate and store the
  raw pointer in a header immediately before the aligned address.
- `resize` handles in-place shrinking and reports `false` for growth; `remap`
  uses the domain realloc for normally-aligned memory and allocates/copies/frees
  for over-aligned memory. `free` recovers the domain pointer correctly.
- Allocation failures return `null` from the vtable, so Zig callers receive
  `error.OutOfMemory`. When propagated out of a Python-bound function, the
  binding layer maps that to Python `MemoryError`.
- Memory from one domain must be released through the same allocator/domain;
  never mix Python domains with libc `free` or `py.allocator`.

```zig
fn buildList() py.PyError!i64 {
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(py.memAllocator);
    for (0..100) |i| {
        try list.append(py.memAllocator, @intCast(i));
    }
    return list.items.len;
}
```

`py.rawAllocator` is the one to use inside a `py.Gil.Release` section because
it does not call back into Python in a way that requires the GIL:

```zig
fn rawWork() py.PyError!i64 {
    var release = py.Gil.release();
    defer release.deinit();
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(py.rawAllocator);
    try list.append(py.rawAllocator, 42);
    return list.items.len;
}
```

The Python allocator constants can also back a `std.heap.ArenaAllocator`:
`var arena = std.heap.ArenaAllocator.init(py.memAllocator); defer arena.deinit();`.
`py.fromPyAlloc` accepts any allocator, including `py.memAllocator`,
`py.rawAllocator`, or `py.allocator`; free with the same allocator.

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

Container helpers never consume the caller's wrappers, except for the explicit
consuming setters `py.List.setOwned` and `py.Tuple.setOwned`:

- `py.List.set`, `py.Tuple.set`, and `py.List.append` convert the value and
  store their own reference. The caller's wrapper remains valid (and must be
  released if owned), even when `set` fails.
- `py.List.setOwned(index, value)` and `py.Tuple.setOwned(index, value)` are the
  consuming variants. Wrapper values follow `intoObject()` semantics: an owned
  wrapper transfers its reference without an extra incref, while a borrowed
  wrapper is incref'd once. Non-wrapper values are converted with a fresh
  reference. CPython's `PyList_SetItem`/`PyTuple_SetItem` steal the reference
  even when the index is out of range, so the wrapper reference is consumed on
  both success and error; do not use or `deinit()` the wrapper argument
  afterwards. `set` remains non-consuming.
- `py.Dict.setItem` takes its own references for key and value; `py.Dict.getItem`
  only borrows the key.
- `py.List.fromSlice`, `py.List.from`, `py.Tuple.fromSlice`, `py.Tuple.from`, and
  `py.Dict.fromEntries` follow the same rule for wrapper elements.
- `py.List.get` / `py.Tuple.get` / `py.Dict.getItem` return borrowed references.
- `py.Sequence.get` and `py.Iterator.next` return owned references; release
  them with `deinit()`.
- `py.DictIter` yields borrowed key/value pairs.

`py.List.init(n)` preallocates `n` NULL slots for fixed-size construction: fill
every slot with `set` (or `setOwned` when transferring newly owned values)
before exposing the list to Python. To build a list by appending, start with
`py.List.init(0)` and call `append`, or construct it in one step with
`py.List.fromSlice` / `py.List.from`. `py.Tuple.init(n)` similarly preallocates
`n` NULL slots for `set` or `setOwned`.

## Class payloads holding Python references

Inline class payloads (`.withPayload(State)`) can hold owned `py.OwnedObject`
references, but construction and GC need explicit lifecycle hooks. Opt in by
adding public `init`, `deinit`, `traverse`, and/or `clear` functions to the
payload type:

```zig
const State = struct {
    child: ?py.OwnedObject = null,
    handle: ?py.OwnedObject = null,

    pub fn init(self: *State) void {
        self.* = .{};
    }

    pub fn deinit(self: *State) void {
        // Safe on zero-initialized state, on fields already cleared by
        // clear(), and after clear() has run.
        py.clearOptional(&self.child);
        py.clearOptional(&self.handle);
    }

    pub fn traverse(self: *State, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.child) and
            visitor.visitOptional(self.handle);
    }

    pub fn clear(self: *State) void {
        // Py_CLEAR order: null each slot before dropping its reference.
        py.clearOptional(&self.child);
        py.clearOptional(&self.handle);
    }
};
```

`child` and `handle` are owned references. Do not store borrowed Python
objects in a payload across calls; call `.incref()` when storing an object and
release it in both `clear` and `deinit`. Keep owning payload slots typed as
`py.OwnedObject` (or another `py.Owned*` wrapper) so `py.clearOptional`,
`visitor.visitOptional`, and `deinit()` accept them. Equivalent `traverse`
forms are `fn (*State, py.Visitor) py.VisitError!void` (with
`try visitor.visitOptionalOrError(self.child)`) and the raw
`fn (*State, py.VisitProc, py.VisitArg) c_int` (with `py.visitOptional`);
all three remain supported.

### Construction and deallocation

- `PyType_GenericNew` allocates and zero-initializes the object, including the
  inline payload storage. It does not run Python `__init__` or a custom
  `__new__`.
- Python construction (`Cls(...)`) calls the `tp_new` slot. Defining `__new__`
  in the class installs that handler as `tp_new`; otherwise alloconda's default
  allocator calls `PyType_GenericNew` and, if the payload defines `init`, runs
  the payload `init` hook immediately after allocation/zeroing. Python then
  calls `__init__` if defined.
- A payload `init` and a custom `__new__` are mutually exclusive: combining
  them is a compile error. A custom `__new__` that needs a payload allocates
  with `cls.newInstance(null, null)` (which calls `PyType_GenericNew`) and
  initializes the payload itself. Payload `deinit` and GC hooks may still be
  combined with a custom `__new__`.
- `Class.new()` allocates via `PyType_GenericNew` directly and runs the payload
  `init` hook if one is defined. It does not run Python `__init__` or a custom
  `__new__` slot.
- `Class.newWithPayload(value)` also allocates via `PyType_GenericNew` directly
  and moves `value` into the zeroed payload storage. It skips the payload
  `init` hook (and a custom `__new__` slot) because the value is already
  initialized.

### Lifecycle invariants

- Hooks must be `pub`; private declarations are ignored. `init`, `deinit`,
  `traverse`, and `clear` are reserved names on payload types, and a hook with
  the wrong signature is a compile error (`fn (*Payload) void` for
  `init`/`deinit`/`clear`). Supported `traverse` signatures are
  `fn (*Payload, py.Visitor) bool`,
  `fn (*Payload, py.Visitor) py.VisitError!void`, and the raw
  `fn (*Payload, py.VisitProc, py.VisitArg) c_int`. `py.VisitProc` is the
  public alias for `c.visitproc` and `py.VisitArg` aliases `?*anyopaque`, so
  raw traverse hooks do not need to import `py.c`; `py.Visitor` is available as
  `py.Visitor` with `visit`/`visitOptional` (bool) and
  `visitOrError`/`visitOptionalOrError` (`py.VisitError!void`) methods.
- `deinit` runs during `tp_dealloc` and must release every owned reference and
  native resource left in the payload. It must tolerate a zero-initialized
  payload (for example, if construction failed before `init`) and must be
  idempotent/safe after `clear()` has nulled fields.
- `traverse` and `clear` must be provided together; defining only one is a
  compile error. Their presence makes the type GC-tracked with
  `tp_traverse`, `tp_clear`, and `tp_free`, even on Python 3.11.
- `traverse` must visit every owned Python reference stored in the payload
  using `py.Visitor` (`visitor.visit` / `visitor.visitOptional` returning
  `bool`, or `visitor.visitOrError` / `visitor.visitOptionalOrError` with
  `try`) or, in the raw hook form, `py.visit` / `py.visitOptional` and return
  the first nonzero visit result immediately. In the bool/error forms, a
  failed visit (`false` or `error.VisitFailed`) maps to a nonzero traversal
  status. Never visit borrowed references. alloconda's traversal wrapper visits
  the heap type object first, then the instance dict, then the payload hook, so
  cycles through Python subclasses collect safely.
- `clear` must release the payload's owned references and leave the payload
  safe for a later `deinit`. CPython may call `clear()` before `deinit()` when
  collecting a cycle, so `deinit` must be safe after `clear()` has cleared
  fields, and `clear` must be idempotent. Conversely, refcount-only deallocation
  never calls `clear()`, so `deinit` must release all owned references itself.
- Release owned references in `Py_CLEAR`/`Py_SETREF` order: clear or replace the
  payload field before decrementing the old reference. A reentrant `__del__`
  can otherwise re-enter the object and observe a dangling field.
  `py.clearOptional(&slot)` does this for optional owning slots
  (`?py.OwnedObject`, `?py.OwnedList`, `?py.OwnedBytes`, `?py.InternedName`, and
  other optionals whose child type is an owning wrapper or declares `deinit`;
  `?py.Object` and other borrowed wrapper optionals are rejected at compile
  time because their `deinit()` is a compile error; `?py.Buffer` does not
  qualify because `Buffer` uses `release()`).
- `py.visit(obj, visit, arg)` and `py.visitOptional(obj, visit, arg)` remain the
  raw-form helpers: they handle the null `py.VisitProc` check and call
  `visit(obj.ptr, arg)`, returning 0 when the visit function is null or the
  optional object is absent, and otherwise propagating the visit return code.
  The `py.Visitor` wrapper exposes the same traversal checks with Zig-friendly
  results for the alternate hook forms.
- A payload that owns Python references needs both `deinit` and
  `traverse`/`clear`. Defining `traverse`/`clear` without `deinit` leaks on
  ordinary deallocation because GC hooks are not called on refcount teardown.
  Defining `deinit` without `traverse`/`clear` leaves cycles hidden from GC
  (`clear` only clears instance-dict attributes, not payload fields).
- Payloads without hooks keep the existing non-GC behavior with no extra
  callbacks. Non-container payload types such as `i64` or pointers are
  supported and treated as hook-free.

### No-dict class layouts

Dict-enabled and no-dict classes have different inline payload offsets and
instance-size expectations, so payload access is layout-aware:

- On Python 3.12+, dict-enabled classes use managed-dict preheaders while
  no-dict classes omit `Py_TPFLAGS_MANAGED_DICT`; the base object size before
  payload storage is `@sizeOf(PyObject)` (16 bytes on 64-bit) for both, so
  `__basicsize__` can be equal for the same payload. Dict-enabled instances
  reserve the managed-dict preheader/values and are GC-tracked; no-dict
  instances omit that storage and are non-GC unless their payload defines
  `traverse`/`clear`. Compare `sys.getsizeof` or total allocation when measuring
  the win on 3.12+.
- On Python 3.11, dict-enabled classes store an inline dict pointer at
  `default_dict_offset` and align payload storage after it (24 bytes before
  alignment on 64-bit); no-dict classes omit `tp_dictoffset` and start payload
  storage at `@sizeOf(PyObject)` (16 bytes on 64-bit), saving 8 bytes in
  `__basicsize__` plus the runtime dictionary. ABI3 builds use the inline
  dict-pointer layout for dict-enabled classes regardless of host version
  because `Py_TPFLAGS_MANAGED_DICT` and the managed-dict GC helpers are not
  part of the limited API.
- `__basicsize__` for a no-dict class with payload is
  `alignForward(16, @alignOf(Payload)) + @sizeOf(Payload)` on 64-bit targets
  (16 bytes without a payload), plus one trailing byte in ABI3 builds targeting
  Python 3.11–3.14 that define `__del__`. ABI3 builds targeting Python 3.15+
  use `PyObject_CallFinalizerFromDealloc` and do not reserve the byte. The
  no-dict layout is stable across Python 3.11–3.15 on a given architecture, so
  size assertions such as `Token.__basicsize__ == 96` (16-byte header + 80-byte
  payload) are predictable. `sys.getsizeof` includes the 16-byte GC header for
  GC-tracked instances, so a GC-tracked no-dict class reports
  `__basicsize__ + 16` on 64-bit CPython; a non-GC no-dict class reports
  `__basicsize__`. ABI3 builds resolve `tp_free` through `PyType_GetSlot`, so
  no-dict ABI3 classes follow the same GC-tracking rule as non-ABI3 builds.
- `Class.payloadFrom`, `payloadFromOrNull`, `Class.new()`,
  `Class.newWithPayload()`, direct `*Payload` method/property/buffer receivers,
  and payload lifecycle hooks all use the class's compile-time layout.
  `py.ffi.classLayout(has_dict)`, `payloadOffsetFor`, `payloadPtrForLayout`, and
  `checkedPayloadPtrWithLayout` expose the same layout calculation for custom
  code; the older `classBaseSize` / `payloadOffset` / `payloadPtrFor` helpers
  remain the default dict-enabled layout. Payload receiver checks use
  `tp_basicsize` (or `__basicsize__` under the limited API, because no stable
  `tp_basicsize` accessor exists) and raise `TypeError` when an instance is too
  small for the payload.
- No-dict classes are GC-tracked only when their payload defines
  `traverse`/`clear` (in all builds, including ABI3); otherwise they allocate
  as plain non-GC objects. Python subclasses that define an instance dictionary
  are GC-tracked by CPython and collect cycles normally even when the no-dict
  base has no GC hooks; a subclass with `__slots__ = ()` remains dict-free and
  keeps the inherited payload offset.

See [No-dict (slots-only)
classes](zig-api.md#no-dict-slots-only-classes) for the full behavior, GC
hook interaction, and a high-volume `Token` wrapper example.

### Exact deallocation order in `module.zig`

When a GC-tracked instance is collected, CPython may first call `tp_clear`:
alloconda clears the instance dict, then calls the payload `clear` hook.
`tp_dealloc` then runs in this order:

1. On non-ABI3 builds and ABI3 builds targeting Python 3.15+,
   `PyObject_CallFinalizerFromDealloc` runs `__del__` (the finalizer) through
   the `Py_tp_finalize` slot. If it returns a negative value because the object
   was resurrected, deallocation stops here and the payload `deinit` hook does
   not run. ABI3 builds targeting Python 3.11–3.14 lack that stable-ABI
   function: they invoke the `__del__` wrapper directly unless
   `PyObject_GC_IsFinalized` reports that CPython's Python-subclass finalizer
   already ran, track manual completion in the trailing byte described above,
   and stop when the wrapper resurrected the object (`Py_REFCNT > 0`). The
   wrapper saves and restores any pending exception while it runs, so only
   exceptions raised by `__del__` itself are reported as unraisable.
2. The heap type pointer is saved; its reference is decremented only after the
   object memory is freed.
3. The object is untracked from the GC if the type is GC-tracked.
4. The instance dict is cleared (`PyObject_ClearManagedDict` on Python 3.12+;
   the inline dict reference is decref'd and its slot set to null on Python
   3.11 and ABI3 builds). No-dict classes skip this step.
5. The payload `deinit` hook runs, if defined.
6. The object memory is freed through the type's `tp_free` (`tp_free` on
   non-ABI3 builds, `PyType_GetSlot(type, Py_tp_free)` under
   `Py_LIMITED_API`; `PyObject_GC_Del` for GC types, `PyObject_Free`
   otherwise).
7. The deferred decref of the heap type object runs.

For comparison, `tp_traverse` visits the type object first, then the instance
dict, then the payload `traverse` hook.

## Module state holding Python references

Per-module state opted in with `Module.withState(State)` uses the same
reference-cleanup rules as class payloads. CPython zero-initializes the state,
so `init` should set defaults when needed; `clear`/`traverse` let the GC see
cached Python objects, and `deinit` releases them during module deallocation
(`m_free`):

```zig
const State = struct {
    cached: ?py.OwnedObject = null,

    pub fn init(self: *State, module_obj: *py.c.PyObject) py.PyError!void {
        self.* = .{};
        _ = module_obj;
    }

    pub fn traverse(self: *State, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.cached);
    }

    pub fn clear(self: *State) void {
        py.clearOptional(&self.cached);
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.cached);
    }
};

pub const MODULE = py.module("Example", .{
    .set_cached = py.function(setCached, .{
        .args = &.{"value"},
        .module_state = true,
    }),
}).withState(State);

fn setCached(state: *State, value: ?py.Object) void {
    const next: ?py.OwnedObject = if (value) |obj| obj.incref() else null;
    const old = state.cached;
    state.cached = next;
    if (old) |obj| obj.deinit();
}
```

- Cache owned references in module state with owning wrappers (`?py.OwnedObject`
  and the other `?py.Owned*` aliases, including `?py.InternedName`).
  `py.clearOptional` rejects borrowed wrapper optionals at compile time;
  borrowed `py.Object` remains the type for Python function arguments and
  transient views (the setter above increfs the borrowed argument into owned
  storage).
- Release cached references in `Py_CLEAR`/`Py_SETREF` order:
  `py.clearOptional(&slot)` nulls the slot before dropping the old reference.
- `traverse` and `clear` must be paired, and `clear` must be idempotent.
  `traverse` accepts the same three signatures as payload hooks: `bool` and
  `py.VisitError!void` hooks receiving `py.Visitor`, or the raw
  `fn (*State, py.VisitProc, py.VisitArg) c_int` form. CPython may call
  `m_clear` before `m_free`, and `m_free` also invokes `clear` before `deinit`;
  `deinit` must therefore be safe on zero-initialized, partially initialized,
  and already-cleared state. State that owns Python references needs `deinit`;
  otherwise cycles are only cleared when CPython calls `m_clear`.
- Module-level functions can receive state directly with `.module_state = true`
  (hidden first `*State` parameter), or code with a module object can use
  `py.moduleState(State, module_obj)`. See [Module state and
  cleanup](zig-api.md#module-state-and-cleanup) for hook signatures, reload
  behavior, and subinterpreter support.

## Creating containers

Use tuple literals for ergonomic container creation:

```zig
// Create a list from values (returns py.OwnedList)
const list = try py.List.from(.{1, 2, 3});
defer list.deinit();

// Create a list from a slice (returns py.OwnedList)
const from_slice = try py.List.fromSlice(i64, &.{4, 5, 6});
defer from_slice.deinit();

// Create a tuple from values (returns py.OwnedTuple)
const tuple = try py.Tuple.from(.{"hello", 42, true});
defer tuple.deinit();
```

Use the `py.Owned*` aliases when naming the result type explicitly
(`py.OwnedList`, `py.OwnedTuple`, `py.OwnedDict`, `py.OwnedSet`,
`py.OwnedFrozenSet`, `py.OwnedBytes`, `py.OwnedByteArray`).

For incremental construction, start with `List.init(0)` and append:

```zig
// Build incrementally: init(0) creates an empty list.
var list: py.OwnedList = try .init(0);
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
var fixed: py.OwnedList = try .init(2);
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
fn collect(obj: py.Object) py.PyError!py.OwnedList {
    var iter: py.Iterator = try .fromObject(obj);  // or try obj.iter()
    defer iter.deinit();
    var out: py.OwnedList = try .init(0);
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

`Object.send(value)` steps a generator, coroutine, async generator, or iterator
with `PyIter_Send`. It returns `py.SendOutcome` (`py.SendResult(py.OwnedObject)`):
`.yielded` for `PYGEN_NEXT` and `.returned` for `PYGEN_RETURN`, both owning new
references. `value` is borrowed when it is a wrapper or raw pointer and is
converted with a temporary reference otherwise; it is never consumed. Python
exceptions propagate as `error.PythonError`. The low-level
`py.ffi.PyIter.send(iter, value)` returns `py.PyError!PyIter.SendResult` with
`.kind` (`.yielded`/`.returned`) and a new-reference `.value` pointer.

`py.AsyncGenerator` (borrowed) and `py.OwnedAsyncGenerator` (owned) wrap Python
async generator objects. `Object.isAsyncGenerator()` checks
`types.AsyncGeneratorType`, and `asend(value)`, `athrow(exc)`,
`athrowWithTraceback(typ, value, tb)`, `aclose()`, `aiter()`, and `anext()` call
the Python methods and return the awaitable/iterator as an owned
`py.OwnedObject`. Alloconda does not drive the awaitable or run an event loop;
await or schedule it with Python `asyncio` from the caller.

```zig
fn nextValue(agen: py.AsyncGenerator) py.PyError!py.OwnedObject {
    return agen.asend(py.none()); // returns an awaitable; await it in Python
}
```

`Object.mappingItems()` wraps `PyMapping_Items` and returns an owned
`py.OwnedList` of `(key, value)` tuples:

```zig
fn items(obj: py.Object) py.PyError!py.OwnedList {
    return obj.mappingItems();
}
```

## Object helpers: repr, equality, isinstance, and NotImplemented

`Object.repr()` calls `PyObject_Repr` and returns an owned `py.OwnedObject`
holding the representation string. `Object.equals(other)` calls
`PyObject_RichCompareBool` with `Py_EQ` and returns a `bool`.
`Object.isAsyncGenerator()` returns whether the object is a Python async
generator (`types.AsyncGeneratorType`, resolved from the current interpreter's
cached `types` module and type reference, which are released when the
interpreter state is torn down).
`py.notImplemented()` borrows Python's `NotImplemented` singleton, similar to
`py.none()`:

```zig
const repr_obj = try value.repr();
defer repr_obj.deinit();

if (try value.equals(other)) {
    // equal according to Python's == operator
}

const not_impl = py.notImplemented();  // borrowed; do not deinit
```

### Runtime type checks

`Object.isInstance(py_type)` calls `PyObject_IsInstance` and returns a `bool`.
`py_type` is an arbitrary runtime `py.Object` holding a Python type (or a tuple
of types), so checks work with stdlib and application types as well as
Zig-defined classes:

```zig
fn isUuid(value: py.Object) py.PyError!bool {
    const uuid_mod = try py.importModule("uuid");
    defer uuid_mod.deinit();
    const uuid_type = try uuid_mod.getAttr("UUID");
    defer uuid_type.deinit();
    return value.isInstance(uuid_type);
}
```

Non-type arguments raise `TypeError` as `error.PythonError`, and exceptions from
a custom `__instancecheck__` propagate. `Class.isInstance(obj)` remains
available for Zig class wrappers and checks against the generated class type;
`Object.isInstance` is for runtime Python type objects.

### Overflow-checked integer extraction

`Object.asI64Overflow()` and `py.Long.asI64Overflow(obj)` extract a signed
64-bit value and report overflow through `py.LongOverflow` instead of raising
`OverflowError`:

```zig
const parsed = try value.asI64Overflow();
if (parsed.overflow == 0) {
    // parsed.value is the exact i64 value
} else if (parsed.overflow > 0) {
    // Python int is greater than std.math.maxInt(i64); parsed.value is -1
} else {
    // Python int is less than std.math.minInt(i64); parsed.value is -1
}
```

`py.LongOverflow` has `value: i64` and `overflow: c_int` fields. `overflow` is
0 for in-range values, positive for positive overflow, and negative for
negative overflow; overflow does not set a Python exception. Non-int inputs
raise `TypeError` as `error.PythonError`. Use `value.as(i64)` when an
`OverflowError` is preferred.

## Type annotations for object returns

`py.Object` and `py.OwnedObject` can hold any Python value, so generated stubs
render `py.Object`/`py.OwnedObject` returns and properties as `Any` by default.
When a binding returns a more specific Python type, set `.returns` in its
`MethodOptions` (or in a property getter's `py.method` options):

```zig
.token = py.method(getToken, .{ .returns = "Token" }),
.label = py.method(getLabel, .{ .returns = "str | None" }),
.token_prop = py.property(.{
    .get = py.method(getToken, .{ .returns = "Token" }),
}),
```

The string is emitted verbatim in the generated stub and has no runtime effect.
Property setters keep their derived value annotation and `-> None` return.
Module-state handlers are ordinary bindings: generated stubs omit the hidden
`*State` parameter automatically, and cached `?py.OwnedObject` returns render as
`Any | None` unless `.returns` is set.
Generated stubs do not synthesize imports or type aliases for explicit
annotations; use a built-in type, a union, or a class defined in the same stub,
or keep a hand-written `.pyi` stub for precise object graphs, imported types,
protocols, aliases, and generics. See [Type stubs](zig-api.md#type-stubs-pyi) and
[Method options](zig-api.md#method-options).

## Calling Python objects

`Object.call` and `Object.callMethod` pass positional arguments as a Zig tuple
literal and propagate Python exceptions as `error.PythonError`:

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

`Object.callKw(args, kwargs)` and `Object.callMethodKw(name, args, kwargs)` add
keyword arguments. `args` is still a tuple literal (use `.{}` for no positional
arguments). `kwargs` can be a named struct literal, a `py.Dict`/`py.OwnedDict`,
a `py.Object`/`py.OwnedObject` holding a dict, or `.{}` for no keyword
arguments:

```zig
// Keyword constructor: uuid.UUID(bytes=...)
const uuid_mod = try py.importModule("uuid");
defer uuid_mod.deinit();
const uuid_type = try uuid_mod.getAttr("UUID");
defer uuid_type.deinit();
const value = try uuid_type.callKw(.{}, .{ .bytes = raw_bytes });
defer value.deinit();

// Positional and keyword arguments: datetime.datetime(2024, 1, 2, tzinfo=...)
const datetime_mod = try py.importModule("datetime");
defer datetime_mod.deinit();
const datetime_type = try datetime_mod.getAttr("datetime");
defer datetime_type.deinit();
const moment = try datetime_type.callKw(.{ 2024, 1, 2 }, .{ .tzinfo = tzinfo });
defer moment.deinit();

// Keyword method call with a struct literal
const parts = try text.callMethodKw("split", .{}, .{ .sep = "," });
defer parts.deinit();

// Keyword method call with an existing dict wrapper
var kwargs: py.OwnedDict = try .init();
defer kwargs.deinit();
try kwargs.setItem("sep", ",");
const other = try text.callMethodKw("split", .{}, kwargs);
defer other.deinit();
```

Struct fields become Python keyword names and convert through `toPyNewRef`, so
wrapper values are never consumed. Optional (`?T`) struct fields whose value is
`null` are omitted from the keyword dict; use a `py.Dict` or a non-optional
field containing `py.none()` when an explicit `None` keyword value is required.
A `py.Dict`/`py.OwnedDict` or `py.Object`/`py.OwnedObject` passed as `kwargs` is
also not consumed, and the returned `py.OwnedObject` is owned. Invalid keyword
names, wrong argument counts,
missing methods, non-dict keyword containers, and exceptions raised by the
callable propagate as `error.PythonError` with the Python exception set. The
low-level building block is `py.ffi.PyObject.call(obj, args, kwargs)`, which
wraps `PyObject_Call` with a positional tuple and an optional keyword dict or
`null`.

### Interned method names and fast calls

`Object.callMethod(name, args)` and `Object.callMethodKw(...)` accept a Zig
string and convert it to a Python `str` for every call. On hot paths, intern
the method name once with `py.InternedName` and call through the name-object
helpers so no temporary Python `str` is allocated per call:

```zig
const State = struct {
    done_name: ?py.InternedName = null,
    set_result_name: ?py.InternedName = null,

    pub fn init(self: *State, module_obj: py.Object) py.PyError!void {
        _ = module_obj;
        self.* = .{
            .done_name = try .init("done"),
            .set_result_name = try .init("set_result"),
        };
    }

    pub fn traverse(self: *State, visit: py.VisitProc, arg: py.VisitArg) c_int {
        const rc = py.visitOptional(self.done_name, visit, arg);
        if (rc != 0) return rc;
        return py.visitOptional(self.set_result_name, visit, arg);
    }

    pub fn clear(self: *State) void {
        py.clearOptional(&self.done_name);
        py.clearOptional(&self.set_result_name);
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.done_name);
        py.clearOptional(&self.set_result_name);
    }
};

fn completeFuture(state: *State, future: py.Object, value: py.Object) !void {
    const done = state.done_name orelse return py.raise(.RuntimeError, "uninitialized state");
    const done_result = try future.callMethodObjNoArgs(&done);
    defer done_result.deinit();
    if (!(try done_result.isTrue())) {
        const set_result = state.set_result_name orelse return py.raise(.RuntimeError, "uninitialized state");
        const result = try future.callMethodObjOneArg(set_result, value);
        result.deinit();
    }
}
```

- `py.InternedName.init(name)` requires the GIL and returns an owning handle
  holding one strong reference to the interned Python `str` (`name` is a
  NUL-terminated Zig string). `deinit()` also requires the GIL and releases that
  reference. Treat the handle as move-only: do not copy it, call `deinit()`
  exactly once, and do not use it after `deinit()`.
- A handle belongs to the interpreter that created it and must not outlive that
  interpreter or be shared with another interpreter (including subinterpreters).
  Store long-lived names in module state or an owning payload that visits and
  clears them (`py.visitOptional`, `py.Visitor.visitOptional`, and
  `py.clearOptional` accept `InternedName`), or `defer` `deinit()` for a
  call-scoped name.
- `Object.callMethodObj(name, args)` accepts a `py.InternedName` (by value or
  pointer), a `py.Object`/`py.OwnedObject` holding a Python `str`, or a raw
  `*py.c.PyObject` name object. The name is borrowed and never consumed. The
  empty-argument and single-argument forms dispatch through
  `callMethodObjNoArgs` / `callMethodObjOneArg`; other arities use
  `PyObject_GetAttr` and `Object.call` without allocating a name string.
- `Object.callMethodObjNoArgs(name)` and `Object.callMethodObjOneArg(name, arg)`
  use CPython's method fast path (`PyObject_VectorcallMethod` on Python 3.12+
  and non-limited builds, with a `PyObject_CallMethodObjArgs` fallback for the
  Python 3.11 limited API). `arg` is not consumed; wrapper arguments are passed
  as borrowed pointers and other Zig values are converted with a temporary
  reference. Methods that expect keyword arguments should continue to use
  `callMethodKw`.
- All three helpers return an owned `py.OwnedObject` and propagate missing
  methods, wrong arities, non-`str` names, and exceptions from the callee as
  `error.PythonError`. `callMethod` and `callMethodKw` remain available and
  behavior-compatible; use them for one-off calls and keyword arguments.
