# CLI guide

The `alloconda` CLI builds, installs, and packages your extension module. This
guide assumes you run it via `uvx`. The CLI and build backend require Python
3.14 or newer; the extensions and wheels it builds can target Python 3.11–3.15.
Run `uv sync` and the CLI under Python 3.14+ (3.15 is recommended), and test
built wheels with each target Python; running `uv sync` under Python 3.11–3.13
can fail during build isolation. `[project] requires-python` in
`pyproject.toml` controls which Python versions can install your project and
its wheels; a generated scaffold sets it to `>=3.11`, separate from the CLI and
build backend's Python 3.14+ requirement. See [Packaging](build-backend.md) for
the recommended build-and-test workflow.

## Running via uvx

Use `uvx` to run the CLI:

```bash
uvx alloconda build
uvx alloconda wheel
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

### Pinning the CLI and build backend

Alloconda is pre-1.0, and the `0.1.x` line follows the [API stability
policy](stability.md) with no breaking changes. Unpinned `uvx alloconda`
commands follow the latest PyPI release and can pick up behavior changes
between builds. For reproducible builds and CI, pin the CLI and the build
backend to the same exact version:

```bash
uvx alloconda==0.1.2 build
uvx alloconda==0.1.2 wheel-all --python-version 3.15 --include-musllinux
# Equivalent when you need a more complex requirement:
uvx --from alloconda==0.1.2 alloconda build
```

In `pyproject.toml`, use the same version in `[build-system] requires`:

```toml
[build-system]
requires = ["alloconda==0.1.2"]
build-backend = "alloconda.build_backend"
```

Use `alloconda[zig]==0.1.2` when you rely on the `ziglang` PyPI package.
Keeping the CLI and backend versions aligned avoids differences between
`alloconda ...` commands and PEP 517 builds (`uv build`, `pip install`).
Released installs write a plain `alloconda` requirement from `init`; a source
checkout can write a git commit pin when the commit is reachable from `origin`.
For a reproducible project, pin both sides explicitly. The generated workflow
from `alloconda generate-ci` also contains unpinned `uvx` commands; see
[Pinning the generated workflow](publish.md#pinning-the-generated-workflow).

## Scaffold

```bash
uvx alloconda init --name hello_alloconda
```

`alloconda init` creates `build.zig`, `build.zig.zon`, `src/root.zig`, a
minimal `README.md` when one is missing, and a
`python/<project_name>/__init__.py` package directory. If a `pyproject.toml`
exists, it adds the `build-system` and `[tool.alloconda] package-dir` entries;
if one is missing, `alloconda init` creates a basic `pyproject.toml` with
`[project]` metadata, `requires-python`, an empty dependency list, and the
alloconda build backend. Current scaffolds write a minimal `README.md`
when one is missing and set `[project] readme = "README.md"`: when creating
`pyproject.toml` they also set `requires-python = ">=3.11"`, and when
`pyproject.toml` already exists they add `readme` only when it is absent,
preserving an existing `readme`, a dynamic `readme`, and `requires-python`.
`twine check --strict` and `alloconda publish` require long-description
metadata. If your `pyproject.toml` came from an older release or was not run
through current `init` and lacks a `readme` field (for example one created by
`uv init --bare`), add a `README.md` and `readme = "README.md"` before
publishing; do not add a duplicate key if `readme` already exists. Existing
`requires-python` metadata is preserved; older scaffolds may have recorded the
Python that ran the CLI (for example `>=3.15`), so lower it if your project
supports Python 3.11–3.14. Pass `--alloconda-path` to use a local alloconda
checkout instead of fetching.

To create the project directory and scaffold it in one command, use
`alloconda new`:

```bash
uvx alloconda new hello_alloconda
```

`alloconda new [PATH]` creates `PATH` (default: current directory) when needed
(or uses an empty existing directory), then writes the same files as `alloconda init`, including
`pyproject.toml` when absent. It refuses to scaffold into a non-empty directory
unless `--force` is passed. Options mirror `init`: `--name`, `--module-name`,
`--alloconda-path`, `--force`, and `--use-pypi-zig`.

While resolving the project fingerprint and fetching the alloconda dependency,
`init` and `new` show an animated spinner on interactive terminals and
single-line status messages (with completion lines) in non-interactive, CI, and
verbose logs; long-running non-interactive steps also emit periodic
elapsed-time heartbeat lines. Project fingerprints are computed locally without
invoking Zig. On a machine with a cold Zig global cache, the first `init` or
`new` that fetches the default dependency can still spend about a minute in
`zig fetch` while Zig 0.17 compiles its build runner; repeat runs are usually
about a second, and `--alloconda-path` scaffolds do not invoke Zig. This time is
Zig cache warmup, not the generated project's build cost, and the initial cost
depends on the host and Zig cache state. Pass `-v` (for
example `uvx alloconda -v new ...`) to print the underlying commands.

For a released alloconda install, the generated `[build-system] requires` is
`alloconda` (or `alloconda[zig]` when no system Zig is on `PATH`). When
`alloconda init` runs from a source/git checkout, detected through PEP 610
`direct_url.json` or the source tree, the requirement is pinned to the running
revision, for example
`alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@<commit>#subdirectory=python/alloconda`,
but only when that commit is reachable from an `origin` remote-tracking branch.
If the checkout has no usable git remote or revision, or the current commit has
not been pushed to `origin`, `alloconda init` warns that the commit is not
published (and PyPI may be behind) and falls back to the plain
`alloconda`/`alloconda[zig]` requirement instead of generating an uninstallable
git pin. Push the commit or pass `--alloconda-path` to build from local source.

