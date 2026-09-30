# Architecture

High-level view of how `ai-sandbox` is organized, how a command flows through the
code, and the non-obvious design decisions that shape it.

## What it is

A single bash CLI (`bin/ai-sandbox.sh`) that orchestrates `docker compose` to run
an Ubuntu container configured to look, from the inside, like an extension of the
user's macOS workstation — same user, same SSH agent, same git config, same
`~/.claude` state. The container's outbound network is **default-deny**,
restricted via `iptables`/`ip6tables` to an explicit allow-list — GitHub and
the Anthropic API by default, extended by any active network capability
(`web-search`, `host-access`, `lan-access`) or `--allow-egress` entry. The
policy is applied and enforced by a privilege-isolated `firewall-init`
sidecar rather than by the `ai-sandbox` container itself; see
[Egress firewall: default-deny, enforced by a privilege-isolated sidecar](#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
below.

The product surface is small; the interesting engineering is in *what the host
launcher does before and around* `docker compose up`.

## Source structure and build pipeline

Sources live in `src/` as small, single-purpose modules. `src/index.sh` is the
entry point; it `source`s the other modules and then drives the command flow.
`@liquid-labs/bash-rollup` bundles these into a single distributable
`bin/ai-sandbox.sh`. **Never edit the rollup output directly** — it's a
generated artifact. `bin/ai-sandbox.sh` is gitignored/untracked, so regenerating it via `make build` will not show up in `git diff --stat` or `git status`.

The `__SOURCED__` sentinel (just after the module `source`s) lets tests include
the rolled-up script as a library, exposing functions without running the main
script:

```bash
${__SOURCED__:+return}
```

Makefiles under `make/` are themselves **generated** by `@sdlcforge/gen-make`
(each file carries a "Do not edit manually" header). They accumulate
`BUILD_TARGETS` / `TEST_TARGETS` / `LINT_TARGETS` across fragment files and are
stitched together by `95-final-targets.mk`. In-tree edits happen when strictly
needed, but the expectation is that `gen-make` is the source of truth.

One such in-tree edit: `make/60-test.integration-bash.mk`'s two recipe lines
run under `HOME="$(STAGED_HOME)"` (staging an isolated `HOME` so
`make test.integration` is safe from a live Claude Code session — see
`test/integration/support/stage-home.sh`), and the file's `MANUAL EDIT`
comment documents why. Because this diverges from what `gen-make` would
produce, the file's trailing `# @sdlcforge/gen-make hash` comment is
deliberately stale; a future `gen-make` regeneration will not know about the
customization and will silently drop the `HOME=` prefixes unless whoever
regenerates re-applies them.

## Command flow

Running `ai-sandbox <cmd>` is a deterministic sequence of phases. Each phase is
a clearly commented block in `src/index.sh` and only runs when it applies:

1. **Parse options** (`options.sh`) — populate `CMD`, `ARGS`, `SANDBOX_NAME`/
   `SANDBOX_NAME_KIND`, and the flag globals consumed downstream
   (`PROFILES`/`SANDBOX_PROFILES`, `MODE_OVERRIDE`, `NO_ISOLATE_CONFIG`,
   `STATIC_PLAYGROUND`, `CONFIG_FLAGS_PROVIDED`, `CLI_MARKETPLACES`/
   `CLI_PLUGINS`/`CLI_ENABLE_ALL`, `CLI_ALLOW_EGRESS`/`CLI_ADD_HOST`,
   `CLEAN_SLATE`, `CLEAN_ALL`, `STATUS_JSON`, `STATUS_TEST_CHECK`, `QUIET`,
   `QUIET_REQUESTED`). The former
   build-flag globals (`NO_CHROMIUM`, `NO_DOCKER`, `ENABLE_DOCKER_PROXY`) are
   gone: `--no-chromium`, `--no-docker`/`-D`, and `--docker` now hard-error at
   parse time, redirecting the caller to the [profile system](#profile-system)
   below (`--profile chromium` / `--profile docker`).

   Internally, `parse_options()` scans left to right in phases. **Phase 1** is
   a bounded prescan that stops at the first token that is not one of its own
   recognized flags (`--yes`/`-y`, `--quiet`/`-q`,
   `--verbose`/`-v`, `--help`/`-h`, `--version`, or `--`) — for a per-instance invocation, that is `<name>`. Phase 2 (verb
   resolution and `cmd_defaulted` promotion) is unaffected by this boundary.
   **Phase 3** is the post-command flat scan; it accepts the same
   relocated flags so every *non-forwarding* verb keeps its full flag surface
   (`mybox stop --profile x`, `mybox delete -y`, ...), but the very
   first thing it checks, ahead of any flag match, is whether `CMD` has
   resolved to a **forwarding verb** — `user-exec`, `root-exec`, or an
   unrecognized verb falling through to `docker compose <word>`. Once it has,
   every remaining token is copied byte-for-byte into `ARGS` and Phase 3
   never flag-scans it again, however it is spelled (`--help`, `-q`, `--json`,
   `--profile x`, a bare command word, ...) — that byte-for-byte guarantee is
   the fix for the defect this restructuring targeted (flags meant for a
   forwarded command no longer collide with `ai-sandbox`'s own flag names). A
   literal `--` is a second, universal boundary honored in both Phase 1 and
   Phase 3: `ai-sandbox` consumes it and treats everything after it as opaque
   the same way. A flag-looking token where `ai-sandbox` expects a sandbox
   name or command word is now a loud, named parse error rather than a
   silently misread name. A token that names a removed flag is likewise a
   usage error (exit 2) wherever `ai-sandbox`'s own option space reads it,
   which now includes `--force` (removed with the old plugin-conflict
   override; the message points at `--allow-plugin <id>` and
   `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`); past the passthrough boundary or a
   literal `--`, `--force` stays an opaque token like any other, and
   `--force-recreate` is unaffected. This is a breaking change with no deprecation
   period; the README's
   [passthrough boundary and the end-of-options marker](../README.md#passthrough-boundary-and-the-end-of-options-marker)
   section carries the full contract, the before/after example, and the one
   deliberate narrowing (the relocated flags no longer work inside the
   two-word `instances`/`profiles` grammar).
2. **Short-circuits** — a name that resolves to a profile short-circuits
   immediately to `detail`/`delete` (the only profile-appropriate verbs, gated
   by the per-name resolve-then-verb-gate mechanism described in step 11
   below); `profiles ls`, `profiles create`, `help`, `--version`, and
   `kill-local-ai` never touch Docker or the rest of the pipeline; `ls` and
   `instances ls` also short-circuit here but call `docker ps -a` (with stderr
   suppressed so they degrade gracefully rather than requiring the
   `check_docker` preflight in step 3 below).

   Each short-circuit runs only the **host-tool preflight** it needs
   (`require_tools`, `src/utils.sh`), before the command prints anything:
   `--version` and `help` need nothing (and are ungated by every preflight —
   `--version` reads `package.json` at runtime rather than baking the version
   in); `ls`/`instances ls` need `docker`; `kill-local-ai` needs `jq`;
   `profiles create` needs `node`. A missing tool prints one actionable
   error (the tool, what needs it, an install hint) and exits 3.
3. **Host-tool and Docker preflight** — everything past the short-circuits
   reaches profile resolution, so `require_tools docker node jq` runs first
   (exit 3 on a missing tool), plus `require_compose_v2` for the verbs that
   `docker compose up`/`build` (`create`, `start`, `enter`, `up`, `fix-ssh`,
   `build`) — exec, attach, detail, stop/delete/clean, and passthrough verbs
   skip the Compose v2 check. Then `check_docker` pokes `docker info`; on
   failure it tries `docker desktop start` once before giving up, and exits 3
   if the daemon is still down. `detail` is exempt so
   it can describe a down daemon instead of fighting it. Profile-kind dispatch
   (a name that resolves to an existing profile) is exempt entirely — it
   short-circuits in step 2 above, before this phase ever runs, rather than
   merely tolerating a down daemon like `detail` does.
4. **Resolve PROJECT_ROOT** — follow symlinks out to the real script location.
5. **Plugin safety preflight** (`plugin-safety.sh:check_plugin_safety`) — runs
   for `start`, `enter`, `up`, `create`, and `fix-ssh`, and only in mirror mode
   (`plugin_preflight_applies()` in `plugin-conflicts.sh`). It is skipped under
   a staged `$HOME` (see *Mount-aware `--test-check`* below), and
   `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` is the single bypass of the whole
   preflight. It classifies the loaded AI extensions by
   capability, then warns on stderr for unknown items and for denied items
   with no live host writer, and refuses (exit 3) only for a denylisted plugin
   with a live host writer. `--allow-plugin <id>` acknowledges an unknown item.
   When the preflight does not run (a verb or mode it does not apply to,
   `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, or a staged `$HOME`), an `--allow-plugin`
   id cannot be recorded, and a notice (silenced only by `-q`) says so instead
   of dropping it silently.
   See *Concurrency invariant* below.
6. **Compose file assembly** — always `docker/docker-compose.yaml` plus a
   dynamically-generated volume-override file (`volume-override.sh`) plus
   optional chromium and proxy overlays.
7. **XQuartz** (`xquartz.sh`) — macOS only, only when Chromium is enabled.
8. **Export host-derived env vars** — `HOST_USER`, `HOST_UID`, `HOST_GID`,
   `HOST_TZ`, `HOST_ARCH`, git user identity, `AI_SANDBOX_IMAGE_TAG`. These
   feed `docker/docker-compose.yaml`'s `${VAR}` expansions.
9. **Tool downloads** (`tool-versions.sh`) — only for build-related commands;
   resolves language runtime versions and caches tarballs the Dockerfile
   `COPY`s in.
10. **Resolve GitHub egress ranges** (`github-ranges.sh`) — only for
    `create`/`start`/`enter`/`up`/`fix-ssh`; calls `resolve_github_cidrs()`
    and exports the result as `AI_SANDBOX_GITHUB_CIDRS` before any
    `docker compose` invocation. Every other command exports it empty and
    pays no network call. See [Rule shape](#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
    below for what the sidecar does with the resolved list.
11. **Dispatch** — noun words are parsed first: `ls` for the bare grouped
    `Instances:`/`Profiles:` listing, and `instances ls`/`profiles
    ls`/`profiles create <name>` short-circuit ahead of the Docker pre-flight
    (step 3 above), same as step 2 above. `instances create <name>` does
    *not* short-circuit — it runs the full pipeline, including the Docker
    preflight, profile-installer resolution, and tool downloads, before
    reaching its dispatch arm. Otherwise a bare `<name>` argument is resolved
    to `instance`/`profile`/`unknown` (`resolve_name_kind()`); an unknown
    name errors immediately, and a profile-kind name is gated to
    `detail`/`delete` only, while an instance-kind name accepts the per-name
    word list (`PER_INSTANCE_COMMANDS` in `src/options.sh`):
    `start`/`enter`/`attach`/`fix-ssh`/`build`/`user-exec`/`root-exec`/
    `detail`/`stop`/`delete`/`clean`/`up`; any other word is forwarded to
    `docker compose <word>`. `start`/`enter`, `instances create`, and
    `fix-ssh` each call `docker compose ... up -d` and then block in
    `wait_for_container_ready()` (`src/utils.sh`) before attaching or
    reporting success — see the egress-firewall section's "gates the
    `cont-init.d` chain, not attachment" paragraph below for what that wait
    covers.

**Exit codes.** The contract lives in the `AI_SANDBOX_EXIT_*` constants
(`src/utils.sh`): `1` general failure (the default, and what a declined
confirmation returns), `2` usage error (bad or misplaced flag, bad value or
name, unknown sub-verb or name, removed flag — including `profiles create` /
`do_create` argument errors), `3` precondition unmet (missing host tool, Docker
daemon unavailable, plugin conflict, or a destructive command refused for lack
of confirmation without a TTY), `4` reserved for "instance not running" (not
emitted yet), `5` container failed to become ready
(`wait_for_container_ready()` timeout or halt). Unchanged: `detail
--test-check` exits 0/1, and a forwarded command (`user-exec`, `root-exec`,
`docker compose <word>`) passes its own exit status straight through.

**Output levels.** `qecho()` prints only under `QUIET=0` (`-v`, or the `detail`
default). `notice()` (`src/utils.sh`) is a stricter-to-suppress tier for things
a user must not be left in the dark about, such as the multi-minute first image
build: it prints by default and under `-v`, and is silenced only when the last
of `-q`/`-v` on the line was an explicit `-q` (`QUIET_REQUESTED=1`, distinct
from `QUIET=1`, which is also the quiet-by-default state). Both write to
stderr.

Keeping each concern in its own phase is what makes the otherwise large script
tractable: you can reason about each phase without tracing control flow across
the file.

## Key design decisions

### Per-variant image tagging

Image tags are keyed to the resolved profile composition (plus the effective
mirrored home), so switching profiles/capabilities selects a different tag
rather than invalidating a previously built image — see "Image tagging by
composition hash" under [Profile system](#profile-system) below for the full
derivation (`utils.sh:profile_image_suffix`) and `is_build_stale`'s freshness
check.

Because tags are shared across instances with the same composition, `clean`
is scoped to the instance: `do_clean_instance_images()` (`src/utils.sh`)
removes only the image its container ran and its current composition tag, and
keeps any image another container (running or stopped) still references,
printing a "Kept image ... (in use by ...)" line per kept image. `clean --all`
is the global sweep (`do_clean_images()`): it lists every `ai-sandbox:*` image,
asks for confirmation before anything (including this instance's teardown) is
removed, deletes exactly the images it listed, and without a TTY refuses with exit 3 unless `-y` is given.

### Plugin mount generation

The container inherits the host's `~/.claude` directory, so plugins installed
on the host are already "installed" inside the VM. The open question is where
each plugin keeps its *state* and whether that path is mounted.

`~/.config` is mounted wholesale by the base compose file, which covers any
plugin that follows XDG. On top of that, `generate_volume_override()`
(`src/volume-override.sh`) adds four mount sources, listed here
**highest-precedence first**:

1. `~/.config/ai-sandbox/volume-maps` — the machine-local escape hatch, which
   lets the user declare arbitrary mounts (`$HOME`/env vars expanded by the
   launcher). Highest, so a machine-local override always beats a shared
   profile's declaration.
2. Profile-declared `mounts:` — explicit entries from the composed profile
   YAML, carried across the Node boundary in `AI_SANDBOX_MOUNTS`. Explicit, so
   it outranks both auto-derived sources below.
3. `~/.<plugin>` dot-dir auto-mounts — for each entry in
   `~/.claude/plugins/installed_plugins.json`, if a matching `~/.<plugin-name>`
   exists it's auto-mounted at the same path inside the container. This catches
   conventions like `~/.claude-mem`.
4. `file://` marketplace auto-mounts — derived from the composed
   `marketplaces:` entries, and read-**only**, so a `file://` marketplace
   living at exactly `~/.<plugin>` resolves in favor of source 3's read-write
   mount rather than silently downgrading.

Precedence is implemented as "first claim wins" on the normalized destination
path; a losing entry that differs from the winner is dropped with a warning.
The full normative rules — the per-source table, the dedup key, and the
reserved and skipped destinations — are in
[`docs/ai-sandbox-profiles-spec.md`](ai-sandbox-profiles-spec.md)'s "Declared
mounts and mount-source precedence" section.

The generator emits a `docker-compose.generated.yaml` overlay each run — no
baked-in plugin list.

### Concurrency invariant (why plugin detection is strict about matching)

**A shared path is the hazard, not a running process.** In mirror mode the
container bind-mounts the host's `~/.claude` read-write (and auto-mounts
`~/.<plugin-name>` for each installed plugin whose directory exists; under
`--no-isolate-config` it also binds `~/.config` read-write). Any state a
plugin keeps under `~/.claude/plugins/data/<name>-<marketplace>/`,
`~/.<name>/`, or (with `--no-isolate-config`) `~/.config/<name>/` is therefore
shared with the host whether or not a host `claude` is running when the
container starts; a later host session writes to the same files. Docker
Desktop shares these binds into its Linux VM through a file-sharing layer
(virtiofs or gRPC FUSE), and POSIX advisory locks (`fcntl`/`flock`) taken on
one side are not reliably seen by the other. SQLite and similar stores depend
on those locks, so two writers across the VM boundary can corrupt the
database. `claude-mem`, which keeps a SQLite database in `~/.claude-mem`, is
the canonical example. `~/.config` (default, isolated) is a read-only lower
plus a tmpfs upper, and `~/.claude.json` reaches the container only as a
build-time snapshot, so neither is live-shared. Static mode (`--clean` or
`mode: static`) mounts none of this state, which is why the preflight is
scoped to mirror mode.

**What the preflight does.** `plugin-safety.sh` scans what would be loaded and
classifies each item by capability rather than by whether a process is
running:

- *Sources.* `enabledPlugins` and `hooks` from `~/.claude/settings.json`,
  `$PWD/.claude/settings.json` and `$PWD/.claude/settings.local.json` (local
  over project over user); `mcpServers` from `~/.claude.json` (user and
  per-project) and `$PWD/.mcp.json`; `installed_plugins.json` for each
  plugin's `installPath`; `known_marketplaces.json` to verify official-plugin
  allowlist entries; and profile-declared plugins (`AI_SANDBOX_PLUGINS`), so a
  plugin a profile installs takes part in the scan even when it is not yet
  installed on the host (it is then classified by the lists only, otherwise
  `unknown`; a bare profile name equal to the name part of a denylisted key
  resolves to that key and classifies `denied`, so it can lead to the
  live-writer refusal like any other denied item). When `$PWD` is a
  subdirectory of a git repository, the scan also reads the repository root's
  `.claude/settings.local.json` (as `local` scope, below the `$PWD` local file
  in precedence), its `.mcp.json`, and the
  `~/.claude.json` `projects[<root>]` entry (`_ps_project_root()`). Claude
  Code reads `settings.local.json` from the repository root, but the docs are
  silent on where it resolves `.mcp.json` and `projects[<path>]` from a
  subdirectory, so both locations are scanned (a superset: fail toward
  scanning more). The root `.claude/settings.json` is deliberately not read,
  because Claude Code reads that file from the launch directory only. A missing
  file is skipped silently; malformed JSON warns once and is skipped. When a
  settings-scope file (`settings.json` or `settings.local.json`) fails to
  parse, the preflight also prints a warning-only "plugin scan was
  incomplete" line, because plugins enabled in that file, denylisted ones
  included, were not checked; it never changes the refusal decision.
- *Items.* A plugin (`<name>`), a standalone MCP server (`mcp:<name>`), or a
  standalone hooks block (`hooks:user|project|local`).
- *Classes.* A plugin's runtime capabilities are `hooks`, `mcp`, `lsp`, `bin`,
  and `other` (declarative skills, commands, agents, and output styles add
  none). `other` marks a `plugin.json` top-level key outside
  `PLUGIN_SAFETY_MANIFEST_KNOWN_KEYS`, so a manifest field the classifier does
  not know fails toward `unknown` rather than `safe`.
  The first matching rule decides: `denied` (the full `name@marketplace` key
  is on the denylist), `allowed` (on the allowlist; for `claude-plugins-official`
  entries the marketplace is verified as the GitHub repo
  `anthropics/claude-plugins-official`; and, whenever the plugin has a
  recorded `installPath`, that path must have the shape
  `*/plugins/cache/<marketplace>/<name>/<one segment>`, else the entry is
  dropped to capability classification; `flow@sdlcforge` has no marketplace
  verification, the rationale being in the source), `safe` (no runtime
  capabilities), otherwise `unknown` (including an unreadable `installPath`).
  A standalone MCP server or hooks block is never `safe`; in V1 it is always
  `unknown`.
- *Lists (V1).* The denylist is exactly `claude-mem@thedotmack`, matched on
  plugin and marketplace together; a `claude-mem` from another marketplace is
  classified by its capabilities like any other plugin (its `~/.claude-mem`
  path is still listed in the warning). The allowlist is `flow@sdlcforge`,
  `github@claude-plugins-official`, and `security-guidance@claude-plugins-official`.
  Each entry carries a rationale comment in the source.

The decision matrix, evaluated in order:

| Condition | Result |
|---|---|
| `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, or a staged `$HOME` | skip |
| A `denied` item **and** a live host writer | **refuse**, exit 3 |
| A `denied` item, no live host writer | warn, then proceed |
| An `unknown` item not yet acknowledged | warn, then proceed |
| Otherwise | proceed silently (safe and allowed items are listed under `-v`) |

A *live host writer* is a host process that `gather_plugin_conflicts()`
classifies as `claude`, or a `worker` whose identity matches a denied plugin
(`plugin_worker_matches()`). Besides the recorded `installPath`, that matcher
roots a denied plugin's workers at the plugin cache
(`~/.claude/plugins/cache/*/<name>`, deliberately not scoped to one
marketplace), its marketplace checkout (the `source` directory from the
marketplace's `marketplace.json`, falling back to the marketplace root), and
`~/.claude/plugins/data/<name>-<marketplace>`. Any host `claude` other than
ai-sandbox itself and its parent counts, including an ancestor `claude` that
invoked ai-sandbox (for example a Flow sandbox-mode session, whose hooks and
worker write the denied plugin's shared state); this is intended. The accepted
residual gap is an orphaned child with an unrelated program identity (such as
`claude-mem`'s `chroma-mcp`), which cannot be attributed without any-token
matching. The refusal names the denied items and the writer
PIDs and points at `ai-sandbox kill-local-ai`. Warnings go to stderr and are
not suppressed by `-q`; they list the safe and allowed items, each flagged
item with its capabilities and shared-state paths (an MCP server or hooks
block has no derivable path, so the warning says any state it writes under
`~/.claude` or `~/.<name>` is shared), the database-corruption risk, and the
remedy: `--allow-plugin <id>`, or `--clean`/static mode.

**Acknowledgements.** `--allow-plugin <id>` (repeatable; accepted for `start`,
`enter`, `up`, `create`, and `fix-ssh`) records an item in
`<config base>/ai-sandbox/allowed-plugins`, next to `volume-maps`, where the
base is `$XDG_CONFIG_HOME` only when it is an absolute path (a relative or
empty value is ignored, per the XDG spec) and `$HOME/.config` otherwise. The
store takes `#` comments and two line formats: a legacy bare `<id>` line,
which matches an item by id alone, and a bound `<id> <name@marketplace>
<capabilities>` line, which matches only while the item's id, key, and
capabilities all equal the recorded values (so the warning returns after a
capability or marketplace change); a line with any other field count is
ignored. New records are bound lines. It is syntax-checked at
parse time (a bad id exits 2), appended only when the preflight runs, and
suppresses the warning for that `unknown` item on later runs. Nothing is
recorded for an id with no currently loaded row (a warning is printed
instead); an id already in the store is not appended again; a failed
directory creation or write prints a warning and does not fail the preflight
(an id passed on the command line still suppresses its warning for that run).
There is deliberately no lock: each record is one short `O_APPEND` line, far
below `PIPE_BUF`, so concurrent appenders cannot interleave, and a duplicate
line is harmless. It is a
preflight acknowledgement only: it is deliberately kept out of
`AI_SANDBOX_CONFIG_JSON`, container labels, `running_config_matches()`, and
`restore_saved_config()`. Acknowledging a `denied` item does **not** lift the
refusal, and `--allow-plugin <id>` for a denied id records nothing: it prints a
note that the acknowledgement does not apply to denied items. `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` is the only bypass, and it skips the
whole preflight.

**Scan-incomplete notice and `mktemp`.** `check_plugin_safety()` captures the
classifier's stderr in a temporary file so it can tell whether a settings-scope
parse warning occurred. If `mktemp` fails, the classifier still runs with its
stderr uncaptured (its warnings go straight to the terminal): only the
scan-incomplete notice is lost, and the refusal decision is unchanged.

**Profile plugins are scanned.** `src/index.sh` derives `AI_SANDBOX_PLUGINS`
from the resolved (CLI-merged) `PROFILE_JSON` immediately before the preflight
runs, so `_ps_enumerate_profile_plugins` sees every plugin the profile declares
in a normal invocation. A bare profile name equal to the name part of a
denylisted key (V1: `claude-mem`) resolves to that key and classifies `denied`;
like any denied item it triggers the live-writer refusal when a host writer is
live, and only warns otherwise. The later `AI_SANDBOX_*` exports are unchanged.

**Accepted risk: Claude's own state and shared text files.** In mirror mode
the host and the sandbox both write Claude Code's own state under the shared
`~/.claude` bind: session transcripts (`projects/`, `sessions/`),
`history.jsonl`, `file-history/`, `todos`/`tasks`, `settings.json`, and other
`~/.claude`-style shared text files. This is an *accepted*, documented risk,
by explicit decision. The worst case is lost or interleaved writes: these are
plain text (append-only JSONL or small whole-file rewrites) and are not
lock-dependent databases, so they cannot be corrupted into an unusable state
the way a SQLite-like store can. The preflight has no check for it and does
not warn about it. Databases and SQLite-like state (denylisted plugins, and
unknown stateful plugins) are the corruption risk the preflight addresses.

**Why process matching is still strict.** The live-writer test and
`kill-local-ai` both act on real processes, so a false positive either
refuses a start it should not or offers to kill an unrelated process.
Matching precision matters. Earlier versions used loose substring matching and
flagged unrelated processes — most memorably `CURSOR_WORKSPACE_LABEL=
github-toolkit` being flagged as a `github` plugin worker — and a later
path-component/argv-token form still matched a shell whose argv merely
contained a plugin-like path segment. The current form classifies a process by
its *program identity* only, in `_classify_host_ai_processes()`: argv[0], or
the first non-option argument when argv[0] is a script interpreter (`node`,
`bun`, `deno`, `python*`, `sh`/`bash`/`zsh`; a shell run with `-c` has no
script, so its identity stays the shell). Arbitrary later argv tokens and
env-like text are never consulted. A process is a **claude** process when its
identity's basename is exactly `claude`, and a **plugin worker** when its
identity lies under `~/.claude/plugins/` or a recorded plugin `installPath`, or
its basename equals an installed plugin name. For the preflight's live-writer
test only, and only for a *denied* plugin, `plugin_worker_matches()` adds two
more roots: the plugin's marketplace checkout and
`~/.claude/plugins/data/<name>-<marketplace>` (the data directory is where the
hazardous shared state lives). Matching stays program-identity-based, never
substring or any-token; `gather_plugin_conflicts()` itself is unchanged.

This is the one shared host-AI-process matcher: `gather_plugin_conflicts()`
feeds the preflight's live-writer test, `detail`, and `kill-local-ai` alike, so
all three agree on what counts as a host writer. `kill-local-ai` lists the matched processes and
asks for confirmation before signalling anything (`--dry-run` only lists;
without a TTY it refuses with exit 3 unless `-y` is given). It fixes the
confirmed PID set up front and, on each of its retry attempts, re-derives the
current matches and signals only the confirmed PIDs still matched, so a PID
that exited (and may have been reused) is never signalled.

Only one direction is currently enforced, and only for denylisted plugins:
a live host writer blocks the container from starting. The reverse (launching
host `claude` while the container is live) is on the user, and the warning for
a denied item says so. The lockfile-based symmetric enforcement
is planned — see `next-steps.md`.

### Docker access: proxy, not socket or DinD

Agents sometimes need Docker from inside the sandbox. Mounting `docker.sock`
would give the container root on the host (trivially escapable via
`docker run --privileged`). Docker-in-Docker is heavy and fragile.

Instead, the `docker` capability (granted via `--profile docker`) attaches a
`tecnativa/docker-socket-proxy` sidecar on a private Compose network and
points the sandbox at `DOCKER_HOST=tcp://docker-socket-proxy:2375`. (The old
standalone `--docker` flag now hard-errors at parse time, redirecting the
caller to `--profile docker` — see [Command flow](#command-flow) above.) The
proxy exposes a whitelisted subset of the Docker API.
`docker/docker-compose.proxy.yaml` is the source of truth for which endpoints
are enabled.

This is framed in `README.md` as a mitigation, not a security boundary — with
`CONTAINERS=1` + `POST=1` a hostile workload inside can still escape via e.g.
`docker run -v /:/host`. Enable only when the workload is trusted.

Since the full-config-restore work, this escape has a durability consequence
worth calling out: Docker labels are fixed at container-create time, so a
workload that escapes this way has enough host Docker access to recreate the
container with a poisoned `ai.sandbox.config` label — and that label is now
durable, restored on every subsequent per-instance command via
`restore_saved_config` (see [Config persistence and restore](#config-persistence-and-restore)
below). What was previously a one-shot compromise becomes self-perpetuating
across future, otherwise-clean sessions. This is particularly relevant in the
default `mirror` mode, where `~/.claude` is bind-mounted read-write from the
host.

The persisted `ai.sandbox.docker-proxy` label has a second, independent
durability mechanism beyond config-label restore: `is_docker_proxy_label_true`
(`src/utils.sh`) reads that label directly and, when this invocation's own
profile resolution would otherwise compute `EFFECTIVE_PROXY=false` (e.g. a
docker-capability-granting profile has since become unresolvable, or a
directly-passed `--profile` no longer declares the capability), forces
`EFFECTIVE_PROXY` back to `true` — independent of whether `restore_saved_config`
itself ran or what it restored. This fallback is deliberately scoped by
`should_force_proxy_label_fallback` (`src/utils.sh`), gated on `CMD` and, for
four of those CMDs, on `CONFIG_FLAGS_PROVIDED`:

- `stop`, `delete`, `clean` — applied unconditionally. These commands tear
  down or pause whatever composition *actually exists*; there is no
  legitimate "explicit invocation" story for e.g. `delete` to act on a
  different composition than what was actually created, so the persisted
  label always wins.
- `fix-ssh`, `start`, `enter`, `up` — applied only when this invocation's
  `CONFIG_FLAGS_PROVIDED != "true"` (a bare restore/resume, not a
  composition change this run itself explicitly requested). When this
  invocation *does* pass an explicit composition-changing flag (e.g. `start
  --profile no-docker`), the fallback is skipped so the explicit choice —
  including deliberately dropping the `docker` capability — actually takes
  effect, per the "explicit invocation always wins" invariant described in
  the Matches part of [Config persistence and restore](#config-persistence-and-restore)
  below.
- Every other CMD (`create`, `detail`, `build`, `user-exec`, `root-exec`,
  `attach`) is outside the fallback's scope entirely — `create` has no prior
  container/label to consult, `detail` never consumes `EFFECTIVE_PROXY`, and
  the rest never touch composition.

`is_docker_proxy_label_true` has a second, independent caller beyond the
durability fallback above: `start_consent_gate()` (`src/utils.sh`) reads the
same label on the **stopped**-instance decline branch to detect a case the
fallback above does not cover — this invocation's own resolved composition
(`EFFECTIVE_PROXY`) would drop the `docker` capability while the persisted
container still carries the sidecar (e.g. a `docker`-capability instance
later started with a non-docker profile set). Falling through to the
ordinary `up -d --no-recreate --remove-orphans` keep-branch there would tear
down the `docker-socket-proxy` sidecar out from under the unchanged
`ai-sandbox` container, which still expects it — `firewall-init` then fails
against the missing sidecar and the container halts. `start_consent_gate()`
instead aborts before any `up -d` in that case, leaving the container and its
sidecar untouched, with a message pointing at re-running with `--yes` (or
answering `y`) to recreate with the capability actually dropped. See the
"Matches" part of [Config persistence and
restore](#config-persistence-and-restore) below for the consent gate's other
abort condition (a dead recorded SSH socket) and how the two interact.

See [Config persistence and restore](#config-persistence-and-restore) below
for the full label/restore contract.

### Egress firewall: default-deny, enforced by a privilege-isolated sidecar

The outbound firewall was, for most of this project's life, present but
inert: `docker/init-firewall.sh` existed and was baked into the image, but
nothing ever invoked it, the container was never granted `CAP_NET_ADMIN`, and
even a manual run would only ever have appended `ACCEPT` rules without a
default-deny policy — so egress was completely open regardless. Fixing that
required two things: actually applying a default-deny policy, and applying it
from somewhere the sandboxed agent cannot undo.

**Why the firewall isn't applied by `ai-sandbox` itself.** The `ai-sandbox`
container carries a broad `${HOST_USER} ALL=(ALL) NOPASSWD: ALL` sudo grant
(needed for `sandbox-volumes` and other host-identity mirroring). If that
container also held `CAP_NET_ADMIN`, any in-container command — including a
prompt-injected agent action — could run `sudo iptables -F` and instantly
disable the whole allow-list. So `ai-sandbox` deliberately never holds
`CAP_NET_ADMIN`; the capability instead lives on a dedicated, short-lived
`firewall-init` sidecar service (`docker/docker-compose.yaml`) that shares
`ai-sandbox`'s network namespace (`network_mode: service:ai-sandbox`),
applies `docker/init-firewall.sh` into that shared namespace exactly once via
`docker/init-firewall-sidecar.sh`, verifies the rules actually landed, and
exits. This mirrors the [Docker access](#docker-access-proxy-not-socket-or-dind)
sidecar pattern immediately above: the privilege is held by a container the
agent cannot reach, not by the container it runs in.

**Handshake between the two containers.** `ai-sandbox`'s
`03-init-firewall` cont-init stage blocks every later init stage
(credential writes, plugin setup) until the sidecar confirms the firewall is
applied. The two sides coordinate over a shared `firewall-handshake` volume
using a per-boot nonce: `03-init-firewall` generates a fresh token as its
very first action and writes it to a well-known path; the sidecar waits for
that token, applies and verifies the rules (including a second, independent
verification of the mirrored IPv6 policy — see below), then echoes the same
token back as the content of its completion marker. `03-init-firewall`
accepts a marker only when its content matches the token it generated *this*
boot. Content comparison — not marker existence — is what makes the
handshake race-free *within* a single boot: a stale-content marker can never
be mistaken for current-lifecycle completion, regardless of which container
reaches its checkpoint first.

**Closing the restart gap: a host-side reset before every (re)start.**
Content comparison alone does not make the handshake race-free *across* a
`stop`/`start` boundary. The `firewall-handshake` volume persists across
`stop`/`start` (only `delete`/`clean` remove it), so a previous lifecycle's
`expected-token`/`applied`/`applied-ipv6` files are still present the
instant a restart's containers start; the sidecar's wait loop treats mere
file *existence* as sufficient to read the token, and — because the sidecar
only needs `ai-sandbox`'s network namespace to exist while `03-init-firewall`
runs much later in `ai-sandbox`'s own `cont-init.d` chain — it can reliably
read that stale, previous-lifecycle token before this boot's
`03-init-firewall` has overwritten it, defeating the (otherwise-correct)
comparison specifically on a restart. `reset_firewall_handshake()`
(`src/utils.sh`) closes this by clearing the previous lifecycle's
`expected-token`, `applied`, and `applied-ipv6` files from the volume before
either container starts, so there is no window in which a stale value can be
observed; it is a no-op (and never creates the volume) when the volume
doesn't yet exist, and is best-effort otherwise — a failure to clear only
returns that one boot to the pre-fix, fail-closed-but-spuriously-refusing
behavior, never to a fail-open one. It runs before every `up -d` that
(re)starts the pair: `src/utils.sh`'s `fix_ssh()`, `src/create.sh`'s
`do_create()`, and `src/index.sh`'s `start`/`enter` arm — except that the
`start`/`enter` call is skipped, via `should_reset_firewall_handshake()`
(evaluating `is_container_running()` together with `container_config_drifted()`
— the same drift predicate `start_consent_gate()` uses to decide whether
`start`/`enter` needs to prompt; see the "Matches" part of [Config
persistence and restore](#config-persistence-and-restore) below), when the
instance is already running with a matching config. In that no-op case `ai-sandbox`
itself is not recreated, so `03-init-firewall` never reruns to regenerate a
fresh token — clearing the still-valid existing one would instead strand the
sidecar's own harmless restart (`docker compose up -d` restarts the
one-shot `firewall-init` service on every invocation regardless of whether
`ai-sandbox` itself changes) with no token to find, turning a routine
`enter` into a spurious `firewall-init` failure.

This handshake gates the `cont-init.d` chain, not attachment by itself: the
container is `docker exec`-able the moment s6-svscan starts. `ai-sandbox
start`/`enter`/`instances create`/`fix-ssh` no longer attach, or report
success, right after `up -d` the way they once did: `wait_for_container_ready()`
(`src/utils.sh`) polls a per-boot completion marker — written by a final,
gated `cont-init.d` stage, `12-mark-boot-complete`, once every earlier stage
has run — after every `up -d` that (re)starts the `ai-sandbox`/`firewall-init`
pair, and blocks until this boot's whole chain has finished, the container
stops (the firewall-failure halt then surfaces as a clear error instead of a
silent early attach), or the wait times out (`AI_SANDBOX_START_READY_TIMEOUT`,
default 300s; see "Command flow" above and the launcher code paths listed
there). This closes the race a racing `enter` used to be exposed to
(followup fFSX). A *raw* `docker exec`, issued outside the launcher, is
unaffected — no launcher-side gate can see it, and it can still land before
the firewall is confirmed. Egress, however, is default-deny from the moment
the sidecar *reaches its baseline commit*, not from the moment the handshake
completes: the sidecar's first action, before it waits for the token, is
to commit a minimal baseline (see "Rule shape" below), and from then on
the namespace only ever moves between closed rulesets. A raw `docker exec`
session that attaches early is therefore blocked rather than open,
**provided the sidecar reaches that baseline commit**. If the
sidecar never starts, or dies before committing the baseline, the
namespace has no filter rules at all for the whole of `03-init-firewall`'s
wait (`AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`, default 60s) plus the kill-grace
period that follows a subsequent halt — a measured, known gap for a raw
`docker exec` during that window (see "Halting on firewall failure" below
for the halt timing), not merely theoretical; the launcher itself no longer
attaches during this window either, since it waits on the same completion
signal. Two open intervals remain for a raw `docker exec` specifically,
both bounded: the time between the
`ai-sandbox` container's start and a *successful* sidecar's start (Compose
starts the sidecar only once `ai-sandbox`'s namespace exists) — about
0.2 s, measured at a median of 182 ms and a maximum of 212 ms over 12
boots, recorded as the [pre-sidecar egress
window](next-steps.md#pre-sidecar-egress-window-w1) — and the
sidecar-failure case described above, bounded by the wait timeout plus
kill grace rather than by this 0.2 s figure.

**Binding the marker to this boot (security-001, followup task 005).** A
bare marker-existence check is not, by itself, proof that *this* boot wrote
it. Before the start-restart-idempotency plan's phase 3,
`should_reset_firewall_handshake()`'s drift check did not see every trigger
Docker Compose can use to recreate the `ai-sandbox` container — a
`volume-maps` edit, a new `~/.<plugin>` dot-dir, a changed `file://`
marketplace path, or a same-tag image rebuild could all change Compose's own
service-config hash without changing anything the old field-by-field label
comparison compared (see "Why a file, not a label" in
[`docs/ai-sandbox-profiles-spec.md`](ai-sandbox-profiles-spec.md), which
documents the same class of gap for a different label). **That specific gap
is now closed:** `should_reset_firewall_handshake()` inherits
`container_config_drifted()` (`src/utils.sh`), which compares Compose's own
`config --hash` output and the container's image ID directly rather than a
fixed label list, so all four triggers above are detected as drift and
routed through `start_consent_gate()`'s prompt instead of silently
recreating — see the "Matches" part of [Config persistence and
restore](#config-persistence-and-restore) below. A recreate of this kind
reaching the code path below without the reset having run is no longer
expected.
What follows is now defense-in-depth for a narrower residual that no drift
predicate can observe, because it never touches Compose's rendered config at
all: a session with root inside the container forging the boot-complete
marker's own mtime. On that path the recreated container mounts the same,
persistent `firewall-handshake` volume, which can still carry the
*previous* boot's `boot-complete` marker.
`wait_for_container_ready()` closes this by also comparing the marker's own
mtime against the container's current `.State.StartedAt` — both read from
the same Docker VM kernel clock, so no clock-skew handling is needed — and
treating a marker older than the current boot exactly like "not yet
present" (kept polling) rather than as an immediate success. The guarantee
above is therefore "never stale across a boot this code path observes",
not an unconditional "never stale": see `src/utils.sh`'s
`_boot_complete_marker_is_current()` for the mechanism. The comparison is
by mtime, which a session with root inside the container — `${HOST_USER}`
has passwordless sudo there — can forge without needing this boot's own
firewall confirmation: a future-dated `touch`, or a symlink to a path
whose mtime always reads as current (e.g. a procfs entry), both pass the
freshness check on every later boot, since `12-mark-boot-complete`'s
plain `: >` write follows a planted symlink rather than replacing it, and
`reset_firewall_handshake()` only clears the marker on the restarts
`should_reset_firewall_handshake()` itself detects — not on an
in-container-root forgery, which by construction leaves Compose's own
config, and therefore `container_config_drifted()`'s answer, untouched. A
single in-container-root forgery can therefore persist across multiple later
lifecycles, not just the one that planted it, until a detected restart
clears it. This is unchanged from the pre-signal state for anyone who
already has root in the container (no new capability is granted, and
egress is still default-deny once the sidecar's baseline commits — see
above), and the signal was never meant to defend against a hostile
in-container root, only benign boot-timing races; out of scope for this
task, recorded here rather than left undocumented. Also cached, once per
`wait_for_container_ready()` call: `started_at` is read at the top of the
wait and reused for every poll, so a second silent recreate racing a
single in-flight wait is compared against the first recreate's boot, not
the newest one — a narrower, lower-likelihood variant of the same
once-per-call caching pattern `sandbox_container_name()` already uses
elsewhere in this codebase.

**Halting on firewall failure.** When `03-init-firewall` cannot confirm the
firewall (its wait times out), the boot stops right there. No later
`cont-init.d` stage does any work, no s6 service starts, and the container
exits nonzero within a few seconds of the failure. Three pieces make that
happen:

- `03-init-firewall` halts the container itself. It prints `refusing to
  start the sandbox without a confirmed egress firewall`, followed by
  `halting the container boot`, writes exit code 1 to
  `/run/s6-linux-init-container-results/exitcode`, and calls
  `/run/s6/basedir/bin/halt`. This halt does not depend on
  `S6_BEHAVIOUR_IF_STAGE2_FAILS`, so a runtime override of that variable
  cannot reopen the boot. The exitcode file and `halt` binary are
  documented s6-overlay v3 interfaces, but calling `halt` and then exiting
  from *within a `cont-init.d` script* — rather than from a service finish
  script, the case the s6-overlay README documents — is verified
  empirically against s6-overlay v3.2.3.2 rather than guaranteed by that
  documented interface (blocking instead of exiting was tried and
  deadlocks: stage-3's `rc.shutdown` waits on the s6-rc lock the blocked
  runner itself holds). Re-verify this sequencing against any future
  s6-overlay base-image bump.
- s6-overlay cannot act on the halt until its `cont-init.d` runner finishes,
  and the runner still steps through every later script first. So every
  stage ordered after `03-init-firewall` starts by calling
  `/usr/local/libexec/ai-sandbox/require-egress-firewall`. That gate exits
  nonzero, and logs `[<stage>] not running: …`, unless `03-init-firewall`
  wrote this boot's confirmation file (`/run/ai-sandbox/egress-firewall-confirmed`).
  `03-init-firewall` deletes that file before it starts waiting and recreates
  it only after the handshake succeeds. `test/unit/cont_init_firewall_gate_spec.sh`
  fails if a new stage omits the gate, so new stages are covered too.
- `docker/Dockerfile.base` sets `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`.
  s6-overlay's default (unset) behavior for a failed `cont-init.d` script is
  to run every remaining stage and still report the container as started. At
  `=2` the failed stages fail the `legacy-cont-init` oneshot, so s6 starts no
  services and halts the container. This is the backstop if
  `03-init-firewall` dies before it can request the halt, and it is what
  makes a failure in any other stage fatal. The setting is baked into the
  image layer (not the Compose `environment:` block) so a compose-file edit
  can't silently drop it. It's inert on the `firewall-init` sidecar itself,
  which sets `entrypoint: []` and never runs `/init`.

Before this change (FCGy), `=2` was the only mechanism. The halt came only
after every later stage had run with an unrestricted default-ACCEPT `OUTPUT`
policy: `04-write-credentials`, `05-install-claude`, `06-overlay-playground`,
`10-plugin-setup`, and `11-flow-tools-provision`.
`test/integration/firewall_fail_closed_spec.sh` guards the current behavior.
If `S6_BEHAVIOUR_IF_STAGE2_FAILS` is overridden to `0` at run time, the
gated stages still do nothing and the container still halts, but s6-overlay
then counts `legacy-cont-init` as successful and may start s6 services for a
moment before the pending halt stops them. The image defines none today.

**Rule shape.** The final ruleset is a list of explicit `ACCEPT` entries —
loopback, the configured DNS resolvers, GitHub
(matched by an unconditional `140.82.112.0/20` floor CIDR plus a
dynamically host-resolved list of GitHub's other published IPv4 ranges —
see "GitHub's range list" below — rather than a single resolved IP, since
GitHub sits behind heavily weighted DNS round-robin, including several
Azure-fronted addresses outside that floor, and a one-shot hostname
resolution would allow-list only whichever backend happened to answer
first), Anthropic (also matched by CIDR, `160.79.104.0/23`, for an
independent reason: Anthropic's own published documentation states this
range "will not change without notice" and ARIN whois confirms it as a
direct allocation to Anthropic, PBC — a single rule covers both
`anthropic.com` and `api.anthropic.com` without depending on which IP either
hostname happens to resolve to at container-init time), a per-boot
`getent`-resolved `proxy.golang.org` entry serving the optional `flow`
plugin's tooling (unconditional like the GitHub/Anthropic entries above, but
scoped to one specific optional consumer rather than the tool's own baseline
operation — a deliberately distinct third posture, see [Flow-tools
provisioning: the `11-flow-tools-provision` stage and its firewall
entry](#flow-tools-provisioning-the-11-flow-tools-provision-stage-and-its-firewall-entry)
below), a per-boot `getent`-resolved `registry.npmjs.org` entry serving
`05-install-claude`'s runtime `bun install` fallback for images where the
`claude` binary is missing (followup AK1Z) — unlike the entries above, this
one is added only when that pre-baked binary is actually absent
(security-002), because every address `registry.npmjs.org` resolves to sits
behind Cloudflare's shared anycast edge, routed by SNI/Host header rather
than destination IP: an unconditional per-IP `ACCEPT` there would function as
an `ACCEPT` for any hostname an attacker can get Cloudflare to front from
that same edge, not only `registry.npmjs.org`, for the whole container
lifetime, so the rule is added only when `05-install-claude`'s fallback can
actually run — which, on every image built from the project's current
`docker/Dockerfile.base`, is never, since that image always pre-bakes
`claude` at build time (resolved per-boot rather than pinned to a CIDR for
the same reason as `proxy.golang.org` above: Cloudflare gives this host no
narrow, dedicated range of its own), the `docker`
capability's socket-proxy sidecar when active, and `network.allow`/marketplace
hosts — ending with a logged catch-all `DROP` on `OUTPUT`. A mirrored `ip6tables` policy (loopback plus a
logged catch-all `DROP`, deliberately with no other `ACCEPT` entries — no
currently allow-listed host is confirmed IPv6-reachable, and this project is
Docker-Desktop/macOS-focused where IPv6 egress isn't part of the supported
surface) closes the equivalent IPv6 gap, guarded so a host without
`ip6tables` at all simply skips it rather than failing. Only `OUTPUT` is
restricted; `INPUT`/`FORWARD` keep their default `ACCEPT` policy, since
return traffic on already-established outbound connections isn't gated by
the `OUTPUT` restriction either way.

**GitHub's range list.** `github.com` and its Azure-fronted endpoints don't
sit behind one narrow CIDR the way Anthropic's API does, and the old
single, hand-maintained `140.82.112.0/20` rule missed a meaningful share of
what `github.com` actually resolves to. `140.82.112.0/20` is kept as an
unconditional floor — applied regardless of any other input, so an unset or
empty range list can never regress below that baseline — and every command
that brings the `firewall-init` sidecar up (`create`, `start`, `enter`,
`up`, and `fix-ssh`) additionally resolves a dynamic list of GitHub's own
published IPv4 ranges, host-side, and exports it as `AI_SANDBOX_GITHUB_CIDRS`
(a `|`-joined list, empty meaning "floor only"), consumed only by that
sidecar — see [Env-var passthrough pattern](#capability-driven-dynamic-firewall-rules)
below for why this is the one variable in this family declared on
`firewall-init` alone. `src/github-ranges.sh`'s `resolve_github_cidrs()`
produces the list from the IPv4 entries of the `web`, `api`, and `git` keys
of GitHub's own `https://api.github.com/meta` document — never the
`actions` key (thousands of broad, shared Azure CIDRs not specific to
GitHub) or `importer` — deduplicated and capped, currently landing in the
high 70s to low 90s of entries (78 in the repo's vendored snapshot)
depending on what GitHub currently publishes. It tries, in order: a fresh
cache under `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/` (TTL on the order
of 24h, overridable for testing); a short-timeout live fetch of the meta
document, which refreshes the cache on success; the stale cache if the
fetch fails; and, if there is no cache at all, a git-tracked vendored
snapshot (`docker/github-meta-ipv4.txt`) shipped in the repo. Every
entry from every source — live-fetched, cached, or vendored — is validated
as well-formed IPv4 or IPv4 CIDR before use, and `docker/init-firewall.sh`
re-validates each entry it receives a second time and applies the same
three port rules (22, 443, 80) to the staging chain for the floor CIDR and
every distinct, validated, non-floor entry alike — same ports, same
`ACCEPT` behavior, same relative ordering. The floor's three rules still
land via an ordinary `iptables -A` call; the non-floor entries, whose count
is externally controlled and can reach into the hundreds, are instead
appended in a single batched `iptables-restore --noflush` payload rather
than a per-entry `iptables -A` loop, for performance (see "Build in staging
chains" below) — a mechanism difference only, not a rule-shape difference:
the rules it produces are unchanged in shape, ordering, and semantics.
Resolution is never fatal and never blocks `start`/`create`: a failure at
any stage simply falls through to the next source, and a boot with none of
them reachable still gets the `140.82.112.0/20` floor. Every other
per-instance command (`detail`, `stop`, `delete`, `clean`, `user-exec`,
`root-exec`, `attach`, `build`, `ls`) skips resolution entirely and exports
the variable empty, so those commands never pay the network call.

**GitHub web/asset subdomain coverage (followups `ciX4`/`KMrt`, resolved).**
Whether ai-sandbox's in-container traffic needs explicit coverage for
GitHub's web/asset subdomains — `raw.githubusercontent.com`,
`*.githubassets.com`, `objects.githubusercontent.com`,
`avatars.githubusercontent.com`, etc. — beyond the git/API CIDR ranges above
was an open question for a while (`docker/init-firewall.sh`'s former
"remains an open, undecided question" comment). It is now resolved, with no
code change required: GitHub's own `https://api.github.com/meta` document
lists `185.199.108.0/22` under its `.web` key, so `resolve_github_cidrs()`
already includes it in `AI_SANDBOX_GITHUB_CIDRS` whenever resolution succeeds
(live fetch or the vendored `docker/github-meta-ipv4.txt` fallback both carry
it — confirmed present in the vendored snapshot). All four subdomains above
were independently confirmed (via `dig +short A`) to resolve exclusively
inside that `/22`, and RIPE whois for the block confirms it is GitHub's own
dedicated allocation (`netname: US-GITHUB-20170413`, `org: GitHub, Inc.`),
not a shared CDN edge that would need the `registry.npmjs.org`-style
capability gate above. Separately, an empirical check of the one in-container
consumer that could plausibly need these hosts — `10-plugin-setup`'s `claude
plugins marketplace add`/`install`, which drives Anthropic's own
marketplace/plugin machinery under this firewall — found it reaches GitHub
only through ordinary git/web endpoints already inside the `140.82.112.0/20`
floor; a real instance booted with a GitHub-hosted marketplace, exercised
through `marketplace add`/`update`, `plugin update`, and a fresh `plugin
install`, never contacted `185.199.108.0/22` or any other unlisted host.
`src/tool-versions.sh`'s `raw.githubusercontent.com` fetches
(`resolve_and_download_tools()`) are unrelated to this question: they run
host-side during image build, never subject to this firewall. See
`docker/init-firewall.sh`'s section 2 comment (near the removed leading-dot
entries) for the full evidence trail.

*When* that ruleset takes effect matters as much as what it contains,
because a raw `docker exec` into `ai-sandbox` never passes through the
launcher. `docker/init-firewall.sh` never flushes the live `OUTPUT` chain
and rebuilds it in place (which used to leave it open for the length of the
rebuild, on every boot and on every sidecar re-run). Instead:

- **Baseline first.** The sidecar's first action, before its token wait, is
  `init-firewall.sh --baseline`: one atomic `iptables-restore` commit of
  loopback, UDP/TCP 53 to the configured resolvers, and a catch-all `DROP`
  logged with its own `ai-sandbox-baseline-DROP: ` prefix (IPv6: loopback
  plus a catch-all). It needs no DNS lookup, and it is skipped when the full
  ruleset is already live. Docker's embedded resolver forwards upstream
  queries from inside this namespace, so the DNS rules are what keep the
  script's own hostname lookups working under the baseline.
- **Build in staging chains.** Every allow-list rule is appended with an
  ordinary `iptables -A` — so hostname resolution and the per-rule
  best-effort `|| true` behave exactly as before — but to unreferenced
  staging chains (`AIS_STAGE_OUTPUT`, `AIS_STAGE_WEB_SEARCH`, …), while the
  baseline (first boot) or the previous full ruleset (re-run) keeps
  governing traffic. GitHub's non-floor CIDR entries (see "GitHub's range
  list" above) are the one named exception to that ordinary-`iptables -A`
  pattern: since that list's size is externally controlled and can reach
  into the hundreds, those entries are appended to `AIS_STAGE_OUTPUT` in a
  single batched `iptables-restore --noflush` payload instead, avoiding
  hundreds of subprocess forks on every sidecar boot. The GitHub floor CIDR
  and every other allow-list block in the file are unaffected and still use
  ordinary `iptables -A`.
- **Promote atomically.** The staged chains are read back, renamed to
  `OUTPUT` / `AI_SANDBOX_*`, and committed as the whole filter table in one
  `iptables-restore` call. The image's iptables uses the `nf_tables`
  backend, where that commit is a single transaction; a failed commit, or
  an abort anywhere earlier, leaves the previous closed ruleset in place.
  The IPv6 table, which has no allow-list to build, is committed the same
  way.

This matters beyond boot: `docker compose up -d` restarts the one-shot
sidecar on every idempotent `start`/`enter` (see "Closing the restart gap"
above), so the sidecar re-runs against a live session routinely. Because
the baseline is skipped when the full ruleset is live and the swap is
atomic, such a re-run neither opens the namespace nor interrupts the live
session's allow-listed traffic. The baseline's distinct LOG prefix keeps the
sidecar's verification meaningful: it signals completion only when
`ai-sandbox-egress-DROP: ` (and, for IPv6, `ai-sandbox-egress-ipv6-DROP: `)
is present, which the baseline alone never satisfies.

### Capability-driven dynamic firewall rules

`web-search`, `host-access`, and `lan-access` (declared via the `capabilities`
profile field, same as `docker`/`chromium`) are the first capabilities that
change container *runtime* behavior rather than *build-time* image contents —
each one only adds `iptables` rules at container-init time, on top of the
default-deny policy above.

**Why a no-op Dockerfile fragment.** `docker/scripts/assemble-dockerfile.sh`
validates that every capability named in a profile's resolved `capabilities`
list has a matching `docker/capabilities/<name>.dockerfile` fragment, and
errors otherwise. Since these three capabilities have nothing to add to the
image, their fragments (`docker/capabilities/web-search.dockerfile`,
`host-access.dockerfile`, `lan-access.dockerfile`) are intentionally empty —
satisfying the existing build-time validation contract without inventing a
separate "buildless capability" concept alongside it.

**Env-var passthrough pattern.** The resolved capability list
(`PROFILE_CAPABILITIES`, computed host-side by `profile-installer.js`) is
exported to both the `ai-sandbox` and `firewall-init` services as
`AI_SANDBOX_CAPABILITIES`; `docker/init-firewall.sh` reads it at init time and
branches into a per-capability rule block for each recognized token (a plain
`case` over a whole-token split, not substring matching — consistent with
`src/plugin-conflicts.sh`'s matching discipline). `host-access` and
`lan-access` need additional host-computed input that has no other channel
into the container: `AI_SANDBOX_HOST_LISTEN_PORTS` (a `lsof -iTCP
-sTCP:LISTEN` snapshot, macOS-only, host-access only) and `AI_SANDBOX_LAN_CIDR`
(host-side LAN detection via `route get default` + `ipconfig`, macOS-only,
lan-access only, empty when detection fails). Both follow the same
host-computed / container-passthrough shape the pre-existing
`AI_SANDBOX_MARKETPLACES`/`AI_SANDBOX_NETWORK_ALLOW` variables already use.
`AI_SANDBOX_ALLOW_EGRESS` (the `--allow-egress` flag's specs, `|`-joined)
reuses the identical passthrough shape. All of these variables are declared
on *both* the `ai-sandbox` and `firewall-init` services in
`docker/docker-compose.yaml`, but only the `firewall-init` copies are load-
bearing — `docker/init-firewall.sh` only ever runs inside that sidecar.

`AI_SANDBOX_ADD_HOST` (the `--add-host` flag's specs, `|`-joined) is a
deliberate exception to that "declared on both services" shape: it's set
only on the `ai-sandbox` service, not `firewall-init`, because
`docker/init-firewall.sh` — the only script that ever runs in that sidecar —
never reads it. `--add-host`'s actual container-side effect flows through a
different channel entirely: an `extra_hosts:` block in the generated compose
override, consumed directly by Docker Compose at container-create time (see
[Caller-pinned host reachability: `--add-host`](#caller-pinned-host-reachability---add-host)
below). The `ai-sandbox`-side env var exists purely for label-substitution
symmetry with the other `CLI_*`-derived vars in this block, and to feed
`container_labels_match()` via the `ai.sandbox.add-host` label (see
[Config persistence and restore](#config-persistence-and-restore) below).
`restore_saved_config()` does not read this env var at all — it rehydrates
`CLI_ADD_HOST` directly from the separate `ai.sandbox.config` label's
`add_host` field, independent of `AI_SANDBOX_ADD_HOST` (see "Why restore and
matches don't read the same labels" in that same section).

`AI_SANDBOX_GITHUB_CIDRS` (the host-resolved GitHub range list — see
"GitHub's range list" under [Egress firewall](#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
above) is a second exception to the "declared on both services" shape, in
the opposite direction from `AI_SANDBOX_ADD_HOST`: it's declared **only** on
the `firewall-init` service, never on `ai-sandbox`. `docker/init-firewall.sh`
is the only script that ever reads it, and it only ever runs in that
sidecar; declaring it on `ai-sandbox` too would make a value that
legitimately changes between otherwise-identical invocations (a refreshed
cache, a newly published GitHub range) part of that service's own Compose
config-hash, and a config-hash change recreates the container — the same
silent-recreate failure mode `ai.sandbox.profiles` closes for the
profile-list dimension (see [Config persistence and
restore](#config-persistence-and-restore) below). `AI_SANDBOX_GITHUB_CIDRS`
is not compared by `container_labels_match()` and has no `ai.sandbox.*`
label of its own, for the same reason.

**host-access resolution-failure visibility.** `host-access`'s fail-soft
behavior — log-and-skip when `getent ahostsv4 host.docker.internal` returns
no IPv4 — is unchanged, but the failure is no longer only a stderr line
inside container-init logs. On the resolution-failure path,
`docker/init-firewall.sh` writes a `host-access-unresolved` marker file
(UTC timestamp plus a one-line reason) to the shared `firewall-handshake`
volume, at `AI_SANDBOX_FIREWALL_MARKER_DIR` (default
`/var/lib/ai-sandbox-firewall`) — the same volume the firewall-init/
`03-init-firewall` handshake token above already uses, though this marker is
an independent file, not part of that handshake. The marker is cleared
(`rm -f ... || true`) both on the resolution-success path and whenever
`host-access` is absent from the current boot's capability list entirely, so
a container later recreated without `host-access` never keeps reporting a
stale warning from an earlier lifecycle. `src/status.sh`'s
`_status_gather_host_access()` reads the marker host-side, when the
container is running, via `docker exec -u root <container> cat
<marker-path>` — the `-u root` override is load-bearing, since the marker
directory is `chmod 700` root-owned but the container's default `docker
exec` user is the non-root `${HOST_USER}`. `ai-sandbox detail` surfaces the
result: a `Warnings:` section in human output, and a `host_access` object in
`--json` output (`{"resolved": false, "reason": "..."}` when the marker is
present, `{"resolved": true}` otherwise, including "not running" and
"host-access inactive" — none of those need a warning, so they're not
distinguished).

**Resolve-once, no TTL.** Name-form entries — `network.allow`/marketplace
hostnames and `--allow-egress` hostnames — are DNS-resolved once at
container-init time (via `getent ahostsv4`, using the container's own
configured resolvers so the allow-listed IPs match what the container's
traffic will actually use) and never refreshed. This is consistent with the
pre-existing, undocumented behavior of the hardcoded GitHub/Anthropic
hostname rules, not a new limitation this layer introduces — but it also
isn't solved here: a DNS answer that changes after container-init (including
a hostile DNS-rebinding attempt) leaves the allow-listed IP stale until the
container is recreated. Flagged as a follow-up rather than addressed in V1.

### Flow-tools provisioning: the `11-flow-tools-provision` stage and its firewall entry

Two related, but independently-landed, pieces of provisioning support
ai-sandbox's optional integration with the `flow` Claude Code plugin
(`sdlcforge/flow`): a new `cont-init.d` stage that runs the plugin's own
dev-tooling provisioning script, and a new firewall allow-list entry that
keeps that provisioning working against a cold Go module cache.

**The `11-flow-tools-provision` stage.**
`docker/rootfs/etc/cont-init.d/11-flow-tools-provision` runs the `flow`
plugin's bundled `scripts/provision-flow-tools.sh` (`bun link` + `make
build.mcp`) so `flow-claude` lands on `PATH` and the host `flow-mcp` binary
gets built/verified, without any manual step, whenever a `flow@<marketplace>`
plugin is enabled for the container instance. It reads
`${HOST_HOME}/.claude/settings.json`'s `enabledPlugins` map directly for
every `flow@<marketplace>` key set to `true`, looping over every match rather
than assuming exactly one (a single mirrored `~/.claude` can plausibly have
`flow` enabled from more than one marketplace at once).

**Why `settings.json`, not `AI_SANDBOX_PLUGINS`/`AI_SANDBOX_MARKETPLACES`.**
Those two env vars capture only *this invocation's* incremental CLI/profile
plugin request. In the default `mirror` mode, a plugin already enabled on the
host — via any mechanism, not necessarily one this invocation's own CLI ever
passed — is already live inside the container the instant `~/.claude` is
bind-mounted; gating on the env vars would silently never fire for that
common case. Reading `settings.json` directly is also mode-agnostic for
free: in `static` mode there is no host mirroring, but the pre-existing
`10-plugin-setup` stage's own `claude plugins marketplace add`/`install`
calls populate this same, container-local `settings.json` before this stage
runs — no per-mode branching is needed anywhere in the script.

**Why it must run after `10-plugin-setup`.** Numbered `11-`, this stage runs
strictly after `10-plugin-setup` in s6's lexicographic `cont-init.d`
ordering — a hard dependency, since it is `10-plugin-setup`'s own
marketplace/plugin registration that populates the `settings.json`/
`known_marketplaces.json` state this stage reads, in both mirror mode (the
state's own bind-mount arrival) and static mode (`10-plugin-setup`'s
in-container registration). For each matched `flow@<marketplace>` key, the
stage resolves `<marketplace>`'s `installLocation` — preferring
`known_marketplaces.json`, falling back to `settings.json`'s
`extraKnownMarketplaces` — and never the per-plugin cache path recorded in
`installed_plugins.json`'s `installPath` (which holds only the
`plugins/flow/` subtree, not the repo-root `Makefile`/`scripts/` the
provisioning script needs).

**Non-fatal by hard constraint, not convention.** `docker/Dockerfile.base`
bakes in `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2` — the same setting that backs
the egress-firewall handshake's fail-closed halt (see [Egress
firewall](#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
above) — which also means *any* `cont-init.d` script exiting non-zero halts
the entire container boot, for every user, not just one hitting a flow-tools
failure. `11-flow-tools-provision` therefore carries no `set -e`, guards
every fallible command (each `jq` lookup, the provisioning invocation itself)
behind a warn-to-stderr-and-continue idiom, and reaches an unconditional
`exit 0` from every branch — a missing/unenabled plugin, an unresolvable
`installLocation`, or a failing `provision-flow-tools.sh` run are all equally
non-fatal to boot.

**The `proxy.golang.org` firewall allow-list entry.**
`docker/init-firewall.sh` gained a new, always-on rule (section "2.5")
allow-listing `proxy.golang.org` on port 443, resolved via `getent ahostsv4`
at every container boot rather than via a hardcoded CIDR: unlike GitHub
(a small, GitHub-attributed set of published CIDRs anchored by a
`140.82.112.0/20` floor — see "GitHub's range list" above) and Anthropic
(`160.79.104.0/23`), Google publishes no narrow, dedicated, stable CIDR
specifically for `proxy.golang.org` — its own
published ranges are broad, shared-service Google Cloud netblocks spanning
far more than this one host, and hardcoding one of those on a guess would be
exactly the CIDR-breadth risk flagged by open followup `eDtU`. This entry
exists to satisfy `11-flow-tools-provision`'s `make build.mcp` → `go build`
step, whose cold-Go-module-cache dependency resolution pulls in
`golang.org/x/text`, `gopkg.in`, `cloud.google.com`, and other modules beyond
`github.com/*`, all served through this single `proxy.golang.org` endpoint
under Go's default `GOPROXY`.

**Why unconditional, not capability-gated — a deliberate third posture, not
indistinguishable from the GitHub/Anthropic baseline.** Every other addition
to the default-deny egress policy documented in this file is either a fixed
part of the tool's own baseline operation (GitHub/Anthropic, needed for
ai-sandbox to function as a git/Claude Code client at all, present regardless
of any profile or plugin choice) or an opt-in, capability-gated addition the
user explicitly requests (`web-search`/`host-access`/`lan-access`/
`--allow-egress`/`network.allow`, see [Capability-driven dynamic firewall
rules](#capability-driven-dynamic-firewall-rules) above). The
`proxy.golang.org` entry is neither: it is unconditional — resolved and
applied on *every* container boot, with no capability flag gating it — yet
it exists purely to serve one specific, optional plugin's tooling (`flow`),
not ai-sandbox's own baseline operation. This is a deliberate precedent,
ratified by explicit user decision rather than an oversight of the
firewall's two-tier model: every ai-sandbox container carries this egress
path from container boot on, whether or not the `flow` plugin is enabled for
that particular instance, because gating a fixed, narrow,
always-safe-to-apply rule behind a capability flag would have added
user-facing complexity (a new capability name, profile wiring) for a rule
that carries none of the security-relevant breadth `web-search`/
`host-access`/`lan-access` do. Future additions in this same shape —
unconditional, but scoped to one specific optional consumer rather than the
tool's own baseline needs — should be recognized as this same third
category, not folded silently into either of the other two.

**Residual caveat this entry does not close.** `sum.golang.org` (the Go
checksum database) and any other Go-toolchain host remain unaddressed — out
of scope per the implementing task's own Requirement 8, not an oversight; a
committed `go.sum` may make `sum.golang.org` reachability unnecessary in
practice for already-recorded checksums, but this is not verified
project-wide. A resolution failure for `proxy.golang.org` itself, at a given
boot (DNS outage, an egress restriction upstream of this container), still
falls back to the pre-existing non-fatal warn-and-continue behavior (a
stdout line, no boot failure) — in that case, or for `sum.golang.org`, the
general-purpose `web-search` capability remains the opt-in path available to
a user who hits either residual gap.

### Caller-pinned host reachability: `--add-host`

Docker Desktop's `host.docker.internal` resolution has proven not to be
uniformly IPv4 across otherwise-identical installs — `host-access` above
already has to tolerate that resolution failing outright. A caller that
needs to reach a specific host-side service (the motivating case: Flow's
flow-run-optimizer reporting OpenTelemetry data to a host-side collector)
cannot depend on that resolution succeeding. `--add-host <name>:<ip>` (a
new, repeatable, public CLI flag) sidesteps the problem: the caller pins the
IPv4 it wants, and ai-sandbox threads it into the container verbatim,
without ever trying to detect or resolve it host-side.

**Parsing and validation.** `src/options.sh`'s option loop parses each
`--add-host <name>:<ip>` occurrence (modeled on the pre-existing
`--allow-egress` flag) into the `CLI_ADD_HOST` array. `<name>` must be a
valid hostname (`is_valid_egress_hostname()`, `src/utils.sh`, shared with
`--allow-egress`'s host-part check); `<ip>` must be a bare IPv4 literal —
`is_valid_ipv4_literal()`, deliberately narrower than `--allow-egress`'s
host check, since `--add-host`'s ip part is placed verbatim into
`/etc/hosts` and admits no CIDR or hostname form.
`is_valid_add_host_spec()` (`src/utils.sh`) wraps both checks as the single
source of truth reused by `restore_saved_config()`'s defense-in-depth
re-validation of a restored `ai.sandbox.config` label (see
[Config persistence and restore](#config-persistence-and-restore) below).

**Reserved name.** `host.docker.internal` is rejected outright,
case-insensitively, at both parse time and restore time
(`is_reserved_add_host_name()`, `src/utils.sh`, which lowercases the
supplied name via `tr` before comparing, so `HOST.DOCKER.INTERNAL` is
rejected too): the base compose file already statically maps that exact
name to the container's host-gateway IP via its own
`extra_hosts: ["host.docker.internal:host-gateway"]` entry, and Docker
Compose's `extra_hosts` lists **append** across `-f` files rather than
replace (empirically confirmed — see the extra_hosts threading paragraph
below), so a caller-supplied second mapping for the same name would produce
a second, conflicting `/etc/hosts` line whose resolution precedence is not
reliably controllable. Worse, `host-access` above resolves that exact same
name to build its firewall allow-list rule, so the collision could
indeterminately retarget which IP `host-access` actually opens. Rejecting it
outright, rather than accepting-then-warning, avoids having to reconcile
that collision after the fact.

**Threading into `extra_hosts`.** `CLI_ADD_HOST` entries are emitted into
the per-instance generated compose override (`GENERATED_COMPOSE`, written by
`generate_volume_override()` in `src/volume-override.sh`) as an
`extra_hosts:` block on the `ai-sandbox` service — the key is omitted
entirely when `CLI_ADD_HOST` is empty, since an empty `extra_hosts:` key is
invalid Compose YAML. Only the `ai-sandbox` service needs it: `firewall-init`
shares `ai-sandbox`'s network namespace
(`network_mode: "service:ai-sandbox"`), so it inherits the same `/etc/hosts`
resolution without declaring its own entries. Because Compose appends rather
than replaces, the base file's static `host.docker.internal:host-gateway`
entry always survives unmodified alongside any caller-supplied entries.

**Resolution vs. egress — a coupling callers must know.** `--add-host` only
changes name *resolution* inside the container; under the default-deny
egress firewall, adding a host entry does not by itself grant *egress* to
that IP. Pinning `host.docker.internal` composes cleanly with `host-access`
(which allow-lists whatever `getent ahostsv4 host.docker.internal` resolves
to, on the host's listening TCP ports); pinning any other name needs
`--allow-egress <ip>:<port>` instead, since `host-access`'s firewall rule is
hardcoded to that one name. The full downstream-consumer contract — how a
caller like Flow's flow-run-optimizer composes `--add-host` with either
capability to actually reach a pinned host service — is documented in
[`docs/ai-sandbox-profiles-spec.md`](ai-sandbox-profiles-spec.md#--add-host-pinning-a-stable-host-ipv4).

**Persistence.** `--add-host` participates fully in the config-persistence
triad described in
[Config persistence and restore](#config-persistence-and-restore) below,
mirroring `--allow-egress` exactly.

### `~/.config` is copy-on-write by default

Writes under `~/.config` from inside the container are kept **container-local
by default** so a rogue or exploratory plugin run can't mutate your host's
configuration. The mechanism is overlayfs, not a copy-on-start snapshot:

- `docker/docker-compose.isolate-config.yaml` bind-mounts host `~/.config`
  read-only at `/mnt/ai-sandbox/host-config` and mounts a tmpfs at
  `/run/ai-sandbox/config-overlay` (one tmpfs hosting both `upper/` and
  `work/`, since overlayfs requires them on the same filesystem).
- `docker/rootfs/etc/cont-init.d/02-overlay-config` (s6 cont-init stage)
  calls `mount -t overlay` to stack the tmpfs over the read-only lower at
  `${HOST_HOME}/.config`, with a per-mount `metacopy=on` option — the
  kernel's `metacopy`/`redirect_dir` module parameters both default off, so
  this can't be relied on globally and must be set on the mount itself.
- The service is granted `CAP_SYS_ADMIN` and `apparmor=unconfined` so the
  cont-init mount actually succeeds. Default Docker seccomp allows `mount()`
  once `CAP_SYS_ADMIN` is present, so we don't need `seccomp=unconfined`.
- Immediately after a successful `metacopy=on` mount, the stage runs
  `chown -Rh "${HOST_USER}:${HOST_USER}"` through the mount point, giving
  every path the host user's uid/gid (`-h` so tree symlinks aren't
  dereferenced). Because `metacopy=on` makes the copy-up metadata-only,
  this costs ~1.6–1.9 s over a typical 162 MB / 6,248-file `~/.config` and
  leaves the tmpfs upper at zero allocated blocks — cheap enough to run
  unconditionally, with no gating, size heuristic, or opt-out.
- If the `metacopy=on` mount is rejected (older kernel, or overlayfs
  support that doesn't include it), the stage retries the identical mount
  without `metacopy=on` and **skips the ownership pass** on that arm
  rather than running it anyway. A `chown` through a non-`metacopy`
  overlay would copy all of `~/.config`'s file data (164 MB, measured)
  into the tmpfs upper and convert the overlay from read-through into a
  frozen boot-time snapshot — worse than leaving ownership unfixed, which
  is why the fallback is asymmetric on purpose. Both mount attempts
  failing keeps the pre-existing warn-and-continue path (two warning
  lines, `exit 0`).
- The `chown`'s exit status is consumed, never propagated: `chown -Rh`
  exits non-zero when *any* path under a live host tree fails, and
  `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` halts the entire container boot on a
  non-zero `cont-init.d` exit, so a partial `chown` failure is logged as a
  warning and the stage still exits 0.
- Reads pass through to the host for files the container hasn't touched,
  so host edits during a session are still visible for untouched files.

**Why root-owned files appeared at all.** Docker Desktop's virtiofs
presents a host-owned file as owned by the uid/gid of *the process making
the request*, not a fixed numeric mapping. Overlayfs, though, resolves its
lower layer under the credentials of whichever process *mounted* the
overlay (`ovl_override_creds()`) — root, for this mount — so every reader
saw the mount owner's identity rather than their own until the `chown`
pass above fixed the visible ownership up. `~/.claude` and the default
(non-`--static-playground`) `~/playground` bind are plain virtiofs binds
with no such indirection, so they need no equivalent fix — see the
reader-facing statement of that non-issue in
[Config isolation](../README.md#config-isolation).

Passing `--no-isolate-config` swaps in `docker-compose.shared-config.yaml`,
which restores the original read-write passthrough. The two overlay files
are mutually exclusive — the launcher includes exactly one of them in the
assembled `-f` list so `docker compose config` shows a single, correct mount
for `${HOST_HOME}/.config` regardless of mode.

Trade-off: isolation breaks round-tripping of state written under `~/.config`
back to the host. Plugins that keep state there (tokens, SQLite, settings
the user expects to see both inside and outside the sandbox) need
`--no-isolate-config`. Plugins under `~/.<plugin-name>` (claude-mem et al.)
aren't affected since they're mounted separately by `volume-override.sh`.

The cap-set cost is real: `CAP_SYS_ADMIN` is broad. For this project it's
acceptable because the outbound-network firewall is the primary boundary,
not the capability set — a compromised agent can already run arbitrary code
inside the container. If that reasoning doesn't hold for a specific
workload, `--no-isolate-config` drops both the cap and the AppArmor opt-out.

**Known limitations**, none of them regressions introduced by this
ownership fix:

- A host file **created after the boot-time pass** stats as `uid=0` and is
  unreadable at `0600` until the pass runs again — recreate the container,
  or use
  [`sandbox-volumes reown`](#sandbox-volumes-inspecting-and-syncing-overlay-state)
  to re-run it on demand.
- A host-side **atomic rename-replace** write (write-temp-then-`rename`)
  makes the file vanish inside the container (`No such file or directory`)
  instead of reading through. This reproduces on a plain overlay — one
  mounted without `metacopy=on`, with no `chown` involved — so it does not
  depend on the ownership fix or on metacopy; it's a consequence of
  overlayfs's "the lower layer must not change underneath the mount"
  contract, not something introduced here.
- The same contract also produces a subtler variant: once a file's
  metadata has been copied up by the boot pass, a later host-side
  **in-place edit** to that file is still read through correctly by
  `cat`/normal reads, but the overlay's cached stat *size* for that inode
  can stay frozen at the copy-up-time value. `sandbox-volumes
  status`/`diff -qr` (below) rely on that cached view for their own
  comparison, so this can surface as spurious drift for a file whose
  content hasn't actually changed from the host's perspective — a false
  positive, distinct from genuine container-side-write drift.
- An inode a root process resolved moments earlier can read back as
  `uid=0` for the duration of the guest virtiofs attribute-cache window.
- overlayfs caches a merged directory's listing the first time the container
  reads it and does not notice later changes in the lower (host) layer, so a
  host file added to an already-listed directory can be reachable by name
  but invisible to `find`; recreate the container to drop the cache (the
  same caveat applies, in more detail, to the playground overlay below).

#### `sandbox-volumes`: inspecting and syncing overlay state

Overlay isolation creates a need for tooling that makes drift visible and
lets the user selectively push container changes back to the host. That
tooling lives in the image at `/usr/local/bin/sandbox-volumes`
(`docker/rootfs/usr/local/bin/sandbox-volumes`). It reads a registry at
`/etc/ai-sandbox/overlay-volumes.conf` emitted by the `02-overlay-config`
cont-init and drives `diff` and `rsync` against the three paths each
overlay owns:

- **container view** — `${HOME}/.config`, the overlay mount point.
- **host RO mirror** — `/mnt/ai-sandbox/host-config`, the bind used as the
  overlay's lower layer. User-readable; the tool compares against it for
  `status` and `diff`.
- **host RW bind** — `/var/lib/ai-sandbox-rw/config`. Parent dir is 0700
  root, so non-root processes can't even `cd` into it; `sync
  --match-container` reaches it through `sudo rsync`. Passwordless sudo is
  already granted in the image, so the UX stays smooth without creating a
  second trust surface.

The registry is tab-separated on purpose: it already covers two overlays in
production — `~/.config` (this section) and the opt-in `~/playground`
overlay (see the next subsection below) — and adding a further one later
(e.g. `~/.ssh`, `~/.aws`) is a matter of appending a row in the relevant
cont-init stage and adding the matching mounts in that overlay's compose
file — `sandbox-volumes` itself doesn't need changes.

Bidirectional "smart" sync is deliberately out of scope: without a baseline
snapshot at container start, "file missing on side X" is ambiguous
("deleted from X" vs "never on X"). The tool requires an explicit direction
(`--match-host` or `--match-container`) and an explicit `--delete` opt-in,
which matches what users actually want (restore from host, or promote from
container) without the correctness pitfalls of three-way merging.

**`reown [--owner-only] [<path>]`** (`cmd_reown()`) re-runs
`02-overlay-config`'s boot-time `chown -Rh` pass on demand, for a host file
created under a registered volume after the container already started. It
shares `resolve_path()` with `status`/`diff`/`sync` for the `<path>` case.
The design points:

- **Metacopy gate.** `_overlay_is_metacopy()` — a `findmnt`-based check for
  an `overlay` fstype plus a `metacopy=on` token, not a hardcoded volume
  name — gates every walk: a chown through a non-`metacopy` overlay would
  copy file data into the upper and freeze read-through exactly as it
  would at boot, so `reown` refuses rather than performing it. The check
  reads only the **topmost** `findmnt --target` row (`| tail -n1`),
  because `findmnt --target` lists every mount stacked at the point, oldest
  first, and at `~/playground` the compose `:ro` virtiofs base bind sits
  *under* the overlay (see
  [`~/playground` is copy-on-write](#playground-is-copy-on-write-when---static-playground-is-set));
  the first row is the bind, not what a chown goes through. `~/.config`
  has a single row, so is unaffected.
- **Owner and privilege.** The owner (`HOST_USER`, falling back to
  `id -un`) is computed before escalating with `sudo`, since evaluating it
  on the `sudo` side would resolve to `root` and silently reown the tree to
  root. `sudo -n true` is checked just before the first sudo use on each
  path, after argument and path validation and the metacopy gate (scoped
  form, immediately before `_reown_walk`) or immediately before the
  mount-parent pass (no-path form), so a bad `<path>` or a non-qualifying
  volume reports its own error rather than a sudo one. Without usable
  passwordless sudo every chown would fail and, given the exit contract
  below, the run would look like a success, so it is a hard failure instead.
- **Walk (`_reown_walk()`).** `find <target> -xdev -exec chown -h
  <owner>:<owner> {} +`, not `chown -Rh`: the recursive form gives no way to
  keep going quietly past a vanished-origin stub and emits one stderr line
  per stub (tens of thousands on a live multi-repo tree). `-xdev` never
  crosses into a nested mount and `-h` never follows a symlink. `find` and
  `chown` continue past every failing entry, so stderr is streamed through a
  single-pass, bounded `awk` reducer (O(1) storage; no temp file to leak on
  an interrupt) and `find`'s own status never fails the walk.
- **Vanished origins are skipped, not failures.** A metacopy stub whose
  lower file was deleted on the host (typically a git worktree another agent
  created and removed) fails with an errno that depends on kernel/virtiofs
  cache state and is not stable across setups: `EIO` ("Input/output
  error"), `ESTALE` ("Stale file handle"), or, on a data read, `ENOENT`.
  The reducer accepts both chown-time errno texts (`EIO` and `ESTALE`) and
  counts a line as a skip only when it starts with a known tool prefix
  (`find: ` or `chown: `) and ends with one of the two as its exact trailing
  message (optionally followed by uutils' ` (os error N)`), so a filename
  that merely contains the text, or a bare continuation fragment (no tool
  prefix) of a name with an embedded newline, is an *other* error, and the
  fragments of the real diagnostic still count as other errors. The reducer
  is line-oriented, however, so a host filename with embedded newlines can
  still carry an interior line that looks like a complete
  `chown: ...: Stale file handle` diagnostic and counts as a skip: the
  skipped/other counts and the sample are **advisory** under adversarial
  filenames. Everything else is
  counted as an other error; up to five sample lines are kept, each cut to
  300 bytes and reduced to printable ASCII (entry names come from the host
  tree and the sample goes to a terminal), then printed behind a fixed
  two-space prefix with `... and N more`. The volume name and target printed
  in the summary line and warnings have C0 control bytes and DEL replaced with
  `?` (not the printable-ASCII allowlist, so UTF-8 names stay intact).
- **Exit contract and summary line.** Per-entry failures, skipped or
  other, exit 0, matching the boot pass's "a partial failure against a live
  host tree is normal" contract; the outcome is reported in one stable,
  greppable line,
  `sandbox-volumes: reown <name> (<path>) -> owner <u>[ [owner-only]]: N skipped (vanished origin), M other error(s)`,
  plus a warning when there were other errors. Non-zero exit is reserved for
  a usage error (an unknown flag, more than one `<path>`, or a `<path>`
  given when no volumes are registered), a bad `<path>`, an explicitly named
  volume that does not qualify (not `metacopy=on`), unusable passwordless
  sudo, or unreadable walk diagnostics. The diagnostics guard is a hard
  failure that fires after the chown walk has already run; in the no-path
  form it exits 1 and the remaining volumes are not walked (the mount-parent
  pass precedes the volume loop, so it has already run).
- **`--owner-only`.** Adds `! -perm /077`, so only entries whose mode grants
  nothing to group/other are chowned — the ones that are unreadable, not
  merely wrongly owned. It never chowns symlinks (their mode is always
  `0777`) nor a directory that grants any group/other bit. It saves the
  chown, not the traversal (every entry is still stat'ed), so it is
  roughly 2x faster, not an order of magnitude: measured on the real image
  over 20,201 entries, 4.78 s versus 9.29 s (about 1.9x); an earlier
  50,110-entry synthetic measurement showed 6.7–6.8 s versus 17.4–18.7 s
  (about 2.6x), of which about 4.9 s was the traversal floor.
- **No-path form.** Reowns every registered volume mounted `metacopy=on` and
  skips the rest, but always skips the volume named by `PLAYGROUND_VOLUME`
  (an unscoped walk over it is the ~11-minute, tens-of-thousands-of-errors
  case), printing the scoped command to use instead. It first reowns any
  root-owned parent directory Docker auto-created under `$HOME` for a bind
  mount landing two or more segments below it (never the mount destination),
  independent of the overlay registry. A `<path>` equal to the playground
  root is allowed but prints a cost warning. `PLAYGROUND_VOLUME` is a
  contract with `06-overlay-playground`'s registry row: it writes the row
  under that name and `sandbox-volumes` recognises the playground by it, so
  rename them together.
- **Accepted TOCTOU residual.** `find -exec chown -h {} +` hands `chown` the
  paths `find` already visited, and `chown` re-resolves the intermediate
  components, so a concurrent directory-to-symlink swap under the target
  could redirect a chown. Accepted because the owner is fixed to the host
  user, who already has passwordless sudo, and `-xdev`, `-h` and the
  `readlink -f` containment of `<path>` bound the reach. `-execdir` would
  close the window but was rejected for its per-directory batching cost.

### `~/playground` is copy-on-write when `--static-playground` is set

The opt-in `--static-playground` flag (default **off** — unlike `~/.config`
isolation above, which is on by default, this changes a path users currently
rely on being host-writable) extends the same overlayfs isolation pattern to
`~/playground`: every real host file is visible read-through with no upfront
copy, but any write from inside the container stays container-local and
never reaches the host.

- `docker/docker-compose.static-playground.yaml` bind-mounts host
  `~/playground` read-only at `/mnt/ai-sandbox/host-playground` (the
  overlay's lower layer) and declares a Compose-scoped named volume,
  `playground-overlay`, mounted at `/var/lib/ai-sandbox-overlay/playground`
  to back the overlay's `upper`/`work` dirs.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground` (s6 cont-init stage)
  calls `mount -t overlay` to stack that volume over the read-only lower at
  `${HOST_HOME}/playground`, mirroring `02-overlay-config`'s shape and its
  warn-and-continue-on-failure behavior.

**Ownership: `metacopy=on` mount, no boot-time walk.** The same
host-ownership defect fixed for `~/.config` above (every file presents
`uid=0` through the overlay, so a `0600` host file is unreadable) applies to
`~/playground`, and is handled differently because of cost. The equivalent
unconditional `chown -Rh` pass measured ~11 min cold / ~3.5 min warm over a
25 GB / 2.1M-file tree, with 1.3 GB of overlay metadata and tens of
thousands of `EIO`/`ESTALE` failures against a live tree — three orders of
magnitude past `~/.config`'s ~1.6–1.9 s, and disqualifying under
`S6_BEHAVIOUR_IF_STAGE2_FAILS=2`. So `06-overlay-playground` mounts the
overlay `metacopy=on` (making any later chown metadata-only) and adds **no
chown or other walk at boot**; ownership is fixed on demand and path-scoped
by [`sandbox-volumes reown <path>`](#sandbox-volumes-inspecting-and-syncing-overlay-state),
which the user runs on the subtree about to be worked in. The mount itself
is free: measured on Docker Desktop (kernel `6.12.76-linuxkit`), mounting
over a 300-file and a 50,000-file lower cost a constant ~10 ms, with or
without `metacopy=on`.

**Mount ladder and the `.metacopy-used` marker.** The stage tries
`metacopy=on`, confirms it via `findmnt`, and otherwise falls back, subject
to one rule taken from measurement: an upper that ever held metacopy stubs
must **never** be mounted plain. A plain mount of such an upper succeeds and
lists directories, but every stub path then fails `EPERM`
(`overlayfs: refusing to follow metacopy origin`), and neither a `ro` mount
nor an explicit `metacopy=off` helps; remounting with `metacopy=on` restores
everything (stubs are never damaged). The converse is safe: a plain-created
upper remounted `metacopy=on` keeps working (existing copied-up files keep
their data, later chowns are metadata-only), so existing instances upgrade
with no migration. To tell the two uppers apart without walking the upper,
the stage keeps an exact O(1) marker, `.metacopy-used`, a sibling of
`upper/` and `work/` on the persisted `playground-overlay` volume:

1. The marker is written **before** the first `metacopy=on` mount (stubs can
   only exist after one), and the marker **fails closed**: if it cannot be
   confirmed on disk, `metacopy=on` is not attempted at all.
2. After `metacopy=on` is accepted, the topmost `findmnt --target` row must
   report `metacopy=on`. Otherwise the stage unmounts its own overlay —
   once, tracked by a `MOUNTED` flag so the umount can never run after a
   rejected mount and strip the compose `:ro` base bind — and confirms it is
   gone only if `umount` exited 0, `findmnt` reports a non-empty topmost row,
   and that row is not this stage's own overlay (an `overlay` fstype carrying
   its `upperdir=`); otherwise it leaves the target alone and exits 0 rather
   than mount over it.
3. If `metacopy=on` did not take effect and the marker **pre-existed**, the
   upper may hold stubs, so the plain retry is refused: the stage warns,
   mounts nothing, and `~/playground` stays the read-only host view.
4. If no marker pre-existed, the upper cannot hold stubs: the stage removes
   the marker it wrote for the failed attempt (so it cannot block later
   boots), mounts plain, and warns that `reown` will not qualify. If even
   that fails, it warns and leaves the read-only view. Every arm exits 0
   (warn-and-continue, see the base-mount paragraph below).

**Stacked mount at `~/playground`.** Unlike `~/.config`, the target already
carries the compose `:ro` virtiofs base bind when the stage runs, so after
the overlay mounts, two mounts are stacked at `~/playground`, and
`findmnt --target` lists both, oldest first. Both `_overlay_is_metacopy()`
and this stage's checks therefore read the topmost row (`| tail -n1`) — the
options check and the post-umount confirmation alike; reading the first row
would see `virtiofs` and make `reown` refuse the playground on every real
instance.

**Known limitations specific to a host-live tree.**

- **Directory listings are cached.** overlayfs caches a merged directory's
  listing the first time the container reads it and does not notice later
  changes in the lower (host) layer. A host file added to a directory the
  container has already listed — for example by an earlier `reown` walk — is
  reachable by name (`stat`/`cat` work, at `uid=0`) but invisible to
  `find`, so a later `reown` of that directory silently skips it. Recreate
  the container to drop the cache, or scope `reown` to a directory first
  listed after the file was created.
- **Read content can be stale.** A file the container has already read can
  keep serving its old content for seconds to more than 15 s after a host
  in-place edit (virtiofs `keep_cache`); a never-read file shows the edit
  promptly.
- **Stale cached size.** The cached-stat-size caveat listed under
  [`~/.config`](#config-is-copy-on-write-by-default) applies here too:
  after a copy-up, a host in-place, length-changing edit can leave the
  overlay's cached size frozen, so `sandbox-volumes status`/`diff` can
  report spurious drift.
- The atomic rename-replace caveat above applies to the playground overlay
  as well.

**Base-mount override and its safe failure mode.** Compose replaces
same-target volume entries — the last `-f` file in the assembled list wins —
so `docker-compose.static-playground.yaml` must itself re-declare
`${HOST_HOME}/playground` as a `:ro` bind at the exact target the base
`docker-compose.yaml` already binds read-write; without that re-declaration
the base's live RW passthrough would stay in effect underneath the overlay.
This re-declaration also gives the feature a safe failure mode: if
`06-overlay-playground`'s `mount -t overlay` call fails for any reason
(missing `CAP_SYS_ADMIN`, no kernel overlayfs support, AppArmor), the
container degrades to a read-only view of the host rather than falling back
to the base's live RW bind — a write-isolation feature must never silently
degrade to full host write access.

**Named volume, not tmpfs.** Unlike `~/.config`'s tmpfs-backed upper/work
pair (fine for a small directory), `~/playground` is large enough in
practice (19GB+) that a RAM-backed tmpfs upper would be the wrong trade-off,
so its overlay's upper/work dirs live on the `playground-overlay` named
volume instead — the same bare-key idiom as the pre-existing
`firewall-handshake` volume. `delete`/`clean` (`src/index.sh`) remove it
explicitly (`docker volume rm "${COMPOSE_PROJECT}_playground-overlay"`)
rather than via a blanket `docker compose down -v`, which would also delete
the unrelated `firewall-handshake` volume; this discards any unsynced
container-side edits, matching plain `docker compose down` expectations.

**Shared privileges fragment.** Both overlays need `CAP_SYS_ADMIN` +
`apparmor=unconfined` for `mount()` to succeed inside the container, and both
can be active at once (default config isolation plus `--static-playground`
together). Declaring the same `security_opt` entry in two merged compose
files is a hard `docker compose config` validation error (`cap_add` de-dupes
cleanly across merges; `security_opt` does not), so the grant is factored
out of `docker-compose.isolate-config.yaml` into a shared
`docker/docker-compose.overlay-privileges.yaml` fragment. `src/index.sh`'s
`COMPOSE_FILES` assembly includes that fragment at most once, gated on a
single "either overlay active" predicate computed independently of
`EFFECTIVE_MODE`: the playground overlay, like the base playground mount it
replaces, applies regardless of mode, while the `~/.config` overlay stays
mirror-mode-only.

**Registry idempotency.** The [`sandbox-volumes`
registry](#sandbox-volumes-inspecting-and-syncing-overlay-state) above
originally had each cont-init script truncate and rewrite the whole
`/etc/ai-sandbox/overlay-volumes.conf` file — harmless with a single
overlay, but with two, whichever script's cont-init stage runs later would
silently erase the other's row; and since the registry lives on the
writable layer and persists across `stop`/`start`, naive appending instead
would duplicate rows on every restart. Both `02-overlay-config` and
`06-overlay-playground` write their row with the same idempotent pattern:
strip any existing row for their own key (`^config\t` / `^playground\t`),
ensure the two header lines are present, then append — correct regardless of
which script runs first or how many restarts have happened.

**Metacopy xattr trust assumption.** The playground overlay mounts
`metacopy=on` (which implies `redirect_dir`) over an upper directory on the
container-writable, persisted `playground-overlay` named volume, and
overlayfs follows the `trusted.overlay.*` origin/redirect/metacopy xattrs it
finds on that upper. Those xattrs are not protected from the in-container
agent: the container holds `CAP_SYS_ADMIN` (via
`docker/docker-compose.overlay-privileges.yaml`) and the user has
passwordless sudo, so the agent can already write them. This grants nothing
beyond the already-accepted model — a compromised agent runs arbitrary code
as root and can already unmount the overlay or write through the
sudo-reachable RW bind — and the egress firewall, not the capability set, is
the boundary (see the [cap-set trade-off
paragraph](#config-is-copy-on-write-by-default) above rather than restated
here). The corollary is that the `playground-overlay` volume must never be
seeded from, or shared with, an untrusted source (for example, attached to
another instance): its xattrs would be honored as-is.

The cap-set and performance trade-offs mirror the `~/.config` section above:
the broad `CAP_SYS_ADMIN` grant is accepted for the same reason (the egress
firewall is this project's primary boundary, not the capability set), and
`sandbox-volumes status`/`diff`/`sync` should always be scoped to a small
subpath here too — an unscoped recursive diff across a 19GB+ multi-repo tree
(with `.git` internals and `node_modules`) is a real, currently unmitigated
performance risk.

### In-container exec signal shim (`sandbox-exec-shim`)

`user-exec`/`root-exec` runs each command through a small shim,
`/usr/local/bin/sandbox-exec-shim`
(`docker/rootfs/usr/local/bin/sandbox-exec-shim`), so that a signal sent to
the host-side `ai-sandbox` process (Ctrl-C, a supervisor's `SIGTERM`, etc.)
can be forwarded to the actual in-container process rather than being
swallowed by `docker exec`, which has no `--sig-proxy` equivalent. This
section covers the image-side half of that mechanism (the shim, its pid
directory, and the stale-container label);
[Host-side exec signal forwarding](#host-side-exec-signal-forwarding) below
covers the host half that drives it.

- The shim (`#!/bin/sh`, mode `0755` so it's executable by the unprivileged
  `${HOST_USER}`, not just root) is added to the `chmod +x` list in
  `docker/Dockerfile.base` alongside `sandbox-volumes`. It takes the
  caller's command as `"$@"`, records its own `$$` to a per-invocation pid
  file, then `exec "$@"`s — it never forks, so the recorded pid *is* the
  final process for the command's whole lifetime, with no wrapper-process
  indirection to account for and no change to the caller's argv.
- **The record is `<pid> <start-time>`, and the write is symlink-safe.** The
  pid directory is world-writable (below), so a bare pid would be only a
  *plausible number*: any co-resident same-uid process could overwrite it and
  redirect the host's root-privileged `kill` at a process of its choosing.
  The start time (`/proc/<pid>/stat` field 22) is assigned by the kernel at
  fork and survives `execve`, so pairing it with the pid names one specific
  process *instance*, which the delivery helper re-checks before signalling
  anything. The write itself runs under `set -C` (noclobber, i.e. `O_EXCL`)
  and is skipped outright if anything already occupies the path: the host
  mints a fresh path per invocation, so an occupied one is never legitimate,
  and under `root-exec` the shim runs as root — following a planted symlink
  there would be a root-privileged create-or-truncate of an attacker-chosen
  file. That case is the shim's one loud failure; every other recording
  failure (missing token, unwritable directory, unreadable `/proc`) stays
  silent and still runs the caller's command.
- The pid-file path is passed via the `AI_SANDBOX_EXEC_PID_FILE`
  environment variable (`docker compose exec -e`), not an argv position —
  that keeps `"$@"` exactly the caller's argv, preserving the opacity
  guarantee `user-exec`/`root-exec` argv passthrough depends on.
- Pid files live on a tmpfs, `/run/ai-sandbox/exec-pids` (mode `1777`),
  declared in the base `docker/docker-compose.yaml` so forwarding works
  regardless of which capability overlays are active; `docker/Dockerfile.base`
  also bakes the directory (`mkdir -p ... && chmod 1777`) as a fallback for
  running the image without that compose file. Nothing survives cleanup of
  the shim process itself, so the pid file's lifecycle is host-driven
  (removed only when a signal was actually forwarded) plus an opportunistic
  in-shim prune once the directory holds more than 64 entries — a `user-exec`
  shim can't prune a `root-exec` leftover and vice versa, since each runs
  under a different uid against the same sticky-bit (`1777`) directory.
- **With no trailing command at all, the shim itself refuses rather than
  running nothing.** `sandbox-exec-shim` prints `sandbox-exec-shim: no
  command given` and exits `2`. This is a user-visible behavior change from
  the pre-shim transport: a bare `user-exec`/`root-exec` with no command used
  to fail with `docker compose exec`'s own arity error instead — different
  text, different exit code. Anything scripting against `user-exec`'s exit
  status for this edge case should expect `2`, not `docker compose exec`'s
  former error.
- **A simpler, rejected alternative: pid discovery via `/proc/*/environ`.**
  Marking the target invocation with an env var and finding its pid by
  scanning `/proc/*/environ` for that marker was measured at ~48ms and would
  have needed no shim, no tmpfs, no pid file, and no image rebuild to adopt.
  It was rejected because the discovery exec must run as the same user as
  the target process — `/proc/<pid>/environ` is readable only by that uid (or
  root with `CAP_SYS_PTRACE`, which this container does not grant by
  default) — so `root-exec` targeting a root-owned process couldn't be
  discovered from a `user-exec`-privileged prober, and vice versa. The shim
  approach has no such asymmetry: it always records its own pid as whichever
  user it was invoked as. The `/proc/*/environ` approach remains a valid
  option to revisit if `CAP_SYS_PTRACE` is ever granted for other reasons.
- `docker/Dockerfile.base` also carries `LABEL ai.sandbox.exec-shim="2"`.
  The host reads this with a single `docker inspect` (~15ms) to detect a
  container still running a pre-shim image before relying on the shim,
  which is far cheaper than a full `docker compose exec` pre-probe (~70ms)
  on every call. The value is the shim's *protocol* version, not a boolean,
  and moves in lockstep with `AI_SANDBOX_EXEC_SHIM_LABEL_VALUE`
  (`src/utils.sh`) whenever the pid-file record format changes: `"2"` is the
  `<pid> <start-time>` record, `"1"` was the bare pid that the current
  verifying delivery helper refuses. That makes a container still running a
  `"1"` image degrade down the same documented path as a genuinely pre-shim
  one, rather than failing verification on every forwarded signal. This label
  is deliberately excluded from `container_labels_match()`'s (`src/utils.sh`)
  explicit list of compared `ai.sandbox.*` labels — but that exclusion only
  means the label itself never *independently* forces a prompt.
  `container_config_drifted()` (`src/utils.sh`) separately compares the
  container's `.Image` against the post-`ensure_image` image ID of
  `AI_SANDBOX_IMAGE_TAG`, so a same-tag rebuild that only bumps this label's
  value still surfaces a recreate/consent prompt through that check —
  upgrading the image is not prompt-free. The label's exclusion from
  `container_labels_match()` just means it never adds a *second*, independent
  reason to prompt beyond what an image-ID or config-hash change already
  triggers. A container whose image predates the current value (or
  whose exec genuinely fails with `126`/`127` and leaves no pid file behind)
  falls back to running the command without the shim, with a one-time
  warning.

### Host-side exec signal forwarding

`forward_exec()` (`src/utils.sh`) owns the whole `user-exec`/`root-exec`
transport: it is what `src/index.sh`'s forwarding-verb dispatch arm calls
instead of a bare `docker compose exec`. Its contract, and the reason each
piece is shaped the way it is:

- **Backgrounded, but with stdin explicitly preserved.** The compose exec runs
  as `exec 3<&0` followed by `docker compose exec ... <&3 &`, so the host shell
  keeps running its own traps while the client is in flight. The `3<&0`
  indirection is not optional: with job control off, bash redirects an
  asynchronous list's stdin from `/dev/null`, which makes an interactive exec
  fail outright (`cannot attach stdin to a TTY-enabled container`) and silently
  empties piped stdin. `set -m` is not an alternative — it would move the
  client into its own process group and break the terminal-ownership
  relationship the Ctrl-C behavior below depends on.
- **`INT`, `TERM`, `HUP`, and `QUIT` are trapped and forwarded
  unconditionally.** There is no TTY gate, and no risk of double-delivering a
  typed Ctrl-C: the docker CLI puts the host terminal into raw mode (`-isig`)
  for the exec's duration, so `0x03` is passed through to the *container's*
  line discipline and never becomes a host-side SIGINT at all. The host trap
  therefore only ever fires for an out-of-band signal — a supervisor's `kill`
  — which is exactly the case that must be forwarded. The handler also never
  checks whether the compose client still looks alive before forwarding: a
  process-group signal can kill the client before the handler runs, and
  skipping delivery in that case is precisely what orphans the in-container
  process.
- **Delivery is one `docker compose exec -T -u root` round trip per signal,
  targeting the process *group*.** `-u root` is used uniformly for both
  `user-exec` and `root-exec`, not matched to the launching user: `root-exec`'s
  root-owned targets require root to signal at all, and a single code path was
  preferred over branching per verb. The pid-file cleanup exec below is
  `-u root` for the same reason. The recorded pid is always a session and
  process-group leader, and the forwarded command routinely forks (a
  `zsh -c '...; sleep ...'` shape does), so `kill -<sig> -<pid>` — with a
  bare-pid fallback — is what actually stops the whole job instead of leaving
  children reparented to pid 1. The bounded wait for a pid file that has not
  been written yet (~2s, 100 × 20ms) runs *inside* that same exec rather than
  as a host-side poll, which would cost a ~72ms round trip per iteration.
  `</dev/null` on the delivery exec is mandatory, not defensive: without it
  the forwarding exec attaches the caller's stdin and eats bytes destined for
  the real command.
- **The delivery helper treats the pid file as untrusted input.** It runs as
  root for every session — `user-exec` included — against a file in a
  world-writable directory, so before it signals anything it requires: a
  plain regular file (never a symlink, which as root would otherwise be an
  arbitrary-file read); a `<pid> <start-time>` record with both fields
  numeric and `pid > 1` (`kill -<sig> -1` means "every process I can
  signal", so a forged `1` would escalate one Ctrl-C into a container-wide
  kill); a `/proc/<pid>` start time still equal to the recorded one; and a
  target process owned by the *same uid as the pid file itself*. That last
  check is what re-imposes the privilege bound the always-root delivery
  otherwise removes — a `${HOST_USER}`-owned pid file can only ever get a
  `${HOST_USER}`-owned process group signalled, which that user could have
  done directly. A same-uid process can still point its own pid file at
  another of its own process groups; that is a signal it was already
  entitled to send.
- **A refused delivery says so.** The helper's exit codes are `0` delivered,
  `3` the record failed verification, `4` nothing alive left to signal, `5`
  the pid file never appeared within the bound, `6` the path is not a
  regular file. Only `4` is silent — a process that finished first is a
  normal race, not a failure. `3` and `6` are the tampering-shaped outcomes
  and each gets its own warning, distinct from `5`'s benign "did not record
  a pid in time", so a signal that was correctly refused never looks like a
  signal that was delivered.
- **The host waits for the in-container process, and re-waits across trap
  interruptions.** A trap-interrupted `wait` returns `128+sig` *without*
  reaping the child, so a second `wait` on the same pid is what recovers the
  command's real exit status. That re-wait is guarded by `kill -0` on the
  client, because re-waiting an already-reaped pid makes bash report `not a
  child of this shell` and return `127`, corrupting the status.
- **The pid file is removed only when a signal channel was actually opened.**
  Cleaning up unconditionally would add a full compose-exec round trip (~17% of
  the ~420ms end-to-end call) to every `user-exec` to delete four bytes; the
  shim's own opportunistic prune and the per-container tmpfs lifetime bound the
  leftovers instead.
- **A pre-shim container degrades to today's direct exec.** `user-exec` does
  not recreate containers, so an instance still running an older image is the
  expected upgrade path. The image label is checked first (one `docker
  inspect`, ~15ms); when it is missing, the command runs unshimmed with a
  warning naming `ai-sandbox <name> build` (suppressed when the inspect failed
  outright — almost always "no such container", where the warning would only
  talk over the real error), and the traps are *not* installed —
  a trap that cannot deliver would swallow the SIGTERM that currently aborts
  the wrapper, turning a clean abort into a hang. A backstop covers the
  label-lies case: exit `126`/`127` **and** no pid file means the OCI runtime
  failed before the shim ran, so the command never started and re-running it
  unshimmed is safe. A command that genuinely exits `126`/`127` always leaves a
  pid file behind, which is what makes that discriminator exact. The backstop
  asks with a `[ -L ]`-guarded probe script rather than a bare `test -e`,
  because its answer decides whether the command runs a *second* time: run as
  root, `test -e` follows a planted symlink and would answer about some other
  file entirely — reporting "absent" for a command that did run. "Not a
  regular file" is therefore its own answer, and the response to it is a
  warning and no re-run.
- **This is a user-visible upgrade consequence, not just a fallback detail.**
  An `ai-sandbox` upgrade that bumps `ai.sandbox.exec-shim`'s label value
  (`AI_SANDBOX_EXEC_SHIM_LABEL_VALUE`, `src/utils.sh`) does not touch any
  already-running container — that instance was built from the old image and
  so still carries the old (or absent) label — so `user-exec`/`root-exec`
  against it silently loses signal forwarding (a supervisor's `SIGTERM`, or an
  out-of-band `kill`, no longer reaches the in-container process) until the
  instance is rebuilt. The warning above already names the remedy:
  `ai-sandbox <name> build`.

One limitation is inherent to the caller's shell and cannot be fixed here:
bash sets SIGINT and SIGQUIT to `SIG_IGN` for an asynchronous list when job
control is off, and a signal ignored on entry to a shell cannot be trapped. A
supervisor that launches `ai-sandbox <name> user-exec ... &` from an ordinary
non-interactive script therefore hands `ai-sandbox` a process in which
`trap ... INT` silently does nothing. SIGTERM is the reliable out-of-band abort
for that launch shape; SIGHUP and the PTY case are unaffected. This is
documented rather than warned about, because a warning would fire on every
backgrounded invocation regardless of whether anyone ever sends SIGINT.

The measured cost of the whole shim/forwarding mechanism, relative to a bare
unshimmed `docker compose exec`, is +9ms on the happy path.

### SSH agent forwarding is decoupled from the host path

The container needs the host's `ssh-agent` — without it, `git push` over SSH
fails inside the VM. The naïve approach (`- ${SSH_AUTH_SOCK}:${SSH_AUTH_SOCK}`
plus `ENV SSH_AUTH_SOCK=${SSH_AUTH_SOCK}` baked into the image) breaks any
time the host's `SSH_AUTH_SOCK` changes — logout/login, reboot, a fresh
`eval $(ssh-agent)`, a Docker Desktop update. macOS's launchd socket path
(`/private/tmp/com.apple.launchd.*/Listeners`) rotates whenever that happens.

The current design:

- The container always uses a **stable in-container path**,
  `/run/ai-sandbox/ssh-auth.sock`, baked into the image as `ENV SSH_AUTH_SOCK`.
- `docker/docker-compose.yaml` interpolates a dedicated **render-source**
  variable, `AI_SANDBOX_SSH_AUTH_SOCK_HOST`, into both the
  `ai.sandbox.ssh-auth-sock-host` container label and the bind-mount source
  for that stable path — not the live `SSH_AUTH_SOCK` directly. `src/index.sh`
  selects and exports that variable before any `docker compose` invocation
  that renders the file, for every command except `create` and `fix-ssh`
  (which always render the live socket, since `create` has no prior instance
  to pin against and `fix-ssh`'s whole job is adopting the live one):
  - No container, or an existing one whose label is empty or missing: the
    live `SSH_AUTH_SOCK`, unchanged from before this mechanism existed.
  - **Running** container: the *recorded* label value, unconditionally — a
    live socket rotation no longer changes what Compose renders, so it no
    longer changes Compose's config-hash and no longer silently recreates
    the container.
  - **Stopped** container with a live recorded socket: also the recorded
    value, for the same reason.
  - **Stopped** container with a *dead* recorded socket: falls back to the
    live `SSH_AUTH_SOCK` and sets an indicator, `SSH_RECORDED_SOCK_DEAD=true`,
    that the consent gate (see the "Matches" part of [Config persistence and
    restore](#config-persistence-and-restore) below) uses to explain the
    resulting prompt. For `start`/`enter` specifically, if the live socket is
    *also* dead, this fails fast — printing `fix_ssh()`'s message and exiting
    1 before touching the container at all — rather than rendering a dead
    path into a recreate, which would leave Docker Desktop silently
    materializing an empty directory at the missing host path.
  - "Live" is `ssh_socket_is_live()` (`src/utils.sh`): the path is
    non-empty, passes `[ -S ]`, and `SSH_AUTH_SOCK="<path>" ssh-add -l` does
    not exit 2 — the same three-part check `ssh_preflight()` already applied,
    now factored out and reused so a stale socket file left by a `SIGKILL`ed
    agent (which passes `-S` but refuses connections) is caught consistently
    everywhere.
  - Everywhere that isn't a compose render keeps reading the live
    `SSH_AUTH_SOCK` unchanged: `do_build`'s `build --ssh
    "default=${SSH_AUTH_SOCK}"`, `ssh_preflight()`, and the comparison inside
    `warn_if_ssh_mount_stale` below.
- Once a recreate of an existing instance has actually been confirmed — by
  prompt, `--yes`, or non-TTY auto-confirm — `adopt_ssh_source_for_recreate()`
  (`src/utils.sh`) re-exports the render source, immediately before `up -d`,
  as: the live socket if it's live; otherwise the recorded socket if *it's*
  live; otherwise the live value unchanged. This makes a consented recreate
  adopt whichever agent is actually live today, the same way `create` does,
  so the stale-mount warning below doesn't fire again right after a recreate
  the user just approved.
- On `start` / `enter` / `attach`, `warn_if_ssh_mount_stale`
  (`src/utils.sh`) compares the label to the current host `SSH_AUTH_SOCK`.
  When they disagree, the mount is stale and SSH inside the container will
  fail; the user sees a warning pointing at `ai-sandbox fix-ssh`. Pinning the
  render source above is what makes this warning actually reachable on
  `start`/`enter`: before it, a rotated socket changed Compose's config-hash
  and silently recreated the container on the very next `start`/`enter`
  (adopting the new socket as a side effect), so this comparison almost never
  found a live disagreement left to report.
- `ai-sandbox fix-ssh` re-creates only the `ai-sandbox` service with the
  current host path mounted. We deliberately *don't* auto-recreate — doing
  so would kill in-flight Claude sessions or long-running processes without
  consent.
- `docker/rootfs/etc/cont-init.d/01-setup-ssh` is best-effort: it warns on
  failure rather than `exit 1`, since the launchd socket chown often fails
  with EPERM while the mount is already user-accessible.

Troubleshooting pointer: `ai-sandbox user-exec zsh -c 'ssh-add -l'` inside
the container should list host keys; a real end-to-end check is `ssh -T
git@github.com` looking for `successfully authenticated`.

### Mirror-mode Claude credentials

Mirror mode mirrors the host's Claude Code plugin state (`~/.claude`) into the
container, but it does not mirror the host's live login. `--clean` is the only
path that authenticates from a copy of the host session
(`ensure_clean_slate_credentials()`'s Keychain read in `src/credentials.sh`,
injected via `AI_SANDBOX_CREDENTIALS_JSON_B64` and the container-side writer
`docker/rootfs/etc/cont-init.d/04-write-credentials`) — a path this mechanism
deliberately does not touch or extend. Mirror mode instead accepts a token the
caller already holds and never goes looking for one itself. The boundary is a
hard requirement, not an implementation detail: Claude Code's `invalid_grant`
handler wipes the *losing* credential store to empty the moment two
independent refreshers share one refresh token, so the container's credential
must be a genuinely separate account from whatever the host is logged in as,
never a copy of it — this is the decisive reason a dedicated account is
required rather than an implementation convenience.

**Where the credential comes from.** The caller supplies a token via
`AI_SANDBOX_CLAUDE_TOKEN_FILE=<absolute path>` — a regular, readable file
whose single non-blank line is a `claude setup-token` value (`sk-ant-oat01-…`,
validated against `^sk-ant-[A-Za-z0-9_-]+$`, 20–4096 characters). The token
itself is never an `ai-sandbox` input in any other form: it never appears in
argv, and it is read straight from the file into `jq --rawfile`, so it never
becomes a shell variable or crosses a `set -x` trace either. `src/claude-
credentials.sh` owns this whole path and is deliberately kept separate from
`src/credentials.sh` — keeping the `--clean` Keychain boundary and the
mirror-mode intake path in two files is what makes the boundary legible. With
no input at all, mirror mode's behavior is unchanged from before this
mechanism existed (no error, no new host state); an input that's present but
unusable (missing file, multiple non-blank lines, wrong shape) is a
fail-closed error before any container starts, and it is never silently
dropped — `--clean` combined with a supplied token warns rather than ignoring
it silently, since `--clean` has its own, disjoint credential path.

**The per-instance artifact.** `ensure_mirror_mode_credentials()` writes the
accepted token into a synthesized credential object at
`${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/<instance>/claude-credentials.json`,
mode `0600` (created via `umask`, never create-then-`chmod`):

```json
{
  "claudeAiOauth": {
    "accessToken": "<the supplied token>",
    "refreshToken": null,
    "expiresAt": 1820187123000,
    "scopes": ["user:inference"],
    "subscriptionType": null,
    "rateLimitTier": null
  }
}
```

`scopes: ["user:inference"]` is load-bearing, not decorative: Claude Code's
stored-credential arm is the last rung of its auth precedence ladder and gates
on `lx(r?.scopes) && r?.accessToken`, where `lx()` checks for exactly that
scope value — the same one the proven `CLAUDE_CODE_OAUTH_TOKEN` env route
synthesizes for itself. `refreshToken` is `null`, not `""` (Claude Code's own
"logged out" predicate trips on `""`, not `null`), and it is *never* a real
refresh token under any circumstances: the input contract accepts a bare
token string, not a full `claudeAiOauth` object, which structurally rules out
ever forwarding a real refresh token and duplicating it across host and
container. `expiresAt` is a far-future sentinel that only suppresses Claude
Code's local proactive-refresh check; it makes no claim about the token's
real server-side lifetime, so an actually-expired setup-token still surfaces
as a plain 401 rather than a friendly "session expired" message.

**Write-in-place is a hard constraint — the opposite of this codebase's usual
convention.** Every write to the artifact truncates the existing file in
place (`> file`, preserving its inode) — never `mktemp` + `mv`. This is the
*opposite* of the atomic-write idiom used elsewhere in this project
(`src/utils.sh`, `src/status.sh`) and of `flow-claude`'s own deliberate
`account-config.sh` atomic-write contract. The reason: the artifact is
bind-mounted into a live container, and a host-side rename-replace of a bind
source leaves the mount root at `…//deleted` and the container-side path
permanently `ENOENT` for the rest of the container's life — verified directly
against Docker Desktop's virtiofs. Any future host-side writer of this file
(including on the `flow` side, since `flow-claude`'s own token store is what
feeds this path) must honor the same constraint; it cannot be left implicit.

**The compose fragment and the mirror/clean-slate selection.**
`docker/docker-compose.claude-credentials.yaml` is a static fragment
(following the shape of `docker-compose.mirror-claude.yaml`/
`docker-compose.claude-auth.yaml`) that binds the artifact over
`${HOST_HOME}/.claude/.credentials.json` — a nested single-file bind stacked
on top of `docker-compose.mirror-claude.yaml`'s directory bind (Docker
applies the parent bind first regardless of `-f` order, but `src/index.sh`
lists the fragment immediately after `mirror-claude.yaml` so a reader sees the
stacking in file order). This is what turns the historical mirror-vs-clean-
slate either/or into an additive choice: mirror mode keeps
`docker-compose.mirror-claude.yaml` and *additionally* gets the credentials
fragment when a credential artifact exists and is a non-empty regular file
(checked right at the `COMPOSE_FILES` assembly site, because a missing bind
source would otherwise make Docker mount a *directory* over the credential
path). Clean-slate mode's own path — `docker-compose.claude-auth.yaml`,
gated on `AI_SANDBOX_CREDENTIALS_JSON_B64`, and the container-side writer
`docker/rootfs/etc/cont-init.d/04-write-credentials` — stays untouched and
clean-slate-only; the two credential mechanisms remain mutually exclusive
because the outer `CLEAN_SLATE` branch already partitions them.

Neither this fragment's single-file bind nor `docker-compose.mirror-claude.yaml`'s
parent directory bind carries `:ro`, and both omissions are load-bearing: a
refresh write stages `.credentials.json.tmp.<8 hex>` plus two lock files
(`.storage-write`, `.oauth_refresh.lock`) in the *target's* directory — the
mirrored host `~/.claude` — and `EROFS` there is rethrown rather than falling
back, so a `:ro` mirror bind would silently lose a refreshed token to memory
only.

**Why the design works at all.** `rename()` over a single-file bind mount
returns `EBUSY`, which is inside Claude Code's own write-fallback set
(`{EXDEV, EPERM, EEXIST, EBUSY}`), so its normal temp-file-plus-rename
credential write degrades transparently to an in-place truncate-and-rewrite
of the bound file. That is a load-bearing dependency on the observed behavior
of **Claude Code 2.1.261** specifically, not an inferred guarantee of the
credential file format — a future Claude Code release that changes its write
algorithm (drops the in-place fallback, or handles `EBUSY` differently) could
silently break token refresh under this transport. `src/claude-credentials.sh`'s
own header comment carries the same caveat next to the code it governs, so an
implementer changing that file sees it in place.

An alternative shape — binding only a directory via
`CLAUDE_SECURESTORAGE_CONFIG_DIR`, which Claude Code's own path resolution
(`A_()`) uses to relocate *only* `.credentials.json` while leaving the rest of
`~/.claude` alone — was verified to work too, and would have avoided the
nested-bind/`EBUSY` dependency entirely. It was rejected for one decisive
reason: it is invisible to anything that redirects or clears the variable,
and `flow-claude` — the primary consumer of this whole path — does exactly
that (it `unset`s any inherited `CLAUDE_SECURESTORAGE_CONFIG_DIR` on its
account branch, and sets it to the empty string on its token-free branch to
pin storage back to the machine default when it redirects `CLAUDE_CONFIG_DIR`
for its own shadow config). Under that shape an in-container `flow-claude`
invocation would look for the credential in a directory that has none and die
at `/login` — precisely the defect this whole mechanism exists to remove. The
nested single-file bind puts the credential at the *machine-default* path
instead, so every route finds it: bare `claude`, a redirected
`CLAUDE_CONFIG_DIR`, and an explicitly emptied `CLAUDE_SECURESTORAGE_CONFIG_DIR`
alike.

**The mount point and the stray-file hazard.** On a Keychain-only host,
`~/.claude/.credentials.json` does not exist before the first credentialed
launch — precisely the case that trips Docker's own bind-mount-point
creation: left alone, Docker creates the mount point on the host as a
root-owned, world-readable (`0644`) empty file and leaves it behind after the
container exits. `ensure_claude_credentials_mount_point()`
(`src/claude-credentials.sh`) pre-creates it instead — empty, `0600`, owned by
the invoking user — but only when the path doesn't already exist; a
pre-existing file, with any content, is never truncated, chmod'ed, or
removed. It records a two-line marker (`mountpoint=`, `claude_dir_created=`)
in the per-instance cache directory so teardown can tell what this instance
is entitled to remove.

**Container identity: presence, never the token.**
`docker/docker-compose.yaml`'s `ai.sandbox.claude-credentials` label —
following the `ai.sandbox.add-host`/`ai.sandbox.mounts` precedent — carries a
boolean **presence** value, compared by `container_labels_match()`
(`src/utils.sh`) alongside the container's other composition dimensions (see
[Config persistence and restore](#config-persistence-and-restore) below). It
is set from exactly the condition that decides whether the credentials
fragment joins `COMPOSE_FILES`, so the label and the container's actual mount
set cannot drift apart. It never carries the token, a hash, or a fingerprint:
under this transport a *rotated* token is picked up live by Claude Code's
credentials-file mtime-poll watcher (about two seconds, no container
restart), so token rotation must not — and does not — force a recreate; only
credential presence/absence changes the container's real composition. The
dimension also persists as the eleventh, additive field (`claude_credentials`)
of the `ai.sandbox.config` record (see below), so a later flagless
`ai-sandbox <name> enter` reproduces a credentialed instance without
re-supplying the token or triggering a spurious recreate prompt — gated on
the per-instance artifact still existing, since Docker would otherwise mount
a directory over a vanished bind source.

**Teardown.** `delete` and `clean` remove the per-instance artifact and its
marker unconditionally (both are derived from the instance name alone, inside
a directory `ai-sandbox` created). The shared mount point at
`${HOME}/.claude/.credentials.json` is different: every mirror-mode instance
binds its own source over that one host path, so removing it is gated on four
conditions together — the marker names it (read from the marker, not
re-derived, so a teardown under a different `$HOME` can't target the wrong
file), it is still a plain regular file, it is still empty (a host `claude`
login between creation and teardown writes a real credential there, and that
is never removed), and no *other* managed instance is currently running with
a credential (checked via `docker ps --filter label=ai.sandbox.managed=true
--filter label=ai.sandbox.claude-credentials=true` — Docker's own
running-container list doubles as the reference count, chosen over a durable
counter file specifically to avoid leaking state across a crash or a
`docker rm` outside `ai-sandbox`). Because the marker is per-instance and
goes with the instance, a teardown that skips removal for the cross-instance
reason leaves the mount point behind **permanently** — a zero-length `0600`
file at `${HOME}/.claude/.credentials.json`. This is a deliberate, accepted
outcome, not a bug: it is not a secret, Claude Code tolerates it (its
plaintext credential store JSON-parses it and returns `null` on read
failure), the next instance to start reuses it as-is, and a host-side
`claude login` overwrites it like any other empty placeholder. `ai-sandbox`
announces this specific outcome on stderr, since it is the one path that
leaves credential-mechanism host state behind for good; `stop` removes
nothing at all, since the same container is started again through the same
bind.

**The `ANTHROPIC_API_KEY` precedence gotcha.** `docker/docker-compose.yaml`
passes the host's `ANTHROPIC_API_KEY` into every container unconditionally.
Claude Code's own precedence ladder puts it *above* the stored credential
this mechanism places: it wins outright and silently in headless (`-p`) mode
— the mode `flow-claude` uses most — and prompts for approval interactively.
A host with that variable exported therefore does not use the credential
`ai-sandbox` just staged, with nothing on screen to explain why unless
`warn_anthropic_api_key_precedence()` (`src/claude-credentials.sh`) fires its
one-line stderr warning, which it does whenever both a staged credential and
a non-empty host `ANTHROPIC_API_KEY` are present.

**The at-rest security tradeoff** — the plaintext token in the per-instance
cache directory, the transient `.credentials.json.tmp.<hex>` staging file
that briefly appears in the real host `~/.claude` during a refresh, and the
fact that container and host authenticate as different accounts by design —
is stated for users in
[README.md's "Claude Code credentials in sandbox mode"
section](../README.md#claude-code-credentials-in-sandbox-mode).

Every empirical claim above (the `EBUSY` fallback, the nested-bind
verification, the `CLAUDE_SECURESTORAGE_CONFIG_DIR` relocation scope, the
refresh-token collision hazard) was established against Claude Code 2.1.261
specifically — re-verify against any future Claude Code version bump.

### Config persistence and restore

`docker/docker-compose.yaml` writes a single canonical label,
`ai.sandbox.config`, capturing every config-changing input as
base64-encoded JSON: `profiles`, `mode`, `no_isolate_config`, `clean_slate`,
`marketplaces`, `plugins`, `enable_all_plugins`, `allow_egress`,
`static_playground`, `add_host`, `claude_credentials`, plus a `version` field
(currently always `1`, present for future extensibility — no code branches on
it today; `allow_egress` was added as an additive eighth field,
`static_playground` as an additive ninth field, `add_host` as an additive
tenth field, and `claude_credentials` as an additive eleventh field, none of
them bumping `version`). The first ten fields are CLI-flag inputs;
`claude_credentials` is the odd one out — a boolean recording whether this
instance carries a mirror-mode Claude credential, whose *input* is the
`AI_SANDBOX_CLAUDE_TOKEN_FILE` environment variable rather than a flag, but
which persists and restores through this same record — see
[Mirror-mode Claude credentials](#mirror-mode-claude-credentials) above for
how it's resolved. `src/index.sh` assembles this JSON after the CLI-merge
phase (once `PROFILES`/`MODE_OVERRIDE`/`NO_ISOLATE_CONFIG`/
`CLEAN_SLATE`/`CLI_MARKETPLACES`/`CLI_PLUGINS`/`CLI_ENABLE_ALL`/
`CLI_ALLOW_EGRESS`/`STATIC_PLAYGROUND`/`CLI_ADD_HOST`/`CLAUDE_CREDENTIALS`
are all final) and exports it as `AI_SANDBOX_CONFIG_B64`, mirroring the
`AI_SANDBOX_CREDENTIALS_JSON_B64` pattern already used for clean-slate
credentials (`src/credentials.sh`). That credential pattern itself now
covers only the clean-slate path: mirror mode's own, separate-account
credential is carried by a different mechanism entirely — a bind-mounted
per-instance file, never a JSON-label passthrough — described in
[Mirror-mode Claude credentials](#mirror-mode-claude-credentials) above.
Marketplaces, plugins, and allow-egress
specs are persisted as the **CLI deltas** (`CLI_MARKETPLACES`/`CLI_PLUGINS`/
`CLI_ALLOW_EGRESS`), not a profile-merged effective set — for
marketplaces/plugins, the profile-contributed entries are reproduced for
free by re-running `profile-installer.js` on restore, so only the CLI
additions need to round-trip through the label; `--allow-egress` has no
profile-level equivalent at all (it's CLI-only), so its persisted value *is*
the full effective value — the same is true of `--add-host`, persisted as
the full `CLI_ADD_HOST` array (see
[Caller-pinned host reachability: `--add-host`](#caller-pinned-host-reachability---add-host)
above). `static_playground` is simpler still: a plain boolean with no
profile-level composition or CLI-merge step of its own (see the
`~/playground` copy-on-write overlay described earlier in this document),
persisted as the raw `STATIC_PLAYGROUND` global.

**Input vs. derived.** The launcher re-derives the entire effective
configuration from these inputs on every invocation — `profile-installer.js`
composition, the CLI merge, `EFFECTIVE_MODE`/`EFFECTIVE_PROXY`/
`AI_SANDBOX_IMAGE_TAG` (see [Profile system](#profile-system)) — so only the
raw *inputs* need to survive between invocations; everything else is safe to
recompute fresh every time and is never trusted across invocations.

**The one bounded exception: pin-with-liveness-fallback
(`select_ssh_render_source()`, `src/utils.sh`).** The SSH render source is
the one place in the codebase where a persisted value is deliberately fed
forward into a *rendered* value rather than only ever compared against a
freshly-derived one: for a **Running** container (unconditionally) or a
**Stopped** container whose recorded socket is still live
(`ssh_socket_is_live()`), `select_ssh_render_source()` trusts the recorded
`ai.sandbox.ssh-auth-sock-host` label straight into this invocation's
`AI_SANDBOX_SSH_AUTH_SOCK_HOST`. This is deliberate and safe, not a violation
of the invariant above, because the trust is bounded on every side: it's
scoped away entirely for `create`/`fix-ssh`, which always render the live
socket; a dead recorded value on a Stopped container falls back to the live
socket instead (or fails closed for `start`/`enter` when the live value is
itself dead), rather than ever rendering a value already known to be broken;
and the label is only trusted after `_ssh_label_shape_ok()` confirms its
shape — for a **Running** container that shape check, together with the
container's own running state, is the whole gate, with no runtime liveness
re-check; for a **Stopped** container the shape check is joined by an actual
liveness corroboration, `ssh_socket_is_live()`, before the recorded value is
trusted. That per-state validation is what distinguishes it from a naive
"trust the label" bug: the persisted value only becomes the rendered value
after passing the check appropriate to the container's state, never on an
unchecked or malformed label. This is a third,
distinct persistence pattern, separate from the other two documented in this
section: unlike the full round-trip restore of the eleven
`ai.sandbox.config`-label inputs described earlier in this section and
detailed further in the Restore paragraph below (`restore_saved_config()`),
which restores those inputs verbatim (with re-validation) and never
derives-then-feeds-back, and unlike the `container_labels_match()` comparison
pattern below, where a persisted label for a derived value (marketplaces,
plugins, `--allow-egress`, ...) is only ever a comparison operand used to
detect drift and prompt a recreate, never a source of the rendered value
itself — the SSH render source is the only one of the three where the
persisted value can become the rendered value directly. See [SSH agent
forwarding is decoupled from the host
path](#ssh-agent-forwarding-is-decoupled-from-the-host-path) above for the
full per-state selection table and mechanism detail.

**Restore (`restore_saved_config`, `src/utils.sh`).** Runs for every
per-instance `CMD` except `create` — broadened from the original bare-
`start`/`enter`-only trigger, since every other per-instance command (`stop`,
`delete`, `clean`, `fix-ssh`, `build`, `user-exec`, `root-exec`, `attach`,
`detail`, `up`, and the docker-compose passthrough) also acts on an
already-created instance and needs its compose-file assembly to reflect that
instance's actual persisted composition, not just whatever `--profile` flags
(usually none) this particular invocation passed. `create` is the sole
exception: it provisions fresh state and rejects name collisions in
`do_create` before a restored value would ever be consulted.
`should_restore_config` (`src/utils.sh`) is the extracted, unit-tested
predicate that decides this; `src/index.sh`'s call site reduces to `if
should_restore_config "${CMD}"; then restore_saved_config; fi`. The trigger's
own guard is unchanged from before the broadening: no config-changing flags
passed this invocation (the existing `CONFIG_FLAGS_PROVIDED != true` gate)
and a container (running or stopped) already exists for `SANDBOX_NAME`.

When triggered, this reads only the `ai.sandbox.config` label, base64-decodes
and extracts each field via `jq`, and rehydrates all eleven input globals
(including `CLAUDE_CREDENTIALS`, rehydrated from the `claude_credentials`
field per [Mirror-mode Claude credentials](#mirror-mode-claude-credentials)
above).
Each field is only assigned when present, so a missing or empty label is a
natural no-op. **There is no fallback of any kind** — a container with no
`ai.sandbox.config` label (including any container created before this label
existed) simply keeps today's un-configured default behavior (mirror mode, no
clean-slate, no profiles) for any command that would otherwise restore it.
This is a deliberate product decision (no external users of this tool yet; a
single label-based config regime is preferred over supporting a legacy
fallback in parallel), not a gap to be closed later. Restored marketplace
entries are re-validated against the `https://`/`file://` scheme constraint
before being trusted — a persisted label is not the same trust boundary as
freshly-typed `--add-marketplace` input — dropping (with a warning) any entry
that doesn't match rather than restoring it verbatim. Restored
`--allow-egress` specs are re-validated the same way, against the same
host/port/CIDR checks `src/options.sh`'s `--allow-egress` parser applies to
freshly-typed input. `src/options.sh` calls
`is_valid_egress_host()`/`is_valid_egress_port()` (`src/utils.sh`) directly,
for per-failure-mode error messages; `restore_saved_config()`
(`src/utils.sh`) calls `is_valid_allow_egress_spec()`, a convenience wrapper
around those same two predicates — both routes enforce byte-for-byte
identical rules — a diverging restore-time check here would let an invalid
egress spec reach the container-init-time firewall-rule application. Restored
`--add-host` specs go through the identical pattern: `restore_saved_config()`
re-validates each one with `is_valid_add_host_spec()` (`src/utils.sh`, also
the parser's own single source of truth — see
[Caller-pinned host reachability: `--add-host`](#caller-pinned-host-reachability---add-host)
above), which additionally rejects the reserved `host.docker.internal` name,
dropping (with a warning) any entry that fails.

**Matches (`container_labels_match()`, `src/utils.sh`).** Compares the
container's labels against the current invocation's freshly-resolved
effective values across the full derived-config dimension set: image tag,
`ai.sandbox.profile-hash`, `ai.sandbox.mode`, `ai.sandbox.no-isolate-config`,
`ai.sandbox.docker-proxy`, `ai.sandbox.clean-slate`, and eleven additional
derived labels — `ai.sandbox.marketplaces`, `ai.sandbox.plugins`,
`ai.sandbox.enable-all-plugins`, `ai.sandbox.allow-egress`,
`ai.sandbox.static-playground`, `ai.sandbox.add-host`, `ai.sandbox.mounts`,
`ai.sandbox.lan-cidr`, `ai.sandbox.host-listen-ports`,
`ai.sandbox.claude-credentials`, `ai.sandbox.profiles` — compared against the
effective
`AI_SANDBOX_MARKETPLACES`/`AI_SANDBOX_PLUGINS`/`AI_SANDBOX_ENABLE_ALL_PLUGINS`/
`AI_SANDBOX_ALLOW_EGRESS`/`STATIC_PLAYGROUND`/`AI_SANDBOX_ADD_HOST`/
`AI_SANDBOX_MOUNTS`/`AI_SANDBOX_LAN_CIDR`/`AI_SANDBOX_HOST_LISTEN_PORTS`/
`AI_SANDBOX_CLAUDE_CREDENTIALS`/`SANDBOX_PROFILES`
values (the first three
are the same values the container's `10-plugin-setup` init consumes;
`AI_SANDBOX_ALLOW_EGRESS` and `AI_SANDBOX_ADD_HOST` are simply
`CLI_ALLOW_EGRESS`/`CLI_ADD_HOST` joined with `|`, since neither flag has a
profile-level value to merge in; `ai.sandbox.static-playground` and
`ai.sandbox.claude-credentials` both skip that derived-env-var indirection
entirely and compare directly against a plain boolean global
(`STATIC_PLAYGROUND`, `AI_SANDBOX_CLAUDE_CREDENTIALS`) with no profile-level
or CLI-merge step of its own — the latter is set from exactly the same
condition that decides whether `docker-compose.claude-credentials.yaml` joins
`COMPOSE_FILES` (see [Mirror-mode Claude
credentials](#mirror-mode-claude-credentials) above), with `:-false` defaults
on both sides so a container created before the label existed compares equal
rather than false-positiving into a recreate prompt; `ai.sandbox.mounts` is
the odd one out in the opposite direction — it is derived purely from profile
*content* (the composed
`mounts:` set, `|`-joined `src:dst:mode`), with no CLI flag feeding it, so
editing a profile's `mounts:` list is what changes it, and both sides are
compared in `${...:-}` default form so a container created before the label
existed compares equal instead of provoking a spurious recreate prompt;
`ai.sandbox.lan-cidr`/`ai.sandbox.host-listen-ports`
are covered separately below; `ai.sandbox.profiles` is the odd one out in
yet another direction — like `ai.sandbox.mounts` it carries no
`ai.sandbox.config` entry of its own, but unlike `ai.sandbox.mounts` it is
not profile *content*, it's the effective `PROFILES` name list itself,
comma-joined by `sandbox_profiles_label()` (`src/utils.sh`) for every
command after `restore_saved_config()` runs, so a genuine profile-list
change — an explicit `--profile` override, or a restored profile
`restore_saved_config()` had to drop as unresolvable — is caught here
instead of silently recreating (followup `9bYu` / `5bp3(c)`)). The
enumeration above is in the `docker inspect` format string's own field
order, and `ai.sandbox.profiles` sits LAST in it deliberately (a change from
before this task, when `ai.sandbox.claude-credentials` held that position):
appending the newest dimension rather than slotting it in beside the other
fields leaves every field position ahead of it unchanged, so the positional
`IFS` read that unpacks the single inspect line — and every already-running
container's label set — stays aligned.
An explicit invocation that changes any of
these (e.g. `enter --add-marketplace NEW`, `enter --allow-egress
1.2.3.4:443`, `enter --add-host myhost:10.0.0.5`, or `enter
--static-playground` on a container created without it) is now correctly
detected as a config change and triggers the consent gate's recreate prompt
(below) instead of silently never applying. This is the
"explicit invocation always wins" invariant: whatever this invocation itself
explicitly asked for takes effect, even over what's already persisted. The
`EFFECTIVE_PROXY` label fallback described under
[Docker access: proxy, not socket or DinD](#docker-access-proxy-not-socket-or-dind)
above is a worked example of the same invariant applied in the opposite
direction — it deliberately stops short of overriding an explicit
`--profile`/`--mode`/etc. flag on `fix-ssh`/`start`/`enter`/`up`
(`CONFIG_FLAGS_PROVIDED == "true"`), so that an invocation which explicitly
changes composition, including dropping the `docker` capability, is never
silently reverted by the persisted `ai.sandbox.docker-proxy` label.

**The general drift predicate and the consent gate.**
`container_labels_match()` above is one of three signals
`container_config_drifted()` (`src/utils.sh`) folds into a single
drift/no-drift answer, for **both** running and stopped containers: it
reports drift when the label comparison above differs, when Compose's own
`docker compose ... config --hash ai-sandbox` output differs from the
container's `com.docker.compose.config-hash` label, or when the container's
`.Image` differs from the post-`ensure_image` image ID of
`AI_SANDBOX_IMAGE_TAG`. The hash and image-ID checks are what catch the
inputs the field-by-field label list above cannot name individually —
`ANTHROPIC_API_KEY`, a plugin dot-dir auto-mount, a
`~/.config/ai-sandbox/volume-maps` edit, a profile `network.allow` edit, and
a same-tag image rebuild all change Compose's rendered config or the image
ID without changing any label `container_labels_match()` compares.
`should_reset_firewall_handshake()` (see [Closing the restart
gap](#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
above) inherits this same predicate as "not (running and no drift)".

`start_consent_gate()` (`src/utils.sh`, called from `src/index.sh`'s
`start`/`enter` arm after `ensure_image` and `cleanup_stale_container`) is
`container_config_drifted()`'s actual production caller. On drift it reuses
`confirm_stop_running()` to prompt, with wording and consequences that differ
by container state:

- **Running:** the existing "stop the running sandbox and recreate it with
  the requested options" prompt. Decline aborts with exit 1 (the
  general-failure code, not a usage or precondition code), container
  untouched — unchanged from before this plan. With no TTY the prompt is
  skipped and the recreate proceeds, as `confirm_stop_running()` has always
  done.
- **Stopped:** a prompt that does not claim the sandbox is running
  ("recreate the stopped sandbox with the changed configuration..."). A
  confirmed recreate behaves exactly like the running case
  (`up -d --remove-orphans`); a decline keeps the container as-is
  (`up -d --no-recreate --remove-orphans`) and prints a notice that the
  detected changes were **not** applied — unless one of the two abort
  conditions below applies instead, in which case the decline aborts, exit
  1, before any `up -d`.
- **Two conditions force an abort on the stopped-decline branch instead of
  the ordinary keep-as-is:** the recorded SSH socket is dead
  (`SSH_RECORDED_SOCK_DEAD`, see [SSH agent forwarding is decoupled from the
  host path](#ssh-agent-forwarding-is-decoupled-from-the-host-path) above —
  starting as-is is not physically possible without a live bind source), or
  this invocation's resolved composition would drop the `docker` capability
  while the persisted container still carries the sidecar
  (`is_docker_proxy_label_true()`, see [Docker access: proxy, not socket or
  DinD](#docker-access-proxy-not-socket-or-dind) above — `--remove-orphans`
  would otherwise tear the sidecar down out from under the kept `ai-sandbox`
  container). Both print an explanatory line before the prompt and, on
  decline, an error naming the remedy (`fix-ssh` for the dead-socket case;
  re-running with `--yes` for the sidecar-drop case). If both conditions
  apply at once, both explanatory lines print and whichever check runs first
  also produces the decline-time error — aborting is correct either way, so
  the two are not merged into one message.
- Without drift, neither state prompts.

A Compose or Docker upgrade that changes how `config --hash` itself is
computed — not a configuration change at all — surfaces the same way: the
first `start`/`enter` after the upgrade sees the container's stored hash
(computed under the old algorithm) disagree with a freshly-computed one, so
it prompts once. Once that recreate is confirmed, the new container's label
is written under the new algorithm, so no further prompt follows from that
cause alone — a one-time prompt per instance, not a recurring one.

`running_config_matches()` itself is kept in `src/utils.sh` only for its own
unit-test coverage: it has no production caller now that
`container_config_drifted()`/`start_consent_gate()` are wired into the
`start`/`enter` arm. It is a thin `is_container_running() || return 2;
container_labels_match()` wrapper, behaviorally equivalent to what it always
was for a running container.

**Host-detected labels close a config-persistence gap (followup `yS0R`).**
`ai.sandbox.lan-cidr` and `ai.sandbox.host-listen-ports` participate in
`container_labels_match()` too, but asymmetrically from every label above:
neither is a CLI input, so neither has a field in the `ai.sandbox.config`
JSON record and neither is rehydrated by `restore_saved_config()` — both are
recomputed fresh from live host state on every invocation
(`AI_SANDBOX_LAN_CIDR`/`AI_SANDBOX_HOST_LISTEN_PORTS` in `src/index.sh`,
feeding the `lan-access`/`host-access` capabilities respectively) and
compared directly against the label captured at the container's last
create/start. Before this, host-state drift between two `start` invocations
— a WiFi network switch, a background process opening a new listening port
— could silently recreate a running `lan-access`/`host-access` container
with no consent prompt: the exact violation of the "no silent recreate
without consent" principle every CLI-input dimension above already avoided.
Routing both through the same label-plus-comparison shape used everywhere
else closes that gap — a drift-triggered mismatch now surfaces through the
ordinary consent-gate prompt (running or stopped, per `start_consent_gate()`
above) instead of a silent replace. Both comparisons are a no-op `"" = ""`
when the corresponding capability is inactive.

**Why restore and matches don't read the same labels.** They operate at
different pipeline stages, not out of inconsistency: restore runs *before*
`profile-installer.js` re-resolves anything, so it must seed the raw input
globals; matches runs *after* resolution, comparing the freshly re-derived
effective values against what's already baked into the container (running or
stopped). The reconciliation that matters is that both sides now cover the
complete dimension set — restore reconstructs every *CLI* input, so after a
restore (any per-instance `CMD` except `create` that triggers it, not just
`start`/`enter`) `container_labels_match()` returns true (no drift) by
construction and never false-prompts on those dimensions; matches compares
every derived dimension an explicit invocation or host-state change could
affect (`ai.sandbox.lan-cidr`/`ai.sandbox.host-listen-ports` are the two
exceptions that are never part of restore at all, being host-detected rather
than CLI input — see the `yS0R` paragraph above), so a real config change or
a host-state drift is never silently dropped. Future maintainers should not
try to "unify" the two into reading one literal label set — their differing
pipeline stages make that impossible by design.

**Why base64.** Plain JSON in a label works technically (Compose interpolates
already-parsed YAML scalars), but a literal `$` in a value — a marketplace
URL — would be read as a Compose interpolation token, and `docker inspect`
Go-template quoting is fragile around embedded quotes. Base64 sidesteps both:
the label value is inert `[A-Za-z0-9+/=]`, safe from Compose and YAML alike.
The cost — opacity via a raw `docker inspect` — is mitigated by the retained
plain labels (`ai.sandbox.profiles`, `ai.sandbox.mode`, etc., used by `ls`
and by `matches`) and by `ai-sandbox detail`'s decoded
`Configuration:` display (see
[Status as both human and machine interface](#status-as-both-human-and-machine-interface)
below).

### Status as both human and machine interface

`ai-sandbox detail` has three modes driven by flags, all fed by a
single gather pass (`src/status.sh`):

- default → human-readable text
- `--json` → `jq`-constructed JSON
- `--test-check` → silent, exits 0 if the preflight would pass, 1 only when it
  would refuse (a denylisted plugin with a live host writer); warnings for
  unknown items do not fail it

The `--test-check` mode is specifically designed as a gate for test harnesses
(`make test.integration` calls it before running ShellSpec), so it stays
silent and honors `AI_SANDBOX_SKIP_PLUGIN_CHECK`, the sole whole-preflight bypass.

**Mount-aware `--test-check` (phase-01/003).** `--test-check` evaluates the
same refusal condition as the preflight (`plugin_safety_would_refuse()`,
`src/plugin-safety.sh`: a denied item plus a live host writer found via
`gather_plugin_conflicts()`); it shares that condition with
`check_plugin_safety()`, so the two cannot drift apart. It exists to prevent a
test run from mounting the live session's real, mutable
`~/.claude`/`~/.claude-mem` state into a container while a host-side
`claude`/plugin-worker process is also writing to it (see *Concurrency
invariant* above). That hazard only exists when the
invocation would actually mount the real home, so `do_status()` first asks
`home_differs_from_canonical_system_home()` (`src/utils.sh`) whether this
invocation's effective `$HOME` is demonstrably not the live session's real
system home directory — compared against the OS's own canonical home
record for the current user (`dscl` on macOS), not against `$HOME` itself,
so the check can't be defeated by simply exporting a different `$HOME`
while still mirroring the real profile through some other path. When the
home is demonstrably different *and* `EFFECTIVE_MODE` resolves to `mirror`
(the only mode that ever mounts host identity state — mirrors
`check_plugin_safety()`'s own gate — `plugin_preflight_applies()`,
`src/plugin-conflicts.sh`, itself scoped to mirror mode only; the preflight
applies the same staged-home skip, with a note under `-v`), there is no
possible collision with the live session's real state, so `--test-check`
skips the refusal check and returns success unconditionally. A bare
`detail --test-check` with no `$HOME` override, or genuine real-mirror-mode
usage, still resolves to the live session's real home, so the existing,
unconditional refusal check applies — this is what
lets `make test.integration` run against a staged, isolated `$HOME` (see
`test/integration/support/stage-home.sh`) without a live host `claude`
session blocking the test run, while a bare invocation against the real
`$HOME` is still refused whenever a denylisted plugin is loaded and a host
writer is live. On a non-macOS host (`dscl`
unavailable), the comparison can't be made at all, so it fails soft to
"not demonstrably different" and the unconditional refusal check applies
— same fail-soft precedent as `compute_lan_cidr()` (`src/utils.sh`).

Since the full-config-restore work, both the default and `--json` modes also
decode and surface the persisted `ai.sandbox.config` label (when present) as a
fourth data source alongside container state, image list, and blocking-process
conflicts: a human-readable `Configuration:` section (rendered as YAML via the
Python `yq` wrapper, falling back to `jq .` when `yq` is unavailable or the
wrong variant) and a `config` JSON key in `--json` output. See
[Config persistence and restore](#config-persistence-and-restore) above for
what that label contains and how it is produced.

**Effective and dropped mounts (followup fism).** Both modes also surface the
*effective* (post-precedence, post-skip) mount set actually bound into the
container, and every mount that was *dropped* along the way, with a reason
and — for a destination collision — the winner. `--json` carries these as two
top-level keys, always present: `mounts` (`{src, dst, read_only, source}[]`,
the effective set — an existing consumer reading only `mounts[].src/dst/
read_only` is unaffected by the added `source` field) and `dropped_mounts`
(`{src, dst, read_only, source, profile, reason, winner}[]`, `winner` only
non-null for a `destination-collision`). `source` is one of `volume-maps`,
`profile-mounts`, `dot-dir`, or `marketplace`; `reason` is one of
`destination-collision`, `optional-src-missing`, or `playground-reserved`.
The default mode renders the same data as a `Mounts:` section (the effective
set) plus a `Dropped mounts:` section (only when non-empty). Both are backed
by a per-instance state file `src/volume-override.sh`'s
`_vo_write_mounts_state()` persists at container-create time, not a fresh
recomputation against the host's current state — see
[Declared mounts and mount-source precedence](ai-sandbox-profiles-spec.md#declared-mounts-and-mount-source-precedence)'s
"Persisted mounts state for `detail`" subsection for the full mechanism and
why it is not a Docker label. A container created before this feature has no
such file; both modes fall back to decoding the pre-existing
`ai.sandbox.mounts` identity label (declared-only, no dropped/source
information) with a one-line note that the effective/dropped breakdown is
unavailable.

### Profile system

The profiles system replaces the former ad-hoc build flags (`--docker`, `--no-docker`, `--no-chromium`) with composable YAML files. The full schema, composition rules, and `profile-installer.js` interface are specified in [`docs/ai-sandbox-profiles-spec.md`](ai-sandbox-profiles-spec.md). This section covers the architectural decisions.

**What a profile is.** A profile is a YAML file that fully describes an ai-sandbox environment: apt packages, Claude Code plugins, skill/hook/agent files to copy in, network allow-list additions, and the container identity mode (`mirror` vs. `static`). Profiles are composable — `ai-sandbox start --profile base --profile docker` merges both before building or starting.

**Composition model.** Profiles are merged left to right in declaration order. List fields (`packages`, `plugins`, `capabilities`, `skills`, `hooks`, `agents`, `network.allow`) are unioned; scalar fields (`mode`, `setup_script`) error on conflict if two composed profiles set the same field to different values. Error-on-conflict rather than last-wins makes surprises explicit: a user composing `mirror` and `static` gets a clear error naming both profiles and the field, instead of a silently wrong container. Conflicts can always be resolved with a `--mode` override at invocation time.

**Storage and discovery.** `profile-installer.js` searches three locations in priority order: `./profiles/<name>.yaml` (project-local), `$XDG_CONFIG_HOME/ai-sandbox/profiles/<name>.yaml` (user global, defaulting to `~/.config/ai-sandbox/profiles/`), and bundled profiles shipped with ai-sandbox. `~/.config/ai-sandbox/config.yaml` holds a `default_profiles` list — when present, `ai-sandbox start` with no `--profile` flags behaves as if those profiles were passed, eliminating repetition for per-project or per-user defaults.

**The Node boundary.** `bin/profile-installer.js` sits between the YAML world and bash. It handles YAML parsing, profile discovery, composition, path resolution, `required_env` validation, and the composition-hash computation. It outputs three blocks to stdout: a shell-sourceable `KEY=VALUE` block (consumed via `eval`), newline-delimited `src\tdst` path pairs for file-copy operations, and a JSON blob for structured data consumed via `jq`. The boundary is Node because YAML parsing and structured merge logic are brittle in bash, and because the output formats are designed for easy consumption by a bash caller without a full-stack Node dependency on the hot path. The script runs on the host (not inside the container) and exits nonzero on any error, which halts the bash launcher cleanly.

**Image tagging by composition hash.** Profile-based images are tagged `ai-sandbox:profile-<hash>-home<home-hash>`, where `<hash>` is derived from the ordered, resolved list of composed profile names and `<home-hash>` is a short digest of the effective mirrored home (`$HOME`) at invocation time. The composition hash is stable — the same profile composition always produces the same tag component — and the home component keys the tag to the mirrored home so two builds with the same composition but a different `$HOME` (e.g. a real interactive run vs. a staged-HOME test run) never collide on the same tag; `docker/Dockerfile.base` bakes the build-time home into the image's own Linux user and `WORKDIR`, so a collision there would mean whichever build ran second silently overwrote the image the other depends on. `is_build_stale` hashes the content of the `docker/` tree (existing behavior) plus each resolved profile YAML and each `src` file referenced by `skills`, `hooks`, `agents`, and `setup_script` in the merged profile, and compares that digest against the `ai.sandbox.build-inputs-hash` label baked onto the image at build time (followup hioY) — content-based rather than mtime-based, so a BuildKit cache-hit rebuild (which never bumps the image's own `.Created` timestamp) does not cause a permanent false-"stale" loop. It does not need to inspect `$HOME` itself, since a differing home already resolves to a different (and typically non-existent) tag, which `ensure_image` treats as missing and builds fresh. This extends the existing no-marker-file freshness check to cover profile content without adding new state files. Trade-off: disk usage scales with unique compositions and homes, but the hash-based scheme avoids the combinatorial tag explosion that a flag-name scheme would produce for arbitrary profile combinations.

**Standard profiles and the Dockerfile.** The base Dockerfile becomes thinner: it carries the OS, core utilities, and the ai-sandbox toolchain, but not the language runtimes. The `base` standard profile carries Go, Node.js via nvm, Bun, and the developer tools previously baked into the Dockerfile. This separates "what the image needs to run" from "what an agent needs to work" — a team that doesn't use Go can compose a leaner image by omitting `base` and providing their own profile, without patching the Dockerfile.

**Capabilities and Dockerfile decomposition.** The former ARG/variant build approach (a single Dockerfile with conditional blocks keyed to `--no-chromium` / `--no-docker` flags) is replaced by a fragment-assembly model. The image is built from a `docker/capabilities/base.dockerfile` plus one fragment per declared capability (`docker/capabilities/docker.dockerfile`, `docker/capabilities/chromium.dockerfile`, etc.). `profile-installer.js` assembles these fragments into the effective Dockerfile for each build. The resolved `capabilities` list feeds into the composition hash, so different capability sets produce different image tags — the same guarantee as the old variant-key scheme, but without the hardcoded combinatorial enumeration. New capabilities can be introduced by adding a Dockerfile fragment and a capability name; no schema changes are required.

**Local vs. shareable profiles.** A profile is auto-flagged `local: true` by `profile-installer` when any `src` path in its `skills`, `hooks`, or `agents` blocks resolves outside the profile file's own directory and outside `$XDG_CONFIG_HOME/ai-sandbox/`. The flag is a signal, not a hard restriction — the profile still works, but the warning makes it explicit that the profile may not resolve on another machine. Enterprise setups with stable shared filesystem layouts are a valid use case for local profiles in source control.

## Test strategy

ShellSpec with two tiers:

- `test/unit/` — loads `bin/ai-sandbox.sh` with `__SOURCED__=1` and exercises
  individual functions. Fast, no Docker needed.
- `test/integration/` — gated by `detail --test-check`; drives real
  `docker compose` and pokes at the live container via `container_exec`
  (defined in `test/spec_helper.sh`). `make test.integration` stages an
  isolated `$HOME` before this gate runs — see "Mount-aware `--test-check`"
  under
  [Status as both human and machine interface](#status-as-both-human-and-machine-interface)
  above for how that interacts with the preflight.

Tags (`integration` marker, filter with `--tag integration` or `--tag
'!integration'`) separate the tiers inside ShellSpec itself.

## See also

- [`README.md`](../README.md) — user-facing CLI reference, plugin support,
  Docker access caveats.
- [`next-steps.md`](next-steps.md) — deferred features and known gaps.
- [`docker/docker-compose.proxy.yaml`](../docker/docker-compose.proxy.yaml) —
  the authoritative proxy whitelist.
