# Static Playground Overlay Hardening

## Purpose and scope

Close out the leftover phase-review findings from the `static-playground-uid-fix` work. The source items are four project followups in `plan/followups.yaml`: `SxLC`, `P8SK`, `83yl` and `duGr`. The work is limited to what those findings call for:

- `docker/rootfs/etc/cont-init.d/06-overlay-playground`: the post-umount confirmation and the dead `MOUNTED` guard.
- `docker/rootfs/usr/local/bin/sandbox-volumes`: the residual issues in `_reown_walk()` and `cmd_reown()`.
- The unit specs covering those two scripts.
- `test/integration/playground_overlay_ownership_spec.sh`: robustness gaps.
- The paragraphs of `docs/architecture.md` and `README.md` that describe the changed behavior, updated in the same task as the change.

Out of scope: new features, any change to the overlay mount ladder beyond the unmount confirmation, and any change to the `reown` exit-status contract or summary-line format.

Hard constraints:

- Keep changes minimal. Preserve behavior except where a finding calls for a fix.
- The mount ladder's safety invariants stay intact:
  - never mount plain over an upper that may hold metacopy stubs;
  - never `umount` after a rejected mount (that would strip the compose `:ro` base bind);
  - every arm exits 0 (warn-and-continue).
- The `reown` summary line stays byte-for-byte stable for ordinary paths.
- Validation leans on `make lint` and `make test.unit`. Docker-dependent integration specs are slow, so run them only where a task says so. For a targeted ShellSpec run, use `--example '*pattern*'` (or `-E`), never `-e`: ShellSpec 0.28.1 reads `-e` as `--env`.

Success criteria: each finding's points are either fixed or explicitly documented as accepted, as its task document specifies. Lint and unit specs pass. Each task document names the followup ids it resolves so they can be closed.

## Current status

The plan starts at phase 1 (`overlay-hardening`). Every task in it is independent of the others and can start right away. No research or user input is outstanding. The finding texts were checked against the code on the plan branch. The `06-overlay-playground` line references still hold (the relevant block is lines 90–104). The line numbers cited for the integration spec are stale because the file is now about 400 lines, so the task documents locate code by symbol instead.

## Overview

### Phase 1: Static playground overlay hardening

One phase with three independent tasks that can run in parallel:

1. [`001-overlay-unmount-confirmation`](./phase-01-overlay-hardening/001-overlay-unmount-confirmation.md) resolves `SxLC` and `P8SK`. It confirms the post-umount state in `06-overlay-playground` against this script's own overlay (`upperdir=${UPPER}`) rather than FSTYPE alone, and fails closed on empty `findmnt` output. It removes the dead `MOUNTED` guard, adds a comment on the early-exit degraded state, and replaces the unit spec's exact `chown` count. It also updates the matching `docs/architecture.md` ladder paragraph.
2. [`002-reown-residuals`](./phase-01-overlay-hardening/002-reown-residuals.md) resolves `83yl`. It anchors the reducer's skip pattern to `^(find|chown): ` and corrects the inaccurate comment and design-doc claim, stating that counts are advisory under adversarial names. It documents the precise consequence of the diagnostics guard, moves the `sudo -n` precondition to just before the first sudo use, and sanitizes the printed `$name`/`$target`. It also closes the unit-spec gaps.
3. [`003-ownership-spec-robustness`](./phase-01-overlay-hardening/003-ownership-spec-robustness.md) resolves `duGr`. It gives the integration spec's host probe names per-run uniqueness via `${instance_name}` and verifies (or backstops) that `AfterAll` runs when a `BeforeAll` fails. It adds an explicit stub pre-check before the cold-remount assertion, raises the read-through poll bound, and moves probe cleanup into hooks.

Dependencies: none between tasks. Tasks 001 and 002 both edit `docs/architecture.md`, but in different sections (the "Mount ladder and the `.metacopy-used` marker" and "Stacked mount" paragraphs for 001; the `reown` design points for 002), so their merges should not conflict. Task 003 does not modify any file the other tasks touch. Task 002 may optionally run task 003's integration spec as a validation step. Because each task works in its own worktree, 002 simply runs whichever version of the spec is on its branch.

No architectural implications: no public API or component boundary changes, no new subsystem, no spec-defined behavior changes (`docs/ai-sandbox-profiles-spec.md` does not cover `reown` or the mount ladder), and no tracked-state changes. So no `doc-updates` phase is registered. The descriptive doc paragraphs that track the changed code are updated inside tasks 001 and 002.
