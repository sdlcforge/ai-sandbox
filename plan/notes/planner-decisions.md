# Planner Decisions

## Purpose and scope

Records the decisions the planner made itself while analysing followups eOJk, rmXZ, mp7a, jVMS, and lsji, each with its rationale, plus the task breakdown. The user has answered [allowlist verification](./allowlist-verification-decision.md) with (a) and [acknowledgement scoping](./ack-scoping-decision.md) with (b), and has approved the mp7a (ancestor claude) and lsji (`--force`) decisions below. The resulting designs are under [Decisions from user answers](#decisions-from-user-answers). The breakdown is final.

## Decisions

### eOJk: live-writer matching

- **Widen `plugin_worker_matches()` using the evidence in [claude-mem worker location](./claude-mem-worker-location.md).** For the denied key, add the marketplace-checkout source dir (resolved from `marketplace.json`, falling back to the marketplace root) and `~/.claude/plugins/data/<name>-<marketplace>`. This needs the marketplace, so the function gains an optional third argument. Existing two-argument callers and specs keep working.
- **The `cache/*/<name>` glob stays marketplace-unscoped on purpose, with a comment saying so.** A denied plugin's hazardous state includes the name-derived `~/.<name>` directory (e.g. `~/.claude-mem`). A same-named plugin from any marketplace writes that directory too, so its worker is a real live writer of the denied item's state. The unscoped glob is conservative in the refusal's favour, and the existing spec at `test/unit/plugin_safety_spec.sh` (the "matches by installPath, plugin cache dir and basename" example) already relies on the two-argument form.
- **Residual gap, accepted:** an orphaned `chroma-mcp` child (`uvx`/`python` identity) cannot be attributed without any-token matching. It gets a comment, not code.

### eOJk: fail-open scan gaps

- **The scan-incomplete notice stays warning-only.** It must not refuse. Preferred shape: `check_plugin_safety()` captures the classifier's stderr. When any settings-scope file (user, project, or local `settings.json`) failed to parse, it prints the per-file warning plus one line saying the plugin scan was incomplete, so denylisted plugins enabled there were not checked. It prints this even when nothing else is flagged. This leaves `classify_loaded_ai_extensions()`'s own stderr, which `plugin_safety_spec.sh` pins with an exact `should equal`, unchanged. An alternative that edits that pinned line is allowed only if the spec is updated in the same task and the change is called out.
- **Project and local settings root resolution is conditional on how Claude Code resolves them.** The implementing task first confirms from current Claude Code documentation or source, without launching a billed `claude` session, whether project `.claude/settings.json`, `.claude/settings.local.json`, and `.mcp.json` resolve from the launch cwd or from the git or project root. If Claude Code uses the root (or walks upward), the scan uses the same resolution. If it uses the cwd only, the scan stays on `$PWD` and gains a comment recording that finding. The same applies to the `~/.claude.json` `projects[<path>]` key used for local MCP servers. The container launches Claude in `START_DIR="${PWD}"` (`src/index.sh`), so the scan must mirror what Claude loads from that directory.

### mp7a: ancestor claude

- **Counting the ancestor `claude` as a live writer is intended.** A host `claude` that invokes ai-sandbox (Flow sandbox mode) and has the denied plugin enabled is itself driving writes to the denied plugin's shared state, through its hooks and worker. Excluding it would allow exactly the concurrent host and sandbox writer pair the refusal exists to prevent. The only change is a code comment in `_ps_refusal_condition()` plus a unit example pinning that a `claude` process which is neither `$$` nor `$PPID` counts. This is surfaced to the manager for user confirmation, but it does not block planning.

### mp7a: jq spawn reduction

- **Implement the three named reductions, with measured before and after timings recorded in the task report:** one-pass `installPath` resolution, merged `~/.claude.json` queries, and hoisted loop-invariant key lists. Also fold the per-file validity pass into the enumeration parses where that is behaviour-preserving. These are behaviour-preserving refactors, gated by the existing `plugin_safety_spec.sh` and `plugin_preflight_spec.sh`. The task runs **last** among the `src/plugin-safety.sh` tasks, so it optimises the final code rather than creating merge churn.

### jVMS: acknowledgement write failure

- Guard the `mkdir -p` and the append. Print "Recorded acknowledgement..." only after both succeed. Otherwise print a warning naming the store path and continue: the preflight does not fail on an unwritable store. This goes with the acknowledgement-store work in rmXZ(3).

### rmXZ(1b): installPath provenance for allowlisted entries

- The followup's literal wording, "installPath lies under the marketplace install location", cannot hold. `installLocation` is `~/.claude/plugins/marketplaces/<mkt>`, while `installPath` is `.../plugins/cache/<mkt>/<name>/<version>`, so the two never nest. `installPath` can also live outside `$HOME/.claude`. On the planning host, `github@claude-plugins-official` resolves under a Flow shadow-config directory. Decision: an allowlist entry is honoured only when its recorded `installPath` has the path shape `*/plugins/cache/<marketplace>/<name>/<segment>` for its own key, or when there is no `installPath` (a not-installed profile plugin, which is classified by the lists only, as today). A mismatch downgrades the entry to capability classification, so the effect is a warning only.

### rmXZ(2): unrecognised manifest keys

- `_ps_detect_capabilities()` treats any top-level `plugin.json` key outside a known set as a runtime capability, with marker `other`. The marker is appended last in the comma list, so `allowed`/`denied` rules still win and the item otherwise classifies `unknown`. The known set is the documented Claude Code plugin-manifest metadata and declarative keys: `name`, `version`, `description`, `author`, `homepage`, `repository`, `license`, `keywords`, `commands`, `agents`, `skills`, `outputStyles`, and `$schema`, plus the runtime keys already handled (`hooks`, `mcpServers`, `lspServers`). The implementing task checks the current Claude Code plugin reference and adjusts this set. Any key whose runtime nature is unclear stays out of the known set, so it fails toward `unknown`.

### rmXZ(3), partial: independent of the scoping question

- A non-absolute `XDG_CONFIG_HOME` is ignored, per the XDG base-directory spec, and the store falls back to `$HOME/.config`.
- No lock is added. Each record is a single short line written with `>>` (O_APPEND, well under PIPE_BUF), so concurrent appends cannot interleave within a line. A duplicate line is harmless because readers de-duplicate. The rationale goes in a comment.

### rmXZ(4): bare profile name equal to a denylisted name

- In `_ps_resolve_profile_key()`, a bare profile entry that matches no installed key but equals the name part of a denylist entry resolves to that denylist key, so it classifies `denied`. A bare entry that does resolve to an installed key keeps today's behaviour.

### rmXZ(5): `--allow-plugin` where the preflight does not run

- When `CLI_ALLOW_PLUGIN` is non-empty and the acknowledgement would not be recorded, print one `notice()` line saying the acknowledgement was not recorded and why. That happens when `plugin_preflight_applies` is false (verb or static mode), or when `check_plugin_safety()` returns early for `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` or a staged `$HOME`. It is a notice, not an error: exit status is unchanged.

### lsji: removed `--force`

- **Reject the exact token `--force` in ai-sandbox's own option space**, meaning Phase 3 of `parse_options()` before the passthrough boundary. It exits `AI_SANDBOX_EXIT_USAGE` with a "has been removed" message, matching the existing `--docker`, `--no-chromium`, and `--no-docker` arms. Tokens after the passthrough boundary are never examined, because the boundary check runs first in the loop. So `mybox logs -f`, `mybox logs --force`, `mybox user-exec cmd --force`, and `mybox -- --force` are unaffected. Other unknown post-verb flags keep today's opaque-token behaviour. General unknown-flag rejection is out of scope, because some verbs reach `docker compose` via `ARGS`.
- Two existing examples in `test/unit/ai_sandbox_spec.sh` pin the old opaque-token behaviour: the parameterised "does not treat --force as a flag after the non-forwarding verb" example, and "no longer consumes a bare --force after the created name". They are **updated** to expect the usage error. That is the intended behaviour change, not a regression. New examples pin that passthrough `--force` and `-f` remain opaque.


## Decisions from user answers

### rmXZ(1a): `flow@sdlcforge` stays key-only (answer a)

- No verification is added for `flow@sdlcforge`. Its rationale comment in `PLUGIN_SAFETY_ALLOWLIST` is extended to say two things. First, the `sdlcforge` marketplace is commonly recorded as a local `directory` source, which has no fixed identity to verify. Second, the entry only suppresses warnings. The rmXZ(1b) `installPath` shape check still applies to it.

### rmXZ(3): bound acknowledgements (answer b)

- **CLI grammar unchanged.** `--allow-plugin <id>` accepts the same ids, validated by `is_valid_plugin_ack_id`.
- **Store line formats.** A *legacy* line is a single id token and keeps matching that id regardless of key or capabilities, exactly as today. A *bound* line is `<id> <key> <caps>`, three whitespace-separated fields. `<key>` is the full `name@marketplace` for a plugin, or the id itself for a standalone `mcp:`/`hooks:` item or a bare-key plugin. `<caps>` is the classifier's capability field at the time of acknowledgement. Ids, keys, and caps are all sanitised to characters without whitespace, so the format is unambiguous. `#` comments and blank lines are ignored as before.
- **Matching.** An `unknown` row is suppressed when a legacy line equals its id, or when a bound line equals its id, key, and caps exactly. After a capability or marketplace change, a bound acknowledgement stops matching, so the warning returns.
- **Recording.** `--allow-plugin <id>` records a bound line built from the current classifier row for that id. A bound line is not appended when an identical one already exists. An id with no current row is not a loaded item, so nothing is bound: nothing is recorded and a warning says the id is not currently loaded. The success message text `Recorded acknowledgement for '<id>' in <file>.` is unchanged.
- **Classifier key column.** The key is not in today's five-column classifier output. `classify_loaded_ai_extensions` gains an opt-in sixth column `<key>`, enabled by an argument or variable the task chooses. The default output stays five columns, so every exact-output example in `plugin_safety_spec.sh` keeps passing. `check_plugin_safety()` requests the six-column form. When a row has no sixth column (the five-column fixture rows stubbed in `plugin_preflight_spec.sh` and `ai_sandbox_spec.sh`), binding and matching fall back to key = id, so those examples keep passing.
- **The existing direct `record_plugin_acknowledgements` examples** in `plugin_safety_spec.sh` call it with bare ids and no rows. The implementing task keeps a row-less path that still passes them, or updates them deliberately and says so in its report.

### rmXZ(5): split by location

- Task 004 adds the notice at `check_plugin_safety()`'s two early returns (the `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` and staged-`$HOME` cases), because those are in `src/plugin-safety.sh`. Calling `home_differs_from_canonical_system_home` a second time from `src/index.sh` would duplicate its own warnings.
- Task 005 adds the notice in `src/index.sh` for when `plugin_preflight_applies` is false (the verb does not run the preflight, or static mode), and edits nothing in `src/plugin-safety.sh`. That keeps 005 parallel-eligible.

## Task breakdown (final)

Tasks 001 to 004 and 007 all edit `src/plugin-safety.sh` and run in sequence in that order. Tasks 005 and 006 are parallel-eligible with that chain and with each other. Task 008 runs last.

| # | Slug | Followups | Main files | Tier | Depends on |
|---|---|---|---|---|---|
| 001 | `widen-denied-writer-matching` | eOJk (matching), mp7a (ancestor claude) | `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh` | sonnet-med | none |
| 002 | `close-scan-fail-open-gaps` | eOJk (scan-incomplete, project root) | `src/plugin-safety.sh`, specs | sonnet-med | 001 |
| 003 | `harden-classifier-lists` | rmXZ(1), (2), (4) | `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh` | sonnet-med | 002 |
| 004 | `bind-acknowledgements` | rmXZ(3), rmXZ(5) early returns, jVMS | `src/plugin-safety.sh`, specs | sonnet-high | 003 |
| 005 | `notice-ignored-allow-plugin` | rmXZ(5) verb and mode | `src/index.sh`, `test/unit/ai_sandbox_spec.sh` | haiku-med | none |
| 006 | `reject-removed-force-token` | lsji | `src/options.sh`, `test/unit/ai_sandbox_spec.sh` | haiku-med | none |
| 007 | `reduce-preflight-jq-spawns` | mp7a (efficiency) | `src/plugin-safety.sh` | sonnet-med | 004 |
| 008 | `update-user-docs` | all | `README.md`, `CLAUDE.md`, `src/help.sh` if needed | sonnet-low | 001 to 007 |

A `doc-updates` phase covers `docs/architecture.md`.
