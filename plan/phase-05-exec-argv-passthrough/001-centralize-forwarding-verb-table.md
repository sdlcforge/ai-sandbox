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

## Status

Implementation outcome: **succeeded** (2026-09-05).

- Added a file-scope `FORWARDING_VERBS="user-exec root-exec"` table and an `is_forwarding_verb()`
  predicate to `src/options.sh`, placed immediately before `parse_options()` (declared at file
  scope rather than `local` inside the function, since `src/index.sh`'s dispatch section consults
  it after `parse_options()` has already returned).
- Collapsed `src/index.sh`'s separate `user-exec`/`root-exec` `elif` arms into a single
  `elif is_forwarding_verb "${CMD}"; then` arm that internally selects the exec user
  (`${HOST_USER}` vs `root`); the trailing unrecognized-verb `else` fall-through is unchanged
  behaviorally (it has no fixed member list to test against) but now carries a comment tying it to
  the same forwarding-verb concept.
- No behavior change: `docker compose ... exec -u <user> ai-sandbox "${ARGS[@]}"` and the
  fall-through `docker compose ... "${ARGS[@]}"` invocations are byte-identical to before, for
  every CMD value.

Validation summary:
- `make build`: passed.
- `make lint`: passed (shellcheck clean).
- `make test.unit`: 367/374 passed. The remaining 7 failures (`delete`/`stop`/`clean`/`fix-ssh`
  dispatch examples expecting literal `"deleted"`/`"stopped"`/`"confirmed."`/`"Container
  recreated..."` stdout text) are **pre-existing and unrelated** to this task — confirmed
  byte-identical on an unmodified `HEAD` checkout via a scratch `git worktree` A/B comparison, and
  match already-documented followup `Trit` (`plan/followups.yaml`): a `qecho`/`QUIET`-default
  gating mismatch where those commands default to `QUIET=1` and so never print the text the
  affected assertions check for. None of the 7 touch `user-exec`, `root-exec`, or the generic
  passthrough dispatch arm this task modified; the `command dispatch: exec/passthrough branches
  with empty ARGS` `Describe` block (the tests directly covering this task's change) is fully
  green.
- `test/unit/ai_sandbox_spec.sh` has zero diff (verified via `git diff --stat`).
- Grep verification: after the refactor, `"root-exec"` no longer appears as a functional `CMD`
  equality test anywhere in `src/index.sh` (only in comments and the pre-existing
  `PER_INSTANCE_COMMANDS` table); `"user-exec"` appears as a functional test exactly once, solely
  to select the exec user (a distinct concern from forwarding-verb membership, which
  `is_forwarding_verb()` now owns exclusively).

Affected source files:
- `src/options.sh`
- `src/index.sh`
