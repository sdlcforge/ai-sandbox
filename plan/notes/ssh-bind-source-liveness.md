# SSH bind-source liveness: what pinning does when the recorded socket is dead

## Purpose and scope

This note records a live-Docker investigation for the `ssh-socket-pinning` design of the `start-restart-idempotency` plan. Pinning renders an existing container's compose file with the recorded `ai.sandbox.ssh-auth-sock-host` label value, not the live `SSH_AUTH_SOCK`. This note checks what happens when that recorded host path no longer exists. That happens after a reboot, a logout, or an `ssh-agent` restart. It is research only. Nothing in `src/` was changed.

## Conclusion (TL;DR)

- **A stopped container can't start if its recorded socket path is gone.** On Docker Desktop 4.82.0 (Engine 29.6.1, Compose v5.3.0), `docker compose up -d` and `docker start` fail in the same way, with exit code 1. The error is an OCI `runc create` error: `error mounting "/socket_mnt/<path>" … not a directory`. The container stays `exited` with the same ID. Nothing is recreated and nothing is created on the host.
- **`up -d --no-recreate` with the live value fails in the same way.** Once the recorded path is gone, only a recreate can start a stopped container (unless a live socket reappears at that exact path).
- **If a stale socket file is left behind, the container starts but SSH is broken.** `kill -9` of the agent leaves the file in place. `start` then succeeds with no recreate, but `ssh-add -l` in the container either hangs (a fresh boot while the file is stale) or fails with rc=1 (`communication with agent failed`).
- **A running container is not re-checked.** Deleting its socket breaks SSH inside the container (`communication with agent failed`, rc=1). But `start` and `enter` with a matching config still see `Running`, exit 0 and don't recreate. Nothing else breaks. The bind is not re-resolved while the container runs.
- **Docker Desktop connects to the host path on every connection.** When a new agent listens at the same host path, the running container's SSH works again with no restart.
- **Host check: `[ -S "$recorded" ]`.** It is false for a path that never existed and for a removed socket, which are exactly the cases that fail hard. It is true for a stale file and for a live socket. The stricter check `SSH_AUTH_SOCK="$recorded" ssh-add -l` returns rc=2 in about 4 ms for a stale file, a missing path or a non-socket. It returns 0 or 1 for a live agent.
- **Recommendation: 4a, with a precondition.** Pin only when the recorded path passes `-S`. If it fails `-S`, treat the dead socket as drift. Recreate with the live value, behind the same consent gate as any other drift, but only when the live `SSH_AUTH_SOCK` itself passes `-S`. If the user declines, abort and leave the container untouched. **4b is rejected**, because it is a silent recreate of a running container. The **4c variant tried here** does not work: Docker Desktop resolves a stable symlink bind source once, when the container is created.

## Environment

- Docker Desktop 4.82.0 (233772), Engine 29.6.1, Docker Compose v5.3.0, macOS, bash 3.2.57 (`/bin/bash`). The test hit no Docker environment problems.
- **Scratch checkout:**
  - The session scratchpad's existing clone (`<scratch>/ais`) was fast-forwarded to `main` at `06b9d3e`. `git diff` showed no changes under `src/`, `docker/` or `test/integration/support` compared with the `b32b796` build used by `root-cause-investigation.md`.
  - `make build` was up to date.
  - The main tree and the plan worktree were not touched, and `git status` in the main tree is clean.
- **Fresh staged HOME:** `TMPDIR=<scratch>/t2 test/integration/support/stage-home.sh`, which gives `<scratch>/t2/ai-sandbox-test-home`.
  - The version-pin downloads (`bun-install-*`, `s6-overlay-*`, etc.) were copied into its `.cache/ai-sandbox/` from the earlier staged HOME.
  - Without them, the first `create` failed with `could not resolve BUN_VERSION (GitHub fetch failed and no cached fallback …)`. The GitHub fetch from this agent session failed. This is a harness limitation, not a finding.
