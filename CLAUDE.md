# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

`ai-sandbox` is a macOS-first bash CLI that wraps `docker compose` to run Claude Code (and other agents) in an isolated Ubuntu container. The container mirrors the host's identity (SSH keys, git config, `~/.claude`, `~/.config`) and enforces an iptables-based allow-list to GitHub and Anthropic APIs.

## Architecture

Read [`docs/architecture.md`](docs/architecture.md) for the full picture. The short version:

- Sources live in `src/`; `@liquid-labs/bash-rollup` bundles them into `bin/ai-sandbox.sh`. **Never edit the rollup output directly.** `bin/ai-sandbox.sh` is gitignored/untracked, so regenerating it via `make build` will not show up in `git diff --stat` or `git status`.
- `src/index.sh` is the entry point and drives a sequence of explicit phases (parse options → preflights → flag validation → compose-file assembly → dispatch). Each module owns one phase.
- Each unique build-flag combo produces its own `ai-sandbox:<variant>` image; `is_build_stale` compares a content hash of the build inputs against the `ai.sandbox.build-inputs-hash` label baked onto the image at build time — no marker file, and no reliance on the image's own `docker inspect .Created` timestamp (a cache-hit rebuild never bumps `.Created`, so a timestamp comparison used to re-trigger "stale" forever after the first drift).
- `__SOURCED__=1` guard in `index.sh` lets tests include the rolled-up script as a library.
- Makefiles under `make/` are **generated** by `@sdlcforge/gen-make`; each fragment carries a "Do not edit manually" header.

## Build, lint, test

```bash
make build          # roll src/ into bin/ai-sandbox.sh
make lint           # shellcheck across src/, docker/, test/
make test           # unit + integration
make test.unit
make test.integration   # gated by `detail --test-check`
make qa             # lint + tests

shellspec test/unit/ai_sandbox_spec.sh             # one spec file
shellspec test/unit/ai_sandbox_spec.sh --example '*pattern*' # one example
```

`package.json` scripts proxy to `make` targets — note the typo `test.intgeration`; use the Makefile target directly.

`make test.integration` runs `./bin/ai-sandbox.sh detail --test-check` first. If the plugin safety preflight would refuse (a denylisted plugin with a live host writer), it prints `Preflight checks failed; test not run.` and exits. Clear with `ai-sandbox kill-local-ai` or set `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` to bypass. In the common case, `make test.integration` first stages an isolated `HOME` (`test/integration/support/stage-home.sh`), so the preflight normally passes regardless of a live host `claude` session — see `docs/architecture.md`'s "Mount-aware `--test-check`" section for the mechanism.

`make qa` is not a reliable single pass/fail gate: `make` halts at the first failing prerequisite before reaching `lint`/`test.unit`, so a lint failure hides whatever `test.unit` would have reported. Run `make lint` and `make test.unit` (and, where relevant, targeted `make test.integration`/`shellspec` invocations) as separate invocations when validating a change, rather than relying on `make qa`'s exit code alone.

`test/integration/clean_container_spec.sh` needs a genuine interactive terminal with real host Keychain access — its credential-injection assertions cannot be positively validated from a dispatched coding-agent's `Bash`-tool session, since that session's permission classifier denies the direct Keychain reads `ensure_clean_slate_credentials()` (`src/credentials.sh`) needs. A failure of just this file from an agent session is expected, not necessarily a regression.

## Conventions

- Edit `src/` modules, not `bin/ai-sandbox.sh`. Run `make build` after edits.
- Shellcheck must pass. When disabling a check, include an inline reason comment.
- `qecho` respects `QUIET` (`-v`/`--verbose` sets `QUIET=0`; the default is `QUIET=1` except for `detail`) — use it for informational output, plain `echo`/`printf` for errors and output that must always show. `notice()` is the middle tier for things a user must not be left in the dark about (e.g. the first-build notice): it prints by default and under `-v`, and is silenced only by an explicit `-q`/`--quiet` (`QUIET_REQUESTED=1`). Use `QUIET_REQUESTED`, not `QUIET`, to tell "asked for quiet" from "quiet by default".
- Exit codes use the `AI_SANDBOX_EXIT_*` constants in `src/utils.sh`, not bare numbers: `FAILURE`=1, `USAGE`=2 (bad/misplaced flag, bad value or name), `PRECONDITION`=3 (missing host tool, Docker down, denylisted plugin with a live host writer, destructive command refused without a TTY or `-y`), `NOT_RUNNING`=4 (reserved, not emitted yet), `NOT_READY`=5 (container failed to become ready). `detail --test-check` (0/1) and forwarded commands' own statuses are unchanged.
- The plugin capability classifier and the allowlist/denylist live in `src/plugin-safety.sh`. Every list entry needs a rationale comment, and the lists are overrides, not substitutes for manifest inspection. Capability markers are `hooks`, `mcp`, `lsp`, `bin`, and `other` (an unrecognised top-level `plugin.json` key, so it fails toward `unknown`). Acknowledgements in `allowed-plugins` are bound: `<id> <name@marketplace> <caps>` matches only while key and capabilities are unchanged; legacy bare-id lines still match by id.
- `kill-local-ai` is interactive: it lists the targets and asks for confirmation, so non-interactive callers (scripts, agents, CI) must pass `-y`, or it exits 3; `--dry-run` only lists.
- `detail` defaults to verbose (`QUIET=0`) but goes silent under `--json` or `--test-check`.
- Host AI-process matching (`plugin-conflicts.sh`, shared by the preflight, `detail`, and `kill-local-ai`) is deliberately strict: it classifies a process by its *program identity* only -- argv[0], or the first non-option argument when argv[0] is a script interpreter (`node`, `bun`, `python*`, `sh`/`bash`/`zsh`, ...) -- never by arbitrary argv tokens. A claude process has identity basename exactly `claude`; a plugin worker's identity lies under `~/.claude/plugins/` or a recorded `installPath`, or (for a denied plugin only) its marketplace checkout or `plugins/data/<name>-<marketplace>` directory, or its basename equals an installed plugin name. This avoids false positives such as a shell whose argv merely contains a `/flow/` path segment or an env var like `CURSOR_WORKSPACE_LABEL=github-toolkit` matching a `github` plugin. Preserve this when extending the check; do not loosen it to substring or any-token matching.
- **Never use `git stash` inside a task worktree.** This repo routinely runs many concurrent `git worktree`s sharing one `.git` directory (e.g. Flow-managed task-agent dispatch). `git stash` operates on a single repo-wide `refs/stash`, not per-worktree, so a `stash`/`pop` in one worktree can silently apply — or be overwritten by — a *different*, concurrently-running worktree's uncommitted WIP. Use direct file Read/Write-based content swaps, or a worktree-local mechanism (e.g. a scratch commit + `reset`), instead.
