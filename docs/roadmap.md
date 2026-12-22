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
- The binding library covers modules, functions, methods, classes and base
  classes, slot methods, inline payload storage, wrappers for common Python
  objects, error mapping, buffer input, and IO adapters.
- GIL release (`py.Gil.release()` and `py.checkSignals()`, [#8](https://github.com/mattrobenolt/alloconda/issues/8))
  and custom exception types (`py.exception` / `.withExceptions`,
  [#24](https://github.com/mattrobenolt/alloconda/issues/24)) are implemented.
- The CLI covers scaffolding, builds, editable installs, single wheels,
  cross-compiled wheel matrices, inspection, and Python header caching.
- `ziglang` PyPI resolution and a `uvx` fallback make it possible to build
  without a system Zig install.
- Windows support has been removed; the toolkit targets macOS and Linux only.

## Milestones

GitHub milestones use these titles and group the open work below.

### 0.2: Binding core parity

Make the everyday Python API surface expressible without dropping to the raw C
API. Goal: cover the argument handling, class features, exceptions, and type
conversions that most extension modules need.

- [#2 Implement zig Allocator interface for PyMem_*](https://github.com/mattrobenolt/alloconda/issues/2):
  expose Python's allocator domains through a Zig allocator interface.
- [#12 Multi-phase module init (PEP 489)](https://github.com/mattrobenolt/alloconda/issues/12):
  investigate multi-phase module initialization for subinterpreter
  compatibility.
- [#5 Support @property getters and setters](https://github.com/mattrobenolt/alloconda/issues/5):
  property descriptors on classes.
- [#42 Add payload lifecycle hooks and GC integration](https://github.com/mattrobenolt/alloconda/issues/42):
  optional init/deinit/traverse/clear hooks for payload-backed types that hold
  resources or Python references.
- [#3 Support default values for method arguments](https://github.com/mattrobenolt/alloconda/issues/3):
  optional parameters with defaults in binding declarations.
- [#4 Support *args and **kwargs capture](https://github.com/mattrobenolt/alloconda/issues/4):
  variadic positional and keyword arguments.
- [#7 Richer type conversions](https://github.com/mattrobenolt/alloconda/issues/7):
  broader `fromPy`/`toPy` coverage for Zig tuples, arrays, slices, structs, and
  bytes/list conversions.

GIL release ([#8](https://github.com/mattrobenolt/alloconda/issues/8)) and
custom exception types ([#24](https://github.com/mattrobenolt/alloconda/issues/24))
from this milestone have landed.

### 0.3: Async and interop

Extend the boundary beyond synchronous scalar and container calls. Goal: make
alloconda usable for I/O-facing modules and libraries with richer Python
integration.

- [#49 Proof: port the pgz Python binding to alloconda](https://github.com/mattrobenolt/alloconda/issues/49):
  incrementally port a real C-extension consumer to validate the toolkit and
  feed missing capabilities back into issues.
- [#26 Async/await support](https://github.com/mattrobenolt/alloconda/issues/26):
  async functions and awaitables.
- [#39 Buffer protocol slot support](https://github.com/mattrobenolt/alloconda/issues/39):
  expose alloconda-backed objects through `bf_getbuffer`/`bf_releasebuffer` with
  clear `Py_buffer` lifetime rules.
- [#47 Consider typed IO adapters for call boundaries](https://github.com/mattrobenolt/alloconda/issues/47):
  pass buffered and unbuffered readers and writers as typed binding parameters
  with automatic cleanup.
- [#27 Submodules / nested module structure](https://github.com/mattrobenolt/alloconda/issues/27):
  define nested modules instead of only one flat module per extension.

### 0.4: Toolkit and distribution

Round out the build, packaging, and release workflow. Goal: reduce the manual
steps between a working module and published wheels.

- [#9 Stub generation (.pyi files)](https://github.com/mattrobenolt/alloconda/issues/9):
  generate Python type stubs from Zig module definitions.
- [#10 ABI3 wheel support](https://github.com/mattrobenolt/alloconda/issues/10):
  build stable-ABI wheels for forward compatibility across Python versions.
- [#11 Expand publish workflow docs](https://github.com/mattrobenolt/alloconda/issues/11):
  document wheel publishing with `twine`, authentication, and CI examples.
- [#14 Automate PyPI releases from GitHub Actions](https://github.com/mattrobenolt/alloconda/issues/14):
  trusted-publishing workflow on release tags.

Windows support ([#15](https://github.com/mattrobenolt/alloconda/issues/15)) has
been removed.

## Tracking and contributing

Open issues use labels to separate areas: `core` for the Zig binding library,
`cli` for the CLI and build backend, `fastproto` for the protobuf example,
`documentation` for docs, and `good first issue` for smaller tasks.

See [Why alloconda](why-alloconda.md) for the current capability and gap
summary, and [Contributing](contributing.md) for development setup and the
issue and pull request templates.
