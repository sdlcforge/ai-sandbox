# Fix Delete Handshake Volume Leak

## Purpose and scope

Fix followup `M8ya`: `ai-sandbox <name> delete` leaks the `ai-sandbox-<name>_firewall-handshake` Docker volume, even though the `delete` arm of `src/index.sh` explicitly runs `docker volume rm` for it. Once fixed, `delete` is a complete teardown of the instance's Docker resources. The `clean` arm has the identical removal pattern and must get the same fix.

The root cause isn't visible from reading the source, so this task is **investigate first, then fix**. Followup `5bp3`(a) records a separate verification pass where `delete` did remove the volume cleanly, so the leak is probably conditional. Find the condition.

No standard Flow skill covers this. Follow the Procedure below.

Files expected to change: `src/index.sh` (`delete` and `clean` arms); possibly `src/utils.sh` if the removal is factored into a shared helper; `test/unit/ai_sandbox_spec.sh` if a unit-testable helper is introduced; and one new or extended `test/integration/*_spec.sh`. Out of scope:
- `5bp3`(a), the leftover `~/.cache/ai-sandbox/<instance>/` directory;
- `5bp3`(b), the `ls` sidecar rows;
- the `playground-overlay` volume, beyond keeping its existing removal working through whatever fix you apply.

## Requirements

1. **Reproduce and find the root cause.** Record the exact commands and output in the report.
   - Make the removal observable during investigation, for example by temporarily dropping `2>/dev/null`.
   - Try at least these instance shapes:
     - plain `instances create <name>`;
     - `--profile docker` (adds the proxy sidecar);
     - an instance that was `stop`ped before `delete`;
     - an instance whose container was recreated at least once (a `start` after `create`; see phase-02 task 001 / `9bYu`);
     - `--static-playground`.
   - Planning-time hypotheses, none verified (details in `plan/notes/current-state-verification.md`):
     - `docker compose down` exits nonzero under `set -euo pipefail`, aborting before `volume rm`;
     - a container still references the volume after `down`, so `volume rm` fails "in use" and the error is swallowed. Candidates are a project container not declared by this invocation's `COMPOSE_FILES` (note `down` runs without `--remove-orphans`) and a leftover `reset_firewall_handshake()` throwaway container;
     - the expected and actual volume names differ;
     - a removal timing race.

     Check the volume's actual name and holders with `docker volume ls --filter label=com.docker.compose.project=ai-sandbox-<name>` and `docker ps -a --filter volume=<vol>`.
   - If no configuration reproduces the leak, say so in the report with the matrix you tried. Still apply Requirements 3 and 4 as hardening, and flag the followup as not reproducible rather than claiming it fixed.
2. **Fix the root cause** in both the `delete` and `clean` arms. The fix must address the identified cause, not just retry. If the cause is a container holding the volume, make `down` remove it, for example with `--remove-orphans`, which the `start`/`enter` arm already uses for the same orphaned-sidecar class (followup `iLwl`). Removing it explicitly is also acceptable. Keep the existing targeted-removal design, "explicit `volume rm`, not a blanket `down -v`" (followup `K4K8`, documented at the call site and in `docs/architecture.md`), unless the investigation shows it can't work. If so, justify the change.
3. **Stop hiding failure.** Keep teardown best-effort, so a failed volume removal never fails `delete`/`clean`. But if the handshake volume still exists after the removal attempt, print a warning to stderr with plain `echo ... 1>&2`, not `qecho`: it is a warning that must always show. The warning names the volume and the manual `docker volume rm` command. "Volume didn't exist" is the normal case and stays silent.
4. **De-duplicate if reasonable.** If both arms end up with identical removal logic, factor it into one helper in `src/utils.sh`, for example a function that removes the instance's named volumes, with a header comment in the file's existing style. Reference it from both arms. This is optional, but if both arms keep inline copies they must stay byte-identical in behavior.
5. **Regression test.** Add or extend an integration spec using `unique_instance_name`. After `<name> delete --quiet --yes`, `docker volume inspect ai-sandbox-<name>_firewall-handshake` must fail and `docker ps -a --filter name=ai-sandbox-<name>` must be empty.
   - Cover the specific configuration that reproduced the leak.
   - Cover a `clean` path too, if one can be exercised without touching other instances. `clean` also removes images via `do_clean_images`, so check whether that is safe to run inside the integration suite. If it isn't, cover `clean`'s volume removal with a unit test of the shared helper instead and explain why.

   Existing volume assertions are in `test/integration/firewall_fail_closed_launcher_spec.sh` and `test/integration/static_playground_spec.sh`.

## Validation

- `npm install`, then `make build`, succeed.
- `make lint` passes.
- `make test.unit` passes. Any new unit tests go next to related existing `Describe` blocks, not at file end, because phase-02 task 001 edits the same spec file in parallel.
- The new or extended regression spec passes live with the staged HOME (`make/60-test.integration-bash.mk`).
- `test/integration/static_playground_spec.sh` and `test/integration/docker_proxy_teardown_spec.sh` still pass live, since both exercise teardown.
- Manual: re-run the reproducing configuration from Requirement 1 after the fix. `docker volume ls | grep ai-sandbox-<name>` is empty after `delete`.

## Assumptions

- Docker Desktop is running. Integration runs create and delete real per-run-unique instances only; never touch the anonymous/default instance or other developers' instances.
- The implementing agent must not use `git stash` (CLAUDE.md).
- Phase-02 task 001 (`9bYu`) may run concurrently and also edits `src/index.sh` and `src/utils.sh`, but different regions: the restore/profile phase and `running_config_matches()`. Keep this task's edits confined to the `delete`/`clean` arms and any new helper.

## References

- `plan/notes/current-state-verification.md`, section "M8ya".
- `src/index.sh`: `delete` arm (`docker compose ... down`, `docker volume rm "${COMPOSE_PROJECT}_firewall-handshake"`), `clean` arm, `COMPOSE_PROJECT` assignment, and the `start`/`enter` arm's `--remove-orphans` comment (followup `iLwl`).
- `src/utils.sh`: `reset_firewall_handshake()` (same volume-name derivation, plus a throwaway `docker run --rm` that mounts the volume).
- `docker/docker-compose.yaml`: the `firewall-handshake` volume declaration and the `firewall-init` service.
- `docker/docker-compose.proxy.yaml`: proxy sidecar and network.
- `docs/architecture.md`: the `firewall-handshake` volume and `delete`/`clean` teardown paragraphs.

## Checkpoint hints

- After the root cause is identified and documented in the task doc's status.
- After the fix and warning land in both arms.
- After the regression spec passes live.
