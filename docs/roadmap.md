# Roadmap

This roadmap describes direction, not promises. There are no target dates.
Issues can move between milestones, change scope, or be replaced as the API and
toolchain develop; the
[issue tracker](https://github.com/mattrobenolt/alloconda/issues) is always the
source of truth.

## Current status

The Zig 0.17 toolchain and Python 3.11–3.15 extension target support are
complete:

- Python headers are translated at build time with the `translate-c` package
  pinned to the `baskingspot/translate-c` GitHub fork; `@cImport` is no longer
  used.
- Zig 0.17 is the minimum Zig version, and the examples and test matrices cover
  Python 3.11 through 3.15 extension targets. The `alloconda` CLI and build
  backend require Python 3.14+.
- The binding library covers modules and nested submodules, subinterpreters
  (per-interpreter class/exception/module caches), functions and methods,
  classes and base classes, slot methods (including async protocol slots and
  `Py_am_send`), property descriptors, inline payload storage with lifecycle/GC
  hooks, no-dict/slots-only classes, buffer protocol slots, wrappers for common
  Python objects (including async generator interop), richer conversions,
  Python memory allocators, error mapping, and typed IO adapters.
- Method call handling covers default argument values (`py.default` /
  `.defaults`) including bytes, enum, and tuple literals, positional-only (`/`)
  and keyword-only (`*`) markers, `*args`/`**kwargs` capture, struct-based
  options parameters (keyword-only by default or opt-in positional-or-keyword
  via `.options_positional`), and the `py.Maybe(T)` / `py.Unset` sentinel for
  omitted-vs-explicit-`None` handling. Classes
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
  richer conversions and wrappers
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7)), including opt-in
  `[]u8`/`[]const u8` ↔ `bytes` mappings and recursive nested-slice allocation
  with `py.freePyAlloc`, compile-time owned/borrowed wrapper types
  ([#55](https://github.com/mattrobenolt/alloconda/issues/55)), PEP 489
  multi-phase module initialization with per-module state/cleanup
  ([#12](https://github.com/mattrobenolt/alloconda/issues/12)),
  keyword-call helpers
  ([#64](https://github.com/mattrobenolt/alloconda/issues/64)), runtime
  `Object.isInstance`
  ([#65](https://github.com/mattrobenolt/alloconda/issues/65)),
  overflow-checked integer extraction
  ([#66](https://github.com/mattrobenolt/alloconda/issues/66)), traverse-hook
  aliases ([#67](https://github.com/mattrobenolt/alloconda/issues/67)) and
  higher-level `py.Visitor` traverse hooks
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)), extended
  default literals ([#63](https://github.com/mattrobenolt/alloconda/issues/63)),
  interned method names and fast method calls
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)), consuming
  container setters ([#69](https://github.com/mattrobenolt/alloconda/issues/69)),
  typed IO adapters ([#47](https://github.com/mattrobenolt/alloconda/issues/47)),
  generated stub precision
  ([#59](https://github.com/mattrobenolt/alloconda/issues/59)), async
  generators and `Py_am_send` ([#80](https://github.com/mattrobenolt/alloconda/issues/80)),
  explicit asyncio integration without a built-in runtime
  ([#81](https://github.com/mattrobenolt/alloconda/issues/81)), nested
  submodules ([#27](https://github.com/mattrobenolt/alloconda/issues/27)),
  and subinterpreter support
  ([#82](https://github.com/mattrobenolt/alloconda/issues/82)) have landed.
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
- Documentation covers supported `MethodOptions` binding forms and `.py_self`
  restrictions ([#60](https://github.com/mattrobenolt/alloconda/issues/60)),
  no-dict/slots layout and `__basicsize__` expectations
  ([#61](https://github.com/mattrobenolt/alloconda/issues/61)), release
  pinning and `generate-ci` matrix customization
  ([#62](https://github.com/mattrobenolt/alloconda/issues/62)), and stubgen
  coexistence with hand-authored aliases and generics
  ([#70](https://github.com/mattrobenolt/alloconda/issues/70)). The generated
  Zig API reference is rendered as an mdBook chapter at `/zig-docs/`.
- `ziglang` PyPI resolution and a `uvx` fallback make it possible to build
  without a system Zig install.
- Operational and CLI follow-ups from the `0.1.0` new-user-experience
  walkthrough shipped in `0.1.2`: `alloconda develop` records uv build settings
  so the next `uv run` reuses the editable install
  ([#76](https://github.com/mattrobenolt/alloconda/issues/76)), scaffold
  fingerprints are computed locally without invoking Zig
  ([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and
  `alloconda init`/`new` pin the default alloconda Zig dependency to a release
  tag or source ref ([#79](https://github.com/mattrobenolt/alloconda/issues/79)).
- The pgz consumer proof ([#49](https://github.com/mattrobenolt/alloconda/issues/49))
  is complete: pgz's binding is now a standalone alloconda module on pgz main,
  with 51/51 tests passing and benchmark parity. The port drove many of the
  alloconda capabilities listed above. Follow-up feedback from pgz dogfooding
  `0.0.1a9` identified raw C API escapes and ergonomics gaps that have since
  landed in the `0.1.0` work
  ([#64](https://github.com/mattrobenolt/alloconda/issues/64),
  [#65](https://github.com/mattrobenolt/alloconda/issues/65),
  [#66](https://github.com/mattrobenolt/alloconda/issues/66),
  [#67](https://github.com/mattrobenolt/alloconda/issues/67),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)). Extended
  default literals ([#63](https://github.com/mattrobenolt/alloconda/issues/63)),
  interned names and fast method calls
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)), consuming
  container setters
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)), higher-level
  `py.Visitor` traverse hooks
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)), and
  positional-or-keyword options params with the omitted-vs-explicit-`None`
  sentinel ([#72](https://github.com/mattrobenolt/alloconda/issues/72))
  shipped in `0.1.1`.
- Windows support has been removed; the toolkit targets macOS and Linux only.
  Restoring Windows support was evaluated in
  [#84](https://github.com/mattrobenolt/alloconda/issues/84) and deferred; see
  that issue for the evaluation and requirements.
- ABI3 limited-API reductions
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)): ABI3 builds
  targeting Python 3.15+ use the stable `PyObject_CallFinalizerFromDealloc`
  path; Python 3.11–3.14 ABI3 builds keep the documented manual fallback
  without double-calling Python subclass finalizers; and ABI3 no-dict classes
  avoid forced GC tracking. Remaining ABI3 caveats are inherent to the limited
  API and documented in [Packaging](build-backend.md#abi3-limitations).
- All tracked post-0.1.2 issues
  ([#80](https://github.com/mattrobenolt/alloconda/issues/80),
  [#81](https://github.com/mattrobenolt/alloconda/issues/81),
  [#82](https://github.com/mattrobenolt/alloconda/issues/82),
  [#83](https://github.com/mattrobenolt/alloconda/issues/83),
  [#84](https://github.com/mattrobenolt/alloconda/issues/84),
  [#85](https://github.com/mattrobenolt/alloconda/issues/85)) are resolved or
  decided and shipped in `0.1.3`: async support remains protocol/plumbing only,
  subinterpreters, import specs/lazy submodules, and the ABI3 reductions have
  landed, and Windows remains unsupported with restoration deferred. Remaining
  limitations are documented inherent constraints and decisions.

`0.1.0` shipped on 2026-12-23. All 12 issues assigned to the
[0.1.0 milestone](https://github.com/mattrobenolt/alloconda/milestone/4) are
closed and the [exit criteria](#exit-criteria-met) are met. The `0.1.x` line is
covered by the [API stability policy](stability.md): there are no breaking
changes in `0.1.x`, and breaking changes before `1.0.0` require a minor release
(`0.2.0`, `0.3.0`, and so on). Reaching `1.0.0`, where breaking changes require
a major release, is the longer-term stability goal.

`0.1.3` shipped on 2026-12-30 as a non-breaking patch release under the
[API stability policy](stability.md) (see
[Milestone 0.1.3](#milestone-013-shipped-2026-12-30)). It includes the async
protocol additions and asyncio scope decision
([#80](https://github.com/mattrobenolt/alloconda/issues/80),
[#81](https://github.com/mattrobenolt/alloconda/issues/81)), subinterpreter
support ([#82](https://github.com/mattrobenolt/alloconda/issues/82)),
import specs and lazy submodules
([#83](https://github.com/mattrobenolt/alloconda/issues/83)), the ABI3
limited-API reductions
([#85](https://github.com/mattrobenolt/alloconda/issues/85)), and GitHub fork
pinning for `translate-c` and `aro`
([#77](https://github.com/mattrobenolt/alloconda/issues/77)).

`0.1.2` shipped on 2026-12-24 as a non-breaking patch release under the
[API stability policy](stability.md) (see
[Milestone 0.1.2](#milestone-012-shipped-2026-12-24)). It includes the
operational and CLI follow-ups from the `0.1.0` new-user-experience walkthrough:
`alloconda develop` records uv build settings
([#76](https://github.com/mattrobenolt/alloconda/issues/76)), scaffold
fingerprints are computed locally without invoking Zig
([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and
`alloconda init`/`new` pin the default alloconda Zig dependency to a
release-compatible ref
([#79](https://github.com/mattrobenolt/alloconda/issues/79)).

`0.1.1` shipped on 2026-12-24 as a non-breaking patch release under the
[API stability policy](stability.md) (see
[Milestone 0.1.1](#milestone-011-shipped-2026-12-24)). It includes the wheel
RECORD self-entry fix and `inspect` validation, the macOS Python 3.13+ header
translation fix, the Zig API reference mdBook integration, GitHub Actions
dependency caching, and the post-0.1.0 additions.

## Milestone 0.1.3 (shipped 2026-12-30)

`0.1.3` is a non-breaking patch release under the
[API stability policy](stability.md) and shipped on 2026-12-30. It includes:

- Async support ([#80](https://github.com/mattrobenolt/alloconda/issues/80),
  [#81](https://github.com/mattrobenolt/alloconda/issues/81)): `Py_am_send`,
  async generator plumbing (`py.AsyncGenerator` /
  `Object.isAsyncGenerator`), and direct `PyIter_Send` helpers. Alloconda
  explicitly remains protocol/plumbing only—no built-in event loop or async
  runtime—with asyncio integration documented and tested through normal Python
  calls.
- Subinterpreters ([#82](https://github.com/mattrobenolt/alloconda/issues/82)):
  class/exception type registries, cached Python modules (`py.builtins()`,
  `py.typing()`, `py.dataclasses()`, `py.noneType()`, and
  `types.AsyncGeneratorType`), and submodule runtime state (the definition
  registry, generation counter, `ModuleSpec` class, loader/finder heap types,
  and finder instance) live in per-interpreter storage via
  `PyInterpreterState_GetDict`, so each interpreter has isolated type
  identities, submodule specs/finder/lazy behavior, and caches that CPython
  releases at interpreter teardown. Modules emit
  `Py_mod_multiple_interpreters` with `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED`
  when headers expose the slot/value (native Python 3.12+ and ABI3 builds
  with minimum 3.12+), supporting both shared-GIL and own-GIL subinterpreters
  (the default `_interpreters`/`_xxsubinterpreters` configuration on Python
  3.12+). Native Python 3.11 headers omit the slot (CPython 3.11 has no import
  gate and subinterpreter imports work with per-interpreter state); ABI3
  builds with minimum 3.11 also omit the slot and are rejected by CPython
  3.12+'s default own-GIL subinterpreter check—use `--abi3-version 3.12` or
  newer to enable subinterpreter imports in ABI3 builds. See
  [Module state and cleanup](zig-api.md#module-state-and-cleanup).
- Lazy submodules and import specs ([#83](https://github.com/mattrobenolt/alloconda/issues/83)):
  every child module now exposes an `importlib.machinery.ModuleSpec`, custom
  loader, `__package__`/`__path__` package metadata, `__all__`/`__dir__`,
  finder-backed `importlib.util.find_spec` and `importlib.reload`, and opt-in
  `.lazy()` deferred population through PEP 562 module `__getattr__` with
  import-system-compatible access to descendants. Submodule runtime caches
  are per-interpreter alongside [#82](https://github.com/mattrobenolt/alloconda/issues/82).
- ABI3 limited-API reductions
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)): ABI3 builds
  targeting Python 3.15+ use the stable `PyObject_CallFinalizerFromDealloc`
  path; Python 3.11–3.14 ABI3 builds keep the documented manual fallback
  without double-calling Python subclass finalizers; and ABI3 no-dict classes
  avoid forced GC tracking. Remaining ABI3 caveats are inherent to the limited
  API and documented in [Packaging](build-backend.md#abi3-limitations).
- GitHub fork pinning for `translate-c` and `aro`
  ([#77](https://github.com/mattrobenolt/alloconda/issues/77)): the
  `translate_c` dependency points at the `baskingspot/translate-c` GitHub fork,
  which pins `aro` to the `baskingspot/arocc` GitHub fork, so cold builds no
  longer fetch either package from Codeberg.

## Milestone 0.1.2 (shipped 2026-12-24)

`0.1.2` is a non-breaking patch release under the
[API stability policy](stability.md) and shipped on 2026-12-24. It includes:

- `alloconda develop` records the active debug/release mode and CLI build
  overrides for the project package in `[tool.uv.config-settings-package]`, so
  the next `uv run` sees matching PEP 517 config settings and reuses the
  editable install instead of rebuilding and reinstalling it
  ([#76](https://github.com/mattrobenolt/alloconda/issues/76)).
- `alloconda init` and `alloconda new` compute the project fingerprint locally
  instead of running `zig build` and parsing its fingerprint-mismatch error, so
  fingerprint resolution no longer warms Zig's cache
  ([#78](https://github.com/mattrobenolt/alloconda/issues/78)).
- `alloconda init` and `alloconda new` pin the default alloconda Zig dependency
  to a release-compatible ref instead of always `main`, using the matching
  release tag for released installs and an exact release tag or reachable
  source commit for checkouts
  ([#79](https://github.com/mattrobenolt/alloconda/issues/79)).

## Milestone 0.1.1 (shipped 2026-12-24)

`0.1.1` is a non-breaking patch release under the
[API stability policy](stability.md) and shipped on 2026-12-24. It includes:

- Wheel `RECORD` self-entry fix and `inspect` validation
  ([#75](https://github.com/mattrobenolt/alloconda/issues/75)): emitted wheels
  always include their own `<dist-info>/RECORD,,` entry with an empty hash and
  size, and `alloconda inspect` reports a missing self-entry as a validation
  error.
- macOS Python 3.13–3.15 header translation fix
  ([#74](https://github.com/mattrobenolt/alloconda/issues/74)): generated
  headers define `_Py_USE_GCC_BUILTIN_ATOMICS=1` for non-Windows targets to
  avoid translate-c/Aro panics on Darwin.
- Post-0.1.0 additions: extended default literals
  ([#63](https://github.com/mattrobenolt/alloconda/issues/63)), interned method
  names and fast calls
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)), consuming
  container setters ([#69](https://github.com/mattrobenolt/alloconda/issues/69)),
  `py.Visitor` traverse hooks
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)), and
  positional-or-keyword options with the omitted-vs-explicit-`None`
  `py.Maybe(T)` sentinel
  ([#72](https://github.com/mattrobenolt/alloconda/issues/72)).
- Documentation and CI: the Zig API reference is rendered into the mdBook
  chapter at `/zig-docs/` from docgen JSON, and GitHub Actions CI/E2E workflows
  cache Zig and uv dependencies with an E2E prefetch job.

## Milestone 0.1.0 (shipped 2026-12-23)

`0.1.0` is the first non-prerelease release and shipped on 2026-12-23 with its
exit criteria met. The earlier `0.2: Binding core parity`, `0.3: Async and
interop`, and `0.4: Toolkit and distribution` milestones are complete and
closed; their landed work is summarized above.

### Landed 0.1.0 issues

All issues assigned to the `0.1.0` milestone landed in or before `0.1.0`:

- Owned and borrowed wrapper types
  ([#55](https://github.com/mattrobenolt/alloconda/issues/55)): compile-time
  split between borrowed `py.Object` aliases and owning `py.Owned*` wrappers.
- Generated stub precision
  ([#59](https://github.com/mattrobenolt/alloconda/issues/59)):
  `MethodOptions.returns`, dunder annotation rules, and hand-written stub
  escape hatches.
- PEP 489 multi-phase module initialization and module state
  ([#12](https://github.com/mattrobenolt/alloconda/issues/12)):
  `PyModuleDef_Init`/`Py_mod_exec`, `Module.withState`, `.module_state`, and
  `py.moduleState` with lifecycle and GC cleanup hooks.
- Richer type conversions
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7)): tuple, fixed
  array, slice, and struct/dict conversions, `py.fromPyAlloc` with recursive
  nested-slice allocation and `py.freePyAlloc`, and opt-in
  `[]u8`/`[]const u8` ↔ `bytes` mappings via `MethodOptions.bytes`,
  `py.fromPyBytes`, `py.fromPyAllocBytes`, and `py.toPyBytes`.
- Keyword-argument call helpers
  ([#64](https://github.com/mattrobenolt/alloconda/issues/64)):
  `Object.callKw` and `Object.callMethodKw`.
- Runtime type checks
  ([#65](https://github.com/mattrobenolt/alloconda/issues/65)):
  `Object.isInstance(py_type)`.
- Overflow-checked integer extraction
  ([#66](https://github.com/mattrobenolt/alloconda/issues/66)):
  `Object.asI64Overflow()` and `py.Long.asI64Overflow(obj)`.
- Traverse-hook aliases
  ([#67](https://github.com/mattrobenolt/alloconda/issues/67)):
  `py.VisitProc` and `py.VisitArg`.
- Stabilization and documentation tasks
  ([#60](https://github.com/mattrobenolt/alloconda/issues/60),
  [#61](https://github.com/mattrobenolt/alloconda/issues/61),
  [#62](https://github.com/mattrobenolt/alloconda/issues/62),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)): supported
  binding forms and `py_self` restrictions, no-dict layout guidance, pinning
  and `generate-ci` customization, and stubgen coexistence are documented.

### Exit criteria (met)

The `0.1.0` release met these exit criteria:

- All 12 issues assigned to the
  [`0.1.0` milestone](https://github.com/mattrobenolt/alloconda/milestone/4)
  are closed
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7),
  [#12](https://github.com/mattrobenolt/alloconda/issues/12),
  [#55](https://github.com/mattrobenolt/alloconda/issues/55),
  [#59](https://github.com/mattrobenolt/alloconda/issues/59),
  [#60](https://github.com/mattrobenolt/alloconda/issues/60),
  [#61](https://github.com/mattrobenolt/alloconda/issues/61),
  [#62](https://github.com/mattrobenolt/alloconda/issues/62),
  [#64](https://github.com/mattrobenolt/alloconda/issues/64),
  [#65](https://github.com/mattrobenolt/alloconda/issues/65),
  [#66](https://github.com/mattrobenolt/alloconda/issues/66),
  [#67](https://github.com/mattrobenolt/alloconda/issues/67),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)).
- The pgz feedback escape hatches are addressed: keyword calls, runtime type
  checks, overflow-checked integer extraction, and traverse-hook signatures are
  available without raw `py.c`/`py.ffi` escapes, and PEP 489 multi-phase module
  initialization with cached reference cleanup via `Module.withState` is
  implemented and tested.
- The [API stability and deprecation policy](stability.md) is documented, and
  the `alloconda` package classifier is `Development Status :: 4 - Beta`
  (moved off `Development Status :: 3 - Alpha`).
- The full Python 3.11–3.15 CI matrix is green.
- ABI3 builds are verified.
- The release workflow and a fresh new-user experience (NUX) run against the
  released `uvx alloconda` pass.

## After 0.1.3 (pre-1.0.0)

All tracked post-0.1.2 issues
([#80](https://github.com/mattrobenolt/alloconda/issues/80),
[#81](https://github.com/mattrobenolt/alloconda/issues/81),
[#82](https://github.com/mattrobenolt/alloconda/issues/82),
[#83](https://github.com/mattrobenolt/alloconda/issues/83),
[#84](https://github.com/mattrobenolt/alloconda/issues/84),
[#85](https://github.com/mattrobenolt/alloconda/issues/85)) are resolved or
decided. The remaining limitations below are documented inherent constraints
and explicit decisions rather than open issues; priorities follow adoption and
feedback:

- Async scope ([#80](https://github.com/mattrobenolt/alloconda/issues/80),
  [#81](https://github.com/mattrobenolt/alloconda/issues/81)): alloconda remains
  protocol/plumbing only and does not provide a built-in event loop or async
  runtime. Explicit asyncio integration is documented and tested through normal
  Python calls.
- Windows ([#84](https://github.com/mattrobenolt/alloconda/issues/84)): not
  supported; the toolkit targets macOS and Linux (manylinux and musllinux)
  only. Windows support was evaluated and closed as not planned; restoration is
  deferred, and the issue records the evaluation and requirements.
- ABI3 limitations: the limited-API reductions in
  [#85](https://github.com/mattrobenolt/alloconda/issues/85) are complete.
  ABI3 builds targeting Python 3.15+ use CPython's stable
  `PyObject_CallFinalizerFromDealloc` finalizer path; Python 3.11–3.14 ABI3
  builds avoid double-calling Python subclass finalizers and keep the manual
  `__del__` fallback with a trailing finalization byte; ABI3 no-dict classes
  follow the same GC-tracking rule as non-ABI3 builds. Remaining caveats
  (direct `py.c`/`py.ffi.c` limited-API use, inline `__dict__` layout and
  `__basicsize__` payload checks, custom `__getstate__`/`__setstate__` for
  inline payload pickling in all builds, and pre-3.15 `__del__` class pickling)
  are inherent and documented in
  [Packaging](build-backend.md#abi3-limitations).
- Adoption and feedback: adoption is early compared with PyO3 and maturin, and
  future post-0.1.3 priorities follow consumer feedback and issues filed in the
  tracker.

Operational and CLI follow-ups from the `0.1.0` new-user-experience walkthrough
are also resolved: avoiding duplicate editable re-sync after `alloconda develop`
([#76](https://github.com/mattrobenolt/alloconda/issues/76)), computing scaffold
fingerprints locally without invoking Zig
([#78](https://github.com/mattrobenolt/alloconda/issues/78)), and pinning the
scaffolded alloconda Zig dependency to a release-compatible ref
([#79](https://github.com/mattrobenolt/alloconda/issues/79)) shipped in
`0.1.2`. Removing the Codeberg dependency for `translate-c` and `aro`
([#77](https://github.com/mattrobenolt/alloconda/issues/77)) is resolved by
pinning both packages to GitHub forks in `0.1.3`.

## Tracking and contributing

Issues use labels to separate areas: `core` for the Zig binding library,
`cli` for the CLI and build backend, `fastproto` for the protobuf example,
`documentation` for docs, and `good first issue` for smaller tasks.

See [Why alloconda](why-alloconda.md) for the current capability and limitation
summary, and [Contributing](contributing.md) for development setup and the
issue and pull request templates.
