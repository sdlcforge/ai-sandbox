# SSH Rotation Integration Specs

## Purpose and scope

This task adds real-Docker integration specs for the SSH socket pinning that the previous task (`phase-02-ssh-socket-pinning/001-pin-ssh-bind-source.md`) implemented. The specs prove that a rotated `SSH_AUTH_SOCK` no longer recreates a running or stopped instance, that the stale-socket warning now fires on `start`, that `fix-ssh` still adopts the live socket, and that a stopped instance whose recorded socket is dead behaves per the [resolved design](../notes/resolved-design.md). It adds test files only. Use the standard `implement-task` flow.

## Requirements

1. Add an integration spec, for example `test/integration/ssh_socket_pinning_spec.sh`. It uses private test agents started with `ssh-agent -a <path>`, never the user's own agent, and a throwaway key from `ssh-keygen -t ed25519` in the spec's state directory so "agent reachable" can be told apart from "no agent".
2. **Socket location caveat (from the research).** Unix sockets created under the agent scratchpad (`/private/tmp/claude-*`) show up inside containers as an empty directory. Sockets under `/Users/...` forward correctly. Place the test agents' sockets in a directory known to forward, for example `mktemp -d "/Users/$(id -un)/.ai-sandbox-test-sock.XXXXXX"`, and verify in a `BeforeAll` sanity example that an in-container `stat -c %F /run/ai-sandbox/ssh-auth.sock` reports `socket`. Remove the directory and kill every test agent in `AfterAll`. If no forwarding-capable location can be found on the test host, halt and report rather than weakening the assertions.
3. **Always wrap in-container `ssh-add -l` in `timeout`** (for example `timeout 10`). A container booted against a stale socket file hangs rather than failing.
4. Examples, each asserting against `docker inspect` `.Id` captured into a state file from a `BeforeAll`-run function:
   - **Running rotation:** create with agent A; start agent B; run `start` with `SSH_AUTH_SOCK=B`. Assert that `.Id` is unchanged, the log has no `Recreate`, and the log contains `warn: host SSH_AUTH_SOCK has changed since the container was created.`.
   - **Stopped rotation, recorded socket still live:** create with A, `stop`, run `start` with `SSH_AUTH_SOCK=B` while A is still running. Assert `.Id` unchanged, no `Recreate`, the warning printed, and the container running.
   - **`fix-ssh` adopts the live socket:** after either example above, run `fix-ssh` with `SSH_AUTH_SOCK=B`. Assert that `.Id` changes, the `ai.sandbox.ssh-auth-sock-host` label equals B, and in-container `timeout 10 ssh-add -l` lists the throwaway key.
   - **Stopped, recorded socket dead, live socket live:** create with A, `stop`, `kill -TERM` agent A (which removes its socket), run `start` with `SSH_AUTH_SOCK=B` under the default non-TTY stdin. Assert exit 0, `.Id` changed, label equals B, and in-container `ssh-add -l` works. (Phase 3 adds a consent prompt here. Non-TTY auto-confirms, so this example stays valid.)
   - **Stopped, recorded and live both dead:** create with A, `stop`, kill A, run `start` with `SSH_AUTH_SOCK` pointing at a path with no socket. Assert exit 1, stderr contains `Host SSH agent is not reachable`, no raw `OCI runtime create failed` text, and `.Id` unchanged with the container still `exited`.
   - **Running, recorded socket dead, no drift:** create with A, keep it running, kill A, run `start` with `SSH_AUTH_SOCK=A` (the dead recorded path). Assert exit 0 and `.Id` unchanged. This confirms pinning a dead path for a running container is a no-op.
5. Follow this suite's conventions: `unique_instance_name`, per-invocation log files that are printed only on failure, a `${TMPDIR:-/tmp}/<instance>.state` directory, and `delete --quiet --yes` in `AfterAll`. Group examples into as few instances as keeps them independent, since each `create` is slow.

## Validation

- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own.
- `shellspec test/integration/ssh_socket_pinning_spec.sh` passes with the staged `HOME`, after `./bin/ai-sandbox.sh detail --test-check` passes.
- Phase 1's specs and `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh`, `test/integration/firewall_handshake_restart_spec.sh`, `test/integration/firewall_handshake_idempotent_start_spec.sh` and `test/integration/start_ready_wait_spec.sh` still pass.
- `git diff --stat` (excluding `plan/`) touches only files under `test/`.
- After the run, no test `ssh-agent` process remains (`pgrep -fl 'ssh-agent -a'` shows only agents that existed before the run), the socket directory is removed, and no test container, network or volume remains.

## Assumptions

- The previous task has landed on this branch.
- If an example fails because the implementation disagrees with the [resolved design](../notes/resolved-design.md), report it as a finding against the previous task. Do not change the assertion to match the implementation, and do not change `src/` in this task.

## References

- [Resolved design](../notes/resolved-design.md).
- [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md): "Environment" (socket location caveat, harness), Q1(e) (stale file hangs), Q4 (verified building blocks).
- `test/integration/profiles_label_start_no_recreate_spec.sh` (`.Id` snapshot pattern), `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` (`fix-ssh` coverage), `test/integration/firewall_fail_closed_launcher_spec.sh` (state-file pattern).

