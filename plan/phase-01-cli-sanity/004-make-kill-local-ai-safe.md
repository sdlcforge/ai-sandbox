# Make Kill Local AI Safe

## Purpose and scope

Make `ai-sandbox kill-local-ai` safe to run (audit finding H7). Today it kills every matching process with no confirmation, ignores `-y`, and prints nothing by default. This is a standard implementation task. The scope is `src/kill-local.sh`, flag parsing for `kill-local-ai` in `src/options.sh`, its `src/help.sh` line, and unit tests. Matching precision is task 002's job. This task consumes that matcher and doesn't change it.

## Requirements

1. **List first.** Enumerate the targets with task 002's shared matcher. Print a heading such as `The following host processes will be killed:`, then one line per process with its PID and command line. Truncate long command lines to a readable width, for example 120 characters or `$COLUMNS`, with an ellipsis. When nothing matches, print `No host claude or plugin processes running.` and exit 0.
2. **Confirm.** On an interactive terminal (stdin is a TTY), prompt `Kill these N processes? [y/N]` on stderr. Only `y` or `yes` (either case) proceeds. Anything else prints `Aborted.` and exits 1. `-y`/`--yes`, in any position ai-sandbox already accepts it, skips the prompt.
3. **Non-interactive without `-y` refuses.** Unlike `confirm_stop_running()`, which auto-confirms when stdin is not a TTY, `kill-local-ai` with no TTY and no `-y` prints the list and a message telling the user to re-run with `-y` (or `--dry-run` to only list). It then exits with `AI_SANDBOX_EXIT_PRECONDITION` (3, from task 001). Put the TTY test behind a small helper so tests can stub it.
4. **`--dry-run`.** `ai-sandbox kill-local-ai --dry-run` prints the list and exits 0 without sending any signal. Any other argument to `kill-local-ai` is a usage error that exits with `AI_SANDBOX_EXIT_USAGE` (2).
5. **Kill only what was confirmed.** The retry loop, which runs up to 4 attempts with growing waits, may only re-signal PIDs from the confirmed set that are still alive. A process that appears after confirmation must never be signalled.
6. **Always report.** The list, prompt, per-attempt progress, final summary (`Stopped N processes.`), and survivor warning go to stderr with plain `printf`/`echo`, not `qecho`, so they show under the default QUIET=1. The survivor warning and exit 1 behavior after the final attempt stays as it is.
7. Update `print_help`'s `kill-local-ai` line to show `kill-local-ai [--dry-run] [-y]` and say it asks for confirmation. Keep the Flow-probed heading lines byte-identical.
8. **Unit tests.** Stub the enumerator, the TTY helper, and `kill`. Cover:
   - nothing to kill (exit 0 and a message);
   - `--dry-run` (list, no kill);
   - TTY with `y` (kill called only with the listed PIDs);
   - TTY with `n` (no kill, exit 1);
   - non-TTY without `-y` (no kill, exit 3);
   - non-TTY with `-y` (kill);
   - a PID that appears between attempts is never killed;
   - an unknown argument exits 2.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'kill_local_ai'` passes, or run whichever spec file the new block lives in, filtered by its pattern.
- `./bin/ai-sandbox.sh kill-local-ai --dry-run` on this host lists processes and kills nothing. Confirm by checking that the listed PIDs are still alive with `ps -p`. Don't run `kill-local-ai` without `--dry-run`, because it would kill the agent's own Claude sessions.
- `./bin/ai-sandbox.sh kill-local-ai </dev/null; echo $?` prints the list and the re-run hint, and `3`. Nothing is killed.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## Assumptions

- Tasks 001 (exit-code constants) and 002 (shared matcher) have merged.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): H7 evidence. Flow never invokes `kill-local-ai`.
- `confirm_stop_running()` in `src/utils.sh`, the existing prompt style. Its non-TTY auto-confirm is intentionally not reused here.

## Status

Succeeded (2026-09-28). `make build` and `make lint` pass; new `test/unit/kill_local_spec.sh` (8 examples) passes; `--dry-run` and `</dev/null` (exit 3) verified live with nothing killed. Changed: `src/kill-local.sh`, `src/index.sh`, `src/help.sh`, `test/unit/kill_local_spec.sh`. `--dry-run` and unknown-argument handling live in `kill_local_ai()` (Phase 3 already routes unknown tokens to ARGS), so `src/options.sh` is unchanged.
