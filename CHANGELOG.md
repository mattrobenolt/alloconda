# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Python 3.15 support. The supported range is now Python 3.11 through 3.15
  across the CLI, example projects, and test matrices.
- Optional `ziglang` PyPI dependency (`alloconda[zig]`), automatic Zig
  resolution with `ziglang` and `uvx` fallbacks, and `--use-pypi-zig` support on
  build commands. End-to-end CI covers system Zig, `ziglang`, and the `uvx`
  fallback.
- Payload-backed classes via `.withPayload(...)`, typed `payloadFrom` accessors,
  and `Class.new()`.
- `py.BaseClass` for subclassable Python types, `__call__` and additional dunder
  slot support, and module attributes via `.withAttrs(...)`.
- Method binding helpers for functions, instance methods, class methods, and
  static methods (`py.function`, `py.method`, `py.classmethod`,
  `py.staticmethod`).
- `py.BytesView` for zero-copy bytes and buffer access, and `py.IoReader` /
  `py.IoWriter` adapters for Python binary streams using Zig 0.17 IO interfaces.
- `alloconda cache list`, `cache path`, and `cache clear` commands, styled CLI
  output, and global `-v`/`--verbose` logging.
- Native dataclass encode/decode in `fastproto` (`encode`, `decode`,
  `encode_into`, `decode_from`) alongside its pure-Python fallback.

### Changed

- Ported to Zig 0.17. The Python C API bindings are translated at build time
  with the official `translate-c` package (pinned as the `translate_c`
  dependency) instead of `@cImport`.
- Switched the development environment to the `baskingspot/nix` flake-parts
  modules; the Zig toolchain is selected from `build.zig.zon` and the dev shell
  uses Python 3.15.
- CI runs through `nix develop --command just ci`, and workspace Justfiles run
  tools through `uv run --all-packages --all-groups --all-extras`; linting uses
  `ziglint`.
- Updated the example projects (`allotest`, `zigzon`, `fastproto`), `wheeltest`,
  and their tests for the Zig 0.17/Python 3.15 toolchain and renamed APIs.
- Refreshed documentation for ownership, error handling, type conversions, and
  class/module examples, and aligned README and CLI documentation with the
  current project layout.
- Ergonomic API updates: expanded automatic Zig-to-Python error mappings, debug
  checks for object ownership misuse, and `anytype` inference for common object
  and container calls.

### Removed

- Removed pre-3.11 `@hasDecl` compatibility guards from the FFI, module, and type
  layers; Python 3.11 is now the minimum supported version.
- Dropped Python 3.10 support.

### Fixed

- Fixed the docs deployment configuration for `wrangler`.
- Updated end-to-end workflows for verbose flag placement, Python include
  detection, and the three Zig resolution paths.
