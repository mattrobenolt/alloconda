# Why alloconda

Alloconda is a Zig-first take on the workflow PyO3 and maturin established for
Rust: a binding library for the CPython C API, plus a CLI and PEP 517 build
backend that handle scaffolding, local builds, and wheels. PyO3 and maturin are
the useful reference point because they show what an extension toolchain needs
to do. Alloconda keeps that shape and makes Zig's compiler, comptime, and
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

- The Zig library defines modules, functions, classes, conversions, and error
  mapping.
- The `alloconda` CLI and `alloconda.build_backend` scaffold projects, compile
  extensions, fetch Python headers, and build wheels.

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
  gives scoped temporary allocation.
- Class payload storage is inline bytes with typed accessors
  (`withPayload` / `payloadFrom`), not a Python dict or a separate allocation.
- Wrapper types make reference ownership explicit: `py.Object` is borrowed or
  owned, container helpers take their own references without consuming caller
  wrappers, and `py.Buffer` releases its view explicitly.
- Extensions link against the Python C API directly; there is no async runtime
  or background thread pool built in. Async protocol slots expose the CPython
  `__await__`/`__aiter__`/`__anext__` surface without hiding an event loop;
  asyncio integration stays explicit through normal Python calls.

The library stays small enough to read. When the wrappers do not cover a C API
call, `py.ffi.c` exposes the translated CPython bindings directly.

### Zig 0.17 IO integration

Alloconda tracks Zig 0.17's standard library interfaces. `py.IoReader` and
`py.IoWriter` adapt Python binary streams (`readinto`/`write`) to Zig's
`std.Io.Reader` and `std.Io.Writer`. `py.BytesView` gives zero-copy access to
bytes and buffer-capable objects, and `py.Buffer` exposes the buffer protocol
for input objects.

## Current capabilities

The binding library covers the common shape of a CPython extension:

- Modules with functions, instance methods, class methods, static methods,
  docstrings, named arguments, and module attributes (`withAttrs`).