- **Wrapper:** `ais2.sh`, which runs `HOME=<staged> AI_SANDBOX_SKIP_PLUGIN_CHECK=1 <scratch>/ais/bin/ai-sandbox.sh "$@"`.
- **Compose-call capture:**
  - A `docker` PATH shim (`<scratch>/shim/docker`) logged the CLI's exact `docker compose … up -d --remove-orphans` argv and its full `env -0`.
  - `replay-up.sh` then re-ran that exact call under `env -i <captured env>`, bypassing the CLI. This is the "raw `docker compose up -d`" in Q1.
  - As a sanity check, replaying against the running, matching container printed `Container ai-sandbox-sbl-stop Running`, with rc 0 and the same ID.
- **Socket location (important harness caveat):**
  - Test agents had to live under `$HOME` (`/Users/zane/.sbl-sock/…`, since removed).
  - Unix sockets created under the scratchpad (`/private/tmp/claude-502/…`) showed up inside containers as an **empty directory**, even while live. `cont-init` logged `warn: /run/ai-sandbox/ssh-auth.sock is not a socket`, and `ssh-add -l` gave `Permission denied`.
  - A socket under `/Users/...` and the launchd socket (`/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners`) both came through as real sockets.
  - All of them use the same Docker Desktop mechanism. `/proc/self/mountinfo` shows the container's source as `/socket_mnt/<host path>`, for example `/socket_mnt/private/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners` and `/socket_mnt/Users/zane/.sbl-sock/a3`.
- **Throwaway key:** `ssh-keygen -t ed25519 -C sbl-test-key` in scratch. It was added to each test agent, so that "agent reachable" (key listed) and "no agent" are easy to tell apart.
- **Instance:** `sbl-stop`, created with `ais2.sh instances create sbl-stop` and `SSH_AUTH_SOCK=/Users/zane/.sbl-sock/a1`. Checked after create:
  - label `ssh-auth-sock-host=/Users/zane/.sbl-sock/a1`;
  - `.Mounts` has `{"Type":"bind","Source":"/Users/zane/.sbl-sock/a1","Destination":"/run/ai-sandbox/ssh-auth.sock"}`;
  - `HostConfig.Binds` has `…/a1:/run/ai-sandbox/ssh-auth.sock:rw`, so Compose uses the short-syntax `Binds` form, not `Mounts`;
  - in-container `ssh-add -l` printed `256 SHA256:Sk3ymx6t… sbl-test-key (ED25519)`, rc=0;
  - `cont-init` logged `ssh-agent socket /run/ai-sandbox/ssh-auth.sock chowned to zane`.
- **Cleanup:**
  - `sbl-stop` was deleted, which removed its container, sidecar and network, and `docker volume ls` showed no `sbl` volume. The throwaway `sbl-link` container was removed.
  - The image built for this staged HOME, `ai-sandbox:profile-49a9dbc1-homeaf806f53` (`sha256:3229936f…`), was removed.
  - All test `ssh-agent -a …` processes were killed, and `/Users/zane/.sbl-sock` was removed.
  - Remaining `ssh-agent` processes were already running before this session: PIDs 30853 (started Sep 22), 34278 (started Aug 10) and 57148 (started Aug 7).
  - `docker ps -a`, `docker volume ls`, `docker network ls` and `docker images` show no `sbl`/`homeaf806f53` entries.

## Q3 (run first): what `-S` returns for each socket state

Harness (bash 3.2 and bash 5 gave the same results). `t` prints `[ -S ]`, `[ -e ]` and the `ssh-add -l` exit code for a path:

```bash
t(){ [ -S "$1" ] && s=true || s=false; [ -e "$1" ] && e=true || e=false
     SSH_AUTH_SOCK="$1" ssh-add -l >/dev/null 2>&1; echo "-S=$s -e=$e ssh-add-l-rc=$?  ($2)"; }
eval "$(ssh-agent -a $S/q$sig)"; t …live; kill -$sig $SSH_AGENT_PID; sleep 1; t …after
```

