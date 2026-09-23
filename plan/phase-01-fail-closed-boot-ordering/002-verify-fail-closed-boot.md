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
