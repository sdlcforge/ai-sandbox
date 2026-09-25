# Fix Quiet Stdout Leaks

## Purpose and scope

Resolve followup **ma7T**: `--quiet` leaks informational output to stdout. The planning investigation ([quiet investigation note](../notes/quiet-investigation.md)) found three things:

- **The check_docker leak ma7T describes does not reproduce against the current source.** `check_docker()` (`src/utils.sh:41-53`) prints only through `qecho`, and `QUIET` is always 1 under `--quiet`. The leak was fixed on 2026-07-10 by commit `6a5163d`, which corrected an inverted comparison in `qecho`. ma7T is a re-filing of that fix's own followup, Trit, with the old symptom text restored.
- **A real leak of the same class remains in `do_clean_images()`.** At `src/utils.sh:1556`, `if [ "${QUIET}" -ne 0 ]` is inverted: it prints `deleted images:` and the image list to stdout *under* quiet, which today means every `clean`.
- **Four integration specs still carry stale "check_docker preamble leaks" comments.** They also carry the loosened assertions that work around that leak.

This task has four parts:

1. Fix `do_clean_images()`.
2. Empirically audit `--quiet` stdout end to end against a real instance.
3. Fix any remaining leak that comes from ai-sandbox's own informational output.
4. Replace the stale workarounds with exact assertions that positively guard against the leak.

This is novel work; no standard skill covers it. Work through the Requirements in order.

## Requirements

1. **Fix `do_clean_images()`'s inverted check.** The `deleted images:` listing must print only when verbose (`QUIET=0`) and must be silent under `--quiet` and the default `QUIET=1`. Use the same robust verbose test that task 001 introduced for `qecho` and `download_tool`, so it is safe against an empty or unset value. Add a unit example in `test/unit/ai_sandbox_spec.sh` for each case. Stub `docker images` and `docker image rm`, as the existing `do_clean_images` or dispatch examples do if any exist. The cases are:
   - `QUIET=1` produces empty stdout.
   - `QUIET=0` prints the listing.
2. **Run the end-to-end `--quiet` stdout audit.** Build with `make build`. Create a real, uniquely named instance with `./bin/ai-sandbox.sh instances create <unique-name> --quiet`. Use `unique_instance_name` from `test/integration/support/unique-instance-name.sh`, and run it under the staged HOME that `make test.integration` uses (`HOME="$(test/integration/support/stage-home.sh)"`). Capture stdout **separately from stderr** for each of these, and record the exact captured stdout of each in the task's Status section:
   - `./bin/ai-sandbox.sh --quiet <name> user-exec true`
   - `./bin/ai-sandbox.sh --quiet <name> root-exec true`
   - `./bin/ai-sandbox.sh --quiet <name> user-exec zsh -c 'echo hi'` (expect exactly `hi`)
   - `./bin/ai-sandbox.sh <name> start --quiet`
   - `./bin/ai-sandbox.sh <name> fix-ssh --quiet`
   - `./bin/ai-sandbox.sh <name> stop --quiet`
   - `./bin/ai-sandbox.sh <name> delete --quiet`

   Delete the instance when you are done.
3. **Fix any line ai-sandbox itself prints to stdout under `--quiet`.** Only the forwarded command's own output and deliberate must-always-show output may remain; errors and warnings go to stderr, per `CLAUDE.md`'s `qecho` convention. How to fix depends on where the line comes from:
   - **ai-sandbox's own informational line:** route it through `qecho`.
   - **A third-party command that prints its result to stdout on success:** redirect that command's stdout at the call site. This is the proven pattern from the earlier `docker volume rm`/`docker rm -f` fix in `src/index.sh`'s delete and clean arms.
   - **Output you judge must-always-show:** leave it and justify it in the Status section.