Verbatim results:

```
== never existed
  -S=false -e=false ssh-add-l-rc=2  (never existed)
== sig TERM
  -S=true -e=true ssh-add-l-rc=1  (live)          # live agent, no keys -> rc 1
  process gone
  -S=false -e=false ssh-add-l-rc=2  (after kill -TERM)
== sig KILL
  -S=true -e=true ssh-add-l-rc=1  (live)
  process gone
  -S=true -e=true ssh-add-l-rc=2  (after kill -KILL)
  ls: srw-------@ 1 zane  wheel  0 Sep 25 17:40 …/qKILL        # stale socket file left behind
== sig HUP
  process gone
  -S=false -e=false ssh-add-l-rc=2  (after kill -HUP)
== sig INT
  process still alive                                          # ssh-agent ignores SIGINT
== ssh-agent -k
  -S=false -e=false ssh-add-l-rc=2  (after ssh-agent -k)
== launchd socket (/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners)
  -S launchd=true ; ssh-add -l rc=0
== regular file / dir at the path
  -S=false -e=true ssh-add-l-rc=2  (file)
  -S=false -e=true ssh-add-l-rc=2  (dir)
```

Probing a stale socket file fails fast:

```
$ time (SSH_AUTH_SOCK=$S/qKILL ssh-add -l; echo rc=$?)
Error connecting to agent: Connection refused
rc=2
real	0m0.004s
```

**Summary:**

| State of the recorded path | `[ -S ]` | `ssh-add -l` rc | Effect on start (Q1) |
|---|---|---|---|
| Never existed | false | 2 | hard failure |
| Agent exited cleanly (`TERM`/`HUP`/`ssh-agent -k`) and removed its socket | false | 2 | hard failure |
| Agent `SIGKILL`ed, stale socket file left | **true** | 2 | starts, SSH broken |
| Live agent | true | 0 (keys) / 1 (none) | fine |
| Regular file or directory at the path | false | 2 | not tested with `start` |

- On macOS, `ssh-agent` removes its socket on `SIGTERM`/`SIGHUP`/`-k`. It leaves the socket file only on `SIGKILL`.
- I could not delete or reset the launchd socket without logging out or rebooting, so that case was not observed directly. After a reboot, `/var/run` is recreated, so the old `com.apple.launchd.*` directory is gone. That is the "never existed / removed" row.
- `-S` is a shell builtin, so it costs nothing. The `ssh-add -l` probe costs one fork and exec (about 4 ms).

## Q1: starting a STOPPED container whose recorded bind source is gone

Setup:

1. Create `sbl-stop` with `SSH_AUTH_SOCK=/Users/zane/.sbl-sock/a1`.
2. `ais2.sh -y sbl-stop stop`.
3. `kill -TERM <a1 agent>`.

Result: `ls` shows the path is gone, `-S` is false and `-e` is false. Both containers (`ai-sandbox-sbl-stop` and its `firewall-init-1` sidecar) are `exited`.

### (a) `docker start` directly

```
$ docker start ai-sandbox-sbl-stop
Error response from daemon: failed to create task for container: failed to create shim task: OCI runtime create failed: runc create failed: unable to start container process: error during container init: error mounting "/socket_mnt/Users/zane/.sbl-sock/a1" to rootfs at "/run/ai-sandbox/ssh-auth.sock": mount src=/socket_mnt/Users/zane/.sbl-sock/a1, dst=/run/ai-sandbox/ssh-auth.sock, dstFd=/proc/thread-self/fd/15, flags=MS_BIND|MS_REC: not a directory: Are you trying to mount a directory onto a file (or vice-versa)? Check if the specified host path exists and is the expected type
failed to start containers: ai-sandbox-sbl-stop
docker start rc=1
Status=exited Id=182a84861aa0… Err=<same text>
```

The host path was **not** created as a directory. `ls /Users/zane/.sbl-sock/` stayed empty.

