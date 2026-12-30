# Alloconda

Alloconda is Zig-first Python extensions with cross-compiled wheels. It has two
pieces:

- The Zig library, which provides a small wrapper API for CPython.
- The `alloconda` CLI, which builds, installs, and packages extensions.

This book is a user guide for building your own extension with alloconda.
Examples assume `uv` and `uvx` are available for running the CLI. The current
release is `0.1.2`. Examples use unpinned `uvx alloconda` commands to follow the
latest release; alloconda is pre-1.0 and the `0.1.x` line follows the [API
stability policy](stability.md), but pin the CLI and build backend to the same
exact version for reproducible builds and CI (for example
`uvx alloconda==0.1.2 ...` and `requires = ["alloconda==0.1.2"]`). See
[Pinning the CLI and build
backend](build-backend.md#pinning-the-cli-and-build-backend).

Project links:
- Docs: <https://alloconda.withmatt.com/>
- Repo: <https://github.com/mattrobenolt/alloconda>
- Zig API: <https://alloconda.withmatt.com/zig-docs/>
- Stability policy: <https://alloconda.withmatt.com/stability.html>

The Zig API reference is generated from `src/root.zig` with
[baskingspot docgen](https://github.com/baskingspot/docgen), rendered into an
mdBook chapter at `/zig-docs/`, and published with this book at
<https://alloconda.withmatt.com/zig-docs/>.

## What alloconda is best at

Alloconda is built to cross-compile a full wheel matrix from a single machine.
If you care about shipping manylinux, musllinux, and macOS wheels without
multiple build hosts, start with the cross-compilation chapter. Windows is not
supported (evaluated in
[#84](https://github.com/mattrobenolt/alloconda/issues/84); restoration is
deferred).

## Versions

- Zig 0.17
- Extension targets and wheels: Python 3.11 – 3.15
- `alloconda` CLI and build backend: Python 3.14+
- Platforms: macOS and Linux (manylinux/musllinux); Windows is not supported
  (evaluated in [#84](https://github.com/mattrobenolt/alloconda/issues/84);
  restoration is deferred)

Start with the tutorial to scaffold a minimal project and build your first module.
