# allotest

Comprehensive test suite for alloconda, the Zig-based Python extension framework.

## Purpose

This module serves as the canonical test suite for the alloconda package. It exercises
all public alloconda APIs through Python integration tests, ensuring correct behavior
across Python versions and platforms.

## Test Organization

| File | Coverage |
|------|----------|
| `test_basic.py` | Function binding, argument parsing, type conversions |
| `test_options.py` | Struct-based `options_param` keyword arguments, defaults, and errors |
| `test_types.py` | List, Dict, Tuple, and Bytes operations |
| `test_errors.py` | All exception types and error mapping |
| `test_exceptions.py` | Custom exception registration, instances, and unregistered safety |
| `test_submodules.py` | Nested submodules, imports, metadata, and GC lifecycle |
| `test_gil.py` | GIL release guards and signal checks |
| `test_objects.py` | Object methods, attributes, callables, type checks |
| `test_classes.py` | Class definitions, self parameter, multiple classes |
| `test_properties.py` | Property descriptors (get/set/delete, read-only, write-only, delete-only, annotated getter returns) |
| `test_stubs.py` | Generated stub signatures, return annotations and overrides, nested submodules, and validity |
| `test_buffer.py` | Buffer protocol slots (`bf_getbuffer`/`bf_releasebuffer`), flags, shape/strides, release lifecycle |
| `test_nodict.py` | No-dict/slots-only classes, payload layout, subclass and GC behavior |
| `test_lifecycle.py` | Payload lifecycle hooks and GC integration |
| `test_async.py` | Async protocol slots (`__await__`, `__aiter__`, `__anext__`) |
| `test_interop.py` | Python module imports and method calls |
| `test_gc.py` | Garbage collection edge cases and stress tests |
| `test_io.py` | IO adapter wrappers |

## API Coverage

### Basic Function Binding
- Positional arguments
- Optional arguments  
- Keyword arguments
- Argument count validation

### Type Conversions
- `i64`, `f64`, `bool`
- `[]const u8` (strings)
- `py.Bytes`, `py.BytesView`, `py.Buffer`, `py.List`, `py.Dict`, `py.Tuple`
- `py.Object` / `py.OwnedObject` (borrowed and owned Python objects)
- Optional types (`?T`)

### Collection Operations
- **Bytes**: `len`, `slice`, `fromSlice`
- **BytesView**: `len`, `slice`, `isBuffer`
- **List**: `init`, `len`, `get`, `set`, `setOwned`, `append`
- **Dict**: `init`, `len`, `getItem`, `setItem`, `iter`
- **Tuple**: `len`, `get`, `set`, `setOwned`, `toTuple`

### IO Operations
- `IoReader`/`IoWriter` adapters via `readinto`/`write`
- Typed call-boundary adapters: `IoBufferedReader`, `IoUnbufferedReader`,
  `IoBufferedWriter`, `IoUnbufferedWriter` with automatic dispatch cleanup,
  writer auto-flush, handler deinit safety, buffered prefetch, custom buffers,
  error propagation, and GIL/threading coverage

### Object Operations
- `call0`, `call1`, `call2`, `callKw`
- `getAttr`, `setAttr`
- `callMethod0`, `callMethod1`, `callMethodKw`
- `py.InternedName` lifecycle and fast `callMethodObj`/`callMethodObjNoArgs`/`callMethodObjOneArg` helpers
- Type checking (`isCallable`, `isNone`, `isUnicode`, etc.)

### Error Handling
- All exception types: `BaseException`, `Exception`, `KeyboardInterrupt`,
  `TypeError`, `ValueError`, `RuntimeError`, `MemoryError`, `OverflowError`,
  `ZeroDivisionError`, `AttributeError`, `IndexError`, `KeyError`,
  `StopAsyncIteration`, `StopIteration`
- Error mapping via `raiseError`
- Custom exception definitions with `py.exception`, `Module.withExceptions`,
  `raise`, `new`, `raiseObject`, `typeObject`, and qualified exception names
- Nested modules with `py.submodule`, `Module.withSubmodules`, nested children,
  child methods/attrs/types/exceptions, `__name__`/`__package__`, import specs/
  loaders/`__path__`/`__all__`, `find_spec`/`reload`, opt-in `.lazy()` deferred
  population, and import forms (`import parent.child`, `from parent import
  child`, lazy nested imports)

### GIL and Signals
- `Gil.release()` guard with safe `restore()` / `deinit()`
- `Gil.acquire()` for native threads
- Deterministic `checkSignals()` propagation via `PyErr_SetInterrupt()`

### Classes
- Basic class definitions
- Self parameter handling
- Multiple classes per module
- Mutable state via attributes
- Properties with get/set/delete handlers
- Async protocol slots (`__await__`, `__aiter__`, `__anext__`) with `await`,
  `async for`, `aiter()`, and `anext()`
- Payload lifecycle (`init`/`deinit`) and GC (`traverse`/`clear`) hooks
- GC and reference counting
- Runtime `__module__` metadata, instance `__dict__` access, and pickle
  round-trips for stateful classes and exceptions

### Python Interop
- `importModule`
- Method calls on Python objects

## Usage

Build and test:

```bash
cd python/allotest
just build test
```

Or using the workspace justfile:

```bash
just allotest
```

Run specific test file:

```bash
pytest -v tests/test_types.py
```

Run specific test class:

```bash
pytest -v tests/test_classes.py::TestCounter
```

Run the method-call microbenchmark:

```bash
just bench
```

## Adding New Tests

When adding new alloconda features:

1. Add the Zig implementation to `src/root.zig` in the appropriate section
2. Update `allotest/_allotest.pyi` with type stubs
3. Add tests to the corresponding `tests/test_*.py` file
4. Run `just build test` to verify

## Note

This module is not intended for distribution. It exists solely for testing alloconda internals.
