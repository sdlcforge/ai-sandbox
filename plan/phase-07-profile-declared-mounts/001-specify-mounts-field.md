# Specify The Profile Mounts Field

## Purpose and scope

Design a `mounts:` (or similarly-named) profile field, composed the same way `network.allow` and
the existing object-list fields (`skills`/`hooks`/`agents`) already are, so a profile can declare
its own required bind mounts declaratively. Record the design in
`docs/ai-sandbox-profiles-spec.md` (annotated example, field reference, composition merge-rules
table, `profile-installer.js` output-formats section). **No code in this task** — tasks 002-004
implement what this task specifies.

This is a hard gate on the whole phase: every downstream task consumes this task's contract.
Review this task's report before dispatching tasks 002/003.

Context: `src/volume-override.sh:111-159` already emits a bind for every `file://` marketplace
profile entry, via a related mechanism (`AI_SANDBOX_MARKETPLACES`, `src/index.sh:377`) — so a
profile-reachable mount mechanism already exists in one narrow form. It is insufficient because the
auto-mount is `:ro` (breaking `11-flow-tools-provision`'s in-checkout `flow-mcp` build), it forces
`metadata.local: true`, and it covers exactly one path shape (marketplace manifests). **This phase
upgrades an existing mechanism; it does not invent the first one.** Read `src/volume-override.sh`
in full before designing.

## Requirements

Decide and justify each of the following, recording the decision in
`docs/ai-sandbox-profiles-spec.md`:

- **Entry shape.** `src`/`dst` (defaulting to `src`) plus a read-write vs. read-only
  representation, following the `skills`/`hooks`/`agents` object-list precedent (`{src, dst}` pairs,
  validated at `bin/profile-installer.js:248-265`).
- **`src` expansion policy.** `volume-maps` parsing uses `eval` (`src/volume-override.sh:90`) —
  deliberately safe there because that file is machine-local and user-owned. A profile is a
  *shareable* artifact, so inheriting `eval` would be a code-execution hazard. Decide between no
  expansion at all, or a bounded `~`/`${HOME}` substitution only.
- **Missing-`src` behavior.** Hard nonzero exit (the `skills`/`hooks`/`agents` precedent,
  `bin/profile-installer.js:399-401`) vs. an opt-in `optional: true` skip.
- **`local: true` participation.** Whether `mounts:` participates in `validateAndDetectLocal()`'s
  "references paths outside its own directory ⇒ `local: true`" rule
  (`bin/profile-installer.js:392-419`). A host mount `src` is almost always absolute and outside
  both the profile's own directory and `$XDG_CONFIG_HOME/ai-sandbox`, so inheriting the rule
  unchanged would flag essentially every mount-declaring profile as `local`. Decide and justify.
- **Composition-hash participation.** Whether mounts join the composition-hash input
  (`bin/profile-installer.js:451-455`). Mounts are runtime binds with no image-content effect, and
  `is_build_stale` already tracks profile-YAML mtimes independently — the expected answer is "no,"
  but it must be stated and justified, not assumed.
- **Transport encoding.** Which of the three installer output blocks carries mounts. The JSON blob
  (`renderJsonBlob`, `bin/profile-installer.js:505-516`) is the natural channel, mirroring
  `marketplaces`; the `'|'`-joined `AI_SANDBOX_MOUNTS` env convention then follows
  `src/index.sh:376-378`. Pin the per-entry encoding explicitly — `':'` is already the bind-spec
  separator, so a `'|'`-joined string of entries needs an unambiguous internal encoding.
- **Precedence and dedup across all four mount sources**: dot-dir plugin mounts, `volume-maps`,
  `file://` marketplace auto-mounts, and the new declared `mounts:`, keyed on destination path.
  **Note a pre-existing latent defect discovered during this design pass**:
  `generate_volume_override()` performs no dedup across its existing three sources today — a
  `volume-maps` line naming the same container path as a `file://` auto-mount (or a `~/.<plugin>`
  dot-dir mount) already emits two colliding `volumes:` entries, which Docker rejects at container
  create. Adding a fourth source makes a collision far more likely. This phase must fix dedup
  across **all four** sources, not just guard the new one — own this fix here (design) and in task
  003 (implementation). Emission order must not be the tiebreaker: state the actual precedence rule,
  with the `${HOME}/playground` skip rule (`src/volume-override.sh:96-107` and `143-155`) and its
  read-only-downgrade hazard specifically in mind.
- **Label name**: settle on `ai.sandbox.mounts` (or an alternative) and confirm mounts stay **out**
  of the `ai.sandbox.config` container-identity record (task 004 consumes this decision).

## Validation

- `docs/ai-sandbox-profiles-spec.md` is updated with a complete, internally-consistent field
  reference, annotated example, and composition-rules table entry — sufficient for tasks 002-006 to
  implement against without further design decisions.
- Every decision above is explicitly stated and justified in the spec doc (not left implicit).
- No code changes in this task.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- [Source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md)
- `src/volume-override.sh`, `bin/profile-installer.js`, `src/index.sh` (read in full before
  designing)

## Metadata

architectural_impact: true

## Status

**succeeded** — 2026-09-05.

The `mounts:` design is recorded in `docs/ai-sandbox-profiles-spec.md`, the only file changed. No
code was modified.

Spec changes: annotated-example `mounts:` block; a `#### mounts (list of objects)` field reference
(entry shape, read-write default, `src`/`dst` resolution, character restrictions, missing-`src`
rule); a `mounts` row in both composition tables; a `### mounts does not participate in local
detection` subsection; a composition-hash exclusion paragraph under "Image tagging by profile"; a
new `## Declared mounts and mount-source precedence` section (four-source precedence, dedup,
reserved/skipped destinations, emitted compose output, `AI_SANDBOX_MOUNTS` transport,
`ai.sandbox.mounts` label, and a decision index table); and `mounts` coverage in the
`profile-installer.js` responsibilities, JSON-blob example, and exit-code table.

Validation:

- Spec doc updated with a complete field reference, annotated example, and composition-table entries
  — **passed**. All 19 in-document anchors resolve, all 5 YAML and 1 JSON fenced blocks parse
  (`js-yaml` / `JSON.parse`), and all Markdown tables are column-consistent.
- Every decision explicitly stated and justified — **passed**. Each of the eight decisions the
  Requirements list names has a stated outcome and a written justification, indexed in the spec's
  `### Decision index` table.
- No code changes — **passed**. `git diff --stat` shows `docs/ai-sandbox-profiles-spec.md` only.

Four empirical checks were run against live Docker 29.6.1 / Compose v5.3.0 to ground the design;
they are reported in the task report, and one of them corrects an assumption this task doc and task
003 carry: a same-destination collision does **not** fail at container create through the Compose
path — Compose silently dedupes same-target `volumes:` entries, last-wins — so the pre-existing
cross-source defect is a silent mount drop (and, in the `volume-maps` + `file://` marketplace case, a
silent read-write→read-only downgrade), not a hard error.

Affected files:

- `docs/ai-sandbox-profiles-spec.md`
