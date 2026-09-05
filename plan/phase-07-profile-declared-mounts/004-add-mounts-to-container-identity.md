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
