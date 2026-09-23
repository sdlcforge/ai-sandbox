# Verify Fail-Closed Boot

## Purpose and scope

This task is an independent adversarial check of task 001 (`001-halt-boot-on-firewall-failure.md`), the critical FCGy security fix. The user asked for extra review rigor on FCGy, so a different agent from the one that wrote the fix tries to break it before anything builds on it. Phase 2's `start` readiness wait (fFSX) depends on these halt semantics.

This task is novel verification work and is not covered by a standard skill. Read task 001's document, including its Status section and chosen mechanism, together with its diff, before starting.

In scope:

- Running failure scenarios against the built image and launcher.
- Adding regression coverage for any scenario that is not yet covered.
- Fixing trivial defects, meaning a clear, contained, same-intent correction to 001's change.

Out of scope: redesigning 001's mechanism. If you find a design-level gap, report it in `flagged_for_manager` with a reproducible case. Do not fix it.

## Requirements

1. **Scenario matrix.** For each scenario below, record whether the container halts before any stage after `03-init-firewall` runs and before any s6 service starts. Record the container's exit status, how long the halt took, and whether a `docker exec` session can attach after the halt:
   - no firewall-init sidecar at all (raw `docker run`, as in `firewall_fail_closed_spec.sh`);
   - the sidecar is present but exits nonzero before writing the marker, for example because `init-firewall.sh` is made to fail;
   - the sidecar writes a marker carrying the wrong or a stale token (a previous-lifecycle marker left on the handshake volume);
   - the launcher path: `ai-sandbox <name> start` against an instance whose sidecar is made to fail (for example, `docker compose ... rm`/sabotage of the sidecar), then `stop` + `start` of the same instance, and `fix-ssh` (`--force-recreate` of both containers);
   - the success-path controls. A normal `start`, an idempotent `start` against a running instance, and `stop`/`start` must all still boot fully, with every stage running in order.
2. **Invariant checks.**
   - `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` is still baked into `docker/Dockerfile.base` and in effect.
   - The mechanism covers a hypothetical new `cont-init.d` stage added after 03 without that stage's author doing anything. Test this directly: drop in a temporary probe stage (for example `07-probe`) in a scratch image build, and confirm that it does not run on the failure path. Do not commit the probe.
   - The ai-sandbox container has gained no capability.
   - The mechanism uses only documented s6-overlay v3 interfaces. Cross-check 001's citations against the upstream documentation.
3. **Coverage.** Every scenario from Requirement 1 that 001's spec changes do not already cover, and that can run deterministically in the integration suite, gets an example. Put it in `test/integration/firewall_fail_closed_spec.sh`, or in a sibling spec if it needs the launcher and compose rather than a raw `docker run`. Scenarios that cannot run deterministically are documented in the report with manual repro steps.
4. **Report.** For each scenario, give the scenario, the result, and the evidence (log excerpts and timings). Then list every residual window or gap you found. Classify each one as:
   - fixed here (trivial);
   - flagged (design-level);
   - owned by a sibling task in this plan (for example, `docker exec` — launcher or raw — during a *successful* boot's firewall wait is not this task's to fix: the launcher-path case is Phase 2 task 003, followup fFSX; the raw-`docker exec` case, including whether the network namespace itself stays open during that wait, is Phase 1 task 003, `003-close-raw-exec-boot-window.md`, which runs independently of this task and may not have landed yet when this task runs — do not report it as merely "pre-existing and out of scope" with no owner);
   - pre-existing and genuinely out of scope for this plan (none currently known; use this only for something no task above covers).

## Validation

