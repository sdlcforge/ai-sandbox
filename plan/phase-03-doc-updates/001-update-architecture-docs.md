# Update Architecture Docs

## Purpose and scope

Update the architecture and spec docs so they match what this plan changed. Several Phase 1 and Phase 2 tasks edited these docs as they went. This task checks that the landed documentation matches the landed code, and fills any gaps and resolves any contradictions between the tasks' separate edits. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **Implementation tasks that surfaced architectural implications.** These are completed by the time this phase runs:
  - `plan/phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md`: the boot-halt ordering on firewall failure (the s6 stage structure and the fail-closed guarantee).
  - `plan/phase-01-fail-closed-boot-ordering/002-verify-fail-closed-boot.md`: any residual gaps it recorded.
  - `plan/phase-01-fail-closed-boot-ordering/003-close-raw-exec-boot-window.md`: whether the raw-`docker exec` boot-window race is now fully closed or left with a measured residual (its "W1" segment); if a residual remains, confirm it was recorded as its own `docs/next-steps.md` entry rather than folded back into the boot-window entry.
  - `plan/phase-02-decided-followup-fixes/002-show-effective-and-dropped-mounts.md`: the `detail` human and JSON output contract (`mounts` effective with `source`, new `dropped_mounts`) and any new persistence mechanism.
  - `plan/phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md`: the `start`/`enter`/`create`/`fix-ssh` return semantics, the cont-init completion signal, and the ready-timeout env var.
  - `plan/phase-02-decided-followup-fixes/001-allow-list-npm-registry.md`: the default egress allow-list gained the registry host or hosts.
- **Files to review:**
  - `docs/architecture.md`, especially:
    - "Command flow";
    - "Egress firewall: default-deny, enforced by a privilege-isolated sidecar", including "Halting on firewall failure", the attachment/boot-window paragraph, and "Rule shape";
    - "Flow-tools provisioning …", which also describes the `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` interaction;
    - "`~/.config` is copy-on-write by default", which carries the same halt note;
    - "Status as both human and machine interface".
  - `docs/ai-sandbox-profiles-spec.md` (the project spec, found via the `docs/*-spec.md` glob): the default allow-list wording, "Declared mounts and mount-source precedence", and the `detail` reporting.
  - `docs/next-steps.md`: the boot-window race entry should now be resolved or narrowed.
- `role_doc: plugins/flow/roles/architect-backend.md`
- Procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- Each file listed above has been reviewed against the landed code. The report says, for each one, whether it was already correct or what was changed.
- No doc statement still claims that s6-overlay runs every remaining `cont-init.d` stage before halting on a firewall failure, except where it explicitly describes the pre-fix behavior.
- No doc statement still claims that `start`/`enter` return or attach before cont-init completes. This includes `docs/next-steps.md`'s boot-window entry, which Phase 2 task 003 removes entirely once it lands (Phase 1 task 003 narrows it first, to the launcher-path residual only). If Phase 1 task 003 recorded an unclosed W1 residual, it lives in its own separate `docs/next-steps.md` entry — confirm that entry still exists and accurately reflects the landed measurement, rather than expecting it inside the (by now removed) boot-window entry.
- The default egress allow-list is described the same way in `README.md`, `docs/architecture.md`, and `docs/ai-sandbox-profiles-spec.md`.
- The `detail --json` field description in `docs/architecture.md` (if present) matches `_render_status_json()`'s actual output keys.
