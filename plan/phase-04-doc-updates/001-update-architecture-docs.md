# Update Architecture Docs

## Purpose and scope

Update the architecture and spec documentation to reflect the changes planned in this plan:
the playground overlay now mounts `metacopy=on`, and `sandbox-volumes reown` gained path-scoped,
ESTALE/EIO-tolerant, playground-safe behaviour and an `--owner-only` flag.

## Requirements

- Planned implementation task docs that surfaced the architectural implications (paths relative to
  the plan worktree root):
  - `plan/phase-01-playground-metacopy-mount/002-playground-metacopy-mount-ladder.md`
  - `plan/phase-02-tolerant-scoped-reown/001-tolerant-scoped-reown-engine.md`
- Files to review and update where needed:
  - `docs/architecture.md`, in particular the "`~/playground` is copy-on-write when
    `--static-playground` is set" section (replace "Same ownership defect, deliberately unfixed"
    with the shipped mechanism) and the `reown [<path>]` paragraph under the `sandbox-volumes`
    section (tolerance, `--owner-only`, playground skip in the no-path form).
  - `docs/ai-sandbox-profiles-spec.md`: review only; edit only if it describes overlay ownership
    or `reown` behaviour.
- `role_doc: plugins/flow/roles/architect-backend.md`
- Follow the task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- `docs/architecture.md` no longer says the playground overlay's ownership defect is unfixed or that
  `reown` refuses it, and matches the shipped `06-overlay-playground` and `sandbox-volumes` source.
- `docs/ai-sandbox-profiles-spec.md` was reviewed and either updated or confirmed unaffected.
- No dangling references to followup `XZgW` remain in `docs/`.
