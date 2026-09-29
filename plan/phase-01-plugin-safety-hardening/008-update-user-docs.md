# Update README And CLAUDE.md For Preflight Hardening

## Purpose and scope

Brings the user-facing docs in line with the behaviour tasks 001 to 007 shipped. `docs/architecture.md` is handled separately by the doc-updates phase. Documentation task.

Scope: `README.md` (the "Flags" table, "Concurrency invariant", and "Exit codes" where relevant), `CLAUDE.md` ("Conventions"), and `src/help.sh`'s `--allow-plugin` text if it needs to change.

## Requirements

1. **README "Concurrency invariant."** Reflect the following:
   - **Live-writer scope.** A live writer now includes a denied plugin's worker running from its marketplace checkout or data directory.
   - **Scan-incomplete warning.** An unparseable settings file produces this warning.
   - **Project settings resolution.** Describe it as implemented by task 002.
   - **Acknowledgements are bound.** One matches only while the plugin's `name@marketplace` and capabilities are unchanged, and the warning returns after an upgrade adds capabilities. Older bare entries in the store still work. An id that is not currently loaded is not recorded.
   - **XDG.** A relative `XDG_CONFIG_HOME` is ignored for the store location.
   - **Allowlist provenance.** Official entries also need a well-formed `installPath`, while `flow@sdlcforge` is allowlisted by key.
2. **README "Flags" table.** In the `--allow-plugin` row, mention that it is not recorded (with a notice) on verbs or modes where the check does not run. Do not add a `--force` row. Removed flags are not listed today, so check the table's convention first.
3. **`src/help.sh`.** Only if its `--allow-plugin` line contradicts the new behaviour, align it with README. `test/unit/help_parity_spec.sh` must still pass.
4. **CLAUDE.md "Conventions."** In the plugin-safety bullet, note the new capability marker `other`, used for unrecognised manifest keys, and the bound acknowledgement format. Also check the "Host AI-process matching" bullet still reads correctly with the widened denied-plugin roots. The generic matcher is unchanged; only the denied-plugin narrowing widened.
5. Describe behaviour from the code as merged. Read `src/plugin-safety.sh`, `src/index.sh`, and `src/options.sh`, and do not copy the plan notes blindly.

## Validation

- `grep -n "allowed-plugins" README.md` shows the updated acknowledgement description.
- `grep -n -- "--force" README.md CLAUDE.md` shows no mention of `--force` as a usable flag. `--force-recreate` mentions are fine.
- `shellspec test/unit/help_parity_spec.sh` passes.
- `make lint` passes (if `src/help.sh` changed, also `make build`).
- `git diff --stat -- . ':!plan'` touches only `README.md`, `CLAUDE.md`, and optionally `src/help.sh`.

## Assumptions

- Tasks 001 to 007 have all merged.

## References

- `plan/overview.md`: the list of behaviour changes.
- `README.md`: "Concurrency invariant" and "Flags".
- `CLAUDE.md`: "Conventions".

## Status

- Outcome: succeeded (2026-09-29).
- Validation: `grep allowed-plugins README.md` shows the bound-acknowledgement text; no `--force` mention in README.md or CLAUDE.md; `shellspec test/unit/help_parity_spec.sh` and `make lint` pass; diff outside `plan/` touches only `README.md` and `CLAUDE.md`.
- Files: `README.md` (Flags row, Concurrency invariant), `CLAUDE.md` (Conventions).
- Decision: `src/help.sh` left unchanged; its `--allow-plugin` line does not contradict the new behaviour.
