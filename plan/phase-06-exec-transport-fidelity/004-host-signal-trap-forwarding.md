# Trap And Forward Signals In The Host Exec Path

## Purpose and scope

The host-side half of signal forwarding, in the `user-exec`/`root-exec` dispatch arms of
`src/index.sh` (lines ~643-647). Today, SIGINT delivered to the host `ai-sandbox` process while a
`user-exec` is running is silently swallowed (the in-container process keeps running); SIGTERM
kills the host wrapper but orphans the in-container process (parent becomes pid 0). This task makes
`ai-sandbox` safely supervisable: signalling the host process reaches the container process, and the
host process waits for and propagates the real exit outcome.

Depends on task 001 (design), task 002 (hard — both edit the same `src/index.sh` lines), and task
003 (soft — the shim's *contract* is enough to code and unit-test against; real-image validation is
task 005's job).

## Requirements

- Generate a per-invocation pid-file token (per task 001's contract) and invoke the inner command
  through task 003's shim, so its pid lands in a location this task can read.
- Background the `docker compose exec` call with explicit stdin preservation (per task 001's
  resolved backgrounded-stdin mechanics — do not improvise this independently).
- Install traps for SIGINT and SIGTERM (plus SIGHUP/SIGQUIT if task 001 concluded they should be
  forwarded unconditionally) that read the pid file and deliver the signal into the container via
  `docker compose exec -u root ... kill` (or the delivery form task 001 settled on).
- Implement task 001's SIGINT/TTY rule exactly (most likely: gate out-of-band SIGINT forwarding on
  the absence of a TTY on stdin, to avoid double-delivering Ctrl-C under a PTY where the in-band PTY
  path already works).
- **Wait for the in-container process to actually exit** before the host wrapper exits — do not
  return control out from under a still-running container process.
- Propagate the real exit status, including signal-derived codes (a trap-interrupted `wait` returns
  `128+sig`; a second `wait` on the same pid is needed for the child's real status, per task 001).
- Clean up the pid file on exit (normal and signal-driven).
- Implement task 001's stale-container fallback: when the shim is absent from a running container
  (a pre-shim image), degrade gracefully to today's direct-exec behavior with a warning suggesting a
  rebuild — never hard-fail.
- **Update the existing unit assertions in `test/unit/ai_sandbox_spec.sh`** that match the literal
  forwarded argv verbatim — specifically `'ai-sandbox echo hi'` (around line 3910) and
  `'exec -u root ai-sandbox echo hi'` (around line 3917) — which will no longer match once the shim
  token is interposed in the exec'd command line. Re-express them so they still prove the caller's
  argv is forwarded unmodified, just now *after* the shim token, rather than deleting the coverage.
- Document the host-side trap/wait contract in `docs/architecture.md`.

## Validation

- `make test.unit` and `make lint` pass, including the re-expressed assertions above.
- The full exit-status regression matrix `0, 1, 7, 42, 255, 127, 130, 137` still passes.
- Manual confirmation against a real container (or via task 005's integration coverage) that SIGINT
  and SIGTERM both correctly reach and terminate the in-container process, with no orphan left
  behind and no double-delivery of Ctrl-C under a PTY.

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- Task 001's design note (`../notes/exec-signal-forwarding-design.md`, once written)
- [user-exec interactive verification](../notes/user-exec-interactive-verification.md) (Q3: the
  original signal-handling defect evidence)

## Metadata

architectural_impact: true
