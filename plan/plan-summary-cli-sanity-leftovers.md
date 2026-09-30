# Plan Summary: cli-sanity-leftovers

## What was planned and why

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

## What shipped

### Phase 01 — CLI Sanity Leftovers

1. **Fix Shellspec Example Doc** (`001-fix-shellspec-example-doc.md`, tier `haiku-med`) — Fixed CLAUDE.md line 30 shellspec targeted-run form to --example '*pattern*'; only occurrence; validated.
   Commit `594e347`, merged at `4492499ede2c143b0f13c1be5880abde1c67162c`.

2. **Resolve Name Kind Profile Fallback** (`002-resolve-name-kind-profile-fallback.md`, tier `sonnet-med`) — resolve_name_kind returns profile for a profile name when Docker unreachable (rc 2); 5 unit examples added; lint and full unit suite pass (1196 examples).
   Commit `ad5d00a`, merged at `b21bd820ae1b32c38c4ee67c31e19bc852ad7c35`.

3. **Help Parity Short Flags** (`003-help-parity-short-flags.md`, tier `haiku-med`) — Added help_parity_spec short-flag example with token-bounded match for -h -q -v -y (excl. -D); lint and spec pass.
   Commit `9284e21`, merged at `883cd334a620844b612d3780fb2de9acf1dd82f9`.

4. **Clean Images And Version Hardening** (`004-clean-images-and-version-hardening.md`, tier `sonnet-med`) — Added list_sandbox_images/stdin_is_tty helpers; do_clean_images deletes exactly the confirmed list; get_version anchored to top-level key; specs, destructive spec call shape and architecture.md updated; lint and unit suite pass (1197). Destructive spec not run.
   Commit `846211b`, merged at `b6b7f26bb8e944791476757ba4f08b2bb3e41fa0`.

5. **Document Confirmation Asymmetry And Run Destructive Clean** (`005-document-confirmation-asymmetry-and-run-destructive-clean.md`, tier `sonnet-med`) — README paragraph documents no-TTY confirmation asymmetry; approved destructive clean_spec.sh run passed 2/2 and removed all 11 ai-sandbox:* images (rebuild needed on next start).
   Commit `6555703`, merged at `f2de615fdd9d3a89b6ca243e274ec8b5b4c7b3c0`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

- **`3zN5`** — **get_version hard-codes two-space indent** — promoted — ref: `3zN5` — 2026-09-30

- **`XcZ6`** — **Unify the three stdin TTY probes** — promoted — ref: `XcZ6` — 2026-09-30

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — CLI Sanity Leftovers

- [x] [001-fix-shellspec-example-doc.md](./phase-01-cli-sanity-leftovers/001-fix-shellspec-example-doc.md) — tier `haiku-med` · branch `plan/cli-sanity-leftovers-01-001` · commit `594e347` · merge `4492499ede2c143b0f13c1be5880abde1c67162c`
- [x] [002-resolve-name-kind-profile-fallback.md](./phase-01-cli-sanity-leftovers/002-resolve-name-kind-profile-fallback.md) — tier `sonnet-med` · branch `plan/cli-sanity-leftovers-01-002` · commit `ad5d00a` · merge `b21bd820ae1b32c38c4ee67c31e19bc852ad7c35`
- [x] [003-help-parity-short-flags.md](./phase-01-cli-sanity-leftovers/003-help-parity-short-flags.md) — tier `haiku-med` · branch `plan/cli-sanity-leftovers-01-003` · commit `9284e21` · merge `883cd334a620844b612d3780fb2de9acf1dd82f9`
- [x] [004-clean-images-and-version-hardening.md](./phase-01-cli-sanity-leftovers/004-clean-images-and-version-hardening.md) — tier `sonnet-med` · branch `plan/cli-sanity-leftovers-01-004` · commit `846211b` · merge `b6b7f26bb8e944791476757ba4f08b2bb3e41fa0`
- [x] [005-document-confirmation-asymmetry-and-run-destructive-clean.md](./phase-01-cli-sanity-leftovers/005-document-confirmation-asymmetry-and-run-destructive-clean.md) — tier `sonnet-med` · branch `plan/cli-sanity-leftovers-01-005` · commit `6555703` · merge `f2de615fdd9d3a89b6ca243e274ec8b5b4c7b3c0`
