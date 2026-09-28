# Next Steps

Deferred features and known gaps, recorded while the context is fresh so the
next person to pick them up isn't starting from zero.

## Symmetric host↔VM claude mutual exclusion via lockfile

### Problem

The preflight (`check_plugin_safety()` in `src/plugin-safety.sh`, called from
`src/index.sh`) refuses to start the container only for a denylisted plugin
(V1: `claude-mem@thedotmack`) with a live host writer, and otherwise warns. It
does **not** prevent the user from launching host-side claude while the
ai-sandbox container is already running. In that case both sides can race on
shared SQLite state (e.g. `~/.claude-mem`) and corrupt it.

### Current mitigation

A documented invariant — "don't run claude on both sides simultaneously" —
published in `README.md` under *Plugin support → Concurrency invariant*.
Relies on user discipline.

### Proposed solution

At container start, write a lockfile at `~/.claude/.ai-sandbox.lock`
containing the container's name/PID and a timestamp. Clean it up on container
stop and via `trap EXIT` in the start script.

Provide a small host-side `claude` wrapper (e.g. shadowing the native binary
at `~/.local/bin/claude`, or as a `claude-safe` command on `PATH` ahead of the
real one) that refuses to start if the lockfile is held and its recorded
container is still running. On host-side `claude` startup:

1. Check for `~/.claude/.ai-sandbox.lock`.
2. If present, verify the referenced container is actually running
   (`docker inspect`) — stale locks (e.g. after a machine crash) must not
   block the user forever.
3. If the container is live, print the reverse of the preflight error message
   (naming the container, suggesting `ai-sandbox stop`) and exit nonzero.
4. Otherwise proceed; clean the stale lock opportunistically.

This makes exclusion symmetric without requiring port coordination or IPC.
Defer until the documented invariant proves insufficient in practice.

## Pre-sidecar egress window (W1)

### Problem

