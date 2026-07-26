# Make Test Check Mount Aware

## Purpose and scope

Make `./bin/ai-sandbox.sh detail --test-check` mount-aware so it no longer
unconditionally refuses to run merely because a host `claude`/plugin-worker
process is live, while leaving the real `start`/`enter`/`up` gate
(`check_host_plugin_conflicts()`, `src/plugin-conflicts.sh:44-77`) provably
unchanged. The fix is scoped specifically to the `STATUS_TEST_CHECK` branch
of `do_status()` (`src/status.sh:267-294`, branch at lines 284-286) — a code
path already distinct from `check_host_plugin_conflicts()` (that gate's own
call site is `src/index.sh:300-306`, itself already scoped to
`EFFECTIVE_MODE == mirror` only). Skip the host-process block only when this
invocation's effective `$HOME` is demonstrably not the live session's real
system home directory — a comparison independent of the `$HOME` env var
itself, so it isn't trivially spoofable by exporting a different `$HOME`
while still mirroring the real profile. Apply the existing block unchanged
otherwise.

Depends on task 002 (the staged-HOME fixture): this task's implementation
(the comparison logic) does not strictly require the fixture to exist, but
its own meaningful validation does — testing "does this correctly identify
a genuinely different, non-colliding home" needs a real staged-HOME
directory to compare against, not just a mocked path string. Land task 002
first.

No dedicated implementation-standard doc applies (bash CLI, no bash entry in
the technology-standards registry); use the generic `developer.md` role
doc and this project's own shellcheck/style conventions (`CLAUDE.md`).

## Requirements

