# Document Declared Mounts And Report The Flow Profile Shape

## Purpose and scope

Rewrite the user-facing documentation for declaring mounts, now that a profile field exists, and
produce the concrete deliverable the federated `flow`-side plan is waiting on: the exact `mounts:`
entry a Flow profile should declare for its plugin-marketplace-source mount.

## Requirements

- Rewrite `README.md`'s "Declaring additional mounts" section (currently starting around line 110),
  which today presents `~/.config/ai-sandbox/volume-maps` as the only option. Lead with the new
  profile field; keep `volume-maps` documented as the machine-local escape hatch for cases a
  shareable profile can't express.
- Reconcile `docs/ai-sandbox-profiles-spec.md` (updated by task 001) against what actually shipped
  in tasks 002-004, if implementation deviated from the original design in any way.
- **Report deliverable for hand-off to the `flow`-side plan**: state, verbatim, the exact `mounts:`
  entry a Flow-authored profile should declare to mount its plugin marketplace source into the
  container — replacing the `~/.config/ai-sandbox/volume-maps` manual-edit step the `flow`-side
  research assumed was necessary.

## Validation

- Documentation accurately reflects shipped behavior (cross-check against tasks 002-004's actual
  code, not just task 001's original design intent).
- The flow-side hand-off deliverable is stated explicitly and unambiguously in this task's
  completion report, not merely implied by the doc prose.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Task 001's spec update (`docs/ai-sandbox-profiles-spec.md`)
- `README.md`'s existing "Declaring additional mounts" section
