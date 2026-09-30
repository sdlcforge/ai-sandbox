# Plan Summary: static-playground-uid-fix

## What was planned and why

Resolve followup `XZgW`: give `--static-playground`'s `~/playground` copy-on-write overlay a way to
present the host user's uid/gid (so `0600` host files are readable and owning-uid checks pass)
without a boot-time walk. In scope: mounting the playground overlay `metacopy=on`, and making the
existing `sandbox-volumes reown` verb path-scoped, ESTALE/EIO-tolerant and playground-safe, plus
tests and docs. Out of scope: any `cont-init` chown pass (ruled out by measurement), a lazy
on-first-write trigger, a new verb, and the `~/.claude` / default read-write `~/playground` binds
(which need no fix).

Hard constraints: no boot-time recursive walk; must tolerate `ESTALE`/`EIO` from metacopy stubs
whose lower origin vanished; must never copy file data into the `playground-overlay` upper (a
non-`metacopy` chown would copy up to about 20 GB and freeze read-through).

Evidence and decisions: [static-playground ownership design](./notes/static-playground-ownership-design.md).

Phases (phase 1 and phase 2 touch disjoint files and can run in parallel; live playground
verification in phase 2 wants phase 1's mount change):

1. **Playground Overlay Metacopy Mount** (`phase-01-playground-metacopy-mount`)
   - 001 verify-persisted-upper-metacopy: empirically settle remount behaviour of a persisted upper
     (plain to metacopy and metacopy to plain) and mount-only cost. Writes a note.
   - 002 playground-metacopy-mount-ladder: `06-overlay-playground` mounts `metacopy=on` with
     `findmnt` verification and a safe fallback informed by 001. No chown at boot.
2. **Tolerant Scoped Reown** (`phase-02-tolerant-scoped-reown`)
   - 001 tolerant-scoped-reown-engine: `sandbox-volumes reown` walks via `find`, classifies and
     summarizes ESTALE/EIO, adds `--owner-only`, skips the playground in the no-path form, warns on
     a root-of-volume path, with unit coverage.
3. **Coverage And Documentation** (`phase-03-coverage-and-docs`)
   - 001 playground-ownership-integration-coverage: dedicated-instance integration spec.
   - 002 document-playground-reown: README; remove the "unfixed defect" statements.
4. **Documentation Updates** (`phase-04-doc-updates`)
   - 001 update-architecture-docs: reconcile `docs/architecture.md` (reown semantics changed).

Follow-on for the manager: once shipped, resolve followup `XZgW`.

## What shipped

### Phase 01 — Playground Overlay Metacopy Mount

1. **Verify Metacopy Behavior On A Persisted Playground Upper** (`001-verify-persisted-upper-metacopy.md`, tier `sonnet-med`) — Measured metacopy remount behaviour on a persisted upper in real containers. Stub-bearing upper remounted plain gives EPERM on every stub, so the fallback arm must not mount plain over one; plain-created upper remounts cleanly with metacopy=on. Vanished-origin errno is cache-dependent (EIO cold, ESTALE warm, ENOENT on warm data read). Mount cost is ~10ms constant; owner-only walk is ~2-3x faster. Marker-file ladder recommendation is in the note.
   Commit `d5a4494`, merged at `249de8875a781cf9c8f43b15a712acd4c9640ea2`.

2. **Mount The Playground Overlay With A Metacopy Ladder** (`002-playground-metacopy-mount-ladder.md`, tier `sonnet-med`) — 06-overlay-playground now mounts the playground overlay metacopy=on, verified via findmnt, with a .metacopy-used marker guarding against a plain mount over a stub-bearing upper (refuses plain, warns, exits 0 leaving the :ro base view). No chown/find at boot. New unit spec added; lint and unit suite pass. Marker is removed only when created this run and metacopy never took effect. Live static-playground checks not run.
   Commit `06d4d6f`, merged at `a796e6a03b1dd592ebbd7f8c781c3b884de9f8b3`.

### Phase 02 — Tolerant Scoped Reown

1. **Make sandbox-volumes reown Scoped, Tolerant And Playground-Safe** (`001-tolerant-scoped-reown-engine.md`, tier `sonnet-high`) — Replaced both sudo chown -Rh call sites in sandbox-volumes reown with a shared tolerant find/chown -h engine (_reown_walk): -xdev, ESTALE/EIO classified by errno substring as skipped, one summary line plus capped sanitized sample of other errors, always exit 0. Added --owner-only (! -perm /077), no-path form skips the playground volume with a message, volume-root path prints a cost warning, extended playground gate message. New 22-example shellspec (19 fail against old cmd_reown); make lint and make test.unit green (1168 examples). Live verification (scoped reown timing, zero-block stubs, vanished-stub repeat run, no-path ~/.config ~2s) NOT run.
   Commit `bcbbd7c`, merged at `76ee76ba3194e16d9b174fdd1bdc5c4a0e9fcd54`.

### Phase 03 — Coverage And Documentation

1. **Playground Ownership Integration Coverage** (`001-playground-ownership-integration-coverage.md`, tier `sonnet-med`) — Delivered a 28-example dedicated live integration spec for playground ownership (green 3 runs on the real image; 16/28 fail when the overlay is mounted without metacopy=on). It exposed and fixed a production defect: stacked findmnt rows (virtiofs :ro bind then overlay) made _overlay_is_metacopy refuse the metacopy playground overlay; same class of bug fixed in 06-overlay-playground's post-umount FSTYPE check (both now use the topmost row) with unit coverage. Timings on real uutils userland: scoped reown ~9.3s cold for 20k entries, --owner-only ~1.9x faster, no-path config ~2.5s, cold reown after restart with 1000 vanished origins 2.3s with 1000 skipped 0 other exit 0; real cold wording is 'Input/output error' (no os error suffix); find -exec chown -h {} + continues past failures. make lint and make test.unit (1191 examples) green.
   Commit `4aeeafc`, merged at `16b81218a1adb18f7d76ddead5758cf89cf5cc2a`.

2. **Document Playground Reown In The README** (`002-document-playground-reown.md`, tier `sonnet-med`) — README rewritten against the shipped usage() text: playground scoped reown, --owner-only (2-3x on a synthetic tree, never chowns symlinks or group/other-accessible dirs), no-path form skips playground, stable summary line, exit contract, recreate-for-pre-change-instances caveat; stale 'never touches playground' / 'refuses' / XZgW text removed; only measured timing (~11 min cold whole-playground walk) stated. make lint clean.
   Commit `96a7dc3`, merged at `57372719bb3be289d13bc5ccd6510f23c4afe2eb`.

### Phase 04 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — docs/architecture.md reconciled with the shipped code (metacopy=on mount ladder and .metacopy-used marker, MOUNTED-tracked single umount with topmost-row findmnt confirmation, stacked-mount topmost-row fact, reown scoped/tolerant/exit contract/summary line/--owner-only ~1.9x measured/no-path playground skip/PLAYGROUND_VOLUME contract/accepted TOCTOU residual, Gd3I host-live-tree limitations); README --owner-only wording now roughly 2x with measurement and a checkable pre-metacopy instance check; usage() says roughly 2x with one added --help assertion. make lint and make test.unit (1191 examples) green; docs/ai-sandbox-profiles-spec.md reviewed and unchanged.
   Commit `85f34fd`, merged at `103fa84b47ee6502742a59f35ebf686827e76fbf`.

### Phase 05 — Remediation Round 1

1. **Harden Playground Overlay Failure Arms And Marker Guard** (`001-harden-playground-overlay-failure-arms.md`, tier `sonnet-med`) — Hardened 06-overlay-playground failure arms: MOUNTED flag so umount runs only after this script's own mount succeeded, at most once, never on a rejected mount or the marker-present refusal arm; findmnt FSTYPE confirmation before plain retry/marker removal; marker fail-closed (metacopy=on only if marker exists on disk). Strengthened never-chowns test and added examples, five of which fail on the old script. make lint and make test.unit green (1146 examples). Live static-playground checks on a staged HOME passed: findmnt metacopy=on after create and after restart, static_playground_spec.sh 7 examples 0 failures, instance torn down.
   Commit `1f82830`, merged at `b9cb9edf75adb9354fac1690b506b0476c5ca0c8`.

2. **Record The Playground Metacopy Xattr Trust Assumption** (`002-record-playground-metacopy-trust-assumption.md`, tier `sonnet-low`) — Added the metacopy xattr trust-assumption paragraph to the static-playground section of docs/architecture.md: overlay mounts metacopy=on over a container-writable persisted upper, container holds CAP_SYS_ADMIN and passwordless sudo so xattrs are not protected from the in-container agent, adds nothing beyond the accepted model, upper must not be seeded from or shared with an untrusted source. Docs only, lint clean. The older 'deliberately unfixed here' paragraph still says no metacopy and is reconciled by phase 4 task 001.
   Commit `b581b01`, merged at `e513ec38e25b65f30f0bbaf469627d5b3575195d`.

### Phase 06 — Remediation Round 2

1. **Classify And Sanitize Reown Stderr In One Bounded Pass** (`001-harden-reown-stderr-reducer.md`, tier `sonnet-med`) — _reown_walk now streams find stderr through a single LC_ALL=C awk reducer (no temp file, O(1) storage, status via PIPESTATUS): a line is a vanished-origin skip only if it ends in ': (Stale file handle|Input/output error)( (os error N))?', everything else is an other error; first 5 other lines kept, cut to 300 bytes, every byte outside printable ASCII becomes '?', printed with a fixed prefix so no sample line can start with 'sandbox-volumes:'. Summary line and exit-0 behaviour unchanged. Reown spec now 29 examples, green on bash 5 and 3.2; make lint and make test.unit green (1175 examples).
   Commit `a4995b7`, merged at `d658f4bf2286e3e4563aca0119c23cb502a60e95`.

2. **Fail Reown On Unusable Sudo, Record The Chown Race, And Polish Reown** (`002-settle-reown-exit-contract-and-polish.md`, tier `sonnet-med`) — cmd_reown now checks 'sudo -n true' after argument parsing and before any walk or mount-parent pass, dying exit 1 if unusable; per-entry failures still exit 0. usage() documents the exit contract, the stable summary-line format and the --owner-only symlink/dir note; design note records the sudo precondition and the accepted chown-by-path TOCTOU residual (-execdir rejected); PLAYGROUND_VOLUME and PLAYGROUND_RECREATE_HINT constants; no-path playground skip carries the recreate hint when the overlay is not metacopy=on; nested-mount check found none statically (one hand-edited-override case not ruled out). New argument-edge and sudo examples; make lint and make test.unit green (1186 examples).
   Commit `4584b9a`, merged at `ba0b6f8e61be3443ca816f130b2e9ba58a9e32a6`.

### Phase 07 — Remediation Round 3

1. **Fix False And Stale Reown Doc And Hint Wording** (`001-fix-reown-doc-and-string-inaccuracies.md`, tier `sonnet-med`) — Fixed doc and string inaccuracies: README says the playground overlay upper persists on the playground-overlay named volume (removed by delete/clean); architecture.md vanished-origin errno wording is cache-state dependent (not a fixed cold/aged mapping); exit-contract prose in README, architecture.md and usage() now lists usage errors, bad path, non-qualifying volume, unusable sudo and unreadable diagnostics; stale '2-3x', 'no metacopy at all' and temporal 'before that mount option' phrases removed; ~/.config limitations list gained the directory-listing-cache bullet. Wording only, no behaviour change; reown spec 42/0, make lint and make test.unit (1191 examples) green.
   Commit `969b538`, merged at `11c4d1bc254671382435f1b176c43588fc29f550`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

- **`WyQl`** — **06-overlay-playground unmounts :ro base bind** — fixed — ref: `phase-05-remediation-01/001-harden-playground-overlay-failure-arms.md` — 2026-09-30

- **`fztX`** — **Marker write failure is silent** — fixed — ref: `phase-05-remediation-01/001-harden-playground-overlay-failure-arms.md` — 2026-09-30

- **`6o9d`** — **Weak never-chowns assertion in overlay spec** — fixed — ref: `phase-05-remediation-01/001-harden-playground-overlay-failure-arms.md` — 2026-09-30

- **`nGNO`** — **Live --static-playground checks were not run:** — fixed — ref: `phase-05-remediation-01/001-harden-playground-overlay-failure-arms.md` — 2026-09-30

- **`OGlj`** — **Confirm no CAP_SYS_ADMIN with metacopy=on** — fixed — ref: `phase-05-remediation-01/002-record-playground-metacopy-trust-assumption.md` — 2026-09-30

- **`SxLC`** — **Unmount confirmation FSTYPE check imprecise** — promoted — ref: `SxLC` — 2026-09-30

- **`P8SK`** — **Dead MOUNTED guard; exact chown count in spec** — promoted — ref: `P8SK` — 2026-09-30

- **`Pj48`** — **Live --static-playground verification of the** — promoted — ref: `Pj48` — 2026-09-30

- **`dkna`** — **reown errno match unanchored; hides failures** — fixed — ref: `phase-06-remediation-02/001-harden-reown-stderr-reducer.md` — 2026-09-30

- **`UvoJ`** — **reown error sample leaks C1/newline bytes** — fixed — ref: `phase-06-remediation-02/001-harden-reown-stderr-reducer.md` — 2026-09-30

- **`cRXO`** — **reown temp file leaked on Ctrl-C; unbounded** — fixed — ref: `phase-06-remediation-02/001-harden-reown-stderr-reducer.md` — 2026-09-30

- **`oOSX`** — **reown exit 0 hides sudo/other failures** — fixed — ref: `phase-06-remediation-02/002-settle-reown-exit-contract-and-polish.md` — 2026-09-30

- **`0YUC`** — **reown chown-by-path TOCTOU not documented** — fixed — ref: `phase-06-remediation-02/002-settle-reown-exit-contract-and-polish.md` — 2026-09-30

- **`MGjJ`** — **reown polish: owner-only docs, hints, tests** — fixed — ref: `phase-06-remediation-02/002-settle-reown-exit-contract-and-polish.md` — 2026-09-30

- **`uJvv`** — **reown refuses metacopy playground overlay** — fixed — ref: `phase-03-coverage-and-docs/001-playground-ownership-integration-coverage.md` — 2026-09-30

- **`Gd3I`** — **document overlay readdir-cache limitation** — fixed — ref: `phase-04-doc-updates/001-update-architecture-docs.md` — 2026-09-30

- **`83yl`** — **reown counts advisory under hostile names** — promoted — ref: `83yl` — 2026-09-30

- **`duGr`** — **Overlay ownership spec: robustness gaps** — promoted — ref: `duGr` — 2026-09-30

- **`7yit`** — **Reown/overlay docs: three inaccuracies** — fixed — ref: `phase-07-remediation-03/001-fix-reown-doc-and-string-inaccuracies.md` — 2026-09-30

- **`1LFz`** — **Three stale strings remain because the task s** — fixed — ref: `phase-07-remediation-03/001-fix-reown-doc-and-string-inaccuracies.md` — 2026-09-30

## Remediation

- Rounds used: 3 (resolved max_rounds: 3).
- Remediation tasks added: 5 (resolved max_added_tasks: 10).
- Remediation phases:
  - `remediation-01` — 2 task(s)
  - `remediation-02` — 2 task(s)
  - `remediation-03` — 1 task(s)
- Security review required: yes (at least one remediation phase carries `security_review: required`).

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Playground Overlay Metacopy Mount

- [x] [001-verify-persisted-upper-metacopy.md](./phase-01-playground-metacopy-mount/001-verify-persisted-upper-metacopy.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-01-001` · commit `d5a4494` · merge `249de8875a781cf9c8f43b15a712acd4c9640ea2`
- [x] [002-playground-metacopy-mount-ladder.md](./phase-01-playground-metacopy-mount/002-playground-metacopy-mount-ladder.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-01-002` · commit `06d4d6f` · merge `a796e6a03b1dd592ebbd7f8c781c3b884de9f8b3`

### Phase 02 — Tolerant Scoped Reown

- [x] [001-tolerant-scoped-reown-engine.md](./phase-02-tolerant-scoped-reown/001-tolerant-scoped-reown-engine.md) — tier `sonnet-high` · branch `plan/static-playground-uid-fix-02-001` · commit `bcbbd7c` · merge `76ee76ba3194e16d9b174fdd1bdc5c4a0e9fcd54`

### Phase 03 — Coverage And Documentation

- [x] [001-playground-ownership-integration-coverage.md](./phase-03-coverage-and-docs/001-playground-ownership-integration-coverage.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-03-001` · commit `4aeeafc` · merge `16b81218a1adb18f7d76ddead5758cf89cf5cc2a`
- [x] [002-document-playground-reown.md](./phase-03-coverage-and-docs/002-document-playground-reown.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-03-002` · commit `96a7dc3` · merge `57372719bb3be289d13bc5ccd6510f23c4afe2eb`

### Phase 04 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-04-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/static-playground-uid-fix-04-001` · commit `85f34fd` · merge `103fa84b47ee6502742a59f35ebf686827e76fbf`

### Phase 05 — Remediation Round 1

- [x] [001-harden-playground-overlay-failure-arms.md](./phase-05-remediation-01/001-harden-playground-overlay-failure-arms.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-05-001` · commit `1f82830` · merge `b9cb9edf75adb9354fac1690b506b0476c5ca0c8`
- [x] [002-record-playground-metacopy-trust-assumption.md](./phase-05-remediation-01/002-record-playground-metacopy-trust-assumption.md) — tier `sonnet-low` · branch `plan/static-playground-uid-fix-05-002` · commit `b581b01` · merge `e513ec38e25b65f30f0bbaf469627d5b3575195d`

### Phase 06 — Remediation Round 2

- [x] [001-harden-reown-stderr-reducer.md](./phase-06-remediation-02/001-harden-reown-stderr-reducer.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-06-001` · commit `a4995b7` · merge `d658f4bf2286e3e4563aca0119c23cb502a60e95`
- [x] [002-settle-reown-exit-contract-and-polish.md](./phase-06-remediation-02/002-settle-reown-exit-contract-and-polish.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-06-002` · commit `4584b9a` · merge `ba0b6f8e61be3443ca816f130b2e9ba58a9e32a6`

### Phase 07 — Remediation Round 3

- [x] [001-fix-reown-doc-and-string-inaccuracies.md](./phase-07-remediation-03/001-fix-reown-doc-and-string-inaccuracies.md) — tier `sonnet-med` · branch `plan/static-playground-uid-fix-07-001` · commit `969b538` · merge `11c4d1bc254671382435f1b176c43588fc29f550`
