# Integration Coverage For Exec Transport Fidelity

## Purpose and scope

The failure mode this phase fixes (orphaned in-container processes, swallowed SIGINT, wrong `TERM`)
is invisible to a unit test stubbing `docker`. This task proves the phase against a real container,
and is the task that actually validates tasks 002, 003, and 004 landed correctly together.

## Requirements

New spec under `test/integration/`, following existing conventions there (the staged-`HOME` support
harness used by the repo's other integration specs). Must cover:

- Start a long-running `user-exec`, signal the host `ai-sandbox` process with SIGINT, and assert
  **both** that the in-container process is actually gone (not orphaned onto pid 1 — the previously
  confirmed SIGTERM failure mode) and that the wrapper exits with the correct status.
- The same for SIGTERM.
- The whole-process-group SIGINT case.
- Both the with-PTY and without-PTY cases.
- The exit-status regression matrix that is correct today and must not regress:
  `0, 1, 7, 42, 255, 127, 130, 137`.
- `TERM` forwarding assertions across all four exec-shaped verbs (`user-exec`, `root-exec`, `enter`,
  `attach`), including the unset-`TERM` degradation case.
- Signal-timing flakiness: poll with a bounded timeout rather than sleeping a fixed interval when
  waiting for the in-container process to exit.

`make test.integration` is gated by `./bin/ai-sandbox.sh status --test-check` — confirm the new spec
respects that preflight.

## Validation

- `make test.integration` passes, including the new spec, with no flaky signal-timing failures
  across repeated runs.
- Every assertion above is exercised against a real running container — no stubbed `docker`.

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- [user-exec interactive verification](../notes/user-exec-interactive-verification.md) (the original
  empirical findings this phase fixes)
