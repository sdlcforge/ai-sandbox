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
