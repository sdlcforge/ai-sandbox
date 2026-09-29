# Fix README InstallPath Wording

## Purpose and scope

Phase 01 review finding (minor, documentation): `README.md` (around lines 480-484, the Concurrency invariant / allowlist text) implies only official-marketplace allowlist entries need a well-formed `installPath`. In `src/plugin-safety.sh` the `installPath` shape check (`_ps_install_path_shape_ok`) also applies to the key-only `flow@sdlcforge` allowlist entry: it is honoured only with a well-shaped or absent `installPath`. Small documentation fix.

Scope: `README.md` only.

## Requirements

1. Read the README passage and `_ps_is_allowed_plugin` / `_ps_apply_lists` in `src/plugin-safety.sh`, then correct the wording so it says the shape check applies to every allowlist entry, including `flow@sdlcforge`, which is otherwise allowlisted by key only.
2. Change nothing else. Do not touch `docs/architecture.md`.

## Validation

- `grep -n "flow@sdlcforge" README.md` shows the corrected statement.
- `shellspec test/unit/help_parity_spec.sh` passes, and `make lint` passes.
- `git diff --stat -- . ':!plan'` touches only `README.md`.

## Status

Implementation succeeded on 2026-09-29.

**Outcome:** Validation all passed.

**Changes made:**
- Rewrote the "allowed" bullet in README.md (lines 480-484) to clarify that the installPath shape check applies to all allowlist entries when an installPath is present, including `flow@sdlcforge`. The text now explicitly states that both `flow@sdlcforge` and official marketplace entries require a well-formed installPath if one exists, with the distinction being that `flow@sdlcforge` has no marketplace verification requirement.

**Validation results:**
- `grep -n "flow@sdlcforge" README.md` confirms the corrected statement is present.
- `shellspec test/unit/help_parity_spec.sh` passed (3 examples, 0 failures).
- `make lint` passed.
- `git diff --stat -- . ':!plan'` confirmed only README.md was modified.

**Commit:** fb568f6