Compose starts the `firewall-init` sidecar only after the `ai-sandbox`
container — and so its network namespace — already exists
(`network_mode: "service:ai-sandbox"`). Until the sidecar's first action
commits the baseline default-deny, the namespace has no filter rules at
all, so a raw `docker exec` into `ai-sandbox` during that interval has
unrestricted egress. Nothing inside the sidecar can act earlier than its
own start. Measured on Docker Desktop 29.6.1 (2026-09-23, 12 compose
`stop`/`start` boots, from the container's `StartedAt` to the sidecar's
"default-deny in place" log line, which is written just after the commit):
median 182 ms, maximum 212 ms. Every later interval — the sidecar's token
wait, the allow-list build, and the sidecar re-run on every idempotent
`start`/`enter` — is closed **once the sidecar's baseline commit
succeeds**. If the sidecar never starts, or dies before that commit, the
namespace has no filter rules at all for the entire wait; that failure
case is not this W1 window and is not bounded by these measurements. It is
bounded instead by `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT` (default 60s) plus
the container's kill-grace period (~3s) — see "Halting on firewall
failure" in
[the egress firewall section](architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
for the halt timing.

### Current mitigation

None beyond the interval's size, **for the successful-sidecar case**: it
is a fraction of a second, only at container start, and only reachable by
a raw `docker exec` issued in that fraction of a second — the launcher
itself no longer attaches or reports success this early: `start`/`enter`/
`instances create`/`fix-ssh` block on `wait_for_container_ready()`
(`src/utils.sh`) until this boot's whole `cont-init.d` chain has finished,
the container stops, or the wait times out (followup fFSX, closed
2026-09-23). This does not cover a sidecar that never starts or dies
before its baseline commit: that case is unbounded by this ~0.2 s
measurement (see the Problem section above for its actual bound), and —
like the successful-sidecar case — is now reachable only via a raw `docker
exec` issued outside the launcher, never through `ai-sandbox` itself.
Recorded as a residual rather than fixed by a decision made on 2026-09-23
while planning
`plan/phase-01-fail-closed-boot-ordering/003-close-raw-exec-boot-window.md`.

### Proposed solution

Change the topology so the namespace is closed before `ai-sandbox` starts:
a small netns-holder container (or a container that holds the firewall
capability) owns the network namespace and applies at least the baseline
first, and `ai-sandbox` joins it with `network_mode: service:<holder>`.
Things this has to handle: the `dns:`/`extra_hosts:` settings and network
membership moving to the holder; the namespace's lifetime when the holder
exits; the launcher's reliance on `container_name: ai-sandbox-<name>`,
labels, and `reset_firewall_handshake()`; docker-socket-proxy name
resolution; the unchanged nonce/token handshake; and keeping the
privileged holder out of the agent's reach.

## Boot-ordering gate only covers `docker/rootfs`

### Problem

The egress-firewall boot-ordering gate (`require-egress-firewall`, enforced on
every `cont-init.d` stage sorting after `03-init-firewall` — see
[the egress firewall section](architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar))
is verified only by a static test-suite scan of `docker/rootfs/etc/cont-init.d`
(`test/unit/cont_init_firewall_gate_spec.sh`). A `cont-init.d` stage added
*outside* `docker/rootfs` — for example by a derived or capability image that
`COPY`s in its own stage sorting after `03` — is invisible to that scan and so
is never checked for the gate at build time, and nothing enforces the gate on
it at runtime either. Such a stage would run with open egress during a
sidecar failure, exactly the window the gate exists to close for every stage
this project ships itself.

### Current mitigation

None. No such stage exists in the codebase today, so this is a structural,
defense-in-depth gap rather than an active vulnerability.

### Proposed solution

Either auto-inject the gate call at image build time for every `cont-init.d`
script sorting after `03`, regardless of which layer added it, or add a
`Dockerfile` `RUN` assertion that fails the build when an ungated stage is
present in the final image. Revisit if a derived/capability image ever adds
its own `cont-init.d` stage.

## Architecture mismatch in plugin binaries

### Problem

The current design assumes plugin hooks execute via scripts (JS, Python, bash)
inside `~/.claude/plugins/cache/<marketplace>/<plugin>/<version>/`, which are
portable across macOS host and Linux container. If a future plugin ships a
natively compiled hook binary (e.g. a Go or Rust executable), its Mach-O
build on the macOS host would fail to execute inside the Linux VM with
`exec format error` — the same class of bug that originally motivated
dropping the `~/.local` bind mount.

### Proposed solution

Have the preflight walk each plugin's `installPath` from
`installed_plugins.json`, run `file(1)` against executables found there, and
warn when Mach-O content is detected under a plugin that claims to run
cross-platform. The long-term fix would require a per-plugin install strategy
in `~/.config/ai-sandbox/volume-maps` (or an adjacent `plugin-catalog.yml`)
where the user can declare "run this command inside the container to install
the Linux build of plugin X."

Not urgent — no known claude plugins ship native binaries today.

## MCP Service Manager

### Status: Deferred

The implementation of a generalized MCP Service Manager is deferred pending:

1. **Claude Configuration Library** — a library that handles discovery of:
   - Enabled plugins from `~/.claude/settings.json`
   - Installed plugin paths from `~/.claude/plugins/installed_plugins.json`
   - MCP server configurations from `.mcp.json` files
   - Skills, commands, hooks, and other plugin components
2. **Additional development tools** — to be installed before implementation
   begins.

### Goal

Replace hardcoded per-plugin handling (the original `claude-mem` special
case, superseded by the generic dot-dir auto-mount but still not a real MCP
orchestrator) with dynamic MCP service discovery.

### What the library should provide

- `scanPlugins()` — list enabled plugins.
- `getPluginPaths()` — get install paths for each plugin.
- `extractMCPConfig(pluginPath)` — parse MCP server definitions.
- Variable expansion for `${CLAUDE_PLUGIN_ROOT}` and environment variables.

### What this project will implement (once the library is ready)

- `lib/mcp-manager/` — CommonJS module for container integration.
- XDG path handling (`$XDG_DATA_HOME/ai-sandbox`,
  `$XDG_CACHE_HOME/ai-sandbox`).
- Generators for Docker Compose overlays, firewall rules, shutdown hooks.
- CLI interface for `scan`, `generate`, `preflight-check`, `migrate`
  commands.
- Integration with `bin/ai-sandbox.sh`.

### Configuration files the library needs to read

```
~/.claude/settings.json                    # enabledPlugins object
~/.claude/plugins/installed_plugins.json   # installPath, version, etc.
{installPath}/.mcp.json                    # mcpServers definitions
{installPath}/plugin.json                  # alternative mcpServers location
```

### Example MCP config (from claude-mem)

```json
{
  "mcpServers": {
    "mcp-search": {
      "type": "stdio",
      "command": "${CLAUDE_PLUGIN_ROOT}/scripts/mcp-server.cjs"
    }
  }
}
```

### Plan reference

Full implementation plan: `.claude/plans/adaptive-tickling-pascal.md`.

### Resume instructions

1. Install the claude configuration library.
2. Review and update the plan at `.claude/plans/adaptive-tickling-pascal.md`.
3. Adapt Phase 2 (Discovery System) to use the library instead of a custom
   implementation.
4. Proceed with implementation.
