# Resolved Design

## Purpose and scope

This note is the single reference for the behaviour this plan implements. It merges the [stopped-drift consent policy](./stopped-drift-consent-policy.md) (the user's answer) with the [SSH bind-source liveness findings](./ssh-bind-source-liveness.md) (the researcher's recommendation 4a). Where those two sources leave a case open, this note records the planner's resolution and marks it as such. Task documents in phases 2 and 3 link here instead of restating the rules.

## Terms

- **Recorded socket:** the value of the existing container's `ai.sandbox.ssh-auth-sock-host` label.
- **Live socket:** the invoking shell's `SSH_AUTH_SOCK`.
- **Socket is live:** the path is non-empty, `[ -S "$path" ]` is true, and `SSH_AUTH_SOCK="$path" ssh-add -l` does not exit 2. These are the same semantics `ssh_preflight()` (`src/utils.sh`) already applies to the live socket. The `ssh-add` probe is what catches a stale socket file left by a `SIGKILL`ed agent, which passes `-S` but refuses connections. It costs about 4 ms.
- **SSH render source:** the host path that `docker/docker-compose.yaml` interpolates into both the `ai.sandbox.ssh-auth-sock-host` label and the `/run/ai-sandbox/ssh-auth.sock` bind source. Today that is the live socket. This plan introduces a dedicated compose variable for it (suggested name `AI_SANDBOX_SSH_AUTH_SOCK_HOST`).
- **Drift:** `up -d` would recreate the `ai-sandbox` container. Phase 3 defines this as a mismatch between `docker compose ... config --hash ai-sandbox` and the container's `com.docker.compose.config-hash` label, or between the container's `.Image` and the post-`ensure_image` image ID of `AI_SANDBOX_IMAGE_TAG`.

## SSH render source selection (phase 2)

The rules apply to every command that renders the compose file, except `create` (no container exists yet) and `fix-ssh` (whose job is to adopt the live socket). Both of those keep rendering the live socket. Everything that is not a compose render keeps using the live socket too: `do_build`'s `build --ssh "default=${SSH_AUTH_SOCK}"`, `ssh_preflight()`, and the comparison inside `_ssh_mount_is_fresh()` / `warn_if_ssh_mount_stale()`.

| Container state | Recorded socket | Live socket | SSH render source | Notes |
|---|---|---|---|---|
| No container | n/a | any | live | Unchanged behaviour. |
| Exists, label empty or missing | n/a | any | live | Unchanged behaviour. |
| Running | any (live or dead) | any | **recorded** | Pin unconditionally. `up -d` against a running container with matching config is a no-op even when the bind source is gone. `warn_if_ssh_mount_stale` then fires and points at `fix-ssh`. |
| Stopped | live | any | **recorded** | No recreate for this input. |
| Stopped | dead | live | live | Not pinned. The resulting hash difference is ordinary drift. Before phase 3 lands this is today's silent recreate. After phase 3 it goes through the consent gate. Set an indicator (suggested global `SSH_RECORDED_SOCK_DEAD=true`) that phase 3 uses to explain the prompt. |
| Stopped | dead | dead or unset | n/a: **fail** for `start`/`enter` | No start path exists. A no-recreate start hard-fails inside Docker, and a recreate would bake in a dead path. Print the same message `fix_ssh()` prints (`Host SSH agent is not reachable. ...`) and exit 1, leaving the container untouched. For commands other than `start`/`enter` (for example `stop`, `delete`, `detail`), do not fail: render the live value as today. |

### Recreate adopts the live socket (planner resolution)

The researcher's findings show that a recreate rendering a dead path is harmful. Docker Desktop silently creates an empty directory at a missing `/Users/...` bind source, which leaves SSH broken and can block a later agent from binding that path. The pin table above can hand a dead recorded path to a **running** container, which is harmless for a no-op `up -d` but not for a recreate.

Resolution: once a recreate of an existing container has been confirmed (by prompt, `--yes`, or non-TTY auto-confirm), switch the SSH render source before `up -d`:

