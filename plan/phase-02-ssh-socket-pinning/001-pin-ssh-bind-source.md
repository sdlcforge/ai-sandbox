# Pin SSH Bind Source

## Purpose and scope

Today `docker/docker-compose.yaml` interpolates the live `${SSH_AUTH_SOCK}` into both the `ai.sandbox.ssh-auth-sock-host` label and the `/run/ai-sandbox/ssh-auth.sock` bind source. A rotated socket (logout, reboot, a new `ssh-agent`) therefore changes Compose's config-hash, and a bare `start`/`enter` silently recreates the container, whether it is running or stopped. That contradicts `docs/architecture.md`'s "SSH agent forwarding is decoupled from the host path" design (warn and point at `fix-ssh`), and it means `warn_if_ssh_mount_stale` never fires on `start`/`enter`.

This task renders the SSH label and bind source for an **existing** instance from the recorded label value, subject to a liveness check, so that socket rotation no longer drives Compose's recreate decision. It changes `src/` and `docker/docker-compose.yaml`, plus unit specs. Integration specs are the next task. Use the standard `implement-task` flow.

The rules to implement are specified in [resolved design](../notes/resolved-design.md), sections "Terms", "SSH render source selection (phase 2)" and "Recreate adopts the live socket". That note is authoritative. This document summarises it and adds implementation guidance.

## Requirements

1. **Dedicated compose variable.** Add a compose variable for the SSH render source (suggested name `AI_SANDBOX_SSH_AUTH_SOCK_HOST`). Use it for the `ai.sandbox.ssh-auth-sock-host` label (`docker/docker-compose.yaml` line 52) and the bind source (line 162). Leave the container-side `SSH_AUTH_SOCK=/run/ai-sandbox/ssh-auth.sock` environment entry unchanged. Update the adjacent compose comments.
2. **Liveness helper.** Add a function in `src/utils.sh`, for example `ssh_socket_is_live <path>`, returning 0 only when the path is non-empty, passes `[ -S ]`, and `SSH_AUTH_SOCK="<path>" ssh-add -l` does not exit 2. It must not print anything. Refactor `ssh_preflight()` to use it for its checks, keeping `ssh_preflight()`'s existing `qecho` warnings and return codes unchanged.
3. **Render-source selection.** Add a function that selects and exports the SSH render source, called from `src/index.sh` in the "export host-derived env vars consumed by docker compose" phase, before any `docker compose` invocation that renders the file. It implements the table in the resolved design:
   - `create` and `fix-ssh`: always the live `SSH_AUTH_SOCK`. For `fix-ssh`, `fix_ssh()` keeps its own `ssh_preflight()` gate and `--force-recreate`.
   - No container, or an empty or missing label: the live `SSH_AUTH_SOCK`.
   - Running container: the recorded label value, unconditionally.
   - Stopped container with a live recorded socket: the recorded value.
   - Stopped container with a dead recorded socket: the live `SSH_AUTH_SOCK`, and set an indicator for phase 3 (suggested global `SSH_RECORDED_SOCK_DEAD=true`, default `false`, documented in the function's header comment as phase 3's interface).
   - Stopped container, dead recorded socket, and the live socket also not live, for `CMD` `start` or `enter`: print `fix_ssh()`'s message (`Host SSH agent is not reachable. Start one (e.g. 'eval $(ssh-agent)') or` / `verify SSH_AUTH_SOCK points at a live socket, then retry.`) to stderr and exit 1 before any container mutation. Factor the message into a shared helper so the two call sites cannot drift. For any other command, fall back to the live value without failing.
   - Use one `docker inspect` for state and label, not two round trips, where practical.
