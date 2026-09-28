# Plan Summary: cli-sanity

## What was planned and why

This plan delivers the "CLI sanity" group of ai-sandbox's release-readiness updates. It makes the command-line interface safe and predictable, and makes it match its documentation. The audit findings, their evidence, and the Flow compatibility constraints are recorded in [the CLI sanity findings note](./notes/cli-sanity-findings.md).

**What must change:**

- `kill-local-ai` lists what it will kill and asks for confirmation (`-y` skips it). It supports `--dry-run` and always reports what it did.
- The shared host-process matcher behind `kill-local-ai`, the plugin-conflict preflight, and `detail` stops matching unrelated processes. For example, it no longer matches shells whose argv contains a `/flow/` path segment.
- The plugin-conflict preflight also runs for `instances create` and `fix-ssh`, and its refusal banner goes to stderr.
- `-q` is meaningful: `-v/--verbose` is added, and a build notice shows by default and is silenced by `-q`.
- `<name> clean` removes only the images that instance uses. The old sweep of every image moves to `clean --all`, which lists the images and asks for confirmation.
- `ai-sandbox --version` prints the package version.
- A documented exit-code contract: usage=2, precondition refused=3, not running=4 (reserved), readiness failure=5. `detail --test-check` and forwarded commands keep their current exit behavior.
- A missing `docker`, `docker compose` v2, `node`, or `jq` produces an actionable error with the precondition exit code, instead of a raw error or exit 127.
- The README CLI and flag tables agree with `--help` and the parser. The broken examples at `README.md:272` and `README.md:380` are corrected: both flags keep their current grammar, and the examples are rewritten. The reason is in the findings note.

**What must not change:**

- The package name and repository URLs.
- The documented working commands, except where the audit calls the behavior a bug (`clean`'s global image sweep and `kill-local-ai`'s unconfirmed kill).
- The strings Flow depends on:
  - `host processes would conflict with plugins running in the VM`
  - `is not a known instance or profile`
  - docker compose's `is not running` text
  - the `Global commands:` and `Per-instance commands (ai-sandbox <name> <command>):` help headings
- The argv-passthrough boundary and the bounded Phase 1 prescan semantics, apart from adding the new global flags `--version` and `-v/--verbose`.
- The QUIET default for `detail`, and `detail --test-check`'s 0/1 exit contract (`make test.integration` depends on it).

**Success criteria:** every task's Validation passes. `make lint` is clean, and the targeted unit specs pass after `make build`. Every edit is in `src/`, never in `bin/ai-sandbox.sh`, and `make/*.mk` stays unedited.

**Out of scope:**

- Package name and repository URLs.
- README sections other than the CLI reference, flag tables, and the two broken examples.
- Security hardening.
- Test-suite speed.
- CI.
- The rest of the Flow sandbox-mode group: plugin-aware (exclusive or shared) conflict scoping (M16), the Flow integration doc (H9), and the capabilities JSON (the other half of M11).
- The friendly error for a stopped instance and exit code 4 (the other half of M12).
- `images prune` for stale images.
- The `~/playground` existence check.

### Phase 01: CLI sanity

These are nine small tasks, each independently mergeable. All code edits go in `src/`, followed by `make build`.

1. **Define exit code contract** (`001-define-exit-code-contract.md`, sonnet-med) adds `AI_SANDBOX_EXIT_*` constants in `src/utils.sh`, with usage=2, precondition=3, not-running=4 (reserved), and not-ready=5. It applies them to parse errors, the plugin-conflict refusal, docker-daemon unavailability, and readiness failures, and adds an "Exit codes" section to `--help`.
2. **Narrow host AI process matcher** (`002-narrow-host-ai-process-matcher.md`, sonnet-med) replaces the regexes duplicated between `kill-local.sh` and `plugin-conflicts.sh` with one shared matcher. The matcher classifies on the program identity (argv[0], or the script an interpreter runs) instead of on any argv token.
3. **Add version flag** (`003-add-version-flag.md`, haiku-med) adds `ai-sandbox --version`, which reads the package's own `package.json` at runtime with no dependency on docker, jq, or node.
4. **Make kill-local-ai safe** (`004-make-kill-local-ai-safe.md`, sonnet-med) adds the list, a `[y/N]` confirmation, `-y`, `--dry-run`, and an always-printed summary. It kills only the PIDs the user confirmed. It depends on 001 and 002.
5. **Run plugin preflight on create and fix-ssh** (`005-run-plugin-preflight-on-create-and-fix-ssh.md`, sonnet-med) extends the gate, sends the banner to stderr, and applies the same staged-`HOME` skip that `detail --test-check` uses. It depends on 001 and 002.
6. **Add verbose flag and build notice** (`006-add-verbose-flag-and-build-notice.md`, sonnet-med) adds `-v/--verbose`, a notice level shown by default and silenced by `-q`, and the first-build and rebuild notice. It depends softly on 003, because both edit the Phase 1 prescan.
7. **Scope clean to instance** (`007-scope-clean-to-instance.md`, sonnet-med) makes `<name> clean` remove only that instance's images and skip any image another container still uses. It adds `clean --all` with a listing and confirmation. It depends on 001.
8. **Add prerequisites preflight** (`008-add-prerequisites-preflight.md`, sonnet-med) checks for `docker`, `docker compose` v2, `node`, and `jq` per command before any output. It prints actionable messages and exits 3. It depends on 001.
9. **Reconcile README and help** (`009-reconcile-readme-and-help.md`, sonnet-med) syncs the README CLI and flag tables with `--help` and the parser, fixes the two broken examples and the `start` row, and documents the exit codes. It adds unit guards for the Flow-probed help headings and for help/parser flag parity. It depends on 001-008.

