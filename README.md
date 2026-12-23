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
  supported.

## Quickstart

Requires `uv`. These instructions describe the current `main` branch; the
published PyPI release (`0.0.1a8`) predates the Zig 0.17/Python 3.15 tree, its
automatic `ziglang` resolution, the current binding and CLI features, and the
`new`, `sdist`, `publish`, `generate-ci`, `cache`, `-v`, and `--use-pypi-zig`
CLI additions. Plain `uvx alloconda` resolves that older PyPI release, and
`alloconda --version` prints `0.0.1a8` for both the release and the current
`main` checkout, so it does not distinguish them. Until a new release is
published, run current `main` from a source checkout or a pinned git revision:

```bash
# From the alloconda repository root:
uvx --from ./python/alloconda alloconda new hello_alloconda
# Or from anywhere, pinned to a git revision:
uvx --from 'git+https://github.com/mattrobenolt/alloconda@<commit>#subdirectory=python/alloconda' alloconda new hello_alloconda
```

On `main`, Zig 0.17 is used from `PATH` when present; otherwise the CLI falls
back to the `ziglang` PyPI package (or `uvx --from ziglang python-zig`), and
`alloconda init` adds `alloconda[zig]` to `build-system.requires` when no system
Zig is found. When `alloconda init` is run from a source or git checkout, it
pins `build-system.requires` to the running revision so build isolation matches
the CLI only when that commit is reachable from `origin`; if the revision is
unpushed or cannot be determined, it warns and keeps the plain requirement. A
local `--alloconda-path` checkout writes a local `file://` build requirement.

Until a release includes the current CLI, substitute the source checkout or
pinned git `--from` invocation shown above for plain `uvx alloconda` in these
commands:

```bash
uvx alloconda new hello_alloconda
cd hello_alloconda
uvx alloconda develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

`alloconda new` creates the project directory, `build.zig`, `build.zig.zon`,
`src/root.zig`, `python/<project_name>/`, a minimal `README.md`, and a basic
`pyproject.toml` (or run `alloconda init` inside an existing directory; both
add the build backend to `pyproject.toml`, creating it when missing, and write
a minimal `README.md` when none exists). When current `main` generates
`pyproject.toml`, it sets `[project] requires-python = ">=3.11"` and
`readme = "README.md"`. For an existing `pyproject.toml`, current `alloconda
init`/`new` add `[project] readme = "README.md"` when `readme` is absent,
preserving an existing `readme`, a dynamic `readme`, and `requires-python`.
`twine check --strict` requires the README metadata. Older scaffolds or
projects not run through current `init` may lack `readme` (for example one
from `uv init --bare`); if so, add `readme = "README.md"` and keep a README
file, but do not add a duplicate key if `readme` already exists. Adjust
`requires-python` to the Python versions you support.
`alloconda develop` builds the extension and installs the project in editable
mode. `alloconda build`, `develop`, `wheel`, and `wheel-all` also install the
generated `<module>.pyi` stub and a `py.typed` marker when the stub was
produced by stub generation.

The first `alloconda new` or `alloconda init` on a machine with a cold Zig
global cache can spend about a minute resolving the project fingerprint and
warming Zig's cache; repeats on the same machine usually take about a second.
This time is Zig cache warmup, not the generated project's build cost, and the
initial cost depends on the host and Zig cache state. Interactive terminals
show a spinner during long phases; non-interactive and verbose logs show status
and completion lines plus periodic elapsed-time heartbeat lines. Use `-v` to
print the underlying commands.

## Build wheels

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

This builds a multi-platform wheel matrix in `dist/`, fetching
python-build-standalone headers on demand. Use `--dry-run` to inspect the
matrix, `--target` to override targets, or `uvx alloconda wheel` for a single
wheel. Add `--abi3` (or set `abi3 = true` in `[tool.alloconda]`) to build an
opt-in stable-ABI wheel (`cp3XX-abi3-<platform>`, Python 3.11 minimum); see
[Packaging](https://alloconda.withmatt.com/build-backend.html#stable-abi-abi3-wheels)
for the limited-API limitations. Build a source distribution with `uvx alloconda
sdist` (or `uv build --sdist`), which writes a `PKG-INFO`-equipped `.tar.gz` to
`dist/` by default. Publish everything with `uvx alloconda publish
--python-version 3.15 --include-musllinux --yes` (builds, runs `twine check
--strict`, and uploads with `uv publish` or `twine`), or generate a GitHub
Actions release workflow with `uvx alloconda generate-ci`. See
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
  compares to PyO3 and maturin, what Zig adds, and current gaps.
- [Roadmap](https://alloconda.withmatt.com/roadmap.html) — direction and open
  work grouped into milestones.
- [Zig API reference](https://alloconda.withmatt.com/zig-docs/) — generated from
  `src/root.zig`.
- [Changelog](CHANGELOG.md) — notable changes.
- [Contributing](CONTRIBUTING.md) — development setup, tests, and docs builds.
- [GitHub repository](https://github.com/mattrobenolt/alloconda) and
  [issue tracker](https://github.com/mattrobenolt/alloconda/issues).
