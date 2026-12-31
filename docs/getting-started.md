# Tutorial: your first module

This tutorial creates a tiny extension module that exposes `hello(name)`.

## Prerequisites

- Zig 0.17.x.
- Python 3.11–3.15 for extension targets; the `alloconda` CLI and build backend
  require Python 3.14+.
- `uv` for project init and running the CLI via `uvx`.
- Network access for `zig fetch` (or pass `--alloconda-path`).

The examples use the released CLI via `uvx`. The current release is `0.1.3`;
alloconda is pre-1.0, and the `0.1.x` line follows the [API stability
policy](stability.md), while unpinned `uvx alloconda` follows the latest
release. For reproducible builds and CI, pin the CLI and build backend to the
same version, for example
`uvx alloconda==0.1.3 ...` and `requires = ["alloconda==0.1.3"]` (or
`alloconda[zig]==0.1.3` when using the Zig PyPI package). See [Pinning the CLI
and build backend](build-backend.md#pinning-the-cli-and-build-backend). The
unpinned commands below match the latest release.

## 1) Initialize a Python project (uv)

Start by creating a `pyproject.toml` with `uv`:

```bash
mkdir hello_alloconda
cd hello_alloconda
uv init --bare
```

`uv init` writes a `pyproject.toml` with basic project metadata, including the
project name that `alloconda init` will reuse. `alloconda init` will also add
the build backend stanza automatically.

## 2) Scaffold the Zig project

From a working directory, run:

```bash
uvx alloconda init
# Or, for a reproducible build with a pinned CLI:
uvx alloconda==0.1.3 init
```

To skip the manual `uv init` step, `uvx alloconda new hello_alloconda` creates
the project directory, `pyproject.toml`, and the same scaffolded files in one
command; then `cd hello_alloconda`.

If you want to use a local alloconda checkout during development, pass
`--alloconda-path ../alloconda`. Otherwise `alloconda init` pins the Zig
dependency via `zig fetch`: released CLI installs fetch the matching release
tag (recorded in `build.zig.zon` as `?ref=v<version>#<commit>`), source
checkouts pin an exact release tag or reachable commit, and unreleased or
unpushed checkouts warn and fall back to `main`. When `alloconda init` itself is
running from a source or git checkout, it also pins `build-system.requires` to
the running revision only when that commit is reachable from `origin`; if the
revision is unpushed or cannot be determined, it warns and keeps the plain
requirement.
Local `--alloconda-path` checkouts also produce a local `file://` build
requirement; released installs keep the plain PyPI `alloconda` requirement.
For reproducible projects and CI, replace the plain requirement with an exact
version matching the CLI, for example
`requires = ["alloconda==0.1.3"]` in `pyproject.toml` (or
`alloconda[zig]==0.1.3` when relying on the `ziglang` PyPI package).

`alloconda init` writes:

- `build.zig`
- `build.zig.zon`
- `src/root.zig`
- `README.md` (a minimal file, when one does not already exist)

The default module name is `_<project_name>` (so `_hello_alloconda` here).

Current `alloconda init` and `alloconda new` write a minimal `README.md` when
one is missing. When they create `pyproject.toml`, `alloconda` sets
`[project] readme = "README.md"` and `[project] requires-python = ">=3.11"`.
When `pyproject.toml` already exists, they add `[project] readme =
"README.md"` if `readme` is absent, preserving an existing `readme`, a dynamic
`readme`, and `requires-python`. The `readme` metadata is required for
`twine check --strict` and `alloconda publish` to pass their distribution
checks. If your `pyproject.toml` came from an older release or was not run
through current `init` and lacks a `readme` field (for example one created by
`uv init --bare`), add `readme = "README.md"` under `[project]` and keep a
README file before publishing; do not add a duplicate key if `readme` already
exists. Existing `requires-python` metadata is preserved; adjust it to the
Python versions your project supports. That field controls installation and
wheel `Requires-Python`, separate from the Python 3.14+ requirement of the
`alloconda` CLI and build backend.

Scaffolding computes the project fingerprint locally and fetches the alloconda
Zig dependency. On a machine with a cold Zig global cache, the first `alloconda
init` or `alloconda new` that fetches the default dependency can still spend
about a minute in `zig fetch` while Zig 0.17 compiles its build runner; repeat
runs on the same machine usually take about a second, and scaffolds using
`--alloconda-path` do not invoke Zig at all. This time is Zig cache warmup,
not the generated project's build cost, and the initial cost depends on the
host and Zig cache state. Interactive terminals show a spinner during the long
phase; non-interactive and verbose
logs show status and completion lines plus periodic elapsed-time heartbeat
lines. Pass `-v` (`uvx alloconda -v new ...`) to print the underlying
commands.

## 3) Verify the Python package

`alloconda init` creates `python/<project_name>/__init__.py` so the CLI can
locate the package directory. If you prefer a different layout, move the
package and set `tool.alloconda.package-dir` in `pyproject.toml`; the value is
the package directory itself, so a package kept at the project root uses
`package-dir = "<project_name>"` rather than `python/<project_name>`. See
[Packaging](build-backend.md#package-directory-and-__init__py) for how
`__init__.py` is handled when it already exists.

## 4) Build and import

```bash
uvx alloconda build
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

If `alloconda build` cannot infer your package directory, pass it explicitly:

```bash
uvx alloconda build --package-dir python/hello_alloconda
```

The CLI copies the built extension into the package directory, generates an
`__init__.py` that re-exports the extension module, and installs the generated
`<module>.pyi` stub with a `py.typed` marker.

If you prefer an editable install, use:

```bash
uvx alloconda develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

When `alloconda develop` uses uv, it records its build settings for the project
in `pyproject.toml` (or the uv workspace root) under
`[tool.uv.config-settings-package]`, so this next `uv run` (and later runs)
reuse the editable install without rebuilding or reinstalling it.

## 5) Edit the module

Open `src/root.zig` and add new functions or classes using `py.function`,
`py.method`, and `py.Class`. The next chapters show the available patterns.

After editing, rebuild and reinstall before importing the change. Editable
installs do not watch source files:

```bash
uvx alloconda develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

`alloconda develop` rebuilds the extension (debug by default; pass `--release`
for an optimized build), refreshes the generated stub, and reinstalls the
editable package. `alloconda build` rebuilds the extension in the package
directory without reinstalling; use it if the project environment already
imports the package and you only need the updated extension. Import in a new
Python process after rebuilding, because an extension module that was already
imported in a running process is not replaced.

## 6) Test and check types

A quick smoke check in the project environment:

```bash
uv run python -c "import hello_alloconda; assert hello_alloconda.hello('alloconda') == 'alloconda'"
```

The scaffold does not include tests or configure a linter or test runner; add
your own tests and development dependencies for the tools you prefer, such as
`pytest` and `ruff`. A minimal test file, for example `tests/test_smoke.py`:

```python
import hello_alloconda


def test_hello():
    assert hello_alloconda.hello("alloconda") == "alloconda"
```

To test the packaged artifact rather than the source tree, build a wheel with
Python 3.15, install it into a clean environment without dependencies, and run
pytest. Adjust the install step for your project's runtime and test
dependencies:

```bash
uvx --python 3.15 alloconda wheel
uv venv --python 3.15 .venv-test
uv pip install --python .venv-test/bin/python --no-deps dist/*.whl
uv pip install --python .venv-test/bin/python pytest
.venv-test/bin/python -m pytest
```

The generated `<module>.pyi` stub and `py.typed` marker installed by `build` and
`develop` also let type checkers such as mypy or ty validate code that imports
the extension. Generated stubs derive annotations from Zig types only; for
custom `type` aliases, generics, unions, or async `Awaitable`/`AsyncIterator`
types, keep a hand-written `.pyi` stub (it is preserved by builds) and add an
empty `py.typed` marker yourself. See [Type stubs](zig-api.md#type-stubs-pyi) and
[Custom aliases, generics, unions, and async
types](zig-api.md#custom-aliases-generics-unions-and-async-types). See
[Packaging](build-backend.md#python-versions-for-building-and-testing) for the
wheel-matrix test workflow that builds with Python 3.15 and tests each target
Python 3.11–3.15.

## 7) Cross-compile your first wheel matrix

Alloconda can build a multi-platform wheel matrix from one machine. Start with a
dry run to see the matrix:

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux --dry-run
```

Then run the build (headers are fetched automatically by default):

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

Windows is not supported; the matrix covers macOS and Linux targets (evaluated
in [#84](https://github.com/mattrobenolt/alloconda/issues/84); restoration is
deferred). Pass
`--abi3` for stable-ABI wheels, or use `alloconda publish` / `alloconda
generate-ci` for releases. For detailed targeting and configuration, see the
cross-compilation and publishing chapters.

Build wheels with Python 3.15 and Zig, then install and test each built wheel
under its target Python 3.11–3.15. Running `uv sync` or building under Python
3.11–3.13 can fail during build isolation because the `alloconda` build backend
requires Python 3.14+. Also check `[project] requires-python` in
`pyproject.toml`: it controls which Python versions can install the project and
its wheels, independently of the target selected with `--python-version`. See
[Packaging](build-backend.md#python-versions-for-building-and-testing) for a
GitHub Actions test matrix example.
