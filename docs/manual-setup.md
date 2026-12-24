# Manual Setup

This guide shows how to add alloconda to an existing Zig project. Use this when
you already have Zig code and want to expose it to Python.

For new projects, `alloconda init` handles this automatically.

## Prerequisites

- An existing Zig project with `build.zig` and `build.zig.zon`
- A Python package directory (e.g., `mypackage/`)
- `pyproject.toml` for your Python project

## Step 1: Update pyproject.toml

Add alloconda as the build backend:

```toml
[build-system]
requires = ["alloconda"]
build-backend = "alloconda.build_backend"
```

Optional configuration can be added under `[tool.alloconda]`, but defaults
usually work. See the [CLI documentation](python-cli.md) for available options.

Alloconda is pre-1.0 and the `0.1.x` line follows the [API stability
policy](stability.md): pin the build backend and CLI to the same exact version
for reproducible builds and CI, for example
`requires = ["alloconda==0.1.2"]` in `[build-system]` and
`uvx alloconda==0.1.2 ...` for CLI commands (use
`alloconda[zig]==0.1.2` when relying on the `ziglang` PyPI package). See
[Pinning the CLI and build backend](build-backend.md#pinning-the-cli-and-build-backend).

## Step 2: Add alloconda dependency

Use `zig fetch` to add alloconda to your `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/mattrobenolt/alloconda#v0.1.2
```

With Zig 0.17 the ref is supplied as the URL fragment (`#<ref>`). This resolves
the `v0.1.2` release tag and records it with a pinned commit and hash:

```zig
.alloconda = .{
    .url = "git+https://github.com/mattrobenolt/alloconda?ref=v0.1.2#<commit>",
    .hash = "...",
},
```

Use `#main` or `#<commit>` if you intentionally track another revision.
`alloconda init` selects `#v<version>` for released installs, a release tag or
reachable source commit for checkouts, and falls back to `#main` with a warning
for unreleased or unpushed checkouts.

If the dependency is marked `.lazy = true` in `build.zig.zon`:

```zig
.alloconda = .{
    .url = "git+https://github.com/mattrobenolt/alloconda?ref=v0.1.2#<commit>",
    .hash = "...",
    .lazy = true,
},
```

then `build.zig` uses `b.lazyImport` instead of a top-level
`@import("alloconda")`:

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    if (b.lazyImport(@This(), "alloconda")) |alloconda_build| {
        const alloconda = b.dependency("alloconda", .{
            .target = target,
            .optimize = optimize,
        });
        // ... create the bindings module and call
        // alloconda_build.addPythonLibrary(...)
    }
}
```

`lazyImport` returns `null` while the dependency is being fetched and asks the
build runner to fetch it; the build then runs again with the imported build
helper. The rest of the setup works the same inside the `if` block.

### Monorepos and optional bindings

If your repository already has a root `build.zig` for native targets that do
not use alloconda, avoid adding alloconda to the root `build.zig.zon`, even
with `.lazy = true`:

```zig
// Avoid in the root build.zig.zon:
.alloconda = .{
    .path = "../alloconda",
    .lazy = true,
},
```

`.lazy = true` only defers fetching and importing the dependency. Zig still
records the local `.path` dependency in the root package graph and hashes its
contents, so changes in the alloconda checkout can invalidate cached results
for unrelated root targets (for example a `make-test-cert` step) even when the
root build never enters the Python bindings path.

Give the Python bindings their own Zig package with `build.zig` and
`build.zig.zon` in the Python package directory, for example
`bindings/python/build.zig` and `bindings/python/build.zig.zon`, and keep
`.alloconda` only in that package's `build.zig.zon`. Put the binding's
`pyproject.toml` and Python package in that directory (or make it a uv
workspace member) so `alloconda build`, `alloconda develop`, and `uv build
--package ...` run `zig build` in the binding package instead of the repository
root. See
[Project layout](project-layout.md#monorepos-and-optional-bindings).

## Step 3: Update build.zig

Import alloconda's build helpers and create a Python library target.

**Before** (typical Zig project):

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ... existing module/executable setup
}
```

**After** (with alloconda):

```zig
const std = @import("std");
const alloconda_build = @import("alloconda");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Get alloconda dependency
    const alloconda = b.dependency("alloconda", .{
        .target = target,
        .optimize = optimize,
    });

    // Your existing Zig module (optional - if you have library code)
    const mylib = b.addModule("mylib", .{
        .root_source_file = b.path("src/mylib/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Python bindings module - imports both alloconda and your library
    const bindings = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .imports = &.{
            .{ .name = "alloconda", .module = alloconda.module("alloconda") },
            .{ .name = "mylib", .module = mylib },
        },
    });

    // Build the Python extension library
    const lib = alloconda_build.addPythonLibrary(b, .{
        .name = "_native",
        .root_module = bindings,
    });
    b.installArtifact(lib);

    // ... keep existing test steps, executables, etc.
}
```

Key changes:

1. Import `alloconda_build` at the top (or with `b.lazyImport` for a lazy
   dependency)
2. Get the alloconda dependency with `b.dependency("alloconda", ...)`
3. Create a module for your Python bindings that imports `alloconda`
4. Use `alloconda_build.addPythonLibrary()` to create the shared library

## Step 4: Create Python bindings

Create `src/root.zig` (or wherever your bindings module points) with your
Python module definition:

```zig
const py = @import("alloconda");
const mylib = @import("mylib");

pub const MODULE = py.module("My module description.", .{
    .some_function = py.function(someFunction, .{
        .doc = "Function documentation.",
    }),
});

fn someFunction(arg: i64) i64 {
    return mylib.doSomething(arg);
}
```

The module name comes from `addPythonLibrary(.name=...)` and should match what
your Python `__init__.py` imports. A leading underscore (e.g., `_native`) is
conventional for extension modules.

## Step 5: Update Python __init__.py

Your Python package's `__init__.py` should import from the native module:

```python
try:
    from mypackage._native import some_function
    __native__ = True
except ImportError:
    # Fallback to pure Python implementation if available
    from mypackage._pure import some_function
    __native__ = False
```

## Step 6: Build and test

```bash
# Build the extension
uvx alloconda build

# Or install in development mode
uvx alloconda develop

# Reproducible pinned equivalents:
# uvx alloconda==0.1.2 build
# uvx alloconda==0.1.2 develop

# Test the import
python -c "import mypackage; print(mypackage.__native__)"
```

## Project structure

A typical project after setup:

```
myproject/
├── pyproject.toml
├── build.zig
├── build.zig.zon
├── src/
│   ├── root.zig          # Python bindings (pub const MODULE)
│   └── mylib/
│       └── root.zig      # Your Zig library code
└── mypackage/
    ├── __init__.py       # Imports from _native
    └── _pure.py          # Optional pure Python fallback
```

## Next steps

- See [Writing modules](zig-api.md) for the Zig API
- See [Working with Python types](types.md) for type conversions
- See [Error handling](errors.md) for exception mapping
