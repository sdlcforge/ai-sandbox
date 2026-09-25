# Root-cause investigation: followup 5bp3(c), `start` recreating a stopped instance

## Purpose and scope

This note records a live-Docker investigation of followup `5bp3(c)`. It checks whether the symptom still reproduces on current `main` after commit `67b5739`, and identifies what still causes recreates. It is research only. Nothing in `src/` was changed.

## Conclusion (TL;DR)

- **The original symptom no longer reproduces.** The symptom was: a bare `stop` → `start` with no input changes recreates the container, on every instance. On current `main` (`b32b796`, which contains `67b5739`), a plain `stop` → `start` keeps the same container ID. That held for every setup tried: default instance, `base+mirror`, a different cwd, and volume-maps plus profile `mounts:`. Compose prints `Starting`/`Started`, never `Recreate`.
- **A pre-fix control confirms `67b5739` fixed it.** The same test on `67b5739^` (`328c192`) reproduces `Recreate`/`Recreated`. The only label that differs is `ai.sandbox.profiles`, which goes from `base,mirror` to empty. So `5bp3(c)` as filed ("observed on every instance") is already fixed.
- **Residual defect: host-state inputs still recreate the container silently.** Several inputs feed the `ai-sandbox` service's Compose config-hash but are not compared by `running_config_matches()`. When one of them changes between invocations, a bare `start` recreates the container:
  - for a **stopped** container, with no gate at all;
  - for a **running** container, silently, with no confirm prompt. This contradicts the documented "never auto-recreate a running container without consent" design.

  Confirmed live:
  1. `SSH_AUTH_SOCK` rotation (label `ai.sandbox.ssh-auth-sock-host` plus the bind source).
  2. `ANTHROPIC_API_KEY` set or changed (environment).
  3. Plugin dot-dir auto-mount drift: an `installed_plugins.json` entry plus an existing `~/.<plugin>` directory. This goes through `generate_volume_override()`.
  4. `~/.config/ai-sandbox/volume-maps` edits (also through `generate_volume_override()`).
  5. A profile `network.allow` edit (`AI_SANDBOX_NETWORK_ALLOW` environment). The composition hash does not include it, and there is no label for it.
- `generate_volume_override()` is **byte-deterministic** for identical host state (checked with `cmp` across create, stop and start, and across different cwds). Neither the generated compose file nor the ordering is the cause. Its output does depend on host state that is not compared.
- `AI_SANDBOX_CONFIG_B64` and `ai.sandbox.profiles` are stable across create, stop and start in every setup tried. `67b5739` works as designed beyond the one case its own spec covers.

## Environment