## Status

**Outcome: validation failed** (2026-09-27). Implementation itself is complete: `test/integration/ssh_socket_pinning_spec.sh` was added, grouped into three real-Docker instances (running / stopped-live / stopped-dead) covering all six required examples plus the Requirement 2 sanity check, per the suite's conventions. `git diff --stat` (excluding `plan/`) touches only this one file under `test/`.

Validation results:
- `make lint` — passed (shellcheck clean across the new file and the rest of the tree).
- `make test.unit` — passed (801 examples, 0 failures).
- `./bin/ai-sandbox.sh detail --test-check` (staged `HOME`) — passed.
- `shellspec test/integration/ssh_socket_pinning_spec.sh` (staged `HOME`) — **24 of 25 examples passed; 1 failed.** Every SSH-pinning behavior the task doc's Requirement 4 asks for is independently confirmed correct: running-container rotation pins to the recorded socket with no recreate and the new `start`-time stale-socket warning; a stopped instance with a still-live recorded socket behaves the same way; `fix-ssh` adopts the rotated live socket and the throwaway key is reachable afterward; a stopped instance with both the recorded and live sockets dead fails closed with the shared "Host SSH agent is not reachable." message, no raw OCI/runc text, and the container left untouched/`exited`; a stopped instance with a dead recorded socket but a live one recreates and adopts the live socket. The one failure is the "Running, recorded socket dead, no drift" example (`exits 0`): it got exit 1.
  - **Root cause (not the SSH-pinning implementation under test):** `select_ssh_render_source()` (task 001) behaves exactly as `resolved-design.md` specifies here — it pins the running container's render source unconditionally and returns 0 before any container mutation. The failure happens one step later, inside `ensure_image()`/`do_build()` (`src/utils.sh`, pre-existing code, not part of this plan). `is_build_stale()` compares the cached image's `.Created` timestamp against `docker/`'s file mtimes; in this shared, multi-worktree Docker host, the locally-checked-out `docker/Dockerfile.base` mtime (worktree-provisioning time) is newer than the cached image the daemon already had (built by another session/worktree at some earlier point), so `is_build_stale()` reports stale on literally every `create`/`start`/`fix-ssh` in this environment. Confirmed directly: every one of this spec's 7 create/start invocations logged an `Image ... Building`/`Built` cycle, including the ones that succeeded — and a manual repro (`touch docker/Dockerfile.base` + rebuild with a live agent) showed the rebuilt image gets a *new* image ID but the *same, unchanged* `.Created` timestamp as the pre-existing cached image, because BuildKit fully cache-hits and Docker's `.Created` is inherited from the original (much older) build of that identical content — so the "staleness" never self-heals. `do_build()`'s `docker compose build --ssh "default=${SSH_AUTH_SOCK}"` intentionally always uses the *live* invocation socket (per `resolved-design.md`'s own note: "do_build's own build --ssh ... keeps using the live socket too" — not part of the render-source pin), and Requirement 4's own construction for this example requires passing a dead `SSH_AUTH_SOCK`, so `do_build()` fails with `failed to convert agent config ... no such file or directory` before `up -d` is ever reached — independent of, and unrelated to, `select_ssh_render_source()`'s correct pin decision.
  - Per this task's own Assumptions, I did not change the assertion to match the implementation and did not touch `src/`. This is not a finding against task 001 (the SSH-pinning code path is demonstrably correct here); it is a distinct, pre-existing latent defect in `is_build_stale()`'s mtime-based staleness check, newly exposed by this spec's Requirement-4-mandated dead-live-socket construction. Recommend a followup: make `is_build_stale()` robust to a full-cache-hit rebuild not advancing `.Created` (e.g. compare a content hash of the assembled Dockerfile + `docker/` tree against a label baked into the image, the same mechanism already used for `PROFILE_COMPOSITION_HASH`, rather than relying on mtimes).
- Phase 1's spec (`test/integration/stopped_start_identity_spec.sh`) and `test/integration/firewall_handshake_restart_spec.sh`, `test/integration/firewall_handshake_idempotent_start_spec.sh`, `test/integration/start_ready_wait_spec.sh` — all passed. `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` reproduced the **already-known, pre-existing** 2-of-3 failure flagged before this task started (docker-proxy label stays `true` and `DOCKER_HOST` still resolves after `fix-ssh --profile base`) — unrelated to this task's changes, not attempted here per the dispatcher's guidance.
- Post-run cleanup verified: no stray `ssh-agent -a` processes, no leftover `ssh-rot-*` containers/networks/volumes. (One caveat for future validation runs: the `SOCK_DIR`/throwaway-key directory is created directly in the top-level `Describe` body, so a `shellspec --dry-run` or an interrupted run that never reaches `AfterAll` leaves a `/Users/<user>/.ai-sandbox-test-sock.*` directory behind — the real run's own `AfterAll` cleaned up correctly; only my own `--dry-run` syntax check during development left one behind, since removed by hand.)

Assumptions applied: the previous task (phase-02-ssh-socket-pinning/001) is landed on this branch (confirmed via `git log`).
