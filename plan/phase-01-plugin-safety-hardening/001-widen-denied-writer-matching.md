# Widen Denied-Plugin Live-Writer Matching

## Purpose and scope

Resolves the matching half of followup eOJk and the ancestor-claude note in followup mp7a. It widens `plugin_worker_matches()` in `src/plugin-safety.sh`, so the preflight's one hard refusal (a denied plugin with a live host writer) also sees a denied plugin's worker when that worker runs from the plugin's marketplace checkout or data directory. Standard implementation task. No special skill applies.

Scope: `src/plugin-safety.sh` (`plugin_worker_matches()`, `_ps_collect_denied_workers()`, `_ps_refusal_condition()` comments), `test/unit/plugin_safety_spec.sh`, and `test/unit/plugin_preflight_spec.sh`. `src/plugin-conflicts.sh` and its identity rules are out of scope and must not change.

## Requirements

1. **Marketplace argument.** `plugin_worker_matches()` accepts an optional third argument, `<marketplace>`. Called with two arguments, it behaves exactly as today.
2. **Extra worker roots.** When the marketplace is given, the function also treats these as the plugin's roots, alongside `installPath` and `~/.claude/plugins/cache/*/<name>`:
   - **Marketplace checkout.** This is `~/.claude/plugins/marketplaces/<marketplace>/<source>`, where `<source>` is the plugin's `source` in `~/.claude/plugins/marketplaces/<marketplace>/.claude-plugin/marketplace.json`. The `source` counts only when it is a relative string path for the entry whose `name` equals `<name>`. Normalise a leading `./`, and reject any `source` containing `..`.
     - **Fallback.** Use the marketplace root `~/.claude/plugins/marketplaces/<marketplace>` when the file is missing or unparseable, or has no such relative string source. Include the root only if it exists.
   - **Data dir.** `~/.claude/plugins/data/<name>-<marketplace>`, if it exists.

   Matching still goes through `_classify_host_ai_processes()`, unchanged: program identity only, and never substring or any-token matching.
3. **Callers pass the marketplace.** `_ps_collect_denied_workers()` passes the denied key's marketplace (`${key##*@}`).
4. **Comments.**
   - On the `cache/*/<name>` glob: it is deliberately not scoped to a marketplace. A denied plugin's hazardous state includes the name-derived `~/.<name>` directory, so a same-named plugin's worker from any marketplace is also a live writer.
   - A residual-gap comment: an orphaned child process with an unrelated identity (e.g. claude-mem's `uvx`/`python` `chroma-mcp` child) cannot be attributed without any-token matching, and is accepted.
5. **Ancestor claude (mp7a, user-approved).** In `_ps_refusal_condition()`, add a comment explaining that any host `claude` other than `$$`/`$PPID` counts as a live writer. That includes a `claude` ancestor that invoked ai-sandbox, such as Flow sandbox mode. The reason: such a session drives writes to the denied plugin's shared state through its hooks and worker. Behaviour is unchanged.
6. **Unit examples.** Add examples with fixture `PID COMMAND` lines and a fake `$HOME` layout:
   - `bun <HOME>/.claude/plugins/marketplaces/<mkt>/plugin/scripts/worker-service.cjs` matches when `marketplace.json` declares `source: "./plugin"`.
   - A worker under a *different* plugin's source dir in the same marketplace does **not** match when `marketplace.json` resolves the source.
   - The marketplace-root fallback matches when `marketplace.json` is absent.
   - A worker under `plugins/data/<name>-<mkt>/` matches.
   - A two-argument call does not match the marketplace path (back-compat).
   - In `plugin_preflight_spec.sh`, the refusal fires (exit status 1 from `check_plugin_safety`) when the only live writer is a marketplace-checkout worker of `claude-mem@thedotmack`.
   - A `claude` fixture line whose PID is neither `$$` nor `$PPID` is counted as a live writer. This pins the mp7a intent.
7. All existing examples keep passing unchanged.

## Validation

- `make build` succeeds, and `make lint` passes. Run them as separate invocations.
- `shellspec test/unit/plugin_safety_spec.sh --example '*plugin_worker_matches*'` and `shellspec test/unit/plugin_preflight_spec.sh` pass, including the new examples. Use `--example '*pattern*'`, not `-e`.
- `make test.unit` passes (slow; run once at the end).
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`, and `test/unit/plugin_preflight_spec.sh`.
- `git diff -- src/plugin-conflicts.sh` is empty.

## Metadata

architectural_impact: true

## Assumptions

- `plan/notes/claude-mem-worker-location.md` is the evidence base. The claude-mem worker has run as `bun ~/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs`, which today's matcher misses.
- The marketplace-root fallback can over-match only within a denylisted plugin's own marketplace. That is acceptable for the refusal path.

## References

- `plan/notes/claude-mem-worker-location.md`: empirical worker paths and the matcher consequence.
- `plan/notes/planner-decisions.md`: the eOJk matching and mp7a ancestor-claude decisions.
- `CLAUDE.md`, "Host AI-process matching": the strictness rule to preserve.
- `docs/architecture.md`, "Concurrency invariant": the live-writer definition.

## Checkpoint hints

- After the `plugin_worker_matches()` change and its `plugin_safety_spec.sh` examples.
- After the `_ps_collect_denied_workers()` wiring and the `plugin_preflight_spec.sh` examples.

## Status

- Outcome: succeeded (2026-09-29).
- Validation: `make build`, `make lint`, `make test.unit` (1061 examples, 0 failures), targeted shellspec runs (8 and 63 examples) all pass; diff touches only `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh`; `src/plugin-conflicts.sh` unchanged.
- Files: `src/plugin-safety.sh` (new `_ps_marketplace_checkout()`, `plugin_worker_matches()` third argument, `_ps_collect_denied_workers()` wiring, comments), `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh`.
