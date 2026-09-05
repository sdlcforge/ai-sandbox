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
