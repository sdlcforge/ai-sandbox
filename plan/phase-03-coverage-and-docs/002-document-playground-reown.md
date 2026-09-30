# Document Playground Reown In The README

## Purpose and scope

Update `README.md` so users know how to fix ownership for `--static-playground`, and remove the
statements that the defect is deliberately unfixed. `docs/architecture.md` is handled by the phase 4
doc-updates task; do not edit it here.

## Requirements

1. In "Playground isolation": replace the "Known limitation: ... remains unfixed" paragraph with the
   real behaviour: the overlay mounts `metacopy=on`, no boot-time pass runs (keep the measured
   11 min cold / 3.5 min warm / EIO-ESTALE rationale as the reason), and the remedy is the explicit,
   path-scoped `sandbox-volumes reown ~/playground/<repo>`. Include the sizing guidance (one repo
   subtree is on the order of a minute or less; the whole tree is not recommended) and the
   `--owner-only` option.
2. In the `sandbox-volumes` section: update the `reown` usage block and prose (the no-path form skips
   `playground`, the `--owner-only` flag, tolerance of vanished-origin stubs reported as a skipped
   count) and delete the sentence saying `reown` never touches the playground overlay and cites
   followup `XZgW`.
3. State the operational caveats: an instance created before this change needs recreating for the
   `metacopy=on` mount; the atomic-rename and stale-cached-size caveats apply to the playground
   overlay too; a file created on the host after a `reown` needs another `reown`.
4. Keep the "Not related to `--mode static`" paragraph and the rest untouched.

## Validation

- `grep -n XZgW README.md` returns nothing; no remaining text says the playground overlay is
  unfixed or that `reown` refuses it.
- Every command shown in the new text is accurate against the shipped `sandbox-volumes --help`.
- `make lint` clean (markdown/shell checks the repo runs).

## Metadata

architectural_impact: false

## References

- [Design note](../notes/static-playground-ownership-design.md)
- README sections "Config isolation", "Inspecting and syncing overlay volumes", "Playground isolation"

## Status

- Outcome: succeeded (2026-09-29).
- `README.md` "Playground isolation" and `sandbox-volumes` sections rewritten against the shipped `usage()` text (exit contract, summary line, `--owner-only`, no-path form skipping playground, scoped playground form, recreate requirement, caveats). Stale `XZgW` / "unfixed" / "refuses" text removed.
- Validation: `grep XZgW README.md` empty; `make lint` clean.
- Files: [README.md](../../README.md)
