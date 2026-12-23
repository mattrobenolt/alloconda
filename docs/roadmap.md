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
  with 51/51 tests passing, zero raw `c.Py*` calls, and benchmark parity. The
  port drove many of the alloconda capabilities listed above.
- Windows support has been removed; the toolkit targets macOS and Linux only.

Alloconda remains alpha software: the API may change, and the open issues below
capture the main remaining gaps.

## Milestones

GitHub milestones use these titles and group the open work below. Most of the
work in earlier milestones has landed; the remaining open issues are listed,
with completed items noted.

### 0.2: Binding core parity

Landed: allocators ([#2](https://github.com/mattrobenolt/alloconda/issues/2)),
default arguments ([#3](https://github.com/mattrobenolt/alloconda/issues/3)),
variadic and keyword-only arguments plus struct-based options parameters
([#4](https://github.com/mattrobenolt/alloconda/issues/4),
[#58](https://github.com/mattrobenolt/alloconda/issues/58)), properties
([#5](https://github.com/mattrobenolt/alloconda/issues/5)), GIL release
([#8](https://github.com/mattrobenolt/alloconda/issues/8)), custom exceptions
([#24](https://github.com/mattrobenolt/alloconda/issues/24)), payload
lifecycle/GC hooks
([#42](https://github.com/mattrobenolt/alloconda/issues/42)), no-dict/slots
classes ([#56](https://github.com/mattrobenolt/alloconda/issues/56)), and most
of the conversion work in
[#7](https://github.com/mattrobenolt/alloconda/issues/7).

Open:

- [#7 Richer type conversions](https://github.com/mattrobenolt/alloconda/issues/7):
  tuple, fixed array, slice, and struct/dict conversions and `py.fromPyAlloc`
  have landed. Remaining: opt-in `[]u8`/`[]const u8` ↔ `bytes` mappings (keeping
  the current `str` default) and recursive allocation for nested slices inside
  arrays, tuples, and structs.
- [#12 Multi-phase module init (PEP 489)](https://github.com/mattrobenolt/alloconda/issues/12):
  investigate multi-phase module initialization for subinterpreter
  compatibility.
- [#55 Split owned and borrowed object types](https://github.com/mattrobenolt/alloconda/issues/55):
  separate compile-time owned and borrowed references; `py.Object` still mixes
  both, and `deinit()` on a borrowed wrapper is only a runtime no-op. This
  issue is not currently assigned to a milestone.

### 0.3: Async and interop

Landed: buffer protocol slots
([#39](https://github.com/mattrobenolt/alloconda/issues/39)), typed
call-boundary IO adapters
([#47](https://github.com/mattrobenolt/alloconda/issues/47)), nested
submodules ([#27](https://github.com/mattrobenolt/alloconda/issues/27)),
async protocol slots (`__await__`, `__aiter__`, `__anext__`;
[#26](https://github.com/mattrobenolt/alloconda/issues/26)), and the pgz
consumer proof
([#49](https://github.com/mattrobenolt/alloconda/issues/49)): pgz's binding
is a standalone alloconda module on pgz main with 51/51 tests passing, zero
raw `c.Py*` calls, and benchmark parity.

Open:

- Async support remains protocol slots only: there is no async runtime or event
  loop integration, and `am_send` / async generators are not implemented.

### 0.4: Toolkit and distribution

All issues assigned to this milestone have landed: stub generation
([#9](https://github.com/mattrobenolt/alloconda/issues/9)), opt-in ABI3
stable-ABI wheels ([#10](https://github.com/mattrobenolt/alloconda/issues/10)),
publish workflow docs
([#11](https://github.com/mattrobenolt/alloconda/issues/11)), automated PyPI
releases from GitHub Actions
([#14](https://github.com/mattrobenolt/alloconda/issues/14)), and removal of
Windows support ([#15](https://github.com/mattrobenolt/alloconda/issues/15)).
Additional toolkit work in the same area has also landed: `alloconda sdist`
([#54](https://github.com/mattrobenolt/alloconda/issues/54)), `publish`,
`generate-ci`, and `new`, source-checkout pinning in `init`
([#57](https://github.com/mattrobenolt/alloconda/issues/57)), and expanded
`inspect` wheel validation.

## Tracking and contributing

Open issues use labels to separate areas: `core` for the Zig binding library,
`cli` for the CLI and build backend, `fastproto` for the protobuf example,
`documentation` for docs, and `good first issue` for smaller tasks.

See [Why alloconda](why-alloconda.md) for the current capability and gap
summary, and [Contributing](contributing.md) for development setup and the
issue and pull request templates.
