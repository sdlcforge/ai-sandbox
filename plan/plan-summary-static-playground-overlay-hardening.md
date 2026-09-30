# Plan Summary: static-playground-overlay-hardening

## What was planned and why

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

### Phase 1: Static playground overlay hardening

One phase with three independent tasks that can run in parallel:

1. [`001-overlay-unmount-confirmation`](./phase-01-overlay-hardening/001-overlay-unmount-confirmation.md) resolves `SxLC` and `P8SK`. It confirms the post-umount state in `06-overlay-playground` against this script's own overlay (`upperdir=${UPPER}`) rather than FSTYPE alone, and fails closed on empty `findmnt` output. It removes the dead `MOUNTED` guard, adds a comment on the early-exit degraded state, and replaces the unit spec's exact `chown` count. It also updates the matching `docs/architecture.md` ladder paragraph.
2. [`002-reown-residuals`](./phase-01-overlay-hardening/002-reown-residuals.md) resolves `83yl`. It anchors the reducer's skip pattern to `^(find|chown): ` and corrects the inaccurate comment and design-doc claim, stating that counts are advisory under adversarial names. It documents the precise consequence of the diagnostics guard, moves the `sudo -n` precondition to just before the first sudo use, and sanitizes the printed `$name`/`$target`. It also closes the unit-spec gaps.
3. [`003-ownership-spec-robustness`](./phase-01-overlay-hardening/003-ownership-spec-robustness.md) resolves `duGr`. It gives the integration spec's host probe names per-run uniqueness via `${instance_name}` and verifies (or backstops) that `AfterAll` runs when a `BeforeAll` fails. It adds an explicit stub pre-check before the cold-remount assertion, raises the read-through poll bound, and moves probe cleanup into hooks.

Dependencies: none between tasks. Tasks 001 and 002 both edit `docs/architecture.md`, but in different sections (the "Mount ladder and the `.metacopy-used` marker" and "Stacked mount" paragraphs for 001; the `reown` design points for 002), so their merges should not conflict. Task 003 does not modify any file the other tasks touch. Task 002 may optionally run task 003's integration spec as a validation step. Because each task works in its own worktree, 002 simply runs whichever version of the spec is on its branch.

No architectural implications: no public API or component boundary changes, no new subsystem, no spec-defined behavior changes (`docs/ai-sandbox-profiles-spec.md` does not cover `reown` or the mount ladder), and no tracked-state changes. So no `doc-updates` phase is registered. The descriptive doc paragraphs that track the changed code are updated inside tasks 001 and 002.

## What shipped

### Phase 01 — Static Playground Overlay Hardening

1. **Tighten Overlay Unmount Confirmation And Metacopy Spec** (`001-overlay-unmount-confirmation.md`, tier `sonnet-med`) — Post-umount check now fails closed (umount status, non-empty topmost findmnt row, not our upperdir); dead MOUNTED guard removed; chown-count assertion made path-based; 4 unit examples and 2 architecture.md passages added/updated; lint and full unit suite pass (1195). Resolves SxLC and P8SK.
   Commit `a1a0648`, merged at `4981a7f6cba8f2082c0df92f974f069e58d152f9`.

2. **Close Sandbox Volumes Reown Residuals** (`002-reown-residuals.md`, tier `sonnet-med`) — Anchored reown reducer awk skip rule to find:/chown: prefixes (verified against real stderr in an ubuntu container); reducer comment and docs corrected; diagnostics-guard consequence documented; sudo -n check moved to just before first sudo use; control bytes stripped from printed name/target; unit spec extended (46 examples); full unit suite passes (1199). Integration ownership spec run deferred to manager. Resolves 83yl.
   Commit `a84667d`, merged at `5b857a91733c22f23decc9cfc9b9afcf4355d132`.

3. **Harden Playground Overlay Ownership Integration Spec** (`003-ownership-spec-robustness.md`, tier `sonnet-med`) — Hardened playground_overlay_ownership_spec: per-run fixture names, explicit stub pre-check, 30s poll bound, split persisted-read and checked-delete examples, write-probe cleanup in nested AfterAll; AfterAll verified to run after failed BeforeAll on ShellSpec 0.28.1; no INT trap (documented). Lint, unit (1195) and live whole-file run (32 examples, 0 failures, no leftovers) pass. Resolves duGr.
   Commit `8f29e61`, merged at `56dd36ad469a66b9f480e829e1661cc399c0b42a`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

- **`8DUO`** — **Unmount check assumes findmnt upperdir format** — promoted — ref: `8DUO` — 2026-09-30

- **`A84c`** — **architecture.md cites removed MOUNTED flag** — promoted — ref: `A84c` — 2026-09-30

- **`Su1L`** — **chown-target assertion can pass vacuously** — promoted — ref: `Su1L` — 2026-09-30

- **`tuml`** — **ESC-byte reown spec can pass vacuously** — promoted — ref: `tuml` — 2026-09-30

- **`6f0V`** — **PLAYGROUND_VOLUME spec misses unquoted forms** — promoted — ref: `6f0V` — 2026-09-30

- **`SuTw`** — **_strip_ctl leaves C1 bytes and other sinks** — promoted — ref: `SuTw` — 2026-09-30

- **`URvW`** — **Ownership spec manual cleanup rm is too broad** — promoted — ref: `URvW` — 2026-09-30

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Static Playground Overlay Hardening

- [x] [001-overlay-unmount-confirmation.md](./phase-01-overlay-hardening/001-overlay-unmount-confirmation.md) — tier `sonnet-med` · branch `plan/static-playground-overlay-hardening-01-001` · commit `a1a0648` · merge `4981a7f6cba8f2082c0df92f974f069e58d152f9`
- [x] [002-reown-residuals.md](./phase-01-overlay-hardening/002-reown-residuals.md) — tier `sonnet-med` · branch `plan/static-playground-overlay-hardening-01-002` · commit `a84667d` · merge `5b857a91733c22f23decc9cfc9b9afcf4355d132`
- [x] [003-ownership-spec-robustness.md](./phase-01-overlay-hardening/003-ownership-spec-robustness.md) — tier `sonnet-med` · branch `plan/static-playground-overlay-hardening-01-003` · commit `8f29e61` · merge `56dd36ad469a66b9f480e829e1661cc399c0b42a`
