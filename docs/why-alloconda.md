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
`translate-c` package pinned to the `baskingspot/translate-c` GitHub fork,
links against the target's ABI, and builds the extension with the same Zig
compiler on the host.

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
  references without consuming caller wrappers, and `py.Buffer` releases its
  view explicitly. Owned and borrowed references are split into distinct
  compile-time types (`py.OwnedObject` and `py.Object`, plus `py.Owned*`
  container aliases), so `deinit()` on a borrowed wrapper is a compile error
  and missing `incref()` calls are caught at compile time. Consuming
  `List.setOwned`/`Tuple.setOwned` setters
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)) transfer
  wrapper ownership explicitly while `set` remains non-consuming.
- Extensions link against the Python C API directly; there is no async runtime,
  event loop, or background thread pool built in. Async protocol slots expose
  the CPython `__await__`/`__aiter__`/`__anext__`/`Py_am_send` surface, and
  `py.AsyncGenerator` / `Object.send()` wrap async generators and
  `PyIter_Send` without hiding an event loop. Asyncio integration stays
  explicit through normal Python calls (`get_running_loop`, `create_task`,
  `call_soon`, `call_later`, `add_reader`/`add_writer`, `Future`/`Task`); the
  decision is documented in
  [#81](https://github.com/mattrobenolt/alloconda/issues/81).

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
  submodules (`py.submodule` / `.withSubmodules`, including grandchildren)
  with `importlib.machinery.ModuleSpec` metadata, custom loaders, `__path__`,
  `__all__`/`__dir__`, finder-backed `find_spec`/`reload`, and opt-in `.lazy()`
  deferred population.
- PEP 489 multi-phase module initialization with opt-in per-module state and
  lifecycle/GC cleanup hooks (`Module.withState`, `.module_state`,
  `py.moduleState`).
- Subinterpreter support: per-interpreter class/exception type registries,
  cached Python modules (`py.builtins()`, `py.typing()`, `py.dataclasses()`,
  `py.noneType()`, and `types.AsyncGeneratorType`), and submodule runtime caches
  (definition registry, generation counter, `ModuleSpec` class, loader/finder
  types and finder instance) stored via `PyInterpreterState_GetDict`, with the
  `Py_mod_multiple_interpreters` slot advertising
  `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED` on Python 3.12+ and ABI3 builds with
  minimum 3.12+ ([#82](https://github.com/mattrobenolt/alloconda/issues/82)).
- Method signatures with default argument values (`py.default` / `.defaults`)
  including bytes, enum, and tuple literals, positional-only (`/`) and
  keyword-only (`*`) markers, `*args`/`**kwargs` capture, struct-based options
  parameters (`options_param`, keyword-only by default or positional-or-keyword
  with `.options_positional`), and the `py.Maybe(T)` / `py.Unset` sentinel for
  omitted-vs-explicit-`None` handling.
- Object call and inspection helpers: keyword calls (`Object.callKw` /
  `Object.callMethodKw`), interned method names (`py.InternedName`) with fast
  `Object.callMethodObj` / `callMethodObjNoArgs` / `callMethodObjOneArg`
  helpers, runtime type checks (`Object.isInstance`),
  overflow-checked integer extraction (`Object.asI64Overflow` /
  `py.Long.asI64Overflow`), public `py.VisitProc`/`py.VisitArg`
  traverse-hook aliases, and the higher-level `py.Visitor` API with
  `visit`/`visitOptional` and `visitOrError`/`visitOptionalOrError` helpers for
  `bool` / `py.VisitError!void` traverse hooks.
- Classes with `py.Class` and subclassable `py.BaseClass`, including `__init__`,
  `__new__`, `__del__`, `__repr__`, `__str__`, `__hash__`, equality and rich
  comparisons (`__eq__` through `__ge__`, with `?bool` for `NotImplemented`),
  attribute access hooks, descriptors, numeric and in-place operators, container
  protocol slots, iteration, async protocol slots (`__await__`, `__aiter__`,
  `__anext__`, slot-only `__send__`/`Py_am_send`), `Object.send()`/
  `PyIter_Send`, async generator wrappers (`py.AsyncGenerator`), buffer
  protocol slots (`py.buffer`), context managers,
  `__call__`, `py.property` getset descriptors, and no-dict/slots-only layouts
  (`.withNoDict()` / `.withSlots()`).
- Inline payload storage for per-instance Zig state, with typed `payloadFrom`
  accessors, `*Payload` receivers, and optional `init`/`deinit`/`traverse`/`clear`
  lifecycle and GC hooks (`py.Visitor` bool/error hooks and raw
  `py.VisitProc`/`py.VisitArg` signatures).
- Conversions for booleans, integers, floats, optional types, `py.Maybe(T)`
  three-state omitted-vs-`None` values, strings
  (`[]const u8`), Zig tuple structs, fixed arrays, returned non-byte slices,
  and named structs ↔ dicts, plus `py.fromPyAlloc` for allocator-owned slices,
  including recursive allocation of nested slices inside arrays, tuples, and
  structs with `py.freePyAlloc` for matching cleanup. Wrapper types cover
  `py.Object`, `py.Bytes`, `py.ByteArray`, `py.BytesView`, `py.StrOrBytes`,
  `py.List`, `py.Dict`, `py.Tuple`, `py.Set`, `py.FrozenSet`, `py.Sequence`,
  `py.Iterator`, `py.AsyncGenerator`, `py.Buffer`, and the typed IO adapters.
  `[]u8`/`[]const u8`
  keep their existing `str` mapping by default; `MethodOptions.bytes = true`
  (or `py.fromPyBytes`/`py.fromPyAllocBytes`/`py.toPyBytes`) opts into Python
  `bytes` mappings for byte slices and nested fields.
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
  marker. Nested submodules are rendered in the same `<module>.pyi`; explicit
  `MethodOptions.returns` annotations and built-in dunder rules
  (`__repr__`/`__str__` returning `py.Object` render `str`) cover `py.Object`
  returns and properties while hand-written `.pyi` stubs remain the escape
  hatch for precise object graphs. Stubgen behavior with hand-authored aliases,
  generics, and unions is documented under
  [#70](https://github.com/mattrobenolt/alloconda/issues/70).
- Opt-in ABI3 stable-ABI wheels (`--abi3` / `abi3 = true`, Python 3.11 minimum)
  with the stable `PyObject_CallFinalizerFromDealloc` finalizer path when
  targeting Python 3.15+, and documented inherent limited-API limitations
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).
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
- Scaffolding computes project fingerprints locally without invoking Zig
  ([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and
  `alloconda init`/`new` pin the default alloconda Zig dependency to a release
  tag or source-compatible ref
  ([#79](https://github.com/mattrobenolt/alloconda/issues/79)). When `uv` is
  used, `develop` records its build settings so the next `uv run` reuses the
  editable install
  ([#76](https://github.com/mattrobenolt/alloconda/issues/76)).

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
raw C API escapes and ergonomics gaps that have since landed in the 0.1.0 work
for keyword calls, runtime type checks, overflow-checked integer extraction,
and traverse-hook aliases
([#64](https://github.com/mattrobenolt/alloconda/issues/64),
[#65](https://github.com/mattrobenolt/alloconda/issues/65),
[#66](https://github.com/mattrobenolt/alloconda/issues/66),
[#67](https://github.com/mattrobenolt/alloconda/issues/67)), with stubgen
coexistence documentation under
[#70](https://github.com/mattrobenolt/alloconda/issues/70). Extended default
literals ([#63](https://github.com/mattrobenolt/alloconda/issues/63)),
interned names and fast method calls
([#68](https://github.com/mattrobenolt/alloconda/issues/68)), consuming
container setters ([#69](https://github.com/mattrobenolt/alloconda/issues/69)),
the higher-level `py.Visitor` traversal API
([#71](https://github.com/mattrobenolt/alloconda/issues/71)), and
positional-or-keyword options with the omitted-vs-explicit-`None`
`py.Maybe(T)` sentinel
([#72](https://github.com/mattrobenolt/alloconda/issues/72)) shipped in `0.1.1`.

## Current status and limitations

`0.1.0` shipped on 2026-12-23 with all 12 issues in the
[0.1.0 milestone](https://github.com/mattrobenolt/alloconda/milestone/4) closed
and the exit criteria met. `0.1.3` is the current release and shipped on
2026-12-30; see [0.1.3 release status](#013-release-status). `0.1.2` shipped on
2026-12-24; see [0.1.2 release status](#012-release-status). `0.1.1` shipped on
2026-12-24; see [0.1.1 release status](#011-release-status). The `0.1.x` line
is stable under the [API stability policy](stability.md): there are no breaking
changes in `0.1.x`, and breaking changes before `1.0.0` require a minor release
(`0.2.0`, `0.3.0`, ...). Reaching `1.0.0` is the longer-term stability goal. All
tracked post-0.1.2 issues shipped in `0.1.3`: async support
([#80](https://github.com/mattrobenolt/alloconda/issues/80),
[#81](https://github.com/mattrobenolt/alloconda/issues/81)) remains
protocol/plumbing only, lazy submodules/import specs
([#83](https://github.com/mattrobenolt/alloconda/issues/83)) and
subinterpreter support
([#82](https://github.com/mattrobenolt/alloconda/issues/82)) are implemented,
the ABI3 limited-API reductions
([#85](https://github.com/mattrobenolt/alloconda/issues/85)) are complete, and
Windows support was evaluated in
[#84](https://github.com/mattrobenolt/alloconda/issues/84) and deferred.
Remaining limitations are documented inherent constraints and explicit
decisions; see [Post-0.1.3 limitations and
decisions](#post-013-limitations-and-decisions).

### 0.1.3 release status

`0.1.3` is the current release and shipped on 2026-12-30 as a non-breaking
patch release under the [API stability policy](stability.md). It includes:

- Async protocol support
  ([#80](https://github.com/mattrobenolt/alloconda/issues/80),
  [#81](https://github.com/mattrobenolt/alloconda/issues/81)): `Py_am_send`
  slots, safe `PyIter_Send` and `Object.send`, async generator wrappers, and
  documented asyncio integration while keeping alloconda protocol/plumbing
  only.
- Subinterpreter support
  ([#82](https://github.com/mattrobenolt/alloconda/issues/82)):
  per-interpreter class/exception registries, cached Python modules, and
  submodule runtime caches, with `Py_mod_multiple_interpreters` emitted where
  headers expose the slot.
- Import-system-compatible submodules
  ([#83](https://github.com/mattrobenolt/alloconda/issues/83)): `ModuleSpec`
  and loader metadata, `__path__` package semantics, `__all__`/`__dir__`,
  finder-backed `find_spec`/`reload`, and opt-in `.lazy()` population.
- ABI3 limited-API reductions
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)): the stable
  finalizer path on Python 3.15+, no double `__del__` for Python subclasses on
  Python 3.11–3.14, and GC-tracking parity for no-dict classes.
- GitHub fork pinning for `translate-c` and `aro`
  ([#77](https://github.com/mattrobenolt/alloconda/issues/77)): cold builds no
  longer fetch either package from Codeberg.

### 0.1.2 release status

`0.1.2` shipped on 2026-12-24 as a non-breaking patch release under the
[API stability policy](stability.md). It includes the
operational and CLI follow-ups from the `0.1.0` new-user-experience walkthrough:
`alloconda develop` records uv build settings so the next `uv run` reuses the
editable install
([#76](https://github.com/mattrobenolt/alloconda/issues/76)), scaffold
fingerprints are computed locally without invoking Zig
([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and
`alloconda init`/`new` pin the default alloconda Zig dependency to a
release-compatible ref
([#79](https://github.com/mattrobenolt/alloconda/issues/79)).

### 0.1.1 release status

`0.1.1` shipped on 2026-12-24 as a non-breaking patch release under the
[API stability policy](stability.md). It includes the wheel `RECORD` self-entry
fix and `inspect` validation
([#75](https://github.com/mattrobenolt/alloconda/issues/75)), the macOS Python
3.13+ header translation fix
([#74](https://github.com/mattrobenolt/alloconda/issues/74)), the Zig API
reference rendered as an mdBook chapter at `/zig-docs/`, GitHub Actions
dependency caching, and the post-0.1.0 additions: extended default literals
([#63](https://github.com/mattrobenolt/alloconda/issues/63)), interned method
names and fast calls
([#68](https://github.com/mattrobenolt/alloconda/issues/68)), consuming
container setters
([#69](https://github.com/mattrobenolt/alloconda/issues/69)), `py.Visitor`
traverse hooks
([#71](https://github.com/mattrobenolt/alloconda/issues/71)), and
positional-or-keyword options with the omitted-vs-explicit-`None`
`py.Maybe(T)` sentinel
([#72](https://github.com/mattrobenolt/alloconda/issues/72)).

### 0.1.0 release status

`0.1.0` shipped on 2026-12-23, including rich type conversions
([#7](https://github.com/mattrobenolt/alloconda/issues/7)),
keyword-call helpers
([#64](https://github.com/mattrobenolt/alloconda/issues/64)),
runtime `Object.isInstance`
([#65](https://github.com/mattrobenolt/alloconda/issues/65)),
overflow-checked integer extraction
([#66](https://github.com/mattrobenolt/alloconda/issues/66)),
traverse-hook aliases
([#67](https://github.com/mattrobenolt/alloconda/issues/67)),
multi-phase module initialization and module state
([#12](https://github.com/mattrobenolt/alloconda/issues/12)),
owned/borrowed wrapper types
([#55](https://github.com/mattrobenolt/alloconda/issues/55)),
generated stub precision
([#59](https://github.com/mattrobenolt/alloconda/issues/59)), and the
stabilization/documentation tasks
([#60](https://github.com/mattrobenolt/alloconda/issues/60),
[#61](https://github.com/mattrobenolt/alloconda/issues/61),
[#62](https://github.com/mattrobenolt/alloconda/issues/62),
[#70](https://github.com/mattrobenolt/alloconda/issues/70)). The
[API stability and deprecation policy](stability.md) is documented, the package
classifier is `Development Status :: 4 - Beta`, the Python 3.11–3.15 CI matrix
and ABI3 builds were verified, and the release workflow and new-user experience
were validated for the release. See [Roadmap](roadmap.md#exit-criteria-met).

### Post-0.1.3 limitations and decisions

Subinterpreter support
([#82](https://github.com/mattrobenolt/alloconda/issues/82)) shipped in
`0.1.3`: class and custom-exception type registries, cached Python modules
(`py.builtins()`, `py.typing()`, `py.dataclasses()`, `py.noneType()`, and
`types.AsyncGeneratorType`), and submodule runtime state (definition registry,
generation counter, `ModuleSpec` class, loader/finder types, and finder
instance) now live in per-interpreter storage from
`PyInterpreterState_GetDict`, so class and exception identities, module state,
submodule specs/finder/lazy population, and cached module references are
isolated per interpreter and released when the interpreter is torn down.
Modules emit
`Py_mod_multiple_interpreters` with `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED`
when headers expose the slot/value (native Python 3.12+ and ABI3 builds with
minimum 3.12+), allowing imports in both shared-GIL and own-GIL subinterpreters
(the default `_interpreters`/`_xxsubinterpreters` configuration on Python
3.12+). Native Python 3.11 headers omit the slot, and CPython 3.11 has no
import gate so subinterpreter imports still work with per-interpreter state.
ABI3 builds with minimum 3.11 also omit the slot and are rejected by CPython
3.12+'s default own-GIL subinterpreter configuration; use `--abi3-version 3.12`
or newer to enable subinterpreter imports there. See
[Module state and cleanup](zig-api.md#module-state-and-cleanup).

All tracked post-0.1.2 issues
([#80](https://github.com/mattrobenolt/alloconda/issues/80),
[#81](https://github.com/mattrobenolt/alloconda/issues/81),
[#82](https://github.com/mattrobenolt/alloconda/issues/82),
[#83](https://github.com/mattrobenolt/alloconda/issues/83),
[#84](https://github.com/mattrobenolt/alloconda/issues/84),
[#85](https://github.com/mattrobenolt/alloconda/issues/85)) are resolved or
decided. The remaining limitations are documented inherent constraints and
explicit decisions rather than open issues:

- Windows ([#84](https://github.com/mattrobenolt/alloconda/issues/84)): not
  supported; the CLI and wheel targets cover macOS and Linux (manylinux and
  musllinux) only. Windows support was evaluated and closed as not planned;
  restoration is deferred, and the issue records the evaluation and
  requirements.
- Async scope ([#80](https://github.com/mattrobenolt/alloconda/issues/80),
  [#81](https://github.com/mattrobenolt/alloconda/issues/81)): protocol/plumbing
  only. Async generators, `Py_am_send`, and explicit asyncio integration are
  supported through normal Python calls, with no built-in event loop or async
  runtime.
- ABI3 limitations: the limited-API reductions in
  [#85](https://github.com/mattrobenolt/alloconda/issues/85) are complete: ABI3
  builds targeting Python 3.15+ use `PyObject_CallFinalizerFromDealloc`,
  Python 3.11–3.14 ABI3 builds avoid double-calling Python subclass finalizers,
  and ABI3 no-dict classes are no longer forced GC-tracked. Remaining ABI3
  caveats (direct `py.c`/`py.ffi.c` limited-API use, pre-3.15 manual finalization
  and trailing byte, inline `__dict__` layout and `__basicsize__` payload checks,
  and custom `__getstate__`/`__setstate__` for inline payload pickling in all
  builds) are inherent to the limited API and documented in
  [Packaging](build-backend.md#abi3-limitations).
- Adoption and maturity: adoption is early compared with PyO3 and maturin, and
  future post-0.1.3 priorities will be guided by feedback from users and
  downstream projects.

Operational and CLI follow-ups from the `0.1.0` new-user-experience walkthrough
are resolved: avoiding duplicate editable re-sync after `alloconda develop`
([#76](https://github.com/mattrobenolt/alloconda/issues/76)), computing scaffold
fingerprints locally without invoking Zig
([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and pinning the
scaffolded alloconda Zig dependency to a release-compatible ref
([#79](https://github.com/mattrobenolt/alloconda/issues/79)) shipped in
`0.1.2`. Removing Codeberg cold-cache fetches for `translate-c` and `aro`
([#77](https://github.com/mattrobenolt/alloconda/issues/77)) is resolved by
pinning both packages to GitHub forks in `0.1.3`.

Keep these limitations in mind when evaluating the project; if a missing
feature is a blocker, open an issue with your use case.

## How alloconda compares

This is a comparison of project shape and current scope, not a feature audit of
the latest PyO3 or maturin releases.

| Concern | PyO3 + maturin | alloconda today |
| --- | --- | --- |
| Binding mechanism | Rust attribute macros and traits | Zig comptime declarations and wrapper types |
| Build and packaging | maturin CLI, PEP 517 backend, wheel/sdist/publish workflows | alloconda CLI, PEP 517 backend; new/init/build/develop/wheel/wheel-all/sdist/publish/generate-ci/inspect/python fetch/cache; trusted publishing and token uploads |
| Cross-compilation | Supported through maturin workflows and external toolchains, including Zig via `--zig` | Built into the build path with Zig targets, translated Python headers, and fetched python-build-standalone headers |
| Argument handling | Defaults, keyword-only and positional-only parameters, and `*args`/`**kwargs` via signatures | Defaults (`py.default`/`.defaults`), `/` and `*` markers, `*args`/`**kwargs`, struct-based options parameters with opt-in positional-or-keyword fields ([#72](https://github.com/mattrobenolt/alloconda/issues/72)), and the `py.Maybe(T)`/`py.Unset` omitted-vs-`None` sentinel |
| Calling Python objects | Safe call, type, and extraction APIs throughout PyO3 | Keyword call helpers (`Object.callKw`/`callMethodKw`, [#64](https://github.com/mattrobenolt/alloconda/issues/64)), arbitrary runtime `isInstance` ([#65](https://github.com/mattrobenolt/alloconda/issues/65)), overflow-checked integer extraction ([#66](https://github.com/mattrobenolt/alloconda/issues/66)), and interned names with fast method-call helpers ([#68](https://github.com/mattrobenolt/alloconda/issues/68)) |
| Classes and memory | `#[pyclass]` types with Python GC integration | `py.Class`/`py.BaseClass`, inline payloads, no-dict/slots layouts (`.withNoDict()`/`.withSlots()`), lifecycle/GC hooks, buffer slots, Python memory-domain allocators, traverse-hook aliases (`py.VisitProc`/`py.VisitArg`, [#67](https://github.com/mattrobenolt/alloconda/issues/67)), `py.Visitor` bool/error hooks ([#71](https://github.com/mattrobenolt/alloconda/issues/71)), and consuming `setOwned` setters ([#69](https://github.com/mattrobenolt/alloconda/issues/69)) |
| Automatic type conversions | Broad built-in conversions plus ecosystem crates | Primitives, strings, optionals, tuples, fixed arrays, returned slices, struct↔dict, `py.fromPyAlloc` with recursive nested-slice allocation and `py.freePyAlloc`, opt-in `[]u8`/`[]const u8` ↔ `bytes` mappings, and explicit wrappers for common Python objects |
| Buffer and IO interop | Buffer inputs via `PyBuffer` and stream handling through Python APIs | `py.Buffer`/`py.BytesView`/`py.StrOrBytes` inputs, `py.buffer` export slots, manual `py.IoReader`/`py.IoWriter`, and typed call-boundary IO adapters |
| Submodules | Supported through PyO3 module APIs | PEP 489 multi-phase modules (`PyModuleDef_Init` + `Py_mod_exec`), opt-in module state/cleanup (`.withState`), and `py.submodule`/`.withSubmodules` with `ModuleSpec`/loader metadata, `__path__` package semantics, `__all__`/`__dir__`, finder-backed `find_spec`/`reload`, and opt-in `.lazy()` deferred population ([#83](https://github.com/mattrobenolt/alloconda/issues/83)) |
| Subinterpreters | Supported through PyO3 multi-phase modules and per-interpreter state | Per-interpreter class/exception type registries, cached Python modules, and submodule runtime caches (definition registry, generation counter, `ModuleSpec` class, loader/finder types and finder instance) via `PyInterpreterState_GetDict`; emits `Py_mod_multiple_interpreters` with `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED` on Python 3.12+ and ABI3 builds with minimum 3.12+; native 3.11 and ABI3 minimum-3.11 builds omit the slot ([#82](https://github.com/mattrobenolt/alloconda/issues/82)) |
| Async/await | Available through PyO3 async integrations | Protocol slots (`__await__`, `__aiter__`, `__anext__`), `Py_am_send`/`Object.send()`, async generator wrappers, and explicit asyncio integration; no built-in event loop or async runtime ([#80](https://github.com/mattrobenolt/alloconda/issues/80), [#81](https://github.com/mattrobenolt/alloconda/issues/81)) |
| Stable ABI (`abi3`) | Supported via PyO3's `abi3` feature | Opt-in ABI3 wheels (`--abi3`/`abi3 = true`) with a Python 3.11 minimum, the stable finalizer path on Python 3.15+, and documented inherent limited-API caveats ([#85](https://github.com/mattrobenolt/alloconda/issues/85)) |
| Stub generation | Available through ecosystem tooling | Generated `.pyi` from module/class metadata, including nested submodules, installed with `py.typed`; hand-written stubs preserved; `MethodOptions.returns` and built-in dunder annotations cover `py.Object` returns and properties, and hand-authored aliases/generics/union coexistence docs in [#70](https://github.com/mattrobenolt/alloconda/issues/70) |
| Windows | Supported | Not supported; evaluated in [#84](https://github.com/mattrobenolt/alloconda/issues/84) and restoration deferred |
| Maturity | Established, widely used | Early adoption; `0.1.x` API is stable under the [stability policy](stability.md), breaking changes before `1.0.0` require a minor release, and remaining limitations are documented above |

## Who it is for

Alloconda fits projects that are already written in Zig, or that value Zig's
cross-compilation and explicit memory model enough to adopt a younger binding
layer. It is also a reasonable fit when an extension is mostly a thin binding
over Zig code plus a handful of classes, and when the target matrix is macOS
and Linux.

It is not yet a drop-in replacement for a mature PyO3/maturin project that
needs Windows wheels
([#84](https://github.com/mattrobenolt/alloconda/issues/84)), an alloconda-owned
async runtime/event loop (alloconda supports `Py_am_send`, async generators,
and explicit asyncio integration but deliberately ships no runtime;
[#80](https://github.com/mattrobenolt/alloconda/issues/80),
[#81](https://github.com/mattrobenolt/alloconda/issues/81)), or a broad library
of automatic conversions. `0.1.3` shipped on 2026-12-30 with async protocol
support, subinterpreters, import specs and lazy submodules, ABI3 reductions,
and the GitHub fork pin for `translate-c` and `aro`
([#77](https://github.com/mattrobenolt/alloconda/issues/77)); `0.1.2` shipped on
2026-12-24 with operational and
CLI follow-ups for `alloconda develop`, local scaffold fingerprints, and
release-compatible Zig dependency pinning
([#76](https://github.com/mattrobenolt/alloconda/issues/76),
[#78](https://github.com/mattrobenolt/alloconda/issues/78),
[#79](https://github.com/mattrobenolt/alloconda/issues/79)); `0.1.1` shipped on
2026-12-24 with the RECORD and macOS header fixes, docs integration, CI
caching, and post-0.1.0 additions
including positional-or-keyword options and the omitted-vs-`None` sentinel
([#72](https://github.com/mattrobenolt/alloconda/issues/72)), on top of `0.1.0`
(2026-12-23) and its owned/borrowed wrapper types
([#55](https://github.com/mattrobenolt/alloconda/issues/55)), PEP 489
multi-phase initialization with opt-in module state/cleanup
([#12](https://github.com/mattrobenolt/alloconda/issues/12)), richer
conversions ([#7](https://github.com/mattrobenolt/alloconda/issues/7)), and
the rest of the 0.1.0 issue work. All tracked post-0.1.2 issues shipped in
`0.1.3`; the limitations above are documented inherent constraints and
decisions. The `0.1.x` API is stable under the [API stability
policy](stability.md), while breaking changes before `1.0.0` require a minor
release. The ABI3 limited-API work in
[#85](https://github.com/mattrobenolt/alloconda/issues/85) is complete;
remaining ABI3 caveats are inherent to the limited API and documented in
[Packaging](build-backend.md#abi3-limitations), and stub generation has
documented limitations. [Roadmap](roadmap.md) covers direction, and future
priorities follow feedback and issues filed in the tracker.

## Where to go next

- [Roadmap](roadmap.md): direction and milestones.
- [API stability policy](stability.md): versioning, public API, and
  deprecation process.
- [GitHub Issues](https://github.com/mattrobenolt/alloconda/issues): issue
  tracker for bug reports, feature requests, and `good first issue` items.
- [Tutorial: your first module](getting-started.md): scaffold and build a
  module.
- [Cross-compiling wheels](cross-compile.md): the target matrix workflow.
- [Writing modules](zig-api.md) and [Working with Python types](types.md): API
  guides.
- [Changelog](https://github.com/mattrobenolt/alloconda/blob/main/CHANGELOG.md):
  recent work.
