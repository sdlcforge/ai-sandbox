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

## Status

**succeeded** — 2026-09-05.

Implemented the `mounts:` field in `bin/profile-installer.js` per task 001's finalized spec
(`docs/ai-sandbox-profiles-spec.md`), plus the two manager-approved additions folded into this
task: an `optional: true` per-entry flag and a reserved-destination rejection list.

Changes to `bin/profile-installer.js`:

- `mounts` added to `KNOWN_KEYS`.
- A new `MOUNT_LIST_FIELDS = ['mounts']` field class, kept separate from `OBJECT_LIST_FIELDS` (this
  is also what excludes `mounts` from `validateAndDetectLocal()`'s local-detection loop, satisfying
  the "`mounts` does not participate in local detection" spec decision without a special case).
- `validateSchema()` validates each `mounts` entry structurally: `src` required string, `dst` /
  `read_only` / `optional` optional and type-checked, unknown keys warn (not die), mirroring the
  top-level unknown-key rule.
- `expandHomeTokens()` implements the bounded `~` / `${HOME}` / `$HOME` expansion only — no `eval`,
  no other variable, no glob — applied to both `src` and `dst`.
- `resolveMountEntry()` resolves one entry end-to-end: expand, resolve `src` relative to the
  declaring profile's directory (absolute `src` normalized in place), default `dst` to the resolved
  `src` or expand+require-absolute an explicit `dst`, normalize `dst` with POSIX semantics
  (`normalizeContainerPath()`, since `dst` is always a container/Linux path regardless of host OS),
  enforce the `:`/`|`/control-character restriction (`validateMountToken()`) on both `src` and `dst`,
  and reject a reserved destination (`isReservedMountDestination()`).
- Reserved-destination rejection (manager addition): dies naming the entry and profile when the
  normalized `dst` is at/under `/run/ai-sandbox`, `/mnt/ai-sandbox`, `/var/lib/ai-sandbox-rw`,
  `/var/lib/ai-sandbox-overlay`, or `/var/lib/ai-sandbox-firewall`, or is *exactly*
  `${HOME}/.claude` or `${HOME}/.config` (a strict subpath of either, e.g.
  `${HOME}/.claude/plugins/x`, is intentionally **not** reserved, per the spec's own carve-out).
- The composition merge (`compose()`) treats `mounts` as a destination-keyed list, not a
  `{src,dst}`-pair-keyed one like `skills`/`hooks`/`agents`: union, deduplicated on normalized `dst`,
  leftmost profile wins. An identical duplicate (same `src`, `read_only`, `optional`) is dropped
  silently; a differing one is dropped with a warning naming both profiles and which entry won.
- `validateMounts()` (new, called from `main()` after `validateRequiredEnv()`) runs on the
  post-merge, already-deduplicated winners only: a missing `src` is a hard nonzero exit naming the
  path and declaring profile, unless the entry set `optional: true`, in which case it warns and the
  entry is dropped from the output. A losing duplicate from the merge is never existence-checked —
  its `src` has no further effect once dropped, which is a deliberate simplification (see the
  `resolveMountEntry()` / `validateMounts()` doc comments) rather than a fallback/reopen of the merge
  decision; flagged below as a decision the spec doc doesn't explicitly settle.
- `renderJsonBlob()` emits `mounts` as a fully-resolved, fully-defaulted `{src, dst, read_only}[]`
  array; `optional` is deliberately not emitted (consumed entirely host-side, per spec).
- Composition-hash (`computeHash()`) and the env block (`renderEnvBlock()`) are untouched — `mounts`
  was already structurally excluded (hash input is profile names + capabilities only), matching the
  spec's decision without requiring a code change.

No changes were made to `src/volume-override.sh`, `src/index.sh`, or
`docker/docker-compose.yaml` — those are tasks 003/004's scope (four-source precedence/dedup at
emission time, `AI_SANDBOX_MOUNTS` flattening, and the `ai.sandbox.mounts` label), confirmed absent
from the codebase before starting (`AI_SANDBOX_MOUNTS` does not exist yet).

Validation:

