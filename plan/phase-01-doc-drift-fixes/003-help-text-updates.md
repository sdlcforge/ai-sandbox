# Help Text Updates

## Purpose and scope

Fix the `src/help.sh` side of followups `n7tg` (research group 4) and `cfdc` (research group 7). `src/help.sh`'s in-CLI `--help` text is missing the `AI_SANDBOX_CLAUDE_TOKEN_FILE` environment variable and the `up` per-instance command word. Pure documentation/help-text edit — no behavior change, and `src/help.sh` contains no executable logic beyond printing this text.

Both README-side counterparts of these two followups are already documented (`README.md`'s "Claude Code credentials in sandbox mode" section covers `AI_SANDBOX_CLAUDE_TOKEN_FILE`; `docs/architecture.md`'s Command flow section already lists `up` in its `PER_INSTANCE_COMMANDS` enumeration) — this task does not touch either of those files. See `plan/phase-01-doc-drift-fixes/002-readme-link-chain-network.md` and `plan/phase-01-doc-drift-fixes/004-architecture-doc-updates.md` for the tasks that own those files in this same phase.

## Requirements

1. Read `src/help.sh` in full (it's short — one `print_help()` function with a heredoc).
2. Verify the current `PER_INSTANCE_COMMANDS` list in `src/options.sh` (`grep -n "PER_INSTANCE_COMMANDS=" src/options.sh`) to confirm the exact, current word list before editing — do not rely on this task document's own restatement of it. As of this planning pass it is `start enter attach fix-ssh build user-exec root-exec detail stop delete clean up`.
3. In the "Per-instance commands" section of the help heredoc, add a line documenting the `up` command. Read `docs/architecture.md`'s Command flow step 10 for how `up` fits alongside the other per-instance commands (it is a per-name docker-compose-style bring-up word, distinct from `start`). Keep the phrasing short and consistent with the existing sibling entries (`enter`, `start`, `stop`, etc. — each is one line, verb-first description).
4. In the "Environment" section of the help heredoc (currently only lists `AI_SANDBOX_SKIP_PLUGIN_CHECK`), add a line documenting `AI_SANDBOX_CLAUDE_TOKEN_FILE`. Read `README.md`'s "Claude Code credentials in sandbox mode" section (specifically the "How to supply a credential" bullet) and `src/claude-credentials.sh`'s header comment for the current, authoritative description; keep the help-text version to one short line, matching the terseness of the existing `AI_SANDBOX_SKIP_PLUGIN_CHECK` line, not the README's full prose.
5. Do not add, remove, or reorder any other line in the help text.
6. After editing, run `make build` (rolls `src/` into `bin/ai-sandbox.sh` via `@liquid-labs/bash-rollup`) and then `./bin/ai-sandbox.sh help` to visually confirm the new lines render correctly and the heredoc is still well-formed (no broken quoting, no truncated lines). `bin/ai-sandbox.sh` is gitignored/untracked, so this build-and-check step will not appear in `git status` or `git diff` — it's a manual correctness check only, not something to commit.
7. Run shellcheck against `src/help.sh` (e.g. `shellcheck src/help.sh` or `make lint`) to confirm it still passes.

## Validation

- `git diff --stat` shows exactly one file changed: `src/help.sh`.
- `grep -n "^  up" src/help.sh` (or equivalent, matching however the line is actually formatted) shows the new `up` entry in the Per-instance commands block.
- `grep -n "AI_SANDBOX_CLAUDE_TOKEN_FILE" src/help.sh` shows the new Environment entry.
- `./bin/ai-sandbox.sh help` (after `make build`) prints both new lines without error, and the heredoc's existing content is otherwise byte-identical apart from the two additions.
- `shellcheck src/help.sh` (or `make lint`) passes with no new warnings.
- No other file in the repository changed.

## Assumptions

- `PER_INSTANCE_COMMANDS` in `src/options.sh` already includes `up` (confirmed during this planning pass) — this task only updates the help text to match, it does not touch `src/options.sh` or any dispatch logic.

## References

- [`docs/architecture.md`'s Command flow, step 10](../../docs/architecture.md#command-flow) — current `PER_INSTANCE_COMMANDS` enumeration and how `up` fits.
- [README.md's "Claude Code credentials in sandbox mode"](../../README.md#claude-code-credentials-in-sandbox-mode) — authoritative `AI_SANDBOX_CLAUDE_TOKEN_FILE` description to summarize from.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Groups 4 and 7.

## Status

**Implementation succeeded.** Date: 2026-09-23.

Updated `src/help.sh` to document the `up` per-instance command and the `AI_SANDBOX_CLAUDE_TOKEN_FILE` environment variable in the in-CLI help heredoc. Both additions are short, single-line entries consistent with existing sibling documentation. All validation checks pass:

- `git diff --stat` shows exactly one file changed: `src/help.sh`
- New `up` line present in Per-instance commands section
- New `AI_SANDBOX_CLAUDE_TOKEN_FILE` line present in Environment section
- `./bin/ai-sandbox.sh help` renders both lines correctly without error
- `make lint` passes with no new warnings
- No other files changed

Assumptions applied: `PER_INSTANCE_COMMANDS` already includes `up` (verified in `src/options.sh` line 307).
