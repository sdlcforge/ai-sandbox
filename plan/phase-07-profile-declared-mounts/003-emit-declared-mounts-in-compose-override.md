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

## Status

**succeeded** — 2026-09-05.

Wired task 001/002's `mounts:` field through to the generated compose override and fixed the
pre-existing cross-source collision defect task 001's design pass identified.

Changes to `src/index.sh` (alongside the existing `AI_SANDBOX_MARKETPLACES`/etc. block,
~lines 376-404): added `AI_SANDBOX_MOUNTS`, flattening `PROFILE_JSON`'s `mounts` array into the
`'|'`-joined `<src>:<dst>:<mode>` transport exactly as specified in
`docs/ai-sandbox-profiles-spec.md`'s "Transport from the installer to bash" (the same `jq` filter
given there), and added it to the block's `export` line. Not added to
`docker/docker-compose.yaml`'s `environment:` block and no `ai.sandbox.mounts` label added — both
are task 004's scope (confirmed absent from the codebase before starting).

Changes to `src/volume-override.sh`'s `generate_volume_override()`:

- Two new helper functions, `_vo_normalize_dst()` (destination-path normalization for the dedup key:
  collapses duplicate `/`, resolves `.`/`..`, strips a trailing separator except root; bash-3.2-safe,
  no associative arrays or negative array indices) and `_vo_claim_mount()` (the four-source
  destination-keyed claim/dedup primitive: first call for a given normalized destination wins, an
  identical losing duplicate — same source path and read-only mode — is dropped silently, a differing
  one is dropped with a warning naming both sources).
- The four sources are now processed, and their winners emitted, in precedence order (highest to
  lowest): `volume-maps` > profile `mounts:` (new) > `~/.<plugin>` dot-dir auto-mounts > `file://`
  marketplace auto-mounts — exactly the spec's "Precedence" rule, implemented as "first claim wins"
  since sources are tried in that same order. This reorders the previously dot-dir-first emission
  loop; nothing depends on it (post-dedup no two entries share a destination, and Docker applies
  nested binds parent-before-child regardless of order).
