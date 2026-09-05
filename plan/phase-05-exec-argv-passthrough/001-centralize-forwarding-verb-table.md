# Centralize The Forwarding-Verb Table

## Purpose and scope

Add a forwarding-verb table (alongside the existing `GLOBAL_COMMANDS` / `PER_INSTANCE_COMMANDS` /
`NOUN_WORDS` tables in `src/options.sh`) plus a predicate helper, and refactor the three dispatch
arms in `src/index.sh` (lines ~643-647 and ~698) to consult it instead of duplicating the verb set
inline. Covers `user-exec`, `root-exec`, and the unrecognized-verb → `docker compose <word>`
fall-through.

This is a **pure refactor with no behavior change** — it exists to give task 002
(`restructure-argv-grammar-boundary`) a single source of truth to restructure around, so the risky
grammar change starts from de-duplicated ground rather than editing three call sites independently.

## Requirements

- Add a forwarding-verb table/array in `src/options.sh`, next to `GLOBAL_COMMANDS`,
  `PER_INSTANCE_COMMANDS`, and `NOUN_WORDS`, naming exactly the verbs that today forward to
  `docker compose`/`docker exec`: `user-exec`, `root-exec`, and the unrecognized-verb fall-through
  path.
- Add a predicate helper (e.g. `is_forwarding_verb "<word>"`) that consults this table.
- Refactor `src/index.sh`'s three dispatch arms (the `user-exec`/`root-exec` handling around lines
  643-647, and the unrecognized-verb → `docker compose` fall-through around line 698) to call the
  helper instead of re-testing verb names inline.
- **No behavior change of any kind.** This task must not alter argv handling, flag scanning, or any
  observable CLI behavior — that is entirely task 002's job.

## Validation

- `make build`, `make lint`, and `make test.unit` all pass.
- The entire existing `test/unit/ai_sandbox_spec.sh` suite passes **unmodified** — no test file
  edits in this task. A green suite with zero test diffs is the proof of "no behavior change."
- The forwarding verb set (`user-exec`, `root-exec`, unrecognized-verb fall-through) appears exactly
  once in the sources (grep for the verb strings to confirm no duplication survives the refactor).

## References

- [Phase summary](../phases/exec-argv-passthrough.md)
- [Source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md)
