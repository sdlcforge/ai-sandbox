# AI Sandbox Profiles Spec

## Purpose and scope

This document is the canonical specification for the ai-sandbox **profiles** feature. It is the source of truth for all implementation work, review, and user documentation relating to profiles.

A profile is the unit of environment configuration for ai-sandbox. Profiles replace ad-hoc CLI flags — `--docker`, `--no-chromium`, etc. — with reusable, composable YAML files that fully describe what an ai-sandbox container contains and how it is started. This document specifies the YAML schema, the composition rules, the storage and discovery order, the `profile-installer.js` interface, the `profiles create` command, and how profiles integrate with the existing CLI.

## Profile concept

A **profile** is a YAML file that defines a reproducible ai-sandbox environment. A profile names the apt packages to install, the Claude Code plugins to enable, the skill/hook/agent files to copy in, the host paths to bind-mount, the network allow-list additions, and the container mode (`mirror` vs. `static`). Profiles can be composed: running `ai-sandbox start --profile base --profile docker` merges both profiles before building or starting.

Profiles replace ad-hoc CLI flags for configuring the container's contents. They are the primary interface for customizing the environment and for sharing a reproducible setup with teammates or across projects.

## YAML schema

### Annotated example

```yaml
metadata:
  name: my-project
  version: "1.0.0"
  description: "Go + Docker access for the widget-fetcher project"
  author: "zane@example.com"
  requires: ">=0.5.0"
  # local is auto-set by profile-installer when local paths are detected;
  # marks the profile as containing paths that may not resolve on other machines.
  local: false

# "mirror" mirrors host identity (SSH keys, git config, ~/.claude, ~/.config)
# and applies profile additions on top. "static" is self-contained with no
# host identity mirroring, suitable for CI/CD and shared deployments.
mode: mirror

# Optional list of capabilities to include in the image.
# Currently supported: "docker", "chromium", "web-search", "host-access",
# "lan-access". The last three are runtime-only (no build-time effect) --
# see "Capabilities reference" below.
# Absent or empty means a lean image with no Docker CLI, no proxy sidecar,
# and no Chromium. Order does not matter.
capabilities: [docker]

# apt packages installed at image build time.
packages:
  - ripgrep
  - fd-find

# Path to a script run at image build time after packages are installed.
# Resolved relative to the profile file.
setup_script: scripts/setup.sh

# Claude Code plugin names to install and enable.
plugins:
  - claude-mem

# Skill files or directories to copy into the container.
# src is resolved relative to the profile file; dst is the in-container path.
skills:
  - src: skills/my-skill.md
    dst: /home/user/.claude/skills/my-skill.md

# Hook files to copy in. Same resolution rules as skills.
hooks:
  - src: hooks/post-tool.sh
    dst: /home/user/.claude/hooks/post-tool.sh

# Agent definition files to copy in.
agents:
  - src: agents/planner.md
    dst: /home/user/.claude/agents/planner.md

# Host paths to bind-mount into the container at run time (not copied at build
# time, unlike skills/hooks/agents). `~`, `${HOME}`, and `$HOME` are the only
# expansions performed -- no other variable, and no shell evaluation.
mounts:
  # Identity mount: dst defaults to the resolved src, matching what
  # ~/.config/ai-sandbox/volume-maps and the file:// marketplace auto-mount
  # already do. Read-write by default.
  - src: ~/.local/share/my-plugin-marketplace

  # A relative src resolves against the profile file's directory, exactly like
  # a skills/hooks/agents src. Give dst explicitly whenever the container path
  # should differ from the host path.
  - src: fixtures/seed-data
    dst: /opt/seed-data
    read_only: true

  # optional: true downgrades a missing host src from a hard error to a
  # warning-and-skip, so one profile can be shared across machines that do not
  # all have the path.
  - src: ${HOME}/.cache/my-optional-tool
    optional: true

# Environment variable names the profile requires.
# profile-installer validates these are set on the host before building.
required_env:
  - WIDGET_API_KEY

# Environment variable names the profile may use; absence is not an error.
optional_env:
  - WIDGET_STAGING_URL

network:
  # Hostnames or CIDRs to add to the iptables allow-list.
  # Extends the default allow-list (GitHub, Anthropic, proxy.golang.org, and
  # registry.npmjs.org when the image's pre-baked claude binary is absent).
  # V1 is additive only.
  allow:
    - api.example.com
    - 10.0.0.0/8
  # preset: reserved for a future "default no network" direction.
  # Not yet implemented; document the field for forward-compatibility.
  # preset: default   # "default" = the default allow-list above (current behavior)
  #                   # "none"    = outbound blocked; explicit allow only
```

### Field reference

All top-level keys are optional unless noted. Unknown keys produce a warning from `profile-installer.js` and are ignored.

#### `metadata` (object)

Ignored entirely during profile composition merges. The composed result has no `metadata` block.

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | yes | Human-readable profile name. |
| `version` | string | yes | Profile version; semver. |
| `description` | string | no | Short description of the profile's purpose. |
| `author` | string | no | Profile author (name or email). |
| `requires` | string | no | Minimum ai-sandbox version required to use this profile; semver range (e.g. `>=0.5.0`). |
| `local` | boolean | no | Auto-set by `profile-installer` when any `src` path in `skills`, `hooks`, or `agents` resolves outside the profile file's directory and outside `$XDG_CONFIG_HOME/ai-sandbox/`. Marks the profile as containing paths that may not resolve on other machines. Can also be set manually. |

#### `mode` (string)

Container identity mode. One of:

- `mirror` — the container mirrors the host's identity: SSH keys, git config, `~/.claude`, and `~/.config` are mounted and visible inside. Profile additions are applied on top. This is the current default behavior.
- `static` — self-contained environment; no host identity mirroring. The container's home directory is clean. Suitable for CI/CD pipelines, shared team deployments, or any scenario where reproducing the container on another machine is required.

Can be overridden at invocation time: `ai-sandbox start --mode static` overrides the profile value for that run without changing the profile file.

When no profile sets `mode`, the launcher behaves as if `mode: mirror` were set (preserving backward compatibility with pre-profile behavior).

#### `capabilities` (list of strings)

An optional list of named capabilities to include when building the image. Absent or empty means a lean image with no additional capability layers. The order of entries does not affect the result. Currently supported values:

