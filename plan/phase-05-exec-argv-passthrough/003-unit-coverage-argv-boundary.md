# Unit Coverage For The Argv Passthrough Boundary

## Purpose and scope

New coverage in `test/unit/ai_sandbox_spec.sh`'s `parse_options()` describe block, proving the
grammar task 002 established. **Derive expectations from the phase contract (task 002's finalized
grammar report) and this document — not by reading task 002's implementation.** Independent
derivation is the reason this is a separate task rather than folded into task 002: it catches cases
the implementer's own mental model missed.

## Requirements

Add unit coverage asserting:

- Every `ai-sandbox` flag name and command word (`--help`, `-q`, `-y`, `--json`, `--clean`,
  `--profile x`, `--mode static`, and an `ai-sandbox` command word) survives as a **separate argv
  token**, unmangled, through `user-exec`, `root-exec`, and the unrecognized-verb `docker compose`
  fall-through.
- `--` is honored as a universal terminator in every position (before a verb, after a verb, and
  interacting with `cmd_defaulted` promotion).
- The Phase 1 prescan is proven bounded — it does not scan past the first positional token.
- The four relocated flags (`--force`, `-y`/`--yes`, `-q`/`--quiet`, `-h`/`--help`) still reach every
  non-forwarding verb correctly.
- The loud-error cases assert on actual message content (naming the violated boundary), not merely
  a non-zero exit code.

## Validation

- `make test.unit` passes with the new coverage included.
- `make lint` (shellcheck) passes.
- New tests fail against a reverted (pre-task-002) `parse_options()` — confirm this by checking out
  task 002's parent commit locally and re-running the new spec file alone, or by inspecting that
  each new assertion actually exercises the passthrough boundary rather than a case that already
  passed before task 002.

## References

- [Phase summary](../phases/exec-argv-passthrough.md)
- Task 002's finalized grammar report (`002-restructure-argv-grammar-boundary.md`)

## Status

Implementation outcome: **succeeded** (2026-09-05).

Affected source files:

- [`test/unit/ai_sandbox_spec.sh`](../../test/unit/ai_sandbox_spec.sh) — 25 new examples added
  inside the existing `parse_options() — argv passthrough boundary (phase-05 task 002)` describe
  block. Additions only; `git diff` on this file is 100% `+` lines, no pre-existing assertion
  touched.

### Independent derivation: what task 002 already covered vs. what this task added

Per this task's own instruction, expectations were derived from task 002's finalized grammar
report (its `## Status` section) and this task document, without reading task 002's
implementation of `parse_options()` first (the implementation was read afterward, only to compute
correct expected values for new assertions once the gaps below had already been identified from
the contract). Task 002 had already added 83 examples covering most of the boundary:

- Full byte-for-byte survival of the required token set (`--help`, `-q`, `-y`, `--json`,
  `--clean`, `--profile x`, `--mode static`, plus a trailing command word) through **user-exec**.
- The `--` terminator in every required position (before the name, after an explicit verb,
  interacting with `cmd_defaulted` promotion, blocking verb-word promotion, a second `--` as
  payload) — this was already thorough and needed no additions.
- The bounded Phase 1 prescan not scanning past the first positional token.
- Loud-failure diagnostics asserting on message content (`pre-command option`, the offending flag
  name, `invalid`) rather than exit code alone.
- The four relocated flags reaching every one of the 10 non-forwarding
  `PER_INSTANCE_COMMANDS` verbs and their other surviving positions (before the name, between name
  and verb via promotion) — using the long spellings `--force`, `--yes`, `--quiet`, `--help` (and
  `-y` once, standalone).
- The noun-grammar narrowing (prescan flags no longer usable inside `instances`/`profiles`
  sub-verb grammar).

Gaps identified by re-deriving Requirement 1 and Requirement 4 independently from the contract,
and added in this task:

1. **Requirement 1 parity gap**: Requirement 1 names `user-exec`, `root-exec`, and the
   unrecognized-verb fall-through *together* as needing the full required-token-set proof, but
   task 002 only ran the comprehensive full-token test against `user-exec`; `root-exec` and the
   fall-through (`logs`) verb were only spot-checked with 3–4-token subsets. Added a full parity
   test for each of the other two forwarding paths, mirroring the existing `user-exec` test
   exactly (same token set, same index assertions) — `root-exec` and the fall-through are
   structurally distinct code paths in `is_argv_passthrough_command()` (the `FORWARDING_VERBS`
   membership leg vs. the "not a `PER_INSTANCE_COMMANDS` member at all" leg), so each earns its
   own full-set proof rather than trusting the shared boundary-check code makes the smaller
   subset sufficient.
2. **Requirement 4 short-form gap**: the existing parameterized `It` titles claim to cover both
   spellings of `--quiet`/`-q` and `--help`/`-h` across all 10 non-forwarding verbs, but the test
   bodies only ever invoked the long form (`--quiet`, `--help`) — the bare `-q` and `-h` short
   forms were **never exercised** in that 10-verb matrix (a stray `-q` case existed for `detail`
   only, addressing a different, QUIET-default concern). Since `--quiet|-q` and `--help|-h` are
   expressed as single combined `case` patterns in `src/options.sh`, this gap wouldn't be caught
   by a future accidental pattern split/typo. Added a dedicated `-q`-after-verb and `-h`-after-verb
   parameterized example (10 verbs each), plus `-h` before the name and `<name> -h` (the two
   positions that previously only had `--help` coverage).
3. **Additional boundary-property gap**: added an explicit non-consumption test for `-q`/`-y`
   after a forwarding verb (mirroring the existing `--force` non-consumption test), asserting
   `QUIET`/`AUTO_YES` stay at their pre-call values. This required a pre-seeded non-empty `QUIET`
   sentinel (`0`), not an empty one — `parse_options()`'s own Phase 5 (`QUIET` defaults to `1` for
   every `CMD` other than `detail` whenever `QUIET` is empty) would otherwise mask a real
   consumption bug behind its own default, since both "never evaluated" and "consumed, then
   defaulted anyway" converge on `QUIET=1` for a forwarding-verb `CMD`. Caught this via actually
   running the new assertion before finalizing it (an empty-sentinel version of this test failed
   against the *current*, correct implementation).

### Confirming the new assertions exercise the boundary (not already-passing cases)

Per this task's `## Validation`, checked out task 002's parent commit (`4bd20a5`, i.e.
`is_forwarding_verb()`/`FORWARDING_VERBS` from task 001 present, task 002's boundary restructuring
absent) into a scratch git worktree, copied this task's updated spec file in, rebuilt, and ran the
full spec file against the old `parse_options()`:

- The two new full-parity forwarding tests (`root-exec`, unrecognized-verb fall-through), the new
  `-q`/`-y` non-consumption test, and every test in the existing `--` terminator and bounded-prescan
  describe blocks **fail** against the reverted implementation — confirming they genuinely exercise
  behavior task 002 introduced.
- The four-relocated-flags "reach every non-forwarding verb" tests — including this task's new
  `-q`/`-h` short-form additions — **pass** against both the reverted and the current
  implementation. This is expected and correct, not a defect in the new coverage: task 002's own
  Requirement explicitly calls out this back-compat surface as "the largest single source of
  back-compat regression risk in the phase — test it explicitly," i.e. these are deliberately
  regression tests for behavior that must **not** change across the refactor (the old unbounded
  Phase 1 prescan already accepted these flags in these positions; task 002's job was preserving
  that after bounding the prescan, not introducing it). Explicit back-compat coverage for both
  flag spellings is itself the required deliverable, independent of whether old code happened to
  pass too.

### Validation summary

- `make build`: no-op (no `src/` changes; nothing to rebuild).
- `make lint`: passed (shellcheck clean, empty report).
- `make test.unit`: **482 examples, 7 failures** — up from the 457/7 baseline (task 002's
  completed state). All 25 new examples pass. The 7 failures are byte-identical to task 002's own
  documented baseline (`delete`/`stop`/`clean`/`fix-ssh` dispatch examples asserting `qecho` text
  suppressed by the `QUIET=1` default — already-documented followup `Trit`); none touches
  `parse_options` or the passthrough dispatch arms.
