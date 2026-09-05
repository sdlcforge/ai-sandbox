# Harden The Exec Signal Pid-File Rendezvous

## Purpose and scope

Phase 6's phase-boundary security review (dispatched by the manager against the phase's cumulative
diff, `review-changes-security` in escalated/full mode) found a real gap in the pid-file rendezvous
mechanism tasks 003 (in-container shim) and 004 (host-side signal forwarding) built: the tmpfs pid
directory (`/run/ai-sandbox/exec-pids`, mode `1777`) is world-writable inside the container, and
both the write side (the shim recording its own pid) and the read side (the host's `-u root`
signal-delivery and 126/127-backstop helper) trust the pid-file's path and content with no binding
to the specific invocation that created it. Two concrete, independent gaps were identified:

1. **No invocation binding (major, high confidence).** Any co-resident process sharing the exec
   session's UID inside the container can overwrite an already-created pid file's content with an
   attacker-chosen numeric value — ordinary same-owner file-write permission, no race required. The
   next signal (an operator's Ctrl-C, a supervisor's SIGTERM) is then delivered by the
   root-privileged helper to `kill -sig -<attacker-chosen-pgid>` instead of the intended target,
   defeating the "targets a specific recorded pid's process group, not an open-ended root shell"
   scoping the design relies on.
2. **No symlink/TOCTOU protection (major, medium confidence).** The shim's pid-file write
   (`printf ... > "${_pid_file}"`) follows symlinks and will create-or-truncate whatever a
   pre-existing symlink at that path resolves to; the path has only ~15 bits of entropy
   (`${RANDOM}`) plus an observable epoch-seconds component. For `root-exec`, the shim itself runs
   as root, so a pre-placed symlink turns the write into a root-privileged overwrite of an
   attacker-chosen file. Independent of the write side, the always-`-u root` delivery/backstop
   helper `read`s and `test -e`s the same path as root for every forwarded session (user-exec
   included), so the same class of pre-placed symlink induces a root-privileged open/read of an
   arbitrary file, gated only by the numeric-content check on the result.

A third, minor finding from the same review: `forward_exec_signal()` silently swallows the
in-container helper's exit codes 3 (malformed/tampered pid-file content — the exact symptom either
gap above would produce) and 4 (nothing alive to signal), so a signal that silently failed to reach
its target — whether from tampering or a benign race — is indistinguishable from success to the
operator.

This task closes all three gaps in the already-shipped mechanism from tasks 003/004. It does not
revisit the phase's other settled contract points (delivery targets the process group, `-u root` is
used uniformly for both `user-exec`/`root-exec`, the shim's byte-exact argv passthrough) — those are
architecture-conformant and out of scope here.

## Inputs

- `docker/rootfs/usr/local/bin/sandbox-exec-shim` — the in-container shim; owns the write side
  (`new_exec_pid_file()`'s path is passed in via `AI_SANDBOX_EXEC_PID_FILE`, but the shim itself
  performs the write).
- `src/utils.sh` — `new_exec_pid_file()` (constructs the pid-file path), `AI_SANDBOX_EXEC_SIGNAL_HELPER`
  (the `-u root` in-container script constant `forward_exec_signal()` execs via
  `docker compose exec -T -u root`), and `forward_exec_signal()` itself (the exit-code handling to
  extend for gap 3).
- `plan/notes/exec-signal-forwarding-design.md` — the settled design contract from task 001. This
  task extends that contract; update the note's own lifecycle/security-reasoning section to record
  the hardening and why it's needed, so a future reader sees the invocation-binding and
  symlink-safety properties as part of the normative contract, not an undocumented add-on.
- `docs/architecture.md`'s "In-container exec signal shim" and "Host-side exec signal forwarding"
  sections (added by tasks 003/004) — update to state the hardened contract.
- The full phase-review security finding detail (`security-001`, `security-002`, `security-003`)
  is reproduced above in full; do not re-derive the threat model independently, but do verify it
  empirically against a real container before relying on it.

## Requirements

