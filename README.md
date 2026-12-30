```
  ▜ ▜          ▌
▀▌▐ ▐ ▛▌▛▘▛▌▛▌▛▌▀▌
█▌▐▖▐▖▙▌▙▖▙▌▌▌▙▌█▌
```

# Alloconda

Alloconda is a Zig-first toolkit for building Python extension modules and
cross-compiled wheels. It has two parts:

- A Zig library, `@import("alloconda")`, that wraps the CPython C API: module
  and class definitions, functions and methods with defaults, variadic
  arguments, and options parameters, type conversions and wrappers, errors and
  exceptions, allocators, buffer protocol slots, IO adapters, nested submodules,
  and generated type stubs.
- An `alloconda` CLI and PEP 517 build backend that scaffold projects, build and
  install extensions, fetch target Python headers, build wheels and source
  distributions, publish, generate CI workflows, inspect wheels, and install
  generated stubs.

Zig fits this job for two concrete reasons. First, its comptime features take
the place of a macro layer: bindings are ordinary Zig declarations
(`py.module`, `py.function`, `py.Class`) with argument and return conversions
resolved at compile time. Second, the Zig compiler cross-compiles C-compatible
shared libraries for other targets out of the box. Alloconda uses that to
translate `Python.h` for each target and pair it with python-build-standalone
headers, so `alloconda wheel-all` can build macOS, manylinux, and musllinux
wheels from one machine.

- **Supported Python:** extension targets and wheels support Python 3.11–3.15;
  the `alloconda` CLI and build backend require Python 3.14+.
