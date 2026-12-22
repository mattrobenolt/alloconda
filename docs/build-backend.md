# Packaging

Alloconda provides a PEP 517 build backend so standard tooling can build wheels
for your extension.

## Build backend setup

Add this to `pyproject.toml`:

```toml
[build-system]
requires = ["alloconda"]
build-backend = "alloconda.build_backend"
```

## Building wheels

You can either use the alloconda CLI via `uvx`:

```bash
uvx alloconda wheel
```

Or use standard PEP 517 tooling, such as `uv build --package your-project`. The
build backend reads `pyproject.toml` metadata and `tool.alloconda` settings.

For cross-compilation and multi-target builds, prefer the CLI (`wheel` /
`wheel-all`) so you can control the target matrix directly.

Release builds are the default. Use `--config-settings debug=true` for debug
builds, or set `optimize` in `tool.alloconda` (for example `fast`, `safe`,
`small`, or `debug`; legacy `Debug`/`Release*` names are also accepted) to
override release optimization.

## License metadata

The build backend supports PEP 639 license metadata.

Set `[project] license` to an SPDX license expression string:

```toml
[project]
license = "BSD-3-Clause AND Apache-2.0"
license-files = ["LICENSE", "LICENSE.Apache", "NOTICE"]
```

The backend writes `License-Expression` and sets `Metadata-Version: 2.4` when
`license` is a string or `license-files` is present. A legacy license table
(`license = { text = "..." }` or `license = { file = "..." }`) still writes the
`License` field and keeps `Metadata-Version: 2.1` unless the project also
declares `license-files`.

`[project] license-files` takes a list of glob patterns relative to the project
root. The backend supports `*`, `?`, `**`, and `[...]`. Each pattern must match
at least one regular file. Patterns must be relative paths and must not contain
`..` or backslashes. An empty list is valid and includes no license files.
Matched license files must be valid UTF-8.

The backend writes one `License-File` field for each matched file. It copies each
file to `.dist-info/licenses/` in wheels, editable wheels, and prepared metadata.
The relative directory structure is preserved. The backend also includes matched
license files in sdists at their project-relative paths, even when `include` or
`exclude` settings would skip them.

## Publishing

Alloconda does not ship a publish command. Build your wheels with `alloconda
wheel` / `alloconda wheel-all` (or `uv build` with the build backend), run
`twine check --strict dist/*`, and upload with `twine` or a CI workflow using
PyPI trusted publishing. See [Publishing wheels](publish.md) for
authentication and a GitHub Actions example.

The repository's own `release.yml` workflow publishes only the `alloconda`
package itself; extension authors publish their own wheels.
