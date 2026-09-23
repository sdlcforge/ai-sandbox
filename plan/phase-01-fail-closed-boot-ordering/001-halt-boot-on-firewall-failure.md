# Halt Boot On Firewall Failure

## Purpose and scope

This task fixes followup **FCGy**, a CRITICAL SECURITY issue. When the firewall-init sidecar fails, the ai-sandbox container's boot must halt as soon as `docker/rootfs/etc/cont-init.d/03-init-firewall` gives up on the handshake. Today it halts only after every later `cont-init.d` stage has already run, and those stages run with a default-ACCEPT OUTPUT policy. This is a novel, security-critical change to how the boot is ordered, not a quick patch, so the `## Procedure` below applies.

The user and manager decided on 2026-09-23 that both parts are required and are not re-opened here:

- **(a)** `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` is set for the ai-sandbox container.
- **(b)** Earlier-ordered guarding closes the window: progression halts immediately when `03-init-firewall` fails, rather than after the remaining cont-init.d scripts finish.

**Current state, which differs from the followup text.** Part (a) is already implemented. `docker/Dockerfile.base` bakes `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`. `test/integration/firewall_fail_closed_spec.sh` and `test/integration/container_spec.sh` guard it. `docs/architecture.md` documents it. Your job for (a) is to confirm it is still in effect and keep it. The main work is (b). The window is detailed in [investigation findings](../notes/investigation-findings.md#fcgy-part-b-what-runs-inside-the-window-today): `04-write-credentials`, `05-install-claude` (network), `06-overlay-playground`, `10-plugin-setup` (network), and `11-flow-tools-provision` (runs an arbitrary repo script with network access) all execute with unrestricted egress after a firewall failure.

In scope: `docker/rootfs/etc/cont-init.d/03-init-firewall`, any new s6 stage or service definition under `docker/rootfs/`, `docker/Dockerfile.base` (s6 env and comments), `test/integration/firewall_fail_closed_spec.sh`, and the doc and comment text that describes the halt behavior.

Out of scope:

- Any change to the nonce/token handshake protocol between `03-init-firewall` and `docker/init-firewall-sidecar.sh`.
- The host-side `start` readiness wait. That is Phase 2 task 003 (fFSX), which builds on the halt semantics you settle here.
- A raw `docker exec` issued while `03-init-firewall` is still waiting. That is a pre-existing boot-window race recorded in `docs/next-steps.md`. Note it in your report if your design affects it, but do not try to solve it here.

## Requirements

1. **Part (a), preserve.** Confirm that `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2` is still baked into `docker/Dockerfile.base` and is in effect in a running container. Do not move it into a compose `environment:` block. The existing SECURITY comment explains why it is baked into the image. If your part (b) design makes that comment inaccurate (for example, the passage "only halts … when that value is >= 2" describing *when* the halt happens), update the comment. Do not remove the setting.
2. **Part (b), close the window.** When `03-init-firewall` fails to confirm the firewall (timeout, or any other nonzero path), then:
   - no `cont-init.d` stage ordered after it may start executing;
   - no s6 longrun or legacy service may start;
   - the container must exit with a nonzero status promptly. "Promptly" means within a small, bounded time after the failure, not after the remaining stages finish.

   The mechanism is your design choice after the investigation in `## Procedure`. Possibilities include an explicit halt issued from the failing stage, an s6-rc dependency structure that stops dependents from starting, or a guard that every later stage honors. Whatever you choose must meet these constraints:
   - **Fail closed by construction.** A future `cont-init.d` script added after stage 03 must be covered automatically, without its author having to remember a guard. If the design does need a per-script guard, add an enforcement check (a unit spec or lint-style test) that fails when a new stage omits it.
   - **Robust across s6-overlay releases.** The version is not pinned: `src/tool-versions.sh` fetches the latest release on a cold cache. Use only documented s6-overlay v3 interfaces, such as documented `/run/s6/basedir/bin/halt`, documented s6-rc source-definition directories, or documented env vars. Do not depend on internal script paths or the text of log lines. In your report, cite the s6-overlay documentation each mechanism relies on.
   - **Normal boots unchanged.** A successful handshake must still run every stage in the same order with the same results. This covers the existing integration specs: `container_boot_spec.sh`, `container_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, and `flow_tools_provision_spec.sh`. `flow_tools_provision_spec.sh` depends on later stages failing *softly* (non-fatally) and must keep working.
   - **Diagnosable.** The container logs must still include `03-init-firewall`'s existing `refusing to start the sandbox without a confirmed egress firewall` message. They must make clear that the boot was halted because of the firewall.
   - **No new privilege.** The ai-sandbox container must not gain `CAP_NET_ADMIN` or any other capability.
3. **Regression coverage.** Extend `test/integration/firewall_fail_closed_spec.sh` so that it fails on today's code and passes on yours. At minimum, in the forced-failure case, assert that:
   - a stage ordered after 03 did **not** run. Use a deterministic probe that is observable in the logs. For example, pass `AI_SANDBOX_CREDENTIALS_JSON_B64` so that `04-write-credentials` would print `[04-write-credentials] wrote …` if it ran, and assert that the line is absent;
   - the container stops within a bound tied to the wait timeout, not to the total boot time.

   Keep the existing `=0` fail-open contrast case, updating it only if your mechanism changes what it demonstrates. If you change it, justify the change in your report. Show red then green: run the new assertions against the pre-change image or code first and record that they fail.
4. **Docs and comments.** Update every statement that describes the halt timing so it matches the new behavior:
   - the `03-init-firewall` header comment;
   - the `docker/Dockerfile.base` SECURITY comment;
   - the comments in `firewall_fail_closed_spec.sh`, including "s6-overlay runs every cont-init.d script before deciding pass/fail";
   - `docs/architecture.md` "Halting on firewall failure", in the egress-firewall section;
   - the `docs/next-steps.md` boot-window entry, but only its "Current mitigation" text that cites the halt.

   Other files carry the same "halts the entire container boot" note (`02-overlay-config`, `docker/.dockerignore`, the `flow_tools_provision_spec.sh` comments). Check that they are still accurate, and edit them only if they are now wrong.
5. **Shellcheck clean.** Any new or edited shell passes `make lint`. Any new rootfs file is executable and is picked up by the existing `COPY rootfs/ /` + `chmod` layer in `Dockerfile.base`, or that layer is extended to cover it.

## Validation

- `make lint` passes.
- `make build` succeeds, and a fresh image builds: `./bin/ai-sandbox.sh build`, or whatever `resolve_ai_sandbox_image` in the spec uses.
- `shellspec test/integration/firewall_fail_closed_spec.sh` passes. The new "later stage did not run" and "prompt halt" assertions are included, and the report records them failing against the pre-change code.
- A manual repro: `docker run -d -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT=5 -e AI_SANDBOX_CREDENTIALS_JSON_B64=<any base64> <image>`. Then confirm with `docker logs` and `docker inspect` that no stage after 03 logged anything, that the container exited nonzero, and how long the halt took after the timeout. Put the observed timing in the report.
- These specs still pass (normal boot unchanged): `container_boot_spec.sh`, `container_spec.sh` (including its `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` example), `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `flow_tools_provision_spec.sh`.
- `grep -rn "S6_BEHAVIOUR_IF_STAGE2_FAILS" docker/Dockerfile.base` still shows `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`.
- `grep -rn "every cont-init.d script\|before deciding pass/fail\|only after every" docker/ test/ docs/` finds no remaining statement that says the halt waits for all stages, except where that statement explicitly describes the *pre-fix* behavior.

## Metadata

architectural_impact: true

## Assumptions

- The s6-overlay version is whatever the tool cache resolves to (the latest v3.x at the time of writing; the followup's repro used v3.2.0.2). Record in your report the exact version you tested against.
- `03-init-firewall` remains the stage that owns the firewall wait, and its existing timeout env var (`AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`) is the knob tests use to force a failure.
- Stages `01-setup-ssh` and `02-overlay-config` run *before* the firewall stage and need no network, so they are outside the window.

## References

- `plan/followups.yaml` item `FCGy` in the main checkout: the decision text.
- [Investigation findings](../notes/investigation-findings.md): the current state and the stages inside the window.
- `docker/rootfs/etc/cont-init.d/03-init-firewall`, `docker/init-firewall-sidecar.sh`: the handshake.
- `docker/Dockerfile.base` (the `S6_*` env block, and the `COPY rootfs/` layer).
- `docker/docker-compose.yaml`: the `firewall-init` service, which uses `entrypoint: []` and bypasses s6.
- `test/integration/firewall_fail_closed_spec.sh`: the existing end-to-end halt spec.
- `docs/architecture.md` "Egress firewall: default-deny, enforced by a privilege-isolated sidecar".
- `docs/next-steps.md` "Boot-window race between `enter`/`docker exec` and the firewall handshake".
- s6-overlay v3 README (upstream `just-containers/s6-overlay`): the `S6_BEHAVIOUR_IF_STAGE2_FAILS` semantics, `/run/s6/basedir/bin/halt`, and s6-rc service definitions and dependencies.

## Procedure

1. **Reproduce the window.** Use the current image. Force a firewall failure: no sidecar, a short `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`, and a log-visible probe for a later stage. Confirm that the later stage runs before the container halts, and capture the log.
2. **Investigate the mechanisms**, using documented s6-overlay v3 interfaces only. Compare at least:
   - (i) an explicit container halt triggered by the failing stage itself, with a nonzero exit code;
   - (ii) moving the firewall wait into an s6-rc oneshot that the legacy cont-init chain, or all user work, depends on;
   - (iii) a sentinel/guard approach.

   For each one, write down: whether it satisfies fail-closed-by-construction, whether it is robust across s6-overlay versions, whether normal boots keep working, and how it interacts with `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`.
3. **Pick one mechanism and implement it.** Keep the change as small as the constraints allow.
4. **Extend the spec** (red, then green), then run the full set of affected integration specs.
5. **Update comments and docs** per Requirement 4.
6. **Report.** Include the mechanism you chose and why, the rejected alternatives, the s6-overlay version you tested, the observed halt timing, and every residual window you know of. Explicitly include the pre-existing wait-period `docker exec` race, with its status after your change.

## Checkpoint hints

- After the repro, and after the investigation notes are recorded in the task doc's Status section.
- After the mechanism is implemented and a manual repro shows the prompt halt.
- After `firewall_fail_closed_spec.sh` is extended and green.
- After the comment and doc updates.

## Status

**Outcome:** succeeded (2026-09-23). Tested against s6-overlay **v3.2.3.2**, the latest release the tool cache resolved at build time.

### Reproduction (pre-change image)

`docker run -d -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT=5 -e AI_SANDBOX_CREDENTIALS_JSON_B64=… <image>`, with no sidecar. `03-init-firewall` exited 1 at t+5.1s. The runner then ran `04-write-credentials`, which logged `[04-write-credentials] wrote ~/.claude/.credentials.json`, and then `05`, `06`, `10`, and `11`, all while OUTPUT was still default-ACCEPT. Only after that did `legacy-cont-init` fail and `rc.init` stop the container (exit 1).

### Mechanisms investigated

- **(i) Explicit halt from 03 only.** 03 wrote `/run/s6-linux-init-container-results/exitcode` and called `/run/s6/basedir/bin/halt`, then blocked so the runner could not move on. That **deadlocks**. Stage 3's `rc.shutdown` runs `s6-rc -bda change`, which waits for the s6-rc lock. The in-flight boot transition holds that lock until the cont-init runner finishes, and the runner was waiting on the blocked 03. The container stayed up and exec-able indefinitely (observed for more than 120s). If 03 exits instead of blocking, the halt is only queued, and the runner still runs 04 and later first. So a halt alone cannot stop the later stages.
- **(i′) Halt plus killing the runner (`kill $PPID`).** Prompt, and truly nothing after 03 starts. **Rejected** because it depends on the cont-init runner being 03's direct parent. That is an s6-overlay implementation detail, not a documented interface, which Requirement 2 rules out.
- **(ii) s6-rc oneshot for the firewall wait.** **Rejected.** User s6-rc services are documented to depend on `base`, which contains `legacy-cont-init`, so they run after every cont-init.d script. A user definition cannot add a dependency to s6-overlay's own `legacy-cont-init`. Moving 04–11 into s6-rc would not cover a future cont-init.d script, so it is not fail-closed by construction. `S6_STAGE2_HOOK` (documented) runs before 01/02, which would change the stage order and take the firewall wait away from 03, contradicting this task's Assumptions.
- **(iii) Guard plus sentinel, with =2.** Uses only documented behavior: cont-init.d scripts run sequentially, and `=2` halts on any failure. The per-script guard is backed by an enforcement spec. Normal boots are unchanged.

### Chosen mechanism: (i) + (iii)

1. On failure, `03-init-firewall` prints its existing refusal message plus `halting the container boot: …`, writes exit code 1 to `/run/s6-linux-init-container-results/exitcode`, calls `/run/s6/basedir/bin/halt`, and exits 1. The halt does not depend on `S6_BEHAVIOUR_IF_STAGE2_FAILS`, so a runtime `=0` override no longer fails open.
2. `03-init-firewall` owns a per-boot confirmation file, `/run/ai-sandbox/egress-firewall-confirmed`. It deletes the file before writing the token or waiting, and halts if the delete fails. It recreates the file only after the nonce matches. The file must be cleared each boot because it survives `docker stop`/`start` in the writable layer; this was verified.
3. Every stage after 03 runs `/usr/local/libexec/ai-sandbox/require-egress-firewall <stage> || exit 1` as its first command. The gate's path is hard-coded, with no env override. It exits 1 unless the confirmation file exists, and logs `[<stage>] not running: 03-init-firewall did not confirm the egress firewall …`.
4. `test/unit/cont_init_firewall_gate_spec.sh` enforces the gate. It fails when any cont-init.d script that sorts after 03 in byte order (s6-sort order) has a first command other than the exact gate line.
5. `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` stays baked. It is the backstop if 03 dies before calling halt, because the gated stages fail `legacy-cont-init`. With `=2`, no s6 service starts.

The nonce/token handshake is untouched. No capability was added.

s6-overlay documentation relied on (README, v3):
- "Init stages" and the start-order list: legacy `/etc/cont-init.d` scripts are run sequentially.
- "Writing an optional finish script": `/run/s6/basedir/bin/halt` stops the container, and its exit code is read from `/run/s6-linux-init-container-results/exitcode`.
- `S6_BEHAVIOUR_IF_STAGE2_FAILS` (`2` = stop the container if any cont-init.d script fails).

### Red / green

- **Red** (pre-change image `ai-sandbox:profile-49a9dbc1-homed268276c`, rootfs byte-identical to the pre-change code): 14 examples, **7 failures**. Failing assertions: "04-write-credentials did not write credentials", "every stage after 03 was refused by the firewall gate", "surfaces … halting the container boot", and all four `=0` examples (on the old code the container stayed running and exec-able, and 04 wrote the credentials). The "halted promptly" example passed on the old code, because in a bare `docker run` stages 04–11 have no inputs and finish in about 30ms. The discriminating red assertion is the 04 probe.
- **Green** (new image): 14 examples, 0 failures.

### Observed halt timing (manual repro, `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT=5`, new image)

- 03 gave up at t+5.1s.
- All five gated stages had refused within about 11ms.
- `rc.init: fatal: stopping the container` followed at once.
- The container exited with code 1 about 3.0s after 03's failure, which is s6-overlay's `S6_KILL_GRACETIME` default. Total runtime was 8.2s.
- `docker logs` showed no `[04-write-credentials] wrote`. The only output after 03 was s6's own `running`/`exited 1` lines and the gate's refusal lines.
- With `S6_BEHAVIOUR_IF_STAGE2_FAILS=0`, it also exited 1 at about 8s.

### `=0` contrast case (changed, justified)

This case used to be the fail-open witness: overriding to `=0` left the container running. 03 now halts by itself, so the case now asserts that the override still halts, still exits nonzero, never runs 04, and leaves no session reachable. The new "positive control" block replaces its non-vacuity role. That block echoes 03's token back into the marker, the way the sidecar's handshake step does. It shows that 04 then logs the probe line, the gate refuses nothing, and legacy-services starts. This proves both the probe and the gate's open path.

### Residual windows

- **Wait-period raw `docker exec` race (pre-existing, `docs/next-steps.md`; owned by Phase 1 task 003).** Unchanged. The container is still exec-able while 03 waits, up to `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`, and during the roughly 3s shutdown grace after a failure. Nothing in this change widens it. After a failure, the exec-able period now ends about 3s after 03 gives up, where before it also covered stages 04–11. A root session attached during the wait could forge the confirmation file, but such a session already has unrestricted egress, so that is no new capability.
- **Runtime `S6_BEHAVIOUR_IF_STAGE2_FAILS=0` override.** No gated stage does any work and the container still halts. However, s6-overlay then counts `legacy-cont-init` as successful, so `legacy-services`/`user` services can be started for a few milliseconds before the queued halt stops them. This was observed: "legacy-services successfully started", then stopped at once. The image defines no such services today. The baked `=2` prevents this.
- **Stages ordered before 03** (01, 02, or any new stage that sorts before `03-init-firewall`) run before the firewall wait by design, per Assumptions. The enforcement spec covers only stages after 03.
- **Gated stages still start a process.** The runner launches each later script, whose first command is the gate. No stage's own work runs, but s6's `cont-init: info: running …` lines still appear.

### Validation summary

- `make lint`: passed.
- `make build`: passed. `./bin/ai-sandbox.sh build`: fresh image built.
- `shellspec test/integration/firewall_fail_closed_spec.sh`: 14/14 green.
- `shellspec test/unit`: 685 examples, 0 failures, including the new `cont_init_firewall_gate_spec.sh` (7 examples).
- Normal-boot specs (`container_boot_spec.sh`, `container_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `flow_tools_provision_spec.sh`), run with the shared staged HOME: 54 examples, 0 failures, 3 warnings. The warnings are unasserted stdout/stderr in container_spec's iptables-flush and blocked-egress examples and in the flow-tools marker example; none are related to this change.
  - A concurrent agent was rebuilding the same shared image tag (`ai-sandbox:profile-49a9dbc1-homed268276c`) at the time, so the four named-instance specs were re-run under a private `TMPDIR`/HOME with a private tag (`…-homeddea0537`, confirmed to contain the gate): 52 examples, 1 failure, 3 warnings.
  - The failure, `container_spec` "authenticates to github.com over SSH", was environmental. A second run also failed "still allows egress to a default-allow-listed host". Inside Docker, `github.com` currently resolves to `172.182.252.133`, which is outside the `140.82.112.0/20` allow-list in `docker/init-firewall.sh` (the host resolver returns `140.82.116.4`). This change does not touch the firewall rules.
  - `firewall_fail_closed_spec.sh` checks itself: it cannot pass on an image without the gate.
- `grep -rn "S6_BEHAVIOUR_IF_STAGE2_FAILS" docker/Dockerfile.base` still shows `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`.
- The halt-timing grep finds only the fail-closed spec's header sentence, which explicitly describes the pre-fix behavior.

### Affected files

- `docker/rootfs/etc/cont-init.d/03-init-firewall`
- `docker/rootfs/usr/local/libexec/ai-sandbox/require-egress-firewall` (new)
- `docker/rootfs/etc/cont-init.d/{04-write-credentials,05-install-claude,06-overlay-playground,10-plugin-setup,11-flow-tools-provision}` (gate line)
- `docker/Dockerfile.base` (chmod layer, SECURITY comment)
- `test/integration/firewall_fail_closed_spec.sh`
- `test/unit/cont_init_firewall_gate_spec.sh` (new)
- `docs/architecture.md`
- `docs/next-steps.md`

`02-overlay-config`, `docker/.dockerignore`, and the `flow_tools_provision_spec.sh`/`container_boot_spec.sh` comments were checked. Each says that `=2` halts the boot on any nonzero cont-init exit, which is still true, so they were left unchanged.
