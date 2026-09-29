# Plugin Safety Followups

## Purpose and scope

This plan resolves five followups left by the plugin-safety-preflight plan (`plan/plan-summary-plugin-safety-preflight.md`). All of them concern the capability-based plugin safety preflight in `src/plugin-safety.sh`, its CLI surface in `src/options.sh`, and its call site in `src/index.sh`.

| Followup | Summary | Priority |
|---|---|---|
| eOJk | The denied-plugin live-writer match may miss workers. Fail-open scan gaps: a malformed settings file, and project settings read from `$PWD` only. | medium |
| rmXZ | Preflight allow/ack hardening, five sub-items. | low |
| mp7a | Reduce jq spawns. Confirm the intent of counting the ancestor `claude`. | low |
| jVMS | `record_plugin_acknowledgements` reports success on write failure. | low |
| lsji | Unknown post-verb flags, e.g. the removed `--force`, are silently ignored. | low |

Followup 0AXi does not exist and is ignored.

### What must change

1. **Live-writer matching (eOJk).** `plugin_worker_matches()` must recognise a denied plugin's worker when it runs from the plugin's marketplace checkout (`~/.claude/plugins/marketplaces/<mkt>/...`) or its data dir (`~/.claude/plugins/data/<name>-<mkt>`), not only from `installPath` or `cache/*/<name>`. [Claude-mem worker location](./notes/claude-mem-worker-location.md) records the empirical evidence: the `claude-mem` worker is a detached `bun` daemon that has run from `~/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs`, a path the current matcher misses. The cache glob stays unscoped on purpose, and a comment says so.
2. **Fail-open scan gaps (eOJk).** A settings file that fails to parse must produce a warning saying the plugin scan was incomplete. This stays warning-only. Project and local settings resolution must mirror how Claude Code resolves them, which the implementing task confirms first.
3. **Ancestor claude (mp7a).** Counting any non-self, non-parent host `claude`, including one that invoked ai-sandbox, as a live writer is confirmed as intended. It gets a comment and a pinning spec.
4. **Allow/ack hardening (rmXZ).** Five items:
   - (1) allowlist verification: `flow@sdlcforge` stays allowlisted by key only, with its rationale documented (user answer a). Allowlist entries also need a well-shaped `installPath`.
   - (2) unrecognised manifest keys classify `unknown`.
   - (3) acknowledgements are bound to `name@marketplace` plus capabilities (user answer b), and legacy bare lines still match. A relative `XDG_CONFIG_HOME` is ignored.
   - (4) a bare profile name equal to a denylisted name classifies `denied`.
   - (5) a notice appears when `--allow-plugin` is given but not recorded.
5. **Acknowledgement write failure (jVMS).** Success is printed only after the store write succeeds. Otherwise the preflight warns and continues.
6. **Removed `--force` (lsji).** The exact token `--force` is rejected with a usage error when it appears in ai-sandbox's own option space. Tokens past the passthrough boundary, such as `mybox logs -f`, stay opaque.
7. **jq spawn reduction (mp7a).** Behaviour-preserving reductions run last, with before and after timings recorded.

[Planner decisions](./notes/planner-decisions.md) gives the rationale for every decided item.

### What must not change

- Every change to allow/ack/classification is **warning-suppression-only**, except the denied-plugin live-writer refusal. A denied item can never be acknowledged, and nothing here adds a new refusal path except that the refusal now sees more denied-plugin workers.
- Host-process matching stays strict and based on program identity (`CLAUDE.md`, "Host AI-process matching"). No substring or any-token matching.
- The docker compose passthrough boundary in `parse_options()` is untouched.
- `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` remains the only whole-preflight bypass.
- Existing specs keep passing. The exception is an example that pins behaviour a task deliberately changes. Such an example is updated in the same task, and the change is called out in the task report. Known cases: the two `--force` opaque-token examples in `test/unit/ai_sandbox_spec.sh`, and possibly the exact-equal parse-warning example in `test/unit/plugin_safety_spec.sh`, although the preferred design avoids touching it.

### Success criteria

- A denied plugin's worker running from its marketplace checkout or data dir counts as a live writer, and a spec with fixture process lines proves it.
- A malformed settings file yields a scan-incomplete warning, and the command still proceeds.
- The rmXZ, jVMS, and lsji behaviours above are each pinned by unit examples.
- `make lint` and `make test.unit` pass, each run as a separate invocation. Targeted runs use `shellspec <file> --example '*pattern*'`, not `-e`.

### Constraints

- ShellSpec. Full suites are slow, so tasks iterate with targeted `--example '*pattern*'` runs and run `make test.unit` once at the end.
- Edit `src/`, never `bin/ai-sandbox.sh`. Run `make build` after edits.
- Sequencing: most of the work edits `src/plugin-safety.sh`, so those tasks run in sequence. Only the `src/options.sh` (lsji) and `src/index.sh` (rmXZ(5)) tasks are parallel-eligible.

## Current status

Planning is complete. The user answered both decisions:

- [allowlist verification](./notes/allowlist-verification-decision.md): answer (a).
- [acknowledgement scoping](./notes/ack-scoping-decision.md): answer (b).

The user also approved the mp7a (ancestor claude) and lsji (`--force`) decisions. Execution starts with phase 01. It has no preconditions beyond a clean working branch.

## Overview

### Phase 01: plugin safety followup hardening

[Phase 01 summary](./phases/plugin-safety-hardening.md). [Planner decisions](./notes/planner-decisions.md) has the rationale.

Sequential chain on `src/plugin-safety.sh`. Each task depends on the one before:

1. `001-widen-denied-writer-matching` (sonnet-med). eOJk matching and mp7a ancestor claude. Widens `plugin_worker_matches()` to the marketplace checkout and data dir, comments the unscoped cache glob, and pins the ancestor-claude intent.
2. `002-close-scan-fail-open-gaps` (sonnet-med). eOJk fail-open gaps. Adds a warning-only scan-incomplete notice, and resolves project settings the way Claude Code does.
3. `003-harden-classifier-lists` (sonnet-med). rmXZ (1), (2), and (4). Documents the `flow@sdlcforge` key-only entry, adds the `installPath` shape check, adds the `other` capability for unrecognised manifest keys, and classifies bare denylisted profile names as `denied`.
4. `004-bind-acknowledgements` (sonnet-high). rmXZ (3), rmXZ (5) early returns, and jVMS. Adds bound acknowledgements with an opt-in classifier key column, write-failure handling, absolute-only XDG, and the early-return notice.
5. `007-reduce-preflight-jq-spawns` (sonnet-med). mp7a efficiency. Behaviour-preserving jq reduction, measured before and after. Runs after 004.

Parallel-eligible with the chain and with each other:

- `005-notice-ignored-allow-plugin` (haiku-med). rmXZ (5), verb and mode. Adds a notice in `src/index.sh` only.
- `006-reject-removed-force-token` (haiku-med). lsji. Adds a `--force` usage error in `src/options.sh` before the passthrough boundary, and updates the two specs that pinned the old behaviour.

Last:

- `008-update-user-docs` (sonnet-low). Updates README, CLAUDE.md, and help text if needed. Depends on 001 to 007.

### Phase 02: documentation updates

- `001-update-architecture-docs` (sonnet-high). Updates `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and `docs/next-steps.md` for the phase 01 behaviour changes.
