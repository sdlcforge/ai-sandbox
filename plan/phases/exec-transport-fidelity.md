# Exec Transport Fidelity

## Purpose and scope

Phase 6 of the federated `flow-claude-ai-sandbox` plan. It makes `ai-sandbox`'s exec path a
faithful transport for a *supervised, interactive* process rather than a fire-and-forget one.
Two defects are in scope, folded into one phase because both live in the same `docker compose
exec` invocations and fixing them separately would rewrite the same lines twice: signals delivered
to the host `ai-sandbox` process are not forwarded to the in-container process, and the caller's
`TERM` is not passed through.

It follows phase 5 so that the argv boundary is already settled before this phase changes how the
resulting argv is executed.

## Goals

**Signal forwarding.** A caller that starts `ai-sandbox <name> user-exec …` and later signals that
process must get the behavior a caller expects of any well-behaved wrapper:

- SIGINT and SIGTERM delivered to the host `ai-sandbox` process reach the in-container process.
  Today SIGINT is silently swallowed indefinitely (the wrapper survives, the container process is
  untouched) and SIGTERM kills the wrapper while leaving the in-container process running as an
  orphan reparented to pid 1 — both confirmed empirically, with and without a PTY, and for a
  whole-process-group SIGINT.
- The wrapper then **waits** for the in-container process to actually exit, rather than exiting out
  from under it.
- The in-container process's real exit status is propagated, including signal-derived codes.
  Exit-status propagation is already completely correct today (`0`, `1`, `7`, `42`, `255`, `127`,
  `130`, `137` all verified) and must not regress — moving from a foreground child to
  background-plus-`wait` is exactly where that is easy to break.
- The in-band PTY Ctrl-C path, which already works correctly, is unaffected.

Two constraints shape the mechanism and should be treated as established rather than rediscovered:
`docker exec` has no `--sig-proxy` equivalent, so re-raising a signal on the client side cannot
work — delivery has to happen *inside* the container; and the in-container pid is not reliably
discoverable from outside, so the robust shape is a small shim baked into the image that records
its own pid and then `exec`s the caller's argv unmodified (preserving phase 5's opacity
guarantee), with the host-side trap delivering the signal against that recorded pid.

**`TERM` forwarding.** The container currently always sees Docker's default `TERM=xterm` (8
colours) regardless of the caller's real terminal, because `TERM` is set nowhere in the image, the
compose files, or the launcher. Forward the caller's `TERM` when it is set, by default, with no
flag required. The fix must cover `start_shell()` (`src/utils.sh`), which backs the interactive
`enter`/`attach` verbs and has the identical omission, not only `user-exec`/`root-exec` — a
`TERM`-forwarding feature that leaves the most visible interactive path at 8 colours would be a
half fix.

Whether to add a general caller-controlled environment passthrough (`-e`/`--env`) alongside the
automatic `TERM` default is a design choice for this phase; if added, it is an `ai-sandbox` flag
and therefore lives *before* the forwarding verb under phase 5's grammar.

## Inputs

- Phase 5's completed argv boundary — this phase must not reintroduce flag scanning after the verb,
  and the shim it introduces must forward argv unmodified.
- `src/index.sh` lines 643–647 — the `user-exec` / `root-exec` dispatch arms, currently
  un-`exec`'d, un-trapped foreground `docker compose exec` calls.
- `src/utils.sh` `start_shell()` (lines ~70–85) — the `enter`/`attach` exec call, for `TERM`.
- `docker/Dockerfile.base` and `docker/rootfs/` — where a signal-forwarding shim would be baked in
  and where a tmpfs path for the per-invocation pid file would be declared.
- `docker/docker-compose.yaml`'s `ai-sandbox` service `environment:` block — the existing
  precedent for host-derived variables reaching the container.
- The empirical baseline for every claim above: `user-exec-interactive-verification.md` Q1
  (TTY/size/SIGWINCH/raw-mode/alternate-screen all already correct; `TERM` not forwarded), Q2
  (exit-status propagation already correct), and Q3 (the four signal cases) in the `flow` plan
  worktree.

## Outputs

- `user-exec` and `root-exec` that trap SIGINT/SIGTERM (and, by the same mechanism, SIGHUP/SIGQUIT
  where it makes sense), forward to the in-container process, wait for its exit, and exit with its
  status.
- A `TERM` that matches the caller's on all four exec-shaped verbs (`user-exec`, `root-exec`,
  `enter`, `attach`), degrading silently to today's behavior when the caller has no `TERM` set.
- Whatever in-image support the signal design needs (shim binary or script, its tmpfs mount, its
  Dockerfile layer), documented in `docs/architecture.md` alongside the other `cont-init.d` /
  rootfs mechanisms.
- Integration coverage that actually signals a running `user-exec` and asserts the in-container
  process is gone and the exit status is right — the failure mode being fixed is invisible to a
  unit test.
- **For the `flow` side:** `flow-claude` may supervise a sandboxed session by signalling the
  `ai-sandbox` process directly, and no longer needs the documented workaround of driving `0x03`
  down the PTY or issuing a compensating `user-exec pkill` / `stop`. It also no longer needs to
  set `TERM` inside its own payload string.
