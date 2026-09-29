# Close Plugin Scan Fail-Open Gaps

## Purpose and scope

Resolves the fail-open half of followup eOJk in `src/plugin-safety.sh`:

- A settings file that fails to parse silently shrinks the plugin scan, so the denylist is not applied to plugins it enables.
- Project and local settings are read only from `$PWD`.

Standard implementation task. No special skill applies.

Scope: `src/plugin-safety.sh` (`classify_loaded_ai_extensions()`, `check_plugin_safety()`, and whatever helper resolves the project directory), `test/unit/plugin_safety_spec.sh`, and `test/unit/plugin_preflight_spec.sh`.

## Requirements

1. **Scan-incomplete warning, warning-only.**
   - When any of the three settings files (user `~/.claude/settings.json`, project `.claude/settings.json`, local `.claude/settings.local.json`) exists but cannot be parsed or read as a JSON object, the preflight output must say the plugin scan was incomplete. It must also say that plugins enabled there, including denylisted ones, were not checked.
   - The warning prints even when nothing else is flagged. It never causes a refusal, and it never changes the exit status.
   - **Preferred shape:** `check_plugin_safety()` captures the classifier's stderr, re-emits it, and adds the scan-incomplete line when a settings-scope parse warning is present. That leaves `classify_loaded_ai_extensions()`'s own stderr unchanged. `plugin_safety_spec.sh` pins it with an exact `should equal` in the "warns once about a malformed settings file" example.
   - **Alternative:** a design that changes the classifier's warning text is allowed only if that example is updated in this task and the change is called out in the report.
   - A malformed `plugin.json`, `installed_plugins.json`, `known_marketplaces.json`, `~/.claude.json`, or `.mcp.json` keeps today's behaviour.
2. **Project directory resolution.**
   - Before changing code, establish how Claude Code resolves three things when launched from a subdirectory of a git repository:
     - the project `.claude/settings.json` and `.claude/settings.local.json`
     - the project `.mcp.json`
     - the `~/.claude.json` `projects[<path>]` key
   - Use current Claude Code documentation or its published source. Do **not** launch a billed `claude` session.
   - The container launches Claude in `START_DIR="${PWD}"` (`src/index.sh`), so the scan must mirror what Claude loads from `$PWD`:
     - **If Claude Code uses the git or project root, or walks upward:** resolve the same way, and fall back to `$PWD` outside a git repository. Use `git -C "$PWD" rev-parse --show-toplevel` with stderr suppressed, or a walk equivalent to Claude's.
     - **If it uses the launch cwd only:** keep `$PWD`, and add a comment citing the finding.
   - Record the finding and its source in the task report.
3. **Unit examples.**
   - A malformed user settings file produces the scan-incomplete line in `check_plugin_safety` output, and the function returns 0.
   - With no other flagged items, the scan-incomplete line still prints.
   - If root resolution is implemented: a denylisted plugin enabled in `<repo>/.claude/settings.json` is found when `$PWD` is `<repo>/sub`, with a real temporary git repo in the spec's temp `HOME`.
4. Existing examples keep passing, except any example deliberately updated under requirement 1's alternative.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/plugin_safety_spec.sh --example '*malformed*'` and `shellspec test/unit/plugin_preflight_spec.sh` pass.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh` and the two plugin spec files.
- The task report states the Claude Code resolution finding and its source.

## Metadata

architectural_impact: true

## Assumptions

- Task 001 has landed. Its changes to `plugin_worker_matches()` are in the file.
- The scan-incomplete notice must stay warning-only (hard constraint). A malformed settings file most likely also stops Claude Code from loading plugins from it, so refusing would be a false positive.

## References

- `plan/notes/planner-decisions.md`: the eOJk fail-open decisions.
- `docs/architecture.md`, "Concurrency invariant" (*Sources*): the current scan-source description.
- `src/index.sh`: `START_DIR` export and the preflight call site.

## Status

- Outcome: succeeded (2026-09-29).
- Validation: `make build`, `make lint`, `make test.unit` (1067 examples, 0 failures), the `*malformed*` example and `plugin_preflight_spec.sh` all pass. Diff outside `plan/` touches only `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh` and `test/unit/plugin_preflight_spec.sh`.
- Scan-incomplete warning: `check_plugin_safety()` captures and re-emits the classifier's stderr and adds one warning-only line when a settings-scope parse warning is present. The classifier's own warning text is unchanged.
- Claude Code resolution finding (source: https://code.claude.com/docs/en/settings, "Where Claude Code keeps the local file in a git repository"; https://code.claude.com/docs/en/permissions, "Project allow rules and workspace trust"): from a subdirectory, `.claude/settings.json` is read from the launch directory only; `.claude/settings.local.json` is read from the git root (v2.1.211+), plus a legacy file left in the launch directory; trust is keyed on the git root. The docs do not specify `.mcp.json` or `projects[<path>]` resolution, so the scan reads both `$PWD` and the git root for those.
- Deviation: the requirement's example uses the root `settings.json`; because Claude does not read that from a subdirectory, the new example uses the root `settings.local.json`, and a second example pins that root `settings.json` is not scanned.
- Files: `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh`.
