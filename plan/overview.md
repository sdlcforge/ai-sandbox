# CLI Sanity Leftovers

## Purpose and scope

Close out four small follow-ups left over from the earlier CLI-sanity work, recorded in the project's `plan/followups.yaml` as `10Xb`, `9zU3`, `8rIb`, and `WSwH`. Every change is a minimal fix or doc correction. No new features, flags, or commands.

What must change:

- **`10Xb` (doc).** `CLAUDE.md`'s "Build, lint, test" block shows `shellspec <file> -e 'pattern'` as the one-example form. shellspec reads `-e` as `--env NAME[=VALUE]`, so that command runs the whole file. The targeted form is `-E`/`--example '*pattern*'`. No other project doc (README, `docs/`) uses the `-e` form.
- **`9zU3` (bug).** When Docker is unreachable, `instance_exists()` (`src/utils.sh`) returns 2, and `resolve_name_kind()` (`src/options.sh`) then returns `instance` without consulting `profile_exists()` (`src/profiles.sh`). As a result, `ai-sandbox <profile-name> detail` with Docker down fails on the Docker preflight instead of taking the profile-kind short-circuit in `src/index.sh`, which needs no Docker. The fix: on rc 2, check `profile_exists()` first (it only reads the filesystem), and fall back to `instance` when no profile matches.
- **`8rIb` (test).** `test/unit/help_parity_spec.sh` checks only the long flags accepted in `src/options.sh` case arms. Add a sibling example that checks the short flags (`-y`, `-q`, `-v`, `-h`) against `print_help`.
- **`WSwH` (a-c, code).**
  - (a) `confirm_clean_all_images()` (`src/utils.sh`) uses an inline `[ ! -t 0 ]`. Replace it with a stubbable TTY helper, as `kill-local-ai` does with `_kill_local_stdin_is_tty`.
  - (b) `do_clean_images()` re-queries `docker images` at deletion time. An image built after the `clean --all` listing is therefore deleted without ever being listed. Change it to delete only the images that were listed and confirmed.
  - (c) The `sed` in `get_version()` matches a `"version":` key at any indentation. Anchor it to the top-level key.
- **`WSwH` (d, e).**
  - (d) Document in README the `-y`/no-TTY asymmetry: `confirm_stop_running()` auto-confirms without a TTY, while `kill-local-ai` and `clean --all` refuse unless `-y` is given.
  - (e) After the code fixes, run `test/destructive/clean_spec.sh`.

What must not change:

- Exit-code contract and CLI surface.
- `confirm_stop_running()`'s auto-confirm-without-TTY behavior. It is documented, not changed.
- `kill-local-ai`'s existing `_kill_local_stdin_is_tty` stub point.
- `resolve_name_kind()`'s behavior whenever Docker is reachable.

Success criteria:

- `make lint` and `make test.unit` pass, each run as a separate invocation.
- Targeted runs use `shellspec <file> --example '*pattern*'`, never `-e`.
- The destructive `clean_spec.sh` runs only in the task that explicitly calls for it (005), and only under the gating that task describes.
- Each task document names the followup ids it resolves, so the manager can close them.

## Current status

Phase 01 (`cli-sanity-leftovers`) begins first; it is the only phase. No pre-conditions beyond a buildable tree (`make build` regenerates `bin/ai-sandbox.sh`, which the specs `Include`).

## Overview

### Phase 01: CLI Sanity Leftovers

1. **`001-fix-shellspec-example-doc`** (`haiku-med`, resolves `10Xb`): corrects the one-example `shellspec` line in `CLAUDE.md` to use `--example '*pattern*'`.
2. **`002-resolve-name-kind-profile-fallback`** (`sonnet-med`, resolves `9zU3`): on `instance_exists` rc 2, `resolve_name_kind()` checks `profile_exists()` before falling back to `instance`. The task updates the related comments and adds unit tests.
3. **`003-help-parity-short-flags`** (`haiku-med`, resolves `8rIb`): adds a short-flag parity example to `test/unit/help_parity_spec.sh`, using token-bounded matching.
4. **`004-clean-images-and-version-hardening`** (`sonnet-med`, resolves `WSwH` (a), (b), (c)):
   - adds a stubbable stdin-TTY helper used by `confirm_clean_all_images()`
   - makes `do_clean_images()` delete exactly the confirmed list
   - anchors `get_version()`'s `sed` to the top-level key
   - updates the unit specs, the destructive spec's call shape, and the one `docs/architecture.md` sentence describing `clean --all`
5. **`005-document-confirmation-asymmetry-and-run-destructive-clean`** (`sonnet-med`, resolves `WSwH` (d), (e), and closes `WSwH` together with 004): documents the `-y`/no-TTY asymmetry in `README.md`, then runs the destructive `clean_spec.sh`, gated on explicit user consent.

**Parallelism.** Tasks 001, 002, 003, and 004 are mutually independent and may run concurrently. 002 and 004 both add examples to `test/unit/ai_sandbox_spec.sh`, but in different `Describe` blocks, so a merge conflict is unlikely and, if one occurs, is trivial. Task 005 depends on 004 (hard dependency): the destructive run must exercise the fixed `do_clean_images()` and the updated `clean_spec.sh`.

No architectural implications: no public API or component boundary change, no new subsystem, no spec-defined behavior change, and no tracked-state change. There is therefore no `doc-updates` phase. Task 004 adjusts one `docs/architecture.md` sentence inline.

Grounding notes for the implementers are in [code grounding notes](./notes/code-grounding.md).