- New unit coverage in `test/unit/profile_installer_spec.sh` (new `mounts field` `Describe` block,
  18 examples) — **passed**. Covers: identity mount defaulting, explicit `dst`/`read_only`, missing
  `src` hard error (naming profile and path), `optional: true` missing-`src` warn-and-skip, union
  across two composed profiles, first-occurrence ordering, silent dedup of an identical entry across
  two profiles, warn-and-leftmost-wins for a differing entry at the same `dst`, `~` home expansion,
  `mounts` *not* triggering `PROFILE_LOCAL=true` for an outside-profile-dir `src`, rejection of a
  reserved prefix and of the exact `${HOME}/.claude` destination, acceptance of a strict subpath of
  `${HOME}/.claude`, rejection of `:`/`|` in `dst`/`src`, rejection of a relative `dst`, rejection of
  a mounts entry with no `src` field, and a warn-not-die on an unknown entry key. New fixture files
  under `test/fixtures/profiles/mnt-*.yaml`, `test/fixtures/profiles/mnt-data/seed.txt`, and
  `test/fixtures/mnt-home/existing-mount-target.txt`.
- `make test.unit` — **7 pre-existing, unrelated failures**, all in `test/unit/ai_sandbox_spec.sh`
  (teardown/dropped-profile/fix-ssh dispatch regressions). Verified via a scratch A/B comparison
  (swapping `bin/profile-installer.js` back to its committed `HEAD` content and re-running
  `test/unit/ai_sandbox_spec.sh` in isolation): the identical 7 examples fail with zero changes to
  this task's diff present, so they are not caused by this task. This exact failure set is already
  independently documented in `plan/followups.yaml` (the entry beginning "7 pre-existing make
  test.unit failures ... confirmed present on baseline via repeated independent git-stash A/B
  comparisons ... independently flagged at least six separate times across four phases"). All 46
  examples in `test/unit/profile_installer_spec.sh` (18 new + 28 pre-existing) pass; the full run is
  535 examples / 7 failures, all 7 pre-existing.
- `make lint` — **passed** (after rewording three new `It` description strings that shellcheck's
  SC2016 flagged for containing a literal `$` inside single quotes — no functional change, text
  only).
- Output matches task 001's spec doc — **passed**, cross-checked field-by-field against
  `docs/ai-sandbox-profiles-spec.md`'s "mounts (list of objects)", "src and dst resolution",
  "Character restrictions", "Missing src", "mounts does not participate in local detection",
  "Merge rules by field type", "Reserved and skipped destinations" (validation-time half only —
  the `${HOME}/playground` skip-with-warning is emission-time, task 003's scope), and "The
  profile-installer.js Node script" sections.

Decisions made (not pre-specified by task 001 or the manager's additions):

- A losing duplicate in the destination-keyed merge (two composed profiles declaring the same
  `dst`) is never existence-checked and never falls back to a competing profile's entry for that
  `dst` if the winning entry turns out to be an `optional: true` entry whose `src` is later found
  missing — the `dst` is simply dropped from the output in that case, it does not chain to the next
  profile's declaration. The spec's "Destination-keyed list" merge-rule row doesn't address this
  interaction explicitly; this reads as the natural extension of "leftmost wins" and keeps the
  merge/validate separation the rest of the file already uses (`compose()` resolves and merges,
  `validateMounts()` — like `validateAndDetectLocal()` before it — validates the already-merged
  result). Flagging in case the manager wants the alternative (re-open the merge on an
  optional-missing drop) instead.
- Character-restriction and reserved-destination validation run on the fully-expanded, fully-
  resolved `src`/`dst` (post `~`/`${HOME}` expansion and post path resolution/normalization), not on
  the raw YAML string. The spec states the restriction without pinning this timing explicitly;
  validating the resolved value is what actually reaches every downstream consumer (JSON blob,
  eventually `AI_SANDBOX_MOUNTS`), so that is the value enforcement should protect.

Affected files:

- `bin/profile-installer.js`
- `test/unit/profile_installer_spec.sh`
- `test/fixtures/profiles/mnt-*.yaml` (20 new fixture profiles)
- `test/fixtures/profiles/mnt-data/seed.txt` (new fixture data file)
- `test/fixtures/mnt-home/existing-mount-target.txt` (new fixture data file)
