# Design And Validate Signal-Forwarding Mechanics

## Purpose and scope

Empirically settle the host-side wrapper mechanics for signal forwarding and fix the shim contract
that tasks 003 and 004 build against. Produce a short design note at
`plan/notes/exec-signal-forwarding-design.md`.

**Explicitly out of scope** (already established, do not re-derive):
`docker exec` has no signal proxy (unlike `docker run --sig-proxy`, default on) — confirmed in
[source-survey-of-the-six-gaps.md](../notes/source-survey-of-the-six-gaps.md) "Gap 2". Signal
delivery must happen **inside** the container; a host-only trap-and-re-raise design cannot work.
A pid-recording shim inside the container is the correct shape — not in question.

## Requirements

Resolve each of the following empirically, against a real container, not by inference:

1. **Backgrounded stdin.** Bash redirects an asynchronous list's stdin from `/dev/null` when job
   control is off, which would break every interactive `user-exec` if the host wrapper backgrounds
   the `docker compose exec` call naively. Verify that `exec 3<&0` plus `cmd <&3 &` (or an
   equivalent) actually preserves the interactive PTY path.
2. **Exit-status fidelity under `wait`.** `wait` returns `128+sig` when a trap fires; a second
   `wait` on the same pid is needed to obtain the child's real status. Verify against the full
   matrix that must not regress: `0, 1, 7, 42, 255, 127, 130, 137`.
3. **SIGINT double-delivery under a PTY.** Under a PTY, a Ctrl-C at the terminal already delivers
   SIGINT in-band through the PTY to the container's foreground process group (the existing,
   correctly-working path) AND delivers SIGINT to the host launcher's process group. If the host
   trap then *also* forwards SIGINT out-of-band via `docker exec ... kill`, one Ctrl-C becomes two
   deliveries — a user-visible regression for a process (Claude Code being the motivating case)
   where SIGINT means "cancel current operation," not "exit." **Resolve this**, most likely by
   gating out-of-band SIGINT forwarding on the absence of a TTY on stdin, while forwarding
   SIGTERM/SIGHUP/SIGQUIT unconditionally. If both requirements (forward SIGINT when needed; never
   double-deliver in the PTY case) cannot be fully satisfied simultaneously, state the tradeoff
   explicitly in the design note rather than resolving it silently.
4. **Shim contract**, consumed by tasks 003 and 004: the shim's path and name; how the host passes
   the per-invocation pid-file token to it (argv position vs. env var); the tmpfs mount point and
   mode (must be writable by both `${HOST_USER}` for `user-exec` and root for `root-exec` — note
   the `mode=0755` precedent in `docker/docker-compose.isolate-config.yaml` is **not** sufficient;
   `mode=1777` is the likely answer); the pid-file write/cleanup lifecycle; and a bounded-retry
   policy for a signal arriving before the shim has written its pid.
5. **Delivery semantics.** Whether `docker exec -u root <ctr> kill -<sig> <pid>` should target the
   pid or the process group, and the added latency of a second `docker exec` per signal delivered.
6. **Stale-container fallback strategy.** The shim ships via `docker/Dockerfile.base`, but
   `user-exec` does not recreate containers (`is_build_stale` only gates `start`/`enter`/`build`).
   A container still running from a pre-shim image would make every `user-exec` fail (126/127, a
   missing shim path) with no graceful fallback. Decide the detection shape (pre-probe vs.
   exit-code sniffing) and cost, and require that tasks 003/004 degrade gracefully — fall back to
   today's direct exec with a warning suggesting a rebuild — rather than hard-failing. This is the
   single most likely way this phase could break a working setup on upgrade.

## Validation

- Every conclusion above is backed by a probe against a real running container, recorded in
  `plan/notes/exec-signal-forwarding-design.md` with the exact commands and observed output.
- The design note gives tasks 003 and 004 an unambiguous, settled contract — no open questions
  deferred to them.

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- [Source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md) ("Gap 2")

## Metadata

architectural_impact: true
