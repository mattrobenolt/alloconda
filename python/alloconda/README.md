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
isolation because the `alloconda` backend requires Python 3.14+. See the
[packaging guide](https://alloconda.withmatt.com/build-backend.html#python-versions-for-building-and-testing)
for the recommended build-and-test workflow.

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
- `--release`: use `-Doptimize=fast`
- `--module`: override the `PyInit_*` module name
- `--lib`: path to a prebuilt library
- `--package-dir`: where to install the extension
- `--ext-suffix`: override the extension suffix (useful for cross builds)
- `--zig-target`: Zig target triple for cross builds
- `--python-include`: cross-build Python include path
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
- `--ext-suffix`: override the extension suffix for cross builds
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
- `--no-init` / `--force-init`: control `__init__.py` generation in staged
  wheels
- `--no-fetch` to disable automatic header downloads
- `--dry-run` to print the matrix

### `alloconda develop`

Build and install the project in editable mode via `pip install -e .` (or `uv pip`).

```bash
uvx alloconda develop
```

Options:
- `--release`: use `-Doptimize=fast`
- `--module`: override the `PyInit_*` module name
- `--lib`: path to a prebuilt library
- `--package-dir`: where to install the extension
- `--ext-suffix`: override the extension suffix
- `--zig-target`: Zig target triple for cross builds
- `--python-include`: cross-build Python include path
- `--skip-build`: skip the zig build step (requires existing output)
- `--no-init` / `--force-init`: control `__init__.py` generation
- `--pip-arg`: extra args passed through to pip (repeatable)
- `--uv`: use `uv pip` (auto-selected if pip is missing)
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

### `alloconda init`

Scaffold a Zig project for an alloconda Python extension module.

```bash
uvx alloconda init
```

This creates `build.zig`, `build.zig.zon`, `src/root.zig`, and a default package
directory at `python/<project_name>/__init__.py`.

Options:
- `--name` to override the project name
- `--module-name` to override the Python extension module name
- `--dir` to choose a target directory
- `--alloconda-path` to use a local checkout or `git+https` URL
- `--force` to overwrite existing files
- `--use-pypi-zig`: use the `ziglang` PyPI package instead of system zig

If `--alloconda-path` is omitted, alloconda is fetched from GitHub and pinned in
`build.zig.zon`.

If `pyproject.toml` exists, the build backend stanza is added automatically.

### `alloconda inspect`

Inspect built wheels (inspect) or libraries (inspect-lib) and print derived
metadata. Useful for quick sanity checks in scripts.

```bash
uvx alloconda inspect dist/allotest-0.1.0-*.whl --verify
uvx alloconda inspect-lib zig-out/lib/liballotest.dylib
```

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

## Publishing

Alloconda does not include a publish command or a separate sdist command. Build
wheels with `alloconda wheel` or `alloconda wheel-all`, and build an sdist with
`uv build --sdist` through the PEP 517 backend. Verify distributions with
`twine check --strict dist/*`, then upload with `twine` or CI using PyPI trusted
publishing. The repository's release workflow publishes the `alloconda` package
itself from version tags;
extensions built with alloconda use their own `twine` upload or CI. See the
[publishing guide](https://alloconda.withmatt.com/publish.html) for
authentication and GitHub Actions examples.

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
manylinux = "2_28"
arch = "x86_64"
include = ["*.pyi"]
exclude = ["tests/*"]
use-pypi-zig = true
```

Release is the default. Use `--debug` to build with `-Doptimize=debug`. For
release builds, `--optimize` (or `optimize` in `[tool.alloconda]`) accepts
`debug`, `safe`, `fast`, or `small`; `optimize` only affects release builds.
The legacy `Debug`, `ReleaseSafe`, `ReleaseFast`, and `ReleaseSmall` names are
still accepted as aliases. CLI flags and PEP 517 `--config-settings` override
these values. `python-version` may be a list for `wheel-all`; `wheel` and the
build backend (`uv build`) accept a single string or one-element list, and
otherwise require `--python-version` or `wheel-all`. A multi-version list raises
an error pointing to those options.

Use `build-step` to run a specific Zig build step (e.g. `lib` runs `zig build lib`).

## Using the ziglang PyPI package

On the current `main` tree, the CLI resolves Zig in this order: system `zig`
from `PATH`, an installed `ziglang` PyPI package, then
`uvx --from ziglang python-zig`. The published PyPI release predates this
automatic resolution.

To force the `ziglang` PyPI package, install it with:

```bash
pip install ziglang
```

Then pass `--use-pypi-zig` to `init`, `build`, `develop`, or `wheel`, or set
`use-pypi-zig = true` in `[tool.alloconda]`. This invokes Zig via
`python -m ziglang` rather than the system `zig` binary.
