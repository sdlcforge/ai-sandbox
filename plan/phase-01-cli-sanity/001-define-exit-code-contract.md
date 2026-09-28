# Define Exit Code Contract

## Purpose and scope

Give ai-sandbox a small, documented exit-code contract, so that scripts and integrators such as Flow can tell failure classes apart without matching message text (audit finding M13). This is a standard implementation task with no special skill. The scope is `src/utils.sh` (constants), `src/options.sh` (usage errors), `src/index.sh`, `src/create.sh`, and `fix_ssh()` in `src/utils.sh` (exit sites), `src/help.sh` (a short "Exit codes" section), and the unit specs that assert the old codes. README documentation of the contract is task 009's job.

## Requirements

1. Define these shared constants in `src/utils.sh`, which is sourced first by `src/index.sh`. Use plain assignments, not `readonly`, because unit specs re-`Include` the rollup. Later tasks reference them by these exact names.
   - `AI_SANDBOX_EXIT_FAILURE=1` is the general runtime failure and stays the default for anything not listed below.
   - `AI_SANDBOX_EXIT_USAGE=2` covers a command-line usage error: an unknown or mis-placed flag, a missing flag value, an invalid value, an invalid or reserved name, an unrecognized `instances`/`profiles` sub-verb, a removed-flag migration error (`--docker`, `--no-docker`, `--no-chromium`), a name that is not a known instance or profile, and a profile-kind name used with a verb it does not support.
   - `AI_SANDBOX_EXIT_PRECONDITION=3` means ai-sandbox refused to proceed because a host precondition is not met. It covers the plugin-conflict refusal and a Docker daemon that is unavailable after the `docker desktop start` retry. Tasks 004, 007, and 008 add further users.
   - `AI_SANDBOX_EXIT_NOT_RUNNING=4` is reserved for "the instance is not running". Define it and document it as reserved. Don't emit it anywhere in this task.
   - `AI_SANDBOX_EXIT_NOT_READY=5` means the container failed to finish initializing: a readiness-wait timeout, or the container stopping or halting during the wait.
2. Apply `AI_SANDBOX_EXIT_USAGE` to every usage-class `exit 1` in `src/options.sh`, including the helpers it calls such as `validate_sandbox_name` and `check_reserved_name`. Also apply it to the defensive profile-verb fallback in `src/index.sh`. Change the codes only. **No message text may change.** Flow matches `is not a known instance or profile` (see [the findings note](../notes/cli-sanity-findings.md#flow-integration-constraints)).
3. The plugin-conflict refusal in `src/index.sh` exits with `AI_SANDBOX_EXIT_PRECONDITION`. Leave the gate condition itself alone, because task 005 changes it.
4. The docker-preflight failure in `src/index.sh` (`check_docker "bailing out." || exit 1`) exits with `AI_SANDBOX_EXIT_PRECONDITION`.
5. Readiness failures exit with `AI_SANDBOX_EXIT_NOT_READY`. There are three sites:
   - `wait_for_container_ready || exit 1` in the `start`/`enter` arm of `src/index.sh`.
   - `do_create()` in `src/create.sh`. It is already propagated through `do_create || exit $?`.
   - `fix_ssh()` in `src/utils.sh`, where `src/index.sh`'s `fix_ssh || exit 1` must propagate the status instead of flattening it to 1.
6. These must stay unchanged:
   - `detail --test-check`, which keeps 0 for startable and 1 otherwise, because `make test.integration` depends on it.
   - `user-exec`, `root-exec`, and the `docker compose` passthrough, which return the forwarded command's own status.
   - A user declining a confirmation prompt, which keeps exit 1.
   - `help`, which keeps exit 0.
7. Add an "Exit codes:" section to `print_help` in `src/help.sh` after "Environment:", listing 0, 1, 2, 3, 4 (reserved), and 5, the `--test-check` 0/1 exception, and the passthrough rule. Keep the `Global commands:` and `Per-instance commands (ai-sandbox <name> <command>):` lines byte-identical, because Flow greps them.
8. Update the unit specs that assert status 1 for a now-reclassified error so they assert the new constant value. Add examples covering one representative of each emitted class: a usage error (such as `instances bogus`), an unknown name, and a removed flag, each exiting 2. Also cover the constants' values.

## Validation

- `make build` succeeds, and `make lint` passes with no new shellcheck findings.
- The targeted unit runs pass after `make build`. The parse-error examples live in `test/unit/ai_sandbox_spec.sh`'s `parse_options()` groups: `shellspec test/unit/ai_sandbox_spec.sh -e 'parse_options'`. Also run any other examples you changed, by pattern.
- `grep -n 'exit 1' src/options.sh` shows no remaining usage-class `exit 1`. Each remaining site, if any, has a clear non-usage reason.
- `./bin/ai-sandbox.sh instances bogus; echo $?` prints the unchanged error text and `2`. `./bin/ai-sandbox.sh --bogus; echo $?` prints `2`.
- `./bin/ai-sandbox.sh --help` contains the "Exit codes:" section and both Flow-probed heading lines unchanged: `./bin/ai-sandbox.sh --help | grep -Fx 'Global commands:'` and the per-instance heading.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files, with nothing under `bin/` or `make/`.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M13 evidence and the Flow constraints (Flow tests `status -ne 0`, never exactly 1).
- `src/options.sh`: `parse_options()` Phases 1-3.5.
- `src/utils.sh`: `wait_for_container_ready()`, `fix_ssh()`, `check_docker()`.
- `CLAUDE.md`: build, lint, and test conventions (edit `src/`, then `make build`).

## Checkpoint hints

- After adding the constants and converting the `src/options.sh` usage exits.
- After converting the index/create/fix-ssh exit sites and the help section.
- After updating the unit specs.

## Status

Outcome: succeeded (2026-09-28). `AI_SANDBOX_EXIT_*` constants added to `src/utils.sh`; all 29 `src/options.sh` usage exits and the `src/index.sh` profile-verb fallback now exit 2; plugin-conflict refusal and docker-preflight failure exit 3; readiness failures in `src/index.sh`, `src/create.sh`, and `fix_ssh()` exit 5 (`fix_ssh || exit $?` propagates); `print_help` gained an "Exit codes:" section. Validation: `make build` and `make lint` pass; the full `test/unit/ai_sandbox_spec.sh` file ran 730 examples, 0 failures; the new `exit-code contract` group (6 examples) passes; manual `instances bogus`, `--bogus`, and unknown-name runs print unchanged text with exit 2; both Flow-probed help headings intact. Files: `src/utils.sh`, `src/options.sh`, `src/index.sh`, `src/create.sh`, `src/help.sh`, `test/unit/ai_sandbox_spec.sh`.
