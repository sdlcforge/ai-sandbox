# Current State Findings

## Purpose and scope

Static (source- and history-only) findings gathered at planning time about the `<name> start` recreate-vs-restart symptom (followup `5bp3` part (c)). No Docker daemon was exercised to produce these notes. They exist to steer the root-cause research, not to stand in for it: every claim below about what Compose *does* is a hypothesis until the research reproduces it.

## A prior fix already targeted this symptom

Commit `67b5739` (2026-09-23, plan `lifecycle-egress-fixes`, task `phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle`) was explicitly titled as fixing "followup 9bYu / 5bp3(c)":

- Root cause it identified: the `ai.sandbox.profiles` label (`docker/docker-compose.yaml`, `${SANDBOX_PROFILES:-}`) was populated only on `create`, so it rendered empty on every later command. That changed Compose's `com.docker.compose.config-hash` and recreated the container on a bare `start`.
- Fix: `sandbox_profiles_label()` (`src/utils.sh`) derives `SANDBOX_PROFILES` from the effective `PROFILES` array for every command, and `running_config_matches()` compares it as its 17th field.
- Coverage: `test/integration/profiles_label_start_no_recreate_spec.sh` already asserts, for a `--profile base --profile mirror` instance, that both a bare `start` while running **and a bare `start` after an explicit `stop`** leave `docker inspect .Id` unchanged and print no `Recreate`.

The `5bp3` followup itself is dated 2026-09-13, before that fix. Commit `79db192` (2026-09-25) fixed parts (a) and (b) and recorded "(c) skipped, see report"; the DECIDED note was added the same day (`913b9a9`). Nothing in the repository records a reproduction of (c) **after** `67b5739` landed. Whether the symptom still reproduces on current source is therefore unknown and is the first thing the research must settle.

## Parts (a) and (b) have already landed

The planning intent lists `5bp3` parts (a) (leftover `~/.cache/ai-sandbox/<instance>/` on `delete`) and (b) (blank-named `firewall-init` rows in `instances ls`) as "separate, undecided" future work. Commit `79db192` already implemented both. This plan keeps them out of scope regardless; the discrepancy is reported to the manager.

## Compose config-hash inputs outside `running_config_matches()`

Compose recreates a container whenever the service's resolved config (its config-hash) differs from the hash label on the existing container, whether that container is running or stopped. `running_config_matches()` compares only the `ai.sandbox.*` identity labels listed in `docs/architecture.md`'s "Config persistence and restore" section. The following inputs also feed the `ai-sandbox` service's resolved config but are **not** compared there. Each is a candidate for a recreate that the launcher's own drift check does not see:

| Input | Where it enters the service config | Why it can change between two config-identical invocations |
|---|---|---|
| `SSH_AUTH_SOCK` | `ai.sandbox.ssh-auth-sock-host` label and the `${SSH_AUTH_SOCK}:/run/ai-sandbox/ssh-auth.sock` bind (`docker/docker-compose.yaml`) | The macOS launchd socket path rotates on logout/login, reboot, or a new `ssh-agent`. `docs/architecture.md`'s "SSH agent forwarding is decoupled from the host path" says the launcher deliberately does *not* auto-recreate on this drift and warns via `warn_if_ssh_mount_stale()` instead. But a changed bind source plus a changed label would make a plain `up -d` recreate anyway, which contradicts that documented design. |
| `docker-compose.generated.yaml` content | Plugin, `volume-maps`, and `file://` marketplace binds from `generate_volume_override()` (`src/volume-override.sh`), rewritten on every invocation | `docs/architecture.md` (Plugin mount generation / declared-mounts sections) states that drift in these sources "remains outside container identity". Compose still hashes the emitted `volumes:` list, so a new `~/.<plugin>` dot-dir, a `volume-maps` edit, or any ordering or path instability in the generated file would recreate. |
| `AI_SANDBOX_NETWORK_ALLOW`, `PROFILE_CAPABILITIES` (`AI_SANDBOX_CAPABILITIES`), `ANTHROPIC_API_KEY` | `environment:` entries on the `ai-sandbox` service | These are not compared directly. `PROFILE_COMPOSITION_HASH` probably covers the first two. `ANTHROPIC_API_KEY` is a host environment value that can differ between shells. |
| `AI_SANDBOX_CONFIG_B64` | `ai.sandbox.config` label | Deterministic `jq -n` output in principle. It is worth a byte-for-byte check across create and start, because `MODE_OVERRIDE` and similar values could render differently on create than on restore. |
| `AI_SANDBOX_IMAGE_TAG` / image ID | `image:` | Compared by `running_config_matches()`. `ensure_image()` can still rebuild a stale image in place under the same tag, and a new image ID makes Compose recreate. That recreate is legitimate, but the research must rule it out as the cause of a *spurious* one. |
| `AI_SANDBOX_LAN_CIDR`, `AI_SANDBOX_HOST_LISTEN_PORTS` | Labels and environment | Already compared, deliberately. A change is treated as intended drift (followup `yS0R`), not a spurious recreate. |

Two things are not candidates. `AI_SANDBOX_GITHUB_CIDRS` is scoped to the `firewall-init` sidecar only, deliberately, per `src/index.sh`'s comment above its resolution. Build `args:` do not contribute to a container's config-hash.

## Constraints any fix must honor

- A genuine config change against a stopped instance must still recreate, exactly as today. For a stopped container there is no `confirm_stop_running()` prompt, because nothing running is interrupted.
- The fail-closed firewall invariant must hold on a true restart. A restarted (not recreated) `ai-sandbox` container gets a fresh network namespace on `docker start`, so `firewall-init` (`network_mode: service:ai-sandbox`, `restart: "no"`) must still re-run and re-apply rules. The handshake reset (`should_reset_firewall_handshake()` / `reset_firewall_handshake()`) and `wait_for_container_ready()` must behave correctly on the restart path. `test/integration/firewall_handshake_restart_spec.sh` and `start_ready_wait_spec.sh` are the existing guards.
- `--remove-orphans` semantics (followup `iLwl`) must be preserved whenever the composition genuinely changes.
- `src/create.sh`'s `up -d` and `fix_ssh()`'s `up -d --force-recreate` are separate call sites. `fix-ssh` must keep force-recreating.
