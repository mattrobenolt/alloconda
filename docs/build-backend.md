# Packaging

Alloconda provides a PEP 517 build backend so standard tooling can build wheels,
editable wheels, and source distributions for your extension.

## Build backend setup

Add this to `pyproject.toml`:

```toml
[build-system]
requires = ["alloconda"]
build-backend = "alloconda.build_backend"
```

The requirement above follows the latest release. For reproducible builds and
CI, pin the CLI and build backend to the same exact version; see [Pinning the
CLI and build backend](#pinning-the-cli-and-build-backend). The `0.1.x` line
follows the [API stability policy](stability.md).

## Pinning the CLI and build backend

Alloconda is pre-1.0: the `0.1.x` line is stable under the [API stability
policy](stability.md) with no breaking changes, while later minor releases
before `1.0.0` can still change the CLI flags, build backend, configuration
keys, wheel metadata behavior, and generated stubs. Unpinned
`uvx alloconda ...` commands resolve the latest PyPI release (subject to uv's
cache and tool installation state), which means a new release can change a
build without a commit to your project. For reproducible local releases and
CI, pin the exact version in both places:

```bash
uvx alloconda==0.1.2 build
uvx alloconda==0.1.2 wheel-all --python-version 3.15 --include-musllinux
# Equivalent when you need a more complex requirement:
uvx --from alloconda==0.1.2 alloconda build
```

and in `pyproject.toml`:

```toml
[build-system]
requires = ["alloconda==0.1.2"]
build-backend = "alloconda.build_backend"
```

Use `alloconda[zig]==0.1.2` when you rely on the optional `ziglang` PyPI
dependency instead of a system Zig installation. Keep the CLI version and the
build backend version the same: the CLI and backend share configuration keys,
wheel tags, metadata generation, and stub installation behavior, and mixing
versions can silently produce different artifacts depending on whether you run
`alloconda wheel` or `uv build` / `pip install`.

Released installs run `alloconda init` with a plain `alloconda` (or
`alloconda[zig]`) requirement. If you want a reproducible project, replace that
requirement with the exact version (or edit it after scaffolding). When
`alloconda init` runs from a source or git checkout, it instead writes a git
requirement pinned to the running commit, but only when that commit is
reachable from an `origin` remote-tracking branch; see [Why does `alloconda`
`init` pin or warn about the build requirement?](faq.md#why-does-alloconda-init-pin-or-warn-about-the-build-requirement).
In that case, run the CLI from the same checkout or commit, rather than a
different PyPI release, so CLI and backend match.

`alloconda generate-ci` also emits unpinned `uvx ... alloconda ...` commands in
the generated workflow. Pin those commands (and keep the backend pinned in
`pyproject.toml`) as described in [Pinning the generated
workflow](publish.md#pinning-the-generated-workflow).

## Module name detection

When `[tool.alloconda] module-name` is not set, alloconda detects the extension
module from the library's exported `PyInit_*` symbol. `lief` is used first; if
it cannot be imported or loaded (for example, in a NixOS `uv` isolated build
environment where `libstdc++.so.6` is unavailable), alloconda falls back to
`nm -D --defined-only` on Linux (`nm -gU` on macOS), then to `readelf
--dyn-syms --wide` on Linux, and finally to the library filename (for example
`lib_pgz.so` -> `_pgz`, `libfastproto.so` -> `fastproto`). Setting `module-name`
in `[tool.alloconda]` (or passing `--module` to the CLI) skips detection entirely
and avoids relying on any fallback.

## Building wheels

You can either use the alloconda CLI via `uvx`:

```bash
uvx alloconda wheel
```

Or use standard PEP 517 tooling, such as `uv build --package your-project` in a
workspace (or `uv build` from the project root). The build backend reads
`pyproject.toml` metadata and `tool.alloconda` settings. `uv build --wheel`
builds only a wheel, and `uv build --sdist` builds an sdist; `alloconda sdist`
builds the same sdist through the CLI. See
[Source distributions](#source-distributions) and
[Publishing wheels](publish.md#build-and-verify-wheels) for details.

`[tool.alloconda] python-version` accepts a list because `alloconda wheel-all`
builds a matrix. `alloconda wheel` and `uv build` build a single wheel, so they
accept a single version string or a one-element list (for example
`python-version = "3.15"` or `python-version = ["3.15"]`). A list with multiple
versions raises an error pointing to `--python-version` or
`alloconda wheel-all`; pass `--python-version` to build one target version at a
time.

For cross-compilation and multi-target builds, prefer the CLI (`wheel` /
`wheel-all`) so you can control the target matrix directly.

Release builds are the default. Use `--config-settings debug=true` for debug
builds, or set `optimize` in `tool.alloconda` (for example `fast`, `safe`,
`small`, or `debug`; legacy `Debug`/`Release*` names are also accepted) to
override release optimization.

## Stable ABI (abi3) wheels

Alloconda can opt into CPython's stable ABI (`abi3`) so one wheel per platform
works across multiple Python versions. Enable it in `[tool.alloconda]` or with
PEP 517 config settings:

```toml
[tool.alloconda]
abi3 = true
abi3-version = "3.11"
```

Or pass settings through the build frontend:

```bash
uv build -C abi3=true -C abi3-version=3.11
```

The `abi3` setting may also be a version string (for example `abi3 = "3.12"`)
as shorthand for enabling ABI3 with that minimum version. `abi3-version` takes
precedence over `python-version`, which in turn takes precedence over the
default minimum of Python 3.11. Alloconda translates the Python headers with
`Py_LIMITED_API` set to the requested minimum version and emits a wheel tagged
`cp311-abi3-<platform>` (or `cp3XX-abi3-<platform>` for the chosen minimum).
The same tag is written to the wheel filename, the `.dist-info/WHEEL` `Tag:`
line (including editable wheels and prepared metadata), and used for the
editable wheel filename.

ABI3 wheels use the `.abi3.so` extension suffix by default instead of a
per-interpreter suffix such as `.cpython-311-x86_64-linux-gnu.so`; an explicit
`ext-suffix` / `--ext-suffix` still wins. When `python-version` is set (or
inferred for a cross build), the python-build-standalone headers for that
version are used. For a wheel that should load on Python 3.11 and newer, build
against 3.11 headers (for example `python-version = "3.11"`); if only
`abi3-version = "3.11"` is set and `python-version` is omitted, the build uses
the host Python headers with `Py_LIMITED_API=0x030B0000`.

### ABI3 limitations

- The minimum supported ABI3 version is Python 3.11.
- `PyMem_RawMalloc`/`PyMem_RawRealloc`/`PyMem_RawFree` only joined the
  limited API in Python 3.13. ABI3 builds with a minimum below 3.13 implement
  `py.rawAllocator` with libc `malloc`/`realloc`/`free` instead.
- Code that reaches into `py.c` / `py.ffi.c` directly must restrict itself to
  the Python limited API; alloconda's own wrappers are limited-API safe.
- Finalization uses CPython's standard `tp_finalize` protocol when
  `abi3-version` is Python 3.15 or newer: alloconda installs `Py_tp_finalize`
  and dealloc calls `PyObject_CallFinalizerFromDealloc`, which joined the
  stable ABI in Python 3.15. Limited-API targets before 3.15 do not expose
  that function (and `PyObject_CallFinalizer` was never part of the limited
  API), so alloconda invokes the `__del__` wrapper manually during dealloc and
  reserves one trailing byte per instance for classes with `__del__`. Python
  subclass finalizers are detected with the stable `PyObject_GC_IsFinalized`
  API so the wrapper is not called twice and a subclass `__del__` override is
  respected; the wrapper also saves and restores any pending exception while
  it runs.
- CPython's default `object.__getstate__`, used by `object.__reduce_ex__` for
  pickling, rejects objects whose `tp_basicsize` exceeds the size it computes
  from `__dict__` and `__slots__`. Inline payload storage increases
  `tp_basicsize` in every build, ABI3 and non-ABI3, so pickling a payload class
  with the default implementation raises `TypeError: cannot pickle ...`.
  Define `__getstate__` and `__setstate__` to serialize payload state; a
  custom `__getstate__` bypasses the default size check. ABI3 builds targeting
  Python 3.11–3.14 also reserve the trailing finalization byte, which makes
  classes with `__del__` but no payload exceed that size as well; those
  classes need a custom `__getstate__` (or an `abi3-version` of 3.15+) to
  pickle without one.
- `PyTypeObject` is opaque under `Py_LIMITED_API`. Dict-enabled ABI3 classes
  store instance `__dict__` state inline using the classic `tp_dictoffset`
  layout because `Py_TPFLAGS_MANAGED_DICT` and the managed-dict GC helpers are
  not part of the limited API. Payload receiver checks read `__basicsize__`
  because there is no stable `tp_basicsize` accessor. No-dict ABI3 classes are
  GC-tracked only when their payload defines `traverse`/`clear` (or through a
  Python subclass); `tp_free` is resolved through the stable
  `PyType_GetSlot(type, Py_tp_free)` call.
- `__del__` finalization and GC traversal work in ABI3 builds. On limited-API
  targets before 3.15, base-instance resurrection relies on the manual
  refcount check after the wrapper; full CPython finalizer resurrection
  semantics, including `gc.is_finalized()` state, are available when targeting
  Python 3.15+.

The ABI3 limited-API reduction work tracked in
[#85](https://github.com/mattrobenolt/alloconda/issues/85) is complete; the
remaining points above are inherent to the Python limited API.

## Source distributions

`alloconda sdist` and `uv build --sdist` share the PEP 517 `build_sdist`
builder. The archive is rooted at `<normalized-name>-<version>/` and contains
`PKG-INFO` formatted from the same Core Metadata as wheel `METADATA`, including
PEP 621 and PEP 639 fields, followed by the project's metadata files, source
trees, README, and license files.

Required files are always included: `pyproject.toml`, `build.zig`,
`build.zig.zon`, the README file referenced by `[project] readme` (if any), the
legacy license file referenced by `[project] license` (if any), conventional
root license/notice files, and every file matched by `project.license-files`.
The `src/` tree and the Python package directory are retained even when
`[tool.alloconda] include` is narrow, while `exclude` still filters files inside
them. `include`/`exclude` filter optional files elsewhere. Generated, VCS,
direnv, virtualenv, `zig-pkg`, and cache artifacts (for example `.git`,
`.zig-cache`, `zig-out`, `zig-pkg`, `.venv`, `venv`, `.direnv`, `.envrc`,
`dist`, `build`, `__pycache__`, `*.egg-info`, and tool caches) are skipped,
and symlinks are never archived. `build_sdist` accepts `project-dir`,
`package-dir`, `include`, and `exclude` config settings like wheel builds.

## Python versions for building and testing

The Python version used to run the build tooling is separate from the Python
versions your wheels support:

- The `alloconda` CLI and build backend require Python 3.14 or newer.
- Extensions and wheels target Python 3.11 through 3.15.

`[project] requires-python` in `pyproject.toml` is separate from both of those
requirements: it controls which Python versions are allowed to install the
project and its wheels. When `init`/`new` creates `pyproject.toml`, `alloconda`
sets `requires-python = ">=3.11"`; existing `pyproject.toml` metadata is
preserved, and scaffolds created by older releases may have recorded the Python
that ran the CLI (for example `>=3.15`), which would prevent installing wheels
on Python 3.11–3.14. Adjust `requires-python` to the versions your project
supports.

Because the build backend requires Python 3.14+, running `uv sync`, `uv run`, or
`pip install` under Python 3.11–3.13 can fail while resolving or building
`alloconda` during build isolation. Use Python 3.14+ (3.15 is recommended) for
the project environment and for building wheels.

Wheel targets are selected independently of the interpreter running the build.
Build wheels once with Python 3.15 and Zig, targeting each supported version:

```bash
uvx alloconda wheel --python-version 3.11
uvx alloconda wheel --python-version 3.12
# ... up to 3.15, or use `alloconda wheel-all` for a full matrix
```

Then install the wheel built for each target version into a Python 3.11–3.15
environment and run the tests there instead of rebuilding the extension under
the older interpreter.

A minimal GitHub Actions workflow that builds a wheel for each target and tests
it under the matching Python version:

```yaml
name: Test

on:
  push:
    branches: ['main']
  pull_request:

permissions:
  contents: read

jobs:
  test:
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        python-version: ['3.11', '3.12', '3.13', '3.14', '3.15']
    steps:
      - uses: actions/checkout@v7.0.1
        with:
          persist-credentials: false
      - uses: astral-sh/setup-uv@v10.4.2
      - uses: baskingspot/gh-actions/actions/setup-zig@v0.15.1
        with:
          version: 0.17.1
      - name: Build wheel for target Python
        run: |
          uv python install 3.15
          uv python install ${{ matrix.python-version }}
          uvx --python 3.15 alloconda==0.1.2 wheel --python-version ${{ matrix.python-version }}
      - name: Install and test wheel
        run: |
          uv venv --python ${{ matrix.python-version }} .venv
          uv pip install --python .venv/bin/python --no-deps dist/*.whl
          uv pip install --python .venv/bin/python pytest
          .venv/bin/python -m pytest
```

Notes:

- `uvx --python 3.15` runs the alloconda CLI with Python 3.15 even though the
  test environment uses the matrix target version. The command pins
  `alloconda==0.1.2` for reproducibility; use the same version as your
  project's build backend.
- Each matrix job builds one wheel for its target version; a release workflow
  can build the full matrix once and share `dist/` as an artifact instead. See
  [Pinning the CLI and build backend](#pinning-the-cli-and-build-backend) and
  [Customizing the generated Python and target matrix](publish.md#customizing-the-generated-python-and-target-matrix).
- The example installs the wheel with `--no-deps`. Adjust the install step for
  your project's runtime and test dependencies.

## Package directory and `__init__.py`

`tool.alloconda.package-dir` (or `--package-dir`) names the Python package
directory itself, not the directory that contains it. It can point at a
top-level package directory such as `package-dir = "sourcemap"` instead of
`package-dir = "python/sourcemap"`; the directory name becomes the installed
package name. When `package-dir` is unset, the CLI and backend search the
project root, `src/`, `python/`, and `python/src/` for a directory matching the
project name or containing `__init__.py`.

The backend and CLI manage `__init__.py` the same way:

- If `__init__.py` is missing or empty, alloconda writes a generated
  `__init__.py` that re-exports the extension module.
- If `__init__.py` contains user code, alloconda leaves it unchanged by default.
  Set `force-init = true` (or pass `--force-init`) to overwrite it.
- An `__init__.py` previously generated by alloconda is rewritten so its
  imports match the current module name.
- Set `no-init = true` (or pass `--no-init`) to skip `__init__.py` handling
  entirely. If both `no-init` and `force-init` are enabled, `no-init` wins.

For `alloconda build`, `alloconda develop`, and PEP 517 editable builds, these
changes happen in the source package directory. For `alloconda wheel` and the
PEP 517 wheel backend, `__init__.py` is generated or skipped in a temporary
staging copy, so the source tree is not modified. `no-init` and `force-init` can
be set in `[tool.alloconda]` or passed as PEP 517 config settings (for example
`uv build -C no-init=true`).

## Type stubs and `py.typed`

`addPythonLibrary` also runs a stub generation step during `zig build`,
writing `zig-out/lib/<module>.pyi` next to the compiled library. `alloconda
build`, `alloconda develop`, and PEP 517 editable builds copy that stub into
the package directory; `alloconda wheel`, `alloconda wheel-all`, and PEP 517
wheel builds copy it into the staged package. Nested submodules are rendered as
`types.ModuleType` declarations inside the same `<module>.pyi`, so there are no
extra files to install for submodule trees.

- Generated stubs start with `# Generated by alloconda. Do not edit.` and are
  replaced on the next build.
- If the package already contains a hand-written `<module>.pyi` (one without
  the alloconda header), alloconda preserves it and leaves the generated
  artifact in `zig-out/lib/`. Remove the hand-written file (or copy the
  generated artifact manually) to switch to generated stubs.
- Installing a generated stub also writes an empty `py.typed` marker at the
  package root when one is missing. Hand-written stubs do not get a marker
  added automatically; add an empty `py.typed` file yourself when typing should
  be advertised.
- The `include`/`exclude` filters apply to source package files; generated
  stubs are copied from the build output separately. Hand-written `.pyi` files
  (including a package-level `__init__.pyi` and nested per-module stubs) are
  source files and are packaged normally; generated stubs and a `py.typed`
  marker that was created next to them are build artifacts and are skipped in
  sdists.
- Stub generation derives annotations from Zig types only. It does not parse
  Python source or emit custom `type` aliases, `TypeVar`/generic declarations,
  `AsyncIterator`, or `Awaitable`; `py.Object` returns and properties render as
  `Any`. Use a hand-written `<module>.pyi` (preserved by `build`, `develop`,
  `wheel`, `wheel-all`, and the PEP 517 backend) when a library needs precise
  aliases, generics, unions, or async types. See [Type stubs](zig-api.md#type-stubs-pyi)
  and [Custom aliases, generics, unions, and async
  types](zig-api.md#custom-aliases-generics-unions-and-async-types) for
  examples and limitations.

The stub step loads a small host-target helper library from `python3` (or the
interpreter named by the `PYTHON` environment variable). If stub generation is
not needed, set `.stub = false` in the `addPythonLibrary` call in `build.zig`.
See [Writing modules](zig-api.md) for the metadata mapping and limitations.

## Hatchling and uv workspace packaging

If a project (or one member of a uv workspace) uses Hatchling as its PEP 517
backend instead of `alloconda.build_backend`, build the extension with
alloconda first and map the generated artifacts into the wheel from a Hatchling
build hook (`hatch_build.py`). Set both `build_data["force_include"]` and
`build_data["force_include_editable"]` for top-level extension modules and
`.pyi` stubs:

```toml
[build-system]
requires = ["hatchling", "alloconda"]
build-backend = "hatchling.build"
```

```python
# hatch_build.py
from hatchling.builders.hooks.plugin.interface import BuildHookInterface


class CustomBuildHook(BuildHookInterface):
    PLUGIN_NAME = "custom"

    def initialize(self, version, build_data):
        # Paths are relative to the project root; destinations are relative
        # to the wheel root (site-packages). Use the actual output filename
        # from your alloconda build step.
        files = {
            "build/_native.cpython-315-x86_64-linux-gnu.so": (
                "_native.cpython-315-x86_64-linux-gnu.so"
            ),
            "stubs/_native.pyi": "_native.pyi",
        }
        build_data["pure_python"] = False
        build_data["force_include"].update(files)
        build_data["force_include_editable"].update(files)
```

`force_include` applies to regular wheel builds (including `uv build --package
...`). Editable installs use Hatchling's editable wheel path and need the same
mapping in `force_include_editable`: mappings present only in `force_include`
are not emitted into the editable wheel, so the compiled extension and stubs
would be missing after `uv sync` or another editable install in the workspace.
Include each `.pyi` stub in both mappings at the same destination path as its
corresponding extension module so type checkers resolve the stub next to the
binary. Set `build_data["pure_python"] = False` so Hatchling tags the result as
a platform wheel; if the target Python differs from the interpreter running the
build, set `build_data["tag"]` or `build_data["infer_tag"]` to match the
built extension ABI.

## Project metadata

The backend reads standard PEP 621 fields from `[project]` and writes them to
`METADATA`:

- `authors` and `maintainers`: arrays of `{ name = "...", email = "..." }`
tables. Each entry produces an `Author` or `Author-email` field (and
`Maintainer` or `Maintainer-email` for maintainers) using `Name <email>`,
`Name`, or the bare email address as appropriate. Invalid tables or email
addresses raise a clear error.
- `keywords`: an array of strings emitted as a single comma-separated
`Keywords` field.
- `[project.urls]`: a table of label to URL strings emitted as one
`Project-URL: label, url` field per entry in declaration order.
- `readme`: a path relative to the project root, or a table with `file` or
`text` and an optional `content-type`. README files are read as UTF-8 and
included as the `METADATA` body after a blank line. `Description-Content-Type`
uses an explicit `content-type` when present; otherwise it is inferred as
`text/markdown` for `.md`/`.markdown`, `text/x-rst` for `.rst`, and
`text/plain` for all other extensions. Inline `text` defaults to
`text/plain`. Missing, unreadable, or non-UTF-8 README files raise a clear
error. `twine check --strict` warns when `METADATA` has no long description, so
set `readme` in `[project]` for distributions you intend to publish; current
scaffolds write a minimal `README.md` and set `readme = "README.md"` when
creating `pyproject.toml`, and current `init`/`new` add `readme` to an
existing `pyproject.toml` when absent (preserving existing `readme`/dynamic
metadata and `requires-python`). Older scaffolds or projects not run through
current `init` may need `readme` added manually before building distributions;
do not add a duplicate key if it already exists.

## License metadata

The build backend supports PEP 639 license metadata. The same fields are written
to sdist `PKG-INFO` as wheel `METADATA`.

Set `[project] license` to an SPDX license expression string:

```toml
[project]
license = "BSD-3-Clause AND Apache-2.0"
license-files = ["LICENSE", "LICENSE.Apache", "NOTICE"]
```

The backend writes `License-Expression` and sets `Metadata-Version: 2.4` when
`license` is a string or `license-files` is present. A legacy license table
(`license = { text = "..." }` or `license = { file = "..." }`) still writes the
`License` field and keeps `Metadata-Version: 2.1` unless the project also
declares `license-files`.

`[project] license-files` takes a list of glob patterns relative to the project
root. The backend supports `*`, `?`, `**`, and `[...]`. Each pattern must match
at least one regular file. Patterns must be relative paths and must not contain
`..` or backslashes. An empty list is valid and includes no license files.
Matched license files must be valid UTF-8.

The backend writes one `License-File` field for each matched file. It copies each
file to `.dist-info/licenses/` in wheels, editable wheels, and prepared metadata.
The relative directory structure is preserved. The backend also includes matched
license files in sdists at their project-relative paths, even when `include` or
`exclude` settings would skip them.

## Publishing

Build and publish distributions with `alloconda publish`, which runs the same
`wheel-all`/`sdist` builders, verifies with `twine check --strict`, and uploads
with `uv publish` or `twine upload`. You can also build your wheels with
`alloconda wheel` / `alloconda wheel-all` (or `uv build` with the build
backend), run `twine check --strict dist/*`, and upload with `twine`, and
generate a release workflow with `alloconda generate-ci`. See
[Publishing wheels](publish.md) for CLI options, authentication, trusted
publishing, and a GitHub Actions example.

The repository's own `release.yml` workflow publishes only the `alloconda`
package itself; extension authors publish their own wheels.
