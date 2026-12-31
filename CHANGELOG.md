# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.1.3] - 2026-12-30

### Added

- `Py_am_send` slot support for alloconda classes
  ([#80](https://github.com/mattrobenolt/alloconda/issues/80)): bind the
  slot-only `.__send__` field in a `py.Class`/`py.BaseClass` methods struct
  with a `(self, value)` instance `py.method` handler returning
  `py.SendResult(T)` or `py.PyError!py.SendResult(T)`. `.yielded` maps to
  `PYGEN_NEXT`, `.returned` maps to `PYGEN_RETURN`, and errors map to
  `PYGEN_ERROR`; `py.Object`, `?py.Object`, and `*Payload` receivers are
  supported and validated at comptime. The callback typedef is ABI3-safe when
  the limited API hides `sendfunc`, and `.__send__` is skipped from the Python
  method table and generated stubs.
- Safe `PyIter_Send` exposure
  ([#80](https://github.com/mattrobenolt/alloconda/issues/80)):
  `py.ffi.PyIter.send` and `Object.send(value)` return new-reference results
  as `py.SendOutcome`/`py.ffi.PyIter.SendResult` with `.yielded`/`.returned`
  variants while propagating Python exceptions as `PyError`; sent arguments
  are borrowed or converted with a temporary reference and never consumed.
  `py.SendResult(T)` is the shared handler result union.
- Async generator interop
  ([#80](https://github.com/mattrobenolt/alloconda/issues/80)):
  `py.AsyncGenerator` / `py.OwnedAsyncGenerator` wrappers with
  `fromObject`/`fromObjectOwned`, `asend`, `athrow`,
  `athrowWithTraceback`, `aclose`, `aiter`, and `anext` helpers returning
  owned awaitables, plus `Object.isAsyncGenerator()` using
  `types.AsyncGeneratorType` (ABI3-safe). `py.fromPy`/`toPy` and stub
  annotations support the wrapper.
- Explicit asyncio integration and scope decision
  ([#81](https://github.com/mattrobenolt/alloconda/issues/81)): alloconda
  remains protocol/plumbing only and does not provide a built-in event loop or
  async runtime. Documentation and tests cover calling Python asyncio from Zig
  handlers (`get_running_loop`, `create_task`, `call_soon`, `call_later`,
  `Future`/`Task`, `add_reader`/`add_writer`, cancellation and exception
  propagation, and using `asyncio.run` only when no loop is running).
- Import-system-compatible nested submodules and opt-in lazy loading
  ([#83](https://github.com/mattrobenolt/alloconda/issues/83)). Every child
  module now has an `importlib.machinery.ModuleSpec` `__spec__`, a custom
  `__loader__` implementing `create_module`/`exec_module`, parent `__package__`
  metadata, a sorted runtime `__all__`, and a module `__dir__`; the root
  extension and children with descendants get an empty `__path__` (matching
  `spec.submodule_search_locations`) so they act as packages. A per-interpreter
  `sys.meta_path` finder makes `importlib.util.find_spec` and
  `importlib.reload` work for child modules, including unloaded descendants of
  lazy children; reload preserves module identity, metadata, and existing
  native types, and re-importing after removing `sys.modules` entries recreates
  fresh children. Existing import forms, `sys.modules` registration/repeated
  import identity, `__name__`/`__doc__`/`__package__`, and pickling of child
  classes and exceptions are preserved.
- Opt-in lazy submodules via the `Submodule.lazy()` builder. Lazy children still
  create their module object, metadata, spec/loader, `__path__`, `__all__`, and
  `sys.modules` registration eagerly, but defer populating methods, attributes,
  classes, exceptions, and descendants until first attribute access or
  import-attribute access (`from parent.child import name`) using PEP 562
  module `__getattr__`. `dir()` and `__all__` expose the full static API without
  populating, population is idempotent and GIL-safe, nested imports such as
  `import parent.child.deep` work before the parent child is populated, and
  later parent population reuses the imported descendant module. Eager
  population remains the default for compatibility.
- Subinterpreter support and per-interpreter runtime caches
  ([#82](https://github.com/mattrobenolt/alloconda/issues/82)): class and
  custom-exception type registries and cached Python modules
  (`py.builtins()`, `py.typing()`, `py.dataclasses()`, `py.noneType()`, and
  `types.AsyncGeneratorType` for async-generator checks) now live in
  per-interpreter storage obtained from `PyInterpreterState_GetDict` instead of
  process-wide static variables. Submodule runtime state—the definition
  registry, generation counter, `importlib.machinery.ModuleSpec` class, custom
  loader/finder types, and finder instance—is also cached per interpreter, so
  `sys.meta_path` registration, `isSubmoduleLoader`, and lazy/eager population
  never share Python objects across interpreters. Each interpreter gets
  isolated type identities and cached references, and CPython releases the
  references when the interpreter state is cleared. Modules emit the
  `Py_mod_multiple_interpreters` slot with
  `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED` when headers expose the slot and
  value (native Python 3.12+ and ABI3 builds with minimum 3.12+), allowing
  imports in both shared-GIL and own-GIL subinterpreters (the default
  `_interpreters`/`_xxsubinterpreters` configuration on Python 3.12+). Native
  Python 3.11 headers and ABI3 builds with minimum 3.11 omit the slot: native
  3.11 has no subinterpreter import gate, while ABI3 minimum-3.11 builds are
  rejected by CPython 3.12+'s default own-GIL subinterpreter configuration
  (`ImportError: module ... does not support loading in subinterpreters`).
  Added subinterpreter tests for import, isolated class/exception identities,
  module state, cached module APIs, submodule specs/finders/lazy loading,
  re-imports, GC/cleanup, and repeated interpreter teardown, plus updated
  documentation in `docs/zig-api.md`, `docs/types.md`, `docs/roadmap.md`, and
  `docs/why-alloconda.md`.

### Changed

- ABI3 builds targeting Python 3.15 or newer now use CPython's standard
  finalizer protocol (`Py_tp_finalize` with
  `PyObject_CallFinalizerFromDealloc`, which joined the stable ABI in Python
  3.15) instead of the manual `__del__` fallback and trailing per-instance
  byte. Limited-API targets before 3.15 keep the manual fallback and trailing
  byte ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).
- ABI3 no-dict classes no longer force GC tracking when their payload has no
  `traverse`/`clear` hooks; dealloc resolves `tp_free` through the stable
  `PyType_GetSlot(type, Py_tp_free)` API, matching non-ABI3 GC tracking and
  object sizes ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).
- Clarified the remaining inherent ABI3 limited-API caveats in the
  documentation: direct `py.c`/`py.ffi.c` use, the pre-3.15 manual finalization
  fallback and trailing byte, inline `__dict__` layout and `__basicsize__`
  payload checks, and custom `__getstate__`/`__setstate__` for pickling inline
  payload classes in both ABI3 and non-ABI3 builds
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).
- Nested submodule metadata now includes import specs/loaders and package
  `__path__` semantics, and submodule modules expose `__all__`/`__dir__`
  generated from the same comptime metadata as type stubs. Reloading a child
  module is idempotent and preserves native class/exception identities;
  reloading an unpopulated lazy child leaves it lazy.
- The `translate_c` dependency now points at the `baskingspot/translate-c`
  GitHub fork, which pins `aro` to the `baskingspot/arocc` GitHub fork, so cold
  builds no longer fetch either package from Codeberg
  ([#77](https://github.com/mattrobenolt/alloconda/issues/77)).

### Fixed

- ABI3 limited-API builds targeting Python 3.11–3.14 no longer call `__del__`
  twice for Python subclasses, and no longer call the base `__del__` when a
  subclass overrides it, by checking CPython's stable
  `PyObject_GC_IsFinalized` state before the manual finalizer fallback
  ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).
- `__del__` wrappers now save and restore the pending Python exception around
  the finalizer call, matching CPython's `slot_tp_finalize` so an active
  exception is preserved and only exceptions raised by `__del__` itself are
  reported as unraisable ([#85](https://github.com/mattrobenolt/alloconda/issues/85)).

## [0.1.2] - 2026-12-24

### Changed

- `alloconda init` and `alloconda new` now pin the default alloconda Zig
  dependency to a release-compatible ref instead of always `main`
  ([#79](https://github.com/mattrobenolt/alloconda/issues/79)). Released
  installs fetch the matching release tag
  (`git+https://github.com/mattrobenolt/alloconda#v<version>`, recorded in
  `build.zig.zon` as `?ref=v<version>#<commit>`), source checkouts pin an exact
  release tag or a reachable source commit, and unreleased/unpushed checkouts
  warn and fall back to `main`. Explicit `--alloconda-path` behavior and
  `build-system.requires` pinning are unchanged.
- `alloconda init` and `alloconda new` now compute the project fingerprint
  locally instead of running `zig build` and parsing its fingerprint-mismatch
  error, so fingerprint resolution no longer warms Zig's cache
  ([#78](https://github.com/mattrobenolt/alloconda/issues/78)). Cold-cache
  scaffolds that fetch the default alloconda dependency still compile Zig's
  build runner once during `zig fetch`; `--alloconda-path` scaffolds no longer
  invoke Zig at all.

### Fixed

- `alloconda develop` now records the active debug/release mode and CLI build
  overrides for the project package in `[tool.uv.config-settings-package]` (in
  `pyproject.toml` or the uv workspace root) when using `uv pip`, so the next
  `uv run` sees matching PEP 517 config settings and reuses the editable
  install instead of rebuilding and reinstalling it
  ([#76](https://github.com/mattrobenolt/alloconda/issues/76)).

## [0.1.1] - 2026-12-24

### Added

- Extended method default literals for `py.default` / `py.DefaultValue`
  ([#63](https://github.com/mattrobenolt/alloconda/issues/63)): byte defaults
  via `py.defaultBytes(...)` (plus byte-array literals and existing
  `.bytes = true` string defaults), Zig enum defaults mapped to Python `str`
  tag names with matching `fromPy`/`toPy` enum conversions, and recursively
  validated tuple literal defaults for tuple structs, fixed arrays, and
  `py.Tuple`. Runtime materialization, options-struct field defaults, generated
  stub defaults/annotations, and compile-time validation support the new
  categories while preserving existing defaults and omitted-vs-explicit-`None`
  behavior.
- Higher-level GC traversal Visitor API for payload and module-state hooks
  ([#71](https://github.com/mattrobenolt/alloconda/issues/71)): public
  `py.Visitor` with bool `visit`/`visitOptional` methods and
  `py.VisitError!void` `visitOrError`/`visitOptionalOrError` helpers, plus
  compile-time validation for `fn (*State, py.Visitor) bool` and
  `fn (*State, py.Visitor) py.VisitError!void` traverse hooks alongside the
  existing raw `fn (*State, py.VisitProc, py.VisitArg) c_int` form.
  `py.visit`/`py.visitOptional`/`py.VisitProc`/`py.VisitArg` remain supported.
- Interned method names and fast method-call helpers
  ([#68](https://github.com/mattrobenolt/alloconda/issues/68)):
  `py.InternedName` owns a strong reference to an interned Python `str` with
  explicit initialization, deinitialization, GIL, and lifetime rules; it
  integrates with `py.visitOptional` and `py.clearOptional`. `Object.callMethodObj`,
  `Object.callMethodObjNoArgs`, and `Object.callMethodObjOneArg` call methods
  using an existing name object (backed by `PyObject_VectorcallMethod` or
  `PyObject_CallMethodObjArgs`) without allocating a temporary name string per
  call. Existing `callMethod` and `callMethodKw` behavior is unchanged.
- Consuming container setters
  ([#69](https://github.com/mattrobenolt/alloconda/issues/69)):
  `List.setOwned(index, obj)` and `Tuple.setOwned(index, obj)` transfer wrapper
  ownership with `intoObject()` semantics (owned wrappers transfer without an
  extra incref; borrowed wrappers are incref'd once) and consume the reference
  on success and error. `set` remains non-consuming.
- Positional-or-keyword options parameters and the omitted-vs-explicit-`None`
  sentinel ([#72](https://github.com/mattrobenolt/alloconda/issues/72)):
  `MethodOptions.options_positional = true` opts options-struct fields into
  positional-or-keyword binding in declaration order (after fixed positional
  parameters and before `*`/`*args` keyword-only sections and `**kwargs`),
  with Python-compatible duplicate-argument `TypeError` detection, required /
  default / optional semantics and trailing-order validation, fixed-parameter
  interactions, `*args`/`**kwargs` capture interactions, and generated stubs
  that place positional options fields before variadic captures. Keyword-only
  options fields remain the default. `py.Maybe(T)` (with exported `py.Unset` /
  `py.unset`) adds a three-state `.unset` / `.none` / `.value: T` representation
  for fixed parameters, options fields, returns, and manual
  `py.fromPy`/`py.fromPyAlloc`/`py.toPy` binders, preserving omitted-vs-explicit-
  `None` semantics (including object parameters without `??py.Object` hacks),
  Zig field and `.defaults` values, bytes mode, and `T | None` stub
  annotations. Documented in `docs/zig-api.md` and `docs/types.md`.

### Changed

- The Zig API reference is now generated as JSON with baskingspot docgen and
  rendered by `scripts/render_docgen_md.py` into the mdBook chapter
  `docs/zig-docs/index.md` at `/zig-docs/`, so the generated API reference is
  published as part of the book and navigation.
- GitHub Actions CI and E2E workflows now cache Zig packages and uv
  dependencies (`~/.cache/zig` and `~/.cache/uv`), with an E2E prefetch job
  sharing the Zig cache across parallel test jobs.

### Fixed

- Cross-compiling macOS wheels against Python 3.13–3.15 headers no longer
  panics in translate-c/Aro while translating `cpython/pyatomic.h`. Generated
  headers now define `_Py_USE_GCC_BUILTIN_ATOMICS=1` for non-Windows targets,
  selecting CPython's GCC builtin atomics instead of the C11 `_Atomic` path
  that Aro cannot lower
  ([#74](https://github.com/mattrobenolt/alloconda/issues/74)).
- Always include the wheel `RECORD` file's own `<dist-info>/RECORD,,` entry with
  an empty hash and size in emitted wheel `RECORD` files, keeping entries
  deterministically sorted, for CLI, PEP 517, and editable wheel builds. This
  fixes PyPI Warehouse rejecting wheels whose `RECORD` omitted itself
  ([#75](https://github.com/mattrobenolt/alloconda/issues/75)).
- `alloconda inspect` now reports a missing `RECORD` self-entry as a validation
  error, matching PyPI's requirement that `RECORD` list itself.

## [0.1.0] - 2026-12-23

### Added

- API stability and deprecation policy in `docs/stability.md` covering Semantic
  Versioning expectations for `0.1.x` and pre-1.0 releases, the public API
  surface, non-breaking additions, deprecation notice requirements, raw
  `py.c`/`py.ffi.c` caveats, and supported Python/Zig/platform ranges. The
  `alloconda` package classifier is now `Development Status :: 4 - Beta`.
- PEP 489 multi-phase module initialization and per-module state hooks
  ([#12](https://github.com/mattrobenolt/alloconda/issues/12)):
  `py.module(...)` now emits a multi-phase `PyModuleDef` (`PyModuleDef_Init` +
  `Py_mod_exec`) backed by static entry storage; `Module.withState(State)`
  allocates CPython-managed per-module state with optional `init`, `deinit`,
  and paired `traverse`/`clear` GC hooks; `py.function` supports
  `.module_state = true` to inject the state pointer as a hidden first
  parameter; and `py.moduleState(State, module_obj)` / `Module.state(...)`
  expose typed access with `TypeError` validation. `importlib.reload` preserves state, re-imports
  get fresh state, nested submodules remain eager plain module objects, and
  subinterpreter support is not claimed (no `Py_mod_multiple_interpreters`
  slot; CPython 3.12+ rejects subinterpreter imports).
- Opt-in `bytes` mapping for byte slices
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7)):
  `MethodOptions.bytes = true` switches `[]u8`/`[]const u8` (and sentinel
  variants) to and from Python `bytes` instead of the default `str` for a
  binding, including parameters, return values, byte-slice string defaults,
  nested tuple/array/struct and options-struct fields, fixed-arity dunder slots,
  property handlers, and generated stub annotations. Existing `str` behavior
  remains the default. Public `py.fromPyBytes`, `py.fromPyAllocBytes`, and
  `py.toPyBytes` helpers provide the same opt-in mode outside method bindings.
- Recursive nested-slice allocation for `py.fromPyAlloc`
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7)): slices inside
  slices, fixed arrays, tuple structs, named structs, and optionals are
  allocated recursively with error-path cleanup, and the new public
  `py.freePyAlloc(T, value, allocator)` recursively frees allocated slices and
  releases owned wrappers/adapters created during conversion. Default byte-slice
  copying from `str`/bytes-like inputs is preserved; `py.fromPyAllocBytes`
  requires Python `bytes` for byte-slice fields.
- Keyword-call, runtime type-check, overflow-extraction, and traverse-hook
  helpers ([#64](https://github.com/mattrobenolt/alloconda/issues/64),
  [#65](https://github.com/mattrobenolt/alloconda/issues/65),
  [#66](https://github.com/mattrobenolt/alloconda/issues/66),
  [#67](https://github.com/mattrobenolt/alloconda/issues/67)):
  `Object.callKw(args, kwargs)` and `Object.callMethodKw(name, args, kwargs)`
  call Python objects and methods with positional and keyword arguments;
  `Object.isInstance(py_type)` checks arbitrary runtime Python types; and
  `Object.asI64Overflow()` / `py.Long.asI64Overflow(obj)` expose
  overflow-checked integer extraction as `py.LongOverflow`. `py.VisitProc` and
  `py.VisitArg` are public aliases for payload/module-state traverse hooks.
- Documentation for supported `MethodOptions` binding forms and `py_self`
  restrictions, no-dict/slots layout expectations, CLI/backend pinning and
  `generate-ci` matrix customization, and stubgen coexistence with
  hand-authored aliases and generics
  ([#60](https://github.com/mattrobenolt/alloconda/issues/60),
  [#61](https://github.com/mattrobenolt/alloconda/issues/61),
  [#62](https://github.com/mattrobenolt/alloconda/issues/62),
  [#70](https://github.com/mattrobenolt/alloconda/issues/70)).
- Generated stub precision for `py.Object` returns and built-in dunders
  ([#59](https://github.com/mattrobenolt/alloconda/issues/59)):
  `MethodOptions.returns` emits an explicit Python return annotation verbatim
  in generated stubs for functions, methods, class/static methods, dunder
  slots, and property getters (no runtime effect; property setters keep their
  derived value annotation). `py.Object` returns for `__repr__` and `__str__`
  now render as `str`, while existing dunder special cases (`__new__` -> `Self`,
  comparisons -> `bool`, self-returning dunders -> `Self`, `__init__`/`__del__`
  -> `None`) are preserved and explicit `.returns` overrides take precedence.
  Hand-written `.pyi` stubs remain the escape hatch for precise object graphs,
  imported types, aliases, and generics.

### Changed

- Split owned and borrowed Python wrapper types at compile time
  ([#55](https://github.com/mattrobenolt/alloconda/issues/55)): `py.Object`
  (`py.BorrowedObject`) is the borrowed view/parameter type and
  `py.OwnedObject` owns a reference; container wrappers gain `py.OwnedList`,
  `py.OwnedDict`, `py.OwnedTuple`, `py.OwnedSet`, `py.OwnedFrozenSet`,
  `py.OwnedBytes`, and `py.OwnedByteArray`. `fromPy` and container `get`
  helpers return borrowed wrappers, constructors and result methods return
  owned wrappers, `deinit()` on a borrowed wrapper is a compile error, and
  there is no runtime `owns_ref` flag. `toPy` transfers owned wrappers and
  increfs borrowed ones; `toPyNewRef` always creates a new reference and
  `deinitConverted` releases only owned wrappers.

### Fixed

- ABI3 builds against Python 3.11 headers no longer fail because
  `getbufferproc`/`releasebufferproc` are missing from the limited-API
  translation. Buffer protocol slots now use `ffi.GetBufferProc` /
  `ffi.ReleaseBufferProc` (also re-exported as `py.GetBufferProc` /
  `py.ReleaseBufferProc`), with fallback callback signatures matching the
  translated typedefs.

## [0.0.1a9] - 2026-12-23

### Added

- New-user experience walkthrough skill at
  `.pi/skills/new-user-experience/SKILL.md` with a `REPORT_TEMPLATE.md` report
  template for a structured NUX walkthrough, triage, and rerun process.
- Struct-based options parameters for method bindings
  ([#58](https://github.com/mattrobenolt/alloconda/issues/58) options half):
  `MethodOptions.options_param = true` treats the fields of the trailing named
  struct parameter as keyword-only Python arguments in declaration order, with
  the struct as the source of truth for names, types, and defaults. Zig field
  defaults become Python defaults, optional fields without defaults pass `null`
  (Python `None`) when omitted, explicit `None` maps to `null`, and missing
  required or unknown keywords raise `TypeError` (unknown keywords are captured
  by a fixed `**kwargs` parameter when present). Supports nested
  struct/dict/optional conversions, compile-time validation (including
  fixed-arity dunder slots), runtime error messages, and generated stubs, and
  works across `py.function`, `py.method`, `py.classmethod`,
  `py.staticmethod`, `__init__`, `__new__`, and `__call__`.
- Typed IO call-boundary adapters
  ([#47](https://github.com/mattrobenolt/alloconda/issues/47)):
  `py.IoBufferedReader`, `py.IoUnbufferedReader`, `py.IoBufferedWriter`, and
  `py.IoUnBufferedWriter` wrap Python binary streams (`readinto`/`write`) as
  binding parameters, converting through `py.fromPy` with an owned stream
  reference. Managed parameters are auto-released after the call on success and
  error; buffered writers auto-flush on successful return, explicit handler
  `deinit()` is safe and idempotent, and `init`, `initWithBuffer`, and
  `fromObject` support default (8 KiB) or caller-provided buffers for manual
  use. Python exceptions (`AttributeError`, `OSError`, and invalid protocol
  results) propagate through convenience helpers and auto-flush, while raw
  `std.Io` calls leave the exception set for `py.reraise()`. Existing
  `py.IoReader` / `py.IoWriter` adapters are preserved.
- Stub generation follow-ups: nested submodules (including grandchildren) are
  rendered recursively in `<module>.pyi` as synthetic `types.ModuleType`
  subclasses referenced from parent module attributes, with child declarations
  emitted before parents and submodule names added to `__all__`. Sequence
  parameters (fixed arrays and non-byte slices) render as `Iterable[T]` while
  return values remain `list[T]`; standard self-returning dunders (`__enter__`,
  `__aenter__`, `__iter__`, `__aiter__`, and in-place operators) render
  `py.Object` returns as `Self`; control characters in docstrings are escaped
  so generated stubs stay valid Python.
- CLI parity for publishing and scaffolding: `alloconda publish` builds wheels
  via the `wheel-all` matrix plus an sdist (unless `--no-sdist` or
  `publish-sdist = false`), verifies with `twine check --strict`, confirms
  before uploading unless `--yes` is passed (required in non-interactive
  mode), and uploads with `uv publish` or `twine upload` using credentials
  passed through environment variables, with repository/URL,
  token/username/password, skip-build/check, output-dir, sdist, and
  wheel-forwarding flags. `alloconda generate-ci` writes a pinned GitHub Actions
  `publish.yml` workflow with trusted publishing and optional build-only mode,
  and `alloconda new` creates and scaffolds a project directory in one step.
  `alloconda init` now creates a basic `pyproject.toml` (`[project]` metadata,
  `requires-python`, empty dependency list, alloconda build backend) when one
  is missing.
- Automatic Python type stub generation from module/class metadata
  ([#9](https://github.com/mattrobenolt/alloconda/issues/9)): `Module.stub()`
  renders a `.pyi` stub, and `addPythonLibrary` builds a host helper that writes
  `zig-out/lib/<module>.pyi` during `zig build` using the host interpreter's
  Python headers. `alloconda build`, `develop`, `wheel`, and `wheel-all`, plus
  PEP 517 wheel builds, install generated stubs; hand-written `<module>.pyi`
  files without the `# Generated by alloconda` header are preserved, an empty
  `py.typed` marker is created, and `.stub = false` opts out of generation.
  Stubs cover type annotations, `.defaults`, `/` and `*` signature markers,
  `*args`/`**kwargs`, properties, custom exceptions, module/class attributes,
  and a sorted `__all__`.
- Nested submodules
  ([#27](https://github.com/mattrobenolt/alloconda/issues/27)):
  `py.submodule(doc, methods)` creates `Submodule` builders attachable through
  `Module.withSubmodules(...)` and `Submodule.withSubmodules(...)`, with
  methods, attributes, types, exceptions, and recursive grandchildren. Child
  modules are created eagerly with runtime `<parent>.<field>` `__name__`,
  parent `__package__`, and qualified class/exception `__module__` metadata,
  and are attached to the parent and registered in `sys.modules` so dotted
  (`import parent.child`) and from imports work. Submodules are plain module
  objects limited by missing `__path__`, import specs, and lazy loading; the
  parent is not turned into a filesystem package.
- Buffer protocol slots
  ([#39](https://github.com/mattrobenolt/alloconda/issues/39)):
  `py.buffer(.{ .get, .release })` installs `bf_getbuffer`/`bf_releasebuffer`
  handlers on `py.Class`/`py.BaseClass`, including `*Payload` receivers.
  `py.BufferFlags` exposes requested `PyBUF_*` capabilities, `py.BufferView`
  handles writable/readonly validation and shape/strides/format metadata, and
  `py.BufferRef` is passed to release; `BufferError` is available as a
  `py.Exception` kind, and exports follow CPython refcount, lifetime, and
  unraisable release-error rules.
- No-dict/slots classes
  ([#56](https://github.com/mattrobenolt/alloconda/issues/56)):
  `.withNoDict()` and its `.withSlots()` alias on `py.Class`/`py.BaseClass`
  create dict-free layouts with no instance dictionary, while layout-aware
  payload offsets and access (`payloadFrom`, `payloadFromOrNull`,
  `Class.new()` / `newWithPayload()`, `*Payload` receivers, and lifecycle
  hooks), plus GC tracking, work across Python 3.11–3.15. Existing
  dict-enabled class behavior is unchanged.
- Python memory allocators
  ([#2](https://github.com/mattrobenolt/alloconda/issues/2)):
  `py.memAllocator`, `py.rawAllocator`, and `py.objAllocator` implement Zig's
  `std.mem.Allocator` over CPython's memory domains, with alignment handling
  (including over-aligned requests), OOM mapped to `error.OutOfMemory`, and
  `resize`/`remap` semantics; `py.PyMemDomain` and `py.domainAllocator(domain)`
  select a domain at runtime. ABI3 builds targeting Python below 3.13 fall
  back to libc `malloc`/`realloc`/`free` for `py.rawAllocator`, where
  `PyMem_Raw*` is not part of the limited API.
- Richer conversions and wrappers
  ([#7](https://github.com/mattrobenolt/alloconda/issues/7)):
  `py.Set`, `py.FrozenSet`, and `py.ByteArray` wrappers (with
  `Object.isSet`/`isFrozenSet`/`isByteArray`), `fromPy`/`toPy` conversions for
  Zig tuple structs, fixed arrays, slices, and struct↔dict mappings, and
  `py.fromPyAlloc(T, obj, allocator)` for allocator-owned slices. Existing
  `[]const u8`/`[]u8` mappings to Python `str` are preserved.
- Opt-in ABI3 stable-ABI wheel support
  ([#10](https://github.com/mattrobenolt/alloconda/issues/10)):
  `[tool.alloconda] abi3`/`abi3-version` (including version-string shorthand)
  and `--abi3`/`--abi3-version` on `build`, `wheel`, `wheel-all`, and
  `develop` build against the Python limited API. Headers are translated with
  `Py_LIMITED_API`, wheels use `cp3XX-abi3` tags and `.abi3.so` suffixes, and
  `wheel-all` emits one ABI3 wheel per platform; core limited-API
  compatibility covers dict/payload layout, receivers, GC, and `__del__`
  finalization, with limitations documented in the build backend, CLI, and
  package docs.
- Method signature parity: `MethodOptions.args` now supports Python-style `/`
  positional-only and `*` keyword-only markers, plus `*name`
  (`py.Tuple`/`?py.Tuple`) and `**name` (`py.Dict`/`?py.Dict`) variadic
  capture, with defaults and runtime `TypeError` enforcement across functions,
  methods, classmethods, staticmethods, `__init__`, `__new__`, and `__call__`
  ([#4](https://github.com/mattrobenolt/alloconda/issues/4),
  [#58](https://github.com/mattrobenolt/alloconda/issues/58) signature half).
- `alloconda sdist` CLI command
  ([#54](https://github.com/mattrobenolt/alloconda/issues/54)) sharing the
  PEP 517 `build_sdist` builder; sdists now include a root `PKG-INFO` from the
  same Core Metadata as wheels (PEP 621/PEP 639), required
  source/metadata/README/license files with include/exclude filtering, and
  stronger generated/VCS/direnv/venv/`zig-pkg` exclusions.
  `[tool.alloconda] out-dir` is supported.
- Direct `*Payload` receivers for payload-class instance handlers:
  `py.method`, `py.property` getters/setters/deleters, `__init__`, `__call__`,
  `__del__`, and unary/binary dunder slots can take `*Payload` as the first
  parameter instead of `self: py.Object`; the wrapper derives the payload type
  from the handler and resolves the inline payload pointer with a runtime
  `tp_basicsize` check that raises `TypeError` for wrong or payload-less
  classes. `MethodOptions.py_self = true` opts an instance method with a
  `*Payload` receiver into a hidden Python-self parameter
  (`fn(self: *Payload, py_self: py.Object, ...)`, typed `py.Object` or
  `?py.Object`) that is injected from the call without shifting Python-visible
  arguments, `.args`, or `.defaults`; without `py_self`, a second `py.Object`
  parameter remains a normal visible argument. Existing `Object`/`?Object`
  receivers, classmethod `cls`, functions, and staticmethods are unchanged.
- `py.StrOrBytes` wrapper for `str | bytes | bytearray | memoryview` inputs
  with `fromObject`, `slice`, `len`, and `deinit`: unicode strings borrow their
  UTF-8 slice and bytes-like inputs own a `BytesView`/buffer view that `deinit`
  releases.
- Error helpers: `py.clearError()` (`PyErr_Clear`), `py.SavedError` +
  `py.saveError()` saving and clearing the pending exception with
  `restore()`/`discard()` (`PyErr_Get/SetRaisedException` on Python 3.12+ with
  `PyErr_Fetch/Restore` fallback on 3.11), and
  `py.newException(kind, args)` for constructing built-in exceptions with
  arguments.
- `py.clearOptional(slot)` implementing `Py_CLEAR` order for optional slots:
  copies the value out, sets the slot to null, then calls `deinit` on the old
  value. Supports `*?py.Object` and generic optionals whose child has
  `deinit`, such as `*?py.List` and `*?py.Bytes`.

- Default argument values for bound methods
  ([#3](https://github.com/mattrobenolt/alloconda/issues/3)):
  `py.default(value)` creates a comptime `py.DefaultValue` from `null`,
  booleans, signed or unsigned integers, floats, and string slices, and
  `MethodOptions.defaults` attaches trailing defaults. Defaults apply to
  `py.function`, `py.method`, `py.classmethod`, `py.staticmethod`, `__init__`,
  `__new__`, and `__call__` for positional and keyword calls, with comptime
  validation for length, trailing parameters, and parameter compatibility.
  Omitted arguments remain distinguishable from explicit `None`, and existing
  optional-without-default and `.args` behavior is unchanged.
- `Object.repr()` (`PyObject_Repr`, owned result), `Object.equals(other)`
  (`PyObject_RichCompareBool` with `Py_EQ`), and `py.notImplemented()` for a
  borrowed Python `NotImplemented` object, with matching FFI helpers.
- Rich comparison handlers (`__eq__`, `__ne__`, `__lt__`, `__le__`, `__gt__`,
  `__ge__`) may return `?bool`, where `null` maps to Python `NotImplemented`;
  existing `bool` returns keep working and other return types are rejected at
  compile time.
- Generated class helpers `isInstance(obj)` (accepts subclasses) and
  `payloadFromOrNull(obj)` (returns `null` instead of raising for non-instances
  and compiles only for payload classes), alongside the existing
  `payloadFrom(obj)` behavior.
- Dynamic error messages: `py.raise`, `py.setError`, and `ExceptionDef.raise`
  now accept regular `[]const u8` slices safely, including non-NUL-terminated
  dynamic slices. New `py.raiseFmt` and `ExceptionDef.raiseFmt` helpers format
  runtime messages without fixed truncation.
- PEP 621 project metadata in the build backend: `authors` and `maintainers`
  emit `Author`/`Author-email` and `Maintainer`/`Maintainer-email` fields,
  `keywords` emits a comma-separated `Keywords` field, `[project.urls]` emits
  `Project-URL` entries in declaration order, and `readme` files or inline text
  become the `METADATA` body with an explicit or inferred
  `Description-Content-Type`.
- PEP 639 license metadata in the build backend: a string `[project] license`
  value emits `License-Expression` with `Metadata-Version: 2.4`, and
  `[project] license-files` glob patterns emit `License-File` fields. Matched
  files are copied to `.dist-info/licenses/` in wheels, editable wheels, and
  prepared metadata, and are included in sdists even when exclude settings skip
  them. Legacy license tables still emit `License` with `Metadata-Version: 2.1`
  unless `license-files` is declared.
- Ownership transfer helpers `intoObject()` on `py.Object`, `py.Bytes`,
  `py.List`, `py.Dict`, and `py.Tuple`: an owned reference moves without an
  incref and a borrowed wrapper is incref'd, returning an owned `py.Object` and
  consuming the source wrapper.
- `py.Sequence` (`PySequence_Fast`) and `py.Iterator` (`PyObject_GetIter` /
  `PyIter_Next`) wrappers, `Object.fastSequence()`, `Object.iter()`, and
  `Object.mappingItems()` (`PyMapping_Items`), backed by `py.ffi.PySequence`,
  `py.ffi.PyIter`, and `py.ffi.PyMapping` helpers.
- `py.visit` and `py.visitOptional` GC traversal helpers for payload
  `traverse` hooks, handling the null `visitproc` check and optional objects.
- Python 3.15 support for extension targets and wheels, which now cover Python
  3.11 through 3.15. The `alloconda` CLI and build backend require Python 3.14
  or newer. Example projects and test matrices were updated for the 3.11–3.15
  target range.
- Optional `ziglang` PyPI dependency (`alloconda[zig]`), automatic Zig
  resolution with `ziglang` and `uvx` fallbacks, and `--use-pypi-zig` support on
  the `init`, `build`, `develop`, and `wheel` commands. End-to-end CI covers
  system Zig, `ziglang`, and the `uvx` fallback.
- `py.Gil.release()` guard for releasing the GIL around native work and
  `py.checkSignals()` for delivering pending signals
  ([#8](https://github.com/mattrobenolt/alloconda/issues/8)).
- Async protocol slot support: `__await__`, `__aiter__`, and `__anext__` in
  `py.Class`/`py.BaseClass` methods structs, backed by CPython's `Py_am_await`,
  `Py_am_aiter`, and `Py_am_anext` slots so `await`, `aiter()`, `anext()`, and
  `async for` work on Zig-defined types. Adds `.StopAsyncIteration` and
  `py.raiseObject()` for async protocol plumbing
  ([#26](https://github.com/mattrobenolt/alloconda/issues/26)). Alloconda does
  not ship an async runtime or hide an event loop; `am_send` and async
  generators were out of scope for 0.1.0 and landed later under
  [#80](https://github.com/mattrobenolt/alloconda/issues/80).
- Custom exception types via `py.exception(name, doc, base)` and module
  `.withExceptions(...)` registration, with `typeObject()` accessors
  ([#24](https://github.com/mattrobenolt/alloconda/issues/24)).
- Payload-backed classes via `.withPayload(...)`, typed `payloadFrom` accessors,
  and `Class.new()`.
- Property descriptors via `py.property(...)` in class methods structs, with
  `get`/`set`/`del` handlers, docstrings, comptime validation, and
  `AttributeError` semantics for unsupported operations
  ([#5](https://github.com/mattrobenolt/alloconda/issues/5)).
- Payload lifecycle and GC hooks (`init`/`deinit`/`traverse`/`clear`) for
  `.withPayload(...)` types, including heap-type traversal for Python
  subclasses and GC support on Python 3.11
  ([#42](https://github.com/mattrobenolt/alloconda/issues/42)).
- `py.BaseClass` for subclassable Python types, `__call__` and additional dunder
  slot support, and module attributes via `.withAttrs(...)`.
- Method binding helpers for functions, instance methods, class methods, and
  static methods (`py.function`, `py.method`, `py.classmethod`,
  `py.staticmethod`).
- `py.BytesView` for zero-copy bytes and buffer access, and `py.IoReader` /
  `py.IoWriter` adapters for Python binary streams using Zig 0.17 IO interfaces.
- `alloconda cache list`, `cache path`, and `cache clear` commands, styled CLI
  output, and global `-v`/`--verbose` logging.
- Native dataclass encode/decode in `fastproto` (`encode`, `decode`,
  `encode_into`, `decode_from`); these require the native extension, while the
  pure-Python fallback implements `Reader` and `Writer` only.

### Changed

- Documented the editable rebuild loop, local test/type-check workflow, cold
  Zig cache warmup and progress output, the PyPI `0.0.1a8` versus current
  `main` invocation and `--version` caveat, scaffold `README.md` and
  `requires-python` behavior, and `inspect` `extension_suffix` semantics across
  the README, CLI, packaging, publishing, build-backend, FAQ, and
  getting-started docs.
- Updated Zig API, types, cookbook, CLI, build backend, publish, package, and
  README documentation for struct-based options parameters, typed IO adapters,
  stubgen submodule/annotation coverage, and the `publish`/`generate-ci`/`new`
  commands; updated the roadmap to cover the expanded CLI, and added `allotest`
  tests for options, IO adapters, and stubs (with `ty` annotation checks) plus
  `alloconda` CLI tests for publish, generate-ci, new, and init.
- `alloconda inspect` now validates wheel structure and metadata: archive path
  safety and duplicate entries, top-level `.dist-info` files, `RECORD` file
  coverage with hashes/sizes, `WHEEL`/`METADATA`/filename tags and metadata
  consistency, and `Wheel-Version`/`Root-Is-Purelib` values. Missing hashes and
  unexpected `Wheel-Version` values are warnings; `--verify` exits non-zero on
  validation errors, and `--json` adds `record_entries`, `record_verified`,
  `warnings`, `valid`, `errors`, `dist_info_dir`, `dist_info_files`,
  `extension_files`, `wheel_tags`, and `filename_tags` with sorted keys.
- `alloconda build` now accepts `--project-dir` to select the project root
  containing `pyproject.toml`; `alloconda wheel-all` reports the resolved
  output directory in its completion message.
- Updated cookbook, Zig API, build backend, CLI, package, FAQ, getting-started,
  and README documentation for automatic stubs, nested submodules, and CLI
  init/inspect/build changes; added `allotest` tests for submodules and stubs,
  `alloconda` tests for stub generation and CLI init, inspect, build, and
  wheel-all behavior, and narrowed the `zigzon` `inspect-lib` glob to exclude
  generated stubs.
- Updated cookbook, type/API reference, build backend, CLI, and package
  documentation for buffer protocol slots, no-dict classes, Python memory
  allocators, richer conversions/wrappers, and ABI3 stable-ABI wheels; added
  `allotest` tests for buffer slots, no-dict classes, allocators, conversions,
  and wrappers, plus `alloconda` backend ABI3 tests.
- `alloconda init` now pins `build-system.requires` to the running source/git
  revision when invoked from a checkout and the commit is reachable from an
  `origin` remote-tracking branch, warning and keeping the plain requirement
  for unpushed or unreachable checkouts; released index installs keep plain
  PyPI requirements, while a local `--alloconda-path` checkout writes a local
  `file://` build requirement for the alloconda Python project and a
  `git+https` URL still controls only the `build.zig.zon` dependency
  ([#57](https://github.com/mattrobenolt/alloconda/issues/57)).
- Updated documentation for `alloconda sdist`, source-checkout
  `build-system.requires` pinning in `alloconda init`, and variadic and
  keyword-only method signature syntax across the CLI, build backend, FAQ, and
  Zig API references.
- Zig 0.17 optimize modes: the CLI, `[tool.alloconda] optimize`, and PEP 517
  build backend now use the canonical `debug`, `safe`, `fast`, and `small`
  names, with `-Doptimize=fast` as the default release build. Legacy `Debug`,
  `ReleaseSafe`, `ReleaseFast`, and `ReleaseSmall` names are still accepted as
  aliases.
- `Object.deinit()` on a borrowed wrapper is now a safe no-op, so
  `defer value.deinit()` works uniformly for borrowed and owned wrappers.
- Documented `toObject()` as returning a new owned reference without consuming
  the source wrapper, and documented the `b.lazyImport(@This(), "alloconda")`
  pattern for projects that mark alloconda as a lazy dependency in
  `build.zig.zon`.
- Ported to Zig 0.17. The Python C API bindings are translated at build time
  with the official `translate-c` package (pinned as the `translate_c`
  dependency) instead of `@cImport`.
- Switched the development environment to the `baskingspot/nix` flake-parts
  modules; the Zig toolchain is selected from `build.zig.zon` and the dev shell
  uses Python 3.15.
- Replaced Zig's built-in API reference with
  [baskingspot docgen](https://github.com/baskingspot/docgen); `just docs` runs
  `docgen` and then mdBook, and the `zig build docs` step was removed.
- CI runs through `nix develop --command just ci`, and workspace Justfiles run
  tools through `uv run --all-packages --all-groups --all-extras`; linting uses
  `ziglint`.
- Updated the example projects (`allotest`, `zigzon`, `fastproto`), `wheeltest`,
  and their tests for the Zig 0.17/Python 3.15 toolchain and renamed APIs.
- Documented the Python version split between the 3.14+ CLI/build backend and
  the 3.11–3.15 extension targets, including a build-with-3.15 and
  test-from-wheels GitHub Actions example, `python-version` list handling for
  single-wheel builds, `uv build --sdist` as the sdist path, and `package-dir` /
  `__init__.py` behavior.
- Refreshed documentation for ownership, error handling, type conversions, and
  class/module examples, and aligned README and CLI documentation with the
  current project layout.
- Ergonomic API updates: expanded automatic Zig-to-Python error mappings, debug
  checks for object ownership misuse, and `anytype` inference for common object
  and container calls.
- Clarified ownership documentation: helper methods never consume wrapper
  arguments, and `List.init(n)` preallocates `n` NULL slots for fixed-size
  construction while `List.init(0)`, `List.fromSlice`, and `List.from` build
  lists by appending or from values.

### Removed

- Removed Windows support: dropped the `--include-windows` flag, Windows wheel
  targets, `.pyd`/`.dll` handling, and Windows target inference. Alloconda now
  targets macOS and Linux only
  ([#15](https://github.com/mattrobenolt/alloconda/issues/15)).
- Removed pre-3.11 `@hasDecl` compatibility guards from the FFI, module, and type
  layers; Python 3.11 is now the minimum supported version for extension targets
  and wheels.
- Dropped Python 3.10 support for extension targets and wheels.

### Fixed

- Scaffold now writes a minimal `README.md` when one is missing and sets
  `[project] readme` so `twine check --strict` and `alloconda publish`
  preflight pass, and new `pyproject.toml` files default to
  `requires-python = ">=3.11"` while preserving existing metadata.
- Source-only sdists now exclude built extension binaries (`.so`, `.dylib`,
  `.pyd`), alloconda-generated stubs and their accompanying `py.typed`
  markers, and `uv.lock`.
- `alloconda inspect` now derives `extension_suffix` from the wheel archive
  instead of the host interpreter, falling back to the host suffix when the
  wheel has no extension file.
- `alloconda generate-ci --no-publish` now omits publish next steps and only
  suggests pushing a tag to build and check distributions.
- Failed dependency fetches during `alloconda new` now roll back created files
  and directories (and any newly created `.zig-cache`/`zig-out` directories).
- Non-TTY spinner output now emits periodic elapsed-time heartbeat lines so
  long-running non-interactive runs do not appear stuck.
- Widened the `uv_build` requirement to `>=0.9.18,<0.15.0` to remove warnings
  under current uv.
- Fixed temporary `memoryview` reference leaks in `py.IoReader`/`py.IoWriter`
  read/write paths and stopped zero-progress Python writes from spinning by
  reporting `write failed`/`flush failed` instead.
- Integrated struct-based options parameters with typed IO adapter handling:
  options dispatch now marks, auto-cleans, and flushes managed IO adapter
  parameters (including defaults and `*args` paths), and uses parameter
  annotations (`Iterable[T]`) for option fields and fixed parameters in
  generated stubs.
- Made module-name detection resilient when `lief` cannot be imported or loaded
  (for example, a missing `libstdc++.so.6` in NixOS `uv` isolated build
  environments): fall back to `nm` (`readelf` as a secondary on Linux), then to
  the Zig library filename (`lib_pgz.so` -> `_pgz`), before raising. Documented
  the fallback order and that `[tool.alloconda] module-name` / `--module`
  bypasses detection.
- `run_zig_build` now reports a failed `zig build` with a concise `zig build
  failed (exit code N)` CLI error instead of letting a `CalledProcessError`
  traceback escape; compiler output still streams to stderr.
- Direct `zig build` Python header detection now queries `python3` for
  `sysconfig.get_path('include')`, validates that the directory exists, and
  falls back to `python3-config --includes` before panicking with an install
  hint. This avoids nonexistent header paths from `python3-config` in Nix
  shells.
- Fixed PEP 517 `build_wheel` (for example `uv build`) crashing when
  `[tool.alloconda] python-version` is a list. It now uses the same
  normalization as the CLI: a string or one-element list is accepted, while a
  multi-element or invalid list raises a clear error pointing to
  `--python-version` or `alloconda wheel-all`.
- Fixed `zig build --cache-poison=disallowed` panicking while resolving Python
  headers from `ALLOCONDA_PYTHON_INCLUDE` or `python3-config --includes`; the
  configure cache is still poisoned for normal builds but not when poisoning is
  disallowed.
- Fixed `build_sdist` (and `uv build` sdists) including `.direnv` directories
  and `.envrc` files, which could package absolute symlinks from direnv
  environments; sdist creation also skips symlinks instead of following them
  outside the project tree.
- Removed the debug-build panic when `deinit()` is called on a borrowed
  `py.Object`; borrowed wrappers now release nothing.
- Fixed `alloconda wheel` crashing when `[tool.alloconda] python-version` is a
  list. A single-element list is accepted as the wheel's version; a
  multi-element list raises a clear error pointing to `--python-version` or
  `alloconda wheel-all`
  ([#53](https://github.com/mattrobenolt/alloconda/issues/53)).
- Made helper methods non-consuming for owned wrapper arguments: passing a
  `py.Object`, `py.List`, `py.Tuple`, `py.Dict`, or `py.Bytes` to `setAttr`,
  `append`, `set`, `setItem`, or `call` now takes its own reference and leaves
  the caller's wrapper valid, including on error. Fixed the related
  double-decrefs on failed list/tuple `set` calls and made `Object.from` always
  create a new reference
  ([#52](https://github.com/mattrobenolt/alloconda/issues/52)).
- Exposed a `__dict__` getset descriptor backed by
  `PyObject_GenericGetDict`/`PyObject_GenericSetDict` for managed-dict classes
  on Python 3.12+, so stateful class instances restore attributes through
  `vars()`, `copy`, and `pickle` while keeping the Python 3.11
  `tp_dictoffset`/member path working and coexisting with `py.property`
  ([#51](https://github.com/mattrobenolt/alloconda/issues/51)).
- Fixed class and custom exception `__module__` metadata to use the runtime
  importable module name instead of the compile-time extension name, and
  accepted already-qualified `py.exception` names, so instances can be pickled
  and unpickled
  ([#50](https://github.com/mattrobenolt/alloconda/issues/50)).
- Fixed the Cloudflare Pages docs deployment configuration so `/` and
  `/zig-docs/` serve `index.html` instead of returning 404.
- Updated end-to-end workflows for verbose flag placement, Python include
  detection, and the three Zig resolution paths.
