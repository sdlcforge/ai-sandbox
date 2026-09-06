# Update Architecture Docs

## Purpose and scope

Update `ai-sandbox`'s architecture and specification documents so they describe the system as it
stands after phases 5–9 of this plan land. Every phase in this plan changes something the canonical
docs currently describe in detail, and three of them describe it *incorrectly* once the phase
lands — a stale architecture doc here is worse than a thin one, because `docs/architecture.md` is
the document `CLAUDE.md` points every new agent at first.

This task runs **last**, after phases 5–9 have all been implemented and merged. It follows the
[`update-architecture-docs`](flow-mcp:d) task-procedure at
`plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

Scope is the architecture and spec documents only. Each implementation phase already owns its own
`README.md` and per-phase documentation edits; this task reconciles the system-level picture and
catches whatever those per-phase edits left inconsistent with each other.

## Requirements

### Implementation work that surfaced the architectural implications

The per-phase task documents are authored by this plan's phase-decomposition step, which has not
run at the time this document was written, so they are named here by phase directory rather than by
individual path. **Every task document under each of the following directories is in scope for this
review**, along with its phase summary:

| Phase | Task-document directory | Phase summary | Architectural implication |
|---|---|---|---|
| 5 | `plan/phase-05-exec-argv-passthrough/` | [`plan/phases/exec-argv-passthrough.md`](../phases/exec-argv-passthrough.md) | Public CLI grammar change (breaking, no deprecation shim): a real argv boundary after forwarding verbs, `--` as a universal terminator, the Phase 1 prescan bounded. |
| 6 | `plan/phase-06-exec-transport-fidelity/` | [`plan/phases/exec-transport-fidelity.md`](../phases/exec-transport-fidelity.md) | New in-image component: a signal-forwarding shim plus its tmpfs pid path; changed host-side exec transport (trap / wait / status propagation) and `TERM` passthrough on four verbs. |
| 7 | `plan/phase-07-profile-declared-mounts/` | [`plan/phases/profile-declared-mounts.md`](../phases/profile-declared-mounts.md) | Spec-defined behavior: a new `mounts:` profile field with its own composition rule, a new `ai.sandbox.*` container-identity label, and a new path through `generate_volume_override()`. |
| 8 | `plan/phase-08-mirror-mode-credentials/` | [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) | Cross-cutting auth layer: a mirror-mode credential transport, a new per-instance host-side artifact with its own lifecycle, and a changed clean-slate/mirror compose selection. |
| 9 | `plan/phase-09-config-overlay-ownership/` | [`plan/phases/config-overlay-ownership.md`](../phases/config-overlay-ownership.md) | Changed documented mechanics of the `~/.config` copy-on-write overlay, plus two behaviors newly documented as known limitations. |

Read each phase's task documents and its actual merged diff, not only the phase summary — the
summaries were written before implementation and may differ from what shipped.

### Files to review and update

- **`docs/architecture.md`** — the primary target. At minimum these sections need review:
  - `## Command flow` (line ~45) — phases 1 and 10 of the parse/dispatch sequence, which phase 5
    rewrites.
  - `### ~/.config is copy-on-write by default` (line ~579) — phase 9 changes the stated mechanics.
    The existing text's account of ownership is superseded; the corrected mechanism is recorded in
    [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md).
  - `### ~/playground is copy-on-write when --static-playground is set` (line ~648) — must state
    that the same ownership defect remains **unfixed** there, citing `ai-sandbox` followup `XZgW`.
  - `### Config persistence and restore` (line ~758) — phase 8 changes the
    `AI_SANDBOX_CREDENTIALS_JSON_B64` story that `AI_SANDBOX_CONFIG_B64` is modelled on.
  - `### Plugin mount generation` (line ~117) — phase 7 adds a new mount source.
  - `### Profile system` (line ~981) — phase 7 extends the schema.
  - Whatever section phase 6's signal shim and its rootfs/tmpfs support belong in, alongside the
    other `cont-init.d` / rootfs mechanisms.
