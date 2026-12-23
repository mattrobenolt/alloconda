---
name: new-user-experience
description: Run a structured new-user experience (NUX) walkthrough for alloconda from a clean temp directory, following only the public docs, and produce a triage-ready friction report. Use when asked to test alloconda onboarding, run a docs walkthrough as a fresh user, validate a release or main checkout end to end, audit getting-started/CLI/packaging docs, or simulate a new user who has not seen alloconda internals. Triggers on NUX, new user experience, onboarding test, docs walkthrough, fresh-user test, install from scratch, follow the tutorial literally, "would a new user get through this", release validation, docs gap check.
---

# New-user experience walkthrough

You are a competent new user who has never seen alloconda internals. Follow the
allowed public docs literally from a clean temp directory, build a project end
to end with the CLI source under test, and document friction. Do not fix
anything during the walkthrough: fix reports are the deliverable, not code or
doc edits.

The run must be reproducible from this skill, the handoff inputs, and the
allowed docs alone. Use `.pi/skills/new-user-experience/REPORT_TEMPLATE.md` as
the report skeleton (or copy its sections into the handoff-specified path).

## Handoff inputs

The parent supplies these before the walkthrough starts. If a required input is
missing, ask the parent or state the assumption in the report metadata; do not
guess silently.

| Input | What it means |
|-------|---------------|
| Checkout path + commit/ref | Read-only reference for the allowed docs. Record `git -C <checkout> rev-parse HEAD` and any tag/branch. |
| CLI source to test | `released PyPI`, `current checkout`, or `pinned git source`, plus the exact shell invocation prefix (for example `uvx alloconda` or `uvx --from /path/to/alloconda/python/alloconda alloconda`). State whether scaffold calls should use `--alloconda-path` or the default GitHub fetch. |
| Allowed docs list + order | Files the new user may read (for example `README.md`, `python/alloconda/README.md`, `docs/getting-started.md`, `docs/python-cli.md`, `docs/build-backend.md`, `docs/cross-compile.md`, `docs/publish.md`, `docs/project-layout.md`, `docs/zig-api.md`). Default: `README.md` then `docs/SUMMARY.md` order for the guides relevant to the phases. |
| Fresh workdir | An empty directory outside the checkout (created with `mktemp -d` if not supplied). Everything the walkthrough creates lives here. |
| Network constraints | Online/offline, allowed hosts, whether dependency/header downloads may happen, proxy settings, and whether caches may be shared or must be cold/isolated. |
| Publish policy | `skip`, mock/dead local endpoint, or an explicitly authorized test index. Production PyPI uploads are out of scope unless the parent explicitly authorizes them. |
| Time budget | Wall-clock cap and behavior at the cap (stop and report partial results). |
| Report output path | Absolute path for the final report; keep it outside the checkout unless the parent directs otherwise. |
| Toolchain facts | Available Python versions and Zig path/version, or explicit permission to test missing/mismatched tools as error paths. |

### Copy-paste handoff prompt

```text
You are running a new-user experience (NUX) walkthrough for alloconda.
Read `.pi/skills/new-user-experience/SKILL.md` and the allowed docs below.
Act as a competent new user who has not seen alloconda internals: follow the
docs literally, document friction, and do not modify the checkout, docs, or
code.

- Checkout/docs: <absolute path> at <commit/ref>
- CLI under test: <released PyPI | current checkout | pinned git>
  - Exact invocation prefix: <e.g. uvx alloconda | uvx --from /path/to/alloconda/python/alloconda alloconda>
  - Scaffold dependency behavior: <default fetch | pass --alloconda-path <path>>
- Allowed docs (read in order): <comma-separated paths>
- Fresh workdir: <absolute empty dir outside checkout, or "create with mktemp -d">
- Network: <online/offline, allowed hosts, proxy, cache policy>
- Publish: <skip | local mock only | test index name/URL + credentials source>
- Time budget: <minutes>; stop and report partial results if reached
- Report output: <absolute path>
- Toolchain: <Python versions, Zig availability/version, error paths in scope>
- Out of scope / do not touch: checkout sources, tests, Justfile, AGENTS.md,
  .venv/caches, user files such as hello_alloconda/, git commits/pushes
```

## Rules of the walkthrough

- **Stay a new user.** Do not read source, internal tests, `Justfile`,
  workflows, `flake.nix`, `AGENTS.md`, or repository helpers to discover
  undocumented steps. Only read the allowed docs and files generated inside the
  workdir (including generated stubs, wheels, and sdists). If blocked, record
  the blocker first; only as a last resort, unless the handoff forbids it, you
  may inspect the minimum source needed and mark the finding `SOURCE READ`.
