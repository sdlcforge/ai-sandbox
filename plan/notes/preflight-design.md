# Preflight Design

## Purpose and scope

This note is the shared contract for the capability-based plugin safety preflight. It fixes item identifiers, classification rules, the allowlist and denylist, the acknowledgement store, and the preflight decision matrix. Every task in phase 01 reads it so that tasks built in sequence agree on names and formats. If a task finds that part of the contract cannot work, it reports that and does not change the contract on its own.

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

1. **denied**: the name is on the denylist.
2. **allowed**: the name and marketplace match an allowlist entry, and its verification passes.
3. **safe**: there are no runtime capabilities (declarative only).
4. **unknown**: anything else. This includes an `installPath` that is missing or unreadable, in which case the capability is `unreadable`.

A standalone MCP server or hooks block has class `denied` when its id is on the denylist, `allowed` when its id is on the allowlist, and `unknown` otherwise. It is never `safe`.

## Shared-state paths

For each item, list the shared-state paths that exist in mirror mode, per [mirror mode shared state](./mirror-mode-shared-state.md):

- `~/.claude/plugins/data/<name>-<marketplace>/`
- `~/.<name>/`
- `~/.config/<name>/`, only when `NO_ISOLATE_CONFIG=true`

MCP servers and hooks have no derivable path. For them the warning states that any state they write under `~/.claude` or `~/.<name>` is shared.

## Allowlist and denylist (V1)

Both lists are small, and each entry carries a one-line rationale comment. They are defined as bash arrays in `src/plugin-safety.sh`:

- **Allowlist**:
  - `flow@sdlcforge`. Rationale: allowlisted by explicit user decision. Its hooks and the `flow-mcp` server work on git-tracked plan files. Whether it keeps a cross-host database is out of scope here (Flow followup beAJ covers the audit).
  - `github@claude-plugins-official`. Rationale: a remote HTTP MCP server with no local state.
  - `security-guidance@claude-plugins-official`. Rationale: hooks that write per-session state files.

  An entry whose marketplace is `claude-plugins-official` is honoured only when `known_marketplaces.json` records that marketplace's source as the GitHub repo `anthropics/claude-plugins-official`. That check is what "verifiable official" means here. If the check fails, the entry does not apply and the plugin is classified by its capabilities.
- **Denylist**: `claude-mem`, matched by name under any marketplace. Rationale: SQLite database in `~/.claude-mem`, shared read-write across the VM boundary.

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

## `--force` and the environment bypass

- `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` remains the one whole-preflight bypass. Tests and `make test.integration` rely on it.
- `--force` stays accepted wherever it is today and still sets `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, so existing `parse_options` tests and callers keep working. When the preflight is skipped because of `--force`, it prints `Warning: --force is deprecated for the plugin preflight; acknowledge individual plugins with --allow-plugin <id> instead.` The warning is gated on a separate `AI_SANDBOX_FORCE_USED=1` marker so that an env-var bypass does not print it.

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
- the remedy: `Acknowledge with --allow-plugin <id> (recorded in <store file>), or use --clean / static mode to avoid sharing host state.`

**Refusal text** names the denied items, the live writer PIDs, and `ai-sandbox kill-local-ai` as the fix.

## Unchanged consumers

- `kill-local-ai` keeps using `gather_plugin_conflicts()` exactly as it does today.
- `detail` human and `--json` output keep their existing host-process fields.
- `detail --test-check` changes. It exits 1 only when the new preflight would refuse, and it keeps its current staged-home and skip-env handling. This preserves its documented role, "exits 0 if the preflight would pass".
