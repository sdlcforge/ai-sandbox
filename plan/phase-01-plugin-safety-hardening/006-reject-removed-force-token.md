# Reject The Removed Force Flag In Option Space

## Purpose and scope

Resolves followup lsji. The removed `--force` flag is currently accepted and silently ignored when it follows a non-forwarding verb (`ai-sandbox mybox start --force`) or the created name (`ai-sandbox instances create x --force`). Per the user-approved decision, reject the exact token with a usage error, but only in ai-sandbox's own option space. Standard implementation task.

Scope: `src/options.sh` (the Phase 3 `case` in `parse_options()`) and `test/unit/ai_sandbox_spec.sh`.

## Requirements

1. Add a `--force)` arm to the Phase 3 `case "${rarg}"` in `parse_options()`, next to the existing removed-flag arms (`--no-chromium`, `--no-docker|-D`, `--docker`). It prints `Error: --force has been removed. Use --allow-plugin <id> to acknowledge a flagged item, or AI_SANDBOX_SKIP_PLUGIN_CHECK=1 to bypass the whole plugin check.` to stderr, then exits `"${AI_SANDBOX_EXIT_USAGE}"`.
2. Only the exact token `--force` is matched. `--force-recreate` and other tokens are unaffected. Other unknown flags keep today's opaque-token behaviour.
3. The passthrough boundary check at the top of the loop is unchanged. Tokens after the boundary never reach the `case`. Tokens are after the boundary when:
   - a forwarding or unrecognised verb such as `logs` or `user-exec` resolved the command;
   - a promoted forwarding verb resolved it;
   - they follow a literal `--`.
4. Update the two existing examples that pin the old opaque-token behaviour to expect exit `AI_SANDBOX_EXIT_USAGE` and the removal message:
   - the parameterised `does not treat --force as a flag after the non-forwarding verb $1 ...` example;
   - `no longer consumes a bare --force after the created name ...`.

   Update their titles and the nearby explanatory comment ("--force was removed outright (no alias, no warning)...") to match. These are intended behaviour changes. Call them out in the report.
5. Add examples pinning that passthrough stays opaque. Each is parsed without error, with the token in `ARGS`:
   - `parse_options mybox logs -f`
   - `parse_options mybox logs --force`
   - `parse_options mybox user-exec cmd --force`
   - `parse_options mybox start -- --force`

   Follow the file's `stub_name_as_instance` pattern.
6. Pre-command `--force`, before the name or noun, already fails as an unknown pre-command option. Leave that path and its examples unchanged.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh --example '*--force*'` passes, and so do the passthrough examples. Use `--example`, not `-e`.
- `shellspec test/unit/help_parity_spec.sh` still passes.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/options.sh` and `test/unit/ai_sandbox_spec.sh`.

## Assumptions

- `docker compose up` and the other verbs that receive `ARGS` have no `--force` option that a user would legitimately pass through the non-passthrough path.
- This task can run in parallel with tasks 001 to 005.

## References

- `plan/notes/planner-decisions.md`: the lsji decision (user-approved).
- `README.md`, "Passthrough boundary and the end-of-options marker".
- `plan/plan-summary-plugin-safety-preflight.md`: the original `--force` removal.
