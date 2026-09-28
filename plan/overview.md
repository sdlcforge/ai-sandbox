# CLI Sanity

## Purpose and scope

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

## Current status

Planning is complete, and execution starts at Phase 01, task 001. There are no preconditions beyond a clean working branch at `d60f78f` or later. Integration and destructive test runs need Docker and an interactive terminal, so no task requires them.

## Overview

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
