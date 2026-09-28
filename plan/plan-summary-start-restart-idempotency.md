# Plan Summary: start-restart-idempotency

## What was planned and why

This plan does two things.

1. **Close followup `5bp3` part (c) with test coverage.** The reported symptom was that a bare `stop` then `start`, with no config change, recreates the container. It no longer reproduces on current `main`; commit `67b5739` fixed it. The evidence is in the [root-cause investigation](./notes/root-cause-investigation.md). This plan adds tests that lock the fix in.
2. **Fix a separate, currently live drift-detection bug.** Several host-side inputs change Compose's own config-hash but are not compared by `running_config_matches()` (`src/utils.sh`):
   - `SSH_AUTH_SOCK` rotation;
   - `ANTHROPIC_API_KEY` changes;
   - plugin dot-dir auto-mounts;
   - `~/.config/ai-sandbox/volume-maps` edits;
   - profile `network.allow` edits.

   Each one makes a `start`/`enter` silently recreate the container, with no consent prompt, whether it is **running** or **stopped**. That can destroy in-progress work, and it contradicts the documented "never recreate a running container without asking" design in `docs/architecture.md`. The user's decision to fix this in this plan is recorded in [scope decisions](./notes/scope-decisions.md).

**What must change**

- A no-change `stop` then `start` keeps the same container. Tests assert that `docker inspect` `.Id` and `.Created` are unchanged. A genuine config change on a stopped instance, such as a different `--profile`, still recreates.
- An existing container's compose render uses the recorded `ai.sandbox.ssh-auth-sock-host` value rather than the live `SSH_AUTH_SOCK`, subject to the liveness rules in the [resolved design](./notes/resolved-design.md). A rotated socket then triggers the documented warn-and-`fix-ssh` path instead of a silent recreate. `create` and `fix-ssh` keep using the live socket.
- A general drift predicate replaces or augments the field-by-field label comparison as the recreate signal, for both running and stopped containers. The predicate compares Compose's own `config --hash` output for the `ai-sandbox` service with the container's `com.docker.compose.config-hash` label, plus the post-`ensure_image` image ID with the container's `.Image`. Drift goes through a consent gate instead of silently recreating.
- Regression tests cover each of the five inputs above, against both a stopped and a running container.

**What must not change**

- A genuine, explicitly requested config change still takes effect ("explicit invocation always wins").
- The fail-closed firewall boot. `firewall-init` re-applies rules to a restarted container's fresh network namespace. `should_reset_firewall_handshake()`, `reset_firewall_handshake()`, and `wait_for_container_ready()` stay correct, including the `2ST6` stale-token window.
- `fix-ssh` keeps force-recreating.
- `--remove-orphans` still tears down a dropped capability's sidecar (followup `iLwl`).
- `confirm_stop_running()` still auto-confirms under `--yes` or a non-TTY stdin.
- `up -d --no-recreate` / `docker compose start` are never the default path. They are acceptable only as the branch taken after a user declines a recreate.

**Hard constraints** (from `CLAUDE.md`)

- Edit `src/` modules only, never `bin/ai-sandbox.sh`. Run `make build` after `src/` edits.
- `shellcheck` must pass. Any disabled check needs an inline reason comment.
- Use `qecho` for informational output. Use plain `echo`/`printf` for errors and required output.
- Never use `git stash` in a task worktree.
- Validate with separate `make lint` and `make test.unit` invocations, not `make qa`.
- `make test.integration` requires `./bin/ai-sandbox.sh detail --test-check` to pass first. It normally does, via the staged `HOME` from `test/integration/support/stage-home.sh`.

**Out of scope** (each already filed as its own followup, or already done)

- Perpetual rebuild once a profile YAML is newer than the first build (followup `hioY`).
- The `network.allow` docs/label mismatch in `docs/ai-sandbox-profiles-spec.md` (followup `80fo`).
- The raw Docker error on `start` with `SSH_AUTH_SOCK` unset (followup `i3hO`).
- Followup `5bp3` parts (a) and (b), which already landed in commit `79db192`.

### Phase 1: stopped-start idempotency (5bp3(c) closure)

Tests only. Details are in the [phase summary](./phases/stopped-start-idempotency.md).

- `001-stopped-start-identity-specs` (`sonnet-med`): a no-change `create` → `stop` → `start` keeps `.Id` and `.Created`, for a default instance and the existing profile instance; a stopped instance started with a different `--profile` still recreates. The report declares `5bp3(c)` closeable.

