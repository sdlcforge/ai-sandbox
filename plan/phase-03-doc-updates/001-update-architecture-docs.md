# Update Architecture Docs

## Purpose and scope

Review the architecture docs, the spec, and the developer-facing docs, and update them so they reflect the changes this plan implemented:

- the `QUIET` default wiring and the `--quiet` stdout-leak fixes (phase 01)
- the reserved-mount-destination ancestor guard (phase 02)

Follow the `update-architecture-docs` task-procedure.

## Requirements

- **Implementation task docs that surfaced the implications** (paths relative to `plan_worktree_path`). They will be complete when this phase runs:
  - `plan/phase-01-quiet-wiring/001-fix-quiet-default-wiring.md`
  - `plan/phase-01-quiet-wiring/002-fix-quiet-stdout-leaks.md`
  - `plan/phase-02-mount-ancestor-guard/001-reject-reserved-ancestor-destinations.md`

  Phase 02's task changes spec-defined behavior: the reserved-destination validation rule in `docs/ai-sandbox-profiles-spec.md`. That task already updates the spec's "Reserved and skipped destinations" section itself. Here, confirm that the update is complete and consistent with every other place the rule is summarized.
- **Files to review:**
  - `docs/ai-sandbox-profiles-spec.md`, found via the `docs/*-spec.md` glob. Check the "Reserved and skipped destinations" section, the Decision index table, and any other summary of the reserved list.
  - `docs/architecture.md`. Check the declared-mount precedence summary around line 185, and anything describing `QUIET`, `--quiet`, or `parse_options` Phase 5, in the "Command flow" section around lines 49-75.
  - `CLAUDE.md`, "Conventions". The line "`status` defaults to verbose (`QUIET=0`)..." still uses the pre-restructure verb name `status`; the verb is now `detail`. Make sure it accurately describes the now-working Phase 5 default.
  - `README.md`, where `--quiet`/`-q` is described around line 93. Check that it matches the effective behavior.
- **role_doc:** `plugins/flow/roles/architect-backend.md`
- **Procedure:** follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- Each file listed above was read and reviewed against the completed task docs. The task Status records, per file, whether it was already correct or which sections were edited.
- `docs/ai-sandbox-profiles-spec.md` states the strict-ancestor rejection rule consistently everywhere it summarizes reserved destinations.
- `CLAUDE.md`'s QUIET convention line names `detail` rather than `status`, and matches the implemented default.
- No doc edit contradicts the landed code: spot-check against `src/options.sh` Phase 5 and `bin/profile-installer.js`'s reserved-destination functions.
