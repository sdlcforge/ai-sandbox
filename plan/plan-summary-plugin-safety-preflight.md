# Plan Summary: plugin-safety-preflight

## What was planned and why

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

## What shipped

### Phase 01 — Capability-Based Plugin Safety Preflight

1. **Build Capability Classifier For Loaded Plugins, MCP Servers And Hooks** (`001-capability-classifier.md`, tier `sonnet-med`) — Added src/plugin-safety.sh with classify_loaded_ai_extensions and helpers per design note (scan sources, precedence, ids, class rules, allow/deny with official-marketplace verification, shared-path derivation, TSV output) plus plugin_worker_matches helper (reads PID COMMAND on stdin, excludes no PIDs; task 003 must do self/parent filtering) and a 40-example spec. Shared ~/.config uses fixed $HOME/.config, not XDG_CONFIG_HOME. Lint clean; 993 unit examples, 0 failures.
   Commit `028829d57edb1b97962c826d37801c9c058841f1`, merged at `15201341a56b636b9c0219c4e705a67f30c2745c`.

2. **Add Allow-Plugin Flag And Persisted Acknowledgements** (`002-allow-plugin-acknowledgements.md`, tier `sonnet-high`) — Added --allow-plugin parsing, is_valid_plugin_ack_id validator and acknowledgement store functions; removed --force from options, help and unit tests. Two post-command --force positions (after a non-forwarding verb, after the created name) are not parse errors because the parser passes unknown post-command flags through as ARGS; --force before the name/noun exits 2. --allow-plugin does not set CONFIG_FLAGS_PROVIDED. build, lint, 1035 unit examples pass.
   Commit `cd7b21e7bb8f9ba3d4d5990916f9d83acbed673f`, merged at `0d546a62614c636975c3fbecc8da8ceff5f26f13`.

3. **Replace Process Check With Capability-Based Preflight Decision** (`003-rewire-preflight-decision.md`, tier `sonnet-high`) — Replaced host-process refusal with check_plugin_safety per the decision matrix: refuses (exit 3) only for a denylisted item with a live host writer; warns for denied or unacknowledged unknown items; honours ack store and --allow-plugin. detail --test-check shares the refusal condition via plugin_safety_would_refuse. Removed check_host_plugin_conflicts and has_plugin_conflicts; updated stale references. Unit suite green (1053 examples, 0 failures); instances create not exercised end to end.
   Commit `e7b4c49896d9f06ac98a7ea376ca19eeb1d238f3`, merged at `35bebbd828d541f3ecbb046138e3735e34b110fa`.

4. **Update README And CLAUDE.md For The New Preflight** (`004-update-user-docs.md`, tier `sonnet-low`) — Updated README and CLAUDE.md for the capability-based preflight: --force removed everywhere, --allow-plugin row added, exit code 3 wording updated, Concurrency invariant section rewritten (shared paths, four classes, ack store path, denylist refusal, AI_SANDBOX_SKIP_PLUGIN_CHECK=1 bypass, accepted-risk statement). Class wording and --clean behavior taken from the design note, not verified against code.
   Commit `8eb156eea3ab5a3f0aee4fca99d7410a7c1c9a43`, merged at `59ff4adb5df94ab3360a8c8c68ec220f1ce0658e`.

### Phase 02 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Rewrote architecture.md Concurrency invariant around shared-state paths, decision matrix, ack store and accepted risk; removed --force mentions; updated --test-check docs (plugin_safety_would_refuse); profiles-spec plugins note; next-steps.md preflight description. Grep checks pass.
   Commit `d172117d7dd1d55aabd541d28f3e432c3cee8358`, merged at `55955e8ab4725d8f0a945f32c014031119336d82`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

_No findings closed in this plan's `plan/findings.yaml`._

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Capability-Based Plugin Safety Preflight

- [x] [001-capability-classifier.md](./phase-01-capability-preflight/001-capability-classifier.md) — tier `sonnet-med` · branch `plan/plugin-safety-preflight-01-001` · commit `028829d57edb1b97962c826d37801c9c058841f1` · merge `15201341a56b636b9c0219c4e705a67f30c2745c`
- [x] [002-allow-plugin-acknowledgements.md](./phase-01-capability-preflight/002-allow-plugin-acknowledgements.md) — tier `sonnet-high` · branch `plan/plugin-safety-preflight-01-002` · commit `cd7b21e7bb8f9ba3d4d5990916f9d83acbed673f` · merge `0d546a62614c636975c3fbecc8da8ceff5f26f13`
- [x] [003-rewire-preflight-decision.md](./phase-01-capability-preflight/003-rewire-preflight-decision.md) — tier `sonnet-high` · branch `plan/plugin-safety-preflight-01-003` · commit `e7b4c49896d9f06ac98a7ea376ca19eeb1d238f3` · merge `35bebbd828d541f3ecbb046138e3735e34b110fa`
- [x] [004-update-user-docs.md](./phase-01-capability-preflight/004-update-user-docs.md) — tier `sonnet-low` · branch `plan/plugin-safety-preflight-01-004` · commit `8eb156eea3ab5a3f0aee4fca99d7410a7c1c9a43` · merge `59ff4adb5df94ab3360a8c8c68ec220f1ce0658e`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/plugin-safety-preflight-02-001` · commit `d172117d7dd1d55aabd541d28f3e432c3cee8358` · merge `55955e8ab4725d8f0a945f32c014031119336d82`
