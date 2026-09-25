# Stopped Start Identity Specs

## Purpose and scope

This task adds integration test coverage only. It closes followup `5bp3` part (c): the reported symptom was that a bare `stop` then `start`, with no input change, recreates the container. The [root-cause investigation](../notes/root-cause-investigation.md) (sections Q1 and Q5) showed the symptom no longer reproduces on `main`, because commit `67b5739` fixed it. These specs lock that fix in. No `src/` change is expected. Use the standard `implement-task` flow.

## Requirements

1. **No-change stop/start keeps the same container, default instance.** Add an integration spec, for example `test/integration/stopped_start_identity_spec.sh`, that:
   - creates a default instance (no `--profile`) with a `unique_instance_name`;
   - captures `docker inspect` `.Id` and `.Created` of `ai-sandbox-<name>` into a state file from inside a `BeforeAll`-run function, not a Describe-level assignment (the pattern and the reason are in `test/integration/profiles_label_start_no_recreate_spec.sh`'s header comment);
   - runs `<name> stop`, then `<name> start` with no flags, logging output to a per-invocation log file;
   - asserts that `.Id` **and** `.Created` are unchanged, and that the `start` log contains no `Recreate`.
2. **Profile instance asserts `.Created` too.** Extend `test/integration/profiles_label_start_no_recreate_spec.sh` so its stop-then-start example also asserts `.Created` is unchanged, alongside the existing `.Id` assertion. Keep its existing examples intact.
3. **Genuine config change on a stopped instance still recreates.** Add an example, either in the new spec or a separate one, that creates an instance, stops it, and runs `start --profile <a different profile>` (mirror the explicit-override pattern in `test/integration/docker_proxy_explicit_profile_override_spec.sh`). Assert that `.Id` changes.
   - Integration specs run with a non-TTY stdin, so `confirm_stop_running()` auto-confirms. This example must stay valid after phase 3 adds a consent prompt to the stopped path. Do not pass `--yes` and do not rely on a TTY.
   - Pick a profile change that is cheap and deterministic in the staged `HOME`, for example adding `--profile base --profile mirror` to an instance created without profiles, or an equivalent. Record which change you chose, and why, in the spec's header comment.
4. Every instance is deleted in `AfterAll` (`delete --quiet --yes`), and the state directory lives under `${TMPDIR:-/tmp}`, as in the existing spec.
5. The task report states that followup `5bp3(c)` is closeable as fixed by `67b5739`, citing the new specs. Do **not** edit `plan/followups.yaml`; the manager removes the item.

## Validation

- `make build` succeeds (no `src/` change is expected, but the specs run against `bin/ai-sandbox.sh`).
- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own.
- The new and extended specs pass when run individually, for example `shellspec test/integration/stopped_start_identity_spec.sh` and `shellspec test/integration/profiles_label_start_no_recreate_spec.sh`, with the staged `HOME` in place (as `make test.integration` sets up), after `./bin/ai-sandbox.sh detail --test-check` passes.
- `git diff --stat` (excluding `plan/`) touches only files under `test/integration/`.
- No `ai-sandbox-*` container, network or volume created by these specs is left behind (`docker ps -a`, `docker network ls`, `docker volume ls`).

## Assumptions

- This phase can run in parallel with phase 2's task 001. It touches only test files that no other task in this plan edits.
- Phases 2 and 3 must keep these specs green. They are the baseline that a no-change `start` never recreates or prompts.

## References

- [Root-cause investigation](../notes/root-cause-investigation.md): Q1 table (setups A and B) and Q5.
- [Phase summary](../phases/stopped-start-idempotency.md).
- `test/integration/profiles_label_start_no_recreate_spec.sh`, `test/integration/lifecycle_spec.sh`, `test/integration/docker_proxy_explicit_profile_override_spec.sh`, `test/integration/support/stage-home.sh`, `test/spec_helper.sh` (`unique_instance_name`).
