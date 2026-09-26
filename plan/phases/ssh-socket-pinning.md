# SSH Socket Pinning

## Purpose and scope

This is the phase summary for pinning the host SSH agent socket that the compose file renders for an **existing** instance. Today, `docker/docker-compose.yaml` interpolates the live `${SSH_AUTH_SOCK}` into both the `ai.sandbox.ssh-auth-sock-host` label and the `/run/ai-sandbox/ssh-auth.sock` bind source. So a rotated socket (logout, reboot, a new `ssh-agent`) changes Compose's config-hash, and a bare `start`/`enter` silently recreates the container, whether it is running or stopped. This contradicts the documented design in `docs/architecture.md`, "SSH agent forwarding is decoupled from the host path": warn and point at `fix-ssh`, and deliberately don't auto-recreate. It also means `warn_if_ssh_mount_stale` never fires on `start`/`enter`, because the recreate has already refreshed the label. The evidence is in [root-cause investigation](../notes/root-cause-investigation.md), runs C2 and D and "Candidate B".

## Goals

- For every command that renders the compose file against an **existing** container (running or stopped), except `create` and `fix-ssh`, render the SSH label and bind source from the container's recorded `ai.sandbox.ssh-auth-sock-host` label value instead of the live `SSH_AUTH_SOCK`.
  - Suggested mechanism, from the research: introduce a dedicated compose variable, for example `AI_SANDBOX_SSH_AUTH_SOCK_HOST`, used by the label and the bind in `docker/docker-compose.yaml`. Default it to the live `SSH_AUTH_SOCK`, and override it from the recorded label for existing containers, the same way `restore_saved_config()` (`src/utils.sh`) restores other persisted inputs.
  - `create` (no container yet) and `fix-ssh` (whose whole purpose is to adopt the live socket via `up -d --force-recreate`) keep using the live `SSH_AUTH_SOCK`.
  - `SSH_AUTH_SOCK` stays live wherever it is used for something other than rendering the service. In particular, `do_build`'s `build --ssh "default=${SSH_AUTH_SOCK}"` and `warn_if_ssh_mount_stale`'s comparison target (which must compare the label with the **live** host value) stay live.
- Result: a socket rotation no longer changes the `ai-sandbox` config-hash. `start`/`enter` against a running or stopped instance keeps the same container, and `warn_if_ssh_mount_stale` fires with its existing `fix-ssh` pointer.
- Add regression specs for `SSH_AUTH_SOCK` rotation against a stopped instance and against a running instance. Each spec asserts:
  - `.Id` is unchanged and there is no `Recreate` in the output;
  - the existing stale-socket warning (`warn: host SSH_AUTH_SOCK has changed since the container was created.`) is printed;
  - `fix-ssh` still recreates with the live socket.
- Must not change: `fix-ssh`'s force-recreate, the fail-closed firewall boot, `wait_for_container_ready()`, `should_reset_firewall_handshake()`, or `--remove-orphans`. This phase only changes a compose render input.

This phase comes before the general drift-detection phase so that the config-hash comparison introduced there never sees an SSH-socket difference. Without pinning, that comparison would turn every launchd socket rotation into a recreate prompt, which is not the documented UX.

## Inputs

- [Root-cause investigation](../notes/root-cause-investigation.md): C2, D, "Candidate B", and the side finding C3.
- [SSH bind-source liveness findings](../notes/ssh-bind-source-liveness.md) and the [resolved design](../notes/resolved-design.md).
- Source: `docker/docker-compose.yaml` (the label and the bind), `src/utils.sh` (`restore_saved_config()`, `warn_if_ssh_mount_stale()`, `_ssh_mount_is_fresh()`, `fix_ssh()`, `do_build`), `src/index.sh` (where restored and derived globals are exported before command dispatch, and the start/enter arm), `src/create.sh`.
- Existing specs to mirror: `test/integration/profiles_label_start_no_recreate_spec.sh` (the `.Id` snapshot pattern), `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` (`fix-ssh` coverage), and `test/unit/ai_sandbox_spec.sh`.

## Outputs

- A `src/` and `docker/docker-compose.yaml` change, built with `make build`, under which the compose render for an existing instance uses the recorded host socket path.
- Unit and/or integration specs for `SSH_AUTH_SOCK` rotation: stopped and running, with no recreate and the warning printed.
- A list of `docs/architecture.md` statements made stale, for the `doc-updates` phase. At minimum: "SSH agent forwarding is decoupled from the host path", which should now describe the pinning, and should say that the warning now genuinely fires on `start`/`enter`.

## Resolved question

The research answered whether a stopped container whose recorded bind source no longer exists still starts: it does not. Docker's bind-mount setup hard-fails, and `--no-recreate` cannot help. The design therefore pins only while the recorded socket is live, pins unconditionally for a running container, and treats a dead recorded socket on a stopped container as drift. The findings are in [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md), and the rules this phase implements are in [resolved design](../notes/resolved-design.md).

## Out of scope

- `start`/`create` with `SSH_AUTH_SOCK` **unset** producing a raw Docker `invalid spec` error. This is followup `i3hO`. Pinning incidentally avoids that error for an existing container, which reuses the recorded value, but no task in this phase should target `i3hO` or claim to close it.
