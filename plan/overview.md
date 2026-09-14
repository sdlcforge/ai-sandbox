# Overview: restart-firewall-handshake

## Purpose and scope

Fix followup **2ST6** (priority: high): an `ai-sandbox` instance is
effectively single-boot. After an instance's first `stop`, the
`<instance>_firewall-handshake` volume's per-boot nonce handshake between
`ai-sandbox`'s `03-init-firewall` cont-init stage and the `firewall-init`
sidecar is never correctly re-armed, so every later `start` boots, serves
`user-exec` normally for about a minute, then exits 1 at ~66s with
`03-init-firewall` reporting "firewall-init sidecar did not signal
completion within 60s" — even though the sidecar's own log on that same boot
says the firewall was applied and verified. The only current recovery is
`delete` (which drops the handshake volume) followed by a fresh `create`.

Full root-cause analysis: [root-cause-analysis.md](./notes/root-cause-analysis.md).
In short: the `firewall-handshake` volume is not torn down by `stop`, so a
previous lifecycle's `expected-token` file is still present the instant the
`firewall-init` sidecar container starts on a restart. The sidecar's wait
loop treats mere *existence* of that file as sufficient to read it, and can
do so before the new lifecycle's `03-init-firewall` (much later in
`ai-sandbox`'s own `cont-init.d` chain) has overwritten it with a fresh
token — so the sidecar signs its completion marker with the stale,
previous-lifecycle token, and `03-init-firewall`'s (otherwise-correct)
content-equality check against its own fresh token never matches. This is
near-deterministic on a restart, not a rare timing accident, because the
sidecar only needs `ai-sandbox`'s network namespace to exist (available the
instant the container is created) while `03-init-firewall` runs late in
`ai-sandbox`'s own boot sequence.

**What must change:** the CLI must clear the previous lifecycle's
handshake-protocol state (`expected-token`, `applied`, `applied-ipv6`) from
the `firewall-handshake` volume, host-side, immediately before any
`docker compose ... up -d` that (re)starts the `ai-sandbox` + `firewall-init`
pair against a volume that may carry prior state — removing the race
structurally (no ordering assumption between the two containers) rather than
tweaking either in-container script's timing.

**What must not change:**
- The fail-closed posture itself: `03-init-firewall` must continue to
  refuse to start the sandbox absent a confirmed, current-lifecycle egress
  firewall. This fix narrows *false* refusals; it must not introduce any
  path where an unconfirmed or stale firewall is accepted (no
  weakening/removal of the content-equality check, no reintroduction of the
  `006`-era existence-only or "snapshot-and-wait-for-change" designs —
  see the notes file for why the latter reintroduces a mirror-image race).
- Current CLI/flag behavior (no compatibility constraints beyond this).
- The `docker compose <verb>` raw passthrough (`src/index.sh`'s final
  `else` arm, e.g. a literal `ai-sandbox up`) is a pre-existing, documented
  escape hatch that already bypasses other guardrails (`ensure_image`,
  `cleanup_stale_container`, `confirm_stop_running`); it is out of scope
  here for the same reason those other guardrails don't cover it either.

**Success criteria:**
1. A freshly `create`d instance still boots cleanly (no regression).
2. That same instance, after `stop` then `start`, boots cleanly and serves
   `user-exec` normally past the 66s mark that currently fails.
3. A second `stop`/`start` cycle on the same instance also succeeds (ruling
   out a fix that merely shifts the failure to the second restart).
4. `fix-ssh` (which also force-recreates `ai-sandbox` + `firewall-init`
   against the same, potentially-stale volume) is covered by the same fix.
5. `shellspec` unit-test and `make test.integration` coverage exists for the
   new behavior, per this project's existing test conventions
   (`CLAUDE.md`).

**Hard constraints:** macOS-first bash 3.2 compatibility
(`bin/ai-sandbox.sh`'s shebang target — no bash-4+-only constructs);
`shellcheck` must pass; edits go in `src/*.sh` (never `bin/ai-sandbox.sh`
directly — regenerated via `make build`).

## Current status

Planning complete. Single phase, one implementation task plus (per the
architectural-implications check below) one documentation-update task.

## Overview

### Phase 1 — Firewall Handshake Restart Fix (1 task)

One coherent area (the firewall-handshake protocol and its three
`docker compose up -d` call sites), fix and its validation handed to a
single task since they are tightly coupled — the live Docker restart-cycle
check *is* the acceptance evidence for the fix, mirroring how this
project's own prior handshake-race fixes (`006-fix-marker-handshake-race`,
`007-nonce-based-firewall-handshake`, both single tasks combining the fix
and a dedicated regression spec) were scoped.

1. [001-fix-stale-handshake-state-on-restart.md](./phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md) —
   add a best-effort helper that clears the `firewall-handshake` volume's
   per-lifecycle token/marker files immediately before every
   `docker compose ... up -d` that (re)starts `ai-sandbox` + `firewall-init`
   against a possibly-reused volume (`src/index.sh`'s `start`/`enter` arm,
   `src/utils.sh`'s `fix_ssh()`, and defensively `src/create.sh`'s initial
   `up -d`); add `shellspec` unit tests for the new helper and its call-site
   ordering; add a new `test/integration/` spec that exercises a real
   `create` → `stop`/`start` → `stop`/`start` cycle against Docker and
   asserts each boot reaches a running, past-66s state instead of exiting 1.

### Phase 2 — Documentation Updates (registered by the architectural-implications check)

`docs/architecture.md`'s "Egress firewall: default-deny, enforced by a
privilege-isolated sidecar" section currently asserts "Content comparison —
not marker existence or clearing — is what makes the handshake race-free
across restarts", which this fix's own root-cause finding shows is
incomplete: content comparison alone is race-free only *within* a single
boot's two containers, not across a `stop`/`start` boundary where a stale
token can be read before the fresh one is published. This is a
spec-documented-behavior change (see the architectural-implications
checklist below), so a `doc-updates` phase/task is registered to bring that
section (and cross-check `docs/ai-sandbox-profiles-spec.md`) in line with
what actually ships.

## Architectural implications check

- Modifies a public API or component boundary? No — CLI verbs and flags are
  unchanged; this only changes internal orchestration timing/state around
  existing `docker compose up -d` calls.
- Introduces a new subsystem? No.
- **Changes spec-defined behavior? Yes.** `docs/architecture.md`'s
  "Egress firewall" section makes an explicit, now-incomplete claim about
  the handshake being "race-free across restarts" purely via content
  comparison; this task adds the host-side reset step that actually makes
  that claim true across a `stop`/`start` boundary, and the doc needs to
  describe it.
- Adds or removes significant tracked state? No new persistent state is
  added; a pre-existing persistence gap (stale marker/token files
  surviving `stop`) is closed by clearing them at the right point.

→ At least one item is checked, so a `doc-updates` phase (one task,
`update-architecture-docs`) is registered per the `analyze-change-request`
task procedure's architectural-implications check.
