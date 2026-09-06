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

## Status

**succeeded** — 2026-09-05.

Implementation:

- `test/integration/exec_transport_spec.sh` — new spec, 20 examples, following
  `argv_passthrough_spec.sh`'s conventions (per-run-unique `unique_instance_name`
  instance, static mode, one `BeforeAll` create / `AfterAll` delete pair shared by
  every example). Three `Describe` blocks: the six-scenario signal grid, the
  eight-value exit-status matrix, and TERM forwarding across all four exec-shaped
  verbs plus the unset-`TERM` degradation case at both `term_forward_args()` call
  sites (`forward_exec()` and `start_shell()`).
- `test/integration/support/exec-signal-probe.sh` — new standalone harness that
  runs one signal scenario and reports it as `KEY=VALUE` lines. Standalone
  (the `stage-home.sh` precedent) rather than a sourced library (the
  `unique-instance-name.sh` precedent) specifically because the scenarios require
  `set -m` in the launching shell, which must not leak into the ShellSpec process.

Validation, all against a real, live container — no stubbed `docker`:

- `make test.integration` — 158 examples, 16 failures, 14 warnings, 3 skips. All
  16 failures and 14 warnings are pre-existing and unrelated (network-egress,
  firewall, docker-proxy, and clean-slate-credential specs). Confirmed by a
  same-tree control run of the identical suite with this task's new spec excluded:
  138 examples, **the same** 16 failures / 14 warnings / 3 skips, in the same
  files. The new spec contributes 20 examples and zero failures or warnings.
- `test/integration/exec_transport_spec.sh` alone — 20 examples, 0 failures, on
  five consecutive runs (~22 s each), no signal-timing flakiness.
- `make lint` — clean, including both new files (`SDLC_INTEGRATION_SHELL_TEST_FILES`
  and the shellcheck file list pick them up automatically).
- The `status --test-check` preflight (`detail --test-check` in
  `make/60-test.integration-bash.mk`) passed and gated the run as designed; the new
  spec starts no host-side `claude` or plugin-worker process and needs no bypass.

Observed values, for the record — every signal scenario delivered exactly once,
propagated the real status, and left zero live or `<defunct>` processes in the
in-container process group:

| Transport | Signal | Target | Wrapper exit | In-container group survivors |
| --- | --- | --- | --- | --- |
| no PTY | INT | wrapper pid | 130 | 0 |
| no PTY | TERM | wrapper pid | 143 | 0 |
| no PTY | INT | process group | 130 | 0 |
| PTY | INT | wrapper pid | 130 | 0 |
| PTY | TERM | wrapper pid | 143 | 0 |
| PTY | INT | process group | 130 | 0 |

Exit-status matrix `0, 1, 7, 42, 255, 127, 130, 137` all propagate unchanged, with
`130`/`137` as real in-container signal deaths (not `exit 130`) and `127` from a
genuinely missing command — which does **not** trip the stale-container backstop,
asserted directly.

Decisions taken within the task's scope:

- **Survivor accounting is by in-container process group, not by grepping the
  marker.** The forked `sleep 300` does not carry the marker in its own argv, so a
  marker grep would have missed exactly the orphan this phase eliminates. An
  orphaned process keeps its process group when it is reparented onto pid 1, and a
  `<defunct>` entry keeps it too, so the group census catches both a leaked child
  and a reaping failure. `PRE_FORKED_CHILD` asserts the fork actually happened, so
  a scenario that silently degraded to a single-process command cannot pass by
  accident.
- **PTY allocation uses BSD `script -q /dev/null <cmd>`** rather than a Python
  `pty.fork()` harness like task 001's spike: it adds no language dependency,
  propagates the child's exit status (verified), and `exec`ing the CLI from
  `script`'s `bash -c` makes `script`'s direct child *be* the `ai-sandbox` wrapper
  and the session/process-group leader of the PTY session. util-linux's
  incompatible `script` argument order is not handled (macOS-first, per
  `CLAUDE.md`); a `script` that cannot allocate a PTY is reported as a harness
  failure rather than silently downgrading the scenario.
- **The bounded `wait` on the wrapper is watchdogged.** Without it a forwarding
  regression would block for the full 300 s `sleep` instead of failing an
  assertion. A flag file distinguishes "the watchdog fired" from a genuine
  SIGKILL death, and the watchdog subshell clears the inherited `EXIT` trap so it
  cannot delete the very state the parent is about to read.

All three of task 001's harness constraints are honored and, where observable,
asserted rather than assumed: `set -m` in the launching shell (`JOB_CONTROL=on`),
the wrapper actually being a process-group leader
(`WRAPPER_IS_PGRP_LEADER=yes`, true in both transports), and no assertion of any
exit disposition for a forwarded SIGQUIT or SIGHUP. A manual SIGQUIT control run
reproduced the note's finding exactly (wrapper exit `0`, the `sleep` child dead,
no orphan), confirming the harness discriminates rather than always reporting the
happy path.

Task 004's re-expressed `claude --help` assertion in
`test/integration/argv_passthrough_spec.sh` — which it could not verify against a
live container — **passes on the first real-container run** (that spec: 9 examples,
0 failures) and needed no change.
