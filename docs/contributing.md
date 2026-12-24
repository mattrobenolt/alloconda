# Contributing

This section covers alloconda development and repository maintenance. The repo
is intentionally opinionated: we use Nix, direnv, and the Justfile.

Repo: <https://github.com/mattrobenolt/alloconda>

## Tooling

Recommended setup:

- Nix (flake-enabled).
- direnv.

`direnv` loads the Nix dev shell automatically. From the repo root:

```bash
direnv allow
```

If you prefer to avoid direnv:

```bash
nix develop
```

The dev shell provides Zig 0.17, Python 3.15, uv, mdBook, docgen, wrangler, and
other tools used in this repo.

## Workspace setup

Install dependencies for all workspace members:

```bash
just sync
```

This runs `uv sync --all-packages --all-groups --all-extras` under the hood.

## Running tests and lint

Run the example module tests:

```bash
just allotest
just zigzon
cd python/fastproto && just build test
```

Run everything CI checks:

```bash
just ci
```

Lint the repo:

```bash
just lint
```

Type-check the CLI:

```bash
uv run --all-packages --all-groups --all-extras ty check
```

## Example modules

The repo includes example extension modules:

- `python/allotest`: the canonical API test suite.
- `python/zigzon`: a ZON codec example with tests and type stubs.
- `python/fastproto`: a protobuf wire format example with tests and benchmarks.

## Docs site

Docs are built with mdBook. The output directory is configured as `book/`.
Page navigation lives in `docs/SUMMARY.md`; add new chapters there so mdBook
includes them.

Zig API docs are generated with
[baskingspot docgen](https://github.com/baskingspot/docgen) as JSON
(`build/docgen/api.json`). `scripts/render_docgen_md.py` renders that JSON into
the mdBook chapter `docs/zig-docs/index.md`, which is served at `/zig-docs/` as
part of the built book. `just docs` generates the JSON, renders the chapter,
and builds the book. Generated API reference files are ignored by git.

```bash
just docs
```

For local previews:

```bash
just docs-serve
```

Docs are deployed via GitHub Actions using Nix. The workflow runs
`nix develop --command just docs` and deploys with Wrangler. Configure the
Cloudflare Pages project for External CI and set these GitHub secrets:

- `CLOUDFLARE_API_TOKEN`
- `CLOUDFLARE_ACCOUNT_ID`

## Issues and pull requests

Use the issue templates for bug reports and feature requests. Keep pull requests
focused, describe the checks you ran, and list user-visible changes under
`Unreleased` in
[CHANGELOG.md](https://github.com/mattrobenolt/alloconda/blob/main/CHANGELOG.md).

New or changed CLI flags should be documented in `docs/python-cli.md` and
`python/alloconda/README.md`; new Zig APIs belong in the relevant guide under
`docs/`.

## Roadmap

The roadmap is in [Roadmap](roadmap.md). Current capabilities, the PyO3/maturin
comparison, and post-0.1.2 gaps—each linked to its tracked GitHub issue—are in
[Why alloconda](why-alloconda.md). Day-to-day work and issue triage happen in
[GitHub Issues](https://github.com/mattrobenolt/alloconda/issues).