4. **Recreate adopts the live socket.** Add a helper, for example `adopt_ssh_source_for_recreate`, that re-exports the render source as: the live socket if it is live; otherwise the recorded socket if it is live; otherwise the live value. Call it in the `start`/`enter` arm of `src/index.sh` immediately after the existing running-container `confirm_stop_running` returns 0 (that is, only when a recreate has been confirmed), and before `up -d`. Phase 3 will move this call into its unified gate. Document the helper as that interface.
5. **Keep live everywhere else.** `do_build`'s `build --ssh "default=${SSH_AUTH_SOCK}"`, `_ssh_mount_is_fresh()` / `warn_if_ssh_mount_stale()` (which compare the label with the **live** `SSH_AUTH_SOCK`), `ssh_preflight()` and `fix_ssh()`'s final `qecho` all keep reading `SSH_AUTH_SOCK`.
6. **Must not change:** `fix-ssh`'s force-recreate, the fail-closed firewall boot, `wait_for_container_ready()`, `should_reset_firewall_handshake()`, `--remove-orphans`, or the order of the `start`/`enter` arm beyond requirement 4's one call.
7. **Unit specs** in `test/unit/ai_sandbox_spec.sh`, mocking `docker inspect` and `ssh-add` in the style of the existing `running_config_matches()` and `_ssh_mount_is_fresh()` examples:
   - `ssh_socket_is_live`: empty path, missing path, regular file, socket with `ssh-add` exit 2, socket with exit 0, socket with exit 1.
   - Selection: one example per row of the resolved design's table, including `create`, `fix-ssh`, and the fail-for-`start` versus fall-back-for-`stop` split.
   - `adopt_ssh_source_for_recreate`: its three cases.
   - Existing `ssh_preflight()` / `fix_ssh()` unit examples stay green.
8. Run `make build` after the `src/` edits.

## Validation

- `make build` succeeds.
- `make lint` passes, run on its own. Any `shellcheck` disable carries an inline reason comment.
- `make test.unit` passes, run on its own, including the new examples.
- `grep -n 'SSH_AUTH_SOCK' docker/docker-compose.yaml` shows only the container-side `SSH_AUTH_SOCK=/run/ai-sandbox/ssh-auth.sock` environment entry (and comments). The label and bind use the new variable.
- `grep -n 'build --ssh' src/utils.sh` still shows `default=${SSH_AUTH_SOCK}`.
- Manual smoke check against a real Docker daemon with a staged `HOME` (the harness in [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md), "Environment"): create an instance, run `start` with a different but live `SSH_AUTH_SOCK` while it is running, and confirm the same `.Id`, no `Recreate`, and the `warn: host SSH_AUTH_SOCK has changed since the container was created.` line. Report the result. The next task turns this into specs.
- Phase 1's specs (`test/integration/stopped_start_identity_spec.sh`, `test/integration/profiles_label_start_no_recreate_spec.sh`) and `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` still pass.

## Metadata

architectural_impact: true

## Assumptions

- Phase 3 has not landed yet. A stopped container with a dead recorded socket and a live `SSH_AUTH_SOCK` therefore still recreates silently after this task, exactly as today. Phase 3 adds the prompt. This is expected and not a regression.
- `SSH_AUTH_SOCK` unset on an existing running container now reuses the recorded value instead of failing with `invalid spec`. That is an incidental side effect. Do not claim this task closes followup `i3hO`.

## References

- [Resolved design](../notes/resolved-design.md), the authoritative rules.
- [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md): Q1 to Q5, especially the Q3 liveness table and the Q1 side note on dead bind sources.
- [Root-cause investigation](../notes/root-cause-investigation.md): C2, D, "Candidate B".
- [Phase summary](../phases/ssh-socket-pinning.md).
- Source: `docker/docker-compose.yaml`; `src/index.sh` (export phase near line 716, the `start`/`enter` arm near line 812); `src/utils.sh` (`_ssh_mount_is_fresh`, `warn_if_ssh_mount_stale`, `ssh_preflight`, `fix_ssh`, `do_build`, `is_container_running`, `is_container_running_or_stopped`); `src/create.sh`.

## Checkpoint hints

- After the compose variable and liveness helper, with their unit specs.
- After the selection function and its `src/index.sh` call site.
- After the recreate-adoption helper and its call site.
