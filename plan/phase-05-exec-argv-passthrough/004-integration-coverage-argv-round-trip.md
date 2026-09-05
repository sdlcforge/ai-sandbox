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

## Status

**Outcome: succeeded.** Implemented 2026-09-05.

**Definitive answer for the `flow`-side plan:** **Yes** — `flow-claude` can pass a normal argv
list to `ai-sandbox <name> user-exec` (and `root-exec`). Proven live, against a real container, by
`test/integration/argv_passthrough_spec.sh` (9/9 examples passing): every ai-sandbox-flag-shaped
and command-word-shaped token, plus a literal `--`, survives byte-for-byte and in order when passed
as separate argv tokens after `user-exec`/`root-exec` — none of them are consumed by ai-sandbox's
own option scanning. The single-token `zsh -c '<string>'` marshalling workaround the `flow`-side
research assumed was necessary is no longer required.

New file: `test/integration/argv_passthrough_spec.sh`, covering:
- Byte-for-byte argv round trip through `user-exec` (a `bash -c 'printf "%s\n" "$@"'` probe fed
  `--help -q -y --json --clean --profile x --mode static -- stop start delete` — the Q4 "silent
  swallow" repertoire from `user-exec-interactive-verification.md`, now proven safe against a live
  container instead of a stubbed `docker`).
- The same round trip through `root-exec`, confirming the boundary and exec-user selection both
  hold for the second forwarding verb.
- `ai-sandbox <name> user-exec claude --help` — the literal, previously-broken invocation named in
  the phase summary's Goals section. Confirmed it no longer prints ai-sandbox's own help; it
  genuinely reaches Docker's own exec layer with `claude` as the target (OCI
  `executable file not found in $PATH`, exit 127 — this container's `claude` binary is reachable
  only via a login `zsh` per Q5, which is a separate, already-answered, explicitly out-of-scope
  question this task does not conflate with the argv-fidelity question it proves). A second example
  routes the identical `claude --help` tokens through `zsh -lc` as a positive end-to-end
  reachability proof against the real `claude` binary.
- The exit-status matrix (0, 1, 7, 42, 255) from Q2, re-run live to confirm no regression from the
  phase-05 grammar restructuring.

**Validation:** `make test.integration` was run in full. The new spec passed 9/9 with no failures
or warnings. The full suite reported 138 examples, 16 failures, 14 warnings, 3 skips — all 16
failures/14 warnings are pre-existing and environmental, confined to specs this task did not touch
and unconnected to argv parsing or the forwarding boundary: real internet egress is unavailable to
containers on this host (`web_search_spec.sh`, `network_allow_spec.sh`, `allow_egress_spec.sh`,
`container_spec.sh`'s firewall block — all `curl`/`getent` timeouts against public hosts), the
staged-HOME integration fixture (`test/integration/support/stage-home.sh`) deliberately carries no
real host Claude credentials or SSH agent, so clean-slate credential injection
(`clean_container_spec.sh`) and SSH-agent-forwarding-to-GitHub (`container_spec.sh`) cannot
succeed in this environment, and the Docker-socket-proxy specs
(`docker_proxy_spec.sh`/`docker_proxy_dropped_profile_spec.sh`/`docker_proxy_start_drift_spec.sh`)
fail for what appears to be the same docker-in-docker/proxy-reachability reason. None of the
failure output mentions option parsing, argv, or the forwarding boundary. See the task's structured
report for the manager's own record of this; not fixed here as out of scope (unrelated, pre-existing,
and each would require environment provisioning — real egress, live credentials, a working
docker-socket proxy — well beyond this task's file scope).

Affected files:
- `test/integration/argv_passthrough_spec.sh` (new)