### (b) Raw `docker compose up -d --remove-orphans`

This is the CLI's exact argv and env, replayed with the recorded, dead value. It is exactly what pinning would render, with no other drift.

```
before: Status=exited Id=182a84861aa0…
 Container ai-sandbox-sbl-stop Starting
Error response from daemon: failed to create task for container: … error mounting "/socket_mnt/Users/zane/.sbl-sock/a1" to rootfs at "/run/ai-sandbox/ssh-auth.sock": … not a directory: Are you trying to mount a directory onto a file (or vice-versa)? Check if the specified host path exists and is the expected type
compose up rc=1
after: Status=exited Id=182a84861aa0…            (ai-sandbox: same ID, not recreated)
```

The config-hash matched, so Compose tried a plain start. It did not try to recreate.

### (c) The real CLI

This is `SSH_AUTH_SOCK=<recorded dead path> ais2.sh sbl-stop start`, which emulates what pinning would produce.

```
 Container ai-sandbox-sbl-stop Starting
Error response from daemon: failed to create task for container: … error mounting "/socket_mnt/Users/zane/.sbl-sock/a1" … not a directory: …
cli start rc=1
after: Status=exited Id=182a84861aa0…
```

- The CLI shows nothing else, and in particular no friendly message.
- The container is left `exited`, not in the `created` state. That matters, because `cleanup_stale_container()` would `down` a container that is in `created`.
- `compose up` and `docker start` behave the same. **Naive pinning therefore turns today's silent recreate into a hard, unexplained `start` failure for a stopped instance.**

### (d) `--no-recreate` with the live value does not help

With the recorded path dead and a live agent at `/Users/zane/.sbl-sock/a2`, the CLI's argv was replayed with `up -d --no-recreate --remove-orphans` and `SSH_AUTH_SOCK=…/a2`:

```
 Container ai-sandbox-sbl-stop Starting
Error response from daemon: … error mounting "/socket_mnt/Users/zane/.sbl-sock/a1" … not a directory: …
no-recreate w/ live rc=1
Status=exited Id=182a84861aa0… sock=/Users/zane/.sbl-sock/a1
```

Once the recorded path is gone, **no non-recreate path can start the stopped container.** The only exception is re-creating a live socket at that exact path, which is not possible for a vanished launchd path.

### (e) Stale socket file variant

Setup: `SIGKILL` the agent, so the socket file remains. `-S` is true, and a host-side `ssh-add -l` prints `Connection refused`, rc=2.

- **`docker start` alone:** it returned `ai-sandbox-sbl-stop`, rc 0. The container then halted, because a bare `docker start` does not run the `firewall-init` sidecar: `03-init-firewall … exited 1`, then `rc.init: fatal: stopping the container`. So bare `docker start` is not a valid ai-sandbox start path in any case.
- **CLI `start` (`SSH_AUTH_SOCK=<recorded stale file>`):**

  ```
   Container ai-sandbox-sbl-stop Starting / Started
   Container ai-sandbox-sbl-stop-firewall-init-1 Starting / Started
  cli start rc=0
  Id=182a84861aa0…   (same ID)   Status=running
  in-container: stat -c %F /run/ai-sandbox/ssh-auth.sock -> socket
  in-container: timeout 10 ssh-add -l -> rc=124   (hangs; no output)
  ```

  An untimed `ssh-add -l` from an earlier replayed boot hung for more than 2m50s before I killed it. Inside the container, `ssh-add -l` was still in `pgrep`. So `git push` over SSH could **hang** rather than fail in this state.

- **New agent at the same path:** after `rm` of the stale file and a new `ssh-agent -a …/a1` with the key added, `ssh-add -l` inside the already-running container printed the key, rc=0. There was no restart.

### Side note: a fresh bind of a missing path

This matters for `create` or any recreate that renders a dead path.

