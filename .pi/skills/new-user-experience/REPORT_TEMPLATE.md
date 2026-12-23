# alloconda NUX report

## Metadata

| Field | Value |
|-------|-------|
| Run date (UTC) | |
| Worker / session | |
| OS / arch | |
| Shell | |
| Checkout | `<path> @ <commit/ref>` |
| Docs allowed | |
| CLI source | `released PyPI` / `current checkout` / `pinned git` |
| CLI invocation | |
| Resolved CLI version | |
| Docs commit/ref | |
| Workdir | |
| Network constraints | |
| Publish policy | |
| Time budget / elapsed | |
| Source read during walkthrough? | `no` / `yes (see NUX-XX)` |
| Real uploads performed? | `no` (expected) |

### Tool versions

| Tool | Version / path |
|------|----------------|
| uv | |
| Python (CLI/build) | |
| Python (target/test) | |
| Zig | `missing` or version + path |
| Other | |

## Metrics

| Metric | Value | Breakdown / notes |
|--------|-------|-------------------|
| Time to first import | `N s` | scaffold `N s` + build `N s` + import/sync `N s`; route: `new` / `init` + `build` / `develop` |
| Time to wheel | `N s` | wheel `N s` + inspect/verify `N s`; cold/warm cache noted below |
| Total walkthrough elapsed | `N s` | |
| Retries / extra attempts | | |
| Cache / network state | | e.g. shared uv cache, fresh Zig cache, headers fetched on demand |

Metric definitions:

- **Time to first import:** wall-clock from starting the first scaffold command
  through the first successful `import <project>` that prints the expected
  result. State the route taken.
- **Time to wheel:** wall-clock from starting the first wheel build through a
  wheel that exists and passes verification (`inspect --verify`). State the
  build command and whether headers/dependencies were cached or fetched.

## Steps

Result values: `pass`, `fail`, `blocked`, `skipped`, `deviation`.

| # | Phase | Command (cwd / env) | Expected (doc + section) | Observed (exit, key output) | Result | Time (s) |
|---|-------|---------------------|--------------------------|------------------------------|--------|----------|
| 1 | preflight | | | | | |
| 2 | scaffold | | | | | |
| 3 | inspect-files | | | | | |
| 4 | build-import | | | | | |
| 5 | develop | | | | | |
| 6 | stubs-typing | | | | | |
| 7 | tests-lint | | | | | |
| 8 | wheel-sdist | | | | | |
| 9 | publish | | | | | |
| 10 | generate-ci | | | | | |
| 11 | error-paths | | | | | |
| 12 | cleanup | | | | | |

## Friction items

Severity definitions:

- **blocker:** a phase cannot be completed using only the allowed docs and
  documented prerequisites; requires an undocumented workaround, source
  lookup, or abandonment.
- **friction:** the phase completes, but with extra attempts, misleading
  output, ambiguity, avoidable waiting, or unrecorded assumptions.
- **docs:** documentation is incorrect, missing, outdated, or inconsistent
  with observed behavior, where the product behavior itself is reasonable.
- **polish:** cosmetic or minor non-blocking issue (typo, awkward wording,
  small UX papercut).

Root-cause classification: `product` / `docs` / `environment`.

### NUX-01: `<short title>`

- **Severity:** `blocker` / `friction` / `docs` / `polish`
- **Area:** `getting-started` / `cli` / `scaffold` / `build` / `develop` /
  `stubs-typing` / `tests-lint` / `wheel-sdist` / `publish` / `generate-ci` /
  `error-paths` / `docs` / `environment` / `other`
- **Classification:** `product` / `docs` / `environment`
- **Doc claim / expected:** `<file#section>` says ...
- **Observed:** exact command, exit code, output excerpt
- **Evidence / repro:** minimal steps or log path; deterministic `yes/no`
- **Impact:** who hits it, time lost, whether it blocks
- **Workaround:** what you did; mark `DEVIATION` if you left the documented path
- **Suggested fix:** concrete docs edit or code change; note confidence

## Environment quirks (not product findings)

- ...

## What worked

- ...

## Top priorities

1. `NUX-XX` - why this first (blocker count, time-to-first-import impact, breadth)
2. ...

## Skipped / not run

| Item | Reason |
|------|--------|
| | |

## Rerun delta (for parent verification)

| Metric / finding | Baseline | Rerun | Delta / status |
|------------------|----------|-------|----------------|
| Time to first import | | | |
| Time to wheel | | | |
| NUX-01 | | | `fixed` / `still present` / `changed` |
