# Tutorial: your first module

This tutorial creates a tiny extension module that exposes `hello(name)`.

## Prerequisites

- Zig 0.17.x.
- Python 3.11–3.15 for extension targets; the `alloconda` CLI and build backend
  require Python 3.14+.
- `uv` for project init and running the CLI via `uvx`.
- Network access for `zig fetch` (or pass `--alloconda-path`).

These instructions describe the current `main` branch; the published PyPI
release predates the Zig 0.17/Python 3.15 tree, its automatic `ziglang`
resolution, and recent binding and CLI features. Until a new release is
published, run the CLI from a source checkout or pin the git revision when
testing current `main`.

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
```

To skip the manual `uv init` step, `uvx alloconda new hello_alloconda` creates
the project directory, `pyproject.toml`, and the same scaffolded files in one
command; then `cd hello_alloconda`.

If you want to use a local alloconda checkout during development, pass
`--alloconda-path ../alloconda`. Otherwise `alloconda init` will pin the
Zig dependency via `zig fetch`. When `alloconda init` itself is running from a
source or git checkout, it also pins `build-system.requires` to the running
revision only when that commit is reachable from `origin`; if the revision is
unpushed or cannot be determined, it warns and keeps the plain requirement.
Local `--alloconda-path` checkouts also produce a local `file://` build
requirement; released installs keep the plain PyPI `alloconda` requirement.

`alloconda init` writes:

- `build.zig`
- `build.zig.zon`
- `src/root.zig`

The default module name is `_<project_name>` (so `_hello_alloconda` here).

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

## 5) Edit the module

Open `src/root.zig` and add new functions or classes using `py.function`,
`py.method`, and `py.Class`. The next chapters show the available patterns.

## 6) Cross-compile your first wheel matrix

Alloconda can build a multi-platform wheel matrix from one machine. Start with a
dry run to see the matrix:

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux --dry-run
```

Then run the build (headers are fetched automatically by default):

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

Windows is not supported; the matrix covers macOS and Linux targets. Pass
`--abi3` for stable-ABI wheels, or use `alloconda publish` / `alloconda
generate-ci` for releases. For detailed targeting and configuration, see the
cross-compilation and publishing chapters.

Build wheels with Python 3.15 and Zig, then install and test each built wheel
under its target Python 3.11–3.15. Running `uv sync` or building under Python
3.11–3.13 can fail during build isolation because the `alloconda` build backend
requires Python 3.14+. See
[Packaging](build-backend.md#python-versions-for-building-and-testing) for a
GitHub Actions test matrix example.