- **`docs/ai-sandbox-profiles-spec.md`** — the canonical profile schema, composition-rules table,
  and `profile-installer.js` interface contract. Phase 7 is expected to have updated this already;
  verify it is complete and internally consistent rather than assuming.
- **`README.md`** — not the primary target (each phase owns its own README edits), but check the
  CLI reference, the "Declaring additional mounts" section, and the config-isolation section for
  contradictions with the reconciled architecture doc.

Where a phase shipped something different from what its phase summary anticipated, the **shipped
behavior** is authoritative; note the divergence rather than silently documenting the plan.

### Role

- `role_doc: plugins/flow/roles/architect-backend.md`

The implications are predominantly public-interface and component-level — a CLI grammar contract, a
profile schema field, a new in-image component, and a credential transport — rather than
data-model, frontend, or cloud-topology changes, so the default backend architect applies.

## Validation

- `docs/architecture.md` names no behavior that phases 5–9 removed or changed. Specifically:
  - Grep for the pre-phase-5 argv/flag-scanning description and confirm it no longer claims flags
    are recognized after a forwarding verb.
  - The `~/.config` overlay section's stated ownership mechanism matches
    `docker/rootfs/etc/cont-init.d/02-overlay-config` as merged, including `metacopy=on`, the
    `chown -Rh` pass, and the retry-without-`metacopy` fallback.
  - The `~/playground` section explicitly states the unfixed ownership defect and cites followup
    `XZgW`.
- `docs/ai-sandbox-profiles-spec.md` documents the `mounts:` field in the schema, the field
  reference, the composition-rules table, and every installer output format that carries it.
- Every section listed above under "Files to review and update" has been read and either updated or
  explicitly confirmed still-accurate; record which in the task report.
- Cross-reference check: `grep -rn --include='*.md' 'metacopy\|static-playground\|user-exec' docs/
  README.md` surfaces no statement contradicting the merged implementation.
- Markdown conforms to [`markdown/markdown-design-standards.md`](flow-mcp:d/J2) and
  [`markdown/markdown-style-standards.md`](flow-mcp:d/ZM) — sentence-case section titles, no
  frontmatter added, language tags on code blocks, repo-relative internal links.
- `make lint` passes (the docs change alone should not affect it, but the phase may have touched
  `src/` alongside).

## References

- [`plan/overview.md`](../overview.md) — the plan's goals, constraints, and phase sequence.
- [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md)
  — the corrected overlay-ownership mechanism and its measurements. The architecture doc's
  explanation should agree with this note, not with the two superseded ones.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — Claude Code's credential precedence and refresh-write behavior, which the phase-8 architecture
  text depends on.
- [`plan/notes/credential-source-decision.md`](../notes/credential-source-decision.md) — why the
  container authenticates as a separate `flow-claude` account rather than as the host session. This
  rationale belongs in the architecture doc, not only in the plan.
- `plugins/flow/task-procedures/update-architecture-docs/SKILL.md` — the procedure this task
  follows.

## Status

**succeeded** — 2026-09-05.

This is the final, holistic reconciliation pass across phases 5–9, run after each phase's own
incremental doc-update task (5/005, 6/006 — folded into implementation tasks 003/004/006 rather
than a dedicated doc task, 7/006 + 7/007, 8/005, 9/004) had already landed. Read, in full, before
touching anything: `plan/overview.md`; all five phase summaries under `plan/phases/`; every task
document under `plan/phase-05-exec-argv-passthrough/` through `plan/phase-09-config-overlay-ownership/`
(all `## Status` sections, not just `## Requirements`); and the three referenced notes
(`overlay-ownership-fix-verification.md`, `claude-code-credential-resolution.md`,
`credential-source-decision.md`).

