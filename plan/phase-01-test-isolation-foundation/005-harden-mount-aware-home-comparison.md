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

## Metadata

architectural_impact: false
