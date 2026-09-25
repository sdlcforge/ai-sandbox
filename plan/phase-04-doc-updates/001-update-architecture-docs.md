# Update Architecture Docs

## Purpose and scope

This task updates the architecture and spec documents to match the behaviour this plan changed: SSH socket pinning for existing instances, the Compose config-hash plus image-ID drift predicate, and the consent gate that now covers stopped as well as running instances. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **role_doc:** `plugins/flow/roles/architect-backend.md`
- **Implementation task documents that surfaced the architectural implications** (paths relative to the plan worktree; all will be complete when this phase runs):
  - `plan/phase-02-ssh-socket-pinning/001-pin-ssh-bind-source.md`
  - `plan/phase-03-compose-hash-drift-detection/001-compose-hash-drift-predicate.md`
  - `plan/phase-03-compose-hash-drift-detection/002-gate-start-enter-on-drift.md`
  - Also read their task reports and the landed diff. The authoritative behaviour summary is [resolved design](../notes/resolved-design.md).
- **Files to review:**
  - `docs/architecture.md`:
    - "SSH agent forwarding is decoupled from the host path": describe the render-source variable, pinning for existing instances, the liveness check, the dead-recorded-socket handling for stopped instances, recreate adopting the live socket, and that the stale-socket warning now genuinely fires on `start`/`enter`.
    - "Config persistence and restore": the `running_config_matches()` dimension enumeration and its "explicit invocation always wins" prose. Describe the config-hash plus image-ID predicate as the recreate signal, the retained label comparison, the stopped-instance consent gate and its decline branches, and the one-time prompt per instance after a Compose upgrade changes the hash algorithm.
    - "Binding the marker to this boot" (around line 385): it names `volume-maps`, plugin dot-dir and same-tag rebuild as undetected recreate triggers. Correct it, and describe the handshake reset's new guard.
    - "Plugin mount generation" (around line 155) and any other statement that host-derived mount drift is "outside container identity".
  - `docs/ai-sandbox-profiles-spec.md` (the spec found by the `docs/*-spec.md` glob):
    - "Declared mounts and mount-source precedence" (around line 583: "remains outside container identity") and the "Why a file, not a label" / "Why write-after-success" paragraphs (around lines 624 and 626), which reason from host-derived drift not recreating. Correct them for the new drift predicate and for the declined-start branch skipping the mounts-state write.
    - Any other statement that a stopped instance recreates without a prompt.
  - `README.md` and `src/help.sh` usage text, only if they describe `start`/`enter` recreate or consent behaviour.
- **Do not** fold in followup `80fo` (the claim at `docs/ai-sandbox-profiles-spec.md` around line 484 that `network.allow` carries its own `ai.sandbox.*` label). Leave that sentence as it is even though it sits near text this task edits, and mention in the report that it remains open under `80fo`.
- Do not describe followups `i3hO` or `hioY` as fixed.

## Validation

- Each file and section listed above was reviewed, and the report states per section whether it was changed or already correct.
- `grep -n "outside container identity" docs/` returns no statement that contradicts the new drift predicate.
- `grep -n "running_config_matches" docs/` returns only references that match the landed code (renamed or retained helper).
- The "SSH agent forwarding" section no longer says the compose file bind-mounts "the host's current socket" unconditionally.
- The `80fo` sentence in `docs/ai-sandbox-profiles-spec.md` is unchanged (`git diff` shows no edit to it).
- `make lint` passes, run on its own.
