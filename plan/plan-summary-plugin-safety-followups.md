# Plan Summary: plugin-safety-followups

## What was planned and why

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

## What shipped

### Phase 01 — Plugin Safety Followup Hardening

1. **Widen Denied-Plugin Live-Writer Matching** (`001-widen-denied-writer-matching.md`, tier `sonnet-med`) — Widened plugin_worker_matches() with an optional marketplace argument covering the marketplace checkout (via marketplace.json source, with root fallback) and the plugin data dir; _ps_collect_denied_workers() passes the marketplace; cache-glob, residual-gap and mp7a ancestor-claude comments added; 8 new examples. make test.unit 1061/0.
   Commit `a44a8b5`, merged at `f8098439ffe791bfda8934dd85b18a1c88a37d61`.

2. **Close Plugin Scan Fail-Open Gaps** (`002-close-scan-fail-open-gaps.md`, tier `sonnet-med`) — Added warning-only scan-incomplete notice when a settings file fails to parse; project settings resolution now mirrors Claude Code (settings.json from launch dir only; settings.local.json also at git root; .mcp.json and projects[path] scanned at both PWD and git root as a conservative superset) via new _ps_project_root(). Per docs, root settings.json is intentionally not scanned. make test.unit 1067/0.
   Commit `bd1e671`, merged at `4718d37fa47c015ea3ba00e556c61397a4d2bd86`.

3. **Harden Classifier Allow/Deny And Capability Rules** (`003-harden-classifier-lists.md`, tier `sonnet-med`) — Allowlist entries honoured only with a plugins/cache/<mkt>/<name>/<ver> installPath or none (helper _ps_install_path_shape_ok); unknown plugin.json keys add the other capability; bare denylisted profile names classify denied; flow@sdlcforge key-only rationale documented; four allowlist fixtures updated to well-shaped installPaths; extra examples added. make test.unit 1084/0.
   Commit `da4cc16`, merged at `3b77f2ccb992685e295e17b3f55473eb01ad1d10`.

4. **Bind Acknowledgements And Harden The Ack Store** (`004-bind-acknowledgements.md`, tier `sonnet-high`) — Acks bound to name@marketplace key + capabilities (classify_loaded_ai_extensions --with-key; record_bound_plugin_acknowledgements; legacy bare lines still match); guarded store writes with success printed only after write succeeds (jVMS); absolute-only XDG_CONFIG_HOME; early-return notice when --allow-plugin is not recorded; documented store formats. Legacy lines are not upgraded to bound ones and stale bound lines are not pruned. make test.unit 1115/0.
   Commit `476024f`, merged at `8a357184dee284193a36ffe9dca5f4eb72bfab69`.

5. **Notice When Allow-Plugin Is Not Recorded For The Verb Or Mode** (`005-notice-ignored-allow-plugin.md`, tier `haiku-med`) — Emit a notice when --allow-plugin is given on verbs/modes where the plugin preflight does not run (detail, stop, static mode) so the ack is not silently dropped; 5 unit examples. Note: examples use an inline test helper reproducing the logic rather than exercising src/index.sh directly.
   Commit `879ceee`, merged at `03e55cb57631709a6ae53ebc606bef801938b486`.

6. **Reject The Removed Force Flag In Option Space** (`006-reject-removed-force-token.md`, tier `haiku-med`) — Added --force rejection in option parsing with a removal message pointing to --allow-plugin / AI_SANDBOX_SKIP_PLUGIN_CHECK. Updated two --force opaque examples to expect usage errors; added four passthrough examples (logs -f, logs --force, user-exec, after --) confirming opacity past the boundary; help_parity exclusion updated.
   Commit `9dbad6a`, merged at `f596ca249dcf2017a4f8ca8eec73112b4484ed15`.

7. **Reduce Preflight jq Spawns** (`007-reduce-preflight-jq-spawns.md`, tier `sonnet-med`) — Cut jq spawns 33->15 (classify) and 34->16 (check_plugin_safety) on a 10-plugin fixture (~366ms->~250ms) by reading each input file with one validating+extracting jq call; installPath map and official-marketplace verdict built once. Output/warnings identical across 29 comparison scenarios; no spec changes. make test.unit 1115/0.
   Commit `f9cb288`, merged at `85a622e0d65b99136d49369d98e2c08f52c60d9b`.

8. **Update README And CLAUDE.md For Preflight Hardening** (`008-update-user-docs.md`, tier `sonnet-low`) — Updated README (Flags row, Concurrency invariant) and CLAUDE.md (Conventions) to match behaviour merged in tasks 001-007; src/help.sh unchanged; help_parity and lint pass.
   Commit `c821b4b`, merged at `4d2b077135a62e8ffd62c19175e02a4aeff9b0a8`.

### Phase 02 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Updated docs/architecture.md and the profiles spec to match merged plugin-safety hardening (10 review-checklist items plus mktemp-fallback and profile-plugin ordering known-limitation notes); next-steps.md needed no change.
   Commit `7dfa5b0`, merged at `8f847696d5702b9ddaaf1c67a383540d0979619b`.

