# Claude-Mem Worker Location

## Purpose and scope

Records the empirical evidence gathered at planning time (2026-09-29) on where the `claude-mem@thedotmack` worker process runs on a macOS host. This answers the "verify empirically where claude-mem's worker executes" part of followup eOJk, and it is the input for widening `plugin_worker_matches()` in `src/plugin-safety.sh`.

## Method

`claude-mem` is not currently installed on the planning host: `installed_plugins.json` has no `claude-mem` key, and `~/.claude/plugins/cache/*/claude-mem` does not exist. Its state directory `~/.claude-mem/` is still present, though, with `worker.pid`, `supervisor.json`, and 107 daily worker logs under `~/.claude-mem/logs/`. The evidence below comes from grepping those logs for script paths and spawn records. No process was started or signalled.

## Findings

1. **The worker is a long-lived daemon, spawned by `bun`.** The log records `Worker not running — lazy-spawning {runtimePath=<home>/.bun/bin/bun, scriptPath=...}` and `Starting worker daemon {workerScriptPath=...}`. `worker.pid` records a detached PID and a TCP port (37777). The worker outlives the `claude` session that spawned it. This is exactly the "after host claude has exited" case in eOJk.
2. **The worker script runs from two different roots over the plugin's history.**
   - `~/.claude/plugins/cache/thedotmack/claude-mem/<version>/scripts/worker-service.cjs` (versions 13.10.2 and 13.11.0 seen). This is under the recorded `installPath` and under `cache/*/claude-mem`, so `plugin_worker_matches()` already matches it.
   - `~/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs` (53 log hits, April to June 2026). This path is **not** under `installPath`, not under `cache/*/claude-mem`, and its identity basename is `worker-service.cjs`, not `claude-mem`. So `plugin_worker_matches()` misses it today. The generic `gather_plugin_conflicts()` still classifies it as a `worker`, because the path is under `~/.claude/plugins/`. The narrowing to the denied plugin is what drops it. **eOJk's suspected gap is confirmed.**
   - `plugin/` is the plugin's source subdirectory inside the marketplace checkout. The marketplace's `.claude-plugin/marketplace.json` declares it as the plugin `source`. This could not be re-read on the planning host because the marketplace checkout is gone, so the implementing task must handle a missing or unparseable `marketplace.json`.
3. **The identity rule copes with the spawn shape.** `bun <script> ...` has interpreter `bun`, and the first non-option argument is the script path. A `bun run <script>` shape would give identity `run`. That is a separate, already-filed matcher gap, followup 3D6r (interpreter `run` and value-taking option handling in `src/plugin-conflicts.sh`). It is out of scope here.
4. **No worker ran from `~/.claude/plugins/data/claude-mem-thedotmack/`** in the logs. Matching that directory is still cheap and harmless, because it applies only to denied plugins, and eOJk names it. So it is included for defence in depth.
5. **The worker spawns a `chroma-mcp` child that writes `~/.claude-mem/chroma`:** `command=uvx, args=--python 3.13 chroma-mcp --client-type persistent --data-dir <home>/.claude-mem/chroma`. Its program identity is `uvx` (or a `python` whose script is under the uv cache). No identity-based rule can attribute it to `claude-mem` without the any-token matching that `CLAUDE.md` forbids. It is a child of the worker, so the worker's presence covers it in the common case. An orphaned `chroma-mcp` is a residual gap, accepted here and recorded as such in the implementing task. It is not worth loosening the matcher for.

## Consequence for the matcher

For a denied key `<name>@<marketplace>`, the live-writer narrowing should also treat as the plugin's own roots:

- `~/.claude/plugins/marketplaces/<marketplace>/<source>`. `<source>` is the plugin's relative `source` string in that marketplace's `.claude-plugin/marketplace.json`. When `marketplace.json` is missing, unparseable, or has no relative string source for `<name>`, fall back to the marketplace root `~/.claude/plugins/marketplaces/<marketplace>`. That fallback is acceptable only because it is scoped to a denylisted plugin's own marketplace.
- `~/.claude/plugins/data/<name>-<marketplace>`.

These go in addition to the existing `installPath`, `cache/*/<name>`, and basename rules. The strict program-identity rule stays unchanged.
