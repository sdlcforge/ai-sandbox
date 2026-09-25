# Quiet Mode and Mount Guard

## Purpose and scope

A bugfix and hardening batch covering three followups:

- **vDYY:** `QUIET` is 1 for every command, because the source-time default in `src/utils.sh` preempts `parse_options()`'s Phase 5 default logic. `detail`'s verbose default is therefore dead code.
- **ma7T:** `--quiet` leaks informational output to stdout.
- **e2zY:** the reserved mount destination check in `bin/profile-installer.js` accepts a profile-declared `dst` that is a strict ancestor of a reserved destination, such as `/run`, `/var/run`, `/var/lib`, `/mnt`, `/`, or `${HOME}`.

No new feature and no architectural change is intended.

**What must change:**

- `parse_options()`'s documented `QUIET` contract must actually take effect:
  - `detail` without `--json` or `--test-check`: `QUIET=0`.
  - Every other command: `QUIET=1`.
  - `--quiet`/`-q`: always `QUIET=1`.
  - The value must not be inherited from the caller's environment.
- Under `--quiet`, ai-sandbox's own informational output must not reach stdout.
- The installer must reject any declared mount `dst` that is a strict ancestor of a reserved destination, in literal or base-image-alias-resolved form. Only those exact ancestor paths are rejected.

**What must not change:**

- The effective verbosity of any non-`detail` command.
- Any legitimate mount destination beside or below a reserved directory, such as `/run/myapp`, `/var/lib/myapp`, or `${HOME}/projects`.
- Existing unit and integration examples that are supposed to pass.

**Success criteria:**

- `make lint` and `make test.unit` are green.
- New regression tests reproduce vDYY and e2zY and fail on the pre-fix code.
- An end-to-end `--quiet` stdout audit against a real instance shows only forwarded-command output.
- The integration suites ma7T names are triaged, with every remaining failure classified.

**Investigation findings** that shaped this plan are recorded in two notes:

- [the quiet investigation note](./notes/quiet-investigation.md): how QUIET is wired, why ma7T's check_docker leak does not reproduce, the separate `do_clean_images` leak, and the blast radius.
- [the reserved ancestor scoping note](./notes/reserved-ancestor-scoping.md): the e2zY scoping decision and the derived ancestor set.

**Relationship between ma7T and vDYY (the requested determination).** The docker-check leak ma7T describes is neither caused by vDYY nor an ungated call site:

- `check_docker()` prints only through `qecho`, and `QUIET` is always 1 under `--quiet`.
- The leak was fixed on 2026-07-10 by commit `6a5163d`, which corrected an inverted comparison in `qecho`. ma7T re-files that fix's own followup, Trit, with the old symptom list.
- vDYY cannot cause a `--quiet` leak, since its only effect is to force `QUIET` to 1. Fixing it changes only `detail`, which never calls `check_docker`.
- The same investigation found a real leak of the same inverted-check kind that `6a5163d` missed: `do_clean_images()` (`src/utils.sh:1556`) prints its image listing *under* quiet.

The two followups are therefore independent in cause but share code and test surface. They are handled as two sequential tasks in one phase.

## Current status

The plan begins with phase 01, task 001, and phase 02, task 001, which can run in parallel. Preconditions:

- Docker Desktop must be running for phase 01, task 002's integration audit.
- No dependencies are installed in the plan worktree. Implementing agents need the repository's `node_modules`, including `@liquid-labs/bash-rollup` and `js-yaml`, for `make build` and the profile-installer tests.

## Overview

### Phase 01: Quiet mode wiring and stdout leaks

1. `001-fix-quiet-default-wiring` (sonnet-med), which resolves vDYY:
   - Make `parse_options()` Phase 5 decide the QUIET default, without inheriting the caller's environment.
   - Make every `QUIET` reader robust against an empty or unset value.
   - Add regression unit tests that exercise the real source-time default.
   - Reword the comments that call `QUIET=1` the "unconditional default".
2. `002-fix-quiet-stdout-leaks` (sonnet-med), which resolves ma7T. It depends on 001.
   - Fix `do_clean_images()`'s inverted check.
   - Run an end-to-end `--quiet` stdout audit against a real instance, and fix any ai-sandbox-originated leak it finds.
   - Replace the stale "preamble leaks" workarounds in four integration specs with exact assertions, and add a dedicated regression assertion.
   - Triage the container, lifecycle, docker_proxy, and clean_container suites.

### Phase 02: Reserved mount ancestor guard

1. `001-reject-reserved-ancestor-destinations` (sonnet-med), which resolves e2zY:
   - Extend `bin/profile-installer.js`'s reserved destination check to reject strict ancestors of reserved destinations, in literal and alias-resolved form, computed from the reserved list.
   - Add fixtures and unit tests for both the rejected and the still-allowed paths.
   - Update the spec's "Reserved and skipped destinations" section.

This phase is independent of phase 01, since it touches different files. Its task can run in parallel with phase 01, task 001.

### Phase 03: Documentation updates

1. `001-update-architecture-docs` (sonnet-high). Review `docs/ai-sandbox-profiles-spec.md`, `docs/architecture.md`, `CLAUDE.md`, and `README.md` against the landed changes. Phase 02 changes spec-defined behavior. `CLAUDE.md`'s QUIET convention line still names the old `status` verb.

**Parallelism:**

- Phase 01, task 001 and phase 02, task 001 can run concurrently.
- Phase 01, task 002 must follow phase 01, task 001.
- Phase 03 runs last.
