# Cross-compiling wheels

Alloconda is designed to build wheels for multiple targets from a single machine.
This is a core feature: you can produce a full matrix without juggling separate
build hosts. Supported platforms are macOS and Linux (manylinux and musllinux);
Windows is not supported (evaluated in
[#84](https://github.com/mattrobenolt/alloconda/issues/84); restoration is
deferred).

The examples use unpinned `uvx alloconda` commands to follow the latest release.
Alloconda is pre-1.0 and the `0.1.x` line follows the [API stability
policy](stability.md); for reproducible cross builds and CI, pin the CLI and
build backend to the same exact version, for example
`uvx alloconda==0.1.2 ...` and `requires = ["alloconda==0.1.2"]` (see
[Pinning the CLI and build backend](build-backend.md#pinning-the-cli-and-build-backend)).
For CI matrix customization across Python 3.11–3.15, ABI3, and cross targets,
see [Customizing the generated Python and target matrix](publish.md#customizing-the-generated-python-and-target-matrix).

## How it works (high level)

- Zig handles cross compilation for the extension module.
- alloconda can fetch python-build-standalone headers for target platforms.
- `alloconda wheel-all` coordinates a build matrix across Python versions and
  platforms.

Python 3.13+ headers select between multiple atomic-operation backends.
Alloconda translates them with CPython's GCC builtin atomics
(`_Py_USE_GCC_BUILTIN_ATOMICS=1`) because translate-c's Aro frontend cannot
represent the C11 `_Atomic(void*)` helpers used by the fallback path on Darwin
targets. This is automatic for macOS and Linux builds; older Python headers and
ABI3 builds are unaffected.

## Fetch target headers

For cross builds, fetch headers for the target Python version and platform:

```bash
uvx alloconda python fetch --version 3.15 --manylinux 2_28 --arch x86_64
# Pinned example: uvx alloconda==0.1.2 python fetch ...
```

The headers are cached locally and reused across builds. The cache root follows
`XDG_CACHE_HOME` (fallback `~/.cache/alloconda/pbs`) and can be overridden with
`ALLOCONDA_PBS_CACHE` or `--cache-dir`.

Both `wheel` and `wheel-all` fetch missing headers automatically; use `--no-fetch`
to disable network access.

Use the cache helper commands to inspect or clear cached headers:

```bash
uvx alloconda cache list
uvx alloconda cache path
uvx alloconda cache clear
```

## Build a single cross-target wheel

```bash
uvx alloconda wheel \
  --python-version 3.14 \
  --manylinux 2_28 \
  --arch x86_64
```

Examples for other targets:

```bash
# macOS arm64
uvx alloconda wheel --python-version 3.15 --platform-tag macosx_14_0_arm64 --arch arm64
```

Windows targets are not supported.

When `--python-version` is set, alloconda fetches headers automatically and uses
them to select the right extension suffix. Use `--no-fetch` to require a
pre-populated cache.

## Build a full matrix

By default, `wheel-all` targets macOS (arm64 + x86_64) and manylinux 2_28
(x86_64 + aarch64). You can extend this matrix with musllinux or override it
entirely. Windows is not supported.

```bash
uvx alloconda wheel-all --python-version 3.15 --include-musllinux
```

Use `--dry-run` to inspect the matrix before building. Use `--no-fetch` when you
want to require a pre-populated header cache:

```bash
uvx alloconda wheel-all --python-version 3.14 --include-musllinux --dry-run
uvx alloconda wheel-all --python-version 3.14 --include-musllinux --no-fetch
```

To override the target list explicitly, use `--target` (repeatable):

```bash
uvx alloconda wheel-all --python-version 3.14 \\
  --target macosx_14_0_arm64 \\
  --target manylinux_2_28_x86_64
```

## Configure defaults in `tool.alloconda`

Set project defaults in `pyproject.toml` so you don’t have to repeat flags:

```toml
[tool.alloconda]
python-version = ["3.14"]
optimize = "fast"
targets = [
  "macosx_14_0_arm64",
  "macosx_11_0_x86_64",
  "manylinux_2_28_x86_64",
  "manylinux_2_28_aarch64",
]
```

Release builds are the default; use `--debug` when you want `-Doptimize=debug`.
Use `--optimize` (or `optimize` in `[tool.alloconda]`) to select `debug`,
`safe`, `fast`, or `small` for release builds. Legacy `Debug`, `ReleaseSafe`,
`ReleaseFast`, and `ReleaseSmall` names are still accepted as aliases.
