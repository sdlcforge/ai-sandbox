# Allow Plugin Acknowledgements

## Purpose and scope

Add the `--allow-plugin <id>` config option and the persisted per-item acknowledgement store as the way to accept an unknown plugin, MCP server or hooks block. Also remove the blanket `--force` flag entirely (the project is unreleased, so there is no deprecation alias and no deprecation warning). `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` stays as the single whole-preflight bypass. This task does not wire acknowledgements into the preflight decision; task 003 does that.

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
4. Remove `--force` completely, in every place it appears. Do not keep an alias, a warning or an `AI_SANDBOX_FORCE_USED` marker. A bare `--force` must become an unknown-option error like any other unknown option. Locate the places with `grep -rnE -e '--force($|[^-r])' src test README.md CLAUDE.md docs` (`--force-recreate` is unrelated and stays). In this task:
   - `src/options.sh`: delete the `--force)` case in the Phase 1 prescan (near line 362) and the one in the Phase 3 post-command scan (near line 668). Update the header comments (near lines 43 to 63, including the `instances --force ls` and `ai-sandbox --force instances ls` examples, which should use `-y`), the "Also exports AI_SANDBOX_SKIP_PLUGIN_CHECK when --force is passed" comment (near line 128), and the pre-command error text near line 463 so the option list no longer names `--force`. `AI_SANDBOX_SKIP_PLUGIN_CHECK` itself is not touched.
   - `src/help.sh`: delete the `--force` line (line 75) and change the `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` line (line 86) to "Skip the plugin safety preflight entirely."
   - `test/unit/ai_sandbox_spec.sh`: see requirement 6.
   - README.md and docs/architecture.md are handled by task 004 and the phase 02 task respectively.
5. `src/help.sh`: add `--allow-plugin <id>` to the relevant option list (in addition to the `--force` removal above). `test/unit/help_parity_spec.sh` must still pass. If it enumerates flags, extend it to cover `--allow-plugin`.
6. Tests:
   - In `test/unit/ai_sandbox_spec.sh`, next to the existing `--add-host` and `--allow-egress` parse examples: a single `--allow-plugin`, a repeated `--allow-plugin`, `mcp:` and `hooks:user` ids, a bad id (exit 2), and a missing value (exit 2).
   - In `test/unit/ai_sandbox_spec.sh`, remove or rewrite every example that uses `--force` (line numbers are as of planning; search for `--force`):
     - delete the examples that assert `--force` sets `AI_SANDBOX_SKIP_PLUGIN_CHECK`: the per-verb loop 'accepts --force after the non-forwarding verb $1' (near 4337), 'still honors --force before the name' (near 4400), 'still accepts a prescan flag written before the noun word' (near 4587) and 'after the created name' (near 4594),
     - in the passthrough examples that use `--force` only as an inner-command token (near 4215, 4312 and 4557), replace the literal `--force` with a neutral token such as `--dry-run`, and drop the `AI_SANDBOX_SKIP_PLUGIN_CHECK` assertions tied to it,
     - remove `--force` from 'still honors -q between the name and the verb' (near 4436), keeping the `-q -y` assertions,
     - the interleaved-noun-grammar narrowing example (near 4606, `instances --force ls`) becomes `instances -y ls`, so it still asserts the 'not a recognized command' failure,
     - update the 'four relocated flags' Describe title and comments to three flags (`-y`, `-q`, `-v`) as needed,
     - add new examples that a bare `--force` is an unknown option (nonzero status, `AI_SANDBOX_EXIT_USAGE`, `AI_SANDBOX_SKIP_PLUGIN_CHECK` left unset) in each position: before the name, before the noun word, after a non-forwarding verb, and after the created name. Confirm the exact stderr text against what the parser already prints for an unknown flag.
   - Confirm `grep -nE -e '--force($|[^-r])' test/unit` finds nothing except intentional "unknown option" examples.
   - In `test/unit/plugin_safety_spec.sh`: store path with and without `XDG_CONFIG_HOME`, list on a missing file, comment and blank skipping, record deduplication, and directory creation.

## Validation

- `make build`, `make lint` and `make test.unit` pass, each run as its own invocation per `CLAUDE.md`.
- `grep -n 'CLI_ALLOW_PLUGIN' src/index.sh` returns no hit inside the `AI_SANDBOX_CONFIG_JSON` `jq` construction.
- `./bin/ai-sandbox.sh --help` shows `--allow-plugin` and the reworded `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` line, and shows no `--force`.
- `./bin/ai-sandbox.sh --force start; echo $?` fails with the unknown-option usage error (exit 2).
- `grep -nE -e '--force($|[^-r])' src test` shows no hit other than intentional "unknown option" test examples.

## Assumptions

- Task 001 has landed, so `src/plugin-safety.sh` exists and is sourced.
- Removing `--force` outright is the decided approach (the project is unreleased, so no alias). Any script that passes `--force` must switch to `--allow-plugin <id>` or `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`. If the implementer finds a caller of `--force` inside this repo that this list missed, fix it in place and mention it in the report.

## References

- [Preflight design](../notes/preflight-design.md): the acknowledgement store and `--force` removal sections.
- `src/options.sh`: the `--allow-egress` and `--add-host` cases, and the two `--force` cases being deleted.
- `test/unit/ai_sandbox_spec.sh`: the existing `parse_options` examples.

## Checkpoint hints

- After the option parsing and its tests.
- After the `--force` removal and its test updates.
- After the store functions and their tests.
- After the help text and parity test.

## Status

- Outcome: succeeded (2026-09-28).
- `--allow-plugin <id>` parsed in the Phase 3 config scan of `src/options.sh` into `CLI_ALLOW_PLUGIN` (does not set `CONFIG_FLAGS_PROVIDED`; `src/index.sh` never references it, so it stays out of `AI_SANDBOX_CONFIG_JSON`, labels, `running_config_matches()` and `restore_saved_config()`). Config options are accepted after any verb by the existing parser, so no per-verb gating was added.
- `src/plugin-safety.sh`: added `is_valid_plugin_ack_id`, `plugin_ack_store_path`, `list_acknowledged_plugins`, `record_plugin_acknowledgements` (invalid ids are skipped with a warning rather than written to the store).
- `--force` removed from `src/options.sh` (both cases, comments, pre-command error text), `src/help.sh` and `test/unit/ai_sandbox_spec.sh`; `--allow-plugin` added to help; SKIP env help line reworded. README.md and docs/architecture.md still mention `--force` (tasks 004 / phase 02).
- Note: a bare `--force` before the name or noun word is a usage error (exit 2). After a verb or created name the parser already passes any unrecognized flag through as an opaque `ARGS` token (same as `--bogus`), so it is not an error there; tests assert it is not consumed and leaves `AI_SANDBOX_SKIP_PLUGIN_CHECK` unset.
- Validation: `make build`, `make lint`, `make test.unit` pass; help/`--force`/grep checks as in the report.
- Files: `src/options.sh`, `src/help.sh`, `src/plugin-safety.sh`, `test/unit/ai_sandbox_spec.sh`, `test/unit/plugin_safety_spec.sh`.
