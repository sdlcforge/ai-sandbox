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
