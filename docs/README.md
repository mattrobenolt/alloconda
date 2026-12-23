# Alloconda

Alloconda is Zig-first Python extensions with cross-compiled wheels. It has two
pieces:

- The Zig library, which provides a small wrapper API for CPython.
- The `alloconda` CLI, which builds, installs, and packages extensions.

This book is a user guide for building your own extension with alloconda.
Examples assume `uv` and `uvx` are available for running the CLI. These docs
describe the current `main` branch; the published PyPI release (`0.0.1a8`)
predates the Zig 0.17/Python 3.15 tree, automatic `ziglang` resolution, and
commands such as `new`, `sdist`, `publish`, and `generate-ci`. Plain
`uvx alloconda` resolves that older release, and `alloconda --version` prints
`0.0.1a8` for both it and the current `main` checkout. Until a new release is
published, run current `main` from the root of a source checkout or a pinned git
revision; the [Tutorial](getting-started.md) and [CLI guide](python-cli.md) show
the invocation.

Project links:
- Docs: <https://alloconda.withmatt.com/>
- Repo: <https://github.com/mattrobenolt/alloconda>
- Zig API: <https://alloconda.withmatt.com/zig-docs/>

The Zig API reference is generated from `src/root.zig` and published alongside
this book at <https://alloconda.withmatt.com/zig-docs/>.

## What alloconda is best at

Alloconda is built to cross-compile a full wheel matrix from a single machine.
If you care about shipping manylinux, musllinux, and macOS wheels without
multiple build hosts, start with the cross-compilation chapter. Windows is not
supported.

## Versions

- Zig 0.17
- Extension targets and wheels: Python 3.11 – 3.15
- `alloconda` CLI and build backend: Python 3.14+
- Platforms: macOS and Linux (manylinux/musllinux); Windows is not supported

Start with the tutorial to scaffold a minimal project and build your first module.
