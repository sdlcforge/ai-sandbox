# Help Parity Short Flags

## Purpose and scope

This task extends `test/unit/help_parity_spec.sh` so that the single-dash flags accepted by `src/options.sh` are machine-checked against `print_help` output, just as the long flags already are. The change is test-only; use the standard `implement-task` flow.

Resolves followup: **`8rIb`**.

## Requirements

1. Add a sibling `It` example next to `'documents every long flag accepted by src/options.sh'` in `test/unit/help_parity_spec.sh`, for example `'documents every short flag accepted by src/options.sh'`. It must:
   - Reuse the same case-arm extraction pipeline (`grep -E '^[[:space:]]+-[^)]*\)[[:space:]]*$' "$PWD/src/options.sh" | sed ... | tr '|' '\n'`), filtering for single-dash tokens (`^-[a-zA-Z]$`) instead of `^--[a-z]`.
   - Exclude `-D`, the removed `--no-docker|-D` migration arm, the same way the long-flag example excludes `--no-docker` and friends. The expected checked set is `-h`, `-q`, `-v`, `-y`.
   - Match each flag against the help text as a **standalone token**, not a substring. `-y` is a substring of `--yes` and `-v` of `--verbose`, so a plain `*"${flag}"*` glob would pass even if the short form were missing. Use a boundary-aware check, for example `grep -Eq -- "(^|[^-[:alnum:]])${flag}([^[:alnum:]-]|$)"` against `print_help` output, or an equivalent.
   - Output the missing flags, and assert that the output equals `''`, mirroring the long-flag example.
2. Update the parity comment above the examples so it covers short flags too.
3. Do not change `src/help.sh` or `src/options.sh`. All four short flags are already documented, so the new example should pass as is.

## Validation

- `make build` (the spec `Include`s `bin/ai-sandbox.sh`).
- `shellspec test/unit/help_parity_spec.sh` passes. So does the targeted form `shellspec test/unit/help_parity_spec.sh --example '*short flag*'`. Never use `-e`.
- Negative check, done by hand and not committed: temporarily make the example's help input lack one short flag. For instance, pipe `print_help` through `sed 's/-y, //'`, or add a fake `-z` to the extracted list. Confirm that the example then fails and names the flag. Revert, and record the result in the task report.
- `make lint` passes (shellcheck covers `test/`).
- Excluding the task document, the diff touches only `test/unit/help_parity_spec.sh`.

## References

- [code grounding notes](../notes/code-grounding.md), "help_parity_spec" section.
- `src/help.sh`, `print_help()`, where the short flags are documented.

## Status

**Implementation succeeded** — 2026-09-30

**Validation summary:**
- `make build`: passed
- `shellspec test/unit/help_parity_spec.sh`: 4 examples, 0 failures
- `shellspec test/unit/help_parity_spec.sh --example '*short flag*'`: 1 example, 0 failures
- `make lint`: passed (shellcheck clean)
- Negative check: confirmed that removing `-y` from help output causes the test to correctly identify it as missing; removing `-v` also correctly detected as missing
- Diff scope: only `test/unit/help_parity_spec.sh` modified (plus task document status)

**Files modified:**
- `test/unit/help_parity_spec.sh`
- `plan/phase-01-cli-sanity-leftovers/003-help-parity-short-flags.md` (status)

**Notes:**
- Added new `It 'documents every short flag accepted by src/options.sh'` example that mirrors the existing long-flag test
- Used boundary-aware `grep -Eq` regex to match flags as standalone tokens, avoiding false positives like `-y` matching as a substring in `--yes`
- Excludes `-D` (removed flag) via case statement, as required
- Expected checked set verified: `-h`, `-q`, `-v`, `-y` (extracted from options.sh Phase 1/3 case arms)
- All four short flags are correctly documented in help.sh output
- Parity comment updated to cover both long and short flags
