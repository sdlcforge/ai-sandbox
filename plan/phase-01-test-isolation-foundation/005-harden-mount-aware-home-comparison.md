# Harden Mount Aware Home Comparison

## Purpose and scope

Phase 1's boundary review (`phase-review`, security lens) found a real gap in
`home_differs_from_canonical_system_home()` (`src/utils.sh`, added by task
003): the security-load-bearing comparison it performs is a raw string
comparison with no path canonicalization, and it resolves `dscl`/`id` via
`$PATH` rather than an absolute path. This task hardens that one function —
no other part of the phase-1 mechanism is in scope.

This is a fix-forward task addressing two review findings, not a redesign:
the predicate's overall approach (compare `$HOME` against the OS's canonical
home directory, gated to mirror mode only) is sound and unchanged; only its
internal comparison and binary-resolution robustness are being hardened.

## Requirements

1. **Path canonicalization (review finding `security-001`, major, medium
   confidence).** `home_differs_from_canonical_system_home()`'s comparison
   currently reads `[ "${HOME}" != "${canonical_home}" ]` — a literal string
   comparison with no `realpath`/`readlink -f`/`pwd -P` resolution, no
   trailing-slash normalization, and no case-folding. On the default
   case-insensitive APFS volume most macOS installs use (or via any path
   alias — a symlink, an alternate mount path for the same volume, a
   trailing slash), `$HOME` can point at the exact same real, live home
   directory as `canonical_home` while comparing unequal as strings. In that
   case the mount-aware skip in `do_status()` fires incorrectly against a
   genuine mirror-mode invocation, silently bypassing the real host-process
   hazard check. Canonicalize both sides before comparing (e.g. via
   `cd ... && pwd -P`, guarding for the directory not existing), so the
   predicate compares resolved physical paths, not raw strings. Preserve the
   existing fail-soft behavior: if a canonicalization step fails (e.g. the
   directory doesn't exist), treat the comparison as unresolved and return
   "not demonstrably different" (return 1) — the same shape as the existing
   `dscl`-unavailable fallback — rather than treating an unresolved
   comparison as "differs".
2. **Absolute-path binary resolution (review finding `security-002`, minor,
   medium confidence).** The function's own doc comment frames it as
   resistant to spoofing because it consults "the system's own user-record
   database, which an ordinary process cannot rewrite by setting an env
   var" — but it invokes `id` and `dscl` by bare name, resolved via `$PATH`.
   A `$PATH` entry ahead of `/usr/bin` containing a shim named `dscl` (or
   `id`) could force `canonical_home` to an arbitrary value, defeating the
   stated anti-spoofing goal. Invoke both binaries by absolute path
   (`/usr/bin/dscl`, `/usr/bin/id`) in this function specifically, matching
   the goal stated in its own doc comment.
3. Add or extend unit test coverage in `test/unit/ai_sandbox_spec.sh` for
   `home_differs_from_canonical_system_home()` covering: (a) the existing
   same-home / different-home cases still pass: (b) a path-alias case (e.g.
   a trailing slash or a symlinked equivalent path) that must now report
   "not different" post-fix, where it would have incorrectly reported
   "different" pre-fix; (c) the existing `dscl`-unavailable fail-soft case
   still passes.
4. Do not change the function's gating (`EFFECTIVE_MODE == mirror`) or its
   call site in `do_status()` — those are correct as-is per the phase-review
   architecture-conformance and correctness lenses; this task's diff should
   be limited to `src/utils.sh` (the function body) and
   `test/unit/ai_sandbox_spec.sh` (added/extended test cases), plus
   `docs/architecture.md` only if the existing description of the function's
   anti-spoofing property needs a correction to stay accurate post-fix.

## Validation

- `make lint` passes.
- `make test.unit` passes for every new/extended
  `home_differs_from_canonical_system_home()` case; the 7 pre-existing,
  unrelated dispatch-command failures (documented in this phase's task
  001-004 reports and `plan/followups.yaml`) are expected to remain and are
  not a regression.
- Manual/local confirmation that the hardened comparison still resolves
  correctly for the real, unstaged `$HOME` case (still reports "not
  different" / real hazard check still fires) and the staged-fixture case
  from task 002 (still reports "different" / skip still fires), i.e. the
  end-to-end behavior task 004 validated is not disturbed by this
  hardening.

## Assumptions

- This is a same-function fix-forward task, not a mechanism redesign. If
  hardening the comparison surfaces a reason the overall approach (compare
  against `dscl`'s `NFSHomeDirectory`, gate to mirror mode) is itself
  unsound, halt and flag it for the manager rather than improvising a
  different mechanism.
- `realpath`/`readlink -f` availability on the project's macOS-first target
  should be confirmed (macOS's BSD `readlink` does not support `-f`;
  `pwd -P` after `cd` is the more portable idiom already used elsewhere in
  this codebase's macOS-first bash 3.2 constraints — see `CLAUDE.md`).

## References

- [Investigation findings](../notes/investigation-findings.md)
- `plan/phase-01-test-isolation-foundation/003-make-test-check-mount-aware.md` — introduces the function this task hardens.
- `src/utils.sh` — `compute_lan_cidr()` — existing macOS-only/fail-soft precedent this function follows.

## Status

**Outcome:** succeeded — 2026-07-25

Both review findings hardened in `src/utils.sh`'s `home_differs_from_canonical_system_home()`:

- **security-001 (path canonicalization).** Both `$HOME` and the `dscl`-reported
  `canonical_home` are now resolved to a physical path via `cd ... && pwd -P`
  before comparing (BSD `readlink` has no `-f` on this macOS-first target,
  so `pwd -P` is the portable idiom, matching `compute_lan_cidr()`'s
  existing precedent). A directory that fails to canonicalize (doesn't
  exist / unreadable) fails soft — returns 1 ("not demonstrably
  different"), the same shape as the pre-existing `dscl`-unavailable
  fallback — rather than treating an unresolved comparison as "differs".
- **security-002 (absolute-path binary resolution).** `dscl`/`id` are now
  invoked as `/usr/bin/dscl` / `/usr/bin/id` rather than bare names, closing
  the `$PATH`-shim spoofing vector the function's own doc comment already
  claimed to resist.

Gating (`EFFECTIVE_MODE == mirror`) and the `do_status()` call site are
unchanged, per Requirement 4.

**Test-strategy note (flagged for manager visibility):** bash never performs
function-name lookup for a command word containing a slash, so hardening to
absolute-path invocation (security-002) made the pre-existing `dscl()`/`id()`
shell-function mocks in `test/unit/ai_sandbox_spec.sh` permanently unable to
intercept those calls — this is inherent to the fix, not a testing gap that
could be closed with more mock plumbing. The affected cases were adapted to
exercise the real system `/usr/bin/dscl`/`/usr/bin/id` (present on this
macOS-first project's target platform) against the real current-user
canonical home instead of mocked output:
- same-home / different-home cases (Requirement 3a) — retained, now against
  the real canonical home.
- two new path-alias cases (Requirement 3b) — trailing slash and a symlinked
  alias, both must now report "not different" post-fix.
- the old "mocked `dscl` returns nothing" fail-soft case (Requirement 3c)
  could not be preserved verbatim (a mocked `dscl()` function can no longer
  intercept `/usr/bin/dscl`, and the real `id -un`/`dscl` pair on a working
  macOS account cannot be forced to fail deterministically from a test). The
  fail-soft *behavior class* it exercised ("comparison can't be made ⇒ fail
  soft, return 1") remains covered by two other deterministic cases instead:
  the pre-existing non-macOS-host case (never reaches `dscl`/`id`) and a new
  case added for Requirement 1 (`$HOME` pointing at a nonexistent directory,
  which fails canonicalization).

**Validation:**
- `make lint` — passed, clean.
- `make test.unit` — 373 examples, 7 failures; all 7 failures are the
  documented pre-existing, unrelated dispatch-command failures (see
  `plan/followups.yaml`, id `TJDw`); no regressions. All 6
  `home_differs_from_canonical_system_home()` cases and all 4 `do_status()`
  mount-aware-skip cases pass.
- Manual/local confirmation (per this task's Validation section): sourced
  the built `bin/ai-sandbox.sh` directly and called the hardened function —
  the real, unstaged `$HOME` reports "not different" (exit 1, real hazard
  check still fires); a staged fixture `$HOME` (fresh `mktemp -d`) reports
  "different" (exit 0, skip still fires); a trailing-slash alias of the real
  `$HOME` also correctly reports "not different" (exit 1), confirming the
  canonicalization fix.

**Files touched:** `src/utils.sh`, `test/unit/ai_sandbox_spec.sh` (plus this
task document). `docs/architecture.md` was left unchanged — its existing
"Mount-aware `--test-check`" section describes the function's overall
anti-spoofing property at a level that remains accurate post-fix; it doesn't
describe the raw-string-comparison or bare-name-invocation implementation
details this task corrected.

## Metadata

architectural_impact: false
