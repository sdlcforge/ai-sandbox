# Update User Docs

## Purpose and scope

Update the user-facing and contributor-facing docs that describe the plugin preflight and `--force`, so they match the capability-based preflight built in tasks 001 to 003. `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` are handled by the phase 02 doc-updates task, not here.

## Requirements

1. `README.md`:
   - **Global options table** (the `--force` row, around line 75): mark `--force` as deprecated for the plugin preflight and point to `--allow-plugin`. Add an `--allow-plugin <id>` row to the config-option table where the other `start`/`enter`/`create` options are listed. Keep the "Where flags go" and grammar paragraphs accurate (around lines 71 and 136 to 142).
   - **Exit codes** (around line 107): exit 3 for a plugin conflict now means "a denylisted plugin with a live host writer".
   - **Concurrency invariant section** (around lines 465 to 480): rewrite it to describe the actual behaviour.
     - Mirror mode shares `~/.claude` (including `plugins/data`), `~/.<plugin>`, and `~/.config` under `--no-isolate-config`.
     - Plugins are classified as safe, allowed, denied or unknown from their manifests.
     - Unknown items warn, and the warning is acknowledged per id with `--allow-plugin`. Give the store file path.
     - Only denylisted plugins (`claude-mem`) with a live host writer are refused.
     - `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypasses the whole check.
     - Claude Code's own session and history files are always shared in mirror mode.

     Draw the facts from [mirror mode shared state](../notes/mirror-mode-shared-state.md) and [preflight design](../notes/preflight-design.md).
   - **`kill-local-ai` row** (around line 58): still accurate. Adjust the wording only if it claims the matched processes always block sandboxes.
2. `CLAUDE.md`:
   - Update the `make test.integration` paragraph. `detail --test-check` now fails only on a denylisted plugin with a live writer.
   - Update the `AI_SANDBOX_EXIT_*` bullet's "plugin conflict" wording to match.
   - Add a conventions bullet: the capability classifier and the allowlist and denylist live in `src/plugin-safety.sh`, every list entry needs a rationale comment, and the lists are overrides, not substitutes for manifest inspection.
   - Keep the existing host AI-process matching bullet. It still governs `plugin-conflicts.sh`.
3. Do not edit `docs/architecture.md` or `docs/ai-sandbox-profiles-spec.md` in this task.

## Validation

- `grep -n -- '--force' README.md CLAUDE.md`: every remaining mention is either the deprecated-alias wording or unrelated (`--force-recreate`, `delete --force` grammar examples).
- `grep -n -- '--allow-plugin' README.md` finds the option row and the concurrency section.
- `grep -n 'refuses to start the container when it detects host-side' README.md` returns no hits.
- `git diff --stat -- README.md CLAUDE.md` shows only these two files changed (excluding `plan/`).

## Assumptions

- Tasks 001 to 003 have landed. Where the implemented messages or flag placement differ from the design note, document what was actually implemented, and mention the difference in the report.

## References

- [Preflight design](../notes/preflight-design.md).
- [Mirror mode shared state](../notes/mirror-mode-shared-state.md).
- `src/help.sh`: the implemented help text, for consistent wording.