When `--alloconda-path` points at a local alloconda checkout (the repository
root or its `python/alloconda` project), `alloconda init` uses a local file
requirement for `[build-system] requires`, for example
`alloconda[zig] @ file:///path/to/alloconda/python/alloconda`, matching the
`.path` dependency it records in `build.zig.zon`. A `git+https` URL for
`--alloconda-path` only controls the Zig dependency in `build.zig.zon` and is
passed to `zig fetch` unchanged.

When `--alloconda-path` is omitted, `alloconda init` and `alloconda new` choose
the alloconda Zig dependency ref from the running CLI:

- Released installs use the matching release tag, for example
  `zig fetch --save=alloconda git+https://github.com/mattrobenolt/alloconda#v0.1.2`,
  which records `.url = "git+https://github.com/mattrobenolt/alloconda?ref=v0.1.2#<commit>"`
  and a content `.hash` in `build.zig.zon`.
- Source or git checkouts pin an exact release tag at `HEAD` when present,
  otherwise the running commit when it is reachable from an `origin`
  remote-tracking branch (using the checkout's normalized origin URL).
- Unreleased or unpushed checkouts, or checkouts whose remote or revision
  cannot be determined, warn and fall back to the `main` branch ref, which may
  include unreleased changes; pass `--alloconda-path` with a local checkout to
  pin local source instead.

Zig 0.17 accepts the ref in the URL fragment (`#<ref>`);
`zig fetch --save=alloconda` resolves it to a commit and writes the
`?ref=<ref>#<commit>` URL plus hash into `build.zig.zon`.

## Build

```bash
uvx alloconda build
```

Builds the Zig project, detects the `PyInit_*` symbol, and copies the extension
into the package directory. Use `--project-dir` to point at the project root,
and `--package-dir` if the CLI cannot infer the package directory.

## Package directory and `__init__.py`

`--package-dir` (or `tool.alloconda.package-dir`) points at the Python package
directory itself, not its parent. It may be a top-level package directory such
as `sourcemap` instead of `python/sourcemap`; the directory name becomes the
installed package name. If unset, the CLI searches the project root, `src/`,
`python/`, and `python/src/` for a directory matching the project name or
containing `__init__.py`.

`build` and `develop` install the extension into the source package directory, as
do PEP 517 editable builds. `wheel` and `wheel-all` copy the package into a
temporary staging directory first, so `__init__.py` handling does not modify
your source tree.

`__init__.py` handling is the same across commands:

- Missing or empty `__init__.py`: alloconda writes a generated `__init__.py`
  that re-exports the extension module.
- Existing non-empty `__init__.py` without the alloconda marker: left unchanged;
  `--force-init` (or `force-init = true`) overwrites it.
- Existing generated `__init__.py` (contains `Generated by alloconda`):
  rewritten to match the current module name.
- `--no-init` (or `no-init = true`): skip all `__init__.py` handling. If both
  `--no-init` and `--force-init` are set, `--no-init` wins.

`wheel` and `wheel-all` accept the same `--no-init` and `--force-init` flags,
and the build backend reads `no-init` and `force-init` from `[tool.alloconda]`
or PEP 517 config settings.

## Type stubs and `py.typed`

`zig build` writes `<module>.pyi` to `zig-out/lib/`, and `alloconda build` /
`develop` copy it into the package directory. `wheel` and `wheel-all` copy it
into the staged wheel. Nested submodules are included in the same
`<module>.pyi` as `types.ModuleType` declarations, so no additional files are
installed. Existing hand-written `<module>.pyi` files without the alloconda
header are preserved; generated stubs are refreshed on rebuild, and an empty
`py.typed` marker is added whenever a generated stub is installed. A
hand-written stub does not get that marker automatically: add an empty
`py.typed` file at the package root yourself when packaging it.

Generated stubs map Zig metadata to built-in annotations and `Any`; they do not
read or synthesize custom `type` aliases, generics (`TypeVar`), `Protocol`
declarations, `AsyncIterator`, or `Awaitable`. For those constructs, or for
precise types behind `py.Object`/`Any`, keep a hand-written `.pyi` stub (and
optionally a hand-written `__init__.pyi`). See [Type stubs](zig-api.md#type-stubs-pyi)
and [Custom aliases, generics, unions, and async
types](zig-api.md#custom-aliases-generics-unions-and-async-types).

## Develop

```bash
uvx alloconda develop
```

Performs an editable install via `pip install -e .` (or `uv pip` if available).
`develop` builds the extension (debug by default; pass `--release` for an
optimized build), installs it into the source package directory, refreshes the
generated stub, and installs the editable package once.

When `uv` is used, `develop` also records the active debug/release mode and any
CLI build overrides for the project package in
`[tool.uv.config-settings-package]` in `pyproject.toml` (or the uv workspace
root). uv compares those PEP 517 config settings with the installed editable
package's build metadata on the next `uv run` or `uv sync`; recording them keeps
the editable install fresh, so a normal `uv run` imports immediately without
rebuilding or reinstalling the package. Values already configured in
`[tool.alloconda]` are read by the build backend and are not duplicated. If the
settings cannot be recorded (for example, `pyproject.toml` has no `[project]`
name), `develop` falls back to passing `--config-settings` on the install
command and warns that the next `uv run` may reinstall once. A project-level
`uv.toml` takes precedence over `[tool.uv]`; configure matching
`config-settings-package` there or run `uv run --no-sync` if you use one.

Editable installs do not watch files. After editing `src/root.zig` or other Zig
sources, rerun `alloconda develop` (or `alloconda build` to rebuild the
extension in the package directory without reinstalling), then re-import in a
new Python process:

```bash
uvx alloconda develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

An extension module that was already imported in a running Python process is
not replaced by a rebuild.

## Testing and type checking

The scaffold does not include tests or configure a linter or test runner. Add
your own tests and development dependencies for the tools you prefer (for
example `pytest` for tests and `ruff` for linting). A quick smoke check in the
project environment:

```bash
uv run python -c "import hello_alloconda; assert hello_alloconda.hello('alloconda') == 'alloconda'"
```

To test the packaged artifact rather than the source tree, add tests under
`tests/` (see the [tutorial](getting-started.md#6-test-and-check-types) for a
minimal example), build a wheel with Python 3.15, install it into a clean
environment without dependencies, and run pytest. Adjust the install step for
your project's runtime and test dependencies:

```bash
uvx --python 3.15 alloconda wheel
uv venv --python 3.15 .venv-test
uv pip install --python .venv-test/bin/python --no-deps dist/*.whl
uv pip install --python .venv-test/bin/python pytest
.venv-test/bin/python -m pytest
```

`build` and `develop` install the generated `<module>.pyi` stub and a `py.typed`
marker, so type checkers such as mypy or ty can validate a consumer against the
generated types. See
[Packaging](build-backend.md#python-versions-for-building-and-testing) for the
wheel matrix and testing each target Python 3.11–3.15.

## Wheels

```bash
uvx alloconda wheel
uvx alloconda wheel-all
```

`wheel` builds a single wheel for the current platform. `wheel-all` builds a
matrix across Python versions and platforms. Cross-compilation is a first-class
feature: you can target manylinux, musllinux, and macOS from one host. Windows
is not supported (evaluated in
[#84](https://github.com/mattrobenolt/alloconda/issues/84); restoration is
deferred). Missing headers are
fetched automatically; use `--no-fetch` to disable.

### Stable ABI (abi3) builds

`build`, `wheel`, `wheel-all`, and `develop` accept `--abi3` to compile against
CPython's limited API, plus `--abi3-version` (alias `--abi-version`) to choose
the minimum Python version (default `3.11`):

```bash
uvx alloconda build --abi3 --abi3-version 3.11
uvx alloconda wheel --abi3 --python-version 3.11 --manylinux 2_28 --arch x86_64
uvx alloconda wheel-all --abi3 --python-version 3.11 --include-musllinux
uvx alloconda develop --abi3
```

Or configure it in `[tool.alloconda]`:

```toml
[tool.alloconda]
abi3 = true
abi3-version = "3.11"
```

`abi3` may also be a version string such as `abi3 = "3.12"`. The minimum
version comes from `--abi3-version` / `abi3-version` first, then
`--python-version` / `python-version`, then the default 3.11. ABI3 wheels are
tagged `cp3XX-abi3-<platform>` (for example
`cp311-abi3-manylinux_2_28_x86_64`) and use the `.abi3.so` extension suffix by
default; both the wheel filename and `.dist-info/WHEEL` `Tag:` use the ABI3
tag. Pass `--ext-suffix` only if you need to override the default suffix.

With `wheel-all`, ABI3 builds one wheel per target platform using the chosen
minimum version (the lowest version when several `--python-version` values are
given, or `abi3-version`/3.11 by default) instead of repeating a wheel for every
Python version. With `wheel --abi3`, passing `--python-version 3.11` selects
python-build-standalone 3.11 headers, which is the recommended way to build a
wheel that loads on Python 3.11 and newer. Cross builds (`--manylinux`,
`--musllinux`, or `--zig-target`) without `--python-version` fall back to the
chosen minimum version's cached headers. `build` and `develop` use the local
Python include path and emit `-Dabi3=true -Dabi3-min-version=<version>` for
Zig.

ABI3 limitations (raw `py.c`/`py.ffi.c` limited-API use, the manual
`__del__` finalization fallback for Python 3.11–3.14, inline `__dict__` and
`__basicsize__` layout checks, custom `__getstate__`/`__setstate__` for inline
payload pickling, and the Python 3.11 minimum) are documented in
[ABI3 limitations](build-backend.md#abi3-limitations).

## Source distributions

```bash
uvx alloconda sdist
```

`alloconda sdist` builds a `<dist>-<version>.tar.gz` using the same builder as
the PEP 517 `build_sdist` backend (`uv build --sdist` also works). Use
`--project-dir` to point at a project root and `--out-dir` to choose the output
directory (default `dist/`; `[tool.alloconda] out-dir` sets the default).

The archive contains `<dist>-<version>/PKG-INFO` generated from the same Core
Metadata as wheel `METADATA`, including PEP 621 and PEP 639 fields, plus
`pyproject.toml`, `build.zig`, `build.zig.zon`, the `src/` and package source
trees, README, and license files. Generated/VCS/direnv/venv/`zig-pkg`/cache
artifacts and symlinks are skipped. `include` and `exclude` under
`[tool.alloconda]` filter optional files while required project files, source
trees, and license files are retained; `license-files` matches are always
included.

## Publish

```bash
uvx --python 3.15 alloconda publish --python-version 3.15 --include-musllinux --yes
```

`alloconda publish` builds wheels with the same matrix as `alloconda wheel-all`
and builds an sdist with `alloconda sdist`, then verifies the files with
`twine check --strict` (using `twine` or `uvx twine`) and uploads them with
`uv publish` when available or `twine upload` otherwise. It respects
`[tool.alloconda]` settings such as `python-version`, `targets`, `abi3`,
`out-dir`, and `publish-sdist`. `twine check --strict` requires
long-description metadata, so `[project] readme` must reference an existing
README; current scaffolds write `README.md` and set `readme = "README.md"` in
a generated `pyproject.toml`, and current `init`/`new` also add
`readme = "README.md"` to an existing `pyproject.toml` when absent (preserving
existing `readme`/dynamic metadata and `requires-python`). Older scaffolds or
projects not run through current `init` may need `readme = "README.md"` added
manually; do not add a duplicate key if it already exists.

Options:
- `--repository` / `--repository-url`: index name (for example `pypi` or
  `testpypi`) or explicit upload endpoint
- `--token`, `--username`, `--password`: upload credentials; prefer environment
  variables such as `UV_PUBLISH_TOKEN`, `TWINE_USERNAME`, and `TWINE_PASSWORD`
  (secrets are passed to the uploader through the environment and are never
  printed)
- `--skip-build`: upload existing files in the output directory instead of
  rebuilding
- `--skip-check`: skip `twine check --strict`
- `--yes`: skip the confirmation prompt; required in non-interactive mode
- `--project-dir`, `--out-dir` (alias `--dist-dir`)
- `--sdist/--no-sdist`: build and upload an sdist in addition to wheels
  (default: `true` or `[tool.alloconda] publish-sdist`)
- Wheel build flags forwarded to `wheel-all`: `--python-version`, `--all`,
  `--target`, `--include-musllinux`, `--abi3`, `--abi3-version`

Use `--yes` in CI and agent workflows; without it, publish prompts in a terminal
and exits with an error in non-interactive mode. PyPI trusted publishing is an
OIDC flow and works best in CI (`--token` and other credentials are for local
or scripted uploads). See [Publishing wheels](publish.md) for details.

## Generate a CI workflow

```bash
uvx --python 3.15 alloconda generate-ci
```

`alloconda generate-ci` emits a GitHub Actions workflow at
`.github/workflows/publish.yml` (by default) with pinned setup, build, check,
artifact, and PyPI trusted-publishing steps. Options:
- `--name`: workflow name and default filename stem (default: `Publish`)
- `--out`: output file path or existing directory
- `--project-dir`: project root containing `pyproject.toml`
- `--publish/--no-publish`: include or omit the trusted-publishing job
- `--force`: overwrite an existing workflow file (refused without `--force`)

With `--no-publish`, the generated workflow only builds and checks
distributions, so no PyPI trusted-publisher configuration is needed. The
generated build steps invoke `uvx --python 3.15 alloconda ...` and
`uvx twine check ...` without version pins; pin them (for example
`alloconda==0.1.2`) for reproducible CI, matching the pinned build backend in
`pyproject.toml`.

The generated workflow runs `wheel-all` and `sdist`. Its build matrix is
controlled by the project configuration evaluated at generation time or by
editing the generated commands:

- `[tool.alloconda] python-version = ["3.11", "3.12", "3.13", "3.14", "3.15"]`
  makes `generate-ci` omit the default single-version flag; `wheel-all` then
  builds all configured versions. By default the generated command uses
  `--python-version 3.15 --include-musllinux`.
- `[tool.alloconda] targets = [...]` is read by `wheel-all` and replaces the
  default targets, so include any musllinux or arch targets explicitly. The
  generated command still passes `--include-musllinux`, but explicit `targets`
  take precedence in `wheel-all`.
- `[tool.alloconda] abi3 = true` (or `abi3 = "3.11"` / `abi3-version = "3.11"`)
  makes `generate-ci` omit the single-version flag and `wheel-all` emit one
  `cp3XX-abi3-<platform>` wheel per target (for example
  `cp311-abi3-<platform>` with minimum 3.11) instead of one per Python version.

For examples that test installed wheels across Python 3.11–3.15, ABI3 wheels,
and cross targets in the generated workflow, see [Customizing the generated
Python and target matrix](publish.md#customizing-the-generated-python-and-target-matrix).

## Inspect

```bash
uvx alloconda inspect dist/*.whl --verify
uvx alloconda inspect-lib zig-out/lib/libhello_alloconda.dylib
```

Inspect built wheels (`inspect`) or libraries (`inspect-lib`) and print derived
metadata. `inspect` validates the wheel structure as well as reading metadata:

- archive paths are relative and normalized (absolute paths, `..`, `.`,
  backslashes, and duplicate entries are reported);
- a single top-level `.dist-info` directory contains `WHEEL`, `METADATA`, and
  `RECORD`;
- `RECORD` lists every archive file, including itself with an empty hash and
  size, references no missing files, and its hashes and sizes match the archive
  bytes. Hash/size mismatches, malformed rows, duplicate paths, unsafe paths,
  and a missing `RECORD` self-entry are validation errors; missing hashes are
  warnings;
- `WHEEL` `Tag:` entries match the wheel filename tags (including compressed
  tags such as `cp313.cp314`), and `Wheel-Version`/`Root-Is-Purelib` are valid;
- `METADATA` `Name` and `Version` match the wheel filename and dist-info
  directory, and the wheel contains at least one extension module.

Pass `--verify` to exit non-zero when validation errors are found. `--json`
emits a single JSON object for one wheel or a JSON array for multiple wheels.
Keys include `wheel`, `extension_suffix`, `metadata`, `wheel_tags`,
`filename_tags`, `dist_info_dir`, `dist_info_files`, `extension_files`,
`record_entries`, `record_verified`, `valid`, `errors`, and `warnings`; keys are
sorted for stable output. For a wheel, `extension_suffix` is derived from the
extension file stored in the archive, so a cross-built wheel reports its target
suffix rather than the host suffix; `inspect-lib` reports the host suffix.

## Python headers for cross builds

```bash
uvx alloconda python fetch --version 3.14 --manylinux 2_28 --arch x86_64
```

This caches python-build-standalone headers for cross compilation.
The cache root follows `XDG_CACHE_HOME` (fallback `~/.cache/alloconda/pbs`) and can
be overridden with `ALLOCONDA_PBS_CACHE` or `--cache-dir`.

To inspect or clear the header cache:

```bash
uvx alloconda cache list
uvx alloconda cache path
uvx alloconda cache clear
```

## Cross-compilation guide

See the dedicated cross-compilation chapter for the recommended workflow and
flag combinations.

## Configuration (`tool.alloconda`)

You can set defaults in `pyproject.toml`:

```toml
[tool.alloconda]
module-name = "_hello_alloconda"
# Package directory itself; may be at the project root (e.g. "hello_alloconda").
package-dir = "python/hello_alloconda"
python-version = "3.14"
optimize = "fast"
# Optional stable-ABI build:
# abi3 = true
# abi3-version = "3.11"
```

Release builds are the default for `build`, `wheel`, `wheel-all`, and the build
backend; `develop` builds in debug mode unless `--release` is passed. Use
`--debug` or `--release` to override. For release builds, `--optimize` (or
`optimize` in `[tool.alloconda]`) accepts `debug`, `safe`, `fast`, or `small`;
`optimize` only affects release builds.
The legacy `Debug`, `ReleaseSafe`, `ReleaseFast`, and `ReleaseSmall` names are
still accepted as aliases. Any CLI flag can override these defaults.
`out-dir` sets the default output directory for `wheel` and `sdist`.
`python-version` may be a list for `wheel-all`; `wheel` and the build backend
(`uv build`) accept a string or a one-element list and otherwise require
`--python-version` or `wheel-all`. A multi-version list raises an error pointing
to those options.
