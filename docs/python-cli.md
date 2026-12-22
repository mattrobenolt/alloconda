# CLI guide

The `alloconda` CLI builds, installs, and packages your extension module. This
guide assumes you run it via `uvx`. The CLI and build backend require Python
3.14 or newer; the extensions and wheels it builds can target Python 3.11–3.15.

## Running via uvx

Use `uvx` to run the CLI:

```bash
uvx alloconda build
uvx alloconda wheel
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

## Scaffold

```bash
uvx alloconda init --name hello_alloconda
```

`alloconda init` creates `build.zig`, `build.zig.zon`, `src/root.zig`, and a
`python/<project_name>/__init__.py` package directory. If a `pyproject.toml`
exists, it adds the `build-system` block automatically.
Pass `--alloconda-path` to use a local alloconda checkout instead of fetching.

## Build

```bash
uvx alloconda build
```

Builds the Zig project, detects the `PyInit_*` symbol, and copies the extension
into the package directory. Use `--package-dir` if the CLI cannot infer it.

## Develop

```bash
uvx alloconda develop
```

Performs an editable install via `pip install -e .` (or `uv pip` if available).

## Wheels

```bash
uvx alloconda wheel
uvx alloconda wheel-all
```

`wheel` builds a single wheel for the current platform. `wheel-all` builds a
matrix across Python versions and platforms. Cross-compilation is a first-class
feature: you can target manylinux, musllinux, and macOS from one host. Windows
is not supported. Missing headers are fetched automatically; use `--no-fetch` to
disable.

## Inspect

```bash
uvx alloconda inspect dist/*.whl --verify
uvx alloconda inspect-lib zig-out/lib/libhello_alloconda.dylib
```

Inspect built wheels (inspect) or libraries (inspect-lib) and print derived metadata.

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
package-dir = "python/hello_alloconda"
python-version = "3.14"
optimize = "fast"
```

Release is the default. Use `--debug` to build with `-Doptimize=debug`. For
release builds, `--optimize` (or `optimize` in `[tool.alloconda]`) accepts
`debug`, `safe`, `fast`, or `small`; `optimize` only affects release builds.
The legacy `Debug`, `ReleaseSafe`, `ReleaseFast`, and `ReleaseSmall` names are
still accepted as aliases. Any CLI flag can override these defaults.
`python-version` may be a list for `wheel-all`; `wheel` accepts a string or a
one-element list and otherwise requires `--python-version` or `wheel-all`.
