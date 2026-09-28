# Preflight Design

## Purpose and scope

This note is the shared contract for the capability-based plugin safety preflight. It fixes item identifiers, classification rules, the allowlist and denylist, the acknowledgement store, the removal of `--force`, and the preflight decision matrix. Every task in phase 01 reads it so that tasks built in sequence agree on names and formats. If a task finds that part of the contract cannot work, it reports that and does not change the contract on its own.

## Scope of the scan

The preflight runs where it runs today: `plugin_preflight_applies()` (`src/plugin-conflicts.sh`) for `start`, `enter`, `up`, `create` and `fix-ssh`, in mirror mode only. The existing skips stay: `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, and a staged `$HOME` (`home_differs_from_canonical_system_home plugin-preflight`).

"Project" means the invocation directory `$PWD`. The scan reads these sources. A missing file is skipped silently, and malformed JSON produces one warning line and is then skipped:

| Source | What it yields |
|---|---|
| `~/.claude/settings.json` | `enabledPlugins` (user), `hooks` (user) |
| `$PWD/.claude/settings.json` | `enabledPlugins` (project), `hooks` (project) |
| `$PWD/.claude/settings.local.json` | `enabledPlugins` (local), `hooks` (local) |
| `~/.claude.json` | top-level `mcpServers` (user); `projects["$PWD"].mcpServers` (local) |
| `$PWD/.mcp.json` | `mcpServers` (project) |
| `~/.claude/plugins/installed_plugins.json` | `installPath` for each enabled `name@marketplace` |
| `~/.claude/plugins/known_marketplaces.json` | marketplace source, used to verify official-plugin allowlist entries |
| `AI_SANDBOX_PLUGINS` (profile `plugins:`) | extra plugin names the container will install |

A plugin is **loaded** when its `name@marketplace` key has `true` in the merged `enabledPlugins`. Precedence is local over project over user, so a later `false` disables the plugin. A profile-declared plugin that is not installed on the host is still scanned. It is classified by the allowlist and denylist only; otherwise it is `unknown` with capability `not-installed`.

## Item identifiers

These ids appear in output, in `--allow-plugin` arguments, and in the acknowledgement store:

- Plugin: `<name>`. This is the key with its `@marketplace` suffix removed, the same shape `list_installed_plugins` emits.
- Standalone MCP server: `mcp:<server-name>`.
- Standalone hooks block: `hooks:<scope>`, where `<scope>` is `user`, `project` or `local`. There is one id per settings file that has a non-empty `hooks` object.

Valid id syntax is `^(mcp:|hooks:)?[A-Za-z0-9._-]+$`, and for hooks the part after `hooks:` must be `user`, `project` or `local`.

## Capability classification (plugins)

For a loaded plugin with an `installPath`, collect **runtime capabilities** from the following markers:

- `hooks`: `.claude-plugin/plugin.json` has a `hooks` key, or `hooks/hooks.json` exists.
- `mcp`: `plugin.json` has an `mcpServers` key, or `.mcp.json` exists at the plugin root.
- `lsp`: `plugin.json` has an `lspServers` key, or `.lsp.json` exists.
- `bin`: a `bin/` directory exists.

The declarative parts are `skills/`, `commands/`, `agents/`, `output-styles/` and the matching `plugin.json` keys. They never add a capability. The plugin's class is decided by the first rule below that matches:

1. **denied**: the `name@marketplace` key is on the denylist. A plugin with the same name under a different marketplace is not matched by this rule.
2. **allowed**: the `name@marketplace` key matches an allowlist entry, and its verification passes.
3. **safe**: there are no runtime capabilities (declarative only).
4. **unknown**: anything else. This includes an `installPath` that is missing or unreadable, in which case the capability is `unreadable`.

A standalone MCP server or hooks block has class `denied` when its id is on the denylist, `allowed` when its id is on the allowlist, and `unknown` otherwise. It is never `safe`. The V1 lists hold no MCP or hooks ids, so in V1 every standalone MCP server and hooks block is `unknown`.

## Shared-state paths

For each item, list the shared-state paths that exist in mirror mode, per [mirror mode shared state](./mirror-mode-shared-state.md):

- `~/.claude/plugins/data/<name>-<marketplace>/`
- `~/.<name>/`
- `~/.config/<name>/`, only when `NO_ISOLATE_CONFIG=true`

MCP servers and hooks have no derivable path. For them the warning states that any state they write under `~/.claude` or `~/.<name>` is shared.

## Allowlist and denylist (V1)

Both lists are small, and each entry carries a one-line rationale comment. They are defined as bash arrays in `src/plugin-safety.sh`. Plugin entries are full `plugin@marketplace` keys, and matching compares both parts (allowlist and denylist alike):

- **Allowlist**:
  - `flow@sdlcforge`. Rationale: allowlisted by explicit user decision. Its hooks and the `flow-mcp` server work on git-tracked plan files. Whether it keeps a cross-host database is out of scope here (Flow followup beAJ covers the audit).
  - `github@claude-plugins-official`. Rationale: a remote HTTP MCP server with no local state.
  - `security-guidance@claude-plugins-official`. Rationale: hooks that write per-session state files.

  An entry whose marketplace is `claude-plugins-official` is honoured only when `known_marketplaces.json` records that marketplace's source as the GitHub repo `anthropics/claude-plugins-official`. That check is what "verifiable official" means here. If the check fails, the entry does not apply and the plugin is classified by its capabilities.
- **Denylist**: exactly `claude-mem@thedotmack`, matched on plugin and marketplace together, not on the bare name. Rationale: SQLite database in `~/.claude-mem`, shared read-write across the VM boundary. A plugin named `claude-mem` from any other marketplace is not denied by name. It is classified by its capabilities like any other plugin, so it is normally `unknown` (and warns). This is a deliberate narrowing: the denylist names a specific, known-bad artifact, and a same-named plugin from an unrelated source is not presumed to share its database. The shared-path derivation still lists `~/.claude-mem` for it, so the warning shows the risk.
- The denylist entry's `~/.claude-mem` state path is derived from the plugin name, so it does not depend on the marketplace.

## Classifier output format

`classify_loaded_ai_extensions` writes one tab-separated line per item to stdout:

```text
<id>\t<class>\t<capabilities comma list or ->\t<shared paths comma list or ->\t<source label>
```

`<class>` is one of `safe`, `allowed`, `denied` or `unknown`. `<source label>` is one of `user`, `project`, `local` or `profile`. Output is sorted by id, and the function returns 0 even when nothing is loaded.

## Acknowledgement store

- File: `${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/allowed-plugins`. It holds one id per line, and `#` comments and blank lines are ignored. It sits next to the existing `volume-maps` file.
- `--allow-plugin <id>` can be repeated. It is a config option, accepted after the command word for `start`, `enter`, `up`, `create` and `fix-ssh`, in the same place other config options go. Each id is syntax-checked when parsed, and a bad id exits with `AI_SANDBOX_EXIT_USAGE`. When the preflight runs, each id passed that is not already in the store is appended, with a stderr line `Recorded acknowledgement for '<id>' in <file>.`
- `--allow-plugin` is a preflight acknowledgement only. It must not go into `AI_SANDBOX_CONFIG_JSON`, container labels, `running_config_matches()` or `restore_saved_config()`.
- Acknowledging a `denied` item does not lift the hard refusal. Only `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypasses that refusal.

## `--force` removal and the environment bypass

- `--force` is removed entirely. The project is unreleased, so there is no deprecation alias, no deprecation warning and no `AI_SANDBOX_FORCE_USED` marker. `--force` is deleted from option parsing (both the Phase 1 prescan case and the Phase 3 post-command case in `src/options.sh`), from `--help`, from the docs and comments, and from every test that uses it. A bare `--force` is then an unknown option and fails like any other unknown option (the usage error that `parse_options` already produces for an unrecognized flag, `AI_SANDBOX_EXIT_USAGE`). Callers that used it to get past the preflight use `--allow-plugin <id>` instead.
- `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` stays as the single whole-preflight bypass (decision: keep it, because only `--force` was asked to go). Tests and `make test.integration` rely on it, and it is the only way past a `denied` refusal. Its help line no longer says "Same as --force"; it reads "Skip the plugin safety preflight entirely."
- The skip path prints the existing `qecho` skip line and nothing else.
- Places that use `--force` today, all handled by the tasks: `src/options.sh` (header comments around lines 43 to 63, the option comment near line 128, the prescan case near line 362, the pre-command error text near line 463, the Phase 3 case near line 668), `src/help.sh` (lines 75 and 86), `test/unit/ai_sandbox_spec.sh` (the `parse_options` examples near lines 4215, 4312, 4337, 4400, 4436, 4557, 4587, 4594 and 4606), `README.md` (lines 71, 75, 136 to 142 and 476), `docs/architecture.md` (lines 74, 79 and 2133). `CLAUDE.md` and `docs/ai-sandbox-profiles-spec.md` have no `--force` mention. `--force-recreate` is an unrelated docker flag and is left alone.

## Accepted risk: Claude's own state and shared text files

In mirror mode the host and the sandbox both write Claude Code's own state under the shared `~/.claude` bind: session transcripts (`projects/`, `sessions/`), `history.jsonl`, `file-history/`, `todos`/`tasks`, `settings.json`, and other `~/.claude`-style shared text files. This is an **accepted, documented risk**, by explicit user decision. The worst case is lost or interleaved writes. These files are plain text (append-only JSONL or small whole-file rewrites) and are not lock-dependent databases, so they cannot be corrupted into an unusable state the way a SQLite-like store can.

- The preflight adds **no check** for this risk and does not warn about it.
- The documentation (README concurrency section and `docs/architecture.md`) states it explicitly as an accepted risk.
- The distinction to preserve: databases and SQLite-like state (denylisted plugins, and unknown stateful plugins) are the corruption risk that the preflight warns or refuses about. Claude's own text state is not.

## Decision matrix

| Condition | Result |
|---|---|
| Skip env set, or staged home | skip, as today |
| Any `denied` item **and** a live host writer | **refuse**, exit `AI_SANDBOX_EXIT_PRECONDITION` |
| Any `denied` item, no live host writer | warn (denied items plus their shared paths, and a note that starting host claude while the sandbox runs will corrupt them), then proceed |
| Any `unknown` item not in the acknowledgement store | warn, then proceed |
| Otherwise | proceed silently; list safe and allowed items under `-v` via `qecho` |

**Live host writer**: a host process that `gather_plugin_conflicts()` classifies as `claude`, or a `worker` whose identity matches a denied plugin (its name, `installPath`, or a path under its plugin cache directory). The existing strict program-identity matcher is reused unchanged.

**Warning text** always goes to stderr and is not suppressed by `-q`. It must contain:

- the safe and allowed items (one line, comma-separated),
- each unknown or denied item with its capabilities and shared-state paths,
- the risk sentence: `A plugin that keeps a database or other lock-dependent state under a path shared with the host can corrupt it when the host and the sandbox both write to it.`,
- the remedy: `Acknowledge with --allow-plugin <id> (recorded in <store file>), or use --clean / static mode to avoid sharing host state.` (This is the only remedy line. `--force` no longer exists.)

**Refusal text** names the denied items, the live writer PIDs, and `ai-sandbox kill-local-ai` as the fix.

## Unchanged consumers

- `kill-local-ai` keeps using `gather_plugin_conflicts()` exactly as it does today.
- `detail` human and `--json` output keep their existing host-process fields.
- `detail --test-check` changes. It exits 1 only when the new preflight would refuse, and it keeps its current staged-home and skip-env handling. This preserves its documented role, "exits 0 if the preflight would pass".
