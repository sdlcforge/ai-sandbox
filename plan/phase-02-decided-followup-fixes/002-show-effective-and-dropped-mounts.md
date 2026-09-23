# Show Effective And Dropped Mounts

## Purpose and scope

This task fixes followup **fism**. Today `ai-sandbox detail`'s optional "Mounts:" section reads the `ai.sandbox.mounts` container-identity label. That label deliberately holds the *declared, composed* mount set, so the display can disagree with what `generate_volume_override()` actually bound:

- A declared mount that lost a destination collision, or that was skipped under `${HOME}/playground`, still shows as mounted.
- An `optional: true` entry whose src is missing never appears at all.

The decision (2026-09-23, final; goes beyond the two options originally posed):

1. The primary "Mounts:" listing shows the real, effective mount set: after precedence resolution and after skips.
2. Every **dropped** mount is listed separately, with its reason when one is available. That covers mounts lost to a destination collision and mounts skipped because an `optional: true` src is missing. A configured mount is then never silently hidden from the operator, in either direction.

In scope:

- `bin/profile-installer.js`: carry the profile-layer drops out to bash.
- `src/index.sh`: parse them.
- `src/volume-override.sh`: record the emission-layer drops and winners.
- `src/status.sh`: `_status_gather_mounts()`, `_render_status_human()`, `_render_status_json()`, `do_status()`.
- Any compose or label wiring the chosen persistence mechanism needs.
- Unit and integration specs.
- The spec and README text that describes `detail`'s Mounts output.

Out of scope: changing any precedence, dedup, or skip *rule*. This task only makes the existing rules' outcomes visible.

## Requirements

