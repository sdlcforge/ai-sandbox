# Plugin Safety Preflight

## Purpose and scope

This plan replaces the mirror-mode plugin-conflict preflight's "is a host claude or plugin worker running" process check with capability-based introspection of what the sandbox will load: plugins, standalone MCP servers, and hooks. It implements followup 1o23 and supersedes followup fUDV (both in `plan/followups.yaml`).

The preflight gates `start`, `enter`, `up`, `instances create` and `fix-ssh` in mirror mode. That gating stays as it is. This plan changes what the preflight checks, and what it says and does.

In scope:

- Manifest-based capability classification. Declarative-only plugins (skills, commands, agents) are safe. Plugins with hooks, MCP or LSP servers, or `bin/` are unknown. Standalone MCP servers and hooks are unknown. The scan covers user, project and local settings, `~/.claude.json`, and `$PWD/.mcp.json`.
- A small allowlist (`plugin@marketplace` keys) (flow plus verifiable official plugins) and denylist (exactly `claude-mem@thedotmack`, matched on plugin and marketplace) that override the classification.
- Unknown items produce a warning, not a refusal. The warning lists the safe items, the unknown items, and the concrete risk to shared state. A per-item acknowledgement is persisted (auto-saved) with `--allow-plugin <id>`. The blanket `--force` flag is removed outright (the project is unreleased, so no deprecation alias); `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` stays as the one whole-preflight bypass.
- Claude's own session and history files, and other `~/.claude`-style shared text files in mirror mode, are an accepted, documented risk (worst case lost writes). No check is added for them.
- Hard refusal only when a denylisted item is loaded **and** a live host writer exists.
- The check reports the real trigger: which state paths are shared with the host in mirror mode. [Mirror mode shared state](./notes/mirror-mode-shared-state.md) records the investigation.
- Unit tests in the existing ShellSpec `test/unit/` style, `--help` text, and README, CLAUDE.md, architecture and spec updates.

Out of scope:

- Editing Flow. The Flow sandbox-mode classifier does not check `instances create` refusal output (see fUDV). That is a cross-repo followup handed to the manager.
- The Flow guard audit across the VM boundary (Flow followup beAJ).
- `kill-local-ai` and the host-process matcher's matching rules. Both stay unchanged.
- Symmetric enforcement (starting host claude while a sandbox runs).

## Current status

Phase 01 begins first. No preconditions beyond the main checkout's current `src/plugin-conflicts.sh` and `test/unit/plugin_preflight_spec.sh`. Planning resolved the shared-state question (item 5 of the request) from source; see [mirror mode shared state](./notes/mirror-mode-shared-state.md).

## Overview

[Preflight design](./notes/preflight-design.md) is the binding contract for every task. It defines item ids, classification rules, the allowlist and denylist, the acknowledgement store, the `--force` removal, the accepted-risk record, and the decision matrix.

Success criteria:

- With only declarative or allowlisted items loaded, a mirror-mode `instances create` succeeds silently even while a host `claude` is running. This covers the fUDV scenario.
- Unknown items produce a stderr warning with the safe list, the unknown list, capabilities, shared paths, and the risk sentence. The command proceeds. After `--allow-plugin <id>`, later runs do not warn about that id.
- A loaded `claude-mem@thedotmack` plus a live host claude or claude-mem worker is refused with exit 3. Without a live writer, the command warns and proceeds.
- `--force` no longer exists: a bare `--force` fails as an unknown option, and `grep` finds no `--force` (other than `--force-recreate`) in `src/`, `test/`, `README.md` or `docs/`.
- `detail --test-check` exits 1 only when the preflight would refuse.
- `make lint` and `make test.unit` pass.

### Phase 01: capability-based plugin safety preflight

The tasks run in sequence. Each one builds on the previous task's functions in the same files.

1. `001-capability-classifier` (sonnet-med): new `src/plugin-safety.sh` with the scan and classifier (`classify_loaded_ai_extensions`), the allowlist and denylist, shared-path derivation, and a unit spec with fixtures.
2. `002-allow-plugin-acknowledgements` (sonnet-med): `--allow-plugin` parsing, the acknowledgement store read and write, removal of `--force` (parsing, help, comments and every test that uses it, so a bare `--force` becomes an unknown-option error), help text, and parse tests. Depends on 001 (same module, id syntax).
3. `003-rewire-preflight-decision` (sonnet-high): replaces `check_host_plugin_conflicts` with the decision matrix and moves `detail --test-check` to the same semantics. Updates `test/unit/plugin_preflight_spec.sh`. Depends on 001 and 002.
4. `004-update-user-docs` (sonnet-low): README (flags table with `--force` removed, concurrency invariant section including the accepted risk, exit codes) and CLAUDE.md. Depends on 003 for final wording.

### Phase 02: documentation updates

1. `001-update-architecture-docs` (sonnet-high): `docs/architecture.md` (preflight phase step, concurrency invariant section, mount-aware `--test-check`) and `docs/ai-sandbox-profiles-spec.md` (the plugin-name matching reference), with the accepted-risk statement and the `--force` removal recorded.
