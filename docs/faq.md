# FAQ

## Why does `alloconda init` run `zig fetch`?

The scaffold adds alloconda as a Zig dependency. By default it fetches
`git+https://github.com/mattrobenolt/alloconda`, which gives you a pinned hash in
`build.zig.zon`. Use `--alloconda-path` if you want a local checkout instead.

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