- `make lint` passes.
- Every spec added or changed here passes, and so does the full `firewall_fail_closed_spec.sh`.
- `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, and `container_boot_spec.sh` still pass.
- The report contains the complete scenario matrix from Requirement 1, with evidence for each row.
- `git diff --stat`, excluding `plan/`, touches only test files and, if needed, trivial corrections to files 001 already changed. No mechanism redesign lands in this task.

## Metadata

architectural_impact: true

## Assumptions

- Task 001 has landed and its image builds.
- A working Docker host is available. The sidecar-sabotage scenarios may require building a scratch image variant, or overriding the sidecar's entrypoint through a temporary compose override file. Do not commit either.

## References

- `plan/phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md`: the fix under review and its Status notes.
- [Investigation findings](../notes/investigation-findings.md).
- `docker/init-firewall-sidecar.sh`, `docker/rootfs/etc/cont-init.d/03-init-firewall`, `docker/docker-compose.yaml` (the `firewall-init` service).
- `src/utils.sh` `reset_firewall_handshake()`, `should_reset_firewall_handshake()`, `fix_ssh()`.
- `test/integration/firewall_fail_closed_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`.

## Procedure

1. Read 001's task document and diff. Write down the invariants the fix claims.
2. Run the success-path controls first to establish the baseline.
3. Run each failure scenario and record evidence.
4. Run the future-stage probe check in a scratch build.
5. Add deterministic coverage for the uncovered scenarios.
6. Write the report.

## Checkpoint hints

- After the scenario matrix has been run and recorded in the task doc's Status section.
- After the added specs are green.

## Status

**Outcome:** succeeded (2026-09-23), with two design-level findings flagged (no mechanism change landed here). Tested on Docker Desktop 29.6.1 against s6-overlay **v3.2.3.2**, using a private-tag image built from this worktree (`ai-sandbox:profile-49a9dbc1-home805a1359`, private staged HOME, so no shared tag was touched). The image's 03, gate, and sidecar match the worktree byte for byte.

### Invariants 001 claims

1. On failure, 03 prints the refusal, writes exit code 1 to the exitcode file, calls `/run/s6/basedir/bin/halt`, and exits 1.
2. The confirmation file `/run/ai-sandbox/egress-firewall-confirmed` is deleted each boot before the wait, and is recreated only after the nonce matches.
3. Every stage after 03 runs the gate first. `test/unit/cont_init_firewall_gate_spec.sh` enforces this.
4. `=2` is the backstop.
5. No s6 service starts.
6. No capability is added.

### Scenario matrix

All timings come from `docker inspect` `StartedAt`/`FinishedAt` and `docker logs -t`. "Halt" means the time from 03's `exited 1` to the container's `FinishedAt`. Exec reachability was probed every ~0.25s with `docker exec … curl https://example.com`.

| # | Scenario | Stages after 03 | s6 services | Exit | Halt after 03 fails | `docker exec` during wait / grace / after |
|---|---|---|---|---|---|---|
| A | No sidecar (raw `docker run`, wait 5s) | all 5 refused by the gate within 10ms; no `[04-write-credentials] wrote` | never started | 1 | 3.03s (total 8.1s) | yes, **egress 200** / yes, egress 200 at first / refused (`not running`) |
| B1 | Sidecar present; baseline ok, full `init-firewall.sh` run fails (real sidecar entrypoint, sabotage bind-mounted) | all refused | never | 1 | 3.03s | yes, egress blocked (baseline) / yes, blocked / refused |
| B2 | Sidecar present; fails before its baseline | all refused | never | 1 | ~3.0s | yes, **egress 200** for the whole wait / yes, 200 / refused |
| C | Stale previous-lifecycle `expected-token`/`applied`/`applied-ipv6` plus a writer rewriting `applied` with a wrong token | all refused; `confirmed applied` never logged | never | 1 | 3.02s | (no sidecar: egress open, as in A) / refused after |
| D | Raw restart: boot 1 confirmed (confirmation file present, 04 wrote), `docker stop`, `docker start` with no confirmer | boot 2: all refused | boot 2: never | 1 | 3.03s | refused after |
| L1 | Launcher: `create` (ok) → `stop` → sidecar sabotaged (a directory at `expected-token` on the instance volume) → `start` | all refused | never | 1 | 3.03s (03 waited the default 60s; total 63.5s) | yes, egress blocked for 60s / yes / refused. `start` exit 0 (fFSX) |
| L2 | Launcher: `fix-ssh` (`--force-recreate` of both containers; new container ID) with the sabotage in place | all refused | never | 1 | 3.02s | same as L1 |
| L3 | Launcher: idempotent `start` against a running instance while the sidecar fails | n/a (no reboot) | unaffected | still running | n/a | the previous full ruleset stayed live (11 ACCEPTs + LOG/DROP); the sidecar exited 1 |
| S1 | Control: `instances create` | 01→11 all `exited 0`, in order | started | running | n/a | n/a |
| S2 | Control: idempotent `start` | not rerun (`StartedAt` unchanged); sidecar re-run exit 0 | running | running | n/a | n/a |
| S3 | Control: `stop` + `start` | 01→11 all `exited 0`, in order | started | running | n/a | n/a |
| S4 | Control: recovery `start` after L2 once the sabotage is removed | all `exited 0`; `confirmed applied` | started | running | n/a | egress to example.com blocked |
| R | `S6_BEHAVIOUR_IF_STAGE2_FAILS=0` runtime override, with a CMD | refused | legacy-services started, then stopped at once (as 001 noted) | 1 | not measured (001: about 8s total) | the CMD did **not** run (checked once) |

