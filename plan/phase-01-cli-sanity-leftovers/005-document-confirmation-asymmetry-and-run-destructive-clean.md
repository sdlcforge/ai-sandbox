# Document Confirmation Asymmetry And Run Destructive Clean

## Purpose and scope

This task has two parts:

1. It documents in `README.md` that the confirmation gates treat a missing TTY differently. `confirm_stop_running()` auto-confirms, while `kill-local-ai` and `clean --all` refuse unless `-y` is given.
2. It runs the destructive `test/destructive/clean_spec.sh` against the `clean --all` code fixed by `004-clean-images-and-version-hardening.md`.

Part 1 is doc-only. Part 2 is a validation run with no code change, except fixing the spec if it reveals a defect in 004's spec update. Use the standard `implement-task` flow.

Resolves followup: **`WSwH` items (d), (e)**. Together with task 004, this closes `WSwH`.

**Depends on:** `004-clean-images-and-version-hardening.md`, which must be merged first.

## Requirements

### (d) README documentation

1. In `README.md`, state the asymmetry plainly and briefly where users look for it. Candidate locations:
   - the `-y`, `--yes` row of the Flags table (around line 75)
   - the exit-code `3` row (around line 107)
   - a sentence directly under the Flags table

   The wording must say:
   - `stop`, `delete`, `clean`, and a config-changing restart or recreate prompt before stopping a running container on a TTY. **Without a TTY they auto-confirm and proceed**, with no `-y` needed.
   - `clean --all` and `kill-local-ai` are the exception. **Without a TTY they refuse with exit 3 unless `-y` is given.**
2. Before writing, confirm which commands call `confirm_stop_running()` by grepping `src/index.sh` and `src/*.sh`, and name only verbs that actually use it.
3. Keep the existing `clean --all` row (around line 54) and `kill-local-ai` row (around line 58) consistent with the new text. Do not change code, `src/help.sh`, or `CLAUDE.md`.

### (e) Destructive clean spec run

`test/destructive/clean_spec.sh` removes **every** `ai-sandbox:*` image on the host daemon, not just its seeded tags. After the run, every instance needs a full image rebuild on its next start. The project's own gate, `make test.destructive`, warns about this, requires a TTY, and requires typing `yes`. A dispatched agent's shell has no TTY, so a direct `shellspec` invocation would bypass that gate.

1. Run the destructive spec **only if this task's dispatch prompt explicitly states that the user approved running the destructive suite in this session.** When it does:
   - Run `make build`, then `shellspec test/destructive/clean_spec.sh`. Never use `-e`.
   - The spec seeds tags from `ubuntu:latest`. If that image is absent locally, report that rather than pulling it unasked.
2. If the dispatch prompt carries no such approval, do not run it. Complete part (d), then report status `partial` with the exact command for the user to run from an interactive terminal: `make build && make test.destructive`. Also give a one-line description of what it deletes.
3. If the run fails because of the spec itself, for example a call-shape or assertion mistake from task 004's update, fix `test/destructive/clean_spec.sh` minimally and re-run. If it fails because of `do_clean_images()`/`confirm_clean_all_images()` behavior, stop and report the failure. Do not change `src/` in this task.

## Validation

- `grep -n -i 'tty' README.md` shows the new asymmetry wording. The named verbs match the `confirm_stop_running()` call sites found in (d) step 2.
- `make lint` and `make test.unit` pass, each run as its own invocation. They are unaffected by a README-only change; run them anyway if `clean_spec.sh` was touched.
- Only when approved: `shellspec test/destructive/clean_spec.sh` passes both examples. Afterwards, `docker images ai-sandbox --format '{{.Repository}}:{{.Tag}}' | wc -l` reports `0`. Paste the shellspec summary line into the task report.
- Excluding the task document, the diff touches only `README.md`, plus `test/destructive/clean_spec.sh` if it was fixed under (e) step 3.

## Assumptions

- Task 004 has changed `do_clean_images()` to take the confirmed image list as arguments. It has also updated `clean_spec.sh`'s call shape and fixed that spec's stale `QUIET=1` versus `deleted images` expectation.

## References

- [code grounding notes](../notes/code-grounding.md), sections "WSwH code sites (src/utils.sh)" and "Destructive run gating".
- `make/97-test.destructive.mk`, the project's interactive confirmation gate for destructive specs.
- `src/utils.sh`, `confirm_stop_running()` and `confirm_clean_all_images()`
- `src/kill-local.sh`, the confirmation flow in `kill_local_ai()`

## Status

- Outcome: succeeded (2026-09-30).
- (d) `README.md`: added a "Confirmation without a TTY" paragraph under the Flags table. Verbs named match the `confirm_stop_running()` call sites (`src/index.sh` stop/delete/clean; `src/utils.sh` start consent gate for config-changing restart/recreate).
- (e) User approved the destructive run in the dispatch prompt. `make build && shellspec test/destructive/clean_spec.sh`: `2 examples, 0 failures`; `docker images ai-sandbox` count afterwards: 0. Log: `.flow/validation-logs/03-destructive-clean.log`.
- No code or spec changes; lint/unit not re-run (README-only).