- Docker Engine 29.6.1, Docker Compose v5.3.0, context `default`, macOS. There were no environment problems: Docker was up, and the builds were quick because they were cache-backed.
- **Scratch checkout:** `git clone -b main` of the repo into the session scratchpad (`.../scratchpad/ais`) at `b32b796`, with `make build` run there. The main tree and the plan worktree were not touched; `git status` in the main tree is clean.
- **Pre-fix control clone:** `.../scratchpad/ais-prefix`, checked out at `67b5739^` = `328c192`.
- **Isolated HOME:** created with `TMPDIR=<scratch>/tmp test/integration/support/stage-home.sh` (the tests' own HOME-staging script). The staged HOME is `<scratch>/tmp/ai-sandbox-test-home`, and `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` was set. A private staged HOME was used so the real `~/.claude` and `~/.config` were never mounted and the shared `${TMPDIR}/ai-sandbox-test-home` fixture was not disturbed.
- **Wrapper:** `ais.sh` = `HOME=<staged> AI_SANDBOX_SKIP_PLUGIN_CHECK=1 <scratch>/ais/bin/ai-sandbox.sh "$@"`.
- **Snapshots:** `snap.sh <name>` records these fields of `ai-sandbox-<name>`:
  - `docker inspect` fields `.Id`, `.Created`, `.State.StartedAt`, `.State.Status`, `.Image`;
  - labels `com.docker.compose.config-hash`, `ai.sandbox.ssh-auth-sock-host`, `ai.sandbox.profiles`, `ai.sandbox.config`.
- **Consent-prompt detection:** `confirm_stop_running()` auto-confirms when stdin is not a TTY. To see whether the gate is reached, runs used `printf 'n\n' | script -q /dev/null ais.sh <name> start`, which gives a real pty and answers "no".
  - **Positive control:** `start --allow-egress 1.2.3.4:443` against a running instance under the same harness printed `About to stop the running sandbox and recreate it with the requested options. Continue? [y/N] Aborted.`, exited 1, and left the container unchanged.
  - So when the output shows no prompt, the gate really was bypassed.
- **Cleanup:** all `rri-*` instances were deleted (container, network and volumes are gone), the scratch-HOME images were removed, and the temporary `ssh-agent` was killed. Nothing was left in `docker ps -a`, `docker volume ls` or `docker network ls`.

## Q1: does `create` → `stop` → `start` recreate?

Each `start` below was run with no flags against a stopped container.

| Setup | Instance | Compose output of `start` (verbatim, `ai-sandbox` + sidecar) | `.Id` before → after | Result |
|---|---|---|---|---|
| A. default, no profile | `rri-default` | `Container ai-sandbox-rri-default Starting` / `Started`; `...-firewall-init-1 Starting` / `Started` | `2731d297…` → `2731d297…` (Created `22:15:43.131Z` unchanged) | no recreate |
| B. `--profile base --profile mirror` | `rri-bm` | `Container ai-sandbox-rri-bm Starting` / `Started`; sidecar `Starting` / `Started` | `ee062aad…` → `ee062aad…` | no recreate |
| C1. A, but `start` run from `cd /` (created from `~/playground`) | `rri-default` | `Starting` / `Started` | unchanged | no recreate |
| C2. A, but `start` with a different `SSH_AUTH_SOCK` | `rri-default` | `...-firewall-init-1 Stopping/Stopped`, **`Container ai-sandbox-rri-default Recreate` / `Recreated`**, sidecar `Recreate/Recreated`, then `Starting/Started` | `2731d297…` → `a8f2b991…` | **RECREATED** |
| C3. B, but `start` with `SSH_AUTH_SOCK` unset | `rri-bm` | `level=warning msg="The \"SSH_AUTH_SOCK\" variable is not set…"` then `invalid spec: :/run/ai-sandbox/ssh-auth.sock: empty section between colons` (exit 1) | unchanged, stays stopped | hard failure (separate issue) |
| E. `base+mirror+rrimounts` with volume-maps (2 entries) and a profile `mounts:` (1 rw, 1 ro) | `rri-mnt` | `Image … Building/Built` (see Q1(d)), `Container ai-sandbox-rri-mnt Starting/Started` | `3907a13c…` → `3907a13c…` | no recreate |
| P. **pre-fix control** `67b5739^`, `base+mirror` | `rri-pre` | `…firewall-init-1 Stopping/Stopped`, **`Container ai-sandbox-rri-pre Recreate` / `Recreated`**, … | `b2b2c788…` → `55a181ca…`; `profiles=base,mirror` → `profiles=` | **RECREATED** (original symptom) |

Snapshot diff for A (after `create` vs after `stop` → `start`). Only `StartedAt` differs:

```
3c3
< StartedAt=2026-09-25T22:15:43.756091049Z
---
> StartedAt=2026-09-25T22:16:07.382765171Z
```

In A, B, C1 and E the generated compose file was `cmp`-identical across create, stop and start. In A, B and E the config label and the profiles label were unchanged. For B the decoded config was `{"version":1,"profiles":["base","mirror"],"mode":"",…,"claude_credentials":false}`, identical before and after.

### Q1(d): incidental rebuild

- A, B, C1, C2 and D: no `Image … Building` line in any `start` log.
- **E: every `start` rebuilds.** `ensure_image` → `is_build_stale` returns stale on every run.
  - The user profile YAML's mtime is `22:19:14Z`. The image's `.Created` stays `22:15:42.127Z`: BuildKit keeps the cached `Created` time when the cache is fully hit, even across the `LABEL ai.sandbox.profile-hash` change.
  - The staleness check is therefore true forever.
  - The rebuild produced the **same image ID** (`sha256:73cdabbe…`), so it did not confound the recreate signal: E still showed `Starting`/`Started`, and later `Running` on a running instance.
- This is a separate performance and latent-risk issue. See "Side findings".

## Q2: what input differs for each recreate?

### C2: `SSH_AUTH_SOCK`

Snapshot diff for the stopped-container `start` with `SSH_AUTH_SOCK=<scratch>/alt.sock`, where the original value was `/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners`:

```
< config-hash=93b2452e5ccde7cd04343cf0125b9d69b071d7ae1f7d764a2e64f34877dfd6b3
< ssh-auth-sock-host=/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners
---
> config-hash=c910e61048b6d2d79d609e4e641f03395ea854c9f92b24a59085f78b58d7fad8
> ssh-auth-sock-host=/private/tmp/claude-502/…/scratchpad/alt.sock
```

The bind source changed too:

```
< {"Type":"bind","Source":"/var/run/com.apple.launchd.V2UPFJ2zwM/Listeners","Destination":"/run/ai-sandbox/ssh-auth.sock",…}
> {"Type":"bind","Source":"/private/tmp/…/scratchpad/alt.sock","Destination":"/run/ai-sandbox/ssh-auth.sock",…}
```

Diff of `docker compose config ai-sandbox` output (run through the forwarding verb, `ais.sh rri-default config ai-sandbox`) under the two socket values. Everything else was held identical:

```
77c77
<       ai.sandbox.ssh-auth-sock-host: /var/run/com.apple.launchd.V2UPFJ2zwM/Listeners
>       ai.sandbox.ssh-auth-sock-host: /private/tmp/…/scratchpad/alt.sock
94c94
<         source: /var/run/com.apple.launchd.V2UPFJ2zwM/Listeners
>         source: /private/tmp/…/scratchpad/alt.sock
```

`ais.sh rri-default config --hash ai-sandbox` gives `93b2452e…` under the original socket and `c910e610…` under the alternate one. Each matches the container's live `com.docker.compose.config-hash` byte for byte. The same config output rendered from `cd /` instead of `~/playground` was byte-identical to the one from `~/playground`, so cwd has no effect.

### Other confirmed inputs (Q3 runs, config-hash diffs)

| Input changed (nothing else) | `config-hash` before → after | Where it enters the `ai-sandbox` service |
|---|---|---|
| `ANTHROPIC_API_KEY` unset → `rri-dummy-not-a-key` | `8e45c969…` → `1241a89a…`, then back to `8e45c969…` when unset again (stopped case also `Recreated`) | `environment: ANTHROPIC_API_KEY` |
| `~/.config/ai-sandbox/volume-maps` added (2 entries) | `93b2452e…` → `8e45c969…` | `generate_volume_override()` source 1 |
| `~/.claude/plugins/installed_plugins.json` lists `rrifake@rri-mkt`, and `~/.rrifake/` exists | `b75abca5…` → `60ea3389…`; the generated file gains `- '…/.rrifake:…/.rrifake'` | `generate_volume_override()` source 3 |
| Profile `rrimounts.yaml` gains `network: {allow: [example.com]}` | `3734edd3…` → `6a125aba…`; container env `AI_SANDBOX_NETWORK_ALLOW=` → `AI_SANDBOX_NETWORK_ALLOW=example.com`; image unchanged (so the composition hash, and therefore `ai.sandbox.profile-hash`, is unchanged) | `environment: AI_SANDBOX_NETWORK_ALLOW` |

### Inputs checked and found stable or harmless

- **`ai.sandbox.profiles`:** stable in A (`""`), B (`base,mirror`) and E (`base,mirror,rrimounts`), across both stopped and running starts. The pre-fix clone flips it to empty (P), which confirms this was the original cause.
- **`AI_SANDBOX_CONFIG_B64` (`ai.sandbox.config`):** stable from create to start in A, B, E, P and I.
- **`generate_volume_override()`:** output is `cmp`-identical across repeated invocations with identical host state. Source 1 is read in file order and source 3 is `jq keys[] | sort -u`. It uses absolute `$HOME`-derived paths, which are stable because `HOME` is fixed. The generated compose file is *regenerated* on every invocation but is not *non-deterministic*.
- **`PROFILE_CAPABILITIES`:** a capability change also changes the composition hash, so the image tag changes and `running_config_matches()` catches it. It was not exercised separately.
- **`START_DIR`, `HOST_TZ`, `GIT_USER_*`, tool versions:** `START_DIR` is not referenced in any compose file, and the C1 cwd test confirms cwd has no effect. The rest are only `build.args`. As I understand Compose v2, its `ServiceHash` drops `build` before hashing, but I did not test that live here: none of these values changed between runs.
- **`AI_SANDBOX_GITHUB_CIDRS`:** only on `firewall-init`, by design, so it is harmless to `ai-sandbox`.

## Q3: does an uncompared input silently recreate a RUNNING, "matching" container?

**Yes, for every input in the Q2 table.** Every run used the pty harness with a queued "n", so a prompt would have aborted the run.

| Run | Running instance, change made | Prompt shown? | Compose | `.Id` before → after |
|---|---|---|---|---|
| D | `rri-default` (created with `alt.sock` in C2), `start` with the original `SSH_AUTH_SOCK` | **no** (`grep -c 'About to'` = 0) | `Recreate` … `Recreated` for `ai-sandbox` and the sidecar | `a8f2b991…` → `a3759d43…` |
| G | `rri-default`, volume-maps added after it was created | **no** | `Recreated` ×2 | `a3759d43…` → `fa020ef1…` |
| F | `rri-bm`, fake plugin dot-dir added | **no** | `Recreated` ×2 | `a62f3fd0…` → `84c20cdd…` |
| H | `rri-default`, `ANTHROPIC_API_KEY=rri-dummy-not-a-key` | **no** | `Recreated` ×2 | `fa020ef1…` → `03f6b9c8…` |
| I | `rri-mnt`, profile `network.allow` edited | **no** | `Recreated` | `3907a13c…` → `32b8a955…` |
| control | `rri-default`, `--allow-egress 1.2.3.4:443` | **yes**, then `Aborted.`, exit 1 | none | unchanged |

Additional consequences:

- **`warn_if_ssh_mount_stale` never fires on `start`/`enter`.** It runs *after* `up -d`, and by then Compose has already recreated the container with the new socket, so the label matches again (D: `grep -c 'warn: host SSH_AUTH_SOCK'` = 0).
  - The documented "warn, point at `fix-ssh`, deliberately don't auto-recreate" behaviour (docs/architecture.md, "SSH agent forwarding is decoupled from the host path") is effectively not in effect for `start`/`enter`. It only works for `attach`.
- **The firewall-handshake reset is skipped on these silent recreates.** `should_reset_firewall_handshake()` returns false because `running_config_matches()` wrongly says "matches", so `reset_firewall_handshake()` is skipped, yet `ai-sandbox` genuinely restarts.
  - That reopens the `2ST6` stale-token window: a leftover `expected-token` from the previous lifecycle is present when the new boot's `firewall-init` starts.
  - None of the runs here hit a handshake timeout (all exited 0), but the protection is bypassed.
- For contrast, with `wait_for_container_ready` passing (exit 0), every non-recreate `Starting` path (A, B, C1, E) completed the firewall handshake and the `cont-init.d` chain on the restarted container's fresh network namespace.

## Q4: viable fixes for the confirmed causes

The confirmed causes share a single structural gap. `running_config_matches()` compares a hand-maintained list of labels, while Compose recreates based on a hash of the *entire* rendered service config (plus the image ID). Every input that is in the second set but not the first causes a silent recreate. Fixing inputs one at a time has already happened twice (`9bYu`, `yS0R`) and keeps missing new ones.

### Candidate A (recommended core): compare Compose's own config-hash

Before `up -d`, compute the expected hash with:

```
docker compose -p "$COMPOSE_PROJECT" $COMPOSE_FILES config --hash ai-sandbox
```

and compare it to the container's `com.docker.compose.config-hash` label. Also compare the container's `.Image` to `docker image inspect -f '{{.Id}}' "$AI_SANDBOX_IMAGE_TAG"` after `ensure_image`. The label and the `config --hash` output were confirmed to match byte for byte (`93b2452e…`, `c910e610…`, above).

- **What it gives:**
  - It is a complete predicate for "will `up -d` recreate `ai-sandbox`", for both running and stopped containers, and it covers future inputs automatically.
  - The existing labels stay useful for *explaining* what differs in the prompt message.
- **Placement:** add it to `running_config_matches()` (or add a new `compose_would_recreate()` and keep the label comparison for diagnostics). It has to run after `ensure_image`, because a rebuild with a different image ID is also a recreate. Today the gate runs *before* `ensure_image` (src/index.sh:816 vs 819).
- **Stopped case:** apply the same predicate to an existing stopped container, for example `is_container_running_or_stopped && ! compose_config_matches`. Then either:
  - prompt, and on "no", bring the container up with `up -d --no-recreate --remove-orphans`; or
  - prompt, and on "no", abort.

  Either way there is no silent recreate. Whether a stopped container even needs a prompt, given that recreate only loses the writable layer, is a product decision. The followup's "silently loses whatever was inside it" framing argues for prompting.
- **Firewall-init:** unaffected. The predicate only reads state. The `up -d` call itself does not change, so `firewall-init` is still (re)started into the fresh network namespace whenever `ai-sandbox` restarts. Its own hash, which includes `AI_SANDBOX_GITHUB_CIDRS`, keeps being refreshed as today.
- **`should_reset_firewall_handshake()`:** gets *more* correct. It inherits the stricter predicate, so the reset now runs on every real `ai-sandbox` restart, including the ones that are silent today.
- **`wait_for_container_ready()`:** unaffected, because its `StartedAt`-freshness logic is path-independent.
- **`--remove-orphans`:** preserved, since the `up -d` flags are unchanged.
- **Costs:**
  - One extra `docker compose config --hash` per `start`/`enter`, a local parse with no daemon round-trip for rendering.
  - Coupling to Compose's hash semantics. These are stable, since they underpin `up`'s own behaviour, but are not a documented public contract. The hash already varies across Compose versions, so a Compose upgrade would trigger one prompt per instance, which is acceptable.

### Candidate B (per-input, needed in addition to A for SSH): pin `SSH_AUTH_SOCK` for existing containers

Candidate A alone would turn every launchd socket rotation (logout, reboot, Docker Desktop update) into a recreate prompt. The documented intent is "warn, and let the user run `fix-ssh`".

- **Fix:** for commands other than `create` and `fix-ssh` against an existing container, render the compose file with the recorded `ai.sandbox.ssh-auth-sock-host` label value instead of the live `SSH_AUTH_SOCK`. For example, introduce `AI_SANDBOX_SSH_AUTH_SOCK_HOST`, used by `docker-compose.yaml`'s label and bind, and restored from the label the same way `restore_saved_config()` restores other inputs.
- **Result:** the config-hash stays unchanged, the container is not recreated, and `warn_if_ssh_mount_stale` (which compares the label with the *live* `SSH_AUTH_SOCK`) fires as documented. `fix-ssh` keeps using the live value and `--force-recreate`.
- **Firewall, readiness and `--remove-orphans`:** unaffected (compose render input only).
- **Also fixes C3:** an unset `SSH_AUTH_SOCK` on an existing container would reuse the recorded value instead of producing `invalid spec`. `create` with an unset value still needs its own handling.
- **Alternative:** Docker Desktop's stable `/run/host-services/ssh-auth.sock` magic path removes rotation entirely. However, it only forwards the launchd agent, not an arbitrary `SSH_AUTH_SOCK` (such as a 1Password agent), and it is Docker Desktop-specific, so it is a larger behaviour change.

### Candidate C: per-input label additions (the pattern `9bYu`/`yS0R` used)

Add comparisons for the confirmed inputs:

- the effective emitted mount list (for example an `ai.sandbox.effective-mounts` label, or compare against `.Mounts`);
- `AI_SANDBOX_NETWORK_ALLOW`;
- `ANTHROPIC_API_KEY`. Compare the live `.Config.Env` entry rather than a new label, since this codebase deliberately never labels or fingerprints secrets. See the `ai.sandbox.claude-credentials` comment in docker/docker-compose.yaml.

This works, with the same firewall, readiness and `--remove-orphans` properties as A, but it is the approach that has already missed inputs twice. It is only worth choosing if A's Compose-hash coupling is rejected.

### Candidate D: `up -d --no-recreate` / `docker compose start` as the default stopped path

This is **not recommended as a default.**

- `--no-recreate` applies to all services, so `firewall-init` would also not be recreated. It would restart with a stale `AI_SANDBOX_GITHUB_CIDRS` environment, defeating the refresh that the `firewall-init`-only placement of that variable relies on.
- It would also silently ignore an explicit `start --profile X` on a stopped instance, violating "explicit invocation always wins".
- `docker compose start` additionally skips `--remove-orphans` and cannot create a missing sidecar.

It is only appropriate as the "user declined the recreate" branch of A, scoped as `up -d --no-recreate --remove-orphans`. There the stale sidecar environment is the accepted cost of declining, and the firewall is still re-applied, because an exited sidecar is restarted and joins the new network namespace.

### Suggested shape for the plan

1. Candidate A for both running and stopped containers.
2. Candidate B for `SSH_AUTH_SOCK`.
3. Regression specs, one per confirmed input:
   - `SSH_AUTH_SOCK` rotation: stopped no-recreate plus a warning, and running no-recreate plus a warning;
   - `ANTHROPIC_API_KEY`, volume-maps, plugin dot-dir and `network.allow`: a prompt fires, and "n" aborts with the ID unchanged;
   - plus the existing `profiles_label_start_no_recreate_spec.sh`.

   Use the `script`-pty harness from this note, or `AUTO_YES` inversion, to observe the gate.

## Q5: what did not reproduce

The original `5bp3(c)` symptom (bare `stop` → `start` with no input change recreates) did **not** reproduce for:

- A (default instance);
- B (`base+mirror`);
- C1 (different cwd);
- E (volume-maps plus profile `mounts:`);
- the running-instance bare `start` (E, second run: `Container ai-sandbox-rri-mnt Running`).

In all of these the container ID stayed the same and Compose printed `Starting`/`Started` or `Running`. It reproduces only on the pre-fix `67b5739^` build (P). `5bp3(c)`-as-filed can be closed as fixed by `67b5739`. The residual host-state recreates above are a genuinely separate, still-open defect class.

## Side findings (out of scope, not acted on)

- **C3:** `start` with `SSH_AUTH_SOCK` unset fails outright with `invalid spec: :/run/ai-sandbox/ssh-auth.sock: empty section between colons` (Compose warns `The "SSH_AUTH_SOCK" variable is not set`). There is no friendly error.
- **Perpetual rebuild:** `is_build_stale()` compares input mtimes against the image's `.Created`, and BuildKit preserves `.Created` on a fully cached rebuild. So once any profile YAML (or other input) is newer than the first cached build, *every* `start` rebuilds (seen in E). Each rebuild is harmless while the image ID stays the same. If the builder cache is pruned, the rebuild yields a new image ID and therefore a recreate.
- **`network.allow`:** the profiles spec says `network.allow` is "excluded from the hash, and likewise carr[ies] its own `ai.sandbox.*` label". No such label exists in docker/docker-compose.yaml, which is the doc/code mismatch behind Q3 run I.
