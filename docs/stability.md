# API stability and deprecation policy

This page describes alloconda's compatibility guarantees: what counts as public
API, what kinds of changes can appear in each release, how deprecations work,
and which toolchain versions are supported. It applies from `0.1.0` onward.

## Versioning and compatibility

Alloconda follows [Semantic Versioning](https://semver.org/) (`MAJOR.MINOR.PATCH`)
for the `alloconda` package, the CLI and PEP 517 build backend it provides, and
the Zig library released alongside it.

- **`0.1.x` is stable.** No breaking changes are made in `0.1.x` releases.
  Patch releases (`0.1.1`, and so on) contain bug fixes, documentation updates,
  and non-breaking additions. Public APIs, CLI invocations, configuration keys,
  and generated artifacts that work with `0.1.0` continue to work with later
  `0.1.x` releases.
- **Breaking changes before `1.0.0` require a minor release.** After `0.1.0`,
  breaking changes can only land in a new minor version (`0.2.0`, `0.3.0`, ...)
  and only after the deprecation notice described below. Minor releases may
  also add features, public APIs, CLI commands and flags, and configuration
  keys.
- **`1.0.0` is the stability goal.** Alloconda aims to reach `1.0.0` once the
  post-0.1.2 work and documented limitations (see
  [Roadmap](roadmap.md#after-012-pre-100)) have settled and the API is
  explicitly stabilized. At and after `1.0.0`, Semantic Versioning applies in
  full:
  breaking changes require a new major version (`2.0.0`, ...), and deprecated
  APIs are removed no earlier than the next major release.
- **Prereleases**, such as `0.2.0rc1`, are published for testing and follow the
  compatibility expectations of the release they precede.

Pin the CLI and build backend to the same exact version for reproducible builds
and CI (see [Pinning the CLI and build
backend](build-backend.md#pinning-the-cli-and-build-backend)); `alloconda init`
also pins the Zig dependency to a specific revision. Mismatched CLI and backend
versions are not covered by this policy because they can produce different
artifacts for the same project.

## What counts as public API

The following surfaces are public API and are covered by this policy.

### Zig library

- Declarations exported from `src/root.zig` (the `py` namespace), including the
  types, functions, option fields, error sets, and documented compile-time or
  runtime behavior reachable through them.
- The ownership and conversion rules documented in [Working with Python
  types](types.md), the binding forms documented in [Writing modules](zig-api.md),
  the error helpers documented in [Error handling](errors.md), and the generated
  Zig API reference.
- Files under `src/` other than `src/root.zig` and its public re-exports, along
  with internal helper modules and tests, are implementation details and may
  change without notice.

### Python-facing bindings and stubs

- Python-facing behavior produced by public Zig declarations: Python-visible
  argument names and kinds (positional-only, keyword-only, variadic), defaults,
  return conversions, exception types raised, and documented call semantics.
- Generated type stubs as a generated artifact: emitted declarations,
  annotations, `__all__`, and nested submodule rendering described in
  [Writing modules](zig-api.md#type-stubs-pyi). Hand-written `.pyi` stubs belong
  to the user and are preserved.
- The documented `alloconda` Python package surface: `alloconda.__version__`,
  the `alloconda` console script, and the PEP 517 hooks exposed by
  `alloconda.build_backend`. Undocumented modules and helper functions inside
  the `alloconda` package are internal.

### CLI, build backend, and configuration

- Commands and flags documented in the [CLI guide](python-cli.md) and
  `python/alloconda/README.md`: `new`, `init`, `build`, `develop`, `wheel`,
  `wheel-all`, `sdist`, `publish`, `generate-ci`, `inspect`, `inspect-lib`,
  `python fetch`, and `cache`, including documented defaults and success/failure
  behavior.
- PEP 517 build backend hooks (`build_wheel`, `build_sdist`, `build_editable`,
  and metadata hooks) and their documented behavior.
- `[tool.alloconda]` keys, PEP 517 config settings, and documented environment
  variables (`ALLOCONDA_PBS_CACHE`, `PYTHON`, `NO_COLOR`, `FORCE_COLOR`),
  including documented accepted values and defaults.

### Generated artifacts

- Wheel and sdist structure and metadata produced by the CLI and build backend
  as documented: wheel tags (including opt-in `cp3XX-abi3` tags), extension
  suffixes, `.dist-info` contents (`METADATA`, `WHEEL`, `RECORD`, `licenses/`),
  sdist `PKG-INFO`, and include/exclude behavior.
- Generated stub installation (`<module>.pyi` and `py.typed`), generated
  `__init__.py` behavior and overwrite rules, scaffold files from `init`/`new`,
  and the GitHub Actions workflow from `generate-ci`, as documented.
- Template formatting, comments, and other generated file details may be
  refined between releases as long as the documented structure, tags, and
  behavior stay compatible. Generated projects own their copies of scaffolded
  files after generation.

### Not public API

- **Raw CPython bindings.** `py.c` and `py.ffi.c` are escape hatches that expose
  CPython C API declarations translated for the target Python version; they are
  not covered by alloconda's Semantic Versioning guarantees. Their contents can
  change when Python headers, `translate-c`, or the minimum supported Python
  version change. Using them bypasses alloconda's wrapper guarantees, and code
  using them must follow CPython's reference-counting rules. In ABI3 builds,
  direct `py.c` / `py.ffi.c` use must stay within the Python limited API; see
  [ABI3 limitations](build-backend.md#abi3-limitations). Other undocumented
  helpers inside `py.ffi` are likewise internal unless documented.
- Undocumented modules, templates, and internal helpers in the `alloconda`
  Python package.
- The example projects and test packages in the repository (`python/allotest`,
  `python/zigzon`, `python/fastproto`, and `python/wheeltest`).
- Exact error message wording, docstrings, log and spinner formatting, compiler
  command lines, and performance characteristics. Exception types and
  documented error behavior are covered.

## Additions are non-breaking

New public declarations, new optional fields with defaults, new CLI commands
and flags, new configuration keys with backward-compatible defaults, and new
generated metadata or files are non-breaking additions. They can appear in
patch or minor releases without changing the compatibility expectations for
existing usage. Behavior fixes that make an implementation match documented
behavior or CPython semantics are also non-breaking.

## Deprecation process

Deprecations follow a predictable lifecycle:

1. **Announce.** A deprecated public API or behavior is documented in the
   relevant guide or CLI help and listed under `Deprecated` in `CHANGELOG.md`,
   with the replacement or migration path.
2. **Keep it working.** Deprecated APIs remain functional during the notice
   period.
3. **Minimum notice.** When practical, deprecated public API receives at least
   one minor release of notice before removal. Within `0.1.x`, deprecated APIs
   are not removed and remain functional for the rest of the `0.1.x` line; the
   earliest removal is a later minor release (`0.2.0` or later). At and after
   `1.0.0`, deprecated APIs remain available through at least one minor release
   and are removed only in a major release.
4. **Remove.** Removal is listed under `Removed` in `CHANGELOG.md` with a
   migration note.

When practical, alloconda also provides a compatibility shim or a warning
pointing at the replacement during the notice period. A shorter notice may be
necessary for security fixes, severe correctness bugs, or changes required by
an upstream CPython, Zig, or platform compatibility break; any such change is
still documented in `CHANGELOG.md` with migration guidance. This policy does
not cover undocumented internals, raw `py.c` / `py.ffi.c` declarations, exact
message text, or log formatting.

## Alpha-era prerelease APIs

The `0.0.1a1` through `0.0.1a9` releases were alpha prereleases and did not
carry compatibility guarantees. APIs that were public and documented in those
prereleases and remain in `0.1.0` are now stabilized for the `0.1.x` line: they
are covered by the no-breaking-change guarantee and can only be changed or
removed through the deprecation process above. Documented caveats, such as the
ABI3 limited-API limitations and generated stub coverage limits, continue to
apply as documented.

## Supported versions and platforms

The `0.1.2` support ranges are:

- **Extension targets and wheels:** CPython 3.11–3.15. Opt-in ABI3 wheels
  (`cp3XX-abi3`) have a minimum target of Python 3.11 and the documented
  [limited-API limitations](build-backend.md#abi3-limitations). ABI3 builds
  targeting Python 3.15+ use CPython's stable
  `PyObject_CallFinalizerFromDealloc` finalizer path; remaining ABI3 caveats
  are inherent to the limited API.
- **CLI and build backend:** Python 3.14+ (Python 3.15 is recommended and used
  in the examples). Running the CLI or build backend on older Python versions
  is unsupported.
- **Zig:** Zig 0.17, as declared by `minimum_zig_version` in `build.zig.zon`,
  or the optional `ziglang` PyPI package (`alloconda[zig]`).
- **Platforms:** macOS, manylinux, and musllinux. Windows is not supported
  (evaluated in [#84](https://github.com/mattrobenolt/alloconda/issues/84);
  restoration is deferred).

Adding support for newer Python, Zig, or platform versions is non-breaking and
is announced in the changelog. Removing support for a previously supported
Python, Zig, or platform version is treated as a breaking change: before
`1.0.0` it requires a minor release (`0.2.0` or later), and at or after
`1.0.0` it requires a major release. Patch releases keep the supported ranges
listed above.

## See also

- [Roadmap](roadmap.md): shipped milestones and post-0.1.2 status.
- [Packaging](build-backend.md): build backend, ABI3, and pinning guidance.
- [CLI guide](python-cli.md): commands, flags, and configuration.
- [Changelog](https://github.com/mattrobenolt/alloconda/blob/main/CHANGELOG.md):
  release-by-release changes, including deprecations and removals.
