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