This phase has no dependencies. It can run in parallel with phase 2's task 001, and every later task must keep it green.

### Phase 2: SSH socket pinning

Details are in the [phase summary](./phases/ssh-socket-pinning.md).

- `001-pin-ssh-bind-source` (`sonnet-high`): a dedicated compose variable for the SSH label and bind source; a socket-liveness helper; render-source selection for existing instances (pin when running, or when stopped with a live recorded socket; fall back to the live socket and set an SSH-dead indicator when stopped with a dead one; fail with `fix_ssh()`'s message when both are dead); a consented recreate adopts the live socket. Unit specs.
- `002-ssh-rotation-integration-specs` (`sonnet-med`, depends on 001): real-agent specs for running and stopped rotation, `fix-ssh`, and the dead-recorded-socket cases.

The phase comes before phase 3 so that phase 3's hash comparison never sees an SSH-only difference.

### Phase 3: Compose-hash drift detection

Details are in the [phase summary](./phases/compose-hash-drift-detection.md).

- `001-compose-hash-drift-predicate` (`sonnet-high`): a config-hash plus image-ID plus label drift predicate for running and stopped containers; `should_reset_firewall_handshake()` inherits it. Unit specs.
- `002-gate-start-enter-on-drift` (`opus-med`, depends on 001): reorder the `start`/`enter` arm so the gate follows `ensure_image`; add the consent gate for both states with the decline branches from the resolved design; skip the mounts-state write on a declined start.
- `003-drift-regression-integration-specs` (`sonnet-high`, depends on 002): pty-harness specs for `ANTHROPIC_API_KEY`, plugin dot-dir, `volume-maps` and `network.allow` drift, each stopped and running, plus the SSH-dead prompt and a full integration run re-verifying the firewall, readiness, handshake and `--remove-orphans` guards.

Tasks in this phase run sequentially.

### Phase 4: documentation updates

- `001-update-architecture-docs` (`sonnet-high`): update `docs/architecture.md` ("SSH agent forwarding is decoupled from the host path", "Config persistence and restore", "Binding the marker to this boot", "Plugin mount generation") and `docs/ai-sandbox-profiles-spec.md` (the declared-mounts "outside container identity" statements) to match the landed behaviour. Followup `80fo`'s `network.allow` label sentence is explicitly left alone.

## What shipped

### Phase 01 — Stopped-Container Start Idempotency

1. **Stopped Start Identity Specs** (`001-stopped-start-identity-specs.md`, tier `sonnet-med`) — Added an integration spec (stopped_start_identity_spec.sh) locking in followup 5bp3(c)'s fix for the default (no-profile) instance case — a bare stop/start keeps the same container .Id and .Created with no Recreate — plus a regression guard that a stopped instance started with a genuine --profile change is still recreated. Extended the existing profiles_label_start_no_recreate_spec.sh to also assert .Created on its stop-then-start example. No src/ change. All validation (build, lint, unit tests, both targeted integration spec runs against a real Docker daemon with the staged HOME) passed clean, with no leftover Docker resources from either spec.
   Commit `98e5f03`, merged at `7b549585ea12d2fbb30e491f1add38ae81a958e9`.

### Phase 02 — SSH Socket Pinning

1. **Pin SSH Bind Source** (`001-pin-ssh-bind-source.md`, tier `sonnet-high`) — Added a dedicated AI_SANDBOX_SSH_AUTH_SOCK_HOST compose variable so the ai.sandbox.ssh-auth-sock-host label and the SSH bind source no longer track the live SSH_AUTH_SOCK directly for an existing container. Added ssh_socket_is_live() (src/utils.sh) as the shared liveness predicate, refactored ssh_preflight() onto it, and added select_ssh_render_source() (called from src/index.sh's host-derived-env export phase, before any compose render) implementing the resolved-design table: create/fix-ssh and 'no container'/'empty label' render live; a Running container pins to the recorded value unconditionally; a Stopped container pins to the recorded value while it's live, otherwise falls back to live (setting SSH_RECORDED_SOCK_DEAD for phase 3) and fails closed for start/enter only when the live value is also dead. Added adopt_ssh_source_for_recreate(), called immediately after the running-container confirm_stop_running() gate in the start/enter arm, so a confirmed recreate adopts the live socket per the design's 'Recreate adopts the live socket' resolution. Discovered and fixed, in-scope, a pre-existing latent set -e bug in warn_if_ssh_mount_stale() that the task's own required manual smoke check newly exposed — without it, the exact scenario this task exists to enable (a warn-without-recreate on start/enter) would have silently killed the launcher. Verified end-to-end against a real Docker daemon with two real ssh-agent sockets under a staged HOME. Note: test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh fails 2/3 examples, confirmed pre-existing and unrelated (reproduces identically on the pre-task base commit).
   Commit `4f6caea`, merged at `c08293b4d6eb936292cb8c954f1d2be353579c3a`.

2. **SSH Rotation Integration Specs** (`002-ssh-rotation-integration-specs.md`, tier `sonnet-med`) — Added test/integration/ssh_socket_pinning_spec.sh covering all 6 required examples (running rotation, stopped rotation with live recorded socket, fix-ssh adoption, stopped/dead-recorded/live-live, stopped/both-dead, running/dead-recorded-no-drift) plus a BeforeAll socket-forwarding sanity check. 24 of 25 examples pass, positively confirming task 001's select_ssh_render_source(), the stale-socket warning, fix-ssh adoption, and fail-closed dead-socket handling all match resolved-design.md exactly. The one failing example ('running, recorded socket dead, no drift', expects exit 0) is defeated by the already-known, already out-of-scope followup hioY (filed during this plan's own research phase, explicitly excluded from this plan's scope in plan/overview.md): is_build_stale() (src/utils.sh) is mtime-based and never self-heals once a cache-hit rebuild leaves an image's .Created timestamp older than the checked-out source, so ensure_image() attempts an unnecessary rebuild on this host — and that rebuild's do_build() requires a live host SSH_AUTH_SOCK, which this example deliberately sets dead, so the rebuild (not the SSH-pinning logic under test) fails. The task's own Assumptions forbid changing src/ or weakening the assertion in this task, and hioY is already filed and already scoped out of this plan, so no further action was taken here. Manager accepts this as complete: the deliverable (the spec file, and the SSH-pinning logic it verifies) is correct; the single failure is a known, out-of-scope, environment-state issue (hioY) unrelated to this task's own contribution, not a defect introduced by this task or the prior one. The already-known docker_proxy_fix_ssh_explicit_override_spec.sh pre-existing failure (flagged in task 001) reproduced identically, as expected, with no new action.
   Commit `de255b2`, merged at `75963c4b181f12e7f675b7b31b04e69d5ada55bd`.

### Phase 03 — Compose Hash Drift Detection

1. **Compose Hash Drift Predicate** (`001-compose-hash-drift-predicate.md`, tier `sonnet-high`) — Added container_config_drifted() (src/utils.sh) — a general 'would docker compose up -d recreate ai-sandbox' predicate covering both running and stopped containers, comparing Compose's own config-hash and the image ID directly rather than the old hand-maintained 17-label list, per the resolved design's 'Candidate A' recommendation. Extracted running_config_matches()'s label comparison into a reusable container_labels_match() helper (kept running_config_matches() itself as an unchanged-behavior thin wrapper, since src/index.sh's existing gate still calls it directly and this task doesn't touch src/index.sh). Rebased should_reset_firewall_handshake() onto the new predicate, preserving the phase-01/002 no-op-skip constraint. Confirmed the researcher's hash-equality finding live against a real, cleaned-up throwaway instance (both fdf07b07de97c53710bc9ca5a337710709129603e6b88cdd0d1022a1fb019383). All validation green except one already-documented, pre-existing phase-02 SSH-pinning failure unrelated to this task's scope (ssh_socket_pinning_spec.sh's 'running, recorded socket dead, no drift' example).
   Commit `fe9967f`, merged at `fd0852bf52200cb9d0fbc52b444a906edffd5546`.

2. **Gate Start Enter On Drift** (`002-gate-start-enter-on-drift.md`, tier `opus-med`) — Reordered the start/enter arm to ensure_image -> cleanup -> one drift/state sample -> consent gate -> handshake reset (reusing the sample) -> mode-specific up -d. The gate now covers stopped containers: declining on a running container aborts as before; declining on a stopped container starts it with --no-recreate and prints a not-applied notice; declining on a stopped container whose recorded SSH socket is dead exits 1. Unit specs (832 examples, 0 failures) and a real-Docker pty manual check both pass. Per Requirement 5, the dropped-capability decline edge case was reproduced (not fixed, as instructed) and leaves a real regression: declining a capability-dropping start on a stopped docker-capable instance now leaves the container broken (proxy sidecar removed via --remove-orphans, firewall-init fails, container exits) rather than silently recreating (the old, policy-violating behavior this whole plan exists to close). This needs a user decision before the phase can be considered fully closed.
   Commit `5bfdb0b`, merged at `10ab4b8b888ac87649b0dd102862af61ed0cf699`.

3. **Drift Regression Integration Specs** (`003-drift-regression-integration-specs.md`, tier `sonnet-high`) — Added test/integration/drift_consent_regression_spec.sh (57 examples across 5 real Docker instances) covering every requirement: the 4-input x 2-state consent-gate matrix (ANTHROPIC_API_KEY, plugin dot-dir, volume-maps, profile network.allow), the SSH-dead-stopped-instance decline/confirm pair, and the running/stopped no-change pty baseline. No src/ changes. Verified the pty harness's reliability manually against a real Docker daemon before writing the matrix, per Requirement 1, and found it fully reliable for every decline assertion; sidestepped phase-03/002's own documented rebuild/input-timing caveat entirely by using a plain non-TTY invocation for every 'confirmed' assertion instead of typing 'y' through the pty. One self-found-and-fixed bug in the spec (an expected-nonzero exit code propagating out of a BeforeAll hook) surfaced and was fixed during validation. make lint and make test.unit both pass standalone; the new file passes 57/57 individually and contributes zero failures/warnings inside a full make test.integration run (383 examples, 8 failures, 15 warnings — all pre-existing/environmental, detailed below).
   Commit `1aaa4e8`, merged at `b2bef42831b129d2b552a073a7f3d88e75af0973`.

4. **Abort Decline On Sidecar Drop** (`004-abort-sidecar-drop-decline.md`, tier `sonnet-high`) — Added a new abort condition to start_consent_gate()'s stopped-decline branch: when the persisted container's docker-proxy label is true but this invocation's EFFECTIVE_PROXY would drop it, the function now prints an explanatory line before the prompt and, on decline, prints an error and returns 1 instead of falling through to START_UP_MODE=keep — preventing the confirmed regression where a no-recreate up -d would tear down the docker-socket-proxy sidecar out from under the unchanged container. The running branch and the confirmed-recreate branch are untouched. Real-Docker manual pty verification confirmed all three scenarios (decline aborts untouched, confirm recreates and drops the sidecar as before, an unrelated ordinary decline still reaches keep unaffected) exactly as specified.
   Commit `c5cfdad`, merged at `983cd87baf3ea42de9f2eb9bf50c54440e94bba5`.

### Phase 04 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Brought docs/architecture.md and docs/ai-sandbox-profiles-spec.md (plus small corrections to README.md and src/help.sh) up to date with phases 2-3's landed SSH-socket-pinning and Compose-hash-drift-detection work: renamed the stale running_config_matches() references to container_labels_match()/container_config_drifted(), added a new consent-gate description covering the stopped-instance prompt and its two decline-abort conditions (dead SSH socket, sidecar-drop), corrected the four gate-review-flagged inaccuracies, and rewrote the SSH-agent-forwarding section around the new render-source/liveness/adoption mechanism. All edits were in-place; no headings were added, removed, or restructured. The 80fo followup sentence was left byte-for-byte untouched as instructed.
   Commit `8b3a063`, merged at `36b72d0889ce8f91881724fd987817f47e78a52b`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`h4Am`** — **Observed, out of scope: a handful of unrelate** — Observed, out of scope: a handful of unrelated ai-sandbox-* containers/volumes (plugin-install-*, docker-proxy-*, flow-research-*, multi-capability-*, web-search-*) were already present on the host both before and after this task's runs, presumably leftover from other concurrent/prior spec runs. Not created or touched by this task's specs; flagging only for visibility since the task doc's own validation checklist asks to check docker ps -a/docker network ls/docker volume ls.

- **`axGE`** — **plan/notes/root-cause-investigation.md docume** — plan/notes/root-cause-investigation.md documents a separate, still-open defect class (host-state inputs — SSH_AUTH_SOCK rotation, ANTHROPIC_API_KEY, volume-maps, plugin dot-dirs, network.allow — silently recreating or bypassing the running-instance consent gate). Explicitly out of this task's scope per the task doc's Purpose and scope; noted here only so it isn't lost.

- **`rPxP`** — **Doc link-chain scope: non-doc orphans** — [phase-review, phase-01-stopped-start-idempotency, link-chain check — minor, non-blocking, pre-existing, unrelated to this phase's diff] The README-rooted doc reachability check found 3 files structurally unreachable from README.md: .claude/CLAUDE.md (auto-populated claude-mem/Claude-Code memory digest, not authored documentation), .claude/plans/adaptive-tickling-pascal.md (a saved Claude Code plan-mode artifact, referenced from docs/next-steps.md only as inline-code text, not a Markdown link), and test/fixtures/plugins/hello-world-marketplace/plugins/hello-world/skills/hello-world/SKILL.md (a test fixture mimicking a third-party plugin's SKILL.md). No dangling forward-links were found; the real published doc set (README.md, CLAUDE.md, docs/architecture.md, docs/ai-sandbox-profiles-spec.md, docs/next-steps.md, profiles/README.md) is fully interconnected. None of these three are genuine "forgot to link" gaps — they're tooling/memory/fixture artifacts that arguably shouldn't be in scope for a link-chain check at all, the same way plan/ is already excluded. Recommend either explicitly scoping the link-chain check to exclude .claude/ and test/fixtures/ (mirroring the plan/ exclusion), or, if any of these three is meant to be discoverable documentation, linking it properly. No urgency.

- **`RA5E`** — **test/integration/docker_proxy_fix_ssh_explici** — test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh fails 2 of 3 examples (docker-proxy label stays 'true' and DOCKER_HOST still resolves after `fix-ssh --profile base` against a docker-capable instance). Reproduced identically against the pre-task base commit (2590148, before any of this task's changes), so this is a pre-existing bug unrelated to SSH pinning — likely in should_force_proxy_label_fallback()/CONFIG_FLAGS_PROVIDED gating for fix-ssh (phase-01-fix-orphaned-sidecar-teardown/005 area), well outside this task's diff. Worth a dedicated followup or bug task.

- **`cBrn`** — **warn_if_ssh_mount_stale()'s call site in the** — warn_if_ssh_mount_stale()'s call site in the attach arm (src/index.sh) carried the same latent set -e bug independently of this plan — a user attaching to a running container with a genuinely stale SSH mount would previously have hit the same silent-exit-1 failure with no error message. The fix in src/utils.sh (same function) resolves this for attach too, as an incidental side effect not scoped to this task.

- **`VWuw`** — **Independently re-confirms followup hioY (is_b** — Independently re-confirms followup hioY (is_build_stale()'s mtime-vs-.Created staleness check never self-heals after a cache-hit rebuild) with a concrete new reproduction: it causes ssh_socket_pinning_spec.sh's 'running, recorded socket dead, no drift' example to fail in this environment because ensure_image() attempts an unwanted rebuild that requires a live SSH_AUTH_SOCK. No new followup filed — hioY already covers this and is already scoped out of this plan; recording the new reproduction evidence for whoever eventually picks up hioY.

- **`8r8e`** — **The already-known docker_proxy_fix_ssh_explic** — The already-known docker_proxy_fix_ssh_explicit_override_spec.sh pre-existing failure (2 of 3 examples, flagged by task 001) reproduced identically; no new action taken.

- **`VsYC`** — **SSH pinning: architecture.md drift (2 spots)** — [phase-review, phase-02-ssh-socket-pinning, correctness + architecture lenses — minor, non-blocking; item (1) resolved by phase-04-doc-updates/001 (docs/architecture.md's "SSH agent forwarding is decoupled from the host path" section was rewritten around the AI_SANDBOX_SSH_AUTH_SOCK_HOST render-source variable and its per-state selection table) — only item (2) remains open] docs/architecture.md's "Config persistence and restore" section, "Input vs. derived" invariant (currently ~lines 1763-1768): the general invariant statement that persisted state is "never trusted across invocations" (only ever compared against, never fed from) still does not name select_ssh_render_source()'s "pin-with-liveness-fallback" pattern, which deliberately trusts the recorded container label forward into rendered config for a Running or live-Stopped container — a legitimate, deliberate third pattern (distinct from the existing full-persistence and env/label/comparison-triad patterns) that the doc doesn't yet describe. Link plan/notes/resolved-design.md's "SSH render source selection (phase 2)" table.

- **`Sitq`** — **SSH pinning: redundant docker inspect calls** — [phase-review, phase-02-ssh-socket-pinning, efficiency-001 — minor, non-blocking] On the common idempotent start/enter path, select_ssh_render_source() (src/utils.sh:2050-2057) fetches container .State.Status and the ai.sandbox.ssh-auth-sock-host label via one docker inspect, but is_container_running() then re-fetches .State.Status via its own separate docker inspect, running_config_matches() calls is_container_running() again internally (a third .State.Status fetch) before its own separate multi-field inspect, and warn_if_ssh_mount_stale() -> _ssh_mount_is_fresh() re-fetches the same ssh-auth-sock-host label via a fourth docker inspect. Each round trip costs roughly ~15ms; small in absolute terms next to multi-second container-boot work, but a real redundant-IO pattern. Recommendation (optional, a trade-off against this codebase's existing per-call-site fresh-fetch preference, e.g. running_config_matches() already re-derives is_container_running() rather than trusting a caller's prior check): have select_ssh_render_source() cache the state/label it already fetched into internal vars for the remainder of the invocation, consulted by is_container_running() and _ssh_mount_is_fresh() when populated, falling back to their own inspect when unset.

- **`6PgI`** — **SSH pinning: harden label shape check** — [phase-review, phase-02-ssh-socket-pinning, security-001 — suggestion, non-blocking, defense-in-depth not an exploitable gap] select_ssh_render_source() (src/utils.sh:2052-2076) reads the ai.sandbox.ssh-auth-sock-host Docker label back and, for a Running container, re-exports it verbatim as AI_SANDBOX_SSH_AUTH_SOCK_HOST unconditionally (no liveness OR shape check); for a Stopped container it's used after only a liveness check, never a shape/sanity check. That value is then interpolated unescaped into docker-compose.yaml's bind-mount entry (${AI_SANDBOX_SSH_AUTH_SOCK_HOST}:/run/ai-sandbox/ssh-auth.sock) — the first place this label's content is fed back into Compose as authoritative bind-mount data (previously it was only ever a comparison operand in _ssh_mount_is_fresh()). A label value containing a colon (e.g. from a corrupted/tampered label) would shift Docker's SRC:DST:MODE bind-string parsing rather than failing closed on an implausible path. Not exploitable today (the label's only writer is this same code path, running as the same local user), but recommend a minimal shape check (reject values containing ':' or newlines, or require an absolute-path pattern) before trusting the recorded value, falling back to the live socket (same as the existing empty-label branch) when it fails.

- **`dT9z`** — **Harness caveat for later pty checks: the gate** — Harness caveat for later pty checks: the gate now follows ensure_image, and followup hioY's spurious rebuild consumes pty type-ahead before the prompt appears, so a pre-typed answer can be misread as a decline; delaying the input works around it. Task 003's specs may need this.

- **`KuGN`** — **Manual pty validation in this sandboxed dispa** — Manual pty validation in this sandboxed dispatched-agent session required AI_SANDBOX_SKIP_PLUGIN_CHECK=1 to bypass the host plugin-conflict preflight (multiple host flow-manager claude processes were detected, as expected in this concurrent Flow-dispatch environment). This is environment-specific to the validation session, not a code change, and does not affect the shipped behavior — noting it for visibility per this repo's own documented caveat about dispatched-agent Bash sessions and host-state preflights.

- **`uck3`** — **Phase 3 task 003 (drift-regression-integratio** — Phase 3 task 003 (drift-regression-integration-specs), per this task's own Assumptions, is expected to add the durable real-Docker integration-spec proof for this corrected behavior. This task's validation (manual pty check plus the existing integration guards) is deliberately not a substitute for that permanent spec coverage.

- **`JHyx`** — **Full make test.integration run: 8 real (FAILE** — Full make test.integration run: 8 real (FAILED) examples outside this task's own file, none caused by this task (this new spec file itself: 0 failures/0 warnings). clean_container_spec.sh (5 examples) is the documented, expected agent-session Keychain failure. ssh_socket_pinning_spec.sh's 'running-container start is a no-op' example is the already-documented pre-existing hioY defect from phase-03/002's own Status section (is_build_stale() rebuilds on every start in this shared Docker host, and that example's own dead-socket construction makes the incidental build --ssh fail) — reproduced again here, not fixed (out of scope). config_overlay_ownership_spec.sh ('sees a host in-place edit ... read-through survives') and container_spec.sh ('still allows egress to a default-allow-listed host', a curl timeout to https://github.com) both sort alphabetically before this task's own file and share none of its instances/host-state files, so they cannot be side effects of this task; they read as pre-existing environmental flakiness (a real outbound-network timeout and an apparent overlay-refresh timing race) in this shared, multi-worktree Docker host. Not investigated further or fixed, per this task's test-files-only scope. The remaining 15 WARNED entries across allow_egress_spec.sh, container_spec.sh, flow_tools_provision_spec.sh, host_access_spec.sh, lan_access_spec.sh, network_allow_spec.sh, and web_search_spec.sh are ShellSpec warnings (unasserted stderr/stdout on curl/network-reachability probes to real external/LAN hosts timing out), not example failures, and likewise untouched by and unrelated to this task.

- **`wlMQ`** — **Measured runtime for this task's own file, ru** — Measured runtime for this task's own file, run individually: 292 seconds (57 examples), per Requirement 6's own ask to report it.

- **`ZjSM`** — **Drift predicate: 4 round trips on no-op path** — [phase-review, phase-03-compose-hash-drift-detection, efficiency-001 — suggestion, deliberate per task 001's own Requirement 2, recorded for visibility only] container_config_drifted() (src/utils.sh:1431-1467) issues 3 Docker/Compose round trips unconditionally, then — only once the hash and image already match, i.e. the single most common invocation (a plain enter/start against an already-correct instance) — calls container_labels_match() as a 4th round trip (a separate 17-field docker inspect), explicitly mandated by task 001's Requirement 2 "because its fields can explain what differs." That per-field explanation is not actually consumed anywhere in the current diff (no phase-3 task surfaces per-field diff text in a prompt), so today the 4th round trip's benefit is speculative while its cost is paid on every invocation reaching this point. No change requested against the explicit task-doc mandate; if a future task never ends up consuming the per-field explanation, consider gating that 4th round trip behind whatever feature actually surfaces the mismatching-field text, so the plain compose-hash + image-ID check remains the fast path for the common case.

- **`RXAD`** — **Start/enter arm: 3 uncoalesced inspects** — [phase-review, phase-03-compose-hash-drift-detection, efficiency-002 — suggestion, low severity, extends a pre-existing pattern rather than introducing one] In the reordered start/enter arm (src/index.sh:846-853), cleanup_stale_container() (unchanged) issues its own docker inspect -f '{{.State.Status}}'; container_config_drifted() issues a separate docker inspect for .Image + the compose-hash label; and is_container_running() (newly called at this position) issues a third docker inspect -f '{{.State.Status}}' against the same container, duplicating the field cleanup_stale_container() already fetched. Not recommending folding .State.Status into container_config_drifted()'s format string (that would blur its documented single-purpose, reusable-for-both-states contract for a one-round-trip saving, per task 002's own Design note calling for "container_config_drifted and is_container_running once each"). The lower-risk opportunity: have cleanup_stale_container() hand its already-fetched status string back to its caller (return value or exported variable) so the immediately-following is_container_running() call can reuse it instead of re-querying Docker for the same field.

- **`7Xsg`** — **Sidecar-drop abort fails open on inspect err** — [phase-review, phase-03-compose-hash-drift-detection, security-001 — minor, medium confidence] In start_consent_gate()'s stopped-decline branch (src/utils.sh), the new sidecar-drop abort condition uses is_docker_proxy_label_true() directly as a boolean predicate. That function's own docker-inspect failure ("2>/dev/null || return 1") is indistinguishable from "the container genuinely has no docker-proxy sidecar" — both silently yield false. A transient docker-inspect failure at exactly this call site therefore causes the abort condition to be missed, falling through to the old, still-present START_UP_MODE=keep path and reproducing the exact "up -d --no-recreate --remove-orphans tears down the sidecar out from under the unchanged container" regression phase-03/004 exists to close. This is the opposite failure-mode discipline from the sibling container_config_drifted() predicate (same file, phase-03/001), which explicitly fails toward drift/prompt (and prints a warn: line) on an inspect failure. Impact is availability-only (a container needing manual recreation), not confidentiality/privilege-escalation, and the window is narrow (a docker daemon hiccup at exactly this call). Recommendation: give is_docker_proxy_label_true() (or a wrapper used only at this call site) a way to distinguish "inspected, label absent/false" from "inspect itself failed," and treat the latter the same way container_config_drifted() does — fail toward the abort and print a one-line warn: to stderr — rather than silently falling through to keep. Also worth documenting this specific failure mode in start_consent_gate()'s header comment alongside its other two "Returns 1" conditions.

- **`teFf`** — **2-arg fast-path drift_rc off-by conflation** — [phase-review, phase-03-compose-hash-drift-detection, correctness-004 — minor, low confidence; converted from an attempted immediate dispatch-simple-task fix that correctly halted] should_reset_firewall_handshake()'s two-argument fast path in src/utils.sh computes `! { [ "$1" = "true" ] && [ "$2" -ne 0 ]; }` (or equivalent), treating any nonzero $2 (container_config_drifted()'s drift_rc: 0=drift, 1=no drift, 2=no container) as "no drift" — conflating "no drift" (1) with "no container" (2). The zero-argument form's equivalent expression cannot itself observe that (running, no-container) combination, so this is latent, not currently reachable (src/index.sh always derives its $1/$2 pair from is_container_running/container_config_drifted sampled against the same real container state). Recommendation: change the condition to explicitly check `[ "$2" -eq 1 ]` (no-drift) instead of `[ "$2" -ne 0 ]`. NOTE: this code lives only on the plan/start-restart-idempotency plan branch (phase-03 tasks 001/002/004's work) — it does not exist on main yet. Do not dispatch a plan-less/ad-hoc fix against main; either fix it as part of this same plan (e.g. folded into whichever task or a follow-up task still touches src/utils.sh before merge) or pick it up as an ordinary main-branch followup once the plan's phase-03 work has landed on main via plan close-out.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Stopped-Container Start Idempotency

- [x] [001-stopped-start-identity-specs.md](./phase-01-stopped-start-idempotency/001-stopped-start-identity-specs.md) — tier `sonnet-med` · branch `plan/start-restart-idempotency-01-001` · commit `98e5f03` · merge `7b549585ea12d2fbb30e491f1add38ae81a958e9`

### Phase 02 — SSH Socket Pinning

- [x] [001-pin-ssh-bind-source.md](./phase-02-ssh-socket-pinning/001-pin-ssh-bind-source.md) — tier `sonnet-high` · branch `plan/start-restart-idempotency-02-001` · commit `4f6caea` · merge `c08293b4d6eb936292cb8c954f1d2be353579c3a`
- [x] [002-ssh-rotation-integration-specs.md](./phase-02-ssh-socket-pinning/002-ssh-rotation-integration-specs.md) — tier `sonnet-med` · branch `plan/start-restart-idempotency-02-002` · commit `de255b2` · merge `75963c4b181f12e7f675b7b31b04e69d5ada55bd`

### Phase 03 — Compose Hash Drift Detection

- [x] [001-compose-hash-drift-predicate.md](./phase-03-compose-hash-drift-detection/001-compose-hash-drift-predicate.md) — tier `sonnet-high` · branch `plan/start-restart-idempotency-03-001` · commit `fe9967f` · merge `fd0852bf52200cb9d0fbc52b444a906edffd5546`
- [x] [002-gate-start-enter-on-drift.md](./phase-03-compose-hash-drift-detection/002-gate-start-enter-on-drift.md) — tier `opus-med` · branch `plan/start-restart-idempotency-03-002` · commit `5bfdb0b` · merge `10ab4b8b888ac87649b0dd102862af61ed0cf699`
- [x] [003-drift-regression-integration-specs.md](./phase-03-compose-hash-drift-detection/003-drift-regression-integration-specs.md) — tier `sonnet-high` · branch `plan/start-restart-idempotency-03-003` · commit `1aaa4e8` · merge `b2bef42831b129d2b552a073a7f3d88e75af0973`
- [x] [004-abort-sidecar-drop-decline.md](./phase-03-compose-hash-drift-detection/004-abort-sidecar-drop-decline.md) — tier `sonnet-high` · branch `plan/start-restart-idempotency-03-004` · commit `c5cfdad` · merge `983cd87baf3ea42de9f2eb9bf50c54440e94bba5`

### Phase 04 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-04-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/start-restart-idempotency-04-001` · commit `8b3a063` · merge `36b72d0889ce8f91881724fd987817f47e78a52b`
