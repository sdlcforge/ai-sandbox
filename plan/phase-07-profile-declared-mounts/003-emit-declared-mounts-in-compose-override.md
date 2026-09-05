# Emit Declared Mounts In The Generated Compose Override

## Purpose and scope

Wire task 001/002's `mounts:` field through to the actual container: unpack it from the installer's
JSON output and emit the corresponding `volumes:` entries in the generated compose override, with
correct dedup and precedence across **all four** mount sources (dot-dir plugin mounts,
`volume-maps`, `file://` marketplace auto-mounts, and the new declared `mounts:`).

Touches disjoint files from task 002 (this task: `src/index.sh` and `src/volume-override.sh`; task
002: `bin/profile-installer.js`), so the two can run in parallel once task 001 lands — they are only
softly coupled: this task's unit tests set `AI_SANDBOX_MOUNTS` directly, exactly as the existing
`generate_volume_override() file:// marketplace mounts` block sets `AI_SANDBOX_MARKETPLACES`
(`test/unit/ai_sandbox_spec.sh:3039+`), rather than depending on task 002's actual JSON parsing.

## Requirements

- `src/index.sh` (alongside lines ~376-404): unpack `mounts` from `PROFILE_JSON` into
  `AI_SANDBOX_MOUNTS` and export it, per task 001's transport encoding.
- `src/volume-override.sh`'s `generate_volume_override()`: emit declared mounts at the same
  emission point as the existing three sources.
- Honor the `${HOME}/playground` skip rule (`src/volume-override.sh:96-107` and `143-155`) for the
  new source exactly as it applies to the existing three.
- **Implement task 001's destination-keyed dedup/precedence rule across all four sources** — this is
  a real, pre-existing latent defect (colliding `volumes:` entries for the same destination path
  across the existing three sources, which Docker rejects at container create) that this task fixes
  for the first time, not merely a guard against the new fourth source colliding with itself.
  Empirically confirm the current failure mode (a real collision, reproduced) rather than assuming
  it, before implementing the fix.

## Validation

- New unit coverage in `test/unit/ai_sandbox_spec.sh`, modeled on the existing
  `generate_volume_override()` describe blocks at lines ~2987-3150.
- A test reproducing the pre-existing cross-source collision (e.g. a `volume-maps` line and a
  `file://` marketplace auto-mount both naming the same destination) and confirming the fix resolves
  it per task 001's precedence rule.
- `make test.unit` and `make lint` pass.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Task 001's spec update (`docs/ai-sandbox-profiles-spec.md`)
- `src/volume-override.sh` (existing `generate_volume_override()` implementation)
