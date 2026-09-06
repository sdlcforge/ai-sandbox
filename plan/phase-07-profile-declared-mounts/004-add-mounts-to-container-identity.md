# Add The Mount Set To Container Identity

## Purpose and scope

Make the declared mount set part of container identity, so `ai-sandbox` correctly detects when a
running container's mounts no longer match what the current profile composition requests (and
prompts to recreate), rather than silently running with a stale mount set. Sequenced after task 003
solely to avoid concurrent edits to the same `test/unit/ai_sandbox_spec.sh` regions — not a design
dependency.

## Requirements

- Add `ai.sandbox.mounts: "${AI_SANDBOX_MOUNTS:-}"` to the label block in
  `docker/docker-compose.yaml` (~line 82, next to the existing `ai.sandbox.add-host` label).
- Add the field to `running_config_matches()`'s single `docker inspect` format string and its
  comparison chain (`src/utils.sh:840-862`), using the `:-` default form on **both** sides of the
  comparison so a pre-existing container (with no `ai.sandbox.mounts` label at all) compares equal
  rather than false-positiving a recreate prompt.
- `restore_saved_config()` is **explicitly not touched** — `mounts:` is profile-only, so it gets no
  entry in the config-input record; a bare `start` re-resolves the same profile names and therefore
  re-derives the same mount set on its own. Confirm this reasoning holds rather than assuming it.
- Optional, if cheap: surface the effective mount set in `src/status.sh`'s detail rendering.

## Validation

- Unit coverage for both the match and mismatch cases in `running_config_matches()`, including the
  pre-existing-container (`no label at all`) compatibility case.
- `make test.unit` and `make lint` pass.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Task 001's spec update (`docs/ai-sandbox-profiles-spec.md`)
- `src/utils.sh` (`running_config_matches()`), `docker/docker-compose.yaml` (existing label block)

## Status

**succeeded** — 2026-09-05.

- Added `ai.sandbox.mounts: "${AI_SANDBOX_MOUNTS:-}"` to `docker/docker-compose.yaml`'s label
  block, immediately after `ai.sandbox.add-host`, with a comment explaining it is read by
  `running_config_matches()` and deliberately excluded from `ai.sandbox.config`.
- Added the `ai.sandbox.mounts` field to `running_config_matches()`'s single `docker inspect`
  format string (`src/utils.sh`, now at the function starting at line 1195 as of this task's
  dispatch — the doc's original `840-862` reference was stale) and its comparison chain, inserted
  between `add_host`/`cur_add_host` and `lan_cidr`/`cur_lan_cidr` (both in the format string and the
  `read` field list), using `[ "${cur_mounts:-}" = "${AI_SANDBOX_MOUNTS:-}" ] || return 1` — `:-` on
  both sides, so a pre-existing container with no `ai.sandbox.mounts` label at all compares equal to
  a current invocation with no declared mounts.
- Confirmed (did not change) that `restore_saved_config()` correctly omits `mounts:`: it restores
  exactly the ten-dimension config-input record recorded in `ai.sandbox.config`
  (`plan/notes/config-persistence-design.md`), which has no mounts entry; `mounts:` is profile-only
  with no CLI-only shape, so restoring `PROFILES` (which it already does) and re-running
  `profile-installer.js` on a bare `start`/`enter` re-resolves the same profile names and therefore
  re-derives the same `AI_SANDBOX_MOUNTS` value on its own. This reasoning was verified against the
  actual `restore_saved_config()` implementation, not assumed.
- Implemented the optional `src/status.sh` addition: a new `_status_gather_mounts()` reads the
  `ai.sandbox.mounts` label directly (works on a stopped container too, mirroring
  `_status_gather_config()`); `_render_status_human()` gained a `Mounts:` section (omitted entirely
  when the label is absent/empty) listing each `src -> dst (mode)` entry; `_render_status_json()`
  gained a `mounts` array of `{src, dst, read_only}` objects (`[]` when absent/empty). `do_status()`
  threads the gathered value to both renderers as a new final positional argument.
- Added three `running_config_matches()` unit cases (match, mismatch, and the pre-existing-container
  "no label at all" compatibility case) and four `do_status()` unit cases covering the new `Mounts:`
  section in both human and `--json` output. Updated `mock_inspect_line()`'s field count/order
  (14 → 15 fields; `mounts` inserted between `add_host` and `lan_cidr`) and the four existing
  lan-cidr/host-listen-ports test cases that pass those fields positionally, so they don't silently
  shift.

Validation:

- Unit coverage for `running_config_matches()` match/mismatch/pre-existing-container cases —
  **passed**.
- `make test.unit` — **passed** (591 examples, 0 failures).
- `make lint` — **passed** (shellcheck clean across `src/`, `docker/`, `test/`).

Affected files:

- `docker/docker-compose.yaml`
- `src/utils.sh`
- `src/status.sh`
- `test/unit/ai_sandbox_spec.sh`