### Phase 03 — Phase 01 Review Remediation

1. **Fix mktemp Preflight Bypass** (`001-fix-mktemp-preflight-bypass.md`, tier `sonnet-med`) — Removed the mktemp-failure early return in check_plugin_safety: on failure the classifier runs with uncaptured stderr (only the scan-incomplete notice is lost; refusal unchanged). Two regression examples stub mktemp to fail. No signal trap added (would clobber caller traps). make test.unit 1117/0.
   Commit `e3a830c`, merged at `115318c9e6073a1573f591e0870cb9f72c2b9dec`.

2. **Replace Inline Allow-Plugin Notice Tests** (`002-real-allow-plugin-notice-tests.md`, tier `sonnet-med`) — Replaced inline-copy notice tests with end-to-end runs of the built script (stop, detail, static fix-ssh --clean, none, -q, mirror negative); a break check (commenting out the notice call) made the positive examples fail, then reverted. src/index.sh unchanged. make test.unit 1116/0.
   Commit `0fc050c`, merged at `46390c5fa9a5fb45b4ad12042d02a0928e1662e8`.

3. **Fix README InstallPath Wording** (`003-fix-readme-installpath-wording.md`, tier `haiku-med`) — README lines 480-484 now state the installPath shape check applies to all allowlist entries including flow@sdlcforge when an installPath is present. help_parity and lint pass.
   Commit `b75f7f4`, merged at `28c4e4693601c08c75818e884132cf5bada3456f`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

_No findings closed in this plan's `plan/findings.yaml`._

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Plugin Safety Followup Hardening

- [x] [001-widen-denied-writer-matching.md](./phase-01-plugin-safety-hardening/001-widen-denied-writer-matching.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-01-001` · commit `a44a8b5` · merge `f8098439ffe791bfda8934dd85b18a1c88a37d61`
- [x] [002-close-scan-fail-open-gaps.md](./phase-01-plugin-safety-hardening/002-close-scan-fail-open-gaps.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-01-002` · commit `bd1e671` · merge `4718d37fa47c015ea3ba00e556c61397a4d2bd86`
- [x] [003-harden-classifier-lists.md](./phase-01-plugin-safety-hardening/003-harden-classifier-lists.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-01-003` · commit `da4cc16` · merge `3b77f2ccb992685e295e17b3f55473eb01ad1d10`
- [x] [004-bind-acknowledgements.md](./phase-01-plugin-safety-hardening/004-bind-acknowledgements.md) — tier `sonnet-high` · branch `plan/plugin-safety-followups-01-004` · commit `476024f` · merge `8a357184dee284193a36ffe9dca5f4eb72bfab69`
- [x] [005-notice-ignored-allow-plugin.md](./phase-01-plugin-safety-hardening/005-notice-ignored-allow-plugin.md) — tier `haiku-med` · branch `plan/plugin-safety-followups-01-005` · commit `879ceee` · merge `03e55cb57631709a6ae53ebc606bef801938b486`
- [x] [006-reject-removed-force-token.md](./phase-01-plugin-safety-hardening/006-reject-removed-force-token.md) — tier `haiku-med` · branch `plan/plugin-safety-followups-01-006` · commit `9dbad6a` · merge `f596ca249dcf2017a4f8ca8eec73112b4484ed15`
- [x] [007-reduce-preflight-jq-spawns.md](./phase-01-plugin-safety-hardening/007-reduce-preflight-jq-spawns.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-01-007` · commit `f9cb288` · merge `85a622e0d65b99136d49369d98e2c08f52c60d9b`
- [x] [008-update-user-docs.md](./phase-01-plugin-safety-hardening/008-update-user-docs.md) — tier `sonnet-low` · branch `plan/plugin-safety-followups-01-008` · commit `c821b4b` · merge `4d2b077135a62e8ffd62c19175e02a4aeff9b0a8`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/plugin-safety-followups-02-001` · commit `7dfa5b0` · merge `8f847696d5702b9ddaaf1c67a383540d0979619b`

### Phase 03 — Phase 01 Review Remediation

- [x] [001-fix-mktemp-preflight-bypass.md](./phase-03-remediation-01/001-fix-mktemp-preflight-bypass.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-03-001` · commit `e3a830c` · merge `115318c9e6073a1573f591e0870cb9f72c2b9dec`
- [x] [002-real-allow-plugin-notice-tests.md](./phase-03-remediation-01/002-real-allow-plugin-notice-tests.md) — tier `sonnet-med` · branch `plan/plugin-safety-followups-03-002` · commit `0fc050c` · merge `46390c5fa9a5fb45b4ad12042d02a0928e1662e8`
- [x] [003-fix-readme-installpath-wording.md](./phase-03-remediation-01/003-fix-readme-installpath-wording.md) — tier `haiku-med` · branch `plan/plugin-safety-followups-03-003` · commit `b75f7f4` · merge `28c4e4693601c08c75818e884132cf5bada3456f`