1. Add a function (e.g. `home_is_mirror_safe_for_test_check` or similar —
   name at implementer's discretion, but give it a clear, single-purpose
   name and a doc comment explaining the security rationale) that returns
   true only when the current invocation's effective `$HOME` is
   demonstrably **not** the live session's real system home directory. Per
   [investigation finding 1](../notes/investigation-findings.md#1-test-check-is-unconditional-and-mount-blind) —
   re-verify line numbers before editing — compare against the OS's
   canonical home directory for the current user, a value independent of
   the `$HOME` env var:
   ```sh
   dscl . -read /Users/"$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}'
   ```
   This project is already macOS-first, and other host-detection code
   (`compute_lan_cidr()` in `src/utils.sh`) is already macOS-only with an
   explicit non-macOS warn-and-noop fallback — follow that same precedent:
   on a non-macOS host, warn and fall back to the existing (unconditional)
   behavior rather than guessing.
2. In `do_status()`'s `STATUS_TEST_CHECK` branch (`src/status.sh:284-286`),
   call the new function. When it reports the effective `$HOME` differs
   from the canonical system home **and** `EFFECTIVE_MODE` for this
   invocation would resolve to `mirror` against that (different, fixture)
   home — i.e., there is no possible collision with the live session's
   real `~/.claude`/`~/.claude-mem` — skip the
   `gather_plugin_conflicts`/`has_plugin_conflicts` host-process check and
   return success. When `$HOME` matches the canonical system home (a bare
   `detail --test-check` with no override, or genuine real-mirror-mode
   usage), the existing block must apply completely unchanged — do not
   alter its behavior, ordering, or the `gather_plugin_conflicts()` call
   above it (lines 274-280) for this case.
3. Do **not** touch `check_host_plugin_conflicts()`
   (`src/plugin-conflicts.sh:44-77`) or its call site
   (`src/index.sh:300-306`) in any way. Confirm via `grep -rn
   "check_host_plugin_conflicts"` after the change that it still has
   exactly one call site and its body is byte-identical to before this
   task.
4. Update `docs/architecture.md`'s "Status as both human and machine
   interface" section (line ~925-936) to describe the mount-aware
   `--test-check` behavior (still silent, still a gate for `make
   test.integration`, but now conditionally skips the host-process check
   when the effective home is demonstrably not the live session's real
   home).
5. Run `make build` after editing `src/status.sh` (and any new/modified
   helper function's home file, if factored elsewhere, e.g. `src/utils.sh`).

## Validation

- `make lint` passes (shellcheck across `src/`); if `dscl`/`awk` output
  parsing needs a `shellcheck disable`, include an inline reason comment.
- `make test.unit` passes. Add a new `Describe` block (or extend the
  existing `do_status()` blocks, e.g. near
  `Describe 'do_status() — Configuration: display ...'` ~line 2530) covering:
  - `STATUS_TEST_CHECK=true` with `$HOME` mocked to equal a stubbed
    canonical-home value (e.g. by stubbing the `dscl`-reading function/
    command) and a live "conflict" present (stub
    `gather_plugin_conflicts`/`has_plugin_conflicts` to report a conflict)
    → `do_status` still returns failure (exit 1) — the real-hazard path is
    unchanged.
  - `STATUS_TEST_CHECK=true` with `$HOME` mocked to a value that differs
    from the stubbed canonical home, `EFFECTIVE_MODE=mirror`, and the same
    stubbed conflict present → `do_status` returns success (exit 0) — the
    mount-aware skip fires.
  - `STATUS_TEST_CHECK=true` with `$HOME` mocked to differ from the
    canonical home but `EFFECTIVE_MODE` **not** `mirror` (e.g. `static`) →
    confirm the intended behavior per Requirement 2 (skip is conditioned on
    mirror mode; verify what the implementation actually does and that the
    test matches, since `static` mode has no host-mount collision risk to
    begin with regardless of `$HOME`).
  - Non-macOS fallback (mock the platform/`dscl`-absence path per
    Requirement 1) → existing unconditional behavior applies (falls back
    safely, does not silently skip the check).
- `grep -n "check_host_plugin_conflicts" src/*.sh` confirms exactly one
  call site (`src/index.sh`) and `git diff src/plugin-conflicts.sh` is
  empty — the real `start`/`enter`/`up` gate is untouched.
- Manual check (can be deferred to/combined with task 004's live-session
  validation, but a quick local sanity check here is worthwhile): run
  `./bin/ai-sandbox.sh detail --test-check` with the real, unstaged `$HOME`
  from inside this same live session and confirm it still exits 1
  (unchanged real-hazard behavior) before task 004 proves the staged-HOME
  positive case end-to-end.

## Assumptions

- `id -un` and `dscl` are available in the environment this runs in (both
  are standard macOS utilities; this project is macOS-first per
  `CLAUDE.md`).
- The mount-aware skip is conditioned on `EFFECTIVE_MODE == mirror` for
  symmetry with `check_host_plugin_conflicts()`'s own call site
  (`src/index.sh:300-306`, already scoped to `mirror` mode only) — confirm
  this framing is correct against the phase summary's stated mechanism
  before deviating.

## References

- [Investigation findings §1](../notes/investigation-findings.md#1-test-check-is-unconditional-and-mount-blind) — full file/line detail this task is based on; re-verify line numbers against the current checkout.
- `src/utils.sh`'s `compute_lan_cidr()` — precedent for macOS-only host detection with an explicit non-macOS fallback.
- `docs/architecture.md`'s "Concurrency invariant" and "Status as both human and machine interface" sections — the design precedent this change must stay consistent with.

## Status

**Outcome:** succeeded (2026-07-25)

- Added `home_differs_from_canonical_system_home()` in `src/utils.sh`
  (placed next to `compute_lan_cidr()`, following its macOS-only /
  warn-and-fallback precedent). Compares `$HOME` against the OS's canonical
  home directory for the current user via `dscl . -read
  /Users/"$(id -un)" NFSHomeDirectory`; returns failure (1, "not
  demonstrably different") on a non-macOS host or when the `dscl` lookup
  itself fails/returns nothing, so callers fall back to the existing
  unconditional behavior.
- `do_status()`'s `STATUS_TEST_CHECK` branch (`src/status.sh`) now skips the
  `has_plugin_conflicts` check and returns success when
  `home_differs_from_canonical_system_home` reports true **and**
  `EFFECTIVE_MODE` resolves to `mirror` (per the Assumptions section's
  framing, confirmed correct — matches `check_host_plugin_conflicts()`'s own
  `src/index.sh` call site, itself mirror-only). Otherwise (matching home,
  non-mirror mode, or non-macOS fallback) the existing, unconditional block
  runs unchanged — same call ordering, same `gather_plugin_conflicts()` call
  above it.
- `check_host_plugin_conflicts()` (`src/plugin-conflicts.sh`) and its call
  site (`src/index.sh`) are untouched — confirmed via `grep -rn
  "check_host_plugin_conflicts" src/*.sh` (exactly one call site,
  `src/index.sh:305`) and `git diff src/plugin-conflicts.sh` (empty).
- `docs/architecture.md`'s "Status as both human and machine interface"
  section now documents the mount-aware `--test-check` behavior (new
  "Mount-aware `--test-check` (phase-01/003)" paragraph).
- Added `Describe 'home_differs_from_canonical_system_home()'` (4 cases:
  same home, differing home, non-macOS fallback, `dscl` lookup failure) and
  `Describe 'do_status() — STATUS_TEST_CHECK mount-aware skip
  (phase-01/003)'` (4 cases covering the Validation section's bullets:
  real-hazard-unchanged, skip-fires, non-mirror-mode-does-not-skip,
  non-macOS-fallback) to `test/unit/ai_sandbox_spec.sh`.
- Manual sanity check from inside this live session:
  `./bin/ai-sandbox.sh detail --test-check` against the real, unstaged
  `$HOME` still exits 1 (real-hazard path unchanged); `HOME="$(test/
  integration/support/stage-home.sh)" ./bin/ai-sandbox.sh detail
  --test-check` against the task-002 staged-HOME fixture exits 0 (mount-aware
  skip fires end-to-end), even with this same live session's host-side
  `claude`/plugin-worker processes running — confirming the fix closes the
  loop `make test.integration` needs.
- `make lint` passes. `make test.unit` (both the full `test/unit/` run and
  `ai_sandbox_spec.sh` alone) has 7 pre-existing failures, all in
  `command dispatch: teardown commands survive an unresolvable restored
  profile` / `command dispatch: dropped custom profile ...` / `fix-ssh on a
  clean-slate instance ...` — confirmed identical (same 7, same names) on a
  clean baseline worktree cut from this task's own starting commit
  (`b6bdaa3`) before any of this task's edits, so they predate and are
  unrelated to this task's diff. All new tests added by this task pass.

## Metadata

architectural_impact: true