- A missing `/Users/…` path: `docker run -v /Users/zane/.sbl-sock/ghost:/s alpine stat -c %F /s` printed `directory`, rc 0. Docker Desktop **created `/Users/zane/.sbl-sock/ghost` as a directory on the macOS host.**
- A missing launchd-shaped path: `-v /var/run/com.apple.launchd.SBLFAKE0000/Listeners:/s` printed `directory`, rc 0. No host directory was created, because `/var/run` is not user-writable. The container gets an empty directory.
- Both cases start silently, and SSH is then broken inside the container.
- `--mount type=bind` (long syntax, no `create_host_path`) instead fails with `bind source path does not exist: /host_mnt/…`. Compose short syntax behaves like `-v`.

**Consequence:** any recreate should use a live value that passes `-S`, never a dead one.

## Q2: exact failure

- **Exit code:** 1, both from `docker compose up -d` and from `docker start`.
- **Error:** `Error response from daemon: failed to create task for container: failed to create shim task: OCI runtime create failed: runc create failed: unable to start container process: error during container init: error mounting "/socket_mnt/<recorded host path>" to rootfs at "/run/ai-sandbox/ssh-auth.sock": mount src=/socket_mnt/<recorded host path>, dst=/run/ai-sandbox/ssh-auth.sock, dstFd=/proc/thread-self/fd/15, flags=MS_BIND|MS_REC: not a directory: Are you trying to mount a directory onto a file (or vice-versa)? Check if the specified host path exists and is the expected type`.
- `docker start` adds `failed to start containers: <name>`.
- `.State.Error` holds the same text, and the container stays `exited`.

For the stale-file case, where start succeeds, the mount is a socket whose connections hang (see Q1(e)). It does not "genuinely still work".

## Q5: a RUNNING container whose recorded socket dies

Setup: `sbl-stop` is running, with the bind on live `…/a1`. `ssh-add -l` in the container shows the key, rc=0. Then:

```
kill -TERM <a1>              # socket removed on host
in-container: stat -> socket; ssh-add -l -> "error fetching identities: communication with agent failed", rc=1
(stale-file variant, SIGKILL'd agent at same path) -> same message, rc=1
```

Note that in-container rc=1 here cannot be told apart from "agent has no identities". Inside the container, the Docker Desktop proxy accepts the connection and then drops it.

Next, a bare `start` and a bare `enter` were run against the still-running container, using the pty harness with a queued `n` and with `SSH_AUTH_SOCK=<recorded path, now missing>`, so the config really does match:

```
start rc=0
 ✔ Container ai-sandbox-sbl-stop                 Running
 ✔ Container ai-sandbox-sbl-stop-firewall-init-1 Started
Id=182a84861aa0…  StartedAt=2026-09-25T22:50:53.097312387Z   (unchanged)
```

For `enter`:

- Compose printed the same `Running` / `Started` lines.
- The shell opened. The queued `n` reached zsh as `zsh: command not found: n`, which shows that no consent prompt was shown. Then `exit` ran, and rc=127 is that stray `n`.
- The ID and `StartedAt` were unchanged.
- `grep -i 'warn\|About to'` found nothing in either log.

**Answer:**

- An established bind is not re-checked. `up -d` against a running container with matching config is a no-op, even though the bind source is gone. Nothing fails, and only SSH inside the container is broken.
- Today nothing warns in this exact case. The stale check compares label and env as strings, and here they are equal.
- Under pinning, the live `SSH_AUTH_SOCK` is normally a different, newer path, so `warn_if_ssh_mount_stale` would fire and point at `fix-ssh`. That is the desired behaviour.
- Because Docker Desktop reconnects to the host path on every connection, a running container also heals by itself if an agent reappears at the same path. See Q1(e): for `ssh-agent -a <fixed path>` or a 1Password-style fixed socket, SSH works again with no restart.

## Q4: which fallback keeps the invariants

The invariants are:

- **I1:** no silent recreate of a running container;
- **I2:** a stopped container is still startable by its own user;
- **I3:** a recreate must not render a dead path (see the Q1 side note).

### Verified building blocks

