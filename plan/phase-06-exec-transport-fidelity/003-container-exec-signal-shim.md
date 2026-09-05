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
