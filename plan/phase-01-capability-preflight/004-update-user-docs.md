# Update User Docs

## Purpose and scope

Update the user-facing and contributor-facing docs that describe the plugin preflight and remove every mention of the deleted `--force` flag, so they match the capability-based preflight built in tasks 001 to 003. `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` are handled by the phase 02 doc-updates task, not here.

## Requirements

1. `README.md`:
   - **Global options table** (the `--force` row, line 75): delete the row. `--force` is removed entirely, with no deprecation note. Add an `--allow-plugin <id>` row to the config-option table where the other `start`/`enter`/`create` options are listed, saying it auto-saves the acknowledgement.
   - **"Where flags go" and grammar paragraphs** (line 71 and lines 136 to 142): remove `--force` from the list of pre-command options, and from every example (`mybox delete --force`, `mybox --force stop`, `ai-sandbox instances --force ls`, `ai-sandbox --force instances ls`, `ai-sandbox instances create foo --force`). Use `-y` or `-q` in those examples so they stay accurate and match the implemented parser.
   - **Plugin-conflict troubleshooting paragraph** (around line 476, "Use `--force` ..."): replace `--force` with `--allow-plugin <id>` for acknowledging an unknown item, and keep `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` as the whole-check bypass.
   - **Exit codes** (around line 107): exit 3 for a plugin conflict now means "a denylisted plugin with a live host writer".
   - **Concurrency invariant section** (around lines 465 to 480): rewrite it to describe the actual behaviour.
     - Mirror mode shares `~/.claude` (including `plugins/data`), `~/.<plugin>`, and `~/.config` under `--no-isolate-config`.
     - Plugins are classified as safe, allowed, denied or unknown from their manifests.
     - Unknown items warn, and the warning is acknowledged per id with `--allow-plugin`. Give the store file path.
     - Only denylisted plugins (V1: exactly `claude-mem@thedotmack`, matched on plugin and marketplace) with a live host writer are refused.
     - `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypasses the whole check.
     - Claude Code's own session and history files, and other `~/.claude`-style shared text files, are always shared in mirror mode. State this explicitly as an **accepted, documented risk**: the worst case is lost writes, and plain text cannot be corrupted into an unusable state. Contrast it with databases and SQLite-like state (denylisted or unknown stateful plugins), which are the corruption risk the preflight addresses.

     Draw the facts from [mirror mode shared state](../notes/mirror-mode-shared-state.md) and [preflight design](../notes/preflight-design.md).
   - **`kill-local-ai` row** (around line 58): still accurate. Adjust the wording only if it claims the matched processes always block sandboxes.
2. `CLAUDE.md`:
   - Update the `make test.integration` paragraph. `detail --test-check` now fails only on a denylisted plugin with a live writer.
   - Update the `AI_SANDBOX_EXIT_*` bullet's "plugin conflict" wording to match.
   - Add a conventions bullet: the capability classifier and the allowlist and denylist live in `src/plugin-safety.sh`, every list entry needs a rationale comment, and the lists are overrides, not substitutes for manifest inspection.
   - Keep the existing host AI-process matching bullet. It still governs `plugin-conflicts.sh`.
3. Do not edit `docs/architecture.md` or `docs/ai-sandbox-profiles-spec.md` in this task.

## Validation

- `grep -nE -e '--force($|[^-r])' README.md CLAUDE.md` returns no hits (`--force-recreate` is unrelated and may remain). `CLAUDE.md` currently has no `--force` mention; confirm that.
- `grep -n -- '--allow-plugin' README.md` finds the option row and the concurrency section.
- `grep -n 'refuses to start the container when it detects host-side' README.md` returns no hits.
- `git diff --stat -- README.md CLAUDE.md` shows only these two files changed (excluding `plan/`).

## Assumptions

- Tasks 001 to 003 have landed. Where the implemented messages or flag placement differ from the design note, document what was actually implemented, and mention the difference in the report.

## References

- [Preflight design](../notes/preflight-design.md).
- [Mirror mode shared state](../notes/mirror-mode-shared-state.md).
- `src/help.sh`: the implemented help text, for consistent wording.

## Status

- Outcome: succeeded (2026-09-28).
- Validation: no `--force` hits in `README.md`/`CLAUDE.md`; `--allow-plugin` present in the option row and concurrency section; old "refuses to start the container" sentence gone; diff limited to `README.md` and `CLAUDE.md` (plus this doc).
- Files: `README.md`, `CLAUDE.md`.
- Note: `--allow-plugin` row lists `fix-ssh` as well, matching the design note; documented `-q` replacements in the former `--force` examples.