- **Recreate with the live value works on a stopped container whose recorded socket is dead.** This is today's `start`, `SSH_AUTH_SOCK=…/a3` (live), with recorded `…/a2` removed by `TERM`:

  ```
  start rc=0
   Container ai-sandbox-sbl-stop Recreate / Started
   Container ai-sandbox-sbl-stop-firewall-init-1 Recreated / Started
  Id 182a…→(fix-ssh)baa3…→e255a4e1…   ssh-auth-sock-host=/Users/zane/.sbl-sock/a3
  in-container ssh-add -l -> sbl-test-key, rc=0
  ```

- **`fix-ssh` on a stopped container whose recorded socket is dead works.** Live `…/a2`, recorded `…/a1` gone:

  ```
  fix-ssh rc=0; ai-sandbox Recreate→Started; firewall-init Recreated→Started
  Id baa3cf09…  ssh-auth-sock-host=/Users/zane/.sbl-sock/a2; in-container ssh-add -l -> key, rc=0
  ```

  Pointing users at `fix-ssh` is therefore a working remedy for both stopped and running containers. `fix_ssh()` already requires `ssh_preflight` (`-S` plus `ssh-add -l` ≠ 2) on the live value, which satisfies I3.

- A pinned `up -d` against a running container with a dead recorded path is a harmless no-op (Q5).
- A pinned `up -d` against a stopped container with a missing recorded path is a hard failure (Q1). With a stale-file recorded path, it starts but SSH hangs (Q1(e)).
- `--no-recreate` cannot rescue a stopped container with a dead recorded path (Q1(d)).

### (b) Don't pin when dead: start with the live value silently, as today

- **Stopped container:** it works (verified above) but recreates silently. That is only acceptable if the plan's stopped-drift policy (see `stopped-drift-consent-policy.md`) allows silent recreates of stopped containers.
- **Running container:** it **violates I1**. `up -d` with a live value that differs from the label recreates the running container with no prompt. This is the D row of `root-cause-investigation.md`, and a reboot or logout is exactly when this happens.
- It also leaves the Q1 side-note hazard in place: an unset or dead live value.

**Rejected.**

### (a) Pin only while the recorded path is live; otherwise treat it as drift and recreate with the live value behind consent

This option keeps every invariant, with one refinement.

- **Running container:**
  - It never needs the fallback. Pinning makes `up -d` a no-op whether the recorded path is live or dead (Q5).
  - `warn_if_ssh_mount_stale` fires and points at `fix-ssh`.
  - So for a running container, just pin unconditionally. There is no need to prompt about SSH, which would only nag after every reboot.
  - This satisfies I1.
- **Stopped container, recorded path passes `-S`:** pin, and the start does not recreate.
  - With a live recorded path, SSH works.
  - With a stale file, the container starts and SSH hangs. The stale-mount warning then fires, because the live env differs from the label.
  - To also catch the stale-file case, use the probe `SSH_AUTH_SOCK="$recorded" ssh-add -l; rc -eq 2` as the "dead" test instead of `! -S`. It fails fast (about 4 ms) and matches `ssh_preflight()`'s existing semantics.
- **Stopped container, recorded path dead:**
  - A start without a recreate is impossible (Q1(d)).
  - So this *is* a recreate. Route it through the same consent gate as other stopped-container drift. On "yes", use `up -d` with the live value. On "no", abort with exit 1. The container is left untouched and stays `exited` with the same ID (verified after every failure above).
  - The prompt text should say *why*: the SSH agent socket the container was created with is gone. It should also mention that `fix-ssh` does the same thing non-interactively.
  - This satisfies I2: the user can always start the container, at the cost of a recreate, which Docker makes unavoidable.
- **Refinement for I3:** only offer the recreate if the live `SSH_AUTH_SOCK` itself passes the same liveness check.
  - If it doesn't, fail with a clear message, the same one `fix_ssh()` gives: `Host SSH agent is not reachable…`.
  - Otherwise the recreate would bake in a dead path. Docker Desktop would silently create an empty directory on the macOS host at that path, or an empty in-VM directory, and C3's `invalid spec` would appear for an unset value.
  - Optionally allow the recreate with a warning if the product would rather start without SSH than not start at all. That is a product decision.