**Finding: the incremental per-phase doc work was already excellent and essentially complete.**
Each phase's own doc-update task (or, for phase 6, its implementation tasks 003/004/006 directly)
had already updated `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and `README.md`
accurately against its own phase's shipped code — verified independently in this pass by reading
the current source directly (not trusting the prior tasks' own claims):

- `src/options.sh`'s `parse_options()` boundary (`FORWARDING_VERBS`, `is_argv_passthrough_command()`,
  the Phase 1 bounded prescan) matches `docs/architecture.md`'s "Command flow" item 1 exactly.
- `docker/rootfs/etc/cont-init.d/02-overlay-config` (the `metacopy=on` mount, the `findmnt`
  verification, the `chown -Rh` pass, the retry-without-`metacopy` fallback, the non-fatal `chown`
  exit handling) matches both `docs/architecture.md`'s and `README.md`'s config-isolation
  descriptions.
- `src/utils.sh`'s exec-signal transport (`forward_exec_signal()`'s exit codes 0/3/4/5/6, the
  `<pid> <start-time>` invocation-binding record, the uid check, `AI_SANDBOX_EXEC_SHIM_LABEL_VALUE`
  now `"2"`) matches `docs/architecture.md`'s "In-container exec signal shim" and "Host-side exec
  signal forwarding" sections, including the hardening phase 6 task 006 added.
- `bin/profile-installer.js`'s `mounts:` validation, `CONTAINER_DIR_SYMLINKS`/
  `resolveContainerAliases()`/`reservedMountDestination()` (the symlink-alias hardening from phase 7
  task 007), and the four-source precedence in `src/volume-override.sh` all match
  `docs/ai-sandbox-profiles-spec.md`'s "Declared mounts and mount-source precedence" section and
  `docs/architecture.md`'s "Plugin mount generation" section verbatim.
- `src/index.sh`'s eleven-field `ai.sandbox.config` JSON assembly (`jq -n ... '{version: 1,
  profiles: ..., claude_credentials: $claude_credentials}'`) and `src/utils.sh`'s
  `running_config_matches()` fifteen-label enumeration (5 base + 10 additional, ending in
  `ai.sandbox.claude-credentials`) match `docs/architecture.md`'s "Config persistence and restore"
  section exactly, including the phase 8 and phase 7 additions.
- `docs/ai-sandbox-profiles-spec.md` documents `mounts:` completely: the annotated schema example,
  the `#mounts-list-of-objects` field reference, both composition-rule tables, the transport
  encoding, the container-identity label, and every installer output format that carries it
  (shell block, JSON blob, exit codes).

**Every section named in this task's own "Files to review and update" table was read and confirmed
already accurate** — no edit was needed to any of them: `## Command flow`, `### ~/.config is
copy-on-write by default`, `### ~/playground is copy-on-write when --static-playground is set`
(states the unfixed defect and cites followup `XZgW`), `### Config persistence and restore`,
`### Plugin mount generation`, `### Profile system`, and the exec-signal-shim/rootfs sections
(`### In-container exec signal shim` / `### Host-side exec signal forwarding`). `README.md`'s CLI
reference, "Declaring additional mounts" section, and config-isolation section were also read and
confirmed consistent with the reconciled architecture doc — no contradiction found.

**One deliberate non-edit, recorded rather than silently skipped:** `docs/architecture.md`'s
"Profile system" section's "Composition model" paragraph lists example list-fields
(`packages`, `plugins`, `capabilities`, `skills`, `hooks`, `agents`, `network.allow`) without
naming `mounts`, even though `mounts` is also a composed list field (with destination-keyed dedup
rather than plain union). Left as-is: the paragraph is illustrative prose in an "architectural
decisions" summary that explicitly forward-references the profiles spec for the full field list,
not a claimed-exhaustive enumeration, and `mounts`'s composition semantics are already fully
covered in this same document's "Plugin mount generation" section (added by phase 7 task 007) and
in the profiles spec's "Merge rules by field type" table. Adding it here would be a cosmetic
completeness edit outside what any phase's shipped code actually made inaccurate.

