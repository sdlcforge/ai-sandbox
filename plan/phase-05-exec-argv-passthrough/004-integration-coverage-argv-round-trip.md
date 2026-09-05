# Integration Coverage For The End-To-End Argv Round Trip

## Purpose and scope

Integration coverage under `test/integration/` proving the argv passthrough round-trip against a
**live container**, so the guarantee task 002/003 established at the parser level is also proven
end-to-end, not merely asserted by a unit test stubbing `docker`.

This task produces the single most consequential deliverable for the federated `flow`-side plan:
a definitive, empirically-demonstrated answer to whether `flow-claude` can hand
`ai-sandbox <name> user-exec` a normal argv list (rather than the fragile single-token
`zsh -c '<string>'` marshalling workaround the `flow`-side research assumed was necessary).

## Requirements

- New integration spec under `test/integration/`, following existing conventions there.
- Use an argv-echo probe inside the container to assert token-for-token fidelity end-to-end.
- Cover `ai-sandbox <name> user-exec claude --help` actually reaching `claude` (a real,
  previously-broken case per the phase's motivating evidence).
- Confirm exit-status propagation does not regress (the existing `0, 1, 7, 42, 255` matrix from
  [user-exec-interactive-verification.md](../notes/user-exec-interactive-verification.md) Q2 stays
  correct).
- Respect the `make test.integration` staged-`HOME` preflight documented in `AGENTS.md`/`CLAUDE.md`.
- **Explicitly out of scope:** whether the inner command still needs `zsh` for `PATH` resolution
  reasons — that is a separate, already-answered question (per
  [user-exec-interactive-verification.md](../notes/user-exec-interactive-verification.md) Q5) and
  must not be conflated with the argv-fidelity question this task proves.

## Validation

- `make test.integration` passes, including the new spec.
- The spec's own assertions constitute the proof — no separate manual verification needed.
- **Report deliverable:** state plainly, in the task's completion report, the definitive yes/no on
  whether `flow-claude` can pass a normal argv list to `ai-sandbox <name> user-exec`, backed by the
  passing integration test. This is the artifact the `flow`-side plan is blocked on.

## References

- [Phase summary](../phases/exec-argv-passthrough.md)
- [user-exec interactive verification](../notes/user-exec-interactive-verification.md)
