# Publishing wheels

Alloconda can build, verify, and upload distributions in one step with
`alloconda publish`, or you can build and upload the pieces manually with
`alloconda wheel-all`/`alloconda sdist`, `twine`, and a CI workflow.

There are two different publishing stories in this repository:

- **The `alloconda` package itself** is the pure-Python CLI and build backend
  maintained under `python/alloconda/`. The repository's `release.yml` workflow
  publishes it to PyPI from version tags. See
  [Releasing the alloconda package](#releasing-the-alloconda-package).
- **Extensions built with alloconda** are your own PyPI projects. The
  `alloconda` release workflow does not publish them. Build and publish their
  wheels with `alloconda publish`, or run `alloconda wheel-all` and
  `alloconda sdist` and upload with `twine` or your own GitHub Actions workflow,
  as shown below.

## Publish with the CLI

`alloconda publish` builds wheels with the same matrix as `alloconda wheel-all`,
builds an sdist with `alloconda sdist`, verifies every distribution with
`twine check --strict`, and uploads the files. It respects `[tool.alloconda]`
configuration such as `python-version`, `targets`, `abi3`, `out-dir`, and
`publish-sdist` in `pyproject.toml`.

```bash
uvx --python 3.15 alloconda publish \
  --python-version 3.15 --include-musllinux \
  --token "$PYPI_TOKEN" --yes
```

What it does:

1. Finds the uploader and checker up front so missing tools fail before a build:
   verification uses `twine check --strict` when `twine` is installed, then
   `uvx twine check --strict` (or `uv tool run twine`) when `uv` is available;
   upload uses `uv publish` when `uv` is available, otherwise `twine upload`.
   When both are installed, `twine upload` is selected if a custom named
   `--repository` is passed or if `TWINE_*` credentials are set and
   `UV_PUBLISH_*` credentials are not. If neither uploader is installed, the
   command stops with an installation hint.
2. Builds wheels via `alloconda wheel-all` unless `--skip-build` is passed.
   Builds an sdist with `alloconda sdist` as well unless `--no-sdist` or
   `publish-sdist = false` is set.
3. Checks `*.whl` and `*.tar.gz` files in the distribution directory unless
   `--skip-check` is passed. `twine check --strict` requires long-description
   metadata from `[project] readme` (typically `readme = "README.md"` and a
   README file in the project root). Current scaffolds write a minimal
   `README.md` when missing and set `readme = "README.md"` in a generated
   `pyproject.toml`; current `init`/`new` also add `readme = "README.md"` to
   an existing `pyproject.toml` when absent (preserving existing
   `readme`/dynamic metadata and `requires-python`). Older scaffolds or
   projects not run through current `init` may still lack it (for example one
   from `uv init --bare`), in which case add it before publishing without
   duplicating an existing key. Otherwise the
   check reports missing `long_description` /
   `long_description_content_type` warnings and `alloconda publish` exits
   before upload.
4. Confirms the upload unless `--yes` is passed. In non-interactive mode
   (CI, scripts, agents), `--yes` is required; without it the command exits
   with a clear error instead of prompting indefinitely.
5. Uploads the files with credentials passed through environment variables, so
   secrets are never printed or placed in the upload command line. Verbose
   output redacts credentials.

Options:

- `--repository`: package index name, for example `pypi` or `testpypi`. With
  `twine upload` this is passed as `--repository`; with `uv publish`, `testpypi`
  maps to `https://test.pypi.org/legacy/`, `pypi` uses the default endpoint, and
  other names are passed as `--index` (or prefer `twine` when it is installed).
- `--repository-url`: explicit upload endpoint URL (overrides `--repository`).
- `--token`: API token. Passed as `UV_PUBLISH_TOKEN` for `uv publish`, or as
  `TWINE_USERNAME=__token__` with `TWINE_PASSWORD` for `twine upload`. Prefer
  the environment variables in shared shells and CI.
- `--username` / `--password`: upload credentials. Can be combined with
  `--repository` or `--repository-url`; do not combine `--token` with
  `--username`/`--password`.
- `--skip-build`: upload distributions already present in the output directory
  without rebuilding. The directory can be set with `--out-dir` (alias
  `--dist-dir`) or `[tool.alloconda] out-dir`.
- `--skip-check`: skip `twine check --strict` before upload.
- `--yes`: skip the confirmation prompt (required for non-interactive use).
- `--project-dir`: project root containing `pyproject.toml`.
- `--out-dir` / `--dist-dir`: directory containing built distributions
  (default: `dist/` in the project root, or `[tool.alloconda] out-dir`).
- `--sdist/--no-sdist`: build and upload an sdist in addition to wheels;
  defaults to `true` or `[tool.alloconda] publish-sdist` (`sdist` is also
  accepted as a config key).
- Wheel build options forwarded to `wheel-all`: `--python-version` (repeatable),
  `--all`, `--target` (repeatable), `--include-musllinux`, `--abi3`, and
  `--abi3-version` (alias `--abi-version`).

Examples:

```bash
# Local upload using standard environment variables (never pass secrets as args)
export UV_PUBLISH_TOKEN=pypi-...
uvx alloconda publish --python-version 3.15 --include-musllinux --yes

# Upload existing files to TestPyPI with twine
export TWINE_USERNAME=__token__
export TWINE_PASSWORD=pypi-...
uvx alloconda publish --skip-build --repository testpypi --yes

# Explicit endpoint with checks skipped
uvx alloconda publish --skip-build --skip-check \
  --repository-url https://test.pypi.org/legacy/ --yes

# Build wheels only (no sdist)
uvx alloconda publish --no-sdist --python-version 3.15 --yes
```

`--token`, `--username`, and `--password` are for local or scripted use. They
are passed to the uploader through environment variables (`UV_PUBLISH_*` or
`TWINE_*`), not command arguments, and are never echoed by alloconda. Standard
environment variables such as `UV_PUBLISH_TOKEN`, `TWINE_PASSWORD`, and
`TWINE_USERNAME` are inherited by the uploader and also never printed.

### Trusted publishing vs. local tokens

PyPI [trusted publishing](https://docs.pypi.org/trusted-publishers/) is an
OIDC exchange that only works in supported CI providers such as GitHub Actions.
It is the best option for releases because there is no long-lived token to
store or rotate. Use API tokens (or `~/.pypirc`) for local manual uploads or
scripts where OIDC is unavailable. If `alloconda publish` runs in GitHub Actions
with `uv` installed and no token configured, `uv publish` can use the workflow's
`id-token: write` permission; the recommended release setup is still a
dedicated publish job using `pypa/gh-action-pypi-publish`, as shown below and
generated by `alloconda generate-ci`.

## Generate a CI workflow

`alloconda generate-ci` writes a GitHub Actions workflow that builds wheels and
an sdist on version tags, verifies them with `twine check --strict`, uploads
them as an artifact, and publishes from a separate trusted-publishing job.

```bash
uvx --python 3.15 alloconda generate-ci
```

This creates `.github/workflows/publish.yml` with pinned actions
(`astral-sh/setup-uv`, `baskingspot/gh-actions/actions/setup-zig`,
`actions/checkout`, `actions/upload-artifact`/`download-artifact`, and
`pypa/gh-action-pypi-publish`). The generated build steps use
`alloconda wheel-all` and `alloconda sdist`, respect `[tool.alloconda]`
`python-version`, `abi3`, `targets`, and relative `out-dir` settings, and check
the same distribution directory that is uploaded. The publish job uses the
`pypi` environment and `id-token: write` permission for trusted publishing.

Options:

- `--name`: workflow name, also used to derive the default filename (default:
  `Publish`, producing `publish.yml`). A value ending in `.yml`/`.yaml` is used
  as the filename directly.
- `--out`: output path, or an existing directory where the default filename is
  placed (default: `.github/workflows/<name>.yml` in the project root).
- `--project-dir`: project root containing `pyproject.toml` (inferred by walking
  up from the current directory if omitted).
- `--publish/--no-publish`: include or omit the trusted-publishing job (default:
  include).
- `--force`: overwrite an existing workflow file. Without `--force`, an existing
  file is left untouched and the command exits with an error.

The generated workflow is a starting point: it builds and publishes
distributions from version tags, but it does not run your test suite. The Python
and platform matrix is controlled by the CLI command and `[tool.alloconda]`
settings described below. Because `generate-ci` refuses to overwrite without
`--force`, you can either keep configuration in `pyproject.toml` and regenerate,
or edit the workflow once after generation. Regenerating with `--force`
discards manual edits.

### Pinning the generated workflow

The generated build steps intentionally use `uvx --python 3.15 alloconda ...`
and `uvx twine check ...` without version pins, so they require a released
`alloconda` version that includes `wheel-all` and `sdist`. Alloconda is pre-1.0
with `0.1.x` covered by the [API stability policy](stability.md); for
reproducible CI and releases, edit the generated workflow to pin the CLI
version, for example:

```yaml
      - name: Build wheels
        run: uvx --python 3.15 alloconda==0.1.2 wheel-all --python-version 3.15 --include-musllinux

      - name: Build sdist
        run: uvx --python 3.15 alloconda==0.1.2 sdist
```

Use `uvx --from alloconda==0.1.2 alloconda ...` if you need a more complex
requirement. Pin `twine` in the check step as well if you use a versioned check,
and pin `[build-system] requires` in `pyproject.toml` to the same backend
version, for example `requires = ["alloconda==0.1.2"]`. Keeping the CLI and
backend versions aligned avoids differences between CI wheel builds and builds
from `uv build` or `pip`. See [Pinning the CLI and build
backend](build-backend.md#pinning-the-cli-and-build-backend).

If you configure a custom target list in `[tool.alloconda]`, the generated
command still includes `--include-musllinux`; the flag is ignored when explicit
`targets` are configured, so list every platform you want (including musllinux)
in `targets`. `generate-ci` also keeps relative `out-dir` paths in the
check/artifact steps; if `[tool.alloconda] out-dir` is absolute, the generated
command passes `--out-dir dist` explicitly so the artifact path remains
portable.

### Customizing the generated Python and target matrix

By default the generated workflow runs:

```bash
uvx --python 3.15 alloconda wheel-all --python-version 3.15 --include-musllinux
```

which builds Python 3.15 wheels for the default targets (macOS arm64/x86_64 and
manylinux 2_28 x86_64/aarch64) plus musllinux 1_2 x86_64/aarch64. To build and
test across Python 3.11–3.15, configure the matrix in `pyproject.toml` before
running `alloconda generate-ci`:

```toml
[tool.alloconda]
python-version = ["3.11", "3.12", "3.13", "3.14", "3.15"]
```

With `python-version` set, `generate-ci` omits the hard-coded single-version
flag and emits `uvx --python 3.15 alloconda wheel-all --include-musllinux`, so
`wheel-all` reads the list and builds one wheel per version and target. You can
also edit the generated `run:` line directly to pass one or more
`--python-version` flags, for example:

```yaml
      - name: Build wheels
        run: uvx --python 3.15 alloconda==0.1.2 wheel-all --python-version 3.11 --python-version 3.12 --python-version 3.13 --python-version 3.14 --python-version 3.15 --include-musllinux
```

When `[tool.alloconda] targets` is set, `wheel-all` uses that list instead of
the default targets. This works for both cross target selection and musllinux
inclusion, and `generate-ci` does not need a `--target` flag:

```toml
[tool.alloconda]
targets = [
  "manylinux_2_28_x86_64",
  "manylinux_2_28_aarch64",
  "musllinux_1_2_x86_64",
  "musllinux_1_2_aarch64",
  "macosx_14_0_arm64",
  "macosx_11_0_x86_64",
]
```

For ABI3, enable `abi3` in `pyproject.toml` (as a boolean or minimum version
string) before generating the workflow, or pass `--abi3 --abi3-version 3.11`
in the workflow:

```toml
[tool.alloconda]
abi3 = true
abi3-version = "3.11"
```

`generate-ci` then omits the default `--python-version 3.15` flag, and
`wheel-all` emits one `cp3XX-abi3-<platform>` wheel per target (for example
`cp311-abi3-<platform>` with minimum 3.11) instead of one per Python version.
Use `--dry-run` locally to preview any custom matrix before pushing a tag:

```bash
uvx alloconda==0.1.2 wheel-all \
  --python-version 3.11 --python-version 3.15 \
  --include-musllinux --dry-run
```

#### Testing installed wheels in the generated workflow

The default generated workflow checks and publishes wheels but does not test
installed wheels. To test each target Python, first make the build job produce
wheels for all target versions (for example the `python-version` list above),
then add a job that downloads the `dist` artifact, installs the matching wheel
for its matrix Python, and runs pytest. The following job can be added next to
the generated `build` and `publish` jobs:

```yaml
  test:
    name: Test wheel (Python ${{ matrix.python-version }})
    needs: build
    runs-on: ubuntu-latest
    permissions:
      contents: read
    strategy:
      fail-fast: false
      matrix:
        python-version: ['3.11', '3.12', '3.13', '3.14', '3.15']
    steps:
      - uses: actions/checkout@v7.0.1
        with:
          persist-credentials: false
      - uses: astral-sh/setup-uv@v10.4.2
      - uses: actions/download-artifact@v8.0.2
        with:
          name: dist
          path: dist/
      - name: Install and test wheel
        env:
          PYTHON_VERSION: ${{ matrix.python-version }}
        run: |
          uv python install "$PYTHON_VERSION"
          uv venv --python "$PYTHON_VERSION" .venv-test
          tag="cp${PYTHON_VERSION//./}"
          uv pip install --python .venv-test/bin/python --no-deps \
            "dist/*-${tag}-${tag}-manylinux_2_28_x86_64.whl"
          uv pip install --python .venv-test/bin/python pytest
          .venv-test/bin/python -m pytest
```

This example tests the manylinux x86_64 wheel on an Ubuntu runner; adjust the
wheel pattern and runner for other targets, and gate publishing with
`needs: [build, test]` if tests must pass before upload. For ABI3 builds, one
wheel covers all target Pythons, for example
`dist/*-cp311-abi3-manylinux_2_28_x86_64.whl` with `abi3-version = "3.11"`.
Cross-built targets (aarch64, musllinux, and macOS wheels built on
`ubuntu-latest`) need a matching runner or container to execute, or can be
validated structurally with `uvx alloconda==0.1.2 inspect dist/*.whl --verify`.

After generating with the default publish job, configure the PyPI trusted
publisher with the workflow filename (for example `publish.yml`) and
environment name `pypi`, or remove the `publish` job and upload with `alloconda
publish`/tokens instead. With `--no-publish`, the workflow only builds and
checks distributions, so no trusted-publisher configuration is needed.

## Build and verify wheels

Build a single wheel for the current host:

```bash
uvx alloconda wheel
```

Or use standard PEP 517 tooling from the project root (or
`uv build --package your-project` in a workspace):

```bash
uv build
```

To build a source distribution with the alloconda CLI:

```bash
uvx alloconda sdist
```

`alloconda sdist` writes `<name>-<version>.tar.gz` to `dist/` by default (use
`--out-dir` or `[tool.alloconda] out-dir` to change it). The archive contains a
`PKG-INFO` file generated from the same Core Metadata as wheel `METADATA`,
including PEP 621 and PEP 639 fields, so it is ready for `twine check --strict`.
`uv build --sdist` builds the same archive through the PEP 517 backend.
`uv build` and `alloconda wheel` build one wheel at a time, so
`[tool.alloconda] python-version` must be a string or a one-element list. A
list with multiple versions raises an error pointing to `--python-version` or
`alloconda wheel-all`.

To build a cross-compiled matrix for macOS, manylinux, and musllinux from one
machine:

```bash
uvx --python 3.15 alloconda wheel-all --python-version 3.15 --include-musllinux
```

Wheels are written to `dist/` by default. You can set default Python versions
and targets under `[tool.alloconda]` in `pyproject.toml`; see
[Cross-compiling wheels](cross-compile.md) and [Packaging](build-backend.md).

The `alloconda` CLI and build backend require Python 3.14+ (3.15 is
recommended), while extension wheels target Python 3.11–3.15. Build wheels with
Python 3.15 and Zig, then install and test each built wheel under its target
Python rather than building under Python 3.11–3.13. `[project] requires-python`
controls which Python versions can install your project and its wheels;
generated scaffolds set it to `>=3.11` (adjust it if your project supports
other versions, or if an older scaffold wrote the active Python, for example
`>=3.15`). See [Python versions for
building and testing](build-backend.md#python-versions-for-building-and-testing)
for a GitHub Actions test matrix example.

Verify distribution metadata and README rendering before uploading:

```bash
uvx twine check --strict dist/*
```

`--strict` treats warnings as errors, including warnings for a missing long
description. The built `METADATA` and `PKG-INFO` therefore need a README: set
`readme = "README.md"` under `[project]` and keep the file in the project root
(current scaffolds write the file and set `readme` when creating
`pyproject.toml`; current `init`/`new` also add `readme = "README.md"` to an
existing `pyproject.toml` when absent, preserving existing `readme`/dynamic
metadata and `requires-python`). Older scaffolds or projects not run through
current `init` may need both added manually; do not add a duplicate key if
`readme` already exists. Without it, the check fails with
`long_description`/`long_description_content_type` warnings. Validate and test
the exact files in `dist/` that you are about to upload: PyPI does not allow
replacing a file for a version once it has been uploaded.

## Authentication

PyPI supports two upload authentication methods. `alloconda publish` can use
`uv publish` (which supports API tokens and trusted publishing) or `twine upload`
(API tokens and `~/.pypirc`); `pypa/gh-action-pypi-publish` on GitHub Actions
supports both API tokens and trusted publishing. Prefer trusted publishing for
CI and use project-scoped API tokens for local or manual uploads.

### API tokens

Create an API token in your
[PyPI account settings](https://pypi.org/manage/account/token/). Use a
project-scoped token when the project already exists; an account-scoped token
is needed for the very first upload of a new project name. Then pass `__token__`
as the username and the token as the password.

Using environment variables:

```bash
# uv publish (also used by alloconda publish when uv is available)
export UV_PUBLISH_TOKEN=pypi-...
uv publish dist/*

# twine upload (also used by alloconda publish when twine is selected)
export TWINE_USERNAME=__token__
export TWINE_PASSWORD=pypi-...
uvx twine upload dist/*
```

Or configure `~/.pypirc` (keep the file private and never commit it):

```ini
[distutils]
index-servers =
    pypi
    testpypi

[pypi]
username = __token__
password = pypi-...

[testpypi]
repository = https://test.pypi.org/legacy/
username = __token__
password = pypi-...
```

With a configured TestPyPI index, try an upload there before publishing to
PyPI:

```bash
uvx twine upload --repository testpypi dist/*
```

In CI, store the token as a GitHub secret and expose it only to the publishing
job, for example as `TWINE_PASSWORD`. Do not pass long-lived tokens to
untrusted pull requests or build scripts. Trusted publishing avoids storing a
token at all.

### Trusted publishing

[PyPI trusted publishing](https://docs.pypi.org/trusted-publishers/) uses the
GitHub Actions OIDC identity instead of a password. PyPI mints a short-lived
upload token for the workflow run, so there is no API token to store or rotate.

1. On PyPI, open the project's publishing settings (or add a pending publisher
   before the first release for a new project) and choose GitHub as the
   provider. Enter the repository owner, repository name, workflow filename
   (for example `publish.yml`), and the environment name if your workflow uses
   one. The values must match the workflow exactly.
2. In the workflow, give only the publishing job `id-token: write` permission,
   optionally attach the matching GitHub environment, and use
   `pypa/gh-action-pypi-publish` without a `password`.

The action authenticates via OIDC and, for PyPI and TestPyPI, generates and
uploads PEP 740 publish attestations by default. Set `attestations: false` if
you do not want attestations. TestPyPI needs its own trusted publisher
configuration and `repository-url: https://test.pypi.org/legacy/`.

## Publish from GitHub Actions

The example below publishes an extension's wheels on version tags. It builds in
one job with only `contents: read`, then publishes from a separate job with only
`id-token: write`. Keeping the build and publish jobs separate means build
scripts never receive the OIDC token.

```yaml
name: Publish

on:
  push:
    tags: ['v*']

permissions: {}

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7.0.1
        with:
          persist-credentials: false
      - uses: astral-sh/setup-uv@v10.4.2
      - uses: baskingspot/gh-actions/actions/setup-zig@v0.15.1
        with:
          version: 0.17.1
      - name: Build wheels
        run: uvx --python 3.15 alloconda wheel-all --python-version 3.15 --include-musllinux
      - name: Check distributions
        run: uvx twine check --strict dist/*
      - uses: actions/upload-artifact@v7.0.2
        with:
          name: dist
          path: dist/
          if-no-files-found: error

  publish:
    needs: build
    runs-on: ubuntu-latest
    environment:
      name: pypi
      url: https://pypi.org/p/your-project
    permissions:
      id-token: write
    steps:
      - uses: actions/download-artifact@v8.0.2
        with:
          name: dist
          path: dist/
      - uses: pypa/gh-action-pypi-publish@v1.14.3
        with:
          packages-dir: dist/
```

Notes:

- Version tags are shown above for readability. Pin actions to full commit SHAs
  in production; this repository's workflows are pinned that way.
- `baskingspot/gh-actions/actions/setup-zig` downloads Zig from
  `zig.baskingspot.dev` and verifies the Zig Software Foundation's minisign
  signature before unpacking it.
- Configure the PyPI trusted publisher with workflow filename `publish.yml` and
  environment name `pypi` to match the workflow. To use an API token instead,
  pass `password: ${{ secrets.PYPI_API_TOKEN }}` to the publish action and skip
  the PyPI trusted-publisher configuration.
- `wheel-all` defaults to macOS, manylinux, and (with `--include-musllinux`)
  musllinux targets. Adjust `--python-version` and `--target` for your project,
  or set them in `[tool.alloconda]`.
- The example assumes the tag matches the version in `pyproject.toml`. Adding
  a version check like the one in this repository's release workflow fails
  closed on mismatched tags.

## Releasing the alloconda package

The `alloconda` package is the pure-Python CLI and build backend. Its releases
are automated by [`.github/workflows/release.yml`][release-workflow], which
runs when a `v*` tag is pushed:

1. The build job checks out the tag with `persist-credentials: false` and fails
   closed if the tag is not exactly `v` plus the `project.version` in
   `python/alloconda/pyproject.toml`.
2. It runs `uv build --package alloconda --clear`, then
   `uvx twine check --strict dist/*`, and uploads the distributions as a
   workflow artifact.
3. The publish job downloads the artifact and publishes to PyPI with
   `pypa/gh-action-pypi-publish` using trusted publishing. Only this job has
   `id-token: write`, and it runs in the `pypi` GitHub environment.

One-time setup on PyPI: add a trusted publisher for the `alloconda` project
with owner `mattrobenolt`, repository `alloconda`, workflow filename
`release.yml`, and environment name `pypi`. Create a matching `pypi`
environment in the GitHub repository settings (add protection rules if
desired).

To run the build and verification locally without publishing:

```bash
just sync
just release-check
```

To cut a release, update the version in `python/alloconda/pyproject.toml`,
refresh `uv.lock` with `uv lock`, commit the change, then push a matching tag:

```bash
git tag v0.1.2
git push origin v0.1.2
```

The release workflow only publishes the `alloconda` package. Extension authors
should use `twine` or their own CI workflow, as described above.

[release-workflow]: https://github.com/mattrobenolt/alloconda/blob/main/.github/workflows/release.yml
