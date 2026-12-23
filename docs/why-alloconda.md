# Why alloconda

Alloconda is a Zig-first take on the workflow PyO3 and maturin established for
Rust: a binding library for the CPython C API, plus a CLI and PEP 517 build
backend that handle scaffolding, local builds, wheels, source distributions, and
publishing. PyO3 and maturin are the useful reference point because they show
what an extension toolchain needs to do. Alloconda keeps that shape and makes Zig's compiler, comptime, and
explicit memory model the foundation.

The project is useful when the extension is written in Zig, or when producing a
wheel matrix for macOS and Linux from one build host matters more than matching
the breadth of the Rust ecosystem today.

## What PyO3 and maturin established

PyO3 and maturin split the problem in two. PyO3 owns the boundary with CPython:
it turns Rust functions and types into Python callables and classes, converts
arguments and return values, maps errors to exceptions, and keeps reference
counting rules inside a safe API. maturin owns packaging: project scaffolding, a
PEP 517 build backend, editable installs, wheel and source distribution builds,
publishing, and cross-compilation workflows.

That separation is worth keeping. An extension author should spend most of
their time in their own language and write binding declarations, not CPython
boilerplate or wheel metadata. Alloconda is structured the same way:

- The Zig library defines modules and nested submodules, functions, classes,
  conversions, allocators, buffer and IO adapters, and error mapping.
- The `alloconda` CLI and `alloconda.build_backend` scaffold projects, compile
  extensions, fetch Python headers, build wheels and source distributions,
  generate type stubs, build ABI3 wheels, and publish releases.

The difference is the implementation language and what Zig's toolchain makes
possible.

## What Zig adds

### Cross-compilation is part of the compiler

Zig ships a C compiler and cross-compiles shared libraries for other targets
without needing a separate toolchain per platform. Alloconda uses that
directly. During a build, it translates `Python.h` for the target using the
official `translate-c` package, links against the target's ABI, and builds the
extension with the same Zig compiler on the host.

For wheels, `alloconda wheel-all` pairs that with python-build-standalone
headers, which it fetches and caches per target and Python version. The result
is a matrix of wheels (by default macOS arm64/x86_64 and manylinux 2_28
x86_64/aarch64, with musllinux optional) built from one machine. That removes a
class of CI problems for projects that would otherwise need a build runner or
container per platform.

This is not unique to alloconda: maturin can also cross-compile using Zig via
its `--zig` option. Alloconda's distinction is that Zig is the primary toolchain
rather than an optional backend, with target Python headers and wheel metadata
wired around it.

### Comptime instead of a macro layer

PyO3 uses Rust procedural and attribute macros (`#[pymodule]`, `#[pyfunction]`,
`#[pyclass]`) to generate bindings. Alloconda does the same kind of work with
Zig's comptime evaluation: `py.module`, `py.function`, `py.method`, and
`py.Class` are ordinary Zig declarations that inspect the bound function's
signature and select conversions at compile time.

There is no proc-macro crate and no separate binding generator: the Python C API
bindings are translated as part of the Zig build, and the user-facing bindings
are ordinary Zig values you can read at the call site. Compile errors point at
the Zig function or type that does not fit the conversion rules.

### Explicit memory, small runtime

Zig has no runtime or garbage collector. Alloconda follows that model:

- `py.allocator` is backed by libc `malloc`/`free`, and `py.arenaAllocator()`
  gives scoped temporary allocation. `py.memAllocator`, `py.rawAllocator`,
  `py.objAllocator`, and `py.domainAllocator(domain)` expose CPython's memory
  domains as `std.mem.Allocator` values.
- Class payload storage is inline bytes with typed accessors
  (`withPayload` / `payloadFrom`), not a Python dict or a separate allocation.
  `.withNoDict()` (and its `.withSlots()` alias) creates dict-free classes
  without an instance `__dict__`.
- Wrapper types carry ownership rules: container helpers take their own
  references without consuming caller wrappers, `deinit()` on a borrowed
  wrapper is a safe no-op, and `py.Buffer` releases its view explicitly.
  Splitting owned and borrowed references into distinct compile-time types is
  still open ([#55](https://github.com/mattrobenolt/alloconda/issues/55)), and
  consuming `List.setOwned`/`Tuple.setOwned` setters are post-0.1.0
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)).
- Extensions link against the Python C API directly; there is no async runtime
  or background thread pool built in. Async protocol slots expose the CPython
  `__await__`/`__aiter__`/`__anext__` surface without hiding an event loop;
  asyncio integration stays explicit through normal Python calls, and `am_send` /
  async generators are not implemented.

