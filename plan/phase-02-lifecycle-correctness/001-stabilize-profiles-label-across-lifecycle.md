# Stabilize Profiles Label Across Lifecycle

## Purpose and scope

Fix followup `9bYu`, corroborated by `5bp3` item (c): a config-unchanged bare `start` (or `enter`) silently recreates any named instance that was created with an explicit `--profile` list, discarding whatever was running or changed inside it. The root cause is the `ai.sandbox.profiles` container label:

- It is populated only on `create`. `SANDBOX_PROFILES` is assigned only when `CMD = create`, in `parse_options()` Phase 4 of `src/options.sh`, so it renders empty on every other command.
- Docker Compose's own config-hash therefore changes between `create` and the next `start`, and `up -d` recreates the container.
- `running_config_matches()` (`src/utils.sh`) doesn't compare that label, so ai-sandbox's confirm-before-recreate gate never fires.

No standard Flow skill covers this. Follow the Procedure below.

Files expected to change: `src/options.sh`, `src/index.sh`, `src/utils.sh`, `docker/docker-compose.yaml` (comment only), `test/unit/ai_sandbox_spec.sh`, and one new `test/integration/*_spec.sh`. Out of scope: followup `5bp3` items (a) and (b), `M8ya` (dropped from this plan as not reproducible; see `plan/notes/current-state-verification.md`), and any change to the `ai.sandbox.config` record schema.

## Requirements

1. **Reproduce first, and record the evidence in the report.**
   - Create a named instance with `instances create <name> --profile base --profile mirror`.
   - Capture `docker inspect` labels, including `ai.sandbox.profiles` and `com.docker.compose.config-hash`, plus the container ID.
   - Run a bare `<name> start` while it is running, then again after `<name> stop`.
   - Confirm the label diff, the config-hash change, and Compose's "Recreate"/"Recreated" output.
   - Verify the current line numbers directly; the followup's line references may be stale.
   - Planning already reproduced this once, against current source, with `--profile base --profile docker --mode static`:
     - container ID `2c0d455e` became `d372623c`;
     - the label `base,docker` became `''`;
     - "Recreate"/"Recreated" appeared for both `ai-sandbox` and `firewall-init`.

     Re-run it in your worktree to establish your own before/after baseline.
2. **Label value must be stable.** The `ai.sandbox.profiles` label must render the same value on `create` and on every later command for which `restore_saved_config()` rehydrated `PROFILES`.
   - Recommended direction: stop deriving `SANDBOX_PROFILES` only for `create` in `parse_options()`. Instead derive it in `src/index.sh` from the effective `PROFILES` array, comma-joined, **after** `restore_saved_config()` runs and before compose-file assembly, for every command.
   - Keep the exact comma-join format `create` produces today, so already-created instances compare equal.
   - Keep the export that `docker compose` interpolation needs.
   - If you choose a different mechanism, justify it in the report. It must still make the label a pure function of the instance's persisted profile list, with no dependence on which verb was typed.
3. **Close the gate gap.** Add `ai.sandbox.profiles` to `running_config_matches()`.
   - Append it as the **last** field of the single `docker inspect` format string and `IFS` read. Don't insert it among the existing fields; the function's header comment explains why field order is load-bearing.
   - Use `${...:-}` defaults on both sides.
   - Compare it against the same `SANDBOX_PROFILES` value the compose label renders from.
   - Result: a genuine profile-list change prompts through `confirm_stop_running` instead of silently recreating. Examples are an explicit `start --profile X` against an instance created without it, or a restored profile that `restore_saved_config()` dropped as unresolvable.
   - Update the function's header comment.
4. **Broader invariant audit.** Beyond this one label, check whether any other rendered Compose input differs between `create` and a bare restoring `start` of the same instance. Compare `docker compose ... config` output, or the created container's labels/env/mounts, for the two invocations.
   - Fix any additional drift found in this task if it is small and clearly the same bug class.
   - Otherwise stop and flag it in the report with evidence; don't expand scope silently.
   - The `ai.sandbox.ssh-auth-sock-host` label (host agent restart) and `ai.sandbox.lan-cidr`/`ai.sandbox.host-listen-ports` (host-state drift) are known, intentional drift sources handled elsewhere. Note them but don't change them.
