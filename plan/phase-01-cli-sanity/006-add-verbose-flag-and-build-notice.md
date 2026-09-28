# Add Verbose Flag And Build Notice

## Purpose and scope

Make `-q`/`--quiet` meaningful, give users a way to see progress, and stop the multi-minute first image build from happening silently (audit finding M9). The chosen approach keeps the documented QUIET default: informational `qecho` output stays off by default for every verb except `detail`. On top of that it adds `-v/--verbose` and a new *notice* output level that shows by default and is silenced by `-q`. This is a standard implementation task. The scope is `src/options.sh`, `src/utils.sh`, `src/help.sh`, and unit tests.

## Requirements

1. **`-v`/`--verbose`.** Accept it in exactly the positions `-q`/`--quiet` is accepted today: the Phase 1 prescan, and the Phase 3 scan after a non-forwarding verb. After the passthrough boundary it stays opaque payload. It sets QUIET=0, so all `qecho` output shows. If both `-q` and `-v` appear, the last one wins.
2. **Notice level.** Add a helper such as `notice` in `src/utils.sh` that writes its message to **stderr**. It is shown by default and by `-v`, and suppressed only by an explicit `-q`/`--quiet`. This needs parse state that tells "quiet by default" apart from "quiet by request", for example a separate `QUIET_REQUESTED` flag set by `-q`. Export it alongside `QUIET` and give it a source-time reset like QUIET's, so a caller's environment cannot leak in (see the vDYY regression block in `test/unit/ai_sandbox_spec.sh`).
3. **Build notice.** In `ensure_image()`, replace the `qecho` for "Image not found, building..." and "Build inputs changed since last build, rebuilding..." with `notice` calls. Say that the first build can take several minutes, and name the image tag. The build transcript itself keeps today's QUIET-conditional handling: shown only under verbose, and never on stdout under quiet.
4. **stdout stays clean.** No new output may reach stdout. The `--quiet` stdout guarantees from the earlier quiet-mode work must still hold.
5. **`detail` unchanged.** `detail`'s verbose default and its silence under `--json` or `--test-check` stay the same.
6. Update `print_help`:
   - `-q, --quiet`: suppress informational output and notices (errors still print).
   - `-v, --verbose`: show detailed progress output.

   Keep the Flow-probed heading lines byte-identical.
7. **Unit tests:**
   - `-v` sets QUIET=0 in both positions.
   - `-q` then `-v`, and `-v` then `-q`, resolve to the last flag.
   - `mybox user-exec foo -v` keeps `-v` in `ARGS`.
   - `notice` prints to stderr by default, not under `-q`, and does print under `-v`.
   - `ensure_image()` emits the build notice on stderr and nothing on stdout by default, and nothing at all under `-q`. Update any existing `ensure_image()` example that asserted empty stderr.
   - The vDYY regression block still passes.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'ensure_image'`, `-e 'QUIET'`, `-e 'parse_options'`, and `-e 'argv passthrough'` all pass.
- `grep -n "Image not found, building" src/utils.sh` shows it routed through the notice helper.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## Assumptions

- Task 003 edits the same Phase 1 prescan and `print_help` block. If it merged first, rebase onto it and keep both flags. If not, expect a small, mechanical conflict for whoever merges second.
- Inverting the default instead (informational output on for every verb) was considered and rejected for this plan. It would change every command's default stderr output, including output Flow captures and re-emits. The choice is flagged to the manager.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M9 evidence. Flow re-emits the stderr it captures, so a new notice is harmless.
- `plan/plan-summary-quiet-mode-mount-guard.md`: the history of the QUIET contract and the stdout-leak fixes that must not regress.
- `CLAUDE.md` conventions on `qecho` and `QUIET`. The doc-updates phase updates them.

## Status

succeeded, 2026-09-28. Added `-v`/`--verbose` (prescan and post-verb scan, `src/options.sh`), `QUIET_REQUESTED` state and `notice()` (`src/utils.sh`), routed both ensure_image() build messages through `notice` naming the image tag and "several minutes", updated `print_help` (`src/help.sh`), and added unit tests in `test/unit/ai_sandbox_spec.sh`. `make build`, `make lint`, targeted specs and the full unit spec pass (770 examples, 0 failures).
