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

## Status

Implementation outcome: **succeeded** (2026-09-05).

Every prose claim was derived from task 002's `## Status` section (the finalized-grammar
contract) and cross-checked against task 003's and task 004's `## Status` sections and, where a
detail needed direct confirmation, against `src/options.sh` and `src/index.sh` themselves (the
`is_argv_passthrough_command()` boundary check, the `FORWARDING_VERBS`/`PER_INSTANCE_COMMANDS`
tables, and the Phase 3 loop's boundary-first-statement structure) — not against this document's
own assumptions.

Affected source files:

- [`README.md`](../../README.md) — CLI reference:
  - Added explicit `<name> user-exec <cmd> [args...]` and `<name> root-exec <cmd> [args...]` rows
    to the command table, and reworded the catch-all row to name the unrecognized-verb fall-through
    as the third forwarding path.
  - Added a new `### Passthrough boundary and the end-of-options marker` subsection (after
    `### Flags`, before `## Profiles`) stating: the forwarding-verb set (`user-exec`, `root-exec`,
    unrecognized-verb fall-through), the byte-for-byte opaque-passthrough rule once a forwarding
    verb resolves, the `--` terminator's universal, both-phases scope, the loud-failure behavior for
    a flag-looking token in the name/command-word slot, and the deliberate noun-grammar narrowing
    (the four relocated flags no longer work inside `instances`/`profiles`, with the two working
    replacement spellings named).
  - Called out the breaking change explicitly and prominently — **no deprecation period, no
    compatibility flag** — with the exact before/after example from the Requirements
    (`ai-sandbox <name> user-exec <cmd> --profile x` now applies `--profile` to `<cmd>`, not to
    `ai-sandbox`).
- [`docs/architecture.md`](../../docs/architecture.md) — extended `## Command flow` item 1 ("Parse
  options") only, per this task's scoped instruction, with a paragraph naming Phase 1 (bounded
  prescan), Phase 2 (verb resolution / `cmd_defaulted`, unchanged), and Phase 3 (post-command flat
  scan, boundary-check-first) by name, describing the same passthrough-boundary/`--`
  terminator/loud-failure contract, and forward-linking to the README section above for the full
  contract and the before/after example. No other section of `docs/architecture.md` was touched —
  confirmed no contradiction with `plan/phase-10-doc-updates/001-update-architecture-docs.md`'s
  broader pass, which is scoped to phases 5-9's architectural implications generally and explicitly
  lists this same "Command flow" item as needing review; phase 10 will find it already reconciled
  rather than stale.

Assumptions applied: no `CHANGELOG.md` or release-notes file exists in this repo (confirmed via a
root-level glob), so the "add a CHANGELOG entry" requirement is not applicable and was skipped.

Validation summary:

- `make lint`: passed, shellcheck report empty (docs-only change; no `src/` files touched).
- No repo-local doc-link checker target exists (`grep`ped `Makefile`/`make/*.mk`/`package.json` for
  a lint-doc/doc-link/markdown-link target); not applicable.
- Every claim cross-checked against task 002's `## Status` (grammar contract), task 003's `##
  Status` (unit-coverage confirmation notes), task 004's `## Status` (live integration-test
  confirmation, including the `<name> user-exec claude --help` no-longer-hijacked example), and the
  current `src/options.sh`/`src/index.sh` source.
- Scope boundary with phase 10 confirmed by reading
  `plan/phase-10-doc-updates/001-update-architecture-docs.md` in full before editing; this task's
  `docs/architecture.md` edit touches only the `## Command flow` item-1 paragraph phase 10's own
  table names as in scope for phase 5, so phase 10 will encounter it already updated rather than in
  conflict.