The library stays small enough to read. When the wrappers do not cover a C API
call, `py.ffi.c` exposes the translated CPython bindings directly.

### Zig 0.17 IO integration

Alloconda tracks Zig 0.17's standard library interfaces. `py.IoReader` and
`py.IoWriter` adapt Python binary streams (`readinto`/`write`) to Zig's
`std.Io.Reader` and `std.Io.Writer`. The typed call-boundary adapters
`py.IoBufferedReader`, `py.IoUnbufferedReader`, `py.IoBufferedWriter`, and
`py.IoUnBufferedWriter` can be used directly as binding parameters with
automatic cleanup and buffered-writer flushing. `py.BytesView` gives zero-copy
access to bytes and buffer-capable objects, `py.Buffer` exposes the buffer
protocol for input objects, and `py.buffer` installs
`bf_getbuffer`/`bf_releasebuffer` slots on alloconda classes so their instances
can be exported as buffers.

## Current capabilities

The binding library covers the common shape of a CPython extension:

- Modules with functions, instance methods, class methods, static methods,
  docstrings, named arguments, module attributes (`withAttrs`), and nested
  submodules (`py.submodule` / `.withSubmodules`, including grandchildren).
- Method signatures with default argument values (`py.default` / `.defaults`),
  positional-only (`/`) and keyword-only (`*`) markers, `*args`/`**kwargs`
  capture, and struct-based options parameters (`options_param`).
- Classes with `py.Class` and subclassable `py.BaseClass`, including `__init__`,
  `__new__`, `__del__`, `__repr__`, `__str__`, `__hash__`, equality and rich
  comparisons (`__eq__` through `__ge__`, with `?bool` for `NotImplemented`),
  attribute access hooks, descriptors, numeric and in-place operators, container
  protocol slots, iteration, async protocol slots (`__await__`, `__aiter__`,
  `__anext__`), buffer protocol slots (`py.buffer`), context managers,
  `__call__`, `py.property` getset descriptors, and no-dict/slots-only layouts
  (`.withNoDict()` / `.withSlots()`).
- Inline payload storage for per-instance Zig state, with typed `payloadFrom`
  accessors, `*Payload` receivers, and optional `init`/`deinit`/`traverse`/`clear`
  lifecycle and GC hooks.
- Conversions for booleans, integers, floats, optional types, strings
  (`[]const u8`), Zig tuple structs, fixed arrays, returned non-byte slices,
  and named structs ↔ dicts, plus `py.fromPyAlloc` for allocator-owned slices.
  Wrapper types cover `py.Object`, `py.Bytes`, `py.ByteArray`, `py.BytesView`,
  `py.StrOrBytes`, `py.List`, `py.Dict`, `py.Tuple`, `py.Set`, `py.FrozenSet`,
  `py.Sequence`, `py.Iterator`, `py.Buffer`, and the typed IO adapters.
  `[]u8`/`[]const u8` keep their existing `str` mapping; use the byte wrappers
  for byte-oriented data.
- Python memory allocators as `std.mem.Allocator` values: `py.memAllocator`,
  `py.rawAllocator`, `py.objAllocator`, and `py.domainAllocator(domain)`,
  alongside the libc-backed `py.allocator` and `py.arenaAllocator()`.
- Error handling with `py.raise`, `py.raiseFmt`, `py.raiseObject`,
  `py.raiseError` mappings, automatic mapping for common Zig errors, dynamic
  error message slices, custom exception types (`py.exception` and
  `.withExceptions`), and explicit exception saving, inspection, and clearing.
- GIL release via `py.Gil.release()` and pending-signal checks via
  `py.checkSignals()`.
- IO integration with manual `py.IoReader`/`py.IoWriter` adapters and typed
  call-boundary `py.IoBufferedReader`, `py.IoUnbufferedReader`,
  `py.IoBufferedWriter`, and `py.IoUnBufferedWriter` adapters with automatic
  cleanup and flush handling.
