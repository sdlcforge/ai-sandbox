# Update Architecture Docs

## Purpose and scope

Update the architecture and spec docs to reflect this plan's changes: the capability-based plugin safety preflight, the new `src/plugin-safety.sh` module, the `--allow-plugin` acknowledgement store, and the changed `detail --test-check` semantics. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- These implementation task docs surfaced the architectural implications (paths relative to the plan worktree):
  - `plan/phase-01-capability-preflight/001-capability-classifier.md`: new `src/plugin-safety.sh` subsystem; manifest and settings scan.
  - `plan/phase-01-capability-preflight/002-allow-plugin-acknowledgements.md`: new CLI option and persisted store under `~/.config/ai-sandbox/`.
  - `plan/phase-01-capability-preflight/003-rewire-preflight-decision.md`: changed preflight semantics and `detail --test-check` semantics.
- Files to review:
  - `docs/architecture.md`, specifically:
    - the numbered pipeline step "Plugin-conflict preflight" (around line 127),
    - the module list or overview wherever `plugin-conflicts.sh` is described (add `plugin-safety.sh`),
    - "Concurrency invariant (why plugin detection is strict about matching)" (around line 250). Rewrite it around shared-state paths and the decision matrix, and keep the strict process-matching rationale for the live-writer and `kill-local-ai` use,
    - "Status as both human and machine interface" and "Mount-aware `--test-check`" (around line 2120),
    - every mention of `--force`: line 74 (the recognized pre-command flags list), line 79 (`mybox delete --force` example) and line 2133 ("honors `AI_SANDBOX_SKIP_PLUGIN_CHECK` / `--force`"). Remove `--force` from all three (the flag is removed entirely, no deprecation note); line 2133 keeps `AI_SANDBOX_SKIP_PLUGIN_CHECK` as the sole whole-preflight bypass. Also state that `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` is the single bypass wherever the preflight step (line 130) describes bypasses,
    - the concurrency invariant rewrite must record, explicitly, the **accepted risk**: Claude's own session and history files and other `~/.claude`-style shared text files are shared read-write in mirror mode, and the worst case is lost writes (plain text cannot be corrupted into an unusable state). The preflight has no check for it. Databases and SQLite-like state (denylisted or unknown stateful plugins) are the corruption risk the preflight addresses. Also state that the V1 denylist entry is exactly `claude-mem@thedotmack`, matched on plugin and marketplace.
  - `docs/ai-sandbox-profiles-spec.md` (the spec, found by the `docs/*-spec.md` glob): the plugin-name matching sentence around line 167 ("consistent with the existing plugin-conflict preflight"). Also note that profile-declared plugins take part in the safety scan.
- role_doc: `plugins/flow/roles/architect-backend.md`
- Task-procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`

## Validation

- Every section listed above has been reviewed, and is either updated or explicitly confirmed accurate in the report.
- `grep -n 'plugin-safety' docs/architecture.md` finds the new module.
- `grep -n 'refuses to start the container when it detects host-side' docs/architecture.md` returns no hits.
- `grep -nE -e '--force($|[^-r])' docs/architecture.md docs/ai-sandbox-profiles-spec.md` returns no hits (`--force-recreate` is unrelated).
- `grep -n 'accepted' docs/architecture.md` finds the accepted-risk statement.
- Only `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` changed (excluding `plan/`).

## Status

Outcome: succeeded (2026-09-28). Updated `docs/architecture.md` (pre-command flag list and `--force` example, pipeline step 5, rewritten Concurrency invariant with decision matrix, acknowledgement store, and accepted-risk statement, `detail` modes, `--test-check` semantics and bypass), `docs/ai-sandbox-profiles-spec.md` (`plugins` matching sentence and profile-plugins-in-scan note), and `docs/next-steps.md` (stale preflight description, added at the manager's request). All Validation greps pass.
