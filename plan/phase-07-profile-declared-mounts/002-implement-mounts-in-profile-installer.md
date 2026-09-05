# Implement Mounts In The Profile Installer

## Purpose and scope

Implement task 001's `mounts:` field design in `bin/profile-installer.js`. Depends on task 001's
finalized spec — do not deviate from its entry shape, expansion policy, `local:` behavior, or
transport encoding without flagging the deviation.

## Requirements

- Add `mounts` to `KNOWN_KEYS` (`bin/profile-installer.js:65`).
- Add a field class for mount entries — a new `MOUNT_LIST_FIELDS` alongside the existing
  `OBJECT_LIST_FIELDS`, since mount entries have an optional `dst` and a read-write/read-only mode
  flag and must **not** be existence-checked identically to `skills`/`hooks`/`agents` entries.
- Per-field validation matching task 001's missing-`src` decision.
- The merge/union/dedup loop across composed profiles (list composition follows the existing
  dedup-by-exact-equality, first-occurrence-order rule the other list fields use).
- Path resolution per task 001's `src` expansion policy (no arbitrary `eval`).
- The `local: true` participation behavior task 001 decided.
- JSON-blob output via `renderJsonBlob` per task 001's transport encoding decision.

## Validation

- New unit coverage in `test/unit/profile_installer_spec.sh` (309 lines today) covering: validation
  errors (missing `src` per the decided behavior), union-across-composed-profiles, first-occurrence
  ordering, dedup of identical entries, and the `local:` behavior.
- `make test.unit` and `make lint` pass.
- Output matches task 001's spec doc exactly — cross-check field names, encoding, and defaults
  against `docs/ai-sandbox-profiles-spec.md` as updated by task 001.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Task 001's spec update (`docs/ai-sandbox-profiles-spec.md`)
