# Update Architecture Docs

## Purpose and scope

Update the architecture and spec docs to reflect this plan's changes: the capability-based plugin safety preflight, the new `src/plugin-safety.sh` module, the `--allow-plugin` acknowledgement store, and the changed `detail --test-check` semantics. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- These implementation task docs surfaced the architectural implications (paths relative to the plan worktree):
  - `plan/phase-01-capability-preflight/001-capability-classifier.md`: new `src/plugin-safety.sh` subsystem; manifest and settings scan.
  - `plan/phase-01-capability-preflight/002-allow-plugin-acknowledgements.md`: new CLI option and persisted store under `~/.config/ai-sandbox/`.
  - `plan/phase-01-capability-preflight/003-rewire-preflight-decision.md`: changed preflight semantics and `detail --test-check` semantics.
- Files to review:
  - `docs/architecture.md`, specifically:
    - the numbered pipeline step "Plugin-conflict preflight" (around line 127),
    - the module list or overview wherever `plugin-conflicts.sh` is described (add `plugin-safety.sh`),
    - "Concurrency invariant (why plugin detection is strict about matching)" (around line 250). Rewrite it around shared-state paths and the decision matrix, and keep the strict process-matching rationale for the live-writer and `kill-local-ai` use,
    - "Status as both human and machine interface" and "Mount-aware `--test-check`" (around line 2120),
    - any mention of `--force` as a preflight bypass.
  - `docs/ai-sandbox-profiles-spec.md` (the spec, found by the `docs/*-spec.md` glob): the plugin-name matching sentence around line 167 ("consistent with the existing plugin-conflict preflight"). Also note that profile-declared plugins take part in the safety scan.
- role_doc: `plugins/flow/roles/architect-backend.md`
- Task-procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`

## Validation

- Every section listed above has been reviewed, and is either updated or explicitly confirmed accurate in the report.
- `grep -n 'plugin-safety' docs/architecture.md` finds the new module.
- `grep -n 'refuses to start the container when it detects host-side' docs/architecture.md` returns no hits.
- `grep -n -- '--force' docs/architecture.md`: remaining hits describe only the deprecated alias or unrelated flags.
- Only `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` changed (excluding `plan/`).