**One in-scope fix made, required by this task's own Validation section.** Four fenced code
blocks — `README.md`'s `volume-maps` format example, and three plain-message examples in
`docs/ai-sandbox-profiles-spec.md` (the scalar-conflict error, the `local: true` warning, and the
`profiles create` success output) — had no language tag on their opening fence, violating this
task's own explicit Validation criterion ("language tags on code blocks", per
[`markdown/markdown-style-standards.md`](flow-mcp:d/ZM)). All four pre-date this plan (git-blamed to
2026-04-14, 2026-06-06 ×2, and 2026-07-08 respectively — none touched by phases 5–9), so they are
not phase-caused drift, but the task's Validation section names this check against "Markdown"
generally, not against only the sections phases 5–9 touched, so all four were tagged `text`
(matching this repo's existing convention of a specific GFM language per fence; no `text`-tagged
fence existed previously to match, so this is the minimal correct tag for plain output/config-file
examples). No other markdown-conformance issue was found: all headings are sentence-case, no
frontmatter exists in any of the three files, and a full internal-link/anchor audit (every
`](...)` link in all three files, resolved against every file's actual rendered heading anchors)
found zero dangling links or anchors.

**Flagged for the manager — not a docs defect, a plan/branch-sync gap.** `docs/architecture.md`'s
`~/playground` section and `README.md`'s "Playground isolation" section both cite `ai-sandbox`
followup `XZgW` (as this task's own Requirements and Validation sections require). That followup ID
is real — `git log --all` shows a `plan: add followup [XZgW]` commit — but it exists only on this
repo's `main` branch, not in this plan branch's (`plan/flow-claude-ai-sandbox`) own
`plan/followups.yaml`, which has no `XZgW` entry at all as of this task's base commit. The two
branches have diverged since a common ancestor several dozen commits back (`main` has its own
independent stream of `plan: add followup [...]` commits not present on this plan branch, and vice
versa). This task does not and should not touch `plan/followups.yaml` (master plan doc, off-limits
per this skill's own contract), so the citation is left as the task's Requirements mandate it — but
the manager should reconcile `main` and this plan branch's followup ledgers before relying on
`XZgW` being resolvable from this plan branch alone.

Validation summary:

- `docs/architecture.md` names no removed/changed pre-phase-5–9 behavior — confirmed via targeted
  greps (no surviving "flags are recognized after a forwarding verb" claim; `metacopy`/
  `static-playground`/`user-exec` mentions across `docs/` and `README.md` all reviewed, zero
  contradictions) — **passed**.
- The `~/.config` overlay section matches `docker/rootfs/etc/cont-init.d/02-overlay-config` as
  merged (`metacopy=on`, the `chown -Rh` pass, the retry-without-`metacopy` fallback), read
  line-by-line — **passed**.
- The `~/playground` section states the unfixed defect and cites followup `XZgW` — **passed** (see
  the branch-sync caveat above).
- `docs/ai-sandbox-profiles-spec.md` documents `mounts:` in the schema, field reference,
  composition-rules tables, and every installer output format — **passed**.
- Every section under "Files to review and update" was read and confirmed either updated (by a
  prior phase task) or already accurate — see above — **passed**.
- `grep -rn --include='*.md' 'metacopy|static-playground|user-exec' docs/ README.md` — 61 hits,
  all reviewed, no contradiction with merged implementation — **passed**.
- Markdown conformance: sentence-case headings (verified across all three files), no frontmatter,
  language tags on every code fence (4 fixed, see above), repo-relative internal links, zero
  dangling internal links/anchors (scripted audit) — **passed**.
- `make lint` — passed (no shell files touched; docs-only change, confirmed not to affect the
  shell-lint target, which is the only thing `make lint` wires up in this project).

Affected files:

- `README.md`
- `docs/ai-sandbox-profiles-spec.md`
- `plan/phase-10-doc-updates/001-update-architecture-docs.md`

No edit was needed in `docs/architecture.md` itself — every section this task's table named was
already correct from the incremental phase work; confirmed by direct source cross-check, not by
trusting the prior tasks' own reports.
