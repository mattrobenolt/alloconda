```
  ▜ ▜          ▌
▀▌▐ ▐ ▛▌▛▘▛▌▛▌▛▌▀▌
█▌▐▖▐▖▙▌▙▖▙▌▌▌▙▌█▌
```

Alloconda is Zig-first Python extensions with cross-compiled wheels.

## Supported Versions

- **Python (extension targets and wheels)**: 3.11 – 3.15
- **Python (alloconda CLI and build backend)**: 3.14+
- **Zig**: 0.17
- **Platforms**: macOS, manylinux, and musllinux; Windows is not supported

The CLI/backend requirement is separate from wheel targets: build with Python
3.14+ (3.15 recommended) and Zig, then install the built wheels under each
target Python 3.11–3.15. Running `uv sync` under 3.11–3.13 can fail during build
isolation because the `alloconda` backend requires Python 3.14+. The
`[project] requires-python` field controls which Python versions can install
your project and its wheels; when the scaffold creates `pyproject.toml`, it
sets `requires-python = ">=3.11"`, while older scaffolds may
have written the CLI's Python (for example `>=3.15`). Existing `pyproject.toml`
metadata is preserved; adjust it to the versions your project supports. See the
[packaging guide](https://alloconda.withmatt.com/build-backend.html#python-versions-for-building-and-testing)
for the recommended build-and-test workflow.

## Pinning the CLI and build backend

Alloconda is pre-1.0, and the `0.1.x` line follows the [API stability
policy](https://alloconda.withmatt.com/stability.html) with no breaking
changes. Unpinned `uvx alloconda` commands follow the latest PyPI release and
can pick up behavior changes between builds. For reproducible builds and CI,
pin the CLI and build backend to the same exact version:

```bash
uvx alloconda==0.1.2 build
uvx alloconda==0.1.2 wheel-all --python-version 3.15 --include-musllinux
# Equivalent when you need a more complex requirement:
uvx --from alloconda==0.1.2 alloconda build
```

In `pyproject.toml`, pin the same version:

```toml
[build-system]
requires = ["alloconda==0.1.2"]
build-backend = "alloconda.build_backend"
```

Use `alloconda[zig]==0.1.2` when you rely on the optional `ziglang` PyPI
dependency. Keeping CLI and backend versions aligned avoids differences between
`alloconda ...` commands and PEP 517 builds (`uv build`, `pip install`).
Released installs write a plain `alloconda` requirement from `init`; a source
checkout may write a git commit pin when that commit is reachable from
`origin`. For reproducible projects, pin both explicitly. The `alloconda
generate-ci` workflow also contains unpinned `uvx` commands; see the
[packaging guide](https://alloconda.withmatt.com/publish.html#pinning-the-generated-workflow).

## Global Options

Use `-v` or `--verbose` with any command for detailed debugging output:

```bash
alloconda -v build
```

Control color output with `NO_COLOR=1` or `FORCE_COLOR=1` environment variables.

## Commands

### `alloconda build`

Build the extension via `zig build`, detect the `PyInit_*` symbol, and copy the
compiled library into the Python package directory. Symbol detection uses
`lief` first and falls back to `nm` (then `readelf` on Linux) and finally the
library filename (for example `lib_pgz.so` -> `_pgz`) when `lief` cannot load,
such as in NixOS/`uv` isolated build environments missing `libstdc++`. Pass
`--module` or set `[tool.alloconda] module-name` to skip detection entirely.

```bash
uvx alloconda build
```

Options:
- `--release`: use `-Doptimize=fast` (release is the default)
- `--debug`: use `-Doptimize=debug`
- `--optimize`: release optimize mode (`debug`, `safe`, `fast`, or `small`)
- `--module`: override the `PyInit_*` module name
- `--lib`: path to a prebuilt library
- `--package-dir`: where to install the extension
- `--project-dir`: project root containing `pyproject.toml`
- `--ext-suffix`: override the extension suffix (useful for cross builds)
- `--zig-target`: Zig target triple for cross builds
- `--python-include`: cross-build Python include path
- `--abi3`: build against the Python limited API (stable ABI)
- `--abi3-version` (alias `--abi-version`): minimum Python version for `--abi3`
  (default: `3.11`)
- `--no-init` / `--force-init`: control `__init__.py` generation
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

### `alloconda wheel`

Build a wheel by staging the package, copying the compiled extension, and writing
`dist-info` metadata. This is intentionally lightweight and targets the common
PEP 427 path.

```bash
uvx alloconda wheel --python-tag cp312 --abi-tag cp312 --manylinux 2_28 --arch x86_64
```

Options:
- Tag selection: `--python-tag`, `--abi-tag`, `--platform-tag`
- Manylinux/musllinux helpers: `--manylinux`, `--musllinux`, `--arch`
- `--python-version` / `--pbs-target`: use cached python-build-standalone headers
- `--python-cache`: python-build-standalone cache directory
- `--project-dir`: project root containing `pyproject.toml`
- `--module`, `--lib`, `--package-dir`, `--zig-target`: shared build options
- `--release`, `--debug`, `--optimize`: build optimization (release is default)
- `--abi3`: build a stable-ABI wheel (`cp3XX-abi3-<platform>`)
- `--abi3-version` (alias `--abi-version`): minimum Python version for `--abi3`
  (default: `3.11`, or `--python-version` when set)
- `--ext-suffix`: override the extension suffix for cross builds (default for
  ABI3 is `.abi3.so`)
- `--out-dir`: wheel output directory (default: `dist/`)
- `--skip-build`: skip `zig build` if you already built the library
- `--no-init` / `--force-init`: control `__init__.py` generation in the
  staged wheel
- `--no-fetch`: disable automatic header downloads
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

Missing python-build-standalone headers are fetched automatically when
`--python-version` is specified. Use `--no-fetch` to require a pre-populated cache.
If `--python-tag` is omitted, it defaults from `--python-version` (e.g. `cp314`).

### `alloconda wheel-all`

Build a full wheel matrix across common platforms and Python versions.

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

Options:
- `--python-version` (repeatable) or `--all` for every available version
- `--target` to override the default platform list
- `--include-musllinux` to add musllinux targets
- `--abi3`: build one stable-ABI wheel per platform for the chosen minimum
  Python version
- `--abi3-version` (alias `--abi-version`): minimum Python version for `--abi3`
  (default: `3.11`, lowest requested `--python-version`, or config value)
- `--project-dir`, `--package-dir`, `--out-dir`, `--cache-dir`: project,
  output, and header-cache paths
- `--release`, `--debug`, `--optimize`: build optimization (release is default)
- `--no-init` / `--force-init`: control `__init__.py` generation in staged
  wheels
- `--no-fetch` to disable automatic header downloads
- `--dry-run` to print the matrix

### `alloconda sdist`

Build a source distribution (`.tar.gz`) for the current project.

```bash
uvx alloconda sdist
```

Options:
- `--project-dir`: project root containing `pyproject.toml`
- `--out-dir`: output directory for the sdist (default: `dist/`, or
  `[tool.alloconda] out-dir`)

The archive is rooted at `<dist>-<version>/` and contains a `PKG-INFO` file
formatted from the same Core Metadata as wheel `METADATA`, including PEP 621
and PEP 639 fields. It includes `pyproject.toml`, `build.zig`, `build.zig.zon`,
the Zig and Python source trees, README, and license files; `include` and
`exclude` in `[tool.alloconda]` filter optional files while required project
files, source trees, and license files are retained. Generated, VCS, direnv,
virtualenv, `zig-pkg`, and cache directories are skipped, and symlinks are not
archived. `uv build --sdist` uses the same PEP 517 backend path.

### `alloconda publish`

Build, verify, and upload distributions to PyPI or another package index.

```bash
uvx --python 3.15 alloconda publish --python-version 3.15 --include-musllinux --yes
```

By default, publish builds wheels with the same matrix as `alloconda wheel-all`
and builds an sdist with `alloconda sdist`, verifies all files with
`twine check --strict` (using `twine` or `uvx twine`), confirms the upload, and
uploads with `uv publish` when available or `twine upload` otherwise. It
respects `[tool.alloconda]` settings such as `python-version`, `targets`,
`abi3`, `out-dir`, and `publish-sdist`.

Options:
- `--repository`: index name (for example `pypi` or `testpypi`)
- `--repository-url`: explicit upload endpoint URL (overrides `--repository`)
- `--token`, `--username`, `--password`: upload credentials; prefer environment
  variables such as `UV_PUBLISH_TOKEN`, `TWINE_USERNAME`, and `TWINE_PASSWORD`
  (credentials are passed via the environment and never echoed)
- `--skip-build`: upload existing files in the output directory
- `--skip-check`: skip `twine check --strict`
- `--yes`: skip confirmation; required in non-interactive mode
- `--project-dir`: project root containing `pyproject.toml`
- `--out-dir` (alias `--dist-dir`): directory containing distributions
  (default: `dist/` in the project root or `[tool.alloconda] out-dir`)
- `--sdist/--no-sdist`: build and upload an sdist in addition to wheels
  (default: `true` or `[tool.alloconda] publish-sdist`)
- `--python-version` (repeatable), `--all`, `--target` (repeatable),
  `--include-musllinux`, `--abi3`, `--abi3-version`: forwarded to `wheel-all`

Publish fails before building when neither `uv` nor `twine` is installed, and
exits with a clear error in non-interactive mode unless `--yes` is passed.
[PyPI trusted publishing](https://docs.pypi.org/trusted-publishers/) uses OIDC
and works best in CI; API tokens are intended for local or scripted uploads.
See the [publishing guide](https://alloconda.withmatt.com/publish.html) for
authentication and GitHub Actions examples.

### `alloconda generate-ci`

Emit a GitHub Actions workflow for building and publishing the project.

```bash
uvx --python 3.15 alloconda generate-ci
```

By default this writes `.github/workflows/publish.yml` with pinned actions
(setup-uv, setup-zig, checkout, upload/download-artifact, and
`pypa/gh-action-pypi-publish`), `alloconda wheel-all` and `alloconda sdist`
build steps, `twine check --strict`, an artifact upload, and a separate
`pypi` trusted-publishing job. Existing files are not overwritten unless
`--force` is passed.

Options:
- `--name`: workflow name and default filename stem (default: `Publish`)
- `--out`: output workflow file or existing directory
- `--project-dir`: project root containing `pyproject.toml`
- `--publish/--no-publish`: include or omit the trusted-publishing job
- `--force`: overwrite an existing workflow file

The generated build steps invoke `uvx --python 3.15 alloconda ...` and
`uvx twine check ...` without version pins; edit them to pin an exact version
(for example `alloconda==0.1.2`) and match the pinned build backend in
`pyproject.toml` for reproducible CI.

The build matrix comes from the generated `wheel-all` command and
`[tool.alloconda]` settings:

- By default the command is
  `uvx --python 3.15 alloconda wheel-all --python-version 3.15 --include-musllinux`.
- Setting `python-version = ["3.11", "3.12", "3.13", "3.14", "3.15"]`
  makes `generate-ci` omit the single-version flag and lets `wheel-all` build
  every configured version for testing installed wheels across Python
  3.11–3.15.
- `targets = [...]` replaces the default macOS/manylinux target list (list any
  musllinux or cross targets explicitly; `--include-musllinux` is ignored when
  explicit targets are configured).
- `abi3 = true` (or a minimum version such as `abi3 = "3.11"` /
  `abi3-version = "3.11"`) makes `wheel-all` build one
  `cp3XX-abi3-<platform>` wheel per platform (for example
  `cp311-abi3-<platform>` with minimum 3.11); `generate-ci` omits the default
  single Python version flag.

See the [CI matrix customization
examples](https://alloconda.withmatt.com/publish.html#customizing-the-generated-python-and-target-matrix)
for ABI3, cross-target, and installed-wheel test-matrix workflows.

### `alloconda develop`

Build and install the project in editable mode via `pip install -e .` (or `uv pip`).

```bash
uvx alloconda develop
```

Editable installs do not watch files. After editing `src/root.zig` or other Zig
sources, rerun `alloconda develop` (or `alloconda build` to rebuild the
extension in the package directory without reinstalling), then import in a new
Python process; an extension module already imported in a running process is not
replaced. `develop` builds in debug mode by default; pass `--release` for an
optimized build.

When `uv` is used, `develop` records the active debug/release mode and any CLI
build overrides for the project package in `[tool.uv.config-settings-package]`
in `pyproject.toml` (or the uv workspace root). uv compares those PEP 517 config
settings with the installed editable package's build metadata on the next
`uv run`/`uv sync`, so recording them lets the first normal `uv run` import
without rebuilding or reinstalling the package. Values already set in
`[tool.alloconda]` are read by the build backend and are not duplicated. If the
settings cannot be recorded (for example, `pyproject.toml` has no `[project]`
name), `develop` passes `--config-settings` on the install command and warns
that the next `uv run` may reinstall once. A project-level `uv.toml` takes
precedence over `[tool.uv]`; configure matching `config-settings-package` there
or use `uv run --no-sync` if you use one.

Options:
- `--release`: use `-Doptimize=fast`
- `--debug`: use `-Doptimize=debug`
- `--optimize`: release optimize mode (`debug`, `safe`, `fast`, or `small`)
- `--module`: override the `PyInit_*` module name
- `--lib`: path to a prebuilt library
- `--package-dir`: where to install the extension
- `--project-dir`: project root containing `pyproject.toml`
- `--ext-suffix`: override the extension suffix
- `--zig-target`: Zig target triple for cross builds
- `--python-include`: cross-build Python include path
- `--abi3`: build against the Python limited API (stable ABI)
- `--abi3-version` (alias `--abi-version`): minimum Python version for `--abi3`
  (default: `3.11`)
- `--skip-build`: skip the zig build step (requires existing output)
- `--no-init` / `--force-init`: control `__init__.py` generation
- `--pip-arg`: extra args passed through to pip (repeatable)
- `--uv`: use `uv pip` (auto-selected if pip is missing)
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

### `alloconda init` and `alloconda new`

Scaffold a Zig project for an alloconda Python extension module.

```bash
uvx alloconda init
uvx alloconda new hello_alloconda
```

`init` creates `build.zig`, `build.zig.zon`, `src/root.zig`, and a default
package directory at `python/<project_name>/__init__.py` in `--dir` (default:
current directory). `new [PATH]` creates the directory if needed (default: current
working directory) or uses an empty existing directory, refuses non-empty directories unless `--force` is passed,
and then scaffolds the same files.

Options:
- `--name` to override the project name
- `--module-name` to override the Python extension module name
- `--dir` to choose a target directory (`init` only)
- `--alloconda-path` to use a local checkout (repository root or
  `python/alloconda`) or a `git+https` URL
- `--force` to overwrite existing files (and allow non-empty directories for
  `new`)
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

If `--alloconda-path` is omitted, alloconda is fetched from GitHub and pinned in
`build.zig.zon` using a ref chosen from the running CLI. Released installs use
the matching release tag (`git+https://github.com/mattrobenolt/alloconda#v<version>`),
which `zig fetch --save=alloconda` records as
`.url = "git+https://github.com/mattrobenolt/alloconda?ref=v<version>#<commit>"`
plus a content `.hash`. Source or git checkouts pin an exact release tag at
`HEAD` when present, otherwise the running commit when it is reachable from an
`origin` remote-tracking branch. Unreleased or unpushed checkouts, or checkouts
without a usable remote or revision, warn and fall back to `#main`; pass
`--alloconda-path` with a local checkout to pin local source instead. With Zig
0.17 the ref is passed in the URL fragment (`#<ref>`), and `zig fetch` writes
the resolved `?ref=<ref>#<commit>` URL and hash. An explicit `--alloconda-path`
`git+https` URL is passed to `zig fetch` unchanged; a local path writes a
`.path` dependency. Fingerprint resolution and dependency fetching display an
animated spinner on interactive terminals and single-line status messages in
non-interactive, CI, and verbose logs; long-running non-interactive steps also
emit periodic elapsed-time heartbeat lines. Project fingerprints are computed
locally without invoking Zig. On a machine with a cold Zig global cache, the
first `init` or `new` that fetches the default dependency can still spend about
a minute in `zig fetch` while Zig 0.17 compiles its build runner; repeat runs
are usually about a second, and `--alloconda-path` scaffolds do not invoke Zig.
This time is Zig cache warmup, not the generated project's build cost, and the
initial cost depends on the host and Zig cache state. Pass `-v` to print the
underlying commands.

If `pyproject.toml` exists, the build backend stanza is added automatically.
If it does not exist, `init`/`new` creates a basic `pyproject.toml` with
`[project]` name/version/description/readme/requires-python/dependencies
metadata and the alloconda build-system and `package-dir` settings. Both
commands write a minimal `README.md` when one is missing; when the scaffold
creates `pyproject.toml`, it sets
`[project] readme = "README.md"` and `requires-python = ">=3.11"`. When
`pyproject.toml` already exists, current `init`/`new` add
`[project] readme = "README.md"` if `readme` is absent, preserving an existing
`readme`, a dynamic `readme`, and `requires-python`. `twine check --strict`
and `alloconda publish` require long-description metadata, so older scaffolds
or projects not run through current `init` may need `readme = "README.md"`
added manually before building distributions; do not add a duplicate key if
`readme` already exists. Existing `requires-python` metadata is preserved;
adjust it to the versions your project supports (older scaffolds may have
recorded the CLI's Python, for example `>=3.15`).
For released installs, `build-system.requires` uses `alloconda` (or
`alloconda[zig]` when no system Zig is on `PATH`) from PyPI. When `alloconda`
is running from a source or git checkout (detected through PEP 610
`direct_url.json` or the source tree), `alloconda init` pins the requirement to
the running revision **only when that commit is reachable from an `origin`
remote-tracking branch**, for example:

```toml
[build-system]
requires = ["alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@<commit>#subdirectory=python/alloconda"]
build-backend = "alloconda.build_backend"
```

If the local checkout's git remote or revision cannot be determined, or the
current commit has not been pushed to `origin`, `init` warns that the revision
is not published (and PyPI may be behind the running source) and keeps the
plain requirement instead of writing an uninstallable git pin. Push the commit
to publish it, or pass `--alloconda-path` to use local source. When
`--alloconda-path` points at a local alloconda checkout, the generated
`build-system.requires` uses a local `file://` requirement to that checkout's
Python project (for example `alloconda[zig] @
file:///path/to/alloconda/python/alloconda`), matching the local `.path`
dependency in `build.zig.zon`. A `git+https` URL for `--alloconda-path` only
controls the Zig dependency in `build.zig.zon` and is passed to `zig fetch`
unchanged.

### `alloconda inspect`

Inspect built wheels (inspect) or libraries (inspect-lib) and print derived
metadata. Useful for quick sanity checks in scripts.

```bash
uvx alloconda inspect dist/allotest-0.1.0-*.whl --verify
uvx alloconda inspect-lib zig-out/lib/liballotest.dylib
```

`inspect` also validates the wheel before reporting its metadata: archive paths
must be relative and normalized (no absolute paths, `..`, or backslashes, and no
duplicate entries); a single top-level `.dist-info` directory must contain
`WHEEL`, `METADATA`, and `RECORD`; `RECORD` must list every archive file,
including itself with an empty hash and size, reference no missing files, and
match file hashes and sizes where provided; `WHEEL` tags must match the wheel
filename tags (including compressed tags), with valid
`Wheel-Version`/`Root-Is-Purelib`; and `METADATA` `Name`/`Version` must match
the filename and dist-info directory. The wheel must contain at least one
extension module. Malformed rows, hash/size mismatches, missing/extra files,
unsafe paths, and a missing `RECORD` self-entry are errors; missing hashes are
warnings.

`--verify` exits non-zero on validation errors. `--json` emits a single object
for one wheel or an array for multiple wheels with sorted keys, including
`extension_suffix`, `metadata`, `wheel_tags`, `filename_tags`, `dist_info_files`,
`extension_files`, `record_entries`, `record_verified`, `valid`, `errors`, and
`warnings`. For a wheel, `extension_suffix` is derived from the extension file
stored in the archive, so a cross-built wheel reports its target suffix rather
than the host suffix; `inspect-lib` reports the host suffix. `inspect-lib`
accepts `--module`, `--package-dir`, and `--json`.

### `alloconda python fetch`

Fetch and cache python-build-standalone headers for cross builds.

```bash
uvx alloconda python fetch --version 3.15 --manylinux 2_28 --arch x86_64
```

The cache location follows `XDG_CACHE_HOME` (fallback `~/.cache/alloconda/pbs`) and can
be overridden with `ALLOCONDA_PBS_CACHE` or `--cache-dir`.

### `alloconda cache`

Inspect and clear the python-build-standalone header cache.

```bash
uvx alloconda cache list
uvx alloconda cache path
uvx alloconda cache clear
```

These commands share the same cache root as `alloconda python fetch` and can be
overridden with `ALLOCONDA_PBS_CACHE` or `--cache-dir`.

## Package directory and `__init__.py`

`--package-dir` (or `tool.alloconda.package-dir`) points at the Python package
directory itself, not its parent. It may be a top-level package directory such
as `package-dir = "sourcemap"` instead of `package-dir = "python/sourcemap"`;
the directory name becomes the installed package name. If unset, the CLI
searches the project root, `src/`, `python/`, and `python/src/` for a directory
matching the project name or containing `__init__.py`.

`build` and `develop` install into the source package directory, as do PEP 517
editable builds. `wheel` and `wheel-all` stage a copy of the package, so
`__init__.py` handling does not modify the source tree.

`__init__.py` behavior:

- Missing or empty `__init__.py`: alloconda writes a generated `__init__.py`
  that re-exports the extension module.
- Existing non-empty `__init__.py` without the alloconda marker: left unchanged;
  pass `--force-init` (or set `force-init = true`) to overwrite it.
- Existing generated `__init__.py` (contains `Generated by alloconda`):
  rewritten to match the current module name.
- `--no-init` (or `no-init = true`): skip `__init__.py` handling entirely. If
  both `no-init` and `force-init` are enabled, `no-init` wins.

The build backend reads `package-dir`, `no-init`, and `force-init` from
`[tool.alloconda]` or PEP 517 config settings.

## Type stubs and `py.typed`

`zig build` generates `<module>.pyi` at `zig-out/lib/<module>.pyi` from the
`py.module(...)` metadata. Nested submodules are emitted as `types.ModuleType`
declarations inside the same `.pyi`, so their functions, classes, properties,
exceptions, and attributes type-check through attribute access without extra
files. `alloconda build` and `develop` copy the stub into the package directory
and `wheel` / `wheel-all` copy it into the staged wheel; installing a generated
stub also adds an empty `py.typed` marker when the package does not have one.

Generated stubs start with `# Generated by alloconda. Do not edit.` and are
refreshed on rebuild. Existing hand-written `<module>.pyi` files without that
header are preserved; installing a generated stub also writes an empty
`py.typed` marker, while a hand-written stub needs an empty `py.typed` file
added to the package manually. Stub generation runs a host-target helper
library through `python3` (set `PYTHON` to choose another interpreter); set
`.stub = false` in the `addPythonLibrary` call in `build.zig` to skip it.

Stub generation derives annotations from Zig types only. It emits built-in
annotations, PEP 604 unions for `?T`, fixed wrapper unions (such as
`bytes | bytearray | memoryview`), tuple/array element types, and `Any` for
`py.Object`/`py.OwnedObject` and unsupported shapes. It does not parse Python
source or emit custom `type` aliases, `TypeVar` generics, `Protocol`,
`AsyncIterator`, or `Awaitable`; for example, async handlers returning
`py.Object` or `py.OwnedObject` render `__await__`/`__anext__` as `Any` and
`__aiter__` as `Self`. Keep a hand-written
`<module>.pyi` (and optionally a package-level `__init__.pyi`) for precise
aliases, generics, unions, or async types; hand-written stubs are preserved by
the CLI and build backend. To edit a generated stub, copy
`zig-out/lib/<module>.pyi` into the package and remove or replace its
`# Generated by alloconda` header first. See the
[Zig API guide](https://alloconda.withmatt.com/zig-api.html#type-stubs-pyi) and
[custom aliases, generics, unions, and async
types](https://alloconda.withmatt.com/zig-api.html#custom-aliases-generics-unions-and-async-types)
for supported signatures, examples, and limitations.

## Stable ABI (abi3) wheels

Opt into stable-ABI wheels with `abi3 = true` (or a minimum version such as
`abi3 = "3.11"`) in `[tool.alloconda]`, or pass `--abi3` / `--abi3-version` to
`build`, `wheel`, `wheel-all`, and `develop`:

```bash
uvx alloconda wheel --abi3 --python-version 3.11 --manylinux 2_28 --arch x86_64
uvx alloconda wheel-all --abi3 --python-version 3.11 --include-musllinux
```

The minimum version defaults to 3.11 and is resolved from `abi3-version` /
`--abi3-version` first, then `python-version` / `--python-version`, then 3.11.
ABI3 wheels are named and tagged `cp3XX-abi3-<platform>` (for example
`cp311-abi3-manylinux_2_28_x86_64`) in both the filename and `.dist-info/WHEEL`,
including editable wheels and backend metadata. The default extension suffix is
`.abi3.so`; `--ext-suffix` overrides it. `wheel-all --abi3` emits one wheel per
platform at the chosen minimum version instead of one per Python version.

For maximum compatibility, build against headers matching the minimum target
version (for example `--python-version 3.11` in a wheel build, which uses cached
python-build-standalone headers). `build` and `develop` pass
`-Dabi3=true -Dabi3-min-version=<version>` to Zig and use the local Python
include path. PEP 517 config settings `abi3=true` and `abi3-version=3.11` are
also accepted (for example `uv build -C abi3=true -C abi3-version=3.11`).

ABI3 limitations:

- Python 3.11 is the minimum ABI3 target; Windows remains unsupported.
- Direct `py.c` / `py.ffi.c` usage must stay within the Python limited API;
  alloconda's wrapper API is limited-API safe.
- ABI3 builds targeting Python 3.15+ use `Py_tp_finalize` with
  `PyObject_CallFinalizerFromDealloc` (stable ABI in Python 3.15). Targets
  before 3.15 invoke `__del__` manually during dealloc and reserve one trailing
  byte for finalization tracking; Python subclass finalizers are detected
  through `PyObject_GC_IsFinalized` so they run once. Define
  `__getstate__`/`__setstate__` when pickling classes with inline payloads (in
  all builds), or classes with `__del__` under ABI3 targets before 3.15.
- Instance `__dict__` state uses the classic inline `tp_dictoffset` layout and
  payload receiver checks use `__basicsize__` because `PyTypeObject` is opaque
  under the limited API. No-dict ABI3 classes are GC-tracked only when their
  payload defines `traverse`/`clear`.

## Build backend

Add this to `pyproject.toml` to use alloconda as a build backend:

```toml
[build-system]
requires = ["alloconda"]
build-backend = "alloconda.build_backend"
```

The backend maps standard PEP 621 metadata to wheel `METADATA`. `authors` and
`maintainers` become `Author`/`Author-email` and `Maintainer`/`Maintainer-email`
fields, `keywords` becomes a single comma-separated `Keywords` field, and
`[project.urls]` becomes `Project-URL` entries in declaration order. `readme`
accepts a UTF-8 file path or a `{ file = ... }` / `{ text = ... }` table; its
contents are included as the `METADATA` body with `Description-Content-Type`
inferred from the extension (`.md`/`.markdown` -> `text/markdown`, `.rst` ->
`text/x-rst`, otherwise `text/plain`) unless an explicit `content-type` is
given. Missing or unreadable README files raise a clear error.

The backend supports PEP 639 license metadata. A string `[project] license`
(for example `license = "BSD-3-Clause AND Apache-2.0"`) writes
`License-Expression` with `Metadata-Version: 2.4`. The `[project] license-files`
key accepts glob patterns relative to the project root (`*`, `?`, `**`,
`[...]`). Matched files are listed as `License-File`, copied to
`.dist-info/licenses/` in wheels, editable wheels, and prepared metadata, and
included in sdists even when exclude patterns match them. Legacy license tables
(`{ text = ... }` / `{ file = ... }`) still write `License` with
`Metadata-Version: 2.1` unless `license-files` is declared.

`sdist` archives write the same Core Metadata to `<dist>-<version>/PKG-INFO`, so
the sdist metadata matches the wheel `METADATA` and works with `twine check`.
`uv build --sdist` and `alloconda sdist` share the same builder; `build_sdist`
accepts the same `project-dir`, `package-dir`, `include`, and `exclude` config
settings as wheel builds.

## Publishing

`alloconda publish` builds wheels with `alloconda wheel-all` and an sdist with
`alloconda sdist` (unless `--skip-build` or `--no-sdist`), verifies them with
`twine check --strict`, and uploads with `uv publish` when available or `twine
upload` otherwise. `twine check --strict` requires README metadata: current
scaffolds write `README.md` and set `[project] readme = "README.md"` when
creating `pyproject.toml`, and current `init`/`new` add it to an existing
`pyproject.toml` when absent (preserving existing `readme`/dynamic metadata
and `requires-python`). Older scaffolds or projects not run through current
`init` may need the field added manually; do not add a duplicate key if
`readme` already exists. Use
`--yes` for non-interactive uploads and pass tokens via `UV_PUBLISH_TOKEN` or
`TWINE_USERNAME=__token__`/`TWINE_PASSWORD`; secrets are never printed.
`alloconda generate-ci` emits a ready-to-use GitHub Actions workflow with
pinned actions and a PyPI trusted-publishing job; pin its `uvx alloconda`
commands and the build backend to the same version for reproducible CI, and
customize its Python/target matrix through `[tool.alloconda]` or by editing the
generated commands.

PyPI trusted publishing uses OIDC and works best in CI (for example the
`pypa/gh-action-pypi-publish` job generated by `generate-ci`); API tokens are
for local or scripted uploads. You can also build wheels with `alloconda
wheel`/`alloconda wheel-all` and an sdist with `alloconda sdist` or `uv build
--sdist`, then upload manually with `twine`. The repository's release workflow
publishes the `alloconda` package itself from version tags; extensions built
with alloconda publish their own packages. See the
[publishing guide](https://alloconda.withmatt.com/publish.html) for
CLI options, authentication, and GitHub Actions examples.

## Configuration

Alloconda reads optional defaults from `pyproject.toml`:

```toml
[tool.alloconda]
module-name = "_allotest"
package-dir = "allotest"  # package directory itself; may be at the project root
python-version = "3.14"
optimize = "fast"
build-step = "lib"
python-tag = "cp314"
abi-tag = "cp314"
# Optional stable-ABI build:
# abi3 = true
# abi3-version = "3.11"
manylinux = "2_28"
arch = "x86_64"
include = ["*.pyi"]
exclude = ["tests/*"]
out-dir = "dist"
# publish-sdist = true  # set false to skip the sdist in alloconda publish
use-pypi-zig = true
```

Release builds are the default for `build`, `wheel`, `wheel-all`, and the build
backend; `develop` builds in debug mode unless `--release` is passed. Use
`--debug` or `--release` to override. For release builds, `--optimize` (or
`optimize` in `[tool.alloconda]`) accepts `debug`, `safe`, `fast`, or `small`;
`optimize` only affects release builds.
The legacy `Debug`, `ReleaseSafe`, `ReleaseFast`, and `ReleaseSmall` names are
still accepted as aliases. CLI flags and PEP 517 `--config-settings` override
these values. `python-version` may be a list for `wheel-all`; `wheel` and the
build backend (`uv build`) accept a single string or one-element list, and
otherwise require `--python-version` or `wheel-all`. A multi-version list raises
an error pointing to those options.

Use `build-step` to run a specific Zig build step (e.g. `lib` runs `zig build lib`).
`out-dir` sets the default wheel and sdist output directory. For sdists,
`include`/`exclude` filter optional project files; required metadata files
(`pyproject.toml`, `build.zig`, `build.zig.zon`, README, license files),
`src/`, and the package directory are retained even when `include` is narrow.

## Using the ziglang PyPI package

The CLI resolves Zig in this order: system `zig` from `PATH`, an installed
`ziglang` PyPI package, then `uvx --from ziglang python-zig`.

To force the `ziglang` PyPI package, install it with:

```bash
pip install ziglang
```

Then pass `--use-pypi-zig` to `init`, `new`, `build`, `develop`, or `wheel`, or
set `use-pypi-zig = true` in `[tool.alloconda]`. This invokes Zig via
`python -m ziglang` rather than the system `zig` binary.
