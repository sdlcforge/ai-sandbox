# Add In-Container Exec Signal Shim

## Purpose and scope

The image-side half of signal forwarding. Add a small shim script that records its own pid to a
per-invocation location and then `exec "$@"`s the real command — so the recorded pid *is* the final
process (no wrapper-process indirection to account for), and the caller's argv is forwarded to it
completely unmodified, preserving phase 5's opacity guarantee.

Depends on task 001's finalized shim contract (path/name, pid-token passing mechanism, tmpfs mount
point and mode, pid-file lifecycle, retry policy) — do not improvise the contract independently.

## Requirements

- Add the shim script under `docker/rootfs/usr/local/bin/` (the existing
  `docker/rootfs/usr/local/bin/sandbox-volumes` script is the shape precedent to follow for style
  and structure).
- The shim records its own `$$` to the per-invocation pid path (per task 001's contract) and then
  `exec "$@"` — never forking, so the recorded pid is authoritative for the lifetime of the command.
- Add the shim to the `chmod +x` list at `docker/Dockerfile.base:183` (currently
  `RUN chmod +x /etc/cont-init.d/* /etc/cont-finish.d/* /usr/local/bin/sandbox-volumes`). It must be
  executable by the unprivileged `${HOST_USER}`, not only root.
- Declare the pid-file tmpfs mount in the **base** `docker/docker-compose.yaml` (not a capability
  overlay) — `user-exec` must work in every composition. Follow the `tmpfs:` precedent in
  `docker/docker-compose.isolate-config.yaml:25-27` and the existing `/run/ai-sandbox/...` path
  convention, using the mount point and mode task 001 settled on.
- Document the shim, its tmpfs mount, and its Dockerfile layer in `docs/architecture.md` alongside
  the existing description of other `cont-init.d`/rootfs mechanisms.
- `make lint` (shellcheck covers `docker/`) must pass.

## Validation

- `make build` succeeds with the shim in the image.
- `make lint` passes.
- Manual/integration confirmation (exercised fully in task 005) that a command run through the shim
  behaves identically to running it directly — same stdout/stderr, same exit code, same signal
  behavior for anything not yet wired to forward signals (that wiring is task 004's job; this task
  only makes the pid recorded and reachable).

## References

- [Phase summary](../phases/exec-transport-fidelity.md)
- Task 001's design note (`../notes/exec-signal-forwarding-design.md`, once written) for the shim
  contract details.

## Status

**Outcome:** succeeded — 2026-09-05.

Implemented the image-side shim exactly per task 001's settled contract in
`plan/notes/exec-signal-forwarding-design.md`, using that note's own verified reference
implementation for the shim script verbatim (already shellcheck-clean under the version `make lint`
uses).

Changes:

- `docker/rootfs/usr/local/bin/sandbox-exec-shim` (new, `#!/bin/sh`, mode `0755`) — records `$$` to
  `${AI_SANDBOX_EXEC_PID_FILE}` (with the opportunistic >64-entry prune) and `exec "$@"`s.
- `docker/Dockerfile.base` — added the shim to the `chmod +x` list alongside `sandbox-volumes`; baked
  `mkdir -p /run/ai-sandbox/exec-pids && chmod 1777 ...` as a fallback for running the image without
  the base compose file; added `LABEL ai.sandbox.exec-shim="1"` (the stale-container fast-path
  detector called out in task 001's flagged findings for this task).
- `docker/docker-compose.yaml` — added `tmpfs: - /run/ai-sandbox/exec-pids:mode=1777` under the
  `ai-sandbox` service (base file, not a capability overlay), no `size=`.
- `docs/architecture.md` — new "In-container exec signal shim (`sandbox-exec-shim`)" subsection
  (placed alongside the other `cont-init.d`/rootfs mechanism write-ups, right before "SSH agent
  forwarding is decoupled from the host path"), covering the shim, its pid-file lifecycle/tmpfs
  mount, and the stale-container label and its inertness to `running_config_matches()`.

Validation performed (see the structured report for full detail):

- `make build` (rollup) — passed.
- `make lint` — passed; shellcheck 0.11.0 picked up the new extensionless shim automatically via
  `SDLC_EXTLESS_SHELL_FILES`, no Makefile change needed, zero findings.
- Real image build + functional check against the live Docker daemon (`ai-sandbox instances create
  <unique-name>`, then `docker inspect`/`docker exec` probes, then `ai-sandbox <name> clean`):
  confirmed the `ai.sandbox.exec-shim="1"` label reads back `1`; the shim file is `0755 root:root`;
  the tmpfs is mounted `1777` and writable by the unprivileged mirrored user; the recorded pid equals
  the shim's own `exec`'d pid (no wrapper indirection); argv passes through byte-exact including a
  literal `--` token and an embedded-space argument; exit-code passthrough (`42`) is exact; and
  `docker compose ... config` against the default (mirror + isolate-config) composition shows both
  `tmpfs:` entries present, confirming the append-not-replace behavior task 001's note relies on.

Flagged for the manager: the validation's own cleanup step (`ai-sandbox <name> clean`) removes **all**
`ai-sandbox:*` image tags host-wide, not just the validation instance's — this is documented CLI
behavior, not a bug introduced here, but it had the side effect of deleting the 5 pre-existing
`ai-sandbox:profile-*` images that were on this host before this task's validation ran (including the
image the task 001 design-spike note itself was built against). No other `ai-sandbox` container was
running at the time (`docker ps -a` showed none beyond the validation instance), so nothing live was
interrupted, and the underlying BuildKit layer cache is intact (confirmed via the validation build's
own mostly-`CACHED` output), so any of those profiles will rebuild quickly on next use — but this is
worth knowing before running further host-level Docker cleanup near this shared daemon.
