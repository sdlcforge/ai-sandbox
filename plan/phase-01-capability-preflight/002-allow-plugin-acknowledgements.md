# Allow Plugin Acknowledgements

## Purpose and scope

Add the `--allow-plugin <id>` config option and the persisted per-item acknowledgement store that replaces the blanket `--force` as the recommended way to accept an unknown plugin, MCP server or hooks block. Keep `--force` working as a deprecated alias for the environment bypass. This task does not wire acknowledgements into the preflight decision; task 003 does that.

## Requirements

1. In `src/options.sh`, parse `--allow-plugin <id>` as a repeatable config option. Put it in the same post-command config-option scan that handles `--allow-egress` and `--add-host`, and follow their error-message style.
   - Collect values into a `CLI_ALLOW_PLUGIN` array, declared and documented alongside `CLI_ALLOW_EGRESS` and `CLI_ADD_HOST` in the header comment.
   - A missing value, or an id failing the syntax in [preflight design](../notes/preflight-design.md), exits `AI_SANDBOX_EXIT_USAGE` with an `Error: --allow-plugin ...` message.
   - The option is accepted for `start`, `enter`, `up`, `create` and `fix-ssh`. For other verbs, follow how the parser already treats config options that do not apply to a verb, and keep that behaviour consistent.
2. `CLI_ALLOW_PLUGIN` must not flow into `AI_SANDBOX_CONFIG_JSON`, any container label, `running_config_matches()` or `restore_saved_config()`. Confirm this by reading the `AI_SANDBOX_CONFIG_JSON` construction in `src/index.sh`.
3. In `src/plugin-safety.sh`, add the store functions:
   - `plugin_ack_store_path`, which echoes `${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/allowed-plugins`,
   - `list_acknowledged_plugins`, which prints ids one per line, skipping `#` comments and blanks, and succeeds with no output when the file is missing,
   - `record_plugin_acknowledgements <id>...`, which creates the directory if needed, appends only ids not already present, and prints `Recorded acknowledgement for '<id>' in <file>.` to stderr for each new id.
4. `--force` handling, in both places where `options.sh` handles it today: keep exporting `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, and also export `AI_SANDBOX_FORCE_USED=1`. The existing `parse_options` `--force` tests in `test/unit/ai_sandbox_spec.sh` must pass unchanged. The deprecation warning itself is printed by task 003, when the preflight skips.
5. `src/help.sh`: add `--allow-plugin <id>` to the relevant option list. Change the `--force` line to say it is deprecated for the plugin preflight and to point to `--allow-plugin`. Keep the `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` line, reworded as "Skip the plugin safety preflight entirely." `test/unit/help_parity_spec.sh` must still pass. If it enumerates flags, extend it to cover `--allow-plugin`.
6. Tests:
   - In `test/unit/ai_sandbox_spec.sh`, next to the existing `--add-host` and `--allow-egress` parse examples: a single `--allow-plugin`, a repeated `--allow-plugin`, `mcp:` and `hooks:user` ids, a bad id (exit 2), a missing value (exit 2), and `--force` setting `AI_SANDBOX_FORCE_USED`.
   - In `test/unit/plugin_safety_spec.sh`: store path with and without `XDG_CONFIG_HOME`, list on a missing file, comment and blank skipping, record deduplication, and directory creation.

## Validation

- `make build`, `make lint` and `make test.unit` pass, each run as its own invocation per `CLAUDE.md`.
- `grep -n 'CLI_ALLOW_PLUGIN' src/index.sh` returns no hit inside the `AI_SANDBOX_CONFIG_JSON` `jq` construction.
- `./bin/ai-sandbox.sh --help`, or the relevant verb's help, shows `--allow-plugin` and the deprecated `--force` wording.

## Assumptions

- Task 001 has landed, so `src/plugin-safety.sh` exists and is sourced.
- Keeping `--force` as a deprecated alias, rather than removing it, is the planned approach. It keeps Flow and any scripts that pass `--force` working.

## References

- [Preflight design](../notes/preflight-design.md): the acknowledgement store and `--force` sections.
- `src/options.sh`: the `--allow-egress` and `--add-host` cases, and the two `--force` cases.
- `test/unit/ai_sandbox_spec.sh`: the existing `parse_options` examples.

## Checkpoint hints

- After the option parsing and its tests.
- After the store functions and their tests.
- After the help text and parity test.