1. **Preserve container identity.** The `ai.sandbox.mounts` label keeps its current meaning, which is the declared, composed set described in the spec's "Container identity: the `ai.sandbox.mounts` label" section, and `running_config_matches()` (`src/utils.sh`) keeps comparing it unchanged. The profile composition hash, which covers names plus capabilities, must not change. Any new record you add must be **excluded** from `running_config_matches()`.
2. **Capture drops at both layers**, with reasons. See [Investigation findings: fism](../notes/investigation-findings.md#fism-where-mounts-are-dropped-today).
   - Profile layer (`bin/profile-installer.js`):
     - a later profile's `mounts:` entry dropped in `compose()` because it collided with a leftmost profile's entry *and differed from it*;
     - an `optional: true` entry dropped in `validateMounts()` because its src is missing.

     Emit these in the JSON blob as a new field, for example `dropped_mounts: [{src, dst, read_only, profile, reason, winner?}]`. Keep the existing `mounts` array and the `AI_SANDBOX_MOUNTS` transport byte-for-byte unchanged.
   - Emission layer (`src/volume-override.sh`):
     - an entry from any of the four sources that `_vo_claim_mount()` drops as a *differing* collision (record the winner's source label and src);
     - a profile `mounts:` entry skipped because its destination is under `${HOME}/playground`.

     Also record the winning set, with each winner's source label, which is the data `_VO_WIN_*` already holds.

     Identical-duplicate drops (same src and mode as the winner) do not need to be listed, because the mount is in effect.
   - Reason values must be a small, stable, documented vocabulary, for example `destination-collision`, `optional-src-missing`, `playground-reserved`. Include the winner when the reason is a collision.
3. **Persist what was bound, for `detail` to read later.** `detail` runs in a later invocation from the one that created the container, so the effective and dropped sets for the *current container* must be recoverable at that point. Choose the mechanism yourself (new non-identity labels emitted in the generated override file, a per-instance host-side state file, deriving the effective set from `docker inspect .Mounts`, or a combination), subject to these constraints:
   - It reflects what was bound when the container was created. It must not be a fresh recomputation against the host's current state, unless it is clearly labeled as such.
   - It **must not introduce a new silent `docker compose up -d` recreate**. No new compose-level value may change in a case where the emitted `volumes:` list and the existing identity labels do not change. (Compose recreates a running container when its config changes, and `running_config_matches()` would not prompt for that.) If you use labels, justify in your report why they cannot drift independently of the volumes, or pick a different mechanism.
   - A container created before this change still renders sensibly. Fall back to today's label-based listing with a one-line note that the effective and dropped details are unavailable for that container.

   Record the chosen mechanism and the rejected alternatives in the task doc's Status section.
4. **Human rendering** (`_render_status_human()`):
   - The primary "Mounts:" section lists the effective set as `src -> dst (ro|rw)`, keeping the current formatting style, annotated with the source. Scope: every bind the generated override applied across all four sources, not only profile-declared entries, since this is the post-precedence set.
   - A separate "Dropped mounts:" section appears only when there are drops. It lists each dropped entry with its reason, and for collisions it names the winner.
   - When the effective and dropped sets are both empty, both sections are omitted, as today.
   - Optional: when a surviving mount's destination is under `${HOME}/.config` and the config overlay is active, annotate it as shadowed. This mirrors the existing warning in `generate_volume_override()`. Do it only if it is cheap.
5. **JSON rendering** (`_render_status_json()`). Keep the `mounts` key as the *effective* array, with element shape `{src, dst, read_only}` plus an added `source` field. Add a top-level `dropped_mounts` array of `{src, dst, read_only, source, reason}`, plus `winner` for collisions. Both are always present (as `[]` when empty). Existing consumers that read `mounts[].src/dst/read_only` keep working. The JSON shape is part of the documented machine interface (`docs/architecture.md` "Status as both human and machine interface"), so update that description if it lists fields.
6. **Tests.**
   - Unit (`test/unit/profile_installer_spec.sh`): the JSON blob carries `dropped_mounts` for a differing cross-profile collision (fixtures `mnt-conflict-a.yaml` / `mnt-conflict-b.yaml`, or `mnt-dup-*`) and for an optional missing src (`mnt-optional-missing.yaml`). Assert that `mounts` is unchanged in both cases.
   - Unit (`test/unit/ai_sandbox_spec.sh`): `generate_volume_override()` records a volume-maps-beats-profile collision drop and a playground skip. The human and JSON renderers produce the effective and dropped sections from representative inputs.
   - Integration (`test/integration/declared_mounts_spec.sh`): with a real container, show that `detail` and `detail --json` list a collision-dropped mount under dropped, and not under effective. Also show that an optional missing-src mount appears under dropped.
7. **Docs.**
   - Update `docs/ai-sandbox-profiles-spec.md`'s "Declared mounts and mount-source precedence" section, the subsection that describes the label (keep its text about the label's identity role, and add how `detail` now reports effective and dropped mounts), and any `detail` mention that describes the Mounts section. **Do not edit** the "Merge rules by field type" table (task 004 owns it) or the `network` section.
   - Update `README.md` only if it describes `detail`'s Mounts output. Grep for it.
   - Update the `src/status.sh` comments that currently say the section reads the declared label.

## Validation

- `make lint` and `make test.unit` pass.
- `shellspec test/integration/declared_mounts_spec.sh` passes with the new examples.
- `ai-sandbox <name> detail --json | jq '.mounts, .dropped_mounts'` shows the effective and dropped arrays for a composition with a known collision. A pre-existing container, created before this change, still renders without error.
- `git diff` shows that `running_config_matches()`'s compared label list is unchanged, and that `AI_SANDBOX_MOUNTS` derivation in `src/index.sh` produces identical output for identical profiles.
- A running instance with a known collision: `ai-sandbox <name> start` with unchanged inputs does **not** recreate the container. Check that the container ID is unchanged before and after.

## Metadata

architectural_impact: true

## Assumptions

- The "effective set" is the post-precedence set of all four override sources, not just profile-declared entries. This reads the decision's "what was actually bound" literally. If you find this conflicts with an existing documented contract, halt and report rather than narrowing it on your own.
- Bash 3.2 compatibility applies (no associative arrays). Follow the existing parallel-array idiom in `src/volume-override.sh`.

## References

- `plan/followups.yaml` item `fism` in the main checkout.
- [Investigation findings: fism](../notes/investigation-findings.md#fism-where-mounts-are-dropped-today).
- `bin/profile-installer.js` `compose()` (mounts merge), `validateMounts()`, `renderJsonBlob()`.
- `src/volume-override.sh` `_vo_claim_mount()`, `generate_volume_override()`.
- `src/status.sh` `_status_gather_mounts()`, `_render_status_human()`, `_render_status_json()`, `do_status()`.
- `src/utils.sh` `running_config_matches()`.
- `docs/ai-sandbox-profiles-spec.md` "Declared mounts and mount-source precedence" and its "Container identity: the `ai.sandbox.mounts` label" subsection.
- `docs/architecture.md` "Status as both human and machine interface".

## Checkpoint hints

- After the profile-installer `dropped_mounts` emission and its unit specs.
- After the `generate_volume_override()` recording and the persistence mechanism.
- After the `status.sh` rendering (human and JSON) and its unit specs.
- After the integration spec and doc updates.
