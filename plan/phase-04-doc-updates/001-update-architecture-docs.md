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

## Status

Outcome: **succeeded**, 2026-09-29.

- `docs/architecture.md`: replaced "Same ownership defect, deliberately unfixed" with the shipped mechanism (metacopy mount, no boot walk, measured facts: ~10 ms constant mount, plain-created upper remounts `metacopy=on`, stub-bearing upper mounted plain gives EPERM), the mount ladder with the `.metacopy-used` marker (06-overlay-playground lines 73-136: marker written before first metacopy mount l.76, fail-closed l.80/108, topmost-row confirm l.90, MOUNTED-tracked single umount l.96-99, FSTYPE confirm l.100, refuse when marker pre-existed l.111-118, marker removed then plain l.123-135), the stacked-mount fact (`tail -n1`, sandbox-volumes `_overlay_is_metacopy` l.259-271), rewritten `reown` paragraph (`_reown_walk` l.368-428, `cmd_reown` l.437-525: sudo -n gate l.461, metacopy gate l.472, playground skip l.512, anchored reducer regex l.382, 5-sample/300-byte/printable filter l.384-388, TOCTOU l.359-365, PLAYGROUND_VOLUME l.35), the fixed older "no metacopy" rename-replace bullet, and finding Gd3I plus stale-content/stale-size caveats.
- `README.md`: `--owner-only` now "roughly 2x" citing 4.78 s vs 9.29 s / 20,201 entries (two places); "created before this change" replaced by the checkable `findmnt ... | tail -n1` statement; Gd3I caveats added to the playground caveats.
- `docker/rootfs/usr/local/bin/sandbox-volumes` usage(): "Roughly 2-3x" -> "Roughly 2x". `test/unit/sandbox_volumes_reown_spec.sh`: no existing assertion checked that text, so one `include 'Roughly 2x faster on a large'` line was added to the --help example.
- `docs/ai-sandbox-profiles-spec.md` reviewed: it does not describe overlay ownership or `reown` (only reserved-destination rules), so unchanged.

Validation: `make lint` rc=0; `make test.unit` 1191 examples, 0 failures (504 s); grep shows no `XZgW` in docs/ or README.md; every `](#anchor)` in architecture.md and README.md resolves and relative file links exist (scripted check); node_modules symlink removed before commit.