**Parallelism:**

- Wave A: 001, 002, and 003 can run concurrently.
- Wave B: 004, 005, 006, 007, and 008 can run concurrently once their dependencies land. 006 needs only 003, and 007 and 008 need only 001.
- Wave C: 009 runs last.

Several Wave B tasks each add one line to `src/help.sh`, and 006 and 003 both touch the `src/options.sh` prescan. Expect small, mechanical merge conflicts in those hunks, and resolve them by keeping both sides.

### Phase 02: Documentation updates

1. **Update architecture docs** (`001-update-architecture-docs.md`, sonnet-high) reviews `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and `CLAUDE.md` against the landed changes. The known targets are the "Command flow" section (prescan flags, preflight gate verbs), the "Concurrency invariant" section (matcher rules), and the CLAUDE.md conventions on `qecho`, QUIET, and plugin matching.

## What shipped

### Phase 01 — CLI Sanity

1. **Define Exit Code Contract** (`001-define-exit-code-contract.md`, tier `sonnet-med`) — Added AI_SANDBOX_EXIT_* constants (usage 2, precondition 3, reserved 4, not-ready 5) and converted usage/precondition/readiness exit sites in src/; help gains an Exit codes section; 6 new specs; error text unchanged; --test-check, exec passthrough, declined prompts keep existing codes.
   Commit `2bcb54b`, merged at `cd06966f97487458712b4e4115cf1edba0101bed`.

2. **Narrow Host AI Process Matcher** (`002-narrow-host-ai-process-matcher.md`, tier `sonnet-med`) — Replaced pgrep matching in kill_local_ai() and gather_plugin_conflicts() with a shared identity-based awk classifier (_classify_host_ai_processes; argv[0] or first non-option arg for interpreters); added list_host_ai_pids and list_installed_plugin_paths; fixture tests cover must/must-not match cases.
   Commit `b771367`, merged at `8d1fe900d8ad0d3d82ae1e0f6688513472ce78f9`.

3. **Add Version Flag** (`003-add-version-flag.md`, tier `haiku-med`) — Added ai-sandbox --version (reads package.json at runtime via sed; no docker/jq/node needed): recognized in option prescan and post-command scan, short-circuits before docker preflight, passes through for forwarding verbs; factored resolve_script_dir(); tests fixed (fixtures copy utils.sh under bin/ with package.json one level up; quoted traps); make lint clean, full unit file 736 examples 0 failures.
   Commits `18e2f5e`, `c74e979`, merged at `c7fef57599d3c580c082776b2e8b2a92ae7f322b`.

4. **Make Kill Local AI Safe** (`004-make-kill-local-ai-safe.md`, tier `sonnet-med`) — kill-local-ai now lists targets from the shared matcher, prompts on a TTY or refuses with exit 3 without TTY and without -y, supports --dry-run, exits 2 on unknown args, signals only PIDs confirmed up front; output to stderr; new test/unit/kill_local_spec.sh (8 examples).
   Commit `0b3ea52`, merged at `b882a5ba67a65f0830eddd2fa615145129be92f7`.

5. **Run Plugin Preflight On Create And Fix SSH** (`005-run-plugin-preflight-on-create-and-fix-ssh.md`, tier `sonnet-med`) — Added plugin_preflight_applies(cmd, mode) so the host plugin-conflict preflight also runs on create and fix-ssh in mirror mode; refusal banner now goes to stderr with byte-identical text; staged HOME skips the check; 14 predicate cases plus banner/skip unit tests.
   Commit `b41504c`, merged at `3c8cac81851d12638da7ac741970bc5df9edaa5a`.

6. **Add Verbose Flag And Build Notice** (`006-add-verbose-flag-and-build-notice.md`, tier `sonnet-med`) — Added -v/--verbose (prescan + post-verb scan, follows -q pattern), QUIET_REQUESTED flag and a default-on notice() level silenced only by explicit -q; first-build and rebuild messages in ensure_image now use notice; help text and unit tests updated; full unit file 770 examples 0 failures; make lint clean.
   Commit `767ece4`, merged at `f6e09969d8df5f26e8fcb802bdfc66a1c3fbeba5`.

7. **Scope Clean To Instance** (`007-scope-clean-to-instance.md`, tier `sonnet-med`) — `<name> clean` is now scoped to the instance's own image(s) via do_clean_instance_images (skips images in use by other containers, notice to stderr); new `clean --all` is the confirmed global sweep (list+prompt, -y skips, non-TTY without -y refuses exit 3 before any teardown); --all parsed after command word, usage error (exit 2) for other commands; do_clean_images() unchanged.
   Commit `b4e0bb0`, merged at `d57d9852f2636e155daa8c85bf289a3fcd949145`.

8. **Add Prerequisites Preflight** (`008-add-prerequisites-preflight.md`, tier `sonnet-med`) — Added require_tools/require_compose_v2 and a host-tool preflight block in src/index.sh: missing docker/jq/node gives one actionable stderr error and exit 3; missing Compose v2 has its own message; help/--help stay ungated; 9 unit examples, full unit file 739 examples 0 failures.
   Commit `79f4428`, merged at `6a49bf3bb86624d532656c238c17611297317431`.

9. **Reconcile README And Help** (`009-reconcile-readme-and-help.md`, tier `sonnet-med`) — README CLI reference, Flags (placement rule + per-verb applicability) and new Exit codes section now match src/options.sh and tasks 001-008 as landed; the two broken README examples fixed to `enter <flag>`; help.sh gained shared Config options block, stop rewording, missing items; new test/unit/help_parity_spec.sh guards Flow heading lines and long-flag parity; full unit file 770 examples 0 failures.
   Commit `179b10b`, merged at `571ca1856b78f836e31ed934194cb1815501bd93`.

### Phase 02 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Updated docs/architecture.md (command flow, host-tool/Docker preflight, exit-code and output-level sections, instance-scoped clean and clean --all, identity-based matcher and kill-local-ai behavior, --test-check gate, qualified declined-confirm exit 1) and CLAUDE.md conventions (notice/-v/QUIET_REQUESTED, AI_SANDBOX_EXIT_* constants, interactive kill-local-ai); links verified; docs only.
   Commit `d927cd9`, merged at `08c4d5e0de003e816c32e8bda3bdc72efb58f2c2`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

_No findings closed in this plan's `plan/findings.yaml`._

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — CLI Sanity

- [x] [001-define-exit-code-contract.md](./phase-01-cli-sanity/001-define-exit-code-contract.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-001` · commit `2bcb54b` · merge `cd06966f97487458712b4e4115cf1edba0101bed`
- [x] [002-narrow-host-ai-process-matcher.md](./phase-01-cli-sanity/002-narrow-host-ai-process-matcher.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-002` · commit `b771367` · merge `8d1fe900d8ad0d3d82ae1e0f6688513472ce78f9`
- [x] [003-add-version-flag.md](./phase-01-cli-sanity/003-add-version-flag.md) — tier `haiku-med` · branch `plan/cli-sanity-01-003` · commit `18e2f5e c74e979` · merge `c7fef57599d3c580c082776b2e8b2a92ae7f322b`
- [x] [004-make-kill-local-ai-safe.md](./phase-01-cli-sanity/004-make-kill-local-ai-safe.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-004` · commit `0b3ea52` · merge `b882a5ba67a65f0830eddd2fa615145129be92f7`
- [x] [005-run-plugin-preflight-on-create-and-fix-ssh.md](./phase-01-cli-sanity/005-run-plugin-preflight-on-create-and-fix-ssh.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-005` · commit `b41504c` · merge `3c8cac81851d12638da7ac741970bc5df9edaa5a`
- [x] [006-add-verbose-flag-and-build-notice.md](./phase-01-cli-sanity/006-add-verbose-flag-and-build-notice.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-006` · commit `767ece4` · merge `f6e09969d8df5f26e8fcb802bdfc66a1c3fbeba5`
- [x] [007-scope-clean-to-instance.md](./phase-01-cli-sanity/007-scope-clean-to-instance.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-007` · commit `b4e0bb0` · merge `d57d9852f2636e155daa8c85bf289a3fcd949145`
- [x] [008-add-prerequisites-preflight.md](./phase-01-cli-sanity/008-add-prerequisites-preflight.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-008` · commit `79f4428` · merge `6a49bf3bb86624d532656c238c17611297317431`
- [x] [009-reconcile-readme-and-help.md](./phase-01-cli-sanity/009-reconcile-readme-and-help.md) — tier `sonnet-med` · branch `plan/cli-sanity-01-009` · commit `179b10b` · merge `571ca1856b78f836e31ed934194cb1815501bd93`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/cli-sanity-02-001` · commit `d927cd9` · merge `08c4d5e0de003e816c32e8bda3bdc72efb58f2c2`