- Classes with `py.Class` and subclassable `py.BaseClass`, including `__init__`,
  `__new__`, `__del__`, `__repr__`, `__str__`, `__hash__`, attribute access
  hooks, descriptors, comparisons, numeric and in-place operators, container
  protocol slots, iteration, async protocol slots (`__await__`, `__aiter__`,
  `__anext__`), context managers, `__call__`, and `py.property` getset
  descriptors ([#5](https://github.com/mattrobenolt/alloconda/issues/5),
  [#26](https://github.com/mattrobenolt/alloconda/issues/26)).
- Inline payload storage for per-instance Zig state, with typed `payloadFrom`
  accessors and optional `init`/`deinit`/`traverse`/`clear` lifecycle and GC
  hooks ([#42](https://github.com/mattrobenolt/alloconda/issues/42)).
- Conversions for booleans, integers, floats, optional types, strings
  (`[]const u8`), and wrapper types for `py.Object`, `py.Bytes`, `py.BytesView`,
  `py.List`, `py.Dict`, `py.Tuple`, and `py.Buffer`.
- Error handling with `py.raise`, `py.raiseObject`, `py.raiseError` mappings,
  automatic mapping for common Zig errors, custom exception types
  (`py.exception` and `.withExceptions`), and explicit exception inspection and
  clearing.
- GIL release via `py.Gil.release()` and pending-signal checks via
  `py.checkSignals()`.
- Module and type lifecycle handling, including GC tracking and deallocation of
  objects created through alloconda.

The toolchain covers the full local build and wheel path:

- `alloconda init`, `build`, `develop`, `wheel`, `wheel-all`, `sdist`,
  `inspect`, `inspect-lib`, `python fetch`, and `cache`.
- A PEP 517 build backend for standard `uv build` and `pip` flows.
- Python header fetching and caching from python-build-standalone.
- Wheel targets for macOS, manylinux, and musllinux, across Python 3.11–3.15
  and Zig 0.17. The `alloconda` CLI and build backend themselves require
  Python 3.14+.
- Optional `ziglang` PyPI resolution when a system Zig is not installed.

The repository's examples exercise this surface: `python/allotest` is the
canonical API test suite, `python/zigzon` exposes a ZON codec implemented in
Zig, and `python/fastproto` implements a protobuf wire-format reader and writer
with Zig-native and pure-Python `Reader`/`Writer` implementations, plus a
dataclass encode/decode layer that requires the native extension.

## Current gaps

Alloconda is alpha software, and the binding API is still filling in. The
notable gaps, with the relevant issues:

- Method definitions do not yet support default argument values
  ([#3](https://github.com/mattrobenolt/alloconda/issues/3)) or `*args`/`**kwargs`
  capture ([#4](https://github.com/mattrobenolt/alloconda/issues/4)).
- Type conversions are limited to the primitives and wrapper types listed
  above. Automatic conversion for Zig tuples, arrays, slices, and structs is
  tracked in [#7](https://github.com/mattrobenolt/alloconda/issues/7).
- Async protocol slots (`__await__`, `__aiter__`, `__anext__`) are
  implemented, but there is no async runtime or event-loop integration, and
  `am_send` / async generators are not implemented yet
  ([#26](https://github.com/mattrobenolt/alloconda/issues/26)).
- Buffer protocol slots for exposing your own objects are not implemented
  ([#39](https://github.com/mattrobenolt/alloconda/issues/39)). Consuming
  buffer-capable Python objects through `py.Buffer` is supported.
- IO helpers take `py.Object` and construct `IoReader`/`IoWriter` inside the
  binding; typed call-boundary adapters with automatic cleanup are an open
  proposal ([#47](https://github.com/mattrobenolt/alloconda/issues/47)).
- Modules are flat; nested submodules are not supported yet
  ([#27](https://github.com/mattrobenolt/alloconda/issues/27)).
- Stub generation ([#9](https://github.com/mattrobenolt/alloconda/issues/9)) and
  ABI3 wheels ([#10](https://github.com/mattrobenolt/alloconda/issues/10)) are
  not implemented yet.
- The CLI has no `publish` command; publishing uses `twine` or the documented
  GitHub Actions release workflow.
- Windows is not supported; the CLI and wheel targets cover macOS and Linux
  only.

Keep these gaps in mind when evaluating the project; if a missing feature is a
blocker, open an issue or comment on the existing one with your use case.

## How alloconda compares

This is a comparison of project shape and current scope, not a feature audit of
the latest PyO3 or maturin releases.

| Concern | PyO3 + maturin | alloconda today |
| --- | --- | --- |
| Binding mechanism | Rust attribute macros and traits | Zig comptime declarations and wrapper types |
| Build and packaging | maturin CLI, PEP 517 backend, wheel/sdist/publish workflows | alloconda CLI, PEP 517 backend; new/init/build/develop/wheel/wheel-all/sdist/inspect/publish/generate-ci; trusted publishing and token uploads |
| Cross-compilation | Supported through maturin workflows and external toolchains, including Zig via `--zig` | Built into the build path with Zig targets, translated Python headers, and fetched python-build-standalone headers |
| Automatic type conversions | Broad built-in conversions plus ecosystem crates | Primitives, strings, optionals, and explicit wrapper types; richer conversions in [#7](https://github.com/mattrobenolt/alloconda/issues/7) |
| Async/await | Available through PyO3 async integrations | Protocol slots only; no async runtime or `am_send` ([#26](https://github.com/mattrobenolt/alloconda/issues/26)) |
| Stable ABI (`abi3`) | Supported via PyO3's `abi3` feature | Not yet ([#10](https://github.com/mattrobenolt/alloconda/issues/10)) |
| Stub generation | Available through ecosystem tooling | Not yet ([#9](https://github.com/mattrobenolt/alloconda/issues/9)) |
| Windows | Supported | Not supported |
| Maturity | Established, widely used | Alpha; API may change |

## Who it is for

Alloconda fits projects that are already written in Zig, or that value Zig's
cross-compilation and explicit memory model enough to adopt a younger binding
layer. It is also a reasonable fit when an extension is mostly a thin binding
over Zig code plus a handful of classes, and when the target matrix is macOS
and Linux.

It is not yet a drop-in replacement for a mature PyO3/maturin project that
depends on stable ABI wheels, an async runtime integration, stub generation,
Windows wheels, or a broad library of automatic conversions. The roadmap tracks
the work intended to close those gaps; the issue tracker is where the details
live.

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