- **Zig:** 0.17 (or the `ziglang` PyPI package).
- **Supported targets:** macOS, manylinux, and musllinux; Windows is not
  supported (evaluated in
  [#84](https://github.com/mattrobenolt/alloconda/issues/84); restoration is
  deferred).

## Quickstart

Requires `uv`. The examples use the released CLI via `uvx` and follow the
latest release:

```bash
uvx alloconda new hello_alloconda
cd hello_alloconda
uvx alloconda develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

The current release is `0.1.2`. Alloconda is pre-1.0, and the `0.1.x` line
follows the [API stability policy](https://alloconda.withmatt.com/stability.html)
(no breaking changes in `0.1.x`; breaking changes before `1.0.0` require a
minor release). Pin the CLI and build backend to the same exact version for
reproducible builds and CI, for example `uvx alloconda==0.1.2 ...` and
`requires = ["alloconda==0.1.2"]` (or `alloconda[zig]==0.1.2` when using the
`ziglang` PyPI package). See [Pinning the CLI and build
backend](https://alloconda.withmatt.com/build-backend.html#pinning-the-cli-and-build-backend).

Zig 0.17 is used from `PATH` when present; otherwise the CLI falls back to the
`ziglang` PyPI package (or `uvx --from ziglang python-zig`), and
`alloconda init` adds `alloconda[zig]` to `build-system.requires` when no system
Zig is found. When `alloconda init` is run from a source or git checkout, it
pins `build-system.requires` to the running revision so build isolation matches
the CLI only when that commit is reachable from `origin`; if the revision is
unpushed or cannot be determined, it warns and keeps the plain requirement. A
local `--alloconda-path` checkout writes a local `file://` build requirement.
When `--alloconda-path` is omitted, the scaffolded Zig dependency is pinned to
the matching release tag (`?ref=v<version>#<commit>`) for released installs; a
source checkout pins an exact release tag or reachable commit and warns before
falling back to `main`.

`alloconda new` creates the project directory, `build.zig`, `build.zig.zon`,
`src/root.zig`, `python/<project_name>/`, a minimal `README.md`, and a basic
`pyproject.toml` (or run `alloconda init` inside an existing directory; both
add the build backend to `pyproject.toml`, creating it when missing, and write
a minimal `README.md` when none exists). When `alloconda` generates
`pyproject.toml`, it sets `[project] requires-python = ">=3.11"` and
`readme = "README.md"`. For an existing `pyproject.toml`, `alloconda
init`/`new` add `[project] readme = "README.md"` when `readme` is absent,
preserving an existing `readme`, a dynamic `readme`, and `requires-python`.
`twine check --strict` requires the README metadata. Older scaffolds or
projects not run through current `init` may lack `readme` (for example one
from `uv init --bare`); if so, add `readme = "README.md"` and keep a README
file, but do not add a duplicate key if `readme` already exists. Adjust
`requires-python` to the Python versions you support.
`alloconda develop` builds the extension and installs the project in editable
mode. When uv is used, `develop` records its build settings for the project in
`pyproject.toml` (or the uv workspace root), so the next normal `uv run` reuses
the editable install without rebuilding or reinstalling it. `alloconda build`,
`develop`, `wheel`, and `wheel-all` also install the generated `<module>.pyi`
stub and a `py.typed` marker when the stub was produced by stub generation.

Scaffolding computes the project fingerprint locally without invoking Zig
([#78](https://github.com/mattrobenolt/alloconda/issues/78)). On a machine with
a cold Zig global cache, the first `alloconda new` or `alloconda init` that
fetches the default alloconda dependency can still spend about a minute in
`zig fetch` while Zig 0.17 compiles its build runner; repeats on the same
machine usually take about a second. This time is Zig cache warmup, not the
generated project's build cost, and the initial cost depends on the host and
Zig cache state. Scaffolds using `--alloconda-path` do not invoke Zig at all.
Interactive terminals show a
spinner during long phases; non-interactive and verbose logs show status and
completion lines plus periodic elapsed-time heartbeat lines. Use `-v` to print
the underlying commands.

## Build wheels

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

This builds a multi-platform wheel matrix in `dist/`, fetching
python-build-standalone headers on demand. Use `--dry-run` to inspect the
matrix, `--target` to override targets, or `uvx alloconda wheel` for a single
wheel. Add `--abi3` (or set `abi3 = true` in `[tool.alloconda]`) to build an
opt-in stable-ABI wheel (`cp3XX-abi3-<platform>`, Python 3.11 minimum); see
[Packaging](https://alloconda.withmatt.com/build-backend.html#abi3-limitations)
for the limited-API limitations. Build a source distribution with `uvx alloconda
sdist` (or `uv build --sdist`), which writes a `PKG-INFO`-equipped `.tar.gz` to
`dist/` by default. Publish everything with `uvx alloconda publish
--python-version 3.15 --include-musllinux --yes` (builds, runs `twine check
--strict`, and uploads with `uv publish` or `twine`), or generate a GitHub
Actions release workflow with `uvx alloconda generate-ci`; the generated
workflow's Python/target matrix can be customized through `[tool.alloconda]`
or by editing its commands, including ABI3 and cross targets. See
[Cross-compiling wheels](https://alloconda.withmatt.com/cross-compile.html) and
[Publishing wheels](https://alloconda.withmatt.com/publish.html).

## Examples

- [`python/allotest`](python/allotest) — canonical test suite for the public Zig
  API: functions, classes, slot methods, payload storage, error mapping, type
  wrappers, and IO adapters across Python 3.11–3.15.
- [`python/zigzon`](python/zigzon) — ZON (Zig Object Notation) codec implemented
  in Zig, with type stubs and tests.
- [`python/fastproto`](python/fastproto) — protobuf wire-format reader and
  writer with Zig-native and pure-Python (Reader/Writer only) implementations,
  a dataclass encode/decode layer that requires the native extension, and
  benchmarks.

## Documentation

- [Documentation](https://alloconda.withmatt.com/) — tutorial, guides, and CLI
  reference.
- [Why alloconda](https://alloconda.withmatt.com/why-alloconda.html) — how it
  compares to PyO3 and maturin, what Zig adds, and current limitations.
- [API stability policy](https://alloconda.withmatt.com/stability.html) —
  Semantic Versioning expectations, public API definition, and deprecation
  process.
- [Roadmap](https://alloconda.withmatt.com/roadmap.html) — direction and open
  work grouped into milestones.
- [Zig API reference](https://alloconda.withmatt.com/zig-docs/) — generated from
  `src/root.zig` with baskingspot docgen and rendered as an mdBook chapter.
- [Changelog](CHANGELOG.md) — notable changes.
- [Contributing](CONTRIBUTING.md) — development setup, tests, and docs builds.
- [GitHub repository](https://github.com/mattrobenolt/alloconda) and
  [issue tracker](https://github.com/mattrobenolt/alloconda/issues).
