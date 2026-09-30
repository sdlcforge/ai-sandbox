# ai-sandbox

`ai-sandbox` is a macOS-first CLI that runs Claude Code (and other agents) inside an isolated Ubuntu container. It mirrors your host identity — SSH keys, git config, `~/.claude`, `~/.config` — into the container and enforces an iptables allow-list that restricts outbound traffic to GitHub and Anthropic APIs by default.

**Limitations:** This project is still in early stages and has not been tested against a wide range of plugins and MCPs. See [current limitations and goals](#current-limitations-and-goals) for details.

## Prerequisites

- [Docker Desktop](https://www.docker.com/products/docker-desktop/)
- macOS (Linux untested, but planned)
- An active [Claude Code](https://docs.anthropic.com/en/docs/claude-code) installation on the host

Optional:
- [XQuartz](https://www.xquartz.org/) for GUI app support (Chromium)
- [claude-mem](https://github.com/anthropics/claude-code/tree/main/packages/claude-mem) plugin for persistent memory
- [`yq`](https://github.com/kislyuk/yq) (the Python `kislyuk/yq` wrapper — **not** `mikefarah/yq`, an incompatible tool that shares the same binary name) for readable YAML rendering of the `detail` command's `Configuration:` section. Without it, the section degrades gracefully to pretty-printed JSON.

## Install

```bash
npm install -g @liquid-labs/ai-sandbox
```

## Quick start

```bash
# Enter the sandbox (builds image if needed, starts container, connects)
ai-sandbox

# Pass any docker compose command through, scoped to a named instance
ai-sandbox mybox down
ai-sandbox mybox logs -f
```

## CLI reference

Per-instance verbs take the form `ai-sandbox <name> <verb>`; omit `<name>` to address the default (unnamed) instance (e.g. `ai-sandbox stop`).

| Command | Description |
|---------|-------------|
| *(no args)* | Same as `enter` on the default (unnamed) instance. Use `ls` to list instances and profiles instead. |
| `ls` | List all instances and profiles, grouped as `Instances:` / `Profiles:` |
| `instances ls` | List instances only |
| `instances create <name> [options]` | Create and start a new instance named `<name>`. Waits for the container to finish initializing before returning — see note below. |
| `profiles ls` | List profiles only |
| `profiles create <name> [options]` | Scaffold a new profile YAML file named `<name>` by auto-discovering skills, hooks, and agents |
| `[<name>] enter` | The default verb. Build if needed, start if stopped, then open a shell. Waits for the container to finish initializing before connecting — see note below. |
| `[<name>] start` | Build if needed and start the container in the background; does **not** attach. Waits for the container to finish initializing before returning — see note below. |
| `[<name>] up` | Bring the container up, docker-compose style. |
| `[<name>] stop` | Stop the container (`docker compose stop`). The container is preserved; restart it with `start` or `enter`. |
| `[<name>] attach` | Connect to an already-running container |
| `[<name>] build` | Build the Docker image |
| `[<name>] clean` | Delete the container and **this instance's** image(s). An image still used by another container is kept. |
| `[<name>] clean --all` | Global sweep: also delete **all** `ai-sandbox:*` images, after confirmation (`-y` skips the prompt; without a TTY it refuses unless `-y` is given). |
| `<name> delete` | Delete `<name>` — works for both instances (removes the container) and profiles (removes the profile file). There is no separate `profiles delete <name>` form; deletion is always addressed by name. |
| `[<name>] fix-ssh` | Recreate the container with the host's current `SSH_AUTH_SOCK` bind-mounted. Run this after a host logout / ssh-agent restart if `git push` inside the container fails — see [SSH agent forwarding](#ssh-agent-forwarding). Waits for the recreated container to finish initializing before returning — see note below. |
| `[<name>] detail` | Show container/image state, blocking-process conflicts, and (when present) the persisted configuration. |
| `kill-local-ai [--dry-run] [-y]` | Global. Lists host `claude` / plugin-worker processes that can conflict with sandboxes, then kills them. **Interactive:** it asks for confirmation, and without a TTY it refuses unless `-y` is passed. `--dry-run` only lists and exits 0. |
| `help`, `-h`, `--help` | Print usage. |
| `--version` | Print the `ai-sandbox` version and exit. |
| `<name> user-exec <cmd> [args...]` | Exec `<cmd>` inside the running container as the mirrored host user. A **forwarding verb**: every token after `user-exec` is opaque passthrough to `<cmd>`, never interpreted as an `ai-sandbox` flag — see [Passthrough boundary and the end-of-options marker](#passthrough-boundary-and-the-end-of-options-marker) below. |
| `<name> root-exec <cmd> [args...]` | Same as `user-exec`, but execs as `root`. Also a forwarding verb. |
| *(any other word)* | An unrecognized verb, forwarded unconditionally to `docker compose <word>` — the third forwarding path, with the same opaque-passthrough rule for everything after it. A misspelled verb (e.g. `stpo` for `stop`) now fails inside `docker compose`, not at the `ai-sandbox` boundary. |

The image is rebuilt automatically when any file under `docker/` (Dockerfile, compose configs, entrypoint scripts, etc.) or any active profile YAML is newer than the image's build timestamp — you do not need to run `ai-sandbox build` or delete the image manually after pulling changes.

**Startup readiness.** `start`, `enter` (including the bare, no-args form), `instances create`, and `fix-ssh` do not return — or connect a shell — until the container has actually finished initializing: the egress firewall confirmed and every remaining container-setup step (the `~/.config` overlay, credential write, plugin setup) completed for that boot. An already-running, unchanged instance (a plain `enter` with no config-changing flags) returns immediately, since there is nothing left to wait for. Override the wait with `AI_SANDBOX_START_READY_TIMEOUT=<seconds>` (default 300) if an instance legitimately needs longer, for example a slow first-time plugin install over a slow network. A nonzero exit from one of these commands means the container either failed to finish initializing in time or stopped during the wait — most commonly because the egress firewall could not be confirmed; check `docker logs <container>` for the reason.

### Flags

**Where flags go.** Global options are accepted **before** the command word; command-specific (config) options go **after** the command word, or after the instance name. Only `-y`/`--yes`, `-q`/`--quiet`, `-v`/`--verbose`, `-h`/`--help`, `--version`, and `--` are accepted before the command word (the same global options are also accepted after it, for non-forwarding verbs). Everything else is a config or verb option and must come after: `ai-sandbox enter --no-isolate-config` works; `ai-sandbox --no-isolate-config` is a usage error (exit 2).

| Flag | Applies to | Description |
|------|------------|-------------|
| `-y`, `--yes` | all | Skip confirmation prompts (before stopping/recreating a container, `clean --all`, `kill-local-ai`). |
| `-q`, `--quiet` | all | Suppress informational output and notices; errors still print. |
| `-v`, `--verbose` | all | Show detailed progress output, including the first-build notice. |
| `-h`, `--help` | all | Print help and exit. |
| `--version` | all | Print the version and exit. |
| `--` | all | End of `ai-sandbox`'s own options; everything after it is opaque. See [Passthrough boundary](#passthrough-boundary-and-the-end-of-options-marker). |
| `--profile <name>` | `start`, `enter`, `up`, `instances create` | Activate a named profile (repeatable; merged left to right). See [Profiles](#profiles). |
| `--mode <mirror\|static>` | `start`, `enter`, `up`, `instances create` | Override the container identity mode for this run only, without changing the profile file. |
| `--no-isolate-config` | `start`, `enter`, `up`, `instances create` | Share `~/.config` read-write with the host (opt out of the default copy-on-write overlay). See [Config isolation](#config-isolation). |
| `--static-playground` | `start`, `enter`, `up`, `instances create` | Give `~/playground` a copy-on-write overlay: writes stay container-local and the host copy is never modified. Opt-in (default off). Unrelated to `--mode static` despite the shared word — see [Playground isolation](#playground-isolation). |
| `--add-marketplace <ref>` | `start`, `enter`, `up`, `instances create` | Register a plugin marketplace (`https://` or `file://`; repeatable). |
| `--enable-plugin <name>` | `start`, `enter`, `up`, `instances create` | Enable a named plugin from a registered marketplace (repeatable). |
| `--enable-all` | `start`, `enter`, `up`, `instances create` | Enable all plugins from the last marketplace. |
| `--allow-egress <host>:<port>` | `start`, `enter`, `up`, `instances create` | Allow outbound traffic to an additional host, IPv4 address, or IPv4 CIDR on a port (repeatable). |
| `--add-host <name>:<ip>` | `start`, `enter`, `up`, `instances create` | Add an `/etc/hosts` entry (IPv4) to the container (repeatable). |
| `--allow-plugin <id>` | `start`, `enter`, `up`, `instances create`, `fix-ssh` | Acknowledge an unknown plugin, MCP server, or hooks block (`<plugin>`, `mcp:<server>`, `hooks:<user\|project\|local>`) flagged by the [plugin safety pre-flight](#concurrency-invariant). The acknowledgement is auto-saved to `~/.config/ai-sandbox/allowed-plugins`. Repeatable. On verbs or modes where the pre-flight does not run (e.g. `detail`, `stop`, `--clean`/static mode), the id is not recorded and a notice says so. |
| `--clean` | `start`, `enter`, `up`, `instances create` | Start with no host `~/.claude` bind-mount, no `~/.config` overlay, and no plugin dir mounts (implies static mode). |
| `--enter` | `instances create` | Open a shell after creating. |
| `--json` | `detail` | Emit machine-readable JSON. |
| `--test-check` | `detail` | Silent pre-flight gate; exits 0 if startable, 1 otherwise. |
| `--all` | `clean` | Also delete every `ai-sandbox:*` image (see `clean --all` above). Rejected for other verbs. |
| `--dry-run` | `kill-local-ai` | List targets only; signal nothing. |

**Confirmation without a TTY.** The two kinds of confirmation gate behave differently when there is no TTY (scripts, agents, CI). `stop`, `delete`, `clean`, and a config-changing `start`/`enter`/`up` restart or recreate prompt before stopping a running container when a TTY is present; **without a TTY they auto-confirm and proceed**, with no `-y` needed. `clean --all` and `kill-local-ai` are the exception: **without a TTY they refuse with exit 3 unless `-y` is given.**

The former `--docker`, `--no-docker`, and `--no-chromium` flags were removed; use `--profile docker` / `--profile chromium` instead.

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success. |
| 1 | General runtime failure (also: a declined confirmation prompt). |
| 2 | Usage error: bad or misplaced flag, bad value or name, unknown name or sub-verb. |
| 3 | Precondition not met: a denylisted plugin with a live host writer, Docker daemon unavailable, missing host tool, confirmation required but no TTY and no `-y`. |
| 4 | Reserved: the instance is not running (not emitted yet). |
| 5 | The container failed to finish initializing (readiness timeout or halt). |

Exceptions: `detail --test-check` exits 0 if startable and 1 otherwise. `user-exec`, `root-exec`, and `docker compose` passthrough return the forwarded command's own exit status.

### Passthrough boundary and the end-of-options marker

**Breaking change, no deprecation period:** `ai-sandbox`'s own option scanning now stops for
good the moment a **forwarding verb** — `user-exec`, `root-exec`, or any unrecognized verb that
falls through to `docker compose <word>` — is resolved as the invocation's command. Every token
after that point is copied byte-for-byte into the inner command's argv and is never matched
against `ai-sandbox`'s own flag names, however it's spelled (`--help`, `-q`, `-y`, `--json`,
`--profile x`, `--mode static`, a bare command word, ...). Concretely:

```bash
ai-sandbox <name> user-exec <cmd> --profile x
```

used to apply `--profile x` to `ai-sandbox` itself; it now belongs to `<cmd>`. There is no
compatibility flag and no warning path — this is a one-time grammar correction, not a phased
rollout.

A literal `--` is a second, universal end-of-`ai-sandbox`-options terminator, honored both
before and after the command word. `ai-sandbox` consumes the first `--` it sees; everything
after it is opaque in the same way as after a forwarding verb — e.g. `ai-sandbox mybox --
--clean` still resolves to the default `enter` command with `--clean` passed through unopened,
and a second `--` is itself passed through as ordinary payload.

The flags handled before the command word (see "Where flags go" above: `--yes`/`-y`,
`--quiet`/`-q`, `--verbose`/`-v`, `--version`, and `--help`/`-h`) also keep working
after any *non-forwarding* verb (e.g. `mybox delete -y`, `mybox stop -q`) and between the
name and its verb (`mybox -q stop`), same as before this change. They are **not** accepted
inside the two-word `instances`/`profiles` grammar (e.g. `ai-sandbox instances -q ls` now
errors, where it silently worked before) — use `ai-sandbox -q instances ls` or
`ai-sandbox instances create foo -q` instead.

Any flag-looking token where `ai-sandbox` expects a sandbox name or command word is now a loud,
named parse error instead of being silently misread as an invalid name or dropped.

## Profiles

A **profile** is a YAML file that describes a reproducible ai-sandbox environment — packages to install, plugins to enable, skills/hooks/agents to copy in, network allow-list additions, and an optional `capabilities` list that selects named feature layers (e.g. `[docker, chromium]`). Profiles replace the former ad-hoc `--docker`, `--no-docker`, and `--no-chromium` flags with reusable, composable configuration files.

```bash
# Use the base runtime profile with Docker access
ai-sandbox start --profile base --profile docker

# Override the identity mode for one run
ai-sandbox start --profile base --mode static
```

Multiple `--profile` flags are merged left to right. Scalar conflicts (e.g. two profiles both setting `mode` to different values) are an error — resolve them by using only one, or override with `--mode`. You can set a `default_profiles` list in `~/.config/ai-sandbox/config.yaml` so you don't need to pass `--profile` on every invocation.

See [`docs/ai-sandbox-profiles-spec.md`](docs/ai-sandbox-profiles-spec.md) for the full schema, composition rules, storage and discovery order, and the `profile-installer.js` interface (see also the [bundled profiles list](profiles/README.md) for the standard profiles shipped with ai-sandbox).

## What's inside

The `base` standard profile (and the default pre-profile image) includes:

- **Languages**: Go, Node.js (via nvm), Bun
- **Shell**: Zsh with Oh My Zsh
- **Tools**: git, git-delta, jq, curl, build-essential
- **Init system**: s6-overlay for process supervision
- **Firewall**: default-deny outbound, explicit allow-list for GitHub, Anthropic, and a small set of other platform-tooling hosts (enforced by a privilege-isolated firewall-init sidecar — see [Network access](#network-access))
- **Optional**: Chromium browser with X11 forwarding (via `--profile chromium`)

## Plugin support

The sandbox shares your host `~/.claude` directory, so every plugin you've
installed on the host is already visible inside the VM and will self-install
its hooks when `claude` runs there. The remaining question for each plugin is
where its state/config lives on disk and whether that location is mounted.

### Auto-detected locations

These are mounted into the container with no configuration needed:

- `~/.config/<anything>` — covered by the `~/.config` mount. Picks up any
  plugin that follows the XDG Base Directory layout.
- `~/.<plugin-name>` — for each plugin listed in
  `~/.claude/plugins/installed_plugins.json`, if a matching dot-dir exists
  in your home directory it is mounted at the same path in the container.
  This covers `claude-mem` (`~/.claude-mem`) and similarly-conventioned plugins.

### Declaring additional mounts

Plugins that store state outside both of the above locations (e.g. under
`~/.local/share/<name>`, `~/.cache/<name>`, or somewhere bespoke) need an
extra bind mount. There are two ways to declare one:

**A profile's [`mounts:` field](docs/ai-sandbox-profiles-spec.md#mounts-list-of-objects)**
is the shareable, declarative option, and the one to reach for first: the
mount travels with the profile, so anyone who composes it gets the same bind
without a manual local edit. Each entry is read-write by default and defaults
`dst` to the resolved `src` (an identity mount):

```yaml
mounts:
  # Identity mount, read-write by default.
  - src: ~/.local/share/weird-plugin

  # Explicit dst and read-only mode.
  - src: fixtures/seed-data
    dst: /opt/seed-data
    read_only: true
```

See [`docs/ai-sandbox-profiles-spec.md`](docs/ai-sandbox-profiles-spec.md#mounts-list-of-objects)
for the full field reference — `src`/`dst` resolution and expansion, the
missing-`src`/`optional: true` behavior, and how a declared mount composes
and dedupes against the container's other automatic mount sources
(`~/.<plugin>` dot-dirs and `file://` marketplace checkouts).

**`~/.config/ai-sandbox/volume-maps`** is the machine-local escape hatch, for
a mount a shareable profile can't or shouldn't express — a one-off path
that's only meaningful on your machine, or a local override that redirects
what a shared profile declares. Format:

```text
# One mount per line. Lines starting with '#' and blank lines are ignored.
# Absolute path -> identity mount (same path on host and container).
$HOME/.local/share/weird-plugin

# src:dst form for non-identity mappings.
$HOME/.custom-state:/opt/custom-state
```

`$HOME` and other environment variables in the file are expanded by the
pre-flight script. `volume-maps` outranks a profile's `mounts:` at the same
destination, so a `volume-maps` line always wins a collision — see
[declared mounts and mount-source precedence](docs/ai-sandbox-profiles-spec.md#declared-mounts-and-mount-source-precedence)
for the full four-source precedence rule.

### Automatic dev-tooling provisioning: the `flow` plugin

Most plugins only need a mount (above). The `flow` plugin (`sdlcforge/flow`)
is a partial exception: when it's enabled for a container instance, a
`cont-init.d` stage automatically runs the plugin's own
`provision-flow-tools.sh` at container start, so `flow-claude` lands on
`PATH` and the host `flow-mcp` binary is built/verified — no manual `make
link` step needed inside the sandbox. See
[`docs/architecture.md`'s "Flow-tools provisioning" section](docs/architecture.md#flow-tools-provisioning-the-11-flow-tools-provision-stage-and-its-firewall-entry)
for the mechanism, including the accompanying `proxy.golang.org` firewall
allow-list entry this provisioning step depends on.

### Config isolation

By default, `~/.config` is mounted **copy-on-write**: the container sees the
host's current config as a read-only lower layer, and any writes inside the
container land on a tmpfs upper layer that's discarded with the container.
Host `~/.config` is never modified by the sandbox. Mechanics:

- Host `~/.config` → bind-mounted read-only at `/mnt/ai-sandbox/host-config`.
- A tmpfs at `/run/ai-sandbox/config-overlay` holds the `upper/` and `work/` dirs.
- `docker/rootfs/etc/cont-init.d/02-overlay-config` mounts an overlayfs at
  `${HOME}/.config` inside the container during s6 startup, with the
  `metacopy=on` option so the ownership pass below copies up file
  *metadata* only, never file data.
- Right after the mount, a boot-time `chown -Rh` pass gives every path the
  host user's uid/gid, so a host file at mode `0600` is both readable
  inside the container and passes an owning-uid check. This costs
  ~1.6–1.9 s over a typical 162 MB / 6,248-file `~/.config` — if boot
  feels slightly slower than before, this is why. On a kernel where
  `metacopy=on` isn't accepted, the mount retries without it and
  **skips this pass**: chowning a non-`metacopy` overlay would instead
  copy the full 162 MB of file data into the tmpfs upper and freeze
  `~/.config` into a boot-time snapshot, which is worse than leaving
  ownership as it was.
- Reads pass through to the host for files the container hasn't touched, so
  host edits during a session are still visible for untouched files.

The underlying reason a fix was needed at all: Docker Desktop's virtiofs
presents a host-owned file as owned by the uid of whichever process reads
it, but overlayfs resolves its lower layer under the credentials of the
process that mounted it — root, for this overlay — so every file needed
this explicit ownership pass rather than already showing up correctly
owned. `~/.claude` and the default (non-`--static-playground`)
`~/playground` bind are plain virtiofs binds with no such indirection, so
a `0600` host file there already presents your uid and needs no fix.

**Known limitations**, none of them regressions from this fix:

- A host file **created after the boot-time pass** stats as `uid=0` and is
  unreadable at `0600` until the pass runs again. Recreate the container,
  or run
  [`sandbox-volumes reown`](#inspecting-and-syncing-overlay-volumes-sandbox-volumes)
  to re-run it on demand without a restart.
- A host-side **atomic rename-replace** write (write-temp-then-`rename`)
  makes the file vanish inside the container (`No such file or directory`)
  instead of reading through. This reproduces on a plain overlay, with no
  `chown` and no `metacopy=on` involved, so it does not depend on this
  fix — it's a consequence of overlayfs's "the lower layer must not change
  underneath the mount" contract, not something this change introduces.
- The same contract shows up in a subtler form: once the boot pass has
  copied a file's metadata up, a later host-side **in-place edit** to that
  file still reads through correctly (`cat` sees the new content), but the
  overlay's cached stat *size* for that file can stay frozen at the
  copy-up-time value. `sandbox-volumes status`/`diff -qr` (below) compares
  against that cached view, so this can surface as spurious drift for a
  file whose content hasn't actually changed — a false positive, distinct
  from real container-side writes.
- An inode a root process resolved moments earlier can read back as
  `uid=0` for the duration of the guest virtiofs attribute-cache window.

To opt out and restore the old shared-passthrough behavior (e.g. when a
plugin writes state under `~/.config` that you want back on the host):

```sh
ai-sandbox enter --no-isolate-config
```

Note that plugins following the `~/.<plugin-name>` convention (like
`claude-mem` at `~/.claude-mem`) are auto-mounted separately and are
**unaffected** by this flag. Isolation only covers `~/.config`.

#### Inspecting and syncing overlay volumes: `sandbox-volumes`

The container ships a helper at `/usr/local/bin/sandbox-volumes` that
inspects copy-on-write overlays and — when you want — pushes changes back
to the host. Run it inside the sandbox:

```sh
sandbox-volumes list                              # registered overlays
sandbox-volumes status                            # drift for all overlays
sandbox-volumes status ~/.config/gh               # drift for one subpath
sandbox-volumes diff ~/.config/gh                 # unified diff, container vs host
sandbox-volumes diff ~/.config -- --brief        # diff args after '--'

# Copy host → container (resets container-side changes in the overlay upper)
sandbox-volumes sync --match-host ~/.config/gh
sandbox-volumes sync --match-host --delete --dry-run ~/.config/gh

# Copy container → host (uses passwordless sudo to reach the root-only RW mount)
sandbox-volumes sync --match-container ~/.config/gh
sandbox-volumes sync --match-container --delete --dry-run ~/.config/gh

# Re-run the boot-time ownership pass on demand (uses passwordless sudo)
sandbox-volumes reown                             # every qualifying overlay except playground
sandbox-volumes reown ~/.config/gh                # scope to one subpath
sandbox-volumes reown ~/playground/my-repo        # scope to one playground subtree
sandbox-volumes reown --owner-only ~/playground/my-repo   # only the unreadable entries
```

There is no default bidirectional sync — you always pick a direction.
`--delete` is opt-in: without it, `sync` only copies files and doesn't
remove anything on the destination.

All paths can be a subpath within an overlay (not just the mount root), so
you can scope operations tightly. Invalid paths (not under any registered
volume) are rejected with a clear error.

`reown [--owner-only] [<path>]` re-runs the boot-time ownership pass
described in [Config isolation](#config-isolation) on demand — for a host
file created under a registered volume after the container already booted,
without recreating the container. It requires the same passwordless `sudo`
`sync --match-container` already uses, and it only acts on an overlay
mounted `metacopy=on`, since chowning one mounted otherwise would copy file
data into the upper and freeze read-through instead of fixing ownership.
The walk uses `find` with `chown -h`, so symlinks are never followed.

- **No `<path>`**: reowns every registered volume whose overlay is mounted
  `metacopy=on` and skips the rest. The `playground` volume is always
  skipped in this form, because an unscoped walk over it is very slow (see
  [Playground isolation](#playground-isolation)). The no-path form also
  reowns any root-owned parent directory Docker auto-created under `$HOME`
  for a bind mount landing two or more path segments below it (never the
  mount destination itself).
- **With a `<path>`**: scopes to that subtree like `status`/`diff`/`sync`
  do. This is how you reown the playground:
  `sandbox-volumes reown ~/playground/<repo>`. A `<path>` equal to the
  playground root is allowed but prints a cost warning.
- **`--owner-only`**: only chowns entries whose mode grants nothing to
  group/other — the entries that are unreadable, not merely wrongly owned.
  It is roughly 2x faster on a large tree (measured on the real image: 4.78 s
  versus 9.29 s over 20,201 entries, about 1.9x), not an order of
  magnitude, because every entry is still stat'ed. It never
  chowns symlinks (their mode is always `0777`) or directories that grant
  any group/other bit. Without the flag, everything under `<path>` is
  chowned.
- **Vanished origins**: an overlay entry whose origin no longer exists on
  the host (`ESTALE` / `EIO`, typical for a git worktree created and removed
  since) is skipped and counted, not reported one by one.

Each run ends with one stable, greppable summary line:

```text
sandbox-volumes: reown <name> (<path>) -> owner <u>[ [owner-only]]: N skipped (vanished origin), M other error(s)
```

Exit status: `0` when the walk ran (per-entry failures are reported in the
summary line, not the exit status); non-zero for a usage error (an
unknown flag, more than one `<path>`, or a `<path>` given when no volumes are
registered), a bad `<path>`, an explicitly named volume that does not
qualify, passwordless `sudo` being unusable, or the walk's diagnostics being
unreadable. The diagnostics check runs after the chown walk has already run;
in the no-path form it exits `1` and the remaining volumes are not walked (the
mount-parent pass has already run by then).

From the host you can reach the same tool through the launcher:

```sh
ai-sandbox user-exec sandbox-volumes status
ai-sandbox user-exec sandbox-volumes diff \$HOME/.config
```

Under the hood: the host's `~/.config` is also bind-mounted read-write at
`/var/lib/ai-sandbox-rw/config` inside the container. The parent dir is
chmod 0700 root so non-root processes can't traverse into the writable
view; `sandbox-volumes sync --match-container` uses `sudo rsync` to write
there. Passwordless sudo is already granted in the image, so the UX is
smooth without weakening accident-protection: you can't hurt the host by
accident, only by asking the tool to do it.

Requirements: the container is granted `CAP_SYS_ADMIN` and
`apparmor=unconfined` while in isolate-config mode so it can call `mount()`.
`CAP_SYS_ADMIN` is a real privilege grant — in this project's threat model
the firewall is the primary boundary and the cap set is intentionally
permissive, but if that trade-off doesn't fit your use case, `--no-isolate-config`
drops both.

### Playground isolation

By default, `~/playground` is bind-mounted read-write regardless of mode.
Pass `--static-playground` to give it the same copy-on-write treatment as
`~/.config`: the container sees the host's current `~/playground` as a
read-only lower layer, and any writes inside the container land on an
overlay upper layer that persists across container stop/start on the named
volume `playground-overlay` and is removed by `delete`/`clean`. Host
`~/playground` is never modified while the flag is active. Mechanics:

- Host `~/playground` → bind-mounted read-only at
  `/mnt/ai-sandbox/host-playground`.
- A Docker **named volume**, `playground-overlay` — not tmpfs, because
  `~/playground` is large (often 19GB+) and a RAM-backed upper layer would be
  the wrong trade-off — holds the `upper/` and `work/` dirs.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground` mounts an overlayfs
  at `${HOME}/playground` inside the container during s6 startup.
- Reads pass through to the host for files the container hasn't touched, so
  host edits during a session are still visible for untouched files.

**Host ownership.** The same host-ownership defect
[Config isolation](#config-isolation) fixes for `~/.config` applies here: a
host file under `~/playground` can present as `uid=0` inside the container,
so a `0600` file is unreadable. The playground overlay is mounted
`metacopy=on`, which makes a later chown metadata-only, but **no boot-time
ownership pass runs** for `--static-playground`. A full recursive `chown`
over a typical `~/playground` tree measured ~11 min cold / ~3.5 min warm
over a 25 GB / 2.1M-file tree, with 1.3 GB of overlay metadata and tens of
thousands of `EIO`/`ESTALE` failures against a live tree — disqualifying for
an unconditional boot-time pass.

The remedy is explicit and path-scoped. Inside the container, reown just the
subtree you are about to work in:

```sh
sandbox-volumes reown ~/playground/<repo>
sandbox-volumes reown --owner-only ~/playground/<repo>   # only unreadable entries
```

Scope it to the subtree you need; the whole-playground walk measured ~11
minutes cold, so reowning the whole tree is not recommended, and the no-path
form `sandbox-volumes reown` deliberately skips the `playground` volume.
`--owner-only` narrows the chown to entries a group/other mode does not
cover, roughly 2x faster (measured: 4.78 s versus 9.29 s over 20,201
entries on the real image). See
[`sandbox-volumes`](#inspecting-and-syncing-overlay-volumes-sandbox-volumes)
for the exit status and summary line. Caveats:

- An instance whose playground overlay was mounted without `metacopy=on`
  gives `reown` nothing to act on; recreate the container so the overlay
  mounts with it. Check with
  `findmnt -n -o OPTIONS --target ~/playground | tail -n1` and look for
  `metacopy=on` (`tail -n1` because the read-only base bind is stacked under
  the overlay at that path).
- A host file created after a `reown` needs another `reown`. Beware that
  overlayfs caches a merged directory's listing the first time the
  container reads it: a host file added to a directory the container has
  already listed (for example by an earlier `reown` walk) stays `uid=0` and
  is reachable by name but invisible to `find`, so `reown` silently skips
  it. Recreate the container to drop the cache, or scope `reown` to a
  directory that was first listed after the file was created.
- A file the container has already read can keep showing its old content
  for seconds, in one measurement more than 15 s, after a host in-place edit
  (virtiofs `keep_cache`); a never-read file shows the edit promptly.
- The atomic rename-replace and stale-cached-size caveats listed under
  [Config isolation](#config-isolation) apply to the playground overlay too
  (after a host in-place edit that changes a file's length, the overlay's
  cached size can stay frozen, so `sandbox-volumes status`/`diff` may report
  spurious drift).

```sh
ai-sandbox enter --static-playground
```

**Not related to `--mode static`.** Despite the shared word, `--static-playground`
and [`--mode <mirror|static>`](#profiles) are unrelated features:
`--static-playground` only controls whether writes under `~/playground` are
visible on the host, while `--mode static` controls container identity
(whether SSH keys, git config, `~/.claude`, and `~/.config` are mirrored
from the host at all). Either mode value can be combined with either
setting of `--static-playground`.

Unlike config isolation, playground isolation is **opt-in** (default off).
`~/.config` isolation is safe to force on for everyone because config
directories are small and rarely relied on as host-writable state; the
`~/playground` tree is exactly the kind of path many users already expect
to keep writing to on the host, so the write-isolation behavior only
applies when you explicitly ask for it.

Use [`sandbox-volumes`](#inspecting-and-syncing-overlay-volumes-sandbox-volumes)
to inspect drift and sync changes — the same tool used for config
isolation works against any registered overlay, including the `playground`
one it registers once the flag is active. **Performance caveat:** always
scope `sandbox-volumes status`/`diff`/`sync` to a subpath (e.g.
`sandbox-volumes diff ~/playground/some-repo`), never the whole tree — an
unscoped recursive diff across a large, multi-repo `~/playground` can take
many minutes, unlike the near-instant diff against `~/.config`.

Requirements: same as [config isolation](#config-isolation) — the container
is granted `CAP_SYS_ADMIN` and `apparmor=unconfined` while either overlay is
active, so it can call `mount()`; the two overlays share this grant rather
than requesting it twice. `CAP_SYS_ADMIN` is a real privilege grant — in
this project's threat model the firewall is the primary boundary and the
cap set is intentionally permissive, but since `--static-playground` is
opt-in and off by default, you only take on the grant on its account if you
ask for it.

`delete`/`clean` remove the `playground-overlay` volume along with the
container, discarding any container-local writes that were never synced
back to the host. There is no separate confirmation for this — it matches
plain `docker compose down` expectations.

### Concurrency invariant

In mirror mode the container shares host state through bind mounts: all of
`~/.claude` (including `~/.claude/plugins/data/`), `~/.<plugin>` directories for
installed plugins, and `~/.config` under `--no-isolate-config`. A plugin that
keeps a database or other lock-dependent state in one of those paths can corrupt
it when the host and the container both write to it (Docker Desktop's file
sharing does not reliably propagate POSIX locks across the VM boundary).

Before `start`, `enter`, `up`, `instances create`, and `fix-ssh` in mirror
mode, a capability-based plugin safety pre-flight inspects what the host would
load from your settings files, `.mcp.json`, and profile plugins. It classifies
each item from its manifest:

- **safe**: declarative only (skills, commands, agents); no hooks, MCP, LSP, or `bin/`.
- **allowed**: on the built-in allowlist. `flow@sdlcforge` is allowlisted by key
  alone, with no marketplace source verification. Any recorded `installPath` for
  an allowlisted entry must be well formed for that plugin
  (`.../plugins/cache/<marketplace>/<plugin>/<version>`). Entries from the
  official marketplace also need the marketplace to verify; otherwise the plugin
  is classified by its capabilities.
- **denied**: on the built-in denylist. V1 has exactly one entry,
  `claude-mem@thedotmack` (matched on plugin and marketplace), which keeps a
  SQLite database in `~/.claude-mem`.
- **unknown**: anything else with runtime capabilities, including standalone
  MCP servers and hooks blocks.

Capabilities are read from the plugin manifest: hooks, MCP, LSP, `bin/`, and
`other` for a `plugin.json` key the classifier does not recognise (so an
unfamiliar manifest field classifies as unknown rather than safe).

Project-level items (`.claude/settings.json`, `.claude/settings.local.json`,
`.mcp.json`, and per-project entries in `~/.claude.json`) are resolved as Claude
Code does. From a subdirectory of a git repository, `.claude/settings.json` is
read from the current directory only, while `.claude/settings.local.json` is
read from the git root (plus a legacy file in the current directory). `.mcp.json`
and `~/.claude.json` project entries are checked for both the current directory
and the git root.

What happens:

- **Unknown items warn** (on stderr, not silenced by `-q`) with their
  capabilities and shared-state paths, then the start proceeds. Acknowledge an
  item with `--allow-plugin <id>`; it is saved to
  `~/.config/ai-sandbox/allowed-plugins` (`$XDG_CONFIG_HOME/ai-sandbox/allowed-plugins`
  when `XDG_CONFIG_HOME` is an absolute path; a relative value is ignored), so the
  warning does not repeat. Acknowledging does not add the item to the container's
  saved configuration.
  - An acknowledgement is bound to the item's `name@marketplace` and its
    capabilities. It matches only while both are unchanged, so the warning
    returns after an upgrade adds capabilities. Older bare-id entries in the
    store still match by id.
  - An id that is not currently loaded is not recorded (a warning says so).
- **An unparseable settings file** produces a scan-incomplete warning: plugins
  enabled there, including denied ones, were not checked.
- **Denied items with a live host writer are refused** (exit 3). A live writer is
  a host `claude` process or a worker of the denied plugin, including one running
  from the plugin's install path, its marketplace checkout
  (`~/.claude/plugins/marketplaces/<marketplace>/...`), or its data directory
  (`~/.claude/plugins/data/<plugin>-<marketplace>`). MCP
  workers can outlive the `claude` that started them, so if you recently exited
  claude and the pre-flight still refuses, run `ai-sandbox kill-local-ai` or kill the
  worker PID it reports. With no live writer, a denied item only warns; do not
  start host `claude` while the container runs.
- `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypasses the whole check, including the
  refusal. Use it only after confirming a match is a false positive.
- `--clean` / static mode shares none of this state, so the pre-flight does not run.

**Accepted, documented risk: Claude Code's own state.** In mirror mode, host and
container both write Claude Code's own session and history files (`projects/`,
`sessions/`, `history.jsonl`, `file-history/`, `settings.json`) and other
`~/.claude`-style shared text files. This is always shared and the pre-flight
neither checks nor warns about it. The worst case is lost or interleaved
writes: these are plain text (append-only JSONL or small whole-file rewrites),
so they cannot be corrupted into an unusable state. That differs from databases
and SQLite-like state (denylisted or unknown stateful plugins), which are the
corruption risk the pre-flight addresses.

The inverse direction (launching host `claude` while the container is
running) is not enforced beyond the above. See
[`docs/next-steps.md`](docs/next-steps.md) for the planned lockfile-based
symmetric enforcement.

## Claude Code credentials in sandbox mode

Mirror mode (the default) shares your host's `~/.claude` directory with the
container, but it does **not** share your host's live Claude Code login —
authentication is deliberately kept separate. The mechanism is documented in
full in [`docs/architecture.md`'s "Mirror-mode Claude credentials"
section](docs/architecture.md#mirror-mode-claude-credentials); this section
covers what a user needs to know.

- **How to supply a credential.** Point `AI_SANDBOX_CLAUDE_TOKEN_FILE` at a
  file whose single line is a `claude setup-token` value:

  ```sh
  AI_SANDBOX_CLAUDE_TOKEN_FILE=/path/to/token-file ai-sandbox start
  ```

  `ai-sandbox` never sources or extracts a credential on its own — there is
  no host Keychain read outside `--clean`'s own, separate credential path
  (below). The token itself never appears in `ai-sandbox`'s argv or
  environment; only the file *path* does.
- **No credential supplied.** Unchanged from every prior release: no error,
  no warning, no new host state. This is the common case for virtually every
  existing user.
- **A credential supplied but unusable** (missing file, more than one
  non-blank line, not shaped like a token): a hard, fail-closed error before
  any container starts. `ai-sandbox` never falls back to a host Keychain
  read and never starts a container that would only die at `/login`.
- **Where it's stored.** A plaintext copy of the token is written to a
  per-instance host cache directory
  (`${XDG_CACHE_HOME:-~/.cache}/ai-sandbox/<instance>/`), mode `0600`, for
  the life of the instance. `delete`/`clean` remove it.
- **A different account than your host, by design.** The container
  authenticates as whichever account the supplied token belongs to — never
  as a copy of your host's own Claude Code login. This is deliberate, not
  incidental: Claude Code silently logs out whichever side loses a
  refresh-token race if host and container ever share one, so keeping them
  on genuinely independent accounts is what makes this safe. In practice:
  usage, history, and session state inside the container belong to a
  different account than the one you use on the host.
- **A brief host-side exposure during token refresh.** When Claude Code
  refreshes the credential from inside the container, it briefly stages a
  `0600` `.credentials.json.tmp.<8 hex>` file in your **real** host
  `~/.claude` before removing it. The bind's mount point itself
  (`~/.claude/.credentials.json`) is also a zero-length `0600` file
  `ai-sandbox` creates there when one doesn't already exist — not a secret,
  but new host state that in some teardown orderings can outlive the
  instance that created it (see the architecture doc above for exactly
  when).
- **`--clean` has its own, separate credential path** (the pre-existing host
  Keychain extraction) and ignores `AI_SANDBOX_CLAUDE_TOKEN_FILE` entirely;
  supplying one alongside `--clean` prints a warning rather than silently
  doing nothing.

### Security caveat

Two things can silently defeat the credential you supplied:

- **`ANTHROPIC_API_KEY` outranks it.** `ai-sandbox` passes your host's
  `ANTHROPIC_API_KEY` into every container. Claude Code's own precedence
  ladder prefers it over the credential this mechanism places — outright
  and silently in headless (`-p`) mode, with an approval prompt
  interactively. If that variable is set on your host, the container is not
  using the credential you think it is. `ai-sandbox` warns on stderr when
  both are present, but the actual fix is to unset `ANTHROPIC_API_KEY` on
  the host.
- **The token is stored in plaintext at rest** (mode `0600`, but not
  encrypted) in the per-instance cache directory above, for as long as the
  instance exists. Treat that directory with the same care you'd give a
  copy of the token itself.

## SSH agent forwarding

The container reuses the host's `ssh-agent` so `git push`, `ssh`, and any
tooling that needs your keys works inside the sandbox the same way it does on
the host. A newly created instance bind-mounts the host's current
`SSH_AUTH_SOCK` to a stable in-container path, `/run/ai-sandbox/ssh-auth.sock`.
Restarting an *existing* instance keeps using the socket path it was created
with instead of picking up a live rotation (falling back to the current one
only if that recorded path has gone dead) — see the next section for what
that means when the two disagree.

### When `git push` suddenly stops working

The most common cause is that the host's ssh-agent socket path changed since
the container was created — a logout/login, a reboot, a fresh
`eval $(ssh-agent)`, or a Docker Desktop restart will all produce a new
launchd socket path, leaving the running container with a stale mount.

On `start` / `enter` / `attach`, ai-sandbox compares the current host path
to the one recorded on the container (as the `ai.sandbox.ssh-auth-sock-host`
label) and warns when they disagree. The repair is:

```sh
ai-sandbox fix-ssh
```

This recreates the container (only the `ai-sandbox` service) with the
current `SSH_AUTH_SOCK` mounted. It is deliberately *not* automatic —
recreating tears down anything running inside, including attached shells
and long-running Claude sessions, so you get to decide when that's safe.

### Troubleshooting

From inside the container (`ai-sandbox user-exec zsh`):

```sh
echo $SSH_AUTH_SOCK          # should print /run/ai-sandbox/ssh-auth.sock
ssh-add -l                   # should list your host keys
ssh -T git@github.com        # should reply "Hi <user>! You've successfully authenticated"
```

If `ssh-add -l` reports "Could not open a connection to your authentication
agent", the mount is stale — run `ai-sandbox fix-ssh`. If it fails from the
host too, start an agent there first (`eval $(ssh-agent) && ssh-add`).

## Docker access

Some agents need to pull images, build, or run throwaway containers from
inside the sandbox. Docker access is enabled by setting `capabilities: [docker]`
in a profile (the bundled `docker` profile does this). Direct `docker.sock`
mounting would give the container root on the host (trivially escapable via
`docker run --privileged`), and Docker-in-Docker is heavy. Instead, the `docker`
capability starts a [`tecnativa/docker-socket-proxy`](https://github.com/Tecnativa/docker-socket-proxy)
sidecar on a private Compose network that exposes a **whitelisted** subset
of the host Docker API over TCP. The sandbox reaches it at
`DOCKER_HOST=tcp://docker-socket-proxy:2375`, which the standard `docker`
CLI picks up automatically — no other configuration required.

```sh
ai-sandbox start --profile base --profile docker
# inside the container:
docker pull hello-world
docker run --rm hello-world
docker search nginx
```

Enabled endpoints: `images`, `containers`, `build`, `networks`, `volumes`,
`exec`, `info`, `ping`, `version` (plus `POST` so writes/builds work).
Explicitly **denied**: swarm, nodes, services, secrets, configs, plugins,
system. See [`docker/docker-compose.proxy.yaml`](docker/docker-compose.proxy.yaml).

**Image search** goes through the daemon (`docker search …`), but nothing
stops the agent from hitting Docker Hub directly if that's more ergonomic:

```sh
curl -s 'https://hub.docker.com/v2/search/repositories/?query=nginx&page_size=3' | jq
```

### Security caveat

The proxy is a **mitigation, not a security boundary**. With `CONTAINERS=1`
and `POST=1` a hostile workload inside the sandbox can still escape via e.g.
`docker run -v /:/host alpine chroot /host ...`. Enable the `docker` capability
(`capabilities: [docker]` in a profile, or `--profile docker`) only when you
actually need Docker access and trust the workload.

## Network access

By default the sandbox can only reach GitHub, the Anthropic API, and the Go
module proxy (`proxy.golang.org`) — every other destination is dropped. The
npm registry (`registry.npmjs.org`) is additionally allow-listed, but only on
a boot where the image's pre-baked `claude` binary is absent (see
[`docs/architecture.md`'s "Rule shape"
paragraph](docs/architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)
for why it isn't unconditional like the other three). Three
capabilities extend that allow-list for
specific use cases, and a CLI flag extends it for anything else. All of these
are runtime-only: they change which egress rules the firewall applies at
container start, not what's baked into the image.

```sh
# Let the agent hit any public search/API endpoint over HTTPS
ai-sandbox start --profile web-search

# Let the agent reach services listening on the host (e.g. a local dev server)
ai-sandbox start --profile host-access

# Let the agent reach other devices on your LAN
ai-sandbox start --profile lan-access

# Allow one more specific destination without a named capability
ai-sandbox start --allow-egress 10.0.0.5:8080 --allow-egress registry.example.com:443

# Pin a hostname to a literal IPv4, then allow-list it separately to reach it
ai-sandbox start --add-host otel-collector:192.168.65.254 --allow-egress 192.168.65.254:4318
```

- **`web-search`** (`capabilities: [web-search]`) — allow egress to any
  public (non-private) IPv4 host on port 443. RFC 1918/link-local/loopback/
  CGNAT/multicast/reserved ranges are excluded, so this does not also grant
  LAN access.
- **`host-access`** (`capabilities: [host-access]`) — allow egress to any TCP
  port currently listening on the host, reached via `host.docker.internal`.
  The listening-port set is snapshotted once, from the host, when the
  container starts (macOS only — `lsof -iTCP -sTCP:LISTEN`); a host service
  started afterward isn't reachable until the container is recreated.
- **`lan-access`** (`capabilities: [lan-access]`) — allow egress to any IP
  address and TCP port on the host's LAN (local subnet). The LAN CIDR is
  detected once from the host at container-start time (macOS only); if
  detection fails (no default route, VPN-only interface, unrecognized
  netmask) the capability is a no-op rather than an error.
- **`--allow-egress <host-or-ip-or-cidr>:<port>`** — repeatable CLI flag that
  allow-lists one more host/IP/CIDR on one port, without needing a named
  capability or profile. Hostname entries are DNS-resolved once at
  container-init time and never refreshed (same one-shot-resolution behavior
  the built-in GitHub/Anthropic rules already have). Participates in
  [config persistence](docs/architecture.md#config-persistence-and-restore)
  like every other config-changing flag.
- **`--add-host <name>:<ip>`** — repeatable CLI flag that pins a
  caller-chosen hostname to a literal IPv4 address in the container's
  `/etc/hosts` (name *resolution* only). It does not by itself grant egress
  — reaching the pinned IP still requires `--allow-egress <ip>:<port>`.
  `host.docker.internal` is a reserved name and cannot be pinned via
  `--add-host` — it's already statically mapped, and the `host-access`
  capability already covers both resolution and egress for it, so no
  `--add-host`/`--allow-egress` pairing is needed for that one destination.
  See
  [`docs/architecture.md`'s "Caller-pinned host reachability: `--add-host`"](docs/architecture.md#caller-pinned-host-reachability---add-host)
  for the full mechanism.

### Security caveat

`host-access` and `lan-access` meaningfully broaden the attack surface
available to a compromised agent: `host-access` reaches whatever is
listening on your machine (a local database, an internal admin UI, a dev
server with no auth because it "only listens on localhost"), and
`lan-access` reaches every device and port on your local network. Enable
either only when you need it and trust the workload; `web-search` is
comparatively narrow (a single port, and no private-network destinations
at all). `--allow-egress` is a single port too, but its CIDR form has **no
minimum-prefix restriction** — the firewall accepts and applies whatever
prefix width you give it, down to `0.0.0.0/0`, and unlike `web-search` it
doesn't exclude private/reserved ranges. A CIDR that broad allow-lists
every IPv4 destination on that port. Prefer a single host/IP or the
narrowest CIDR that covers your actual destination; the flag will not
narrow it for you.

The same breadth responsibility applies to profile `network.allow` entries: they are applied verbatim on port 443 with no validation floor, so a profile entry like `0.0.0.0/0` defeats the default-deny scoping for that port. The profile validator and the firewall will not narrow or reject a CIDR regardless of width — choosing the right breadth is the operator's responsibility for both `network.allow` and `--allow-egress`.

## Current limitations and goals

- *OS support*: `ai-sandbox` is currently developed and tested on macOS. It may work on Linux, but this is untested. Full support for both Linux and Windows is planned.
- *Plugin binaries*: architecture-specific plugin binaries (e.g. Mach-O on
  macOS host, ELF on Linux in the container) are not handled. Most plugins
  drive behavior through scripts under `~/.claude/plugins/cache/...` which
  work on both sides, but a plugin shipping a native compiled hook would
  need explicit Linux-side handling.
- *Symmetric mutual exclusion*: see the concurrency invariant note above.
- *Profiles*: the profiles feature is implemented. The `--profile`, `--mode`, and `profiles create` surface described above is the current interface.

## Further reading

- [`docs/architecture.md`](docs/architecture.md) — how the CLI is structured,
  the phased command flow, and the design decisions behind per-variant image
  tagging, plugin mount generation, mutual exclusion, and the Docker proxy.
- [`docs/ai-sandbox-profiles-spec.md`](docs/ai-sandbox-profiles-spec.md) — full profiles specification: YAML schema, composition rules, storage and discovery, `profile-installer.js` interface, and the `profiles create` command.
- [`docs/next-steps.md`](docs/next-steps.md) — deferred features and known
  gaps (symmetric mutual exclusion, MCP service manager, plugin-binary
  architecture mismatch).
- [`CLAUDE.md`](CLAUDE.md) — this project's Claude Code-specific
  instructions (build/test commands, architecture summary, conventions);
  the de facto agent-instructions doc, since there is no `AGENTS.md`.

## License

[Apache-2.0](LICENSE)