- **Use a clean, isolated workdir.** Never cd into the checkout to run commands,
  never use its `.venv`, `uv run` workspace, `.zig-cache`, `zig-out`, `zig-pkg`,
  or `.wheeltest`, and never touch user files such as `hello_alloconda/`.
  Create the project's own `.venv` and caches inside the workdir. Record any
  shared global or toolchain cache; if the handoff asks for cold timing,
  isolate global caches too (for example fresh `UV_CACHE_DIR`,
  `ZIG_GLOBAL_CACHE_DIR`, and the alloconda header cache location named in the
  CLI guide).
- **Follow the allowed docs in order and literally.** Run the documented
  commands with the handoff's CLI invocation. Do not add remembered flags,
  files, or environment tweaks. If a doc is silent or ambiguous, record that
  and choose the least invasive documented action.
- **Never work around a gap silently.** If you must deviate (extra flag, manual
  file edit, different directory, retry, source read), label it `DEVIATION` and
  create a friction item with the exact command and reason. Record the docs gap
  even when the walkaround succeeds.
- **Record evidence as you go.** For every command, capture the exact command
  line, cwd, environment overrides, exit code, wall-clock duration, and key
  stdout/stderr excerpt (full logs in the workdir). A small shell log works:
  `date -u +%FT%TZ` before/after with output teed to `$NUX_ROOT/logs/session.log`.
- **Separate environment from product.** Record OS/arch, tool versions, PATH
  anomalies, proxy/network behavior, and cache state. If a failure is caused by
  a missing/mismatched host tool, put it under environment quirks unless the
  docs promised a clearer error or automatic fallback.
- **Read-only checkout.** Do not edit, create, delete, stage, commit, or push
  anything in the checkout. Capture `git -C <checkout> status --porcelain`
  before and after the run as evidence; ignore pre-existing untracked user
  files. Only the report output path may be written outside the workdir.

## Phases and checkpoints

Throughout, `$CLI` is shorthand for the exact invocation prefix from the
handoff. Use a project directory under `$NUX_ROOT` (for example
`$NUX_ROOT/work/hello_alloconda`). If a command is undocumented or fails, log
it, check the allowed docs for the next documented step, and continue only if a
documented path exists. If blocked for more than 10 minutes or three attempts
without a documented path, mark the phase `blocked`, record a blocker finding,
and skip dependent phases.

### 0. Preflight and baseline

Record metadata and environment first:

- Date/time UTC, OS/arch, shell, checkout path + commit/ref, allowed docs list.
- CLI source variant, invocation prefix, and resolved version
  (`$CLI --version`, if supported); whether `--alloconda-path` is expected.
- `uv --version`, `python3 --version`, installed Pythons
  (`uv python list --only-installed`), `command -v zig && zig version`, and
  the Zig/Python requirements stated in the allowed docs and generated scaffold.
- Workdir path, network policy, publish policy, time budget, report path.
- Baseline `git -C <checkout> status --porcelain` and log paths.

**Checkpoint E1:** metadata and tool versions captured; prerequisites from the
docs compared with reality; baseline checkout status saved; no repo files
modified.

### 1. Scaffold with `new` (and `init` if budget allows)

From the fresh workdir, run the tutorial's primary path literally:

```bash
$CLI new hello_alloconda
```

Then, if budget and network allow, test the alternative path in a separate
sibling directory from the CLI guide: create/enter a directory (for example
with `uv init --bare` as getting-started shows), then run `$CLI init` and
compare the results.

Record command time, whether dependency fetching occurred, and any warning
about pinned revisions or missing network. On a source checkout the docs
describe revision pinning and unpushed-commit warnings; compare observed output
and generated `build-system.requires` against the docs for the selected CLI
source.

**Checkpoint S1:** project directory created with exit 0; expected files exist
(`pyproject.toml`, `build.zig`, `build.zig.zon`, `src/root.zig`,
`python/<project>/__init__.py`); scaffold time recorded; any warning or
deviation logged.

### 2. Inspect generated files

Read only the generated project files in the workdir and compare them with the
docs (getting-started, project layout, CLI guide, packaging):

- Directory tree, `pyproject.toml` (metadata, `[build-system]`,
  `[tool.alloconda]`, `requires-python`), `build.zig.zon` dependency entry and
  minimum Zig version, `build.zig` target/module setup, `src/root.zig` module
  and `hello` definition, and `python/<project>/__init__.py`.
