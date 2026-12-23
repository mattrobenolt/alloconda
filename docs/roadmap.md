# Roadmap

This roadmap describes direction, not promises. There are no target dates.
Issues can move between milestones, change scope, or be replaced as the API and
toolchain develop; the
[issue tracker](https://github.com/mattrobenolt/alloconda/issues) is always the
source of truth.

## Current status

The Zig 0.17 toolchain and Python 3.11–3.15 extension target support are
complete:

- Python headers are translated at build time with the official `translate-c`
  package; `@cImport` is no longer used.
- Zig 0.17 is the minimum Zig version, and the examples and test matrices cover
  Python 3.11 through 3.15 extension targets. The `alloconda` CLI and build
  backend require Python 3.14+.
- The binding library covers modules and nested submodules, functions and
  methods, classes and base classes, slot methods (including async protocol
  slots), property descriptors, inline payload storage with lifecycle/GC hooks,
  no-dict/slots-only classes, buffer protocol slots, wrappers for common Python
  objects, richer conversions, Python memory allocators, error mapping, and
  typed IO adapters.
- Method call handling covers default argument values (`py.default` /
  `.defaults`), positional-only (`/`) and keyword-only (`*`) markers,
  `*args`/`**kwargs` capture, and struct-based options parameters. Classes
  support `__repr__`, `__str__`, `__hash__`, equality and rich comparisons
  returning `?bool` for `NotImplemented`, and dynamic error messages via
  `py.raise`/`py.raiseFmt`.
- GIL release (`py.Gil.release()` and `py.checkSignals()`, [#8](https://github.com/mattrobenolt/alloconda/issues/8)),
  custom exception types (`py.exception` / `.withExceptions`,
  [#24](https://github.com/mattrobenolt/alloconda/issues/24)), property
  descriptors ([#5](https://github.com/mattrobenolt/alloconda/issues/5)),
  payload lifecycle/GC hooks ([#42](https://github.com/mattrobenolt/alloconda/issues/42)),
  async protocol slots (`__await__`, `__aiter__`, `__anext__`;
  [#26](https://github.com/mattrobenolt/alloconda/issues/26)), Python memory
  allocators ([#2](https://github.com/mattrobenolt/alloconda/issues/2)),
  default arguments ([#3](https://github.com/mattrobenolt/alloconda/issues/3)),
  variadic and keyword-only arguments
  ([#4](https://github.com/mattrobenolt/alloconda/issues/4),
  [#58](https://github.com/mattrobenolt/alloconda/issues/58)), buffer protocol
  slots ([#39](https://github.com/mattrobenolt/alloconda/issues/39)), no-dict
  and slots-only classes ([#56](https://github.com/mattrobenolt/alloconda/issues/56)),
  richer conversions and wrappers (most of
  [#7](https://github.com/mattrobenolt/alloconda/issues/7)), typed IO adapters
  ([#47](https://github.com/mattrobenolt/alloconda/issues/47)), and nested
  submodules ([#27](https://github.com/mattrobenolt/alloconda/issues/27)) have
  landed.
- The CLI covers scaffolding (`init`/`new`), builds, editable installs, single
  wheels, cross-compiled wheel matrices, source distributions (`sdist`),
  publishing (`publish`/`generate-ci`), inspection with wheel validation
  (`inspect`/`inspect-lib`), Python header fetching (`python fetch`), and
  header caching (`cache`). Automatic stub generation and opt-in ABI3 builds are
  integrated into `build`, `develop`, `wheel`, and `wheel-all`.
- Stub generation ([#9](https://github.com/mattrobenolt/alloconda/issues/9)),
  opt-in ABI3 stable-ABI wheels
  ([#10](https://github.com/mattrobenolt/alloconda/issues/10)), automated PyPI
  releases from GitHub Actions
  ([#14](https://github.com/mattrobenolt/alloconda/issues/14)), publish workflow
  docs ([#11](https://github.com/mattrobenolt/alloconda/issues/11)), removal of
  Windows support ([#15](https://github.com/mattrobenolt/alloconda/issues/15)),
  `alloconda sdist` ([#54](https://github.com/mattrobenolt/alloconda/issues/54)),
  source-checkout pinning in `init`
  ([#57](https://github.com/mattrobenolt/alloconda/issues/57)), and the
  `publish`/`generate-ci`/`new` CLI commands have landed.
- `ziglang` PyPI resolution and a `uvx` fallback make it possible to build
  without a system Zig install.
- The pgz consumer proof ([#49](https://github.com/mattrobenolt/alloconda/issues/49))
  is complete: pgz's binding is now a standalone alloconda module on pgz main,
  with 51/51 tests passing and benchmark parity. The port drove many of the
  alloconda capabilities listed above. Follow-up feedback from pgz dogfooding
  `0.0.1a9` identified remaining raw C API escapes and ergonomics gaps that are
  now tracked in the `0.1.0` milestone
  ([#64](https://github.com/mattrobenolt/alloconda/issues/64),
  [#65](https://github.com/mattrobenolt/alloconda/issues/65),
  [#66](https://github.com/mattrobenolt/alloconda/issues/66),
  [#67](https://github.com/mattrobenolt/alloconda/issues/67),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)) and as
  post-0.1.0 issues
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68),
  [#69](https://github.com/mattrobenolt/alloconda/issues/69),
  [#71](https://github.com/mattrobenolt/alloconda/issues/71)).
- Windows support has been removed; the toolkit targets macOS and Linux only.

Alloconda is still alpha software: the current release is a prerelease
(`0.0.1a9`), and the API and CLI may change until `0.1.0` ships. Open work is
organized in the [0.1.0 milestone](https://github.com/mattrobenolt/alloconda/milestone/4)
and a small set of documented post-0.1.0 issues rather than an undifferentiated
backlog.

## Milestone 0.1.0

`0.1.0` is the first non-prerelease release. The earlier `0.2: Binding core
parity`, `0.3: Async and interop`, and `0.4: Toolkit and distribution`
milestones are complete and closed; their landed work is summarized above,
and remaining work is consolidated under `0.1.0`.

### Release blockers

- [#55 Split owned and borrowed object types](https://github.com/mattrobenolt/alloconda/issues/55):
  `py.Object` and container wrappers still mix borrowed and owned references in
  one type. `deinit()` on a borrowed wrapper is only a runtime no-op; missing
  `incref()` calls and wrong-owner `deinit()` calls are not compile-time errors.
- [#12 Multi-phase module init (PEP 489)](https://github.com/mattrobenolt/alloconda/issues/12):
  modules still use single-phase initialization; multi-phase initialization and
  subinterpreter support are not implemented. This blocker explicitly includes
  module state and cleanup for cached references, including releasing cached
  references on module teardown and subinterpreter safety. Nested submodules are
  plain module objects created eagerly during the parent's single-phase
  initialization, with no `__path__`, import specs, or lazy loading.
- [#7 Richer type conversions](https://github.com/mattrobenolt/alloconda/issues/7):
  tuple, fixed array, slice, and struct/dict conversions and `py.fromPyAlloc`
  have landed. Remaining: opt-in `[]u8`/`[]const u8` ↔ `bytes` mappings (keeping
  the current `str` default) and recursive allocation for nested slices inside
  arrays, tuples, and structs (currently converted field by field with
  `py.fromPyAlloc`).
- [#59 Improve generated stub precision for `py.Object` returns and built-in dunders](https://github.com/mattrobenolt/alloconda/issues/59):
  generated stubs currently emit `Any` for `py.Object` returns and properties,
  which makes them mostly unusable for typed public APIs. Built-in `__repr__`
  and `__str__` should render `str`, and `__eq__` and `__ne__` should render
  `bool`. Add an explicit annotation mechanism for `py.Object` returns and
  properties while preserving hand-written `.pyi` stubs as the escape hatch for
  precise object graphs.
- [#64 Add keyword-argument call helpers for `Object` methods](https://github.com/mattrobenolt/alloconda/issues/64):
  pgz had to drop to `c.PyObject_Call` for constructors called with keyword
  arguments such as `UUID(bytes=...)` and `datetime(..., tzinfo=...)`. Add safe
  keyword-call wrappers such as `Object.callKw` and `Object.callMethodKw` that
  follow the existing call, ownership, and `PyError` conventions so no raw
  CPython escape is needed.
- [#65 Expose `Object.isInstance` for stdlib and runtime Python types](https://github.com/mattrobenolt/alloconda/issues/65):
  `Class.isInstance` covers Zig-defined classes, but checking arbitrary runtime
  types (`datetime`, `date`, `time`, `timedelta`, `UUID`, `Decimal`,
  `IPv4Address`, and others) required a raw `c.PyObject_IsInstance` call. Add a
  safe `Object.isInstance(py_type: Object)` helper with proper error handling
  while keeping `Class.isInstance` available.
- [#66 Add overflow-checked integer extraction](https://github.com/mattrobenolt/alloconda/issues/66):
  pgz dropped to `py.ffi.PyLong.asLongLongAndOverflow` to distinguish in-range
  `i64` values from arbitrary-precision Python ints without setting or clearing
  `OverflowError`. Add a safe wrapper or tagged result that reports overflow and
  handles non-int inputs without leaking a Python exception.
- [#67 Re-export `VisitProc` and `VisitArg` for traverse hooks](https://github.com/mattrobenolt/alloconda/issues/67):
  `c.visitproc` was the remaining reason several pgz binding modules imported
  `py.c` for `traverse()` signatures. Re-export `py.VisitProc` and
  `py.VisitArg` aliases so payload traverse hooks do not need raw `py.c`
  imports.

### Stabilization and documentation tasks

- [#60 Document supported `MethodOptions` binding forms and `py_self` restrictions](https://github.com/mattrobenolt/alloconda/issues/60):
  document a supported-binding-forms table covering functions, methods, class
  methods, static methods, `__init__`, `__new__`, `__call__`, properties,
  fixed-arity dunders, and options parameters, and explicitly call out
  restrictions such as `.py_self` not being available on properties or
  fixed-arity dunders.
- [#61 Document `withNoDict` instance-size and `__basicsize__` expectations](https://github.com/mattrobenolt/alloconda/issues/61):
  document the memory-layout win for high-volume wrapper classes, including
  how the no-dict layout interacts with GC tracking and inline payloads, and
  describe `__basicsize__` expectations and supported Python behavior.
- [#62 Document release pinning and `generate-ci` matrix customization](https://github.com/mattrobenolt/alloconda/issues/62):
  document when and how to pin the `alloconda` CLI and build backend (for
  example `uvx alloconda==0.0.1a9`) for reproducible CI builds, and document
  how projects customize the generated GitHub Actions workflow's Python and
  target matrix, including ABI3 and cross targets.
- [#70 Document stubgen behavior with hand-authored aliases and generics](https://github.com/mattrobenolt/alloconda/issues/70):
  document how stub generation handles custom `type` aliases,
  `AsyncIterator`/`Awaitable`, union types, and hand-authored type
  aliases/generics, how hand-written `.pyi` stubs coexist with generated ones
  and when they are expected, and how to work within `py.Object`/`Any`
  limitations so complex async bindings do not abandon stubgen.

### Exit criteria

`0.1.0` ships when:

- All issues assigned to the
  [`0.1.0` milestone](https://github.com/mattrobenolt/alloconda/milestone/4)
  are closed, including the release blockers
  ([#55](https://github.com/mattrobenolt/alloconda/issues/55),
  [#12](https://github.com/mattrobenolt/alloconda/issues/12),
  [#7](https://github.com/mattrobenolt/alloconda/issues/7),
  [#59](https://github.com/mattrobenolt/alloconda/issues/59),
  [#64](https://github.com/mattrobenolt/alloconda/issues/64),
  [#65](https://github.com/mattrobenolt/alloconda/issues/65),
  [#66](https://github.com/mattrobenolt/alloconda/issues/66),
  [#67](https://github.com/mattrobenolt/alloconda/issues/67)) and the
  stabilization and documentation tasks
  ([#60](https://github.com/mattrobenolt/alloconda/issues/60),
  [#61](https://github.com/mattrobenolt/alloconda/issues/61),
  [#62](https://github.com/mattrobenolt/alloconda/issues/62),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)).
- The pgz feedback escape hatches are addressed: keyword calls, runtime type
  checks, overflow-checked integer extraction, and traverse-hook signatures are
  available without raw `py.c`/`py.ffi` escapes, and module state with cached
  reference cleanup is implemented and tested, including subinterpreter safety
  as scoped in [#12](https://github.com/mattrobenolt/alloconda/issues/12).
- An API stability and deprecation policy is documented, and the `alloconda`
  package classifier is moved off `Development Status :: 3 - Alpha`.
- The full Python 3.11–3.15 CI matrix is green.
- ABI3 builds are verified.
- The release workflow and a fresh new-user experience (NUX) run against the
  released `uvx alloconda` pass.

## After 0.1.0 (pre-1.0.0)

These gaps are documented but are not blockers for `0.1.0`; they will be
scheduled after it ships, with priority guided by adoption and feedback:

- Async support beyond protocol slots: there is no async runtime or event-loop
  integration, and `am_send` / async generators are not implemented.
- Windows: not supported; the toolkit targets macOS and Linux (manylinux and
  musllinux) only.
- ABI3 limitations: stable-ABI wheels are opt-in with a Python 3.11 minimum,
  and the documented limited-API limitations apply to direct `py.c`/`py.ffi.c`
  use, `__del__` finalization, and pickling classes with `__del__` or inline
  payloads. See
  [Packaging](build-backend.md#stable-abi-abi3-wheels).
- Default-value literals: `py.default` covers `None` (`null`), boolean,
  integer, float, and string literals; bytes, enum, and tuple literal defaults
  ([#63](https://github.com/mattrobenolt/alloconda/issues/63)) are post-0.1.0
  enhancements.
- Interned names and fast method calls
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)): add
  `py.InternedName` plus object call-method helpers
  (`Object.callMethodObj` and `PyObject_CallMethodNoArgs`/
  `PyObject_CallMethodOneArg`-style) to avoid allocating a temporary Python
  string on hot call paths, with lifecycle rules and benchmarks.
- Consuming container setters
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)): add
  `List.setOwned(index, obj)` and `Tuple.setOwned(index, obj)` to transfer
  ownership into a container slot and avoid the extra incref/decref of `set()`
  plus `deinit()` in tight decoding loops; `set()` remains non-consuming.
- Higher-level traverse-hook API
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)): add a
  `py.Visitor` wrapper with `visit`/`visitOptional` methods and a Zig-friendly
  result, or an alternate hook shape, while keeping the raw signature
  compatible; [#67](https://github.com/mattrobenolt/alloconda/issues/67) is the
  0.1.0 minimum.
- Adoption and feedback: adoption is early compared with PyO3 and maturin, and
  post-0.1.0 priorities will follow consumer feedback and issues.

## Tracking and contributing

Open issues use labels to separate areas: `core` for the Zig binding library,
`cli` for the CLI and build backend, `fastproto` for the protobuf example,
`documentation` for docs, and `good first issue` for smaller tasks.

See [Why alloconda](why-alloconda.md) for the current capability and gap
summary, and [Contributing](contributing.md) for development setup and the
issue and pull request templates.