4. **If the audit contradicts the planning finding, halt and report.** That means `check_docker`'s "Checking docker is running... confirmed." line *does* appear on stdout under `--quiet`. Report the exact reproduction instead of patching around it: it would mean a `QUIET` wiring path the planning investigation did not find.
5. **Replace the stale workarounds and comments.** Once the audit shows `user-exec` stdout under `--quiet` is exactly the forwarded command's output, tighten each of the following to an exact-match assertion where the forwarded output is deterministic. Remove or correct the stale "preamble leaks regardless of --quiet" comment at each one.
   - `test/integration/web_search_spec.sh` around line 62, the glob-wildcard `match pattern`. This is a live network probe, so keep a pattern match if the HTTP status is not fixed, but drop the "preamble" rationale.
   - `test/integration/lan_access_spec.sh` around line 64
   - `test/integration/docker_proxy_teardown_spec.sh` around line 133
   - `test/integration/docker_proxy_start_drift_spec.sh` around line 107. This one refers to "tool-cache/preflight noise" on `start --quiet`. Tighten it to `The output should equal ''` only if the audit shows `start --quiet` stdout is empty; otherwise update the comment to name what actually prints and why it is acceptable.
6. **Add at least one dedicated positive regression assertion.** An integration example must assert that `--quiet <name> user-exec <cmd>` stdout *equals* the command's own output exactly, with nothing prepended. Put it in the most natural existing spec: `test/integration/exec_transport_spec.sh` or `test/integration/container_spec.sh`, following that file's instance-lifecycle conventions.
7. **Triage the suites ma7T names.** Run each of these individually with `shellspec <file>` under the staged HOME:
   - `test/integration/container_spec.sh`
   - `test/integration/lifecycle_spec.sh`
   - `test/integration/docker_proxy_spec.sh`
   - `test/integration/clean_container_spec.sh`

   Every remaining failure must be classified in the Status section as one of: fixed by this task, a pre-existing unrelated failure (name it), or an environmental limitation. `CLAUDE.md` documents that `clean_container_spec.sh` cannot pass its Keychain assertions from an agent session; that is an expected environmental limitation. Do not weaken any assertion that is supposed to pass.
8. Do not edit `bin/ai-sandbox.sh` directly; edit `src/` and run `make build`.

## Validation

- `make build` succeeds, `make lint` passes, and `make test.unit` passes with zero failures. Run each as a separate invocation.
- The new `do_clean_images` unit examples pass. The `QUIET=1` example fails against the pre-fix inverted check.
- The Status section records the end-to-end audit's captured stdout for all seven commands in Requirement 2. The three exec commands show nothing beyond the forwarded command's own output.
- The new exact-match `--quiet user-exec` integration assertion passes.
- Each of the four specs named in Requirement 5 passes when run individually. Where one cannot run in the agent environment (for example `web_search_spec.sh` with `AI_SANDBOX_SKIP_EGRESS_NET` set, or no LAN CIDR detected), say so and show that the edited examples at least parse, for example with `shellspec --dry-run <file>`.
- The ma7T triage list in Requirement 7 is recorded in the Status section with a classification for every failing example.
- `grep -rn 'Checking docker is running' test/` returns no comment claiming the line leaks under `--quiet`.

## Assumptions

- Task 001 has landed. `QUIET` readers are already nounset-safe and use a robust verbose test, and Phase 5 decides the default.
- Docker Desktop is running and `make test.integration`'s staged-HOME mechanism works in this environment. Creating an instance builds an image the first time, which can take several minutes.
- Some integration failures may be pre-existing and unrelated to this task, for example flaky specs recorded in `plan/followups.yaml`. Classify them rather than fix them, unless the fix is inside this task's scope.

## References

- [the quiet investigation note](../notes/quiet-investigation.md): why the check_docker leak does not reproduce, the `do_clean_images` finding, and the list of stale comments.
- `git show 6a5163d`: the July fix that corrected `qecho`'s inverted comparison.
- `src/utils.sh:41-53` (`check_docker`) and `1546-1562` (`do_clean_images`).
- `src/index.sh:940-992`: the delete and clean arms, with the stdout-redirect precedent for `docker volume rm`/`docker rm -f`.
- `test/integration/support/stage-home.sh` and `unique-instance-name.sh`: the integration harness conventions.
- `CLAUDE.md`, "Build, lint, test": integration gating, the Keychain limitation, and the rule against using `make qa` as a gate.

## Checkpoint hints

- After the `do_clean_images` fix and its unit examples.
- After the end-to-end audit, with results recorded in Status, and any leak fixes.
- After tightening the four specs' assertions and comments.
- After adding the dedicated regression assertion and running the ma7T triage suites.
