# Readme Link Chain Network

## Purpose and scope

Fix followups `TfdZ`/`ZVSP` (research group 2, README link-chain gaps) and `t1on` (research group 3, missing `--add-host` coverage in the Network access section). This task owns `README.md` and the root-level `next-steps.md` file. Pure documentation work — no code or behavior changes.

This task also re-verifies (without necessarily editing) that four other followup groups' `README.md`-side content is genuinely already present, per this planning pass's own findings (see `plan/overview.md`'s "Pre-task verification finding"). Do not skip this re-verification — the planning-time finding could be stale by the time you run, or could have missed something.

## Requirements

### 1. Resolve the `next-steps.md` duplication (group 2, `TfdZ`)

Read both `next-steps.md` (repo root) and `docs/next-steps.md` in full. As of this planning pass, the root-level file is a single-topic draft ("Next Steps: MCP Service Manager") whose entire content is subsumed by `docs/next-steps.md`'s own "MCP Service Manager" section — `docs/next-steps.md` is the actively-maintained, comprehensive "deferred features and known gaps" doc, already linked from `README.md`'s "Further reading" section and cross-referenced from `docs/architecture.md`.

- Confirm this is still true: diff the two files' MCP Service Manager content for any substantive detail present in the root file but missing from `docs/next-steps.md`'s section (e.g., the `.claude/plans/adaptive-tickling-pascal.md` plan-file reference, the JSON config-file list, the example MCP config). If `docs/next-steps.md` is missing anything substantive that the root file has, merge that detail into `docs/next-steps.md`'s "MCP Service Manager" section before removing the root file.
- Confirm no other project prose document (outside `plan/*.md` historical summaries, which are exempt from the link-chain rule) links to the root-level `next-steps.md` by path (i.e., a link that isn't `docs/next-steps.md`). Use `grep -rn "next-steps.md" --include="*.md" .` (excluding `worktrees/`, `node_modules/`, and `plan/`) and inspect each hit.
- Once confirmed, remove the root-level `next-steps.md` (`git rm next-steps.md`). Do not merely stop linking it — a stale, unlinked duplicate left on disk is worse than removing it, since the link-chain rule treats every prose doc in scope as needing to be reachable, and a removed file has no reachability obligation at all.

### 2. Link `profiles/README.md` and `CLAUDE.md` from README's link chain (group 2, `ZVSP`)

- `CLAUDE.md` is this project's de facto agent-instructions doc (there is no `AGENTS.md`). Per the [README Document Standards](flow-mcp:d)' link-chain rule, "by convention, `AGENTS.md` (when present) is linked directly from the README" — apply that same convention to `CLAUDE.md` here. Add a direct link to `CLAUDE.md` from README's "Further reading" section (or another appropriate existing section — your judgment, but "Further reading" is the natural fit alongside the other doc links already there).
- `profiles/README.md` is not currently reachable from `README.md`'s link chain. `README.md`'s existing "Profiles" section (`## Profiles`) already links to `docs/ai-sandbox-profiles-spec.md`; add a link to `profiles/README.md` as well — either from the "Profiles" section directly, or from "Further reading", whichever reads more naturally given the existing prose. A short parenthetical like "(see also the [bundled profiles list](profiles/README.md))" is one reasonable shape; use your judgment on exact phrasing.

### 3. Add `--add-host` coverage to the Network access section (group 3, `t1on`)

Read the `## Network access` section of `README.md` in full (currently documents `web-search`, `host-access`, `lan-access`, and `--allow-egress`, plus a "Security caveat" subsection). Read `docs/architecture.md`'s "Caller-pinned host reachability: `--add-host`" section and `docs/ai-sandbox-profiles-spec.md`'s "`--add-host`: pinning a stable host IPv4" section for the current, authoritative behavior.

Add a bullet to the Network access section documenting `--add-host <name>:<ip>`, matching the existing `--allow-egress` bullet's style and level of detail (one bullet, a sentence or two, no more). Cover, concisely:
- What it does: pins a caller-chosen hostname to a literal IPv4 address in the container's `/etc/hosts` (name *resolution* only).
- That it does **not** by itself grant egress — reaching the pinned IP still requires `--allow-egress <ip>:<port>` (unless the pinned name is used together with `host-access`, which is the one case where resolution and egress are both already covered).
- That `host.docker.internal` is a reserved name and cannot be pinned via `--add-host` (it's already statically mapped).

Keep the addition scoped to this one bullet (plus, if it reads more naturally, a one-line mention in the code example block above the bullets, alongside the existing `--allow-egress` example). Do not duplicate the full validation-contract table from the architecture doc or the profiles spec into README — link to `docs/architecture.md#caller-pinned-host-reachability---add-host` for the full mechanism, matching how the existing `--allow-egress` bullet links to config persistence.

### 4. Re-verify already-documented groups (no edit expected)

For each of the following, re-read the named `README.md` section(s) and confirm the content described is still present and accurate. If you find a genuine gap, fix it as part of this task (it's the same file, already in scope); if it's already correct, make no edit for that item and note this in your final report.

- Group 4 (`n7tg`): "Claude Code credentials in sandbox mode" section documents `AI_SANDBOX_CLAUDE_TOKEN_FILE`.
- Group 5 (`Inni`): the "Security caveat" subsection under "Claude Code credentials in sandbox mode" documents `ANTHROPIC_API_KEY` precedence.
- Group 10 (`V8Za`): "Passthrough boundary and the end-of-options marker" documents that the four prescan flags (`--force`/`--yes`/`-y`/`--quiet`/`-q`/`--help`/`-h`) are not accepted inside the two-word `instances`/`profiles` grammar.
- Group 11 (`nOYH`): "Claude Code credentials in sandbox mode" documents the leftover zero-length `0600` credentials-file behavior at `${HOME}/.claude/.credentials.json`.

## Validation

- `git status` shows `README.md` modified, `next-steps.md` deleted, and no other files changed.
- `grep -n "CLAUDE.md" README.md` and `grep -n "profiles/README.md" README.md` both return at least one match.
- `grep -n "add-host" README.md` returns at least one match inside the `## Network access` section (verify with `sed -n '/^## Network access/,/^## /p' README.md | grep -n "add-host"`).
- `ls next-steps.md` fails (file removed); `ls docs/next-steps.md` still succeeds.
- `grep -rn "next-steps.md" --include="*.md" . 2>/dev/null | grep -v "docs/next-steps.md" | grep -v "^./plan/\|^./worktrees/\|^./node_modules/"` returns no results (no dangling reference to the removed root file outside historical plan summaries).
- Re-read the four "re-verify" items above one more time after your edits and confirm each is still true in the final file.

## Checkpoint hints

- After resolving the `next-steps.md` duplication and removing the root file.
- After adding the `CLAUDE.md`/`profiles/README.md` links.
- After adding the `--add-host` Network access bullet.

## References

- [README Document Standards](flow-mcp:d) — the link-chain rule this task satisfies.
- [`docs/architecture.md`'s "Caller-pinned host reachability: `--add-host`"](../../docs/architecture.md#caller-pinned-host-reachability---add-host) — authoritative `--add-host` mechanism.
- [`docs/ai-sandbox-profiles-spec.md`'s "`--add-host`: pinning a stable host IPv4"](../../docs/ai-sandbox-profiles-spec.md#--add-host-pinning-a-stable-host-ipv4) — the downstream-consumer contract.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Groups 2, 3, 4, 5, 10, 11.

## Status

- **Outcome:** succeeded
- **Date:** 2026-09-23
- **Validation summary:** all checks passed.
  - `git status` shows exactly `README.md` modified and `next-steps.md` deleted; no other files changed.
  - `grep -n "CLAUDE.md" README.md` and `grep -n "profiles/README.md" README.md` each return at least one match.
  - `grep -n "add-host" README.md` inside `## Network access` (verified via the `sed`-scoped grep) returns matches (the bullet, its architecture-doc link, and the new code-example line).
  - `ls next-steps.md` fails (removed); `ls docs/next-steps.md` succeeds.
  - No dangling reference to the removed root `next-steps.md` outside `plan/*.md` historical summaries. Note: the literal validation command `grep -rn "next-steps.md" --include="*.md" . | grep -v "docs/next-steps.md" | grep -v "^./plan/\|^./worktrees/\|^./node_modules/"` returns non-empty on this environment because the local `grep`/`ugrep` does not prefix matched paths with `./` (so the `^./plan/` filter doesn't match `plan/...` paths) — a shell/tool quirk, not a real dangling reference. Re-run with an anchor tolerant of both prefixes (`grep -vE "^(\./)?plan/|^(\./)?worktrees/|^(\./)?node_modules/"`) to see this: the only remaining hits are `plan/*.md` (exempt) and three same-directory relative links inside `docs/architecture.md` (`next-steps.md` written without a `docs/` prefix because the link already lives in `docs/`), which correctly resolve to `docs/next-steps.md` and were untouched by this task.
  - Re-verified all four "re-verify" items (groups `n7tg`, `Inni`, `V8Za`, `nOYH`) after edits: all still present and accurate in the final file. No edit was needed for any of them.
- **Links to affected source files:** [`README.md`](../../README.md).
- **Decisions/notes:**
  - Confirmed `docs/next-steps.md`'s "MCP Service Manager" section already contains every substantive detail from the root-level `next-steps.md` (the `.claude/plans/adaptive-tickling-pascal.md` plan-file reference, the JSON config-file list, and the example MCP config), so no merge was needed before removing the root file.
  - Placed the `profiles/README.md` link as a parenthetical in the existing `## Profiles` section's schema-reference sentence, and the `CLAUDE.md` link as a new bullet in `## Further reading`, per the task's own suggested placements.
  - Added a one-line `--add-host` usage example to the `## Network access` code block alongside the existing `--allow-egress` example, in addition to the required bullet.