- Module and type lifecycle handling, including GC tracking and deallocation of
  objects created through alloconda.

The toolchain covers the full local build, distribution, and release path:

- `alloconda new`, `init`, `build`, `develop`, `wheel`, `wheel-all`, `sdist`,
  `publish`, `generate-ci`, `inspect`, `inspect-lib`, `python fetch`, and
  `cache`.
- A PEP 517 build backend for standard `uv build` and `pip` flows, including
  wheels, editable wheels, and source distributions.
- Automatic type stub generation from module metadata during `zig build`,
  installed by `build`, `develop`, `wheel`, and `wheel-all` with a `py.typed`
  marker. Nested submodules are rendered in the same `<module>.pyi`.
  `py.Object` returns and properties currently render as `Any`; generated-stub
  precision is tracked in
  [#59](https://github.com/mattrobenolt/alloconda/issues/59), and stubgen
  behavior with hand-authored aliases, generics, and unions is documented under
  [#70](https://github.com/mattrobenolt/alloconda/issues/70).
- Opt-in ABI3 stable-ABI wheels (`--abi3` / `abi3 = true`, Python 3.11 minimum)
  with documented limited-API limitations.
- `alloconda publish` building wheels and an sdist, verifying with `twine check
  --strict`, and uploading with `uv publish` or `twine upload`;
  `alloconda generate-ci` emits a pinned GitHub Actions workflow with PyPI
  trusted publishing.
- Wheel inspection and validation (`inspect`/`inspect-lib`), Python header
  fetching and caching from python-build-standalone, and wheel targets for
  macOS, manylinux, and musllinux across Python 3.11–3.15 and Zig 0.17. The
  `alloconda` CLI and build backend themselves require Python 3.14+.
- Optional `ziglang` PyPI resolution and a `uvx` fallback when a system Zig is
  not installed.

The repository's examples exercise this surface: `python/allotest` is the
canonical API test suite, `python/zigzon` exposes a ZON codec implemented in
Zig with type stubs and tests, and `python/fastproto` implements a protobuf
wire-format reader and writer with Zig-native and pure-Python `Reader`/`Writer`
implementations, plus a dataclass encode/decode layer that requires the native
extension.

The pgz consumer proof
([#49](https://github.com/mattrobenolt/alloconda/issues/49)) is complete:
pgz's binding is a standalone alloconda module on pgz main, with 51/51 tests
passing and benchmark parity. The port drove many of the capabilities above
into alloconda. Follow-up feedback from pgz dogfooding `0.0.1a9` identified
remaining raw C API escapes and ergonomics gaps, now scoped as 0.1.0 blockers
for keyword calls, runtime type checks, overflow-checked integer extraction,
and traverse-hook aliases
([#64](https://github.com/mattrobenolt/alloconda/issues/64),
[#65](https://github.com/mattrobenolt/alloconda/issues/65),
[#66](https://github.com/mattrobenolt/alloconda/issues/66),
[#67](https://github.com/mattrobenolt/alloconda/issues/67)), with stubgen
coexistence documentation under
[#70](https://github.com/mattrobenolt/alloconda/issues/70) and performance and
ergonomics follow-ups after 0.1.0
([#68](https://github.com/mattrobenolt/alloconda/issues/68),
[#69](https://github.com/mattrobenolt/alloconda/issues/69),
[#71](https://github.com/mattrobenolt/alloconda/issues/71)).

## Current gaps

Alloconda is still alpha software until `0.1.0` ships: the binding API and CLI
may still change, and the current release is a prerelease (`0.0.1a9`). Remaining
work is organized in the
[0.1.0 milestone](https://github.com/mattrobenolt/alloconda/milestone/4) and a
small set of documented post-0.1.0 issues rather than an undifferentiated
backlog.

### 0.1.0 release blockers

- Rich type conversions ([#7](https://github.com/mattrobenolt/alloconda/issues/7)):
  tuple, fixed array, slice, and struct/dict conversions and `py.fromPyAlloc`
  have landed. Remaining: opt-in `[]u8`/`[]const u8` ↔ `bytes` mappings that
  preserve the current `str` default, and recursive allocation for nested slices
  inside arrays, tuples, and structs (currently converted field by field with
  `py.fromPyAlloc`).
- Owned and borrowed types ([#55](https://github.com/mattrobenolt/alloconda/issues/55)):
  `py.Object` and container wrappers still mix borrowed and owned references in
  one type. `deinit()` on a borrowed wrapper is a safe no-op, but missing
  `incref()` calls or wrong-owner `deinit()` calls are not compile-time errors.
- Module initialization ([#12](https://github.com/mattrobenolt/alloconda/issues/12)):
  modules use single-phase initialization; multi-phase init (PEP 489) and
  subinterpreter support are not implemented. This blocker explicitly includes
  module state and cleanup for cached references, including releasing cached
  references on module teardown and subinterpreter safety. Nested submodules are
  plain module objects created eagerly during the parent's single-phase
  initialization, with no `__path__`, import specs, or lazy loading.
- Generated stub precision ([#59](https://github.com/mattrobenolt/alloconda/issues/59)):
  `py.Object` returns and properties render as `Any`, including built-in
  `__repr__`/`__str__` and `__eq__`/`__ne__` dunders that should render `str`
  and `bool`. Add an explicit annotation mechanism for `py.Object` returns and
  properties while keeping hand-written `.pyi` stubs as the escape hatch for
  precise object graphs.
- Keyword-argument call helpers ([#64](https://github.com/mattrobenolt/alloconda/issues/64)):
  pgz had to drop to `c.PyObject_Call` to call constructors with keyword
  arguments such as `UUID(bytes=...)` and `datetime(..., tzinfo=...)`. Add safe
  `Object.callKw` / `Object.callMethodKw` helpers following existing ownership
  and `PyError` conventions.
- Runtime type checks ([#65](https://github.com/mattrobenolt/alloconda/issues/65)):
  `Class.isInstance` covers Zig-defined classes, but checking arbitrary Python
  runtime types (`datetime`, `date`, `time`, `timedelta`, `UUID`, `Decimal`,
  `IPv4Address`) required a raw `c.PyObject_IsInstance` call. Add a safe
  `Object.isInstance(py_type: Object)` helper with proper error handling.
- Overflow-checked integer extraction ([#66](https://github.com/mattrobenolt/alloconda/issues/66)):
  pgz dropped to `py.ffi.PyLong.asLongLongAndOverflow` to distinguish in-range
  `i64` values from arbitrary-precision Python ints without setting or clearing
  `OverflowError`. Add a safe wrapper or tagged result that reports overflow and
  handles non-int inputs without leaking a Python exception.
- Traverse-hook aliases ([#67](https://github.com/mattrobenolt/alloconda/issues/67)):
  `c.visitproc` was the remaining reason several pgz binding modules imported
  `py.c` for `traverse()` signatures. Re-export `py.VisitProc` and
  `py.VisitArg` so payload traverse hooks do not need raw `py.c` imports.

### 0.1.0 stabilization and documentation tasks

- Supported binding forms ([#60](https://github.com/mattrobenolt/alloconda/issues/60)):
  document the `MethodOptions` table for functions, methods, class methods,
  static methods, `__init__`, `__new__`, `__call__`, properties, fixed-arity
  dunders, and options parameters, including `.py_self` restrictions.
- No-dict layout documentation ([#61](https://github.com/mattrobenolt/alloconda/issues/61)):
  document the instance-size and `__basicsize__` expectations of
  `.withNoDict()`/`.withSlots()` for high-volume wrapper classes, including GC
  tracking and inline payload interactions.
- Pinning and CI customization documentation ([#62](https://github.com/mattrobenolt/alloconda/issues/62)):
  document pinning the CLI/backend for reproducible builds and customizing the
  `alloconda generate-ci` Python, target, and ABI3 matrix.
- Stubgen coexistence documentation ([#70](https://github.com/mattrobenolt/alloconda/issues/70)):
  document how stubgen handles custom `type` aliases, `AsyncIterator`/
  `Awaitable`, unions, and hand-authored aliases/generics, how hand-written
  `.pyi` stubs coexist with generated ones and when they are expected, and how
  complex async bindings can work within `py.Object`/`Any` limitations.

### Documented gaps after 0.1.0

These are not blockers for `0.1.0`; they remain documented gaps that will be
scheduled after it ships, prioritized by adoption and feedback:

- Async support: protocol slots (`__await__`, `__aiter__`, `__anext__`)
  are implemented and asyncio integration works through normal Python calls, but
  there is no async runtime or event-loop integration, and `am_send` / async
  generators are not implemented.
- Windows: not supported; the CLI and wheel targets cover macOS and Linux
  (manylinux and musllinux) only.
- ABI3: stable-ABI wheels are opt-in with a Python 3.11 minimum, and the
  documented limited-API limitations apply to direct `py.c`/`py.ffi.c` use,
  `__del__` finalization, and pickling classes with `__del__` or inline
  payloads. See [Packaging](build-backend.md#stable-abi-abi3-wheels).
- Default-value literals: `py.default` covers `None`, boolean, integer, float,
  and string literals; bytes, enum, and tuple literal defaults
  ([#63](https://github.com/mattrobenolt/alloconda/issues/63)) are post-0.1.0
  enhancements.
- Interned names and fast method calls
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)): add
  `py.InternedName` and fast call-method helpers to avoid per-call Python
  string allocation on hot paths, with lifecycle rules and benchmarks.
- Consuming container setters
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)): add
  `List.setOwned`/`Tuple.setOwned` to transfer ownership into a container slot
  and avoid extra incref/decref pairs in tight decoding loops; `set()` remains
  non-consuming.
- Higher-level traverse-hook API
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)): add a
  `py.Visitor` wrapper or alternate Zig-friendly hook shape while keeping the
  raw signature compatible; [#67](https://github.com/mattrobenolt/alloconda/issues/67)
  is the 0.1.0 minimum.
- Adoption and maturity: adoption is early compared with PyO3 and maturin, and
  post-0.1.0 priorities will be guided by feedback from users and downstream
  projects.

Keep these gaps in mind when evaluating the project; if a missing feature is a
blocker, open an issue or comment on the existing one with your use case.

## How alloconda compares

This is a comparison of project shape and current scope, not a feature audit of
the latest PyO3 or maturin releases.

| Concern | PyO3 + maturin | alloconda today |
| --- | --- | --- |
| Binding mechanism | Rust attribute macros and traits | Zig comptime declarations and wrapper types |
| Build and packaging | maturin CLI, PEP 517 backend, wheel/sdist/publish workflows | alloconda CLI, PEP 517 backend; new/init/build/develop/wheel/wheel-all/sdist/publish/generate-ci/inspect/python fetch/cache; trusted publishing and token uploads |
| Cross-compilation | Supported through maturin workflows and external toolchains, including Zig via `--zig` | Built into the build path with Zig targets, translated Python headers, and fetched python-build-standalone headers |
| Argument handling | Defaults, keyword-only and positional-only parameters, and `*args`/`**kwargs` via signatures | Defaults (`py.default`/`.defaults`), `/` and `*` markers, `*args`/`**kwargs`, and struct-based options parameters |
| Calling Python objects | Safe call, type, and extraction APIs throughout PyO3 | Keyword call helpers ([#64](https://github.com/mattrobenolt/alloconda/issues/64)), arbitrary runtime `isInstance` ([#65](https://github.com/mattrobenolt/alloconda/issues/65)), and overflow-checked integer extraction ([#66](https://github.com/mattrobenolt/alloconda/issues/66)) are 0.1.0 blockers; interned names and fast method-call helpers ([#68](https://github.com/mattrobenolt/alloconda/issues/68)) are post-0.1.0 |
| Classes and memory | `#[pyclass]` types with Python GC integration | `py.Class`/`py.BaseClass`, inline payloads, no-dict/slots layouts (`.withNoDict()`/`.withSlots()`), lifecycle/GC hooks, buffer slots, and Python memory-domain allocators; traverse-hook aliases are a 0.1.0 blocker ([#67](https://github.com/mattrobenolt/alloconda/issues/67)), with consuming `setOwned` setters ([#69](https://github.com/mattrobenolt/alloconda/issues/69)) and a higher-level visitor ([#71](https://github.com/mattrobenolt/alloconda/issues/71)) after 0.1.0 |
| Automatic type conversions | Broad built-in conversions plus ecosystem crates | Primitives, strings, optionals, tuples, fixed arrays, returned slices, struct↔dict, `py.fromPyAlloc`, and explicit wrappers for common Python objects; opt-in byte mappings and recursive slice allocation remain in [#7](https://github.com/mattrobenolt/alloconda/issues/7) |
| Buffer and IO interop | Buffer inputs via `PyBuffer` and stream handling through Python APIs | `py.Buffer`/`py.BytesView`/`py.StrOrBytes` inputs, `py.buffer` export slots, manual `py.IoReader`/`py.IoWriter`, and typed call-boundary IO adapters |
| Submodules | Supported through PyO3 module APIs | `py.submodule`/`.withSubmodules` with eager single-phase module objects; multi-phase init, module state/cleanup, subinterpreter safety, lazy loading, and `__path__` tracked in [#12](https://github.com/mattrobenolt/alloconda/issues/12) |
| Async/await | Available through PyO3 async integrations | Protocol slots only; no async runtime, `am_send`, or async generators |
| Stable ABI (`abi3`) | Supported via PyO3's `abi3` feature | Opt-in ABI3 wheels (`--abi3`/`abi3 = true`) with a Python 3.11 minimum and documented limited-API caveats |
| Stub generation | Available through ecosystem tooling | Generated `.pyi` from module/class metadata, including nested submodules, installed with `py.typed`; hand-written stubs preserved; `py.Object` return/property precision tracked in [#59](https://github.com/mattrobenolt/alloconda/issues/59), and hand-authored aliases/generics/union coexistence docs in [#70](https://github.com/mattrobenolt/alloconda/issues/70) |
| Windows | Supported | Not supported |
| Maturity | Established, widely used | Alpha; API may change |

## Who it is for

Alloconda fits projects that are already written in Zig, or that value Zig's
cross-compilation and explicit memory model enough to adopt a younger binding
layer. It is also a reasonable fit when an extension is mostly a thin binding
over Zig code plus a handful of classes, and when the target matrix is macOS
and Linux.

It is not yet a drop-in replacement for a mature PyO3/maturin project that
needs Windows wheels, an async runtime integration (`am_send`, async
generators), multi-phase initialization or subinterpreter support, or a broad
library of automatic conversions. The
[0.1.0 milestone](https://github.com/mattrobenolt/alloconda/milestone/4)
release blockers are the owned/borrowed reference split
([#55](https://github.com/mattrobenolt/alloconda/issues/55)), multi-phase
initialization with module state/cleanup and subinterpreter safety
([#12](https://github.com/mattrobenolt/alloconda/issues/12)),
the remaining conversions ([#7](https://github.com/mattrobenolt/alloconda/issues/7)),
generated stub precision
([#59](https://github.com/mattrobenolt/alloconda/issues/59)),
keyword-call helpers ([#64](https://github.com/mattrobenolt/alloconda/issues/64)),
runtime `Object.isInstance`
([#65](https://github.com/mattrobenolt/alloconda/issues/65)),
overflow-checked integer extraction
([#66](https://github.com/mattrobenolt/alloconda/issues/66)), and traverse-hook
aliases ([#67](https://github.com/mattrobenolt/alloconda/issues/67)), alongside
stabilization and documentation tasks
([#60](https://github.com/mattrobenolt/alloconda/issues/60),
[#61](https://github.com/mattrobenolt/alloconda/issues/61),
[#62](https://github.com/mattrobenolt/alloconda/issues/62),
[#70](https://github.com/mattrobenolt/alloconda/issues/70)). The API remains
alpha until `0.1.0` ships. ABI3 and stub generation have documented
limitations, and [Roadmap](roadmap.md) covers the path to `0.1.0` and
post-0.1.0 work (such as default literals, interned names, consuming container
setters, and a higher-level traverse visitor); the issue tracker is where the
details live.

## Where to go next

- [Roadmap](roadmap.md): direction and milestones.
- [GitHub Issues](https://github.com/mattrobenolt/alloconda/issues): open work,
  including `good first issue` items.
- [Tutorial: your first module](getting-started.md): scaffold and build a
  module.
- [Cross-compiling wheels](cross-compile.md): the target matrix workflow.
- [Writing modules](zig-api.md) and [Working with Python types](types.md): API
  guides.
- [Changelog](https://github.com/mattrobenolt/alloconda/blob/main/CHANGELOG.md):
  recent work.
