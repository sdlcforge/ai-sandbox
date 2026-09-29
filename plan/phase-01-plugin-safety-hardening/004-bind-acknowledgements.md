# Bind Acknowledgements And Harden The Ack Store

## Purpose and scope

Covers four items in `src/plugin-safety.sh`:

- **rmXZ(3).** Implements user decision (b): acknowledgements recorded through `--allow-plugin` are bound to the plugin's `name@marketplace` key and its capabilities, so the warning returns after a capability or marketplace change. Legacy store lines keep matching.
- **rmXZ(3), independent parts.** A relative `XDG_CONFIG_HOME` is ignored, and the no-lock rationale is documented.
- **jVMS.** Success is reported only after the store write actually succeeds.
- **rmXZ(5), early-return half.** A notice is printed when the preflight returns early before recording acknowledgements.

All of it is warning-suppression-only. An acknowledgement never lifts a denial or a refusal. Standard implementation task, broader than the others.

Scope:
- `src/plugin-safety.sh`: `classify_loaded_ai_extensions()`, `plugin_ack_store_path()`, `list_acknowledged_plugins()`, `record_plugin_acknowledgements()`, and `check_plugin_safety()`.
- `test/unit/plugin_safety_spec.sh` and `test/unit/plugin_preflight_spec.sh`.
- Not in scope: the `--allow-plugin` CLI grammar, `is_valid_plugin_ack_id()`, and `src/options.sh`.

## Requirements

1. **Opt-in key column.**
   - `classify_loaded_ai_extensions` gains an opt-in sixth output column, `<key>`. The switch can be an argument or a variable; the task chooses.
   - For a plugin, `<key>` is the full `name@marketplace`, or the bare key when it has no marketplace. For a standalone `mcp:`/`hooks:` item, it is the id.
   - Default output stays five columns, byte-for-byte, so every existing exact-output example passes.
   - `check_plugin_safety()` requests the six-column form. Every reader must tolerate a row without the sixth column, which is how the five-column fixture rows stubbed in `plugin_preflight_spec.sh` and `ai_sandbox_spec.sh` look. A missing key means key = id.
2. **Store formats.**
   - A *legacy* line is a single id token.
   - A *bound* line is `<id> <key> <caps>`: three whitespace-separated fields, where `<caps>` is the classifier capability field.
   - `#` comments and blank lines are ignored. Lines with any other field count are ignored.
   - Document both formats in the section comment above the store functions.
3. **Matching.** An `unknown` row is suppressed when either of these is true:
   - a legacy line equals its id;
   - a bound line equals its id, key, and caps exactly.

   Denied rows are never suppressed, as today.
4. **Recording.**
   - For each `--allow-plugin` id, `check_plugin_safety()` records a bound line built from the current row for that id.
   - A bound line identical to an existing one is not appended again.
   - An id with no current row records nothing. It prints `Warning: plugin-safety: '<id>' is not currently loaded; acknowledgement not recorded` to stderr and continues.
   - The success line text `Recorded acknowledgement for '<id>' in <file>.` is unchanged.
   - The existing direct `record_plugin_acknowledgements` examples in `plugin_safety_spec.sh` call it with bare ids and no rows. Keep a path that satisfies them, or update them deliberately and call that out in the report.
5. **jVMS, write failure.**
   - Guard `mkdir -p` and the append. Print the success line only after both succeed.
   - On failure, print one warning naming the store path, and do not print success. The preflight still continues and returns 0.
   - This must hold under `check_plugin_safety || exit ...`, where `set -e` is inactive, so the code checks each command's status explicitly.
6. **XDG.** `plugin_ack_store_path()` uses `XDG_CONFIG_HOME` only when it is an absolute path. A relative or empty value falls back to `$HOME/.config`, per the XDG base-directory spec.
7. **No lock.** Add a comment explaining why no lock is needed:
   - each record is one short line appended with `>>`, which is O_APPEND and well under PIPE_BUF, so lines cannot interleave;
   - a duplicate line is harmless.
8. **rmXZ(5), early returns.** In `check_plugin_safety()`, when `CLI_ALLOW_PLUGIN` is non-empty and the function returns early, print one `notice()` line saying the acknowledgement was not recorded and why. Early return means either `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` or the staged-`$HOME` skip. The exit status is unchanged. (Task 005 covers the verb/mode case in `src/index.sh`.)
9. **Unit examples.**
   - Bound suppression works for identical key and caps.
   - The warning returns when caps change. For example, a store line bound with `hooks` against a row now reporting `hooks,bin`.
   - The warning returns when the marketplace changes.
   - A legacy bare line still suppresses.
   - A duplicate bound line is not re-appended.
   - A not-currently-loaded id is not recorded, and the warning appears.
   - Unwritable store directory: the warning appears, the success line does not, and the return status is 0.
   - A relative `XDG_CONFIG_HOME` is ignored.
   - The notice appears on both early returns when `CLI_ALLOW_PLUGIN` is set, and is silent under `QUIET_REQUESTED=1`.

## Validation

- `make build` succeeds, and `make lint` passes.
- These pass:
  - `shellspec test/unit/plugin_safety_spec.sh --example '*acknowledg*'`
  - `shellspec test/unit/plugin_preflight_spec.sh`
  - `shellspec test/unit/ai_sandbox_spec.sh --example '*plugin*'`
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh` and the plugin spec files.
- The report lists any existing example that was deliberately updated, with the reason.

## Metadata

architectural_impact: true

## Assumptions

- Tasks 001 to 003 have landed. Task 003 may have added the `other` capability marker. Caps strings contain no whitespace.
- The user chose option (b) in `plan/notes/ack-scoping-decision.md`.

## References

- `plan/notes/planner-decisions.md`: see "Decisions from user answers → rmXZ(3)" and "rmXZ(5): split by location".
- `plan/notes/ack-scoping-decision.md`: the answered question.
- `docs/architecture.md`, "Concurrency invariant" (*Acknowledgements*): current documented semantics.
- `CLAUDE.md`, "Conventions": `notice()` vs `qecho` vs plain `printf`.

## Checkpoint hints

- After the opt-in key column, with existing specs still green.
- After the store format, matching, and recording changes.
- After the jVMS, XDG, and early-return notice changes and their examples.

## Status

- Outcome: succeeded (2026-09-29).
- Validation: `make build`, `make lint`, `make test.unit` (1115 examples), the three targeted shellspec runs all pass.
- Changed: `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh`.
- Decisions: the key column is switched by a `--with-key` argument. Row builders always emit six columns and the classifier drops the sixth unless asked. `record_plugin_acknowledgements` keeps its bare-id behavior (legacy lines, existing examples unchanged); `check_plugin_safety` uses the new `record_bound_plugin_acknowledgements`. A legacy line for an id does not prevent a bound line being recorded, and it keeps suppressing by id. The store append adds a leading newline when the file's last line has none.
