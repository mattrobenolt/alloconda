# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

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
  not ship an async runtime or hide an event loop, and `am_send` / async
  generators remain out of scope.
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

- Updated cookbook, type/API reference, build backend, CLI, and package
  documentation for buffer protocol slots, no-dict classes, Python memory
  allocators, richer conversions/wrappers, and ABI3 stable-ABI wheels; added
  `allotest` tests for buffer slots, no-dict classes, allocators, conversions,
  and wrappers, plus `alloconda` backend ABI3 tests.
- `alloconda init` now pins `build-system.requires` to the running source/git
  revision when invoked from a checkout (or warns that PyPI may be behind if
  the revision cannot be determined), while released index installs keep plain
  PyPI requirements and `--alloconda-path` local dependency behavior is
  preserved ([#57](https://github.com/mattrobenolt/alloconda/issues/57)).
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