5. **Stale comment.** The `ai.sandbox.profiles` comment in `docker/docker-compose.yaml` currently claims "subsequent `start` invocations read this label to reconstruct the PROFILES array". Restoration actually comes from `ai.sandbox.config`. Correct it to describe what the label is now: a display/identity label read by `list_instances()` for `ls` and compared by `running_config_matches()`.
6. **Handshake reset interplay.** `should_reset_firewall_handshake()` (`src/utils.sh`) assumes "running and matching" means `up -d` won't recreate `ai-sandbox`. Confirm that after this fix the assumption holds again for the profile-created case, and that a mismatch now correctly both prompts and resets.
7. **Tests.**
   - Unit (`test/unit/ai_sandbox_spec.sh`), added next to the existing `running_config_matches`/`restore_saved_config()` `Describe` blocks rather than at file end:
     - `running_config_matches()` returns 1 when only `ai.sandbox.profiles` differs;
     - it returns 0 when it matches;
     - a container lacking the label compares equal to an empty `SANDBOX_PROFILES`;
     - `SANDBOX_PROFILES` is derived from restored `PROFILES` on a non-`create` command.

     Follow the file's existing stubbing conventions for `docker inspect`.
   - Integration: a new per-run-unique spec, for example `test/integration/profiles_label_start_no_recreate_spec.sh`, using `unique_instance_name`. It creates with `--profile base --profile mirror`, then asserts:
     - the container ID is unchanged after a bare `start` while running;
     - the container ID is unchanged after `stop` then bare `start`;
     - Compose output contains no `Recreate`;
     - the `ai.sandbox.profiles` label still reads `base,mirror`.

     Clean up with `<name> delete --quiet --yes` in `AfterAll`.

## Validation

- `npm install`, then `make build`, succeed.
- `make lint` passes. Any new `shellcheck disable` carries an inline reason.
- `make test.unit` passes, including the new examples.
- Live runs, with the staged HOME as in `make/60-test.integration-bash.mk`:
  - the new no-recreate spec;
  - `test/integration/firewall_handshake_idempotent_start_spec.sh`;
  - `test/integration/firewall_handshake_restart_spec.sh`;
  - `test/integration/docker_proxy_start_drift_spec.sh`;
  - `test/integration/docker_proxy_explicit_profile_override_spec.sh`;
  - `test/integration/lifecycle_spec.sh`.

  All pass, or any failure is attributed to a pre-existing, non-this-task cause with evidence.
- Manual repro from Requirement 1, re-run after the fix: the container ID is stable and there is no Recreate, across both the running and stopped `start` paths.
- `grep -n 'SANDBOX_PROFILES' src/*.sh` shows the new derivation site and no remaining `create`-only assignment, unless that assignment was intentionally kept and justified.

## Metadata

architectural_impact: true

## Assumptions

- Existing instances' `ai.sandbox.profiles` labels were written by `create` using `PROFILES` comma-joined in invocation order. The new derivation must reproduce that byte-for-byte, so that pre-existing instances don't get a one-time spurious mismatch.
- After `restore_saved_config()`, `PROFILES` is in the same order it was persisted. It is persisted from `PROFILES` in `src/index.sh`'s config-record block.
- The implementing agent must not use `git stash` (CLAUDE.md). Use Read/Write content swaps or a worktree-local scratch commit.

## References

- `plan/notes/current-state-verification.md`, section "9bYu / 5bp3(c)": the traced mechanism and current line references.
- `src/options.sh` `parse_options()` Phase 4 (`SANDBOX_PROFILES`).
- `src/index.sh`: the restore phase (`should_restore_config`/`restore_saved_config`), the config-record block, and the `start`/`enter` arm (`confirm_stop_running`, `should_reset_firewall_handshake`, `up -d`).
- `src/utils.sh`: `restore_saved_config()`, `running_config_matches()`, `should_reset_firewall_handshake()`, `list_instances()`.
- `docker/docker-compose.yaml`: the `labels:` block on the `ai-sandbox` service.
- `docs/architecture.md`: "Matches (`running_config_matches`, `src/utils.sh`)" and "Why restore and matches don't read the same labels".
- `docs/ai-sandbox-profiles-spec.md`, "Why a file, not a label": the same bug class, where a label changes without `running_config_matches()` seeing it.

## Checkpoint hints

- After the reproduction evidence is captured.
- After the `SANDBOX_PROFILES` derivation change plus unit tests.
- After the `running_config_matches()` field addition plus unit tests.
- After the integration spec passes live.