Evidence excerpt (scenario A):

```
19:48:21.0435 error: firewall-init sidecar did not signal completion within 5s;
19:48:21.0445        halting the container boot: no later cont-init.d stage will do any work
19:48:21.0469 [04-write-credentials] not running: 03-init-firewall did not confirm the egress firewall for this boot; ...
19:48:21.0533 [11-flow-tools-provision] not running: ...
19:48:21.0547 /run/s6/basedir/scripts/rc.init: fatal: stopping the container.
FinishedAt 19:48:24.070, ExitCode 1
```

L1 excerpt: the sidecar logged `default-deny in place …` and then `cat: /var/lib/ai-sandbox-firewall/expected-token: Is a directory` (exit 1). The launcher warned `failed to clear stale firewall-handshake state` and carried on. 03 logged `did not signal completion within 60s` at 19:52:21.38. The container finished at 19:52:24.42 with exit 1. `cont-finish.d` did not run on any failure path (no `[shutdown]` line).

### Invariant checks (Requirement 2)

- **`S6_BEHAVIOUR_IF_STAGE2_FAILS=2`:** still `ENV` at `docker/Dockerfile.base:250`. It is in effect: `/run/s6/container_environment/S6_BEHAVIOUR_IF_STAGE2_FAILS` and `printenv` both show `2` in a launcher-started container.
- **Future stage probe: FAILS as worded.** I built a scratch image (not committed) that adds an ungated `/etc/cont-init.d/07-probe`. On the failure path it **ran**: `[07-probe] RAN; egress to example.com: 200`, `exited 0`, between the gated 06 and the halt. A stage added after 03 is covered only by the unit enforcement spec at test time (`cont_init_firewall_gate_spec.sh` "flags a new stage that omits the gate"). It is not covered at runtime by construction. This matches 001's own design choice, which 001's Requirement 2 permitted ("add an enforcement check"). Flagged.
- **Capabilities:** 001's merge diff (`5d57bc8^1..5d57bc8`) adds no `cap_add`, `privileged`, `security_opt`, or `setcap`. The launcher container shows `CapAdd=[CAP_SYS_ADMIN]` and `CapEff=a82425fb`. That SYS_ADMIN comes from the existing `docker-compose.overlay-privileges.yaml` (overlay mounts) and predates 001. There is no NET_ADMIN.
- **Documented s6-overlay interfaces:** I cross-checked 001's citations against the upstream README at tag `v3.2.3.2`:
  - `/run/s6/basedir/bin/halt` (README lines 300-308, and "Writing an optional finish script" at 540-560);
  - `/run/s6-linux-init-container-results/exitcode` (396-417, 553-560);
  - `/etc/cont-init.d` scripts are "run sequentially" (163, 508);
  - `S6_BEHAVIOUR_IF_STAGE2_FAILS` `2` = "Stop the container", covering any failing cont-init.d script (830-840);
  - `S6_KILL_GRACETIME` default 3000 ms (858), which accounts for the measured ~3.0s halt.

  All citations are accurate. One nuance: the README documents halt and exitcode in the context of a service finish script, and never says it is safe to call halt from inside a cont-init.d script. 001 found that blocking after the call deadlocks, and that exiting works. That behavior is empirical, not documented.

### Coverage added

- `test/integration/firewall_fail_closed_spec.sh`, three new blocks: B1 (real sidecar entrypoint, sabotage via `test/integration/support/firewall-sidecar-sabotage.sh`), C (stale plus wrong-token marker), and D (raw restart with a stale confirmation file). **Red/green:** against scratch images (not committed), the no-clear-confirmation variant fails D's "stale confirmation did not open the gate". A variant that combines no-clear with removing the content check fails 7 C/D examples. The gate-always-passes variant fails every "never ran a stage after 03" example, including the B1, C, and D ones. All pass on the real image (29 examples).
- `test/integration/firewall_fail_closed_launcher_spec.sh` (new): L1, L2 (skipped when no host SSH agent is reachable, since `fix-ssh` refuses), and S4, all through the real launcher. The sidecar is sabotaged deterministically with a directory at `expected-token` on the instance's handshake volume. That makes the sidecar exit nonzero after its baseline, and `reset_firewall_handshake()`'s `rm -f` cannot clear it. 12 examples. It takes about 2.5 minutes, because the launcher cannot shorten 03's 60s wait.
- B2, R, and the future-stage probe are not added as specs. B2 is the same halt path as B1, and its egress aspect belongs to the owner below. R's CMD observation is timing-sensitive. The probe is a scratch-build-only check that the task says not to commit.

