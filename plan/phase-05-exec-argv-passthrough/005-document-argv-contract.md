# Document The Argv Passthrough Contract And Breaking Change

## Purpose and scope

Write the finalized grammar down as a stable contract an automation caller (notably `flow-claude`)
can depend on, and announce the breaking change clearly. Scoped to the argv-contract and
breaking-change text only — `plan/phase-10-doc-updates/001-update-architecture-docs.md` owns the
broader architecture-doc pass; this task's `docs/architecture.md` edits are limited to the command-
flow "Phase 1"/"Phase 3" description of `parse_options()`, not a wider rewrite. Coordinate with
whoever dispatches phase 10 so the two do not contradict each other.

## Requirements

- Update `README.md`'s CLI reference to state the forwarding-verb set, the passthrough boundary,
  and the `--` terminator, per task 002's finalized grammar.
- Update `docs/architecture.md`'s command-flow description (Phase 1 / Phase 3 of `parse_options()`)
  to match the new grammar.
- **Announce the breaking change clearly and explicitly**, per
  [cli-grammar-breaking-change-decision.md](../notes/cli-grammar-breaking-change-decision.md): this
  is a hard break with **no deprecation period, no warning path, and no compatibility flag** — do
  not add a transitional shim or soften the announcement into a deprecation notice. Specifically
  call out the concrete before/after example:
  `ai-sandbox <name> user-exec <cmd> --profile x` now applies `--profile` to `<cmd>`, not to
  `ai-sandbox` itself.
- If the repo keeps a CHANGELOG or release-notes file, add an entry there too.

## Validation

- Every claim in the updated prose matches task 002's actually-shipped grammar (cross-check against
  task 002's and task 003's reports/tests, not against this document's own assumptions).
- `make lint` / doc-link checks (if any exist in this repo) pass.
- No contradiction with phase 10's architecture-doc update — confirm the boundary between this
  task's scope and phase 10's before finalizing.

## References

- [Phase summary](../phases/exec-argv-passthrough.md)
- [CLI grammar breaking-change decision](../notes/cli-grammar-breaking-change-decision.md)
- Task 002's finalized grammar report (`002-restructure-argv-grammar-boundary.md`)
