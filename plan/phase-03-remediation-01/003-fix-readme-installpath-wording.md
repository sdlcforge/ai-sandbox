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
