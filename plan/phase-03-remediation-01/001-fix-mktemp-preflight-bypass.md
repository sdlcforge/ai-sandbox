# Fix mktemp Preflight Bypass

## Purpose and scope

Phase 01 review finding (major, correctness): `check_plugin_safety` in `src/plugin-safety.sh` runs `scan_err=$(mktemp) || return 0` before classifying. If `mktemp` fails (unwritable or full `$TMPDIR`), the function returns 0 silently. That skips every warning and the denied-plugin live-writer refusal, a second silent whole-preflight bypass. `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` must remain the only whole-preflight bypass. Standard implementation task.

Scope: `src/plugin-safety.sh` and `test/unit/plugin_preflight_spec.sh`.

## Requirements

1. `check_plugin_safety` must never return early because a temp file could not be created. Either (a) fall back to running the classifier with its stderr uncaptured when `mktemp` fails, losing only the scan-incomplete notice, or (b) drop the temp file by having the classifier signal an unparseable settings file another way (for example a sentinel row or trailing marker on stdout that `check_plugin_safety` strips). Choose the smaller, simpler change; prefer (a) unless (b) is clearly cleaner. Also make sure a captured temp file is removed on every exit path, including on signals if that is cheap to do.
2. Behaviour otherwise unchanged: warning text, exit codes, the scan-incomplete warning when a settings file fails to parse.
3. Add an example to `test/unit/plugin_preflight_spec.sh` that makes `mktemp` fail (stub it via a function or a PATH shim, following the spec's existing stubbing patterns) with a denied plugin present and a live writer, and asserts the refusal still happens. Add one that asserts unknown-item warnings still print when `mktemp` fails.
4. Tests must exercise the real `check_plugin_safety` from `src/`.

## Validation

- `make build` succeeds, and `make lint` passes (separate invocations).
- `shellspec test/unit/plugin_preflight_spec.sh` and `shellspec test/unit/plugin_safety_spec.sh` pass. Use `--example '*pattern*'` for targeted runs, not `-e`.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh` and `test/unit/plugin_preflight_spec.sh`.

## Status

- Outcome: succeeded (2026-09-29).
- `check_plugin_safety` (`src/plugin-safety.sh`) now falls back to running the classifier with stderr uncaptured when `mktemp` fails (option a); the temp file is removed on every normal path. No signal trap added (a function-level trap would clobber the caller's traps).
- Two examples added to `test/unit/plugin_preflight_spec.sh` (refusal and unknown-item warning with `mktemp` stubbed to fail).
- Validation: `make build`, `make lint`, both shellspec files (189 examples, 0 failures) and `make test.unit` pass.
