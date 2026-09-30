# Fix Shellspec Example Doc

## Purpose and scope

This task fixes the documented "run one example" `shellspec` command. Today it uses `-e`, which shellspec parses as `--env`, so the command runs the entire file. The fix is a doc-only edit to `CLAUDE.md`. Use the standard `implement-task` flow; no special skill is needed.

Resolves followup: **`10Xb`**.

## Requirements

1. In `CLAUDE.md`, "Build, lint, test" code block, replace the line that reads `shellspec test/unit/ai_sandbox_spec.sh -e 'pattern' # one example` with the `--example` form, using the substring glob. Keep the trailing `# one example` comment aligned with its neighbors:

   ```bash
   shellspec test/unit/ai_sandbox_spec.sh --example '*pattern*' # one example
   ```

2. Sweep the rest of the project's tracked docs for any other `shellspec ... -e '<pattern>'` usage and fix it the same way:
   - `README.md`
   - `docs/`
   - `test/` comments
   - `make/` fragments

   During planning, `CLAUDE.md` was the only hit. Exclude `plan/` history files and `worktrees/`.
3. Make no other changes.

## Validation

- `grep -rn -E "shellspec[^|]* -e '" CLAUDE.md README.md docs test make` returns nothing.
- `grep -n -- "--example '\*pattern\*'" CLAUDE.md` finds the corrected line.
- `shellspec test/unit/help_parity_spec.sh --example '*Global commands*'` runs only the matching example (the summary shows 1 example), confirming the documented form works. Run `make build` first if `bin/ai-sandbox.sh` is missing.
- Excluding the task document, the diff touches only the doc files that the sweep found.

## References

- [code grounding notes](../notes/code-grounding.md), "shellspec flags" section.
