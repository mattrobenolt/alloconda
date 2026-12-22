# Publishing wheels

Alloconda builds wheels and distributions; it does not ship a publish command.
Publishing is a separate step: build the files you want to release into
`dist/`, verify them, then upload them to PyPI with `twine` or a CI workflow.

There are two different publishing stories in this repository:

- **The `alloconda` package itself** is the pure-Python CLI and build backend
  maintained under `python/alloconda/`. The repository's `release.yml` workflow
  publishes it to PyPI from version tags. See
  [Releasing the alloconda package](#releasing-the-alloconda-package).
- **Extensions built with alloconda** are your own PyPI projects. The
  `alloconda` release workflow does not publish them. Build their wheels with
  `alloconda wheel` or `alloconda wheel-all`, then upload with `twine` or your
  own GitHub Actions workflow, as shown below.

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
Python rather than building under Python 3.11–3.13. See [Python versions for
building and testing](build-backend.md#python-versions-for-building-and-testing)
for a GitHub Actions test matrix example.

Verify distribution metadata and README rendering before uploading:

```bash
uvx twine check --strict dist/*
```

`--strict` treats warnings as errors. Validate and test the exact files in
`dist/` that you are about to upload: PyPI does not allow replacing a file for a
version once it has been uploaded.

## Authentication

PyPI supports two upload authentication methods. `twine` works with API tokens;
`pypa/gh-action-pypi-publish` on GitHub Actions supports both API tokens and
trusted publishing. Prefer trusted publishing for CI and use project-scoped API
tokens for local or manual uploads.

### API tokens

Create an API token in your
[PyPI account settings](https://pypi.org/manage/account/token/). Use a
project-scoped token when the project already exists; an account-scoped token
is needed for the very first upload of a new project name. Then pass `__token__`
as the username and the token as the password.

Using environment variables:

```bash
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
git tag v0.0.1a9
git push origin v0.0.1a9
```

The release workflow only publishes the `alloconda` package. Extension authors
should use `twine` or their own CI workflow, as described above.

[release-workflow]: https://github.com/mattrobenolt/alloconda/blob/main/.github/workflows/release.yml