1. **Bind pid-file authority to the invocation (closes gap 1).** Have the shim additionally record
   something that lets the delivery/backstop helper verify the recorded pid is *the same process
   the shim actually recorded* — not merely a plausible-looking number. The recommended approach:
   read the process's start time (e.g. from `/proc/$$/stat` or equivalent) at record time and store
   it alongside the pid (e.g. `<pid> <start-time>` in the pid file, or a second file), then have the
   delivery/backstop helper re-read `/proc/<pid>/stat`'s start time at signal time and refuse to
   act if it doesn't match what was recorded. A same-UID process overwriting the pid file with a
   plausible-looking `<pid> <start-time>` pair for a process it does not control is significantly
   harder than overwriting a bare pid, closing the practical attack this finding describes. If
   `/proc` start-time comparison proves impractical in the shim's minimal `#!/bin/sh` environment,
   propose and implement an equivalent invocation-binding mechanism and document why the chosen
   approach is at least as strong — this is a design decision for the implementer to make and
   justify, not to skip.
2. **Harden both the write and read sides against a pre-existing directory entry at the target path
   (closes gap 2).** On the write side (the shim), use a symlink-safe write mode (e.g. `set -C`
   /noclobber, or an equivalent `O_EXCL`-style guard available in POSIX `sh`) so the write fails
   loudly if anything — including a symlink — already occupies the path, rather than following it.
   On the read side (the `-u root` delivery/backstop helper in `src/utils.sh`), explicitly check
   that the target path is a plain regular file and not a symlink (e.g. `[ -L "$f" ]` guard) before
   reading or `test -e`-ing its content, and treat a symlink at that path as a hard failure distinct
   from "pid file not yet written."
3. **Surface tampering/failure distinctly rather than swallowing it (closes gap 3).** In
   `forward_exec_signal()` (`src/utils.sh`), give the in-container helper's exit code 3 (invalid/
   tampered pid-file content) its own operator-visible warning, distinct from the existing exit 5
   (pid file never appeared) case, so a delivery that failed due to tampering — or the new
   invocation-binding mismatch from Requirement 1 — is visible rather than silently treated the
   same as a normal race. Exit 4 (nothing alive to signal) may remain silent per the existing
   design, since that is a legitimate "process already exited" outcome, not a failure.
4. **Preserve every existing behavior tasks 003/004/005 established.** The happy path (signal
   delivered exactly once, no orphans, correct exit-status propagation, the pre-shim direct-exec
   fallback, the 126/127 backstop) must continue to work exactly as before — this task adds
   verification, not new failure modes on the common path. Re-run task 005's full signal-scenario
   grid (or equivalent coverage) against your hardened implementation.
5. **New test coverage for the hardening itself**, at both the unit level (mirroring the existing
   "exec signal forwarding (host side)" describe block in `test/unit/ai_sandbox_spec.sh`) and, where
   practical against a real container, the integration level (`test/integration/exec_transport_spec.sh`
   or a new spec): at minimum, a case demonstrating that an attacker-overwritten pid file (wrong pid,
   or a pid with a mismatched/absent start-time binding) is detected and refused rather than acted
   on, and a case demonstrating that a symlink pre-placed at the pid-file path is rejected on both
   the write and read sides rather than followed.

## Validation

- `make build`, `make lint`, and `make test.unit` all pass, with no new failures beyond the
  documented, already-tracked pre-existing baseline (see followup `Trit` in `plan/followups.yaml`
  for what that baseline looks like — confirm your change doesn't add to it).
- `make test.integration` (or a targeted subset) passes for the new and existing exec-transport
  specs, run against a real, live container — this mechanism is exactly the kind of thing a stubbed
  `docker` cannot prove.
- The new tampering/symlink test cases (Requirement 5) fail against the pre-hardening code (a quick
  check-out-base-commit comparison, without using `git stash` inside this worktree — see the
  project's own git-stash-in-worktree prohibition) and pass against your change, demonstrating they
  actually exercise the fix rather than passing vacuously.
- `plan/notes/exec-signal-forwarding-design.md` and `docs/architecture.md`'s two exec-signal
  sections are updated to state the hardened contract, so a future reader sees this as part of the
  normative design rather than an undocumented patch.
- **Report deliverable:** state plainly, in the task's completion report, exactly what invocation-
  binding and symlink-protection mechanism was chosen, why it was judged sufficient against the
  threat this task closes, and any residual risk that remains (matching the design note's existing
  practice of documenting residual risks explicitly rather than silently assuming them away).

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- [Exec signal forwarding design note](../notes/exec-signal-forwarding-design.md)
- [Task 001 — signal-forwarding design spike](001-signal-forwarding-design-spike.md)
- [Task 003 — container exec signal shim](003-container-exec-signal-shim.md)
- [Task 004 — host signal trap forwarding](004-host-signal-trap-forwarding.md)