- Profile `mounts:` (`AI_SANDBOX_MOUNTS`) parsing: splits the `'|'`-joined entries, then each
  `<src>:<dst>:<mode>` entry on `:` (safe — `src`/`dst` are guaranteed free of `:`/`|` by
  profile-installer.js's character-restriction validation). Honors the `${HOME}/playground`
  skip rule identically to the pre-existing `volume-maps` and `file://` marketplace sources, except
  — per the spec — it *warns* rather than skipping silently, since a declared mount is something a
  profile author explicitly asked for. The `~/.<plugin>` dot-dir source needed no playground guard:
  its destination (`${HOME}/.<plugin>`) can never fall under `${HOME}/playground` (distinct top-level
  names), so this is a structural non-collision rather than a missing check.
- **Empirically confirmed the actual failure mode before implementing the fix**, per the task doc's
  explicit instruction and task 001's carried-forward correction: reproduced a `volume-maps` entry
  colliding with a `file://` marketplace auto-mount at the same destination against the *pre-fix*
  code (new unit test below) and confirmed the pre-fix behavior is a silent last-write-wins drop (the
  marketplace's read-only entry survives, silently downgrading the volume-maps read-write intent) —
  not a hard Docker engine error — matching task 001's Compose v5.3.0 empirical finding exactly. The
  fix (destination-keyed precedence, above) makes `volume-maps` win deterministically and, when the
  losing entry differs from the winner, warns instead of silently dropping it.
- Emission now writes every surviving `volumes:` entry as a **single-quoted YAML scalar** with any
  embedded `'` doubled (e.g. `- '/host/da''ta:/opt/dst'`), fixing the latent pre-existing defect task
  001 flagged (an unquoted path containing `' #'` truncates the entry at the `#` — YAML starts a
  comment mid-scalar — and Compose then parses the truncated `src`-only remainder as an anonymous
  named volume). This hardens all four sources, not just the new one, since they share one emission
  loop. Verified via a hand-rolled bash-3.2 script (`/bin/bash`, not the Homebrew bash 5.3 on `PATH`)
  parsed back through `python3 -c 'import yaml; yaml.safe_load(...)'`, confirming an embedded `'` and
  a literal ` # not-a-comment` both survive round-trip intact.
- Picked up, beyond the task doc's four bulleted Requirements but within the same
  "Declared mounts and mount-source precedence" spec section the Requirements' dedup/precedence
  bullet names: the spec's "Emitted, with a warning" rule for a surviving destination strictly under
  `${HOME}/.config` when the copy-on-write config overlay is active (mirror mode without
  `--no-isolate-config`) — the bind is applied but shadowed at container init, so `generate_volume_override()`
  now warns (naming `--no-isolate-config`) rather than staying silent, reading `EFFECTIVE_MODE` /
  `NO_ISOLATE_CONFIG` in the same nounset-safe `${VAR:-default}` form the rest of the function already
  relies on for direct-call unit tests. Not reserved/skipped (still emitted) — only warned about, per
  spec.
- Deliberately **not** re-validated at this layer: the reserved-destination rejection list
  (`/run/ai-sandbox`, `/mnt/ai-sandbox`, `/var/lib/ai-sandbox-rw`, `/var/lib/ai-sandbox-overlay`,
  `/var/lib/ai-sandbox-firewall` prefixes, exact `${HOME}/.claude`/`${HOME}/.config`) is already
  enforced at validation time in `bin/profile-installer.js` (task 002); `AI_SANDBOX_MOUNTS` is
  already-validated JSON output by the time this layer consumes it, and the task doc's dispatch notes
  confirmed a second defense-in-depth check here is optional, not required.

New unit coverage in `test/unit/ai_sandbox_spec.sh` (two new `Describe` blocks, 15 new examples):
`generate_volume_override() profile mounts: (AI_SANDBOX_MOUNTS, phase-07/003)` (rw/ro/multi-entry
emission, the playground skip+warn, single-quote escaping of an embedded `'`, and non-truncation of
an embedded `' #'`) and `generate_volume_override() cross-source dedup and precedence (phase-07/003)`
(the required collision-fix reproduction — `volume-maps` beating a colliding `file://` marketplace
auto-mount, naming both sources in the warning — plus `mounts:` outranking dot-dir, dot-dir
outranking marketplace, silent-drop-on-identical, warn-on-differing, nested destinations not
colliding, normalized-destination dedup keying on a trailing-slash variant, and the `${HOME}/.config`
overlay warning's active/suppressed cases).

Validation:

- New unit coverage — **passed**, all 15 new examples green.
- The required pre-existing cross-source collision reproduction — **passed**: confirmed the
  unfixed shape empirically (see above) and added the regression test
  (`volume-maps beats a colliding file:// marketplace auto-mount...`) confirming the fix.
- `make test.unit` — **7 pre-existing, unrelated failures**, identical to the set task 002 already
  documented and cross-checked against `plan/followups.yaml`'s repeatedly-reconfirmed entry
  (`ai_sandbox_spec.sh` teardown/dropped-profile/fix-ssh dispatch regressions) — unrelated to
  `generate_volume_override()`/`src/index.sh`. 550 examples total (478 pre-existing in
  `ai_sandbox_spec.sh` + 15 new + 46 in `profile_installer_spec.sh` + 11 in
  `plugin_preflight_spec.sh`), 7 failures, all pre-existing and all outside this task's diff.
- `make lint` — **passed** (after adding two `# shellcheck disable=SC2016` comments to new test
  assertions matching a literal `${HOME}/...` string in a warning message, no functional change).
- `test/unit/plugin_preflight_spec.sh`'s own `generate_volume_override()` `Describe` block (line 66+)
  — **passed unmodified**, confirming the rewrite is a drop-in behavioral superset for the pre-existing
  cases (empty override, dot-dir mounts, volume-maps `$HOME` expansion, `extra_hosts` handling).

Decisions made (not pre-specified by the task doc):

- Implemented the four-source dedup as "process sources in precedence order, first claim wins"
  rather than "collect everything, then resolve conflicts by precedence rank" — behaviorally
  identical per the spec (precedence, not emission order, decides the winner) but simpler: no
  post-hoc conflict-resolution pass is needed since a later, lower-precedence call can never displace
  an earlier claim.
- Dedup/claim-tracking arrays (`_VO_WIN_*`) are plain globals reset at the top of
  `generate_volume_override()`, not `local`, following the codebase's own precedent
  (`term_forward_args()`'s `TERM_FORWARD_ARGS`, `src/utils.sh`) for handing an array's contents
  between a helper function and its caller under bash 3.2's lack of nameref support.
- Picked up the `${HOME}/.config` overlay-shadow warning (see above) as in-scope for this task rather
  than flagging it for a later task, since no other phase-07 task doc claims it and it lives in the
  exact function/spec-section this task already rewrites.

Affected files:

- `src/index.sh`
- `src/volume-override.sh`
- `test/unit/ai_sandbox_spec.sh`