- Check whether generated names match the documented default (`_<project>` for
  the extension module, package under `python/<project>/`) and whether the
  build backend stanza was added or created as documented.
- Note any unexplained file, missing file, or doc/file mismatch.

**Checkpoint I1:** structure and contents match the allowed docs; mismatches
recorded as findings (not fixed).

### 3. Build and import

Follow the build and import commands from getting-started/CLI guide:

```bash
$CLI build
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

If the docs' build command requires a package-dir flag or another documented
recovery, record it as a `DEVIATION` finding before retrying. After a
successful import, inspect the package directory, `zig-out`, and any stub or
marker files the docs say are installed (extension, generated `.pyi`,
`py.typed`).

Measure **time-to-first-import**: wall-clock from starting the first scaffold
command through the first successful import that prints the expected greeting;
also record the scaffold, build, and import/sync breakdown separately.

**Checkpoint B1:** build exits 0 and copies the extension; import prints the
documented result (`alloconda`); documented installed artifacts are present;
time-to-first-import and breakdown recorded.

### 4. Editable develop loop

In a fresh project or the same workdir project, run:

```bash
$CLI develop
uv run python -c "import hello_alloconda; print(hello_alloconda.hello('alloconda'))"
```

Then exercise the edit/rebuild loop documented in getting-started and the Zig
API guide: add one small documented function to `src/root.zig` in the workdir
(or make the docs' suggested edit), rebuild through the documented command
(for example `$CLI develop` or the documented editable rebuild), and import
the new symbol without reinstalling manually. Record the exact edit and
whether the docs clearly explain how to rebuild an editable install.

**Checkpoint D1:** `develop` exits 0; editable import works; an edit to
`src/root.zig` becomes importable through the documented loop; unclear rebuild
guidance is recorded as friction/docs.

### 5. Type stubs and typing

Check the documented stub install:

- Generated stub at the documented paths (`zig-out/lib/<module>.pyi` and the
  package directory); header starts with the alloconda generated marker; the
  package has `py.typed` when a generated stub was installed.
- Read the stub in the workdir and compare exported names/signatures with the
  Zig API docs' stated type mappings and with the module's `hello` function.
- If the handoff supplies a type checker or allows fetching one, run it on a
  tiny workdir consumer that imports the package and calls `hello`; otherwise
  do a manual stub inspection and say so.

**Checkpoint T1:** stub and `py.typed` exist where documented; stub content
matches the module signature; type-check result recorded or marked manual-only;
any gap recorded.

### 6. Tests and lint

The scaffold may not include tests or lint config. Do not invent an ecosystem:
check the allowed docs for a documented testing/linting workflow (for example
the packaging guide's pattern of building a wheel for a target Python,
installing it with `--no-deps`, and running pytest in that environment), run a
plain no-dependency smoke test from the workdir (`uv run python` with an
assertion or import check), and if a test/lint tool is supplied or authorized,
run it against the workdir project. Record whether the docs tell a new user
how to test and lint an extension; missing guidance is a docs finding, not a
reason to edit anything.

**Checkpoint Q1:** smoke test passes; available/authorized test or lint command
result recorded; docs coverage for testing/linting noted.

### 7. Wheel, sdist, and inspection

Build and verify distributions per the CLI, packaging, and publishing guides.
Run the documented single-wheel path first and measure **time-to-wheel** from
starting the first wheel build through a wheel that passes verification. Note
whether headers or caches were cold or warm.

```bash
$CLI wheel
$CLI sdist
$CLI inspect dist/*.whl --verify
```

Inspect the artifacts in the workdir:

- Wheel: contains the extension, generated stub, `py.typed`, `METADATA`,
  `WHEEL`, `RECORD`, and any README/license metadata promised by the docs;
  `inspect --verify` exits 0 and warnings are recorded.
- Sdist: `tar -tzf dist/*.tar.gz` shows the expected root directory,
  `PKG-INFO`, `pyproject.toml`, `build.zig`, `build.zig.zon`, `src/`, package
  tree, README/license; docs' include/exclude claims hold.
- PEP 517 path: if network/build budget allows, run the documented `uv build`
  (wheel and/or sdist) in a clean state and confirm the alloconda backend works
  and its `METADATA`/`PKG-INFO` match the CLI output.
- Clean-install check: create a fresh venv in the workdir (with a documented
  target Python if available), install the wheel, and import/call `hello` from
  outside the project directory so the source tree cannot shadow it. Record the
  interpreter version and wheel tag.

Also run the documented matrix preview if affordable:

```bash
$CLI wheel-all --dry-run --python-version <target-version> --include-musllinux
```

Use the target version named in the handoff or allowed docs; do not run a full
cross matrix unless the budget permits.

**Checkpoint W1:** wheel and sdist build; `inspect --verify` passes; artifact
contents match docs; fresh-venv wheel install imports correctly; PEP 517 path
result recorded; time-to-wheel and cold/warm state recorded.

### 8. Publish command (no real upload by default)

Never upload to production PyPI unless the handoff explicitly authorizes it.
Without authorization, test only preflight and failure behavior using the
already-built distributions in the workdir:

- Confirm `$CLI publish --help` exposes the options the publishing guide
  documents.
- Non-interactive guard: run publish without `--yes` and with stdin closed
  (`</dev/null`), expecting the documented clear error rather than a hang. Do
  not provide credentials.
- Mock/dead endpoint: with a dummy token environment variable and a local dead
  endpoint (for example `--skip-build --repository-url http://127.0.0.1:1/`
  with `--yes`), confirm the command fails cleanly before/without touching an
  external index and does not echo the dummy token. Record whether `twine
  check --strict` was available and ran; if the network policy blocks tool
  bootstrap, note that separately.
- If the handoff authorizes a test index, follow only those instructions and
  still never use production PyPI.

**Checkpoint P1:** help matches docs; no-`--yes` guard behaves as documented;
mock upload fails cleanly with no secret leakage and no real upload; any
skipped check is marked skipped with reason.

### 9. Generate CI

Run the documented generator in the workdir and inspect its output:

```bash
$CLI generate-ci
```

Compare `.github/workflows/publish.yml` (or the documented default path) with
the publishing guide: workflow triggers, pinned actions, `alloconda wheel-all`
and `alloconda sdist` steps, `twine check --strict`, artifact upload, and the
trusted-publishing job/environment/permissions. Re-run without `--force` to
confirm the documented no-overwrite guard, then test `--force` (or
`--no-publish`) only in the disposable workdir if useful.

**Checkpoint C1:** workflow generated at the documented path; structural claims
in the docs match; overwrite guard works; mismatches recorded.

### 10. Error paths

Run these in separate fresh directories or copies so they do not contaminate
the success path. Use subshells/`env` and temp directories only; never modify
system tools, the checkout, or persistent shell state. Mark any path not
runnable as `not run` with the reason. Expected behavior comes from the allowed
docs at the pinned commit and the handoff's CLI source.

| Path | Safe method | Expected / check |
|------|-------------|------------------|
| Missing Zig | Create a temp bin dir with symlinks to needed tools (`uv`, Python, shell, git) but not `zig`; verify `command -v zig` fails; run scaffold/build or wheel in a fresh workdir under that reduced `PATH` | Docs' documented fallback or actionable error (for example a `ziglang` fallback if the docs promise one); record whether fallback succeeded, and retest with downloads blocked if pure missing-tool behavior is needed |
| Python version mismatch | Use an installed Python below the docs' CLI/backend minimum if available; try the CLI or `uv sync`/`uv build` under it in a fresh workdir; do not install or remove interpreters | Clear error naming the required Python range; docs should explain CLI/backend vs wheel target Python. Record exact message and whether docs warned |
| Stale PyPI CLI | Only when the handoff includes a released PyPI CLI: run the documented commands/flags and `--help`; compare features and messages with the docs' claims for the pinned commit | Which documented features are missing or different, resolved CLI version, and whether the docs signpost release/main differences. Do not assume staleness without observed evidence |
| Unpushed source | Only for a source checkout CLI: `git clone --local --no-hardlinks <checkout> <tmp>/alloconda-unpushed`, create a fresh commit in that temp clone, then run `uvx --from <tmp>/alloconda-unpushed/python/alloconda alloconda new <dir>` in a fresh workdir (never pass `--alloconda-path`) | Docs' warning that the revision is not published and a plain (installable) requirement rather than an unpushed git pin; clean up the temp clone |
| Network failure | In fresh dirs: (a) request cross-target headers with `--no-fetch` and an empty header cache (using the documented cache override) so missing headers fail deterministically; (b) try a scaffold fetch with the handoff's network-blocking mechanism (proxy/dead endpoint/offline mode), not if unavailable; (c) publish to a dead local endpoint as in phase 8 | Clear actionable error mentioning the missing download/cache or network problem, no partial/cryptic failure or hang; secrets never printed; if network cannot be reliably blocked, mark inconclusive/not run |

Also check the documented refusal behavior for `new` into a non-empty
directory without `--force` if budget allows.

**Checkpoint X1:** every error path is `pass`, `fail`, `not run`, or
`inconclusive` with exact command/output; environment-induced failures are
classified separately from product/doc findings.

### 11. Cleanup and verification

- Remove temp clones, dummy endpoints, and any disposable workdirs except the
  logs/report the parent asked to keep; never delete or edit checkout files.
- Confirm the checkout status matches the phase 0 baseline (ignoring
  pre-existing untracked user files such as `hello_alloconda/`).
- Confirm no upload occurred, no lingering processes, and no persistent shell
  state changes.
- Write the report to the handoff output path using the template sections.

**Checkpoint L1:** checkout unchanged from baseline; report complete at the
output path; cleanup done (or kept paths listed); no real upload occurred.

## Report contents

Use `.pi/skills/new-user-experience/REPORT_TEMPLATE.md`, or include all of
these sections if the template is unavailable:

1. **Metadata:** all phase 0 inputs, tool versions, resolved CLI version, docs
   commit, network/publish policy, whether source was read, whether any upload
   occurred.
2. **Metrics:** time-to-first-import with breakdown and route, time-to-wheel
   with command and cold/warm state, total elapsed, retries, cache/network
   state.
3. **Steps table:** every command/phase with expected (doc + section), observed
   exit code and key output, result (`pass`/`fail`/`blocked`/`skipped`/
   `deviation`), and elapsed seconds.
4. **Friction items:** one entry per finding with severity (`blocker`,
   `friction`, `docs`, `polish`), area, root-cause classification
   (`product`/`docs`/`environment`), doc claim, observed evidence/repro, impact,
   workaround (mark `DEVIATION`), and suggested fix. Include exact log/repro
   commands; say whether each is deterministic. Use severity:
   - `blocker`: cannot complete a phase using only allowed docs and documented
     prerequisites.
   - `friction`: completes but costs extra attempts, time, or guesswork.
   - `docs`: documentation is wrong, missing, outdated, or inconsistent while
     product behavior is reasonable.
   - `polish`: minor cosmetic or wording issue.
5. **Environment quirks:** host/toolchain/network issues that are not alloconda
   findings, with why.
6. **What worked:** accurate docs, smooth commands, first-try successes.
7. **Top priorities:** up to five highest-leverage fixes, each tied to finding
   IDs, separating docs fixes from code fixes.
8. **Skipped/not run:** every unrun path and reason (budget, missing interpreter,
   network policy, etc.).
9. **Rerun delta:** fill after parent verification if available (baseline vs
   rerun metrics and per-finding status).

## For the parent: triage and verify

### Triage docs fixes vs code issues

- **Docs fix first** when the observed behavior is reasonable and the docs are
  wrong or incomplete: command/flags differ from working behavior, prerequisites
  or Python/Zig version boundaries are missing, generated files are described
  inaccurately, release/main differences are not signposted, or a clear error
  is undocumented. Update the allowed docs (and generated templates if the
  doc describes scaffold output) so the next new user sees the working path.
- **Code issue** when the product misbehaves or fails its contract: crash or
  traceback, missing/broken documented flag or command, unhelpful error for a
  likely user mistake, incorrect stub/`py.typed`/wheel metadata/sdist contents,
  secret leakage, hang in non-interactive mode, or a systematic performance
  problem on the cold path. Attach the worker's repro and the doc claim it
  violates; decide whether the fix is CLI/backend/Zig code or a docs correction
  if the documented behavior was never intended.
- **Environment** when the host/toolchain/network caused it; fix docs only if
  the prerequisite or clearer diagnostic is missing. Do not "fix" code for a
  misconfigured host.
- Treat `blocker` findings as first priority, then high-friction docs/code
  issues, then polish. Prefer fixing the root cause over adding a workaround to
  the report; if a workaround is documented, explicitly accept it as a
  temporary path.

### Rerun to verify improvements

1. Use the same handoff inputs and exact phase commands, changing only the
   layer under test (for example a new CLI ref or updated docs commit). Use a
   fresh workdir and equivalent network/cache assumptions.
2. Re-run each fixed finding's minimal repro first, then the full walkthrough
   in the same order; compare time-to-first-import, time-to-wheel, step
   results, and new friction against the baseline report.
3. Mark each finding `fixed`, `still present`, or `changed` with before/after
   evidence. Close only when the repro no longer reproduces and the docs and
   behavior agree; record any new regression or environment difference that
   makes the delta non-comparable.