- **Implementation cost:**
  - One `[ -S ]` builtin, or one `ssh-add -l` probe, on the recorded label value.
  - This runs in the same place the label is restored for pinning, before the drift gate. Dead means "don't pin": export the live value, and let the plan's config-hash drift predicate (Candidate A in `root-cause-investigation.md`) see the resulting hash difference and prompt.
  - Nothing new has to be taught to the gate, because a dead recorded socket simply shows up as ordinary drift.
  - The only SSH-specific additions are the prompt's explanatory line and the live-socket precondition.
- **Tests:** the pty harness from `root-cause-investigation.md` works as-is.
  - A dead recorded socket needs an agent under `$HOME`. Use `ssh-agent -a`, then `kill -TERM`. Scratchpad paths under `/private/tmp/claude-*` do not forward as sockets on this Docker Desktop.
  - That lets a spec assert both the prompt and "n → exit 1, same ID".

### (c) Alternatives tried or considered

- **A stable ai-sandbox-owned symlink as the bind source** (for example `~/.cache/ai-sandbox/<name>/ssh-auth.sock` pointing at the live socket, refreshed before each start). **This does not work on Docker Desktop.**
  - Docker Desktop resolves the symlink once, when the container is created.
  - With `sbl-link` created while `link` pointed at `a1`, I retargeted the link to `a2` (live, no keys), then to the launchd socket, then to a dangling path. After each change I ran `docker stop`/`docker start` on the same container ID. `ssh-add -l` kept listing a1's key every time, even with the link dangling.
  - Only a **new** container picked up the new target: `docker run -v …/link:/s` with link pointing at `a2` printed `The agent has no identities.`, rc=1.
  - So it would stop hash drift, but it cannot heal an existing container. It is also Desktop-specific.
- **Docker Desktop's `/run/host-services/ssh-auth.sock`.** This was already noted in `root-cause-investigation.md` as a larger behaviour change, and was not retested.
- **Re-creating a socket at the recorded path.** This is impossible for launchd paths, which live in root-owned `/var/run`, and is intrusive for others.

**Recommendation: 4a.**

- Pin whenever the recorded path passes the liveness check. For running containers, pin unconditionally.
- If the recorded path is dead and the container is stopped, fall through to the ordinary drift-consent flow using the live value, provided the live value is itself live. Otherwise fail with the `fix_ssh`-style "host SSH agent not reachable" message.
- Keep `fix-ssh` as the explicit, non-interactive remedy. It already works in both states.

## Side findings (out of scope, not acted on)

- **An existing latent failure, independent of pinning.** A user whose `SSH_AUTH_SOCK` is a *fixed* path (for example `ssh-agent -a ~/.ssh/agent.sock`, or 1Password's agent socket while 1Password isn't running) already hits the Q1(c) hard failure today, because label and env are equal. When the agent is down and its socket is removed, `start` of a stopped instance fails with the raw `runc` error and exit 1, and no hint is shown. The same liveness check would let the CLI print a friendly message there.
- **Stale socket file makes SSH hang.** When a container boots while the host path is a stale socket file, in-container `ssh-add -l` hangs (it was killed after more than 2m50s) instead of failing. On a container that was already running when the agent died, it fails fast with `communication with agent failed`. This is a Docker Desktop proxy behaviour, worth knowing when writing specs: always wrap in `timeout`.
- **Replaying `up -d` outside the CLI hits the 2ST6 handshake race.** A raw replay against a stopped container (Q1(e), first attempt) halted with `firewall-init sidecar did not signal completion within 60s`. That happened because it skipped the CLI's `reset_firewall_handshake`. This is expected and confirms that reset's purpose. It did not affect the SSH results, which were redone through the CLI.