### Residual windows and gaps

1. **Future cont-init.d stage is not covered at runtime (flagged, design-level).** Repro: the 07-probe scratch image above. Mitigation today: the unit enforcement spec, which covers only `docker/rootfs/etc/cont-init.d`. A stage added by a capability Dockerfile fragment or a derived image would not be caught. Options for the manager: auto-inject the gate at build time for every script that sorts after 03, or add a Dockerfile `RUN` assertion that fails the build.
2. **Sidecar that dies before its baseline (or never starts) leaves the namespace open for the whole wait (flagged; overlaps sibling ownership).** B2: egress to example.com returned 200 for all of 03's wait plus about 1s of the halt grace. Through the launcher that is 60s + 3s, and `enter`/`start` attach into it. No boot stage does work in that time (the gate holds). The exposure is an attached session's egress. The launcher-attach part belongs to Phase 2 task 003 (fFSX). The raw-exec part belongs to Phase 1 task 003's W1 residual. However, the `docs/next-steps.md` "Pre-sidecar egress window (W1)" entry says the window is "a fraction of a second, only at container start". That holds only when the sidecar reaches its baseline, so the entry understates this failure case. Flagged for the manager to route, either as a doc correction to task 003's entry or as input for fFSX.
3. **Confirmation file can be forged from a session attached during the wait (owned by siblings; low).** Repro: `docker run -d -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT=5 -e AI_SANDBOX_CREDENTIALS_JSON_B64=… <img>`, then within 5s run `docker exec -u <HOST_USER> <c> sudo -n touch /run/ai-sandbox/egress-firewall-confirmed`. Result: 03 still fails, halts, and exits 1, but `[04-write-credentials] wrote …` appears, because 04-11 run under whatever egress state exists. No service starts. This grants nothing new, since the session already has root through NOPASSWD sudo and the same egress. Owners: raw exec is Phase 1 task 003, launcher attach is fFSX. A cheap hardening for later, not applied here: `halt_boot` could `rm -f` the confirmation file, which narrows this to a race.
4. **Exec during the ~3s halt grace (owned by siblings).** A session can attach for about 3s (`S6_KILL_GRACETIME`) after 03 fails. Its egress is the sidecar's baseline, or open in cases A and B2. Once the container exits, exec is refused in every scenario.
5. **Launcher `start`/`fix-ssh` exit 0 on a boot that then halts (Phase 2 task 003, fFSX).** Observed in L1 and L2.
6. **Pre-existing, outside this plan (not FCGy):**
   - `src/tool-versions.sh`'s `curl | jq || fallback` never falls back, because the pipeline status is `jq`'s. When the GitHub API is rate-limited, versions resolve to empty and the build fails with a 404 (for example `golangci-lint-install-.sh`).
   - `resolve_ai_sandbox_image` in the fail-closed spec picks `head -n1` of any `ai-sandbox:*` image. On a host with stale variants it could pick a pre-gate image. It would fail loudly there, not pass falsely.

### Validation summary

- `make lint`: passed.
- `shellspec test/integration/firewall_fail_closed_launcher_spec.sh`: 12 examples, 0 failures (fix-ssh examples ran; host SSH agent reachable).
- Combined run of `shellspec` on `firewall_fail_closed_spec.sh` (full, 29 examples), `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, and `container_boot_spec.sh`: 46 examples, 0 failures.
- `test/unit/cont_init_firewall_gate_spec.sh`: 7 examples, 0 failures.
- `git diff --stat` excluding `plan/` touches only the three test files below: 606 insertions, no production file.

Run with a private `TMPDIR`/staged HOME. A scratch-only `curl` shim routed `api.github.com` lookups through `gh api`, because the anonymous GitHub API limit was exhausted (see residual 6). The scratch images (07-probe, three red variants) and all test containers were removed afterwards.

### Affected files

- `test/integration/firewall_fail_closed_spec.sh`
- `test/integration/firewall_fail_closed_launcher_spec.sh` (new)
- `test/integration/support/firewall-sidecar-sabotage.sh` (new, test-only, bind-mounted, never baked)
