# Plan Summary: quiet-mode-mount-guard

## What was planned and why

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

## What shipped

### Phase 01 — Quiet Mode Wiring and Stdout Leaks

1. **Fix Quiet Default Wiring** (`001-fix-quiet-default-wiring.md`, tier `sonnet-med`) — Fixed vDYY by resetting QUIET to empty at source time instead of unconditionally to 1, so parse_options() Phase 5 is the sole decider of the default (QUIET=0 for detail alone, QUIET=1 otherwise), and hardened qecho()/download_tool() and both -z guards to be nounset-safe and non-inverted. Added 3 new unit regression examples (verified failing pre-fix, passing post-fix) and reworded 6 stale 'unconditional QUIET=1' comments; left do_clean_images()'s inverted check untouched (task 002's scope). Confirmed empirically that the fix changes zero visible output for any command.
   Commit `2bb3e53`, merged at `ff5f1576d42ee58fd99f03191c942388962a0428`.

2. **Fix Quiet Stdout Leaks** (`002-fix-quiet-stdout-leaks.md`, tier `sonnet-med`) — Fixed two real (b)-class --quiet stdout leaks: do_clean_images()'s inverted QUIET check (printed the deleted-image listing under quiet, silent under verbose) and a previously-undiscovered leak in ensure_image()'s stale-image rebuild path, where do_build()'s docker-compose-build progress transcript printed unconditionally to stdout regardless of QUIET. The live end-to-end audit found no check_docker preamble leak, confirming the planning investigation and closing without triggering Requirement 4's halt condition. Tightened four integration specs' stale 'preamble leaks' workarounds to exact-match assertions, added a dedicated positive regression assertion, and triaged the four ma7T suites, classifying every failure/warning as either fixed, pre-existing-and-unrelated, or an expected environmental limitation (network-sandbox egress timeouts; the documented clean_container_spec.sh Keychain limitation).
   Commit `e34441c`, merged at `f4cfc390ecf561128649ebe60c9b9f99f1a4af55`.

### Phase 02 — Reserved Mount Ancestor Guard

1. **Reject Reserved Ancestor Destinations** (`001-reject-reserved-ancestor-destinations.md`, tier `sonnet-med`) — Extended reservedMountDestination() in bin/profile-installer.js to reject a dst (literal or alias-resolved) that is a strict ancestor of any reserved destination, computing the rejected-ancestor set from the existing RESERVED_MOUNT_PREFIXES plus a newly-hoisted home-exact-destinations list so the two checks can't drift apart. Added a distinct ancestor error message (still containing 'reserved destination', naming the declared dst and the reserved destination it would contain, with the alias resolves-to clause preserved) and 13 new fixture profiles plus matching unit examples covering the required rejected set and accepted set. Updated the spec's 'Reserved and skipped destinations' section and the RESERVED_MOUNT_PREFIXES comment block to match. No changes outside the task's declared scope; nothing under src/ touched.
   Commit `3d1cca3`, merged at `84d7d5322a6e32cf8d9711c6409c20cbe6a33e89`.

### Phase 03 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Reviewed all four target docs (docs/ai-sandbox-profiles-spec.md, docs/architecture.md, CLAUDE.md, README.md) against phase 01 and phase 02's landed changes. Three were already accurate and needed no edit — phase 02's task already updated the spec's reserved-destination section consistently everywhere it's summarized, and architecture.md/README.md made no claims phase 01 contradicted. Made one edit: CLAUDE.md's Conventions line renamed the pre-restructure verb `status` to the current verb `detail`, matching the now-working Phase 5 QUIET default. No structural gaps or cross-file contradictions found.
   Commit `fa07c71`, merged at `7574209a6e79d17ae36e0fefa6f4302a5b5fd7da`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`azgg`** — **No test for ancestor-set derivation** — [phase-review, phase-02-mount-ancestor-guard, security-001 — suggestion, non-blocking] The 13 new unit examples in test/unit/profile_installer_spec.sh each assert against one concrete, currently-reserved ancestor path (e.g. "/run", "/var/lib", "${HOME}"). They prove today's fix rejects today's specific ancestor set, but none directly exercises the derivation property Requirement 2 and the code comments claim: that a future addition to RESERVED_MOUNT_PREFIXES automatically brings its own ancestors into the rejected set via allReservedDestinations(), with no corresponding edit needed to reservedDestinationBelowAncestor(). That property currently holds only by code inspection (allReservedDestinations() concatenates the live RESERVED_MOUNT_PREFIXES array rather than a hard-coded copy), not by an automated regression test — a future edit that accidentally hard-codes or forks the ancestor set would not be caught until a real ancestor-bypass fixture were added by hand. Optional hardening: add a unit example (or a small Node-level test against the module's internals) that proves reservedDestinationBelowAncestor()'s output is a pure function of allReservedDestinations()'s current contents, so a future drift would fail CI rather than only being caught by manual review.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Quiet Mode Wiring and Stdout Leaks

- [x] [001-fix-quiet-default-wiring.md](./phase-01-quiet-wiring/001-fix-quiet-default-wiring.md) — tier `sonnet-med` · branch `plan/quiet-mode-mount-guard-01-001` · commit `2bb3e53` · merge `ff5f1576d42ee58fd99f03191c942388962a0428`
- [x] [002-fix-quiet-stdout-leaks.md](./phase-01-quiet-wiring/002-fix-quiet-stdout-leaks.md) — tier `sonnet-med` · branch `plan/quiet-mode-mount-guard-01-002` · commit `e34441c` · merge `f4cfc390ecf561128649ebe60c9b9f99f1a4af55`

### Phase 02 — Reserved Mount Ancestor Guard

- [x] [001-reject-reserved-ancestor-destinations.md](./phase-02-mount-ancestor-guard/001-reject-reserved-ancestor-destinations.md) — tier `sonnet-med` · branch `plan/quiet-mode-mount-guard-02-001` · commit `3d1cca3` · merge `84d7d5322a6e32cf8d9711c6409c20cbe6a33e89`

### Phase 03 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-03-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/quiet-mode-mount-guard-03-001` · commit `fa07c71` · merge `7574209a6e79d17ae36e0fefa6f4302a5b5fd7da`
