# Profile Declared Mounts

## Purpose and scope

Phase 7 of the federated `flow-claude-ai-sandbox` plan. It adds a first-class way for a profile to
declare the bind mounts it needs, so that a reproducible environment is fully described by its
profile file rather than by a profile file *plus* a hand edit to a global, user-owned file with no
per-project or per-profile override.

The motivating case is a Claude Code plugin marketplace installed outside `~/.claude`,
`~/.config`, and the `~/.<plugin>` dot-dir convention — reaching it inside the container today
requires adding a line to `~/.config/ai-sandbox/volume-maps` by hand, which is what made the
verified Flow profile a three-artifact setup instead of a one-artifact one.

## Goals

- **A `mounts:` profile field**, composed exactly the way the existing list fields are: a union
  across composed profiles, following the object-list precedent set by `skills`/`hooks`/`agents`
  and the composition rules the profiles spec already states. A profile that knows it needs a
  mount says so in the profile.
- **Enough expressiveness for the real cases, and no more.** At minimum a source path, a
  destination path defaulting to the identical path (matching what `volume-maps` and the
  marketplace auto-mount already do), and read-write vs read-only. Read-write matters concretely:
  the `11-flow-tools-provision` cont-init stage builds `flow-mcp` inside the marketplace checkout
  it mounts, so a read-only mount of that path breaks it. Whether a mount can be declared optional
  (skip silently when the host path is absent) rather than a hard error is a design decision for
  the phase; the profiles spec's existing "missing `src` path is a nonzero exit" rule for
  `skills`/`hooks`/`agents` is the precedent to weigh against.
- **The mount set participates in container identity.** Editing a profile's `mounts:` list must
  not be a silent no-op on the next `start`. `is_build_stale` already tracks profile-YAML mtimes so
  an image rebuild is forced, but `running_config_matches()` compares an explicit list of
  `ai.sandbox.*` labels and the composition hash is computed over profile *names* plus
  capabilities, not profile *content* — so a changed mount set is currently invisible to the
  recreate decision. `ai.sandbox.add-host` / `ai.sandbox.allow-egress` are the shape to follow.
- **The existing mount machinery is upgraded, not duplicated.** `generate_volume_override()`
  already emits mounts, already carries the `${HOME}/playground` skip rules that exist to stop a
  redundant nested bind from silently downgrading an already-writable subtree to read-only, and
  already auto-mounts `file://` marketplace paths read-only. The new field belongs in that same
  emission point, honoring the same skip rules, with the interaction between an explicit `mounts:`
  entry and an overlapping auto-mount resolved deliberately rather than by emission order.
- **`~/.config/ai-sandbox/volume-maps` keeps working.** It is the right escape hatch for a
  machine-local mount that belongs to no profile; this phase makes it unnecessary for a mount a
  profile itself knows about, not obsolete.
- **`local: true` detection is considered.** A `mounts:` `src` is a host path and is usually
  absolute, so the existing "references paths outside its own directory ⇒ `local: true`" rule
  would flag essentially every profile that declares a mount. Whether `mounts:` participates in
  that rule at all is a decision the phase must make explicitly rather than inherit.

## Inputs

- `docs/ai-sandbox-profiles-spec.md` — the canonical schema, the composition-rules table, and the
  `profile-installer.js` interface contract, all of which this phase extends. It is the source of
  truth and must be updated in the same phase as the code.
- `bin/profile-installer.js` — `KNOWN_KEYS` (line ~65), the `STRING_LIST_FIELDS` /
  `OBJECT_LIST_FIELDS` / `SCALAR_FIELDS` classes (lines ~82–84), the per-field validation block,
  the merge loop, the path-resolution step, and the three output blocks (shell `KEY=VALUE`,
  sentinel-delimited path pairs, JSON blob) — a `mounts:` list has to reach bash through one of
  them.
- `src/volume-override.sh` `generate_volume_override()` — the emission point, its `volume-maps`
  parsing, its `file://` marketplace auto-mount (lines ~111–159), and its `${HOME}/playground`
  skip rules.
- `src/index.sh` lines ~377–404 — where the merged profile JSON is unpacked into `AI_SANDBOX_*`
  environment variables, the pattern a `mounts:` value would follow.
- `src/utils.sh` `running_config_matches()` and `restore_saved_config()`, plus
  `docker/docker-compose.yaml`'s label block — the container-identity plumbing.
- `test/unit/profile_installer_spec.sh` — the existing profile-installer unit suite.
- The empirical motivation: `flow-profile-container-verification.md` §1b and §3 in the `flow` plan
  worktree, and the corrective finding about the existing `file://` marketplace auto-mount in
  [source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md), which the phase
  should read before assuming no profile-reachable mount mechanism exists.

## Outputs

- A specified, validated, composed `mounts:` field, end to end from profile YAML to the generated
  compose override.
- An `ai.sandbox.*` label (or equivalent) making the effective mount set part of the
  config-match/recreate decision, with the usual consent prompt on a change.
- Updated `docs/ai-sandbox-profiles-spec.md` (schema, field reference, composition table,
  installer output formats) and `README.md`'s "Declaring additional mounts" section, which
  currently presents `volume-maps` as the only option.
- Unit coverage in the profile-installer suite for validation, composition, and dedup, plus
  integration coverage that a declared mount actually appears inside a running container with the
  expected read-write mode.
- **For the `flow` side:** the exact field name and entry shape a Flow-authored profile should
  declare for the marketplace-source mount, replacing the `~/.config/ai-sandbox/volume-maps` step
  in the verified `flow` profile draft. Also worth feeding back: the existing `:ro` marketplace
  auto-mount is not a substitute, for the `provision-flow-tools.sh` write reason above.
