# Flow Tools Provisioning

## Purpose and scope

Resolve followup `NbZK` (`plan/followups.yaml`, main checkout): the flow
plugin's repo (`sdlcforge/flow`) ships a provisioning entrypoint (`make link` /
`scripts/provision-flow-tools.sh`) that puts `flow-claude` on `PATH` via `bun
link` and builds/verifies the host `flow-mcp` binary via `make build.mcp`.
That fix lives entirely in flow's own repo — it does nothing by itself unless
something inside an ai-sandbox container actually invokes it. This plan adds
that invocation as a new, conditional, idempotent, non-fatal `cont-init.d`
stage in this repo, so an interactive container session with the flow plugin
enabled gets a working `flow-claude` on `PATH` (and, best-effort, a built
`flow-mcp` binary) without any manual step.

**In scope:** a new `docker/rootfs/etc/cont-init.d/` stage that locates the
already-materialized `sdlcforge/flow` checkout for whichever marketplace the
`flow` plugin was installed from, and runs its `scripts/provision-flow-tools.sh`
as the host-mirrored user; integration test coverage for that stage's
conditional/idempotent/non-fatal behavior; architecture and profiles-spec
documentation updates describing the new stage and its network-egress
caveat.

**Out of scope:** any change to `docker/init-firewall.sh`'s default
allow-list, any new network capability, and any change to how Claude Code
itself installs/enables plugins or registers marketplaces (`10-plugin-setup`
is unchanged). No `git clone` step is introduced anywhere — see
[Investigation findings](#investigation-findings) below for why one is never
needed in any currently-supported configuration.

## Current status

No prior work exists on this plan. Phase 1 (`flow-tools-provisioning`) is
ready to start from a clean worktree; Phase 2 (`doc-updates`) depends on
Phase 1 landing first, per the [architectural implications
check](flow-mcp:d) that added it automatically (this change introduces a new
cont-init subsystem).

## Investigation findings

These were established by direct inspection of this host's live `~/.claude`
state and of the `sdlcforge/flow` checkout at
`/Users/zane/playground/sdlcforge/flow` (the `plugin_root` passed to this
planning session), not assumed:

1. **Where the checkout lives inside the container.** A Claude Code
   marketplace's `installLocation` (recorded in
   `~/.claude/plugins/known_marketplaces.json`, and mirrored into
   `~/.claude/settings.json`'s `extraKnownMarketplaces`) is *always* the
   full repo checkout root — for a `directory`-source marketplace (this
   host's actual `sdlcforge` entry: `{"source":"directory","path":
   "/Users/zane/playground/sdlcforge/flow"}`, `installLocation` identical to
   `path`) it is the literal on-disk path; for a `github`-source
   marketplace it is `~/.claude/plugins/marketplaces/<name>/`, a full clone
   Claude Code itself maintains. Neither case is the per-plugin cache at
   `~/.claude/plugins/cache/<marketplace>/<plugin>/<version>/` (confirmed by
   inspection: that cache directory contains only the `plugins/flow/`
   subtree — no top-level `Makefile`, no `scripts/`). The provisioning step
   must resolve the *marketplace's* `installLocation`, never the plugin
   cache path.
2. **No clone step is ever needed by ai-sandbox itself.** In `mirror` mode
   (the default), `~/.claude` is bind-mounted wholesale, so a `github`-source
   marketplace's clone is already present; a `directory`-source marketplace
   is reachable for free when its path falls under a tree ai-sandbox already
   bind-mounts by default (`~/playground`, read-write, regardless of mode —
   the case on this host, since the checkout lives at
   `~/playground/sdlcforge/flow`) or under `~/.config`. A path outside those
   trees would need a `~/.config/ai-sandbox/volume-maps` entry — a pre-existing
   escape hatch, not something this plan needs to add. In `static` mode there
   is no host mirroring at all; the only way `flow` becomes enabled there is
   via a profile's `marketplaces`/`plugins` fields, which the existing
   `10-plugin-setup` stage registers with `claude plugins marketplace add`
   inside the container itself — for a `github`-source ref that clones
   directly into the container's own (unmirrored) `~/.claude/plugins/marketplaces/`,
   which is then trivially reachable. Either way, by the time the new stage
   runs (after `10-plugin-setup`), whatever marketplace owns `flow` already has
   a materialized `installLocation` on disk, mode notwithstanding — the new
   stage's job is purely to *locate* it, never to clone one.
3. **Build-time vs. container-start.** Must be a `cont-init.d` stage, not a
   Dockerfile layer: the flow checkout only exists as host-mirrored,
   runtime Compose-volume state (or as state `10-plugin-setup` creates at
   container-start) — it is not visible during `docker build`, which has no
   access to Compose bind mounts. This matches why `10-plugin-setup` and
   `05-install-claude` are themselves `cont-init.d` stages and not Dockerfile
   `RUN` steps.
4. **Network/capability gating — no firewall change.** `bun link` itself
   needs no network (it only registers a symlink in bun's global link
   registry; flow's `package.json` `bin` entries are plain shell scripts, so
   no `node_modules` resolution is required either). `make build.mcp` does
   `go build`, whose `go.sum` references several distinct hosts beyond
   `github.com` (`golang.org/x/text`, `gopkg.in`, `cloud.google.com`,
   `boringssl.googlesource.com`, `cel.dev`, `al.essio.dev` as indirect/test
   deps) — so a cold Go module cache genuinely needs network beyond the
   default GitHub+Anthropic allow-list (Go's module proxy/checksum-database
   hosts, `proxy.golang.org`/`sum.golang.org`, would be the minimal single-host
   fix, but that is itself a new firewall/profile decision, out of scope
   here). In the common case this is a non-issue: `plugins/flow/tools/flow-mcp/bin/flow-mcp-<goos>-<goarch>`
   is a *platform-qualified* filename inside the same bind-mounted checkout
   tree, so if the host has already cross-compiled the Linux binary (as this
   host currently has — confirmed `flow-mcp-linux-amd64`/`flow-mcp-linux-arm64`
   already present on disk), Make sees the target up to date and does no
   network work at all. Given this uncertainty, the design treats
   `make build.mcp` failure (network-caused or otherwise) as non-fatal —
   `flow-claude` still lands on `PATH` regardless (the `bun link` step needs
   no network), and a cold-cache `flow-mcp` build failure is a warn-and-continue,
   not a blocker. No new firewall allow-list entry or capability is added by
   this plan; users who need a cold-cache `make build.mcp` to succeed can
   already reach `proxy.golang.org` (a public HTTPS host) via the existing
   `web-search` capability. Phase 2 documents this operational caveat.
5. **A load-bearing constraint on "non-fatal."** `docker/Dockerfile.base` sets
   `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, baked into the image so that **any**
   `cont-init.d` script exiting non-zero halts the entire container boot
   (this is the deliberate fail-closed design for the egress firewall
   handshake). The new stage must therefore *never* exit non-zero for any
   reason internal to flow-tools provisioning — every fallible command must
   be guarded so a failure only produces a warning on stderr, with the
   script's own exit code always `0`. This is stricter than "best effort"
   phrasing alone would suggest; it is a hard requirement enforced by the
   image's own boot-halt behavior.

## Overview

### Phase 1 — Flow Tools Provisioning (`phase-01-flow-tools-provisioning/`)

Single phase, two sequential tasks (task 2 depends on task 1's script
existing; not parallel-eligible):

1. [`001-add-flow-tools-cont-init-script.md`](./phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md) —
   add `docker/rootfs/etc/cont-init.d/11-flow-tools-provision`, the
   conditional/idempotent/non-fatal stage that locates the `flow` plugin's
   marketplace `installLocation` and runs `scripts/provision-flow-tools.sh`
   there as the host-mirrored user.
2. [`002-add-flow-tools-provisioning-integration-test.md`](./phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md) —
   add a `test/fixtures/plugins/` fixture and a
   `test/integration/flow_tools_provision_spec.sh` exercising task 1's stage
   end to end (enabled/absent, idempotent re-run, non-fatal-on-failure).

### Phase 2 — Documentation Updates (`phase-02-doc-updates/`)

Added automatically by the architectural-implications check (this change
introduces a new `cont-init.d` subsystem). One task:

1. [`001-update-architecture-docs.md`](./phase-02-doc-updates/001-update-architecture-docs.md) —
   review and update `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`,
   and `README.md` to describe the new stage, its ordering, and the
   network-egress caveat from investigation finding 4 above.

Runs after Phase 1 lands, since it references Phase 1's task docs and the
actual shipped behavior.
