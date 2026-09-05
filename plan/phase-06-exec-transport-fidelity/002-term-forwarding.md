# Forward Caller TERM On All Exec-Shaped Verbs

## Purpose and scope

Forward the caller's real `TERM` (when set) into the container by default, on all four exec-shaped
verbs, with no new flag. Today the container always sees Docker's default (`TERM=xterm`, 8-colour)
regardless of the caller's actual terminal capabilities.

Four call sites, all currently omitting `TERM`:

- `src/index.sh` lines ~643-647 — the `user-exec` and `root-exec` dispatch arms.
- `src/utils.sh`'s `start_shell()` (lines ~70-85) — backs `enter` (via
  `run_enter_shell_if_requested`, `src/index.sh:635`), `attach` (`src/index.sh:638`), and
  `src/create.sh:73`. One edit here covers all three.

## Requirements

- Add a small shared helper (in `src/utils.sh`) that emits `-e "TERM=${TERM}"` when `TERM` is
  non-empty, and emits nothing when it is unset — degrading silently to today's `TERM=xterm`
  default, never erroring.
- Apply the helper at both call sites above so all four exec-shaped verbs (`user-exec`,
  `root-exec`, `enter`, `attach`) forward `TERM` consistently.
- **Bash 3.2 constraint:** macOS system bash under `set -u` throws on `"${arr[@]}"` for an empty
  array. Use the `"${arr[@]+"${arr[@]}"}"` idiom already established in this codebase (see
  `src/index.sh:645`) wherever the helper's output is spliced into an array.
- The `-e` flag must precede the `ai-sandbox` service name in the constructed command.
- `make lint` (shellcheck) must pass.

## Validation

- Unit coverage in `test/unit/ai_sandbox_spec.sh`, extending the existing "command dispatch:
  exec/passthrough branches" describe block (around line 3836, which already stubs `docker` on
  `PATH` and logs argv to a file): assert `TERM`-present and `TERM`-unset cases for all four verbs.
- `make test.unit` and `make lint` pass.
- No regression to the existing exec-dispatch assertions in that describe block (task 004, in the
  same phase, also touches these lines — coordinate to avoid re-breaking each other's edits; this
  task is sequenced before task 004 specifically to avoid concurrent edits to the same lines).

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- [Source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md)

## Status

Implementation outcome: **succeeded**. Date: 2026-09-05.

Added `term_forward_args()` in `src/utils.sh`, a shared helper that sets the global
`TERM_FORWARD_ARGS` array to `(-e "TERM=${TERM}")` when `TERM` is non-empty, and leaves it empty
otherwise (a bash-3.2-safe array-output pattern, since this codebase targets macOS system bash
which has no nameref support). Applied at both call sites named in `## Purpose and scope`:
`src/index.sh`'s `user-exec`/`root-exec` dispatch arm, and `src/utils.sh`'s `start_shell()`
(covering `enter`, `attach`, and `src/create.sh:73`'s post-create shell). Both splice the helper's
output with the codebase's established `"${arr[@]+"${arr[@]}"}"` idiom, and `-e` precedes
`ai-sandbox` in both constructed commands (verified by manual dispatch runs against a mock
`docker`, and by the unit coverage below).

Verified empirically (manual dispatch runs with a mock `docker` under `set -u`) that GNU bash
itself — including the system `/bin/bash` 3.2 this project's scripts shebang to — defaults an
*absent* `$TERM` to `dumb` at shell start-up; only an explicitly present-but-empty `TERM=` survives
as empty into a freshly exec'd script. The new full-script dispatch tests for user-exec/root-exec
use `TERM=` (exported, empty) rather than `unset TERM` for the "no TERM" case for this reason; the
direct-call tests (`term_forward_args()`, `start_shell()`) use real `unset TERM` since they run
in-process rather than across an exec boundary.

Unit coverage added in `test/unit/ai_sandbox_spec.sh`:
- New `Describe 'term_forward_args()'` block: TERM-set, TERM-unset, and TERM-set-but-empty cases.
- Extended `Describe 'start_shell()'`: TERM-set and TERM-unset cases (covers `enter`/`attach`).
- Extended `Describe 'command dispatch: exec/passthrough branches with empty ARGS...'`: TERM-set
  and TERM-unset (via empty `TERM=`) cases for `user-exec` and `root-exec`.

Deviation from the validation section's literal wording: `enter`/`attach` TERM coverage was added
to the existing `Describe 'start_shell()'` block (direct `When call start_shell`) rather than to the
`'command dispatch: exec/passthrough branches...'` full-script-dispatch block that block's own
comment documents as covering only `user-exec`/`root-exec`/generic-passthrough. Manual verification
showed that driving `enter`/`attach` through the full compiled script (as that block does) exercises
`ensure_image`/profile-resolution machinery that performs real network I/O (e.g. tool downloads),
violating that block's own stated "no network, no containers" design contract, and is unrelated to
this task's `TERM` concern. `start_shell()` is the single shared implementation backing all three of
`enter`/`attach`/`create`'s post-create shell, so this coverage is equivalent in substance.

Two pre-existing tests in the exec/passthrough dispatch block and one in `start_shell()`'s original
example needed a `TERM=`/`unset TERM` pin added, since they previously had no opinion on `TERM` and
started failing only because the ambient shell's own `TERM` (e.g. `xterm-256color` in an interactive
terminal) was, for the first time, being forwarded into the constructed command, landing between
`exec -u ...` and `ai-sandbox` and breaking their substring assertions. Pinned in scope; no other
existing exec-dispatch assertions in that describe block were affected.

Validation: `make test.unit` — 491 examples, 7 failures, identical in count and content to the
pre-existing baseline (verified via a scratch-commit/reset comparison against the unmodified
worktree) — all 7 are pre-existing, unrelated failures (an npm registry / profile-installer /
credential-recreate flow issue, not touched by this task). All 9 new examples pass; no exec-dispatch
regressions. `make lint` (shellcheck) passes clean.

Affected source files:
- `src/index.sh`
- `src/utils.sh`
- `test/unit/ai_sandbox_spec.sh`
