# FAQ

## Why does `twine check --strict` fail on a fresh project?

`twine check --strict` treats warnings as errors, including missing
`long_description` and `long_description_content_type` metadata. Set
`readme = "README.md"` under `[project]` and keep a README file in the project
root. Current `alloconda init`/`new` write a minimal `README.md` when one is
missing and add `readme = "README.md"` when creating `pyproject.toml` or when
an existing `pyproject.toml` has no `readme` (preserving an existing `readme`,
a dynamic `readme`, and `requires-python`). If your project came from an
older scaffold or was not run through current `init` and its `pyproject.toml`
has no `readme` field (for example one from `uv init --bare`), add it before
building distributions or running `alloconda publish`; do not add a duplicate
key if `readme` already exists.

## Which Python version should `requires-python` declare?

The `alloconda` CLI and build backend require Python 3.14+, while the extensions
and wheels they build target Python 3.11–3.15. `[project] requires-python`
controls which Python versions can install your project and its wheels; when the
scaffold creates `pyproject.toml`, `alloconda` sets it to `>=3.11`, while
older scaffolds may have written the Python that ran the CLI (for example
`>=3.15`), which blocks installation on Python 3.11–3.14. Adjust
`requires-python` to the versions your project supports, and keep building and
testing with Python 3.14+ as described in
[Packaging](build-backend.md#python-versions-for-building-and-testing).

## Why does `alloconda init` run `zig fetch`?

The scaffold adds alloconda as a Zig dependency. When `--alloconda-path` is
omitted, `alloconda init`/`new` choose a ref from the running CLI and pass
`git+https://github.com/mattrobenolt/alloconda#<ref>` to `zig fetch --save`,
which resolves it to a commit and records `.url = "git+https://github.com/mattrobenolt/alloconda?ref=<ref>#<commit>"`
plus a content `.hash` in `build.zig.zon`. Released installs use the matching release
tag (`ref=v<version>`), keeping the scaffolded Zig library aligned with the
CLI and build backend. Source checkouts pin an exact release tag at `HEAD` when
present, otherwise the running commit when it is reachable from `origin`;
unreleased or unpushed checkouts warn and fall back to `main`, which may include
unreleased changes. Use `--alloconda-path` to use a local checkout or explicit
`git+https` URL instead (an explicit URL is passed to `zig fetch` unchanged).
The project fingerprint is computed locally instead of running `zig build`
([#78](https://github.com/mattrobenolt/alloconda/issues/78)), so
`--alloconda-path` scaffolds do not invoke Zig at all. On a cold Zig global
cache, the first `zig fetch` compiles Zig 0.17's build runner into the global
cache, which accounts for most of the first scaffold's wait when the default
dependency is fetched.

## Why does `uv run` reinstall after `alloconda develop`?

It should not. When `develop` uses uv, it records the active debug/release mode
and CLI build overrides for the project package under
`[tool.uv.config-settings-package]` in `pyproject.toml` (or the uv workspace
root), matching the PEP 517 config settings that `uv run` expects. The next
normal `uv run` then reuses the editable install without rebuilding or
reinstalling it. If `develop` cannot record the settings (for example,
`pyproject.toml` has no `[project] name`), it warns and passes
`--config-settings` on the install command instead, and the first `uv run` may
re-sync once; `uv run --no-sync` avoids that sync. A project-level `uv.toml`
takes precedence over `[tool.uv]`, so configure matching
`config-settings-package` there if you use one.

## Why does `alloconda init` pin or warn about the build requirement?

`alloconda init` writes the build requirement for the project's
`[build-system]`. Released PyPI installs use `alloconda` (or `alloconda[zig]`
when no system Zig is found). When the CLI is running from a source or git
checkout, `init` pins the requirement to the running revision when that commit
is reachable from an `origin` remote-tracking branch, for example
`alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@<commit>#subdirectory=python/alloconda`,
so build isolation uses the same code as the CLI instead of whichever release is
on PyPI. If the local checkout has no usable git remote or revision, or the
commit has not been pushed to `origin`, `init` warns that the revision is not
published and keeps the plain requirement instead of writing an uninstallable
git pin. When `--alloconda-path` points at a local alloconda checkout, `init`
also writes a local `file://` build requirement for its Python project; a
`git+https` URL still controls only the Zig dependency in `build.zig.zon`.

## How do I pin the alloconda CLI and build backend?

Because alloconda is pre-1.0 (with `0.1.x` covered by the [API stability
policy](stability.md)), pin the CLI invocation and the build backend to the
same exact version for reproducible builds and CI, for example
`uvx alloconda==0.1.2 build` and
`requires = ["alloconda==0.1.2"]` in `[build-system]` (use
`alloconda[zig]==0.1.2` when relying on the `ziglang` PyPI package). If you
generated a workflow with `alloconda generate-ci`, also pin the `uvx` commands
inside the workflow. See [Pinning the CLI and build
backend](build-backend.md#pinning-the-cli-and-build-backend) and [Pinning the
generated workflow](publish.md#pinning-the-generated-workflow).

## How do I build a source distribution?

Run `alloconda sdist` (or `uv build --sdist`). Both use the PEP 517
`build_sdist` backend and write `<name>-<version>.tar.gz` to `dist/` by default;
use `--out-dir` or `[tool.alloconda] out-dir` to change the location. The sdist
contains `PKG-INFO` with the same Core Metadata as wheels plus the project's
source, metadata, README, and license files. See [Publishing
wheels](publish.md#build-and-verify-wheels).

## How do I generate type stubs?

`zig build` generates `<module>.pyi` from the module definition. `alloconda
build`, `develop`, `wheel`, and `wheel-all`, plus PEP 517 builds, install the
stub (with an empty `py.typed` marker when the stub is generated). Nested
submodules are included in the same stub file. Hand-written stubs are
preserved; set `.stub = false` in the `addPythonLibrary` call to skip
generation. Generated stubs map `py.Object` to `Any` and do not synthesize
custom `type` aliases, generics, `AsyncIterator`, or `Awaitable`; keep a
hand-written `.pyi` stub (and add `py.typed` yourself) for precise async or
alias-heavy APIs. See [Packaging](build-backend.md) and [Type stubs](zig-api.md#type-stubs-pyi)
for the supported metadata, examples, and limitations.

## How do I make high-volume wrapper classes smaller?

Use `.withNoDict()` or its `.withSlots()` alias on `py.Class`/`py.BaseClass`
to omit the per-instance dictionary. The layout starts payload storage at the
base object header (no managed-dict preheader or inline dict pointer), rejects
dynamic attributes like Python `__slots__`, and is GC-tracked only when the
payload defines `traverse`/`clear` (in all builds, including ABI3). See
[No-dict (slots-only) classes](zig-api.md#no-dict-slots-only-classes) for the
`__basicsize__` formula and a high-volume example.

## How do I publish wheels or generate a release workflow?

Run `alloconda publish` to build wheels with the `wheel-all` matrix plus an
sdist, verify with `twine check --strict`, and upload with `uv publish` or
`twine upload` (pass `--yes` for non-interactive use). `alloconda generate-ci`
writes a pinned GitHub Actions workflow with a PyPI trusted-publishing job. See
[Publishing wheels](publish.md) for options, authentication, and examples.

## Can I build stable-ABI (abi3) wheels?

Yes. Pass `--abi3` to `build`, `wheel`, `wheel-all`, or `develop`, or set
`abi3 = true` (and optionally `abi3-version = "3.11"`) in `[tool.alloconda]`.
The minimum ABI3 target is Python 3.11; limited-API caveats are documented in
[ABI3 limitations](build-backend.md#abi3-limitations).

## Why does `alloconda build` ask for a package directory?

The CLI needs a Python package directory to copy the extension into and to write
`__init__.py`. If it cannot infer one, pass `--package-dir` or set
`tool.alloconda.package-dir` in `pyproject.toml`.

## How do I rename the extension module?

Set the module name in `src/root.zig` and pass `--module` to the CLI if you need
to override symbol detection. You can also set `tool.alloconda.module-name`.

## Why does module detection fall back to `nm`/`readelf` or the library filename?

When `tool.alloconda.module-name` is unset, alloconda detects the module from
the exported `PyInit_*` symbol using `lief`. If `lief` cannot be imported or
loaded — for example in a NixOS `uv` isolated build environment where
`libstdc++.so.6` is unavailable — alloconda falls back to `nm` (and `readelf` as
a secondary on Linux), then to the Zig library filename (for example
`lib_pgz.so` -> `_pgz` and `libfastproto.so` -> `fastproto`). Set
`tool.alloconda.module-name` or pass `--module` to bypass detection entirely.