- `docker` — installs the Docker CLI inside the container and attaches the `tecnativa/docker-socket-proxy` sidecar, exposed as `DOCKER_HOST=tcp://docker-socket-proxy:2375`. Replaces the former `--docker` / `--no-docker` CLI flags.
- `chromium` — installs Chromium and the X11 forwarding layer. Replaces the former `--no-chromium` CLI flag.
- `web-search` — allow-lists egress to any public (non-private) IPv4 host on port 443. Runtime-only; see [Capabilities reference](#capabilities-reference) below.
- `host-access` — allow-lists egress to any TCP port currently listening on the host, via `host.docker.internal`. Runtime-only.
- `lan-access` — allow-lists egress to any IP address and TCP port on the host's LAN (local subnet). Runtime-only.

Future ai-sandbox-defined capabilities can be added to this list without schema changes.

#### `packages` (list of strings)

apt package names to install at image build time, after the base image layers. Packages are installed in the order produced by the merge (see [Profile composition](#profile-composition)). Duplicates are deduplicated before the install command is built.

#### `setup_script` (string — path)

Path to a shell script run at image build time after all `packages` have been installed. Resolved relative to the profile file. The script runs as root inside the build container. When multiple composed profiles each specify a `setup_script`, `profile-installer` exits nonzero — this is a scalar conflict (see [Profile composition](#profile-composition)).

#### `plugins` (list of strings)

Claude Code plugin names to install and enable when the image is built. Plugin names are matched exactly — no substring matching — consistent with the plugin safety preflight's `name@marketplace` list matching and its strict host-process matching (see [`docs/architecture.md`'s "Concurrency invariant"](architecture.md#concurrency-invariant-why-plugin-detection-is-strict-about-matching)).

Plugins declared here take part in the plugin safety preflight's scan (`AI_SANDBOX_PLUGINS`), even when they are not yet installed on the host: such a plugin is classified by the allowlist and denylist only, and is otherwise `unknown` (which warns unless acknowledged with `--allow-plugin <name>`). A bare name that equals the name part of a denylisted plugin key (V1: `claude-mem`) is meant to resolve to that key and classify as `denied`.

> **Known limitation:** the preflight reads `AI_SANDBOX_PLUGINS` before `src/index.sh` derives it from the resolved profile, so in a normal invocation a profile's `plugins` are not yet visible to the preflight. Profile plugin scanning, and the bare-denylisted-name rule above, are therefore not effective until that ordering is fixed (a pre-existing defect, tracked as a project followup). Plugins loaded through the host's settings are scanned regardless.

> **Note:** Plugin names listed here are enabled individually. To register the marketplace that provides them, use the `marketplaces` field.

#### `marketplaces` (list of strings)

Marketplace sources to register inside the container at init time via `claude plugins marketplace add <ref>`. Each entry must start with `https://` or `file://`.

```yaml
marketplaces:
  - https://registry.example.com/plugins
  - file:///home/user/my-local-plugin
```

| Attribute | Value |
|-----------|-------|
| Type | `[string]` |
| Default | `[]` |
| Composition | union — entries from all composed profiles are merged, duplicates removed, original order preserved |

#### `enable_all_plugins` (boolean)

When `true`, enables all plugins from the last registered marketplace.

```yaml
enable_all_plugins: true
```

| Attribute | Value |
|-----------|-------|
| Type | `bool` |
| Default | `false` |
| Composition | OR — `true` if any composed profile or CLI flag sets it to `true` |

#### `skills` (list of objects)

Files or directories to copy into the container at image build time.

| Field | Type | Description |
|-------|------|-------------|
| `src` | string | Source path. Resolved relative to the profile file. Must exist at build time. |
| `dst` | string | Destination path inside the container (absolute). |

#### `hooks` (list of objects)

Hook files to copy into the container. Same `{src, dst}` structure and resolution rules as `skills`.

#### `agents` (list of objects)

Agent definition files to copy into the container. Same `{src, dst}` structure and resolution rules as `skills`.

#### `mounts` (list of objects)

Host paths to bind-mount into the container at run time. Unlike `skills`, `hooks`, and `agents` — which copy content into the image at build time — a `mounts` entry produces a `volumes:` entry in the generated compose override, so the host and the container see the same live directory or file. It is the profile-level equivalent of a `~/.config/ai-sandbox/volume-maps` line, and the mechanism a profile uses to declare a mount it knows it needs rather than requiring a hand edit to a global, user-owned file.

The field is named `mounts` rather than `volumes` because it declares bind mounts only: named Docker volumes, tmpfs mounts, and the container's own internal plumbing are not expressible here and are not intended to be.

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `src` | string | yes | — | Host path to bind. Expanded and resolved per [`src` and `dst` resolution](#src-and-dst-resolution) below; the result is always absolute. Must exist on the host unless `optional: true`. |
| `dst` | string | no | the resolved `src` | Absolute container path to bind it at. The default is an identity mount, matching `volume-maps` and the `file://` marketplace auto-mount. |
| `read_only` | boolean | no | `false` | `true` binds the path read-only (`:ro`); `false` binds it read-write. |
| `optional` | boolean | no | `false` | `true` downgrades a missing host `src` from a hard error to a warning, and the entry is dropped. |

Unknown keys inside a mount entry produce a warning and are ignored, mirroring the top-level unknown-key rule.

##### Read-write by default, spelled `read_only`

The access mode is a boolean named `read_only`, not a string named `mode`. `mode` is already a top-level profile key meaning `mirror` vs. `static`; reusing the token inside a mount entry to mean something unrelated would be a needless reading hazard. `read_only` is also the exact key Compose's own long-form volume syntax uses, so the mapping from the profile field to the emitted bind is obvious in both directions.

The default is **read-write**, which is a deliberate departure from least privilege, taken for three specific reasons:

- It matches the two mechanisms this field replaces or generalizes. `volume-maps` lines and `~/.<plugin>` dot-dir auto-mounts are both read-write; a profile field that silently behaved differently from the `volume-maps` line it is meant to replace would surprise every user migrating one.
- A read-only default reproduces the exact defect this phase exists to fix. The `file://` marketplace auto-mount is `:ro`, and that is why it cannot serve as the mount for a Claude Code marketplace checkout: the `11-flow-tools-provision` cont-init stage runs the checkout's own `provision-flow-tools.sh`, which builds `flow-mcp` *into* the checkout. Defaulting the new field to `:ro` would ship the same trap under a new name.
- The failure mode of a wrong read-only default is bad. It surfaces as a permission error deep inside an unrelated build or tool, far from the profile line that caused it, and — for a mount nested inside an already-writable tree — as a silent downgrade of that subtree. The failure mode of a wrong read-write default is that a mount the author intended to protect is writable, which is visible, correctable with one line, and not a privilege *escalation*: everything a `mounts` entry can reach is a path the invoking user already owns on the host.

`read_only: true` is the one-line opt-in, and read-only is the right choice for anything the container only needs to read.

##### `src` and `dst` resolution

`profile-installer` performs exactly one expansion on both `src` and `dst`, and it is not a shell expansion:

- A leading `~/`, or a `src`/`dst` that is exactly `~`, expands to the host's home directory.
- `${HOME}`, and `$HOME` when not followed by `[A-Za-z0-9_]`, expand to the host's home directory anywhere in the string.

Nothing else is expanded. No other environment variable, no command substitution, no arithmetic, no glob. This is a deliberate departure from `~/.config/ai-sandbox/volume-maps`, which is parsed with `eval` in `generate_volume_override()`: `volume-maps` is machine-local and user-owned, so `eval` there only ever executes what its own owner wrote, whereas a profile is a *shareable* artifact that can arrive from a teammate, a repository, or a marketplace. Inheriting `eval` would make "compose this profile" equivalent to "run this profile author's shell code on my machine". `${HOME}` is carved out because it is the one genuinely machine-varying value a portable profile needs, and expanding it host-side removes any reason for the author to reach for a general mechanism.

After expansion:

- A relative `src` resolves against the directory of the profile file that declared it, exactly like a `skills`/`hooks`/`agents` `src`. An absolute `src` is normalized in place. Symlinks are **not** resolved — Docker resolves the host path itself at container create, and pre-resolving would silently change what a deliberately-symlinked path points at.
- `dst` must be absolute after expansion; a relative `dst` is an error, since there is no meaningful base path to resolve it against inside the container. `dst` is normalized (duplicate separators collapsed, `.`/`..` segments resolved, trailing separator stripped except for `/`) so that destination comparison is a plain string equality.

A relative `src` with no `dst` therefore yields an identity mount at the *resolved host* path — which is usually not the container path the author wanted. Set `dst` explicitly whenever `src` is relative.

##### Character restrictions

`src` and `dst` must not contain `:`, `|`, or any ASCII control character (`0x00`–`0x1F`). Each is rejected at validation time with a nonzero exit. The three exclusions are each load-bearing for a downstream encoding: `:` is the separator in Docker's short bind syntax and in the `AI_SANDBOX_MOUNTS` per-entry encoding, `|` is the entry separator in that same variable (the convention established by `AI_SANDBOX_MARKETPLACES`), and `0x1F` is the field separator `container_labels_match()` uses to read the `ai.sandbox.mounts` label back out of `docker inspect`. Rejecting them at the profile boundary keeps every downstream parser a plain, unambiguous split.

Spaces and `#` are permitted: the generated compose override emits each entry as a single-quoted YAML scalar precisely so that a path containing them survives (an unquoted ` #` starts a YAML comment mid-scalar, which truncates the entry and silently degrades the bind into an anonymous named volume at the truncated path).

##### Missing `src`

A `src` that does not exist on the host is a **hard nonzero exit**, naming the missing path and the profile that declared it — the same rule `skills`, `hooks`, and `agents` already apply. Two reasons, beyond consistency with the precedent:

- Docker **creates** a missing bind source rather than failing. A typo'd `src` would silently materialize an empty directory on the host at the typo'd path and mount that empty directory into the container, where it presents as "my tool's data vanished" rather than as an error. Host-side existence validation is the only place this is catchable.
- A mount that silently did not happen is the exact failure this phase exists to remove.

`optional: true` is the escape hatch, and it is the reason the hard error is safe to keep as the default: a profile that legitimately wants a path only some machines have declares it optional and gets a warning-and-skip. Without that opt-in, the only way to express "mount this if present" would be to abandon the profile field and go back to `volume-maps`, which would defeat the field's purpose.

`optional` is consumed entirely host-side. An optional entry whose `src` exists is indistinguishable from a required one in every downstream artifact; an optional entry whose `src` is missing is dropped before any output is produced.

##### `mounts` and container identity

The composed mount set participates in the container-recreate decision through the `ai.sandbox.mounts` label, so editing a profile's `mounts:` list is not a silent no-op on the next `start`. It does **not** participate in the composition hash. Both decisions, and the four-source precedence rule that determines what is actually emitted, are specified in [Declared mounts and mount-source precedence](#declared-mounts-and-mount-source-precedence).

#### `required_env` (list of strings)

Environment variable names the profile requires. `profile-installer` validates that each named variable is present in the host environment before proceeding with a build. Missing required variables cause `profile-installer` to exit nonzero with a message naming the missing variable and the profile that declared it.

#### `optional_env` (list of strings)

Environment variable names the profile may use. Their absence is not an error. Documented so that users know what variables influence the container's behavior.

#### `network` (object)

| Field | Type | Description |
|-------|------|-------------|
| `allow` | list of strings | Hostnames or CIDRs to add to the iptables allow-list. Extends the default (GitHub, Anthropic, `proxy.golang.org`, and `registry.npmjs.org` when the image's pre-baked `claude` binary is absent — see [`docs/architecture.md`'s "Rule shape" paragraph](architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar)). V1 is additive only — there is no mechanism to remove defaults. Every entry — hostname or CIDR — is allow-listed on **port 443 only**; there is no per-entry port override and no all-ports carve-out for CIDR entries. `docker/init-firewall.sh` applies `iptables -d <entry> --dport 443 -j ACCEPT` verbatim for each entry, which accepts both hostnames and CIDRs natively. Marketplace hosts (from `marketplaces:` / `--add-marketplace`) get the same port-443-only treatment. |
| `preset` | string | Reserved for a future "default no network" direction (`default` or `none`). Field is parsed and stored but has no effect in V1. Do not set this field in V1 profiles. |

`allow` CIDR entries have no minimum-prefix validation. A broad CIDR (up to `0.0.0.0/0`) allow-lists every matching destination on port 443. Breadth is the profile author's and operator's responsibility, which matches the [README's Network access security caveat](../README.md#security-caveat-2).

## Capabilities reference

Capabilities are named features that extend the base image. They are declared in the `capabilities` list field of a profile and are implemented by assembling per-capability Dockerfile fragments at build time. The base image layer (`docker/capabilities/base.dockerfile`) is always included; each declared capability appends its own fragment (`docker/capabilities/<capability>.dockerfile`). An empty or absent `capabilities` list produces a lean image containing only the base layer — no Docker CLI, no socket proxy, no Chromium.

`web-search`, `host-access`, and `lan-access` are the first capabilities with no build-time effect: each one only extends the container's runtime egress-firewall allow-list (see `docker/init-firewall.sh`'s capability-dispatch block), so their Dockerfile fragments are intentionally empty (no-op) rather than absent — the fragment still has to exist to satisfy `docker/scripts/assemble-dockerfile.sh`'s validation that every named capability has a matching fragment file.

### `docker`

**What it installs:** The Docker CLI binary inside the container.

**What it enables:** The `tecnativa/docker-socket-proxy` sidecar is attached on a private Compose network and exposed as `DOCKER_HOST=tcp://docker-socket-proxy:2375` inside the container. The standard `docker` CLI picks up `DOCKER_HOST` automatically — no additional configuration required.

**Absence:** When `docker` is not in `capabilities`, no Docker CLI is installed and no proxy sidecar is started. The container cannot issue Docker API calls to the host daemon.

**Previously controlled by:** `--docker` / `--no-docker` CLI flags and the former `docker: boolean` profile field (both removed).

**Dockerfile fragment:** `docker/capabilities/docker.dockerfile`

### `chromium`

**What it installs:** The Chromium browser and the X11 forwarding layer (XQuartz integration on macOS).

**What it enables:** GUI-based browser automation or manual browsing from inside the container, forwarded to the host display via X11. On macOS, XQuartz is started automatically by the launcher when this capability is active.

**Absence:** When `chromium` is not in `capabilities`, no Chromium or X11 packages are installed. The container is headless.

**Previously controlled by:** `--no-chromium` CLI flag (removed; Chromium is now opt-in).

**Dockerfile fragment:** `docker/capabilities/chromium.dockerfile`

### `web-search`

**What it installs:** Nothing — this capability has no build-time effect (see the note above).

**What it enables:** Egress to any public (non-private) IPv4 destination on port 443. RFC 1918 private ranges, loopback, link-local, CGNAT, multicast, and other reserved ranges are excluded via dedicated `iptables` `RETURN` rules ahead of the `ACCEPT`, so this capability does not also grant LAN or host access.

**Absence:** When `web-search` is not in `capabilities`, egress remains restricted to the default allow-list (GitHub, Anthropic, `proxy.golang.org`, and `registry.npmjs.org` when the image's pre-baked `claude` binary is absent, plus any other active capability/`network.allow`/`--allow-egress` entries). This is also the general-purpose fallback for any Go-toolchain host the always-on `proxy.golang.org` firewall entry doesn't cover (e.g. `sum.golang.org`) or for a boot where `proxy.golang.org` itself fails to resolve — see [`docs/architecture.md`'s "Flow-tools provisioning" section](architecture.md#flow-tools-provisioning-the-11-flow-tools-provision-stage-and-its-firewall-entry).

**Dockerfile fragment:** `docker/capabilities/web-search.dockerfile` (no-op)

### `host-access`

**What it installs:** Nothing — this capability has no build-time effect (see the note above).

**What it enables:** Egress to any TCP port currently listening on the host, reached via `host.docker.internal`. The listening-port set is enumerated host-side (`lsof -iTCP -sTCP:LISTEN`, macOS only) once, at container-start time; a host service started after the container is already running is not covered until the container is recreated.

**Absence:** When `host-access` is not in `capabilities`, the container cannot reach any host-side listening port beyond what the default allow-list or another active capability already permits.

**Resolution-failure visibility.** `host-access` resolves `host.docker.internal` itself (via `getent ahostsv4`, in the firewall-init sidecar) to build its allow-list rule. If that resolution yields no IPv4 address, the capability fails soft — it logs and skips, the container still starts, but no host ports get allow-listed. This failure is durably surfaced rather than left as a container-init log line: `ai-sandbox detail` shows a `Warnings:` line (`host-access: host.docker.internal did not resolve to an IPv4 address; no host ports allow-listed`) and `--json` output carries a `host_access.resolved: false` field with a `reason`, whenever the container is running and the failure occurred on its current lifecycle. Absent a failure, `--json` reports `host_access.resolved: true` and human output shows no warning. A subsequent successful resolution (e.g. after recreating the container) clears the signal. See [`docs/architecture.md`'s "host-access resolution-failure visibility"](architecture.md#capability-driven-dynamic-firewall-rules) for the marker mechanism.

**Dockerfile fragment:** `docker/capabilities/host-access.dockerfile` (no-op)

### `lan-access`

**What it installs:** Nothing — this capability has no build-time effect (see the note above).

**What it enables:** Egress to any IP address and TCP port on the host's LAN (local subnet). The LAN CIDR is detected host-side (`route get default` + `ipconfig`, macOS only) once, at container-start time; detection failure (no default route, VPN-only interface, unrecognized netmask, non-macOS host) fails soft — the capability becomes a no-op rather than an error.

**Absence:** When `lan-access` is not in `capabilities`, the container cannot reach LAN hosts beyond what the default allow-list or another active capability already permits.

**Dockerfile fragment:** `docker/capabilities/lan-access.dockerfile` (no-op)

## Profile composition

Multiple profiles are composed when `ai-sandbox start --profile a --profile b` is invoked. Profiles are merged left to right in the order they appear on the command line (or in `default_profiles`; see [Default profiles](#default-profiles)).

### Merge rules by field type

| Category | Fields | Rule |
|----------|--------|------|
| Lists | `packages`, `plugins`, `marketplaces`, `capabilities`, `skills`, `hooks`, `agents`, `mounts`, `network.allow`, `required_env`, `optional_env` | Union. Items from each profile are concatenated in first-occurrence order. Simple string lists are deduplicated by exact equality. Object lists (`skills`, `hooks`, `agents`) are deduplicated on the resolved `{src, dst}` pair — an identical pair declared by two profiles is kept once. `mounts` is deduplicated on the normalized `dst` alone, per the next row. |
| Destination-keyed list | `mounts` | Union, deduplicated on the normalized `dst`. The leftmost profile that claims a destination wins. A later entry claiming the same `dst` with an identical `src`, `read_only`, and `optional` is dropped silently; one that differs in any of them is dropped with a warning naming both profiles and which entry won. Composition happens after `src`/`dst` expansion and resolution, so `~/x` and `${HOME}/x` collapse to one entry. If the winning entry is later dropped because it is `optional: true` and its `src` is missing, the destination is absent from the composed output, and it is never re-opened to a lower-precedence profile's competing entry for that destination. |
| Scalars | `mode`, `setup_script` | Error on conflict. If two composed profiles both set the same scalar to different values, `profile-installer` exits nonzero with a message naming the conflicting profiles and the field. If only one profile sets a scalar, that value is used. If no profile sets a scalar, the field is absent in the merged result and the launcher applies its built-in default. |
| Boolean OR | `enable_all_plugins` | `true` if any composed profile sets it to `true`; `false` otherwise. |
| `metadata` | entire block | Ignored. The merged result has no `metadata` block. |

#### Field-level composition summary

| Field | Type | Composition |
|-------|------|-------------|
| `marketplaces` | `[string]` | union |
| `enable_all_plugins` | `bool` | OR |
| `plugins` | `[string]` | union |
| `mounts` | `[{src, dst?, read_only?, optional?}]` | union, deduplicated on normalized `dst`, leftmost profile wins |

### Scalar conflict example

Composing `mirror` (which sets `mode: mirror`) with `static` (which sets `mode: static`) is an error:

```text
profile-installer: scalar conflict on field "mode":
  profile "mirror" sets mode=mirror
  profile "static" sets mode=static
Resolve by using only one of these profiles, or override with --mode at invocation time.
```

### List deduplication

String lists are deduplicated by exact equality. Order among surviving elements follows first-occurrence order across the composed profiles (the element from the leftmost profile that introduced it is kept in position; later duplicates are dropped).

## Profile storage and discovery

When a profile name `<name>` is requested, `profile-installer` searches the following locations in priority order, using the first match:

1. `./profiles/<name>.yaml` — project-local profile, relative to the current working directory.
2. `$XDG_CONFIG_HOME/ai-sandbox/profiles/<name>.yaml` — user global profile. `$XDG_CONFIG_HOME` defaults to `~/.config` when unset, making the effective path `~/.config/ai-sandbox/profiles/<name>.yaml`.
3. Bundled profiles shipped with ai-sandbox in its install tree.

Profile names must be valid POSIX filename components (no path separators). Requesting a name with a `/` in it is an error.

## Local vs. shareable profiles

A profile is **local** when any `src` path in its `skills`, `hooks`, or `agents` blocks resolves to a path that is:

- outside the profile file's own directory, **and**
- outside `$XDG_CONFIG_HOME/ai-sandbox/` (the user's global ai-sandbox config dir).

Profiles installed from `~/.claude/skills/` or `./.claude/skills/` and similar are common examples. `profile-installer` auto-detects this condition when loading a profile and sets `local: true` on the in-memory profile object, emitting a warning:

```text
warning: profile "my-project" references paths outside its directory and outside
$XDG_CONFIG_HOME/ai-sandbox/. Setting local=true. This profile may not be usable
on other machines.
```

`profiles create` sets `local: true` in the written YAML when it auto-discovers paths from `~/.claude` or `./.claude/`.

Local profiles are not inherently unshareable — the profile file itself can be committed to source control and used by a team — but their `src` paths are absolute or relative to the current machine's filesystem layout and may not resolve on another machine. Teammates who clone the profile must update `src` values to match their own filesystem.

### `mounts` does not participate in local detection

A `mounts` entry's `src` never sets `local: true`, and never emits the warning above. This is a deliberate exception, not an oversight.

The rule exists to answer "is the content this profile *ships* reachable on another machine?" A `skills`/`hooks`/`agents` `src` names content the profile carries with it, so a `src` pointing outside the profile's own directory is a genuine portability signal. A `mounts` `src` names a path that belongs to the *host environment* rather than to the profile — that is the entire point of the field — and is almost always absolute and outside both the profile directory and `$XDG_CONFIG_HOME/ai-sandbox/`. Inheriting the rule would therefore set `local: true` on very nearly every profile that declares a mount, which does not add information; it removes it, by making the flag stop distinguishing anything.

Portability of a declared mount is handled by two mechanisms that report on the machine where the answer actually differs, rather than by a flag baked in on the machine where the profile was written:

- A missing `src` is a hard nonzero exit naming the path and the declaring profile — a louder, more actionable signal than `local: true`, delivered exactly where the path is absent.
- `optional: true` declares up front that a machine without the path is a supported case.

`profiles create` does not auto-discover mounts, so its own `local: true` rule is unaffected.

## Standard profiles (bundled)

ai-sandbox ships the following profiles in its install tree. They are always available by name without any per-user or per-project configuration.

| Name | Description |
|------|-------------|
| `base` | Go, Node.js (nvm), Bun, zsh + Oh My Zsh, git-delta, jq, build-essential. Extracted from the current Dockerfile. This is the fully-featured default runtime. |
| `docker` | Sets `capabilities: [docker]`. Compose with `base` or any other profile to add Docker CLI and socket-proxy access inside the container. |
| `chromium` | Sets `capabilities: [chromium]`. Adds Chromium browser and X11 forwarding layer. |
| `web-search` | Sets `capabilities: [web-search]`. Allow-lists egress to any public (non-private) IPv4 host on port 443. |
| `host-access` | Sets `capabilities: [host-access]`. Allow-lists egress to any TCP port currently listening on the host, via `host.docker.internal`. |
| `lan-access` | Sets `capabilities: [lan-access]`. Allow-lists egress to any IP address and TCP port on the host's LAN. |
| `mirror` | Sets `mode: mirror`. No other effect. Compose with any other profile to explicitly select mirror mode. |
| `static` | Sets `mode: static`. No other effect. Compose with any other profile to select self-contained mode for CI/CD use. |

## Default profiles

`~/.config/ai-sandbox/config.yaml` contains a `default_profiles` list:

```yaml
default_profiles:
  - base
  - mirror
```

When `ai-sandbox start` is called with no `--profile` flags, the `default_profiles` list is used as if the user had passed `--profile base --profile mirror`. The pre-populated default is `[base, mirror]`, which reproduces the behavior of a pre-profile ai-sandbox invocation.

Users can change the defaults by editing this file. `profiles create` does not modify `default_profiles` — users add their own profiles to the list manually.

## Image tagging by profile

Profile-based images are tagged `ai-sandbox:profile-<composition-hash>`.

The `<composition-hash>` is a short hash derived from the ordered, resolved list of composed profile names after deduplication and default expansion (e.g. `base+mirror` or `base+mirror+docker`), along with the resolved `capabilities` list from the merged profile. Because capabilities determine which Dockerfile fragments are assembled, they must be part of the hash input — two compositions that resolve to the same profile names but different capability sets produce different images and therefore different tags. The hash is stable: the same combination of profile names and capabilities always produces the same tag, regardless of wall-clock time or machine.

`is_build_stale` determines whether a rebuild is needed. For profile-based builds it checks:

1. The `docker/` directory mtime (existing behavior).
2. The mtime of each resolved profile YAML file in the composition.
3. The mtime of each `src` file referenced by `skills`, `hooks`, `agents`, and `setup_script` in the merged profile.

If any of these files is newer than the image's `docker image inspect .Created` timestamp, the image is considered stale and is rebuilt before starting.

`mounts` is **not** part of the composition-hash input. The hash names an *image*, and a bind mount has no image content: nothing is copied in at build time and no Dockerfile fragment is selected. Including it would fragment the image cache and force a full rebuild every time a mount is added, removed, or repointed, buying nothing. The precedent is `--allow-egress` / `--add-host`, which are likewise runtime-only, likewise excluded from the hash, and likewise carry their own `ai.sandbox.*` labels. `network.allow` is excluded from the hash for the same runtime-only reason, but it is not compared by `container_labels_match()` and has no `ai.sandbox.*` label of its own: a `network.allow` edit changes `AI_SANDBOX_NETWORK_ALLOW`, which changes Compose's own rendered service config and therefore its `config --hash` output, and `container_config_drifted()` (`src/utils.sh`) catches that directly against the container's `com.docker.compose.config-hash` label — a config-hash-driven recreate rather than the documented label/`container_labels_match()` triad the other dimensions on this page follow. Wiring the full triad for `network.allow` is tracked separately (followup PmJ2), deferred until the `--allow-egress` CLI-delta work lands. `is_build_stale`'s rule 2 above still fires on any profile-YAML edit, including a `mounts:`-only edit, so a redundant rebuild happens anyway — that is a pre-existing over-approximation of build staleness, unchanged and unaffected by this decision. What a `mounts:` edit *must* trigger is a container **recreate**, and that is the [`ai.sandbox.mounts` label](#container-identity-the-aisandboxmounts-label)'s job, not the hash's.

The previous variant-key scheme (`ai-sandbox:<variant>` derived from `--no-chromium`/`--no-docker` flags) is superseded by the profile hash scheme. Images built against specific flag combinations will remain on disk but the launcher will no longer generate them for new invocations.

## Declared mounts and mount-source precedence

`generate_volume_override()` (`src/volume-override.sh`) is the single emission point for every bind mount ai-sandbox adds on top of the static compose files. With the `mounts` field it has four input sources.

| # | Source | Origin | Default mode | Destination |
|---|--------|--------|--------------|-------------|
| 1 | `~/.config/ai-sandbox/volume-maps` | machine-local, user-owned file | read-write | `src`, or the `src:dst` form |
| 2 | profile `mounts:` | composed profile YAML | read-write | `dst`, defaulting to `src` |
| 3 | `~/.<plugin>` dot-dir auto-mounts | derived from installed Claude Code plugins | read-write | identity |
| 4 | `file://` marketplace auto-mounts | derived from composed `marketplaces:` entries | read-**only** | identity |

Sources 1, 3, and 4 pre-date this field. `mounts:` is the fourth, and it is an upgrade of an existing mechanism rather than the first one: source 4 already gives a profile a way to reach a host path, but only read-only, only coupled to a `marketplaces:` declaration (which forces `metadata.local: true`), and only for the one path shape a marketplace manifest has.

Deduplication happens in two stages, in two different programs. `profile-installer.js` deduplicates *within* source 2, across the composed profiles, per the [`mounts` merge rule](#merge-rules-by-field-type); by the time `AI_SANDBOX_MOUNTS` reaches bash it already holds at most one entry per destination. `generate_volume_override()` then deduplicates *across* all four sources, per the rules below. Neither stage subsumes the other: the installer cannot see sources 1, 3, and 4, and bash cannot attribute a losing entry to the profile that declared it.

### Precedence

Highest to lowest: **`volume-maps` > profile `mounts:` > dot-dir auto-mounts > `file://` marketplace auto-mounts.**

- `volume-maps` is highest because it is the machine-local escape hatch. A shareable profile cannot know about every machine it runs on, and the user must be able to correct or redirect a profile's declared mount on their own machine without editing — or forking — the shared artifact. This is the ordinary "more local overrides more shared" configuration-layering rule, and it is what keeps `volume-maps` meaningfully alive rather than merely tolerated.
- Profile `mounts:` outranks sources 3 and 4 because it is *explicit*: it says what it wants, whereas the dot-dir and marketplace mounts are inferred from something else the user asked for.
- The dot-dir auto-mount outranks the marketplace auto-mount so that, in the one case where they can collide (a `file://` marketplace living at exactly `~/.<plugin>`), the read-write mount survives and the read-only one loses. A collision must never resolve toward silently dropping write access.

Precedence — not emission order — decides the winner. The implementation processes sources in the order above and emits winners in that same order, so the outcome does not depend on where in the function a given block happens to sit.

Adopting that order changes the line order of the generated override relative to today (the dot-dir block currently runs first and would run third). Nothing depends on it: after destination-keyed dedup no two entries can share a target, and Docker applies nested binds parent-before-child regardless of the order they appear in.

### Deduplication

The dedup key is the **normalized destination path**: duplicate separators collapsed, `.`/`..` resolved, trailing separator stripped except for `/`. Host-filesystem symlink resolution is not applied (the destination is a container path; resolving it against the host filesystem would be meaningless — and on a host with unrelated symlinks in the same namespace, e.g. macOS's `/var` → `/private/var`, would actively produce the wrong key). A narrow exception: a fixed table of the container base image's own known directory symlinks (`/var/run` → `/run`, `/var/lock` → `/run/lock`) is applied to the key so, e.g., `/var/run/myapp` and `/run/myapp` from two different mount sources collide instead of silently stacking.

- An entry whose destination is already claimed by a higher-precedence source is dropped.
- The drop is **silent** when the losing entry is identical to the winner in source path and read-only mode — no information is lost.
- The drop emits a **warning** naming both sources, both source paths, and which one won, when they differ. A silently discarded mount is the exact failure class this rule exists to eliminate; discarding one without saying so would just move the failure.

Nested destinations are not collisions. `/a` and `/a/b` are distinct keys, and Docker applies nested binds parent-before-child, so both take effect. The `${HOME}/playground` rule below exists precisely because *nesting*, not collision, is the hazard there.

Only bounded, single-digit-to-low-double-digit entry counts reach this comparison (declared mounts, plus `volume-maps` lines, plus installed plugins, plus `file://` marketplaces), and the launcher targets macOS's stock bash 3.2, which has no associative arrays. A plain array of claimed destinations scanned linearly is therefore the intended implementation; the resulting O(n²) comparison is a deliberate, bounded choice, not an oversight.

#### What a collision does today

This dedup rule fixes a real pre-existing defect, and the defect's observed shape is worth stating precisely, because it is not what an unaided reading of Docker's behavior suggests:

- The Docker **engine** rejects two binds at the same destination outright: `docker run -v /tmp:/mnt/x -v /etc:/mnt/x:ro …` fails with `Duplicate mount point: /mnt/x`.
- **Compose does not let that reach the engine.** Measured against Docker Compose v5.3.0, same-target `volumes:` entries are merged before the container is created — both within a single file and across `-f` files — and the last entry wins, silently. A container created from a file declaring both of the binds above comes up with exactly one mount, the second one. `docker/docker-compose.static-playground.yaml` already documents and *depends on* the cross-file half of this behavior to replace the base file's read-write `~/playground` bind with a read-only one.

So a cross-source collision in `generate_volume_override()` today does not fail loudly at container create; it silently drops one of the two mounts, with the survivor decided by emission order inside the function. A `volume-maps` line and a `file://` marketplace auto-mount naming the same destination, for instance, resolve in favor of the marketplace entry — which is read-only — silently downgrading a mount the user asked for read-write. That is strictly worse than a hard failure and is why the fix is required regardless of which behavior a given Docker/Compose version exhibits: the design must not depend on either.

### Reserved and skipped destinations

`${GENERATED_COMPOSE}` is appended to `COMPOSE_FILES` (`src/index.sh`) *after* the base `docker-compose.yaml` and after every overlay file. Combined with target-keyed replacement above, anything the generated override emits wins over the base and every overlay at the same destination. A declared mount therefore has to be prevented from claiming a destination the container's own plumbing owns.

**Rejected at validation time (nonzero exit, naming the entry and the profile).** A `dst` at or under any of the ai-sandbox-internal prefixes — `/run/ai-sandbox`, `/mnt/ai-sandbox`, `/var/lib/ai-sandbox-rw`, `/var/lib/ai-sandbox-overlay`, `/var/lib/ai-sandbox-firewall` — or exactly `${HOME}/.claude` or exactly `${HOME}/.config`. These are, respectively, the SSH-agent socket and exec-pid tmpfs, the overlay lower layers, the sudo-only read-write overlay paths, the overlay upper/work storage, the firewall handshake volume, and the two host-identity mounts. Replacing any of them breaks the container in ways that surface far from the cause. Prefixes rather than an exact list, so a future internal mount is covered without a spec change. Strict subpaths of `${HOME}/.claude` (e.g. `${HOME}/.claude/plugins/x`) are *not* reserved — those nest normally and are a legitimate thing to want.

A `dst` that is a **strict ancestor** of any of the destinations above is rejected too, as an exact destination only — never its other descendants. Docker applies nested binds parent before child, so a profile mounting an ancestor (e.g. `/run`, `/var`, `/mnt`, `/`, or `${HOME}` itself) would have its host directory bound first, and ai-sandbox's own reserved child mountpoints — such as `/run/ai-sandbox/ssh-auth.sock` — would then be created *inside* that host-controlled directory, giving the profile a persistent, host-visible foothold in the reserved namespace. The rejected-ancestor set is derived from the reserved-destination list above, not hard-coded, so a future reserved prefix automatically brings its own ancestors with it. Siblings and descendants of a reserved destination stay allowed: `/run/myapp`, `/var/lib/myapp`, `/mnt/data`, `/var/lock`, and `${HOME}/projects` are all still accepted.

**The rejection is on the destination Linux actually resolves, not on the literal string.** `mount(2)` resolves a bind-mount target through symlinks in *every* path component, including the last, and the container's base image (`docker/Dockerfile.base`: `FROM ubuntu:latest`) ships the standard Debian/Ubuntu `base-files` symlink `/var/run` → `/run`. A `dst` of `/var/run/ai-sandbox/ssh-auth.sock` is therefore mounted by the engine at the reserved `/run/ai-sandbox/ssh-auth.sock`, stacked on top of ai-sandbox's own bind and shadowing it — and Compose does not merge the two entries, because their literal targets differ. A pure string-prefix check misses this entirely. The reject therefore matches when *either* the literal `dst` or its base-image-symlink-resolved form hits a reserved destination *or is a strict ancestor of one* — e.g. `/var/run` is rejected because it resolves to `/run`, a strict ancestor of the reserved `/run/ai-sandbox`; the error message names both the declared `dst` and the resolved form when they differ. The resolution is a fixed table of the base image's directory symlinks (`/var/run` → `/run`, `/var/lock` → `/run/lock`), not a `realpath()` — the installer runs on the host and has no view of the container filesystem. Only `/var/run` aliases a reserved destination today; the image's other directory symlinks (`/bin`, `/sbin`, `/lib` → `/usr/*`) target trees no reserved destination lives under. The mount is still *emitted* at the `dst` the profile declared: resolution feeds the reserved-destination check only, and does not rewrite a legitimate alias-form destination like `/var/run/myapp`.

**Skipped at emission time, with a warning.** A `dst` at or under `${HOME}/playground`. The base compose file already bind-mounts that whole tree read-write unconditionally, and `--static-playground` stacks an overlay over it; a redundant entry is at best a no-op, and at worst silently downgrades an already-writable subtree to read-only (nested case) or repoints the playground mount at a different source and defeats `--static-playground`'s write isolation entirely (exact-match case). Sources 1, 3, and 4 already skip silently here; the declared source skips *and warns*, because unlike the other three it represents something a profile author explicitly asked for.

**Emitted, with a warning.** A `dst` strictly under `${HOME}/.config` when the copy-on-write config overlay is active (mirror mode without `--no-isolate-config`). The bind is applied at container create and then shadowed by the overlayfs that `02-overlay-config` mounts at `${HOME}/.config` during init, so it is harmless but ineffective. The warning names `--no-isolate-config` as the way to make it take effect. The overlay-active check must read `${EFFECTIVE_MODE:-mirror}` and `${NO_ISOLATE_CONFIG:-false}` in nounset-safe form — unit tests call `generate_volume_override()` directly, without `parse_options()` having run.

### Emitted compose output

Each surviving mount becomes one entry in the generated override's `volumes:` list, in Docker's short bind syntax, as a **single-quoted YAML scalar** with any embedded `'` doubled:

```yaml
services:
  ai-sandbox:
    volumes:
      - '/Users/zane/.local/share/sdlcforge-flow-source:/Users/zane/.local/share/sdlcforge-flow-source'
      - '/Users/zane/fixtures/seed:/opt/seed-data:ro'
```

Read-write entries carry no mode suffix, matching what the existing three sources already emit; read-only entries carry `:ro`. Quoting is not cosmetic: an unquoted path containing ` #` truncates at the `#` (YAML starts a comment mid-scalar), and the truncated `src`-only remainder is then parsed by Compose as an *anonymous named volume* at that path — a silent data-loss shape. Because all four sources share one emission loop, quoting hardens the three pre-existing sources as well.

### Transport from the installer to bash

`profile-installer.js` carries mounts in the **JSON blob**, the same channel `marketplaces` uses, as a `mounts` array of fully-resolved, fully-defaulted objects. `src/index.sh` then flattens it into `AI_SANDBOX_MOUNTS` alongside the other `AI_SANDBOX_*` passthrough variables:

```bash
AI_SANDBOX_MOUNTS="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '(.mounts // [])
           | map(.src + ":" + .dst + ":" + (if .read_only then "ro" else "rw" end))
           | join("|")')"
```

The encoding is `<src>:<dst>:<mode>` per entry, entries joined with `|`, `mode` always literally `rw` or `ro`, and the variable is the empty string when there are no mounts. `|` as the entry separator follows the `AI_SANDBOX_MARKETPLACES` convention. All three fields are always present — `dst` is already defaulted and `mode` is already resolved, so there is no defaulting left for bash to do — meaning a consumer splits on `|` and then takes exactly three `:`-separated fields. That split is unambiguous because `src` and `dst` are guaranteed to contain no `:` and no `|` by the [character restrictions](#character-restrictions) enforced at the profile boundary. Entry order is composition order, which is deterministic for a given profile list.

`AI_SANDBOX_MOUNTS` is exported alongside `AI_SANDBOX_MARKETPLACES` and its siblings because Compose has to see it to interpolate the `ai.sandbox.mounts` label. It is **not** added to the container's `environment:` block: nothing inside the container consumes it, and the mount set is already fully visible in-container as the mounts themselves. `generate_volume_override()` reads it from the environment in the same nounset-safe `${AI_SANDBOX_MOUNTS:-}` form it already uses for `AI_SANDBOX_MARKETPLACES`, so unit tests can set it directly without going through `profile-installer.js`.

### Container identity: the `ai.sandbox.mounts` label

`docker/docker-compose.yaml` carries `ai.sandbox.mounts: "${AI_SANDBOX_MOUNTS:-}"` alongside `ai.sandbox.add-host` and `ai.sandbox.allow-egress`, and `container_labels_match()` (`src/utils.sh`) compares it with the `:-` default form on both sides, so a container created before this label existed compares equal instead of provoking a spurious recreate prompt. Because `AI_SANDBOX_MOUNTS` is derived from profile *content*, editing a profile's `mounts:` list changes the label and correctly prompts to recreate — which the composition hash, computed over profile *names* plus capabilities, cannot do.

The label carries the **declared, composed** mount set: what the profiles asked for, before cross-source dedup and before the `${HOME}/playground` skip. That keeps it a pure function of the profile composition, which is what this label's own comparison needs. Mount drift originating in the other three sources — a new `~/.<plugin>` directory appearing, a hand-edited `volume-maps`, a changed `file://` marketplace path — does not change this label, so `container_labels_match()`'s mounts dimension specifically still can't see it. It is no longer silent, though: all three sources feed `generate_volume_override()`'s emitted `volumes:` list, so a change to any of them changes Compose's own rendered service config and therefore its `config --hash` output, which `container_config_drifted()` (`src/utils.sh`) compares directly against the container's `com.docker.compose.config-hash` label — see [`docs/architecture.md`'s "Config persistence and restore"](architecture.md#config-persistence-and-restore). A host-derived mount change on an existing instance now goes through the same consent gate as any other drift, for both a running and a stopped instance, instead of recreating (or silently keeping) without a prompt.

The label name is `ai.sandbox.mounts`, matching the `ai.sandbox.<field>` shape every other config-dimension label already uses. No alternative was warranted: the field is named `mounts`, the label names the field.

`mounts` is deliberately **absent** from the `ai.sandbox.config` record. That label is the canonical *CLI-input* record `restore_saved_config()` decodes to rehydrate a bare `start`/`enter`, and it stores CLI deltas only: profile-contributed values are excluded by design because re-running `profile-installer.js` against the profile names `restore_saved_config()` rehydrates from the record's own `profiles` field reproduces them for free. (The similarly-named `ai.sandbox.profiles` *label* is a separate, display/identity artifact compared by `container_labels_match()`; it plays no part in restoring the profile list — see the Matches part of [`docs/architecture.md`'s "Config persistence and restore"](architecture.md#config-persistence-and-restore).) `mounts:` is profile-only, with no CLI equivalent to persist, so it needs no entry and gets none. `restore_saved_config()` therefore needs no change: a bare `start` restores the profile *names*, re-resolves them, and re-derives the identical mount set.

This label's meaning is unchanged by the persisted mounts state below: it still carries the declared, composed set only, and `container_labels_match()` still compares only this label for the mounts dimension. `ai-sandbox detail`'s Mounts display, however, no longer reads this label as its primary source — see the next section for what it reads instead and why.

### Persisted mounts state for `detail`

`ai-sandbox detail`'s "Mounts:" section used to decode the `ai.sandbox.mounts` label directly, which meant it showed the *declared, composed* set — the previous section's definition — rather than what was actually bound. That let it disagree with the container's real mounts in both directions: a declared mount that lost a destination collision, or that was skipped under `${HOME}/playground`, still showed as mounted; an `optional: true` entry whose `src` went missing never appeared at all (followup fism).

**What is persisted.** `generate_volume_override()` (`src/volume-override.sh`) already computes, every time it runs, both the winning entry per destination (`_VO_WIN_*`, across all four sources) and — as of this fix — every entry it drops, with a reason:

| Layer | Drop | Reason |
|---|---|---|
| Profile (`bin/profile-installer.js` `compose()`) | a later profile's `mounts:` entry, differing from an earlier profile's entry at the same `dst` | `destination-collision` |
| Profile (`bin/profile-installer.js` `validateMounts()`) | an `optional: true` entry whose `src` is missing | `optional-src-missing` |
| Emission (`src/volume-override.sh` `_vo_claim_mount()`) | any of the four sources, differing from a higher-precedence source at the same `dst` | `destination-collision` |
| Emission (`src/volume-override.sh`, profile `mounts:` source only) | a declared mount skipped because its destination is under `${HOME}/playground` | `playground-reserved` |

An identical-duplicate drop (same `src` and mode as the winner) is not recorded at either layer — the mount is in effect via its winner, so there is nothing to report as dropped. A collision's record names the winner (`{source, src}`, plus `profile` for a profile-layer collision); a `playground-reserved`/`optional-src-missing` record does not.

`bin/profile-installer.js` carries its own drops in the JSON blob as `dropped_mounts: [{src, dst, read_only, profile, reason, winner?}]`, alongside the unchanged `mounts` array — this is purely additive: `mounts`, `AI_SANDBOX_MOUNTS`, and the composition hash are byte-for-byte unaffected, so it cannot itself be a source of a spurious recreate.

`_vo_write_mounts_state()` (`src/volume-override.sh`) merges both layers — the emission-layer winners/drops it just computed, plus the profile-layer drops read from `PROFILE_JSON.dropped_mounts` — into one JSON document:

```json
{
  "effective": [{"src": "...", "dst": "...", "read_only": false, "source": "volume-maps"}],
  "dropped": [
    {"src": "...", "dst": "...", "read_only": true, "source": "marketplace", "profile": null,
     "reason": "destination-collision", "winner": {"source": "volume-maps", "src": "...", "profile": null}}
  ]
}
```

`source` is one of `volume-maps`, `profile-mounts`, `dot-dir`, or `marketplace` (the same four sources [Declared mounts and mount-source precedence](#declared-mounts-and-mount-source-precedence) lists, above). `profile` is non-null only for a profile-layer drop, whose declaring profile is known; an emission-layer drop's origin has already lost that attribution by the time it reaches bash (see [Transport from the installer to bash](#transport-from-the-installer-to-bash)).

**Where it is written.** `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/mounts-state.json` — the same per-instance cache directory as `${GENERATED_COMPOSE}`. `src/index.sh`'s `create` arm, `src/utils.sh`'s `fix_ssh()`, and the generic-forwarding `up` arm each call `_vo_write_mounts_state()` immediately after their own `docker compose ... up -d` call **succeeds** — never before, and never from `generate_volume_override()` itself, which runs on every invocation including `detail`, `stop`, and `delete`. The `start`/`enter` arm's own call is narrower, per the start-restart-idempotency plan's consent gate (`start_consent_gate()`/`start_compose_up()`, `src/utils.sh` — see [`docs/architecture.md`'s "Config persistence and restore"](architecture.md#config-persistence-and-restore)): it runs on the plain (no-drift) and confirmed-recreate branches, but **not** on a declined stopped instance's keep branch (`up -d --no-recreate --remove-orphans`) — that branch left the container's creation-time binds untouched, so writing this invocation's freshly computed mount set would record binds that were never actually applied, the exact hazard this write-after-success rule exists to prevent.

**Why a file, not a label.** Requirement 1 fixes `ai.sandbox.mounts`'s meaning in place; a *new* label carrying effective/dropped detail would need to never change value except when the emitted `volumes:` list or an existing identity label also changes — otherwise Compose's own config-hash comparison could recreate a container `container_labels_match()` says still matches. Proving that independence for every source of drift (host-side `volume-maps` edits, a `~/.<plugin>` dot-dir appearing, a `file://` marketplace path changing) is exactly the class of bug this task exists to fix, not reproduce under a new name. A plain host-side JSON file sidesteps the question entirely: it participates in no `docker compose config` comparison, so nothing it contains can trigger a recreate no matter when it changes.

**Why write-after-success, not write-unconditionally.** `generate_volume_override()`'s own computation reflects *this invocation's* host state, which can differ from what the running container actually has bound (`volume-maps` and the other host-derived sources still don't change the `ai.sandbox.mounts` label itself — see the previous section — though, per that section's correction, they can now still trigger the consent gate via Compose's own config-hash). Writing on every invocation, including `detail` itself, would silently overwrite an accurate creation-time record with a fresh, potentially-stale recomputation presented as if it were authoritative. Writing only immediately after a *successful* `up -d` ties the record to a real container mutation, and skipping the write on failure — or on a declined stopped-instance recreate that keeps the container as-is, per the "Where it is written" note above — means neither a failed `create`/`start` nor a kept-as-is stopped instance ever leaves a state file describing binds that were never actually applied.

**Compatibility.** A container created before this fix has no `mounts-state.json`. `detail` falls back to decoding `ai.sandbox.mounts` as before (declared set only, no drop/source information), with a one-line note that the effective/dropped breakdown is unavailable for that container — it never errors, and it never fabricates a source or a drop reason it cannot know.

### Decision index

Every design decision the `mounts` field required, and where it is stated:

| Decision | Outcome | Where |
|----------|---------|-------|
| Field name | `mounts` | [`mounts` (list of objects)](#mounts-list-of-objects) |
| Entry shape | `{src, dst?, read_only?, optional?}` | [`mounts` (list of objects)](#mounts-list-of-objects) |
| Access-mode representation and default | boolean `read_only`, default `false` (read-write) | [Read-write by default, spelled `read_only`](#read-write-by-default-spelled-read_only) |
| `src` expansion policy | bounded `~` / `${HOME}` / `$HOME` only; no `eval`, no other variable | [`src` and `dst` resolution](#src-and-dst-resolution) |
| Relative-path resolution | `src` against the declaring profile's directory; `dst` must be absolute | [`src` and `dst` resolution](#src-and-dst-resolution) |
| Characters forbidden in `src`/`dst` | `:`, `\|`, `0x00`–`0x1F` | [Character restrictions](#character-restrictions) |
| Missing-`src` behavior | hard nonzero exit, with an opt-in `optional: true` warning-and-skip | [Missing `src`](#missing-src) |
| `local: true` participation | none | [`mounts` does not participate in local detection](#mounts-does-not-participate-in-local-detection) |
| Composition-hash participation | none | [Image tagging by profile](#image-tagging-by-profile) |
| Composition merge rule | union, deduplicated on normalized `dst`, leftmost profile wins | [Merge rules by field type](#merge-rules-by-field-type) |
| Transport encoding | JSON blob `mounts` array → `AI_SANDBOX_MOUNTS` as `\|`-joined `src:dst:mode` | [Transport from the installer to bash](#transport-from-the-installer-to-bash) |
| Cross-source precedence | `volume-maps` > `mounts:` > dot-dir > `file://` marketplace, keyed on destination | [Precedence](#precedence) |
| `${HOME}/playground` handling | skip, with a warning for the declared source | [Reserved and skipped destinations](#reserved-and-skipped-destinations) |
| Container-identity label | `ai.sandbox.mounts`, carrying the declared composed set | [Container identity: the `ai.sandbox.mounts` label](#container-identity-the-aisandboxmounts-label) |
| `ai.sandbox.config` participation | none | [Container identity: the `ai.sandbox.mounts` label](#container-identity-the-aisandboxmounts-label) |
| `detail`'s effective/dropped mount reporting | per-instance `mounts-state.json` file, written after a successful `up -d`, not a label | [Persisted mounts state for `detail`](#persisted-mounts-state-for-detail) |

## The `profile-installer.js` Node script

`bin/profile-installer.js` is the boundary between profile YAML and bash. It is invoked by the bash launcher (`src/index.sh` and related modules) and consumes one or more profile names. It runs in the host Node.js environment (not inside the container).

### Responsibilities

1. **Parse and validate profile YAML.** Uses a YAML parsing library (e.g. `js-yaml`). Emits schema-validation errors on unknown keys (warning, not error) and on type mismatches (error, exits nonzero).
2. **Resolve profile discovery.** For each named profile, search the three locations in [Profile storage and discovery](#profile-storage-and-discovery) order. Exit nonzero if a profile is not found.
3. **Apply composition rules.** Load all named profiles in order, apply the merge rules in [Profile composition](#profile-composition), and exit nonzero on scalar conflicts. The output is a single merged profile object.
4. **Resolve capabilities to Dockerfile fragments.** For each capability named in the merged `capabilities` list, locate the corresponding Dockerfile fragment (`docker/capabilities/<capability>.dockerfile`). Assemble these fragments — along with the base image fragment (`docker/capabilities/base.dockerfile`) — into the effective Dockerfile used for the image build. This replaces the previous ARG/variant approach and scales to future capabilities without schema changes.
5. **Resolve paths.** For each `src` in `skills`, `hooks`, `agents`, and for `setup_script`, resolve the path relative to the profile file that declared it. Validate that each resolved path exists. Exit nonzero on missing paths.
6. **Resolve and validate `mounts`.** Apply the bounded `~`/`${HOME}` expansion, resolve a relative `src` against the declaring profile's directory, default `dst` to the resolved `src`, normalize `dst`, and enforce the [character restrictions](#character-restrictions) and the reserved-destination rejections in [Declared mounts and mount-source precedence](#declared-mounts-and-mount-source-precedence). A missing `src` exits nonzero unless the entry sets `optional: true`, in which case it warns and drops the entry. Mount entries are a distinct field class from `skills`/`hooks`/`agents`: they have an optional `dst`, two boolean flags, and their own existence rule, so they are not validated by the object-list pass.
7. **Detect local paths.** Implement the auto-detection rule from [Local vs. shareable profiles](#local-vs-shareable-profiles). Set `local: true` on the in-memory merged object and emit a warning when detected. `mounts` is excluded from this rule — see [`mounts` does not participate in local detection](#mounts-does-not-participate-in-local-detection).
8. **Validate `required_env`.** For each name in the merged `required_env` list, check that the variable is present in `process.env`. Exit nonzero with a descriptive error message naming the missing variable and the profile that declared it.
9. **Compute the composition hash.** Derive `<composition-hash>` from the ordered list of resolved profile names. The resolved `capabilities` list is included as an input to this hash. `mounts` is not an input. Output the hash as part of the shell-sourceable block.
10. **Output to stdout** in the three formats described below.

### Output formats

The script writes to stdout in three blocks, separated by sentinel lines so the bash caller can extract each block:

**Shell-sourceable `KEY=VALUE` block** — consumed via `eval "$(profile-installer.js ...)"` or sourced into a subshell. Variables exported:

```bash
PROFILE_MODE=mirror          # or "static", or "" if no profile set it
PROFILE_CAPABILITIES=docker  # space-separated capability names, or "" if none
PROFILE_IMAGE_TAG=profile-a1b2c3d4   # ai-sandbox:profile-<hash>
PROFILE_LOCAL=false          # "true" if any composed profile is local
PROFILE_COMPOSITION_HASH=a1b2c3d4
```

**Newline-delimited absolute-path pairs** — one line per file-copy operation, in the form `<absolute-src-path>\t<dst-path>`. Three separate sections, each preceded by a sentinel comment, cover skills, hooks, and agents respectively. The bash caller iterates these lines to copy files into the build context.

**JSON blob** — a single JSON object on one line, read via `jq` by the bash caller for structured data:

```json
{
  "packages": ["ripgrep", "fd-find"],
  "plugins": ["claude-mem"],
  "marketplaces": ["https://registry.example.com/plugins"],
  "enable_all_plugins": false,
  "network_allow": ["api.example.com", "10.0.0.0/8"],
  "required_env": ["WIDGET_API_KEY"],
  "optional_env": ["WIDGET_STAGING_URL"],
  "mounts": [
    {
      "src": "/Users/zane/.local/share/my-plugin-marketplace",
      "dst": "/Users/zane/.local/share/my-plugin-marketplace",
      "read_only": false
    },
    { "src": "/Users/zane/profiles/fixtures/seed-data", "dst": "/opt/seed-data", "read_only": true }
  ]
}
```

Every `mounts` entry in the blob is fully resolved and fully defaulted: `src` and `dst` are absolute, and `read_only` is always present. `optional` is **not** emitted — it is consumed entirely host-side, so an optional entry whose `src` exists is indistinguishable from a required one here, and an optional entry whose `src` is missing has already been dropped. `src/index.sh` flattens this array into `AI_SANDBOX_MOUNTS` as described in [Transport from the installer to bash](#transport-from-the-installer-to-bash).

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success. Stdout contains the three output blocks. |
| 1 | Input error: profile not found, unknown key (only for strict-mode callers), type mismatch, missing `src` path (including a non-`optional` `mounts` entry), a `mounts` `dst` that is relative or reserved, a `mounts` `src`/`dst` containing `:`, `\|`, or a control character, scalar conflict, or missing required env var. Stderr contains a human-readable error. |

## The `profiles create` command

`ai-sandbox profiles create <name>` scaffolds a profile YAML file by auto-discovering skills, hooks, and agents from the standard locations and prompting the user for any remaining configuration.

Profile listing (`ai-sandbox profiles ls`) and deletion (`ai-sandbox <name> delete`) are documented in `README.md`'s [CLI reference](../README.md#cli-reference) rather than duplicated here — this section covers only `profiles create`'s own flags and auto-discovery behavior, not the general CLI grammar.

### Flags

| Flag | Default | Description |
|------|---------|-------------|
| `<name>` | required | Positional argument (not a flag). Profile name, used as the filename (`<name>.yaml`) and the `metadata.name` value. |
| `--mode <mirror\|static>` | `mirror` | Container mode. Written to `metadata` and the `mode` field. |
| `--output <path>` | `./profiles/<name>.yaml` | Destination path for the written YAML file. |
| `--plugins <name,...>` | (empty) | Comma-separated list of plugin names to include. Can be specified multiple times. Also accepted interactively when not given. |

### Auto-discovery

`profiles create` discovers source files from the following locations, in order:

- Skills: `~/.claude/skills/` and `./.claude/skills/` (current working directory).
- Hooks: `~/.claude/hooks/` and `./.claude/hooks/`.
- Agents: `~/.claude/agents/` and `./.claude/agents/`.

Each discovered path is added to the appropriate list in the generated YAML with `src` set to the absolute resolved path and `dst` set to the corresponding in-container path under `/home/<user>/.claude/`.

If any discovered path is outside `$XDG_CONFIG_HOME/ai-sandbox/`, `profiles create` sets `local: true` in the written YAML (matching the `profile-installer` auto-detection rule).

### Output

On success, `profiles create` writes the profile YAML to `--output` and prints the generated file path to stdout:

```text
Created profile: ./profiles/my-project.yaml
```

The `--output` parent directory is created if it does not exist.

## Invocation changes

### Passing profiles to commands

Profiles are composed by passing `--profile` once per profile, in order:

```sh
ai-sandbox start --profile base --profile docker
```

Multiple `--profile` flags are merged left to right according to the composition rules.

### Overriding mode at invocation time

`--mode <mirror|static>` overrides the `mode` value from the composed profile for that run only. It does not modify the profile file.

```sh
ai-sandbox start --profile base --mode static
```

### `--add-host`: pinning a stable host IPv4

```sh
ai-sandbox start --add-host myhost:192.168.65.254
```

`--add-host <name>:<ip>` is a repeatable, public CLI flag — independent of
the profile system — that pins a caller-supplied hostname to a literal IPv4
address inside the container's `/etc/hosts`. It exists because Docker
Desktop's `host.docker.internal` resolution has proven not to be uniformly
IPv4 across otherwise-identical installs; rather than have ai-sandbox try to
detect or resolve a host IPv4 itself, the caller supplies the IP it wants and
ai-sandbox threads it into the container verbatim. Repeat the flag to pin
multiple entries in one invocation.

**Validation contract.**

| Part | Rule |
|------|------|
| `<name>` | Must be a valid hostname. Cannot be `host.docker.internal` (case-insensitively) — that name is reserved (see below). |
| `<ip>` | Must be a bare IPv4 literal (e.g. `192.168.65.254`). No CIDR and no hostname form — unlike `--allow-egress`'s host part, which accepts either. |

A spec with anything other than exactly one `:` separating `<name>` from
`<ip>`, or that fails either check above, is rejected at parse time with a
distinct error message per failure mode and a nonzero exit; nothing partial
is applied.

**`host.docker.internal` is reserved.** ai-sandbox already statically maps
this exact name to the container's host-gateway IP. Supplying
`--add-host host.docker.internal:<ip>` is rejected outright,
case-insensitively (so `HOST.DOCKER.INTERNAL` is rejected too) — both at
parse time and when restoring a previously-saved value — rather than
accepted-then-warned: it would create a second, conflicting `/etc/hosts`
entry for the same name with no reliably-controllable resolution precedence,
and could indeterminately retarget which IP the `host-access` capability's
firewall rule (which resolves that same name) actually allow-lists. See
[`docs/architecture.md`'s "Caller-pinned host reachability: `--add-host`"](architecture.md#caller-pinned-host-reachability---add-host)
for the full mechanism.

**Persistence.** `--add-host` is CLI-only — there is no profile-level
equivalent to compose it with — so, like `--allow-egress`, its full
effective value is persisted verbatim across `start`/restore and compared on
every explicit invocation, prompting for consent before a value change would
otherwise silently recreate a running container. See
[`docs/architecture.md`'s "Config persistence and restore"](architecture.md#config-persistence-and-restore).

#### Downstream-automation-consumer contract

`--add-host` is the stable, documented mechanism for an automation caller to
pin a host-side service's IPv4 for a container created via
`ai-sandbox instances create` (or the normal `create`/`start` path
generally), independent of Docker Desktop's variable `host.docker.internal`
resolution. The motivating consumer is Flow's flow-run-optimizer, which
needs its in-container process to report OpenTelemetry data to a host-side
collector.

**Pinning a name only makes it *resolvable* — reaching it under the
default-deny firewall additionally requires an egress allowance.** The two
composition paths:

- **`host.docker.internal` itself is not pinnable via `--add-host`** (it is
  reserved — see above). Reaching it stays governed entirely by the
  `host-access` capability (`capabilities: [host-access]`; see
  [Capabilities reference](#capabilities-reference) above): `host-access`
  independently resolves `host.docker.internal` and allow-lists its IPv4 on
  the host's currently-LISTENing TCP ports, with a resolution-failure signal
  now surfaced in `ai-sandbox detail`/`--json` output if that resolution
  fails (see the [`host-access`](#host-access) entry above). A caller whose
  host reliably resolves `host.docker.internal` needs nothing from
  `--add-host` for this case.
- **Any other name is the `--add-host` path.** A caller that cannot rely on
  `host.docker.internal` resolving as expected — or that simply wants a
  stable, self-controlled endpoint entirely immune to Docker Desktop's
  resolution variance — pins a name it chooses (e.g. `otel-collector`) to a
  host IPv4 it has determined by its own means (ai-sandbox does not detect
  or validate host-side reachability of the pinned IP; that determination is
  the caller's responsibility): `--add-host otel-collector:192.168.65.254`.
  This makes the name *resolvable* inside the container. To make it
  *reachable*, the caller must also pass
  `--allow-egress 192.168.65.254:4318` (the pinned IP and target port) —
  `host-access`'s firewall rule is hardcoded to `host.docker.internal` and
  does not cover any other name. The caller's application then targets the
  pinned name (`otel-collector:4318`), not `host.docker.internal`,
  sidestepping the resolution question entirely.

`--add-host` does not fix `host.docker.internal` resolution itself — no
host-side IPv4 auto-detection ships in ai-sandbox. It gives a caller a
name/IP mapping it fully controls, composed with an explicit egress grant,
as the documented alternative to depending on Docker Desktop's resolution
behavior.

### Removed flags

The following CLI flags are removed in the profiles release:

| Removed flag | Replacement |
|---|---|
| `--docker` | `--profile docker` or `capabilities: [docker]` in a profile |
| `--no-docker` / `-D` | Omit the `docker` profile and omit `docker` from any `capabilities` list in composed profiles |
| `--no-chromium` | Omit the `chromium` profile (Chromium is opt-in via `--profile chromium` or `capabilities: [chromium]`) |

Callers using the removed flags receive a clear error message directing them to the profile-based equivalent.

### Backward compatibility

When `ai-sandbox start` is invoked with no `--profile` flags and no `default_profiles` override, the launcher uses `[base, mirror]` as the default composition. This reproduces pre-profile behavior for users who have not opted into profiles yet.
