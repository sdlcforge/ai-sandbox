# Narrow Host AI Process Matcher

## Purpose and scope

Replace the host-process matching duplicated between `kill_local_ai()` (`src/kill-local.sh`) and `gather_plugin_conflicts()` (`src/plugin-conflicts.sh`) with one shared, narrower matcher. After the change, unrelated processes stop being flagged, such as shells whose argv merely contains a path segment named like an installed plugin (for example `/flow/`). This is the matcher half of audit findings H7 and H8. It feeds `kill-local-ai`, the plugin-conflict preflight, and `detail`'s "Runnable" and `--test-check` output. This is a standard implementation task. Don't change `kill-local-ai`'s confirmation or output UX (task 004) or the preflight's gating (task 005).

## Requirements

1. **One matcher, used everywhere.** Add a single shared implementation in `src/plugin-conflicts.sh` that both `gather_plugin_conflicts()` and `kill_local_ai()` use. `src/kill-local.sh` must no longer carry its own `pgrep` patterns.
2. **Testable core.** Split process enumeration from classification. Enumerate with `ps -axo pid=,command=` or an equivalent that yields `PID COMMAND` lines. The classifier reads those lines on stdin and takes its inputs as arguments or variables: the plugin-cache directory, the installed plugin names, and the plugin install paths. It must be unit-testable without real processes. Exclude the current process and its parent, as today.
3. **Classification rules.** A process's *program identity* is its argv[0]. When argv[0]'s basename is a script interpreter (at least `node`, `bun`, `deno`, `python`, `python3`, `python3.N`, `sh`, `bash`, `zsh`), the identity is instead the first argument that is not an option. A shell invoked with `-c` has no script, so its identity stays the shell. A process is a **claude** process when its program identity's basename is exactly `claude`. It is a **plugin worker** when its program identity:
   - lies under `${HOME}/.claude/plugins/`, or
   - lies under any `installPath` recorded in `${HOME}/.claude/plugins/installed_plugins.json` (these can sit outside `~/.claude`), or
   - has a basename exactly equal to an installed plugin name.

   Nothing else in the command line is matched: not later argv tokens, cwd-like paths, or env-like tokens.
4. **Output compatibility.** `_PLUGIN_CONFLICTS_CLAUDE` and `_PLUGIN_CONFLICTS_WORKERS` keep today's shape (newline-separated `PID COMMAND` lines, with claude processes and workers kept separate), so `do_status()`'s text and `--json` rendering and `check_host_plugin_conflicts()` keep working unchanged. `kill_local_ai()` keeps its current kill loop and messages for now, but gets its PID set from the shared matcher.
5. **Installed-plugin data.** Extend `list_installed_plugins()` (`src/utils.sh`) or add a sibling helper to also yield install paths, using `jq` as the existing helper does. When the manifest is missing, the plugin-worker rules degrade to the `~/.claude/plugins/` prefix rule alone.
6. **Unit tests.** Add a classifier `Describe` block to `test/unit/plugin_preflight_spec.sh` with fixture lines. Use a temporary `HOME` as that file already does.
   - These must match: `claude`, `/usr/local/bin/claude --agent flow-manager`, `node /Users/u/.npm-global/bin/claude`, `node $HOME/.claude/plugins/cache/thedotmack/claude-mem/1.0.0/worker.js`, `bun $HOME/.claude/plugins/cache/x/y/server.ts`, `python3 $HOME/.claude/plugins/cache/foo/hooks/h.py`, a binary under a recorded out-of-`~/.claude` `installPath`, and `$HOME/.claude/plugins/cache/sdlcforge/flow/1.0.0/bin/flow-mcp serve`.
   - These must not match: `bash /Users/u/playground/sdlcforge/flow/worktrees/x/run.sh`, `bash -c 'cd /Users/u/playground/sdlcforge/flow && make'`, `/bin/zsh -l /Users/u/flow/x`, `bun test /Users/u/playground/flow/test`, `vim /tmp/claude`, `grep claude notes.txt`, and `env CURSOR_WORKSPACE_LABEL=github-toolkit foo` with `github` installed.
7. Update the `CLAUDE.md` conventions bullet on plugin-name matching so it describes the new rule: program identity only, never arbitrary argv tokens. Keep its warning about not loosening the match.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/plugin_preflight_spec.sh` passes in full. The file is small.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'do_status'` passes, which confirms the conflict rendering is unchanged.
- `grep -n 'pgrep' src/kill-local.sh` returns nothing.
- A manual check on a host running Claude Code sessions: `./bin/ai-sandbox.sh detail` lists `claude` processes and plugin workers but no plain shell or `bun test` processes whose only link is a `/flow/` path segment. Record what you observed in the task report.
- `git diff --name-only -- . ':!plan'` lists only `src/`, `test/`, and `CLAUDE.md`.

## Assumptions

- The audit observed the `flow-mcp` workers running from `~/.claude/plugins/cache/...`. A Flow MCP worker launched from a local-directory marketplace is caught through its recorded `installPath`. If it has no recorded `installPath`, it is no longer flagged, which is acceptable: Flow's MCP holds no shared host state (audit M16).

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): H7 and H8 evidence.
- `docs/architecture.md`, "Concurrency invariant (why plugin detection is strict about matching)". It is updated in the doc-updates phase, not here.
- `src/status.sh` `do_status()`, which consumes `_PLUGIN_CONFLICTS_*`.

## Checkpoint hints

- After adding the shared classifier and enumeration in `src/plugin-conflicts.sh`.
- After rewiring `src/kill-local.sh` and `gather_plugin_conflicts()`.
- After adding the unit fixtures and updating `CLAUDE.md`.

## Status

- Outcome: succeeded (2026-09-28).
- Validation: `make build` and `make lint` pass; `shellspec test/unit/plugin_preflight_spec.sh` 30 examples, 0 failures; `shellspec test/unit/ai_sandbox_spec.sh -e 'do_status'` ran 724 examples, 0 failures; `grep -n pgrep src/kill-local.sh` empty; diff limited to `src/`, `test/`, `CLAUDE.md`.
- Manual `./bin/ai-sandbox.sh detail`: listed `claude --agent flow-manager` processes (plus one `bash .../flow-test-XXXX/bin/claude` stub whose identity basename is `claude`); no plain shells or `bun test` runs flagged.
- Changes: `src/plugin-conflicts.sh` (`_enumerate_host_processes`, `_classify_host_ai_processes`, `gather_plugin_conflicts`, `list_host_ai_pids`), `src/kill-local.sh`, `src/utils.sh` (`list_installed_plugin_paths`), `test/unit/plugin_preflight_spec.sh`, `CLAUDE.md`.