1. the live socket, if it is live;
2. otherwise the recorded socket, if it is live;
3. otherwise the live value, unchanged from today's behaviour.

This makes a consented recreate adopt the current agent the way `create` does, so the stale-socket warning does not fire right after a recreate the user just approved. Case 3 keeps today's behaviour for a user with no reachable agent at all. Broadening that case into a friendly error belongs to followup `i3hO`, not this plan.

Phase 2 provides this as a helper and calls it where a recreate is already known (the existing running-container confirm gate). Phase 3 calls it from the unified gate for both states.

## Consent gate (phase 3)

Applies to `start` and `enter` against an existing container, after `ensure_image` and `cleanup_stale_container`.

| State | Drift? | `--yes` or non-TTY | Answer yes | Answer no |
|---|---|---|---|---|
| Running | no | n/a | n/a | n/a: `up -d` no-op, no handshake reset (unchanged) |
| Running | yes | auto-confirm: recreate | recreate | abort, exit 1, container untouched (unchanged from today) |
| Stopped | no | n/a | n/a | n/a: plain start, same container |
| Stopped | yes, recorded socket live | auto-confirm: recreate | recreate | start as-is with `up -d --no-recreate --remove-orphans`, then print a notice that the changes were not applied |
| Stopped | yes, because the recorded socket is dead | auto-confirm: recreate | recreate with the live socket | **abort, exit 1**, container untouched, with a message naming the dead socket and pointing at `fix-ssh` (planner resolution, see below) |

- Drift for any reason goes through the gate. That includes explicit flags such as `--profile`, and host-state inputs such as `ANTHROPIC_API_KEY`, plugin dot-dirs, `volume-maps`, `network.allow`, and the already-labelled `AI_SANDBOX_LAN_CIDR` / `AI_SANDBOX_HOST_LISTEN_PORTS`.
- The prompt reuses `confirm_stop_running()` so `AUTO_YES` / non-TTY auto-confirm is unchanged. The stopped-state prompt text must not say "stop the running sandbox". When the SSH-dead indicator is set, the prompt adds a line explaining that the SSH agent socket the container was created with is gone, and that `fix-ssh` does the same recreate non-interactively.

### Declining when the recorded socket is dead (planner resolution)

The user's policy (b) says a declined stopped instance starts as-is. The research shows that is impossible when the recorded socket is missing: Docker's bind-mount setup hard-fails with a raw `runc` error, and `--no-recreate` fails the same way. For a stale socket file the start succeeds, but SSH inside the container hangs. In both cases "start as-is" would either fail with a raw error or produce a silently broken container. The researcher's own recommendation for this case is to abort.

Resolution: when the user declines and the SSH-dead indicator is set, abort with exit 1 instead of attempting `--no-recreate`. The message states that the container cannot start without a recreate because its SSH agent socket is gone, and names `ai-sandbox <name> fix-ssh` and re-running with `--yes`. This is flagged to the manager for confirmation. It does not change the user's decision for any case where "start as-is" is physically possible.

### Decline-branch constraints on a stopped instance

- `reset_firewall_handshake()` still runs before `up -d --no-recreate --remove-orphans`, because `ai-sandbox` genuinely restarts.
- `wait_for_container_ready()` and `warn_if_ssh_mount_stale` still run afterwards.
- `_vo_write_mounts_state` must **not** run on this branch. The container kept its creation-time binds, so writing this invocation's computed mount set would record binds that were never applied, which is the exact thing followup `fism`'s write-after-success rule prevents.
- The `firewall-init` sidecar restarts with its previous environment, including a possibly stale `AI_SANDBOX_GITHUB_CIDRS`. That is the accepted cost of declining.

## Handshake reset

`should_reset_firewall_handshake()` becomes "not (running and no drift)". It then runs on every real `ai-sandbox` restart or recreate, including the ones that were silent before this plan, and still skips the running-and-matching no-op that phase-01/002 protected.
