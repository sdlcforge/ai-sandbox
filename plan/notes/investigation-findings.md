# Investigation Findings

## Purpose and scope

Code-state findings gathered while planning the six decided followup items (AK1Z, RbKz, FCGy, fism, DFR8, fFSX). They record where the current code already differs from the followup text, so implementing agents start from the real state of the code rather than the text as written in `plan/followups.yaml`. They do not revisit any decision.

## FCGy: part (a) is already in the image

The FCGy followup says `S6_BEHAVIOUR_IF_STAGE2_FAILS` "is unset everywhere in this project". That was true when the item was filed on 2026-07-11. It is no longer true:

- `docker/Dockerfile.base` bakes `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, with a long SECURITY comment explaining why.
- `test/integration/firewall_fail_closed_spec.sh` is an end-to-end regression spec. It forces a `03-init-firewall` timeout by running the image with no sidecar and asserts that the container halts. It also has a `=0` fail-open contrast case.
- `test/integration/container_spec.sh` asserts that `printenv S6_BEHAVIOUR_IF_STAGE2_FAILS` returns `2` inside a running container.
- `docs/architecture.md` ("Halting on firewall failure", in the egress-firewall section) documents the setting.

So part (a) of the decision only needs to be **verified and preserved**, not re-implemented. Part (b), the ordering window, is still open. `firewall_fail_closed_spec.sh`'s own comment confirms it: "s6-overlay runs every cont-init.d script before deciding pass/fail, then brings the container down."

## FCGy part (b): what runs inside the window today

When `03-init-firewall` exits 1, s6-overlay (legacy cont-init runner, `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`) still runs every later `cont-init.d` script before it halts. The container's OUTPUT policy is still the default ACCEPT during all of that:

| Stage | Network or sensitive action in the window |
|---|---|
| `04-write-credentials` | Decodes OAuth credentials into `~/.claude/.credentials.json`. |
| `05-install-claude` | `bun install -g @anthropic-ai/claude-code` from the public registry, if claude is missing. |
| `06-overlay-playground` | Mounts the overlay. No network. |
| `10-plugin-setup` | `claude plugins marketplace add` / `plugins install`, which fetch over the network. |
| `11-flow-tools-provision` | Runs a marketplace's `scripts/provision-flow-tools.sh` (arbitrary repo script; `go build` fetches modules). |

A `docker exec` into the container also succeeds throughout this period, because the container is exec-able as soon as s6-svscan starts.

## Related pre-existing boot-window race (overlaps fFSX; raw-exec part now owned by Phase 1 task 003)

`docs/next-steps.md` ("Boot-window race between `enter`/`docker exec` and the firewall handshake") and `docs/architecture.md` both record that `start`/`enter`/`create --enter` return, or attach, right after `up -d`. That happens before `03-init-firewall` has confirmed the firewall. fFSX (make `start` block until cont-init completes) closes this race for every launcher code path.

A raw `docker exec` issued outside the launcher is not affected by fFSX, but is **not** out of scope for this plan: it is owned by Phase 1 task 003 (`003-close-raw-exec-boot-window.md`, added after plan review at the user's request). That task closes the network-namespace-open window itself (from the firewall-init sidecar's start onward, and across idempotent re-runs), independent of which command attached to the container. It measures, and may not fully close, the earlier window between the ai-sandbox container's own start and the sidecar's start (its "W1") — see that task document for the current status and any recorded residual.

## s6-overlay version is not pinned

`src/tool-versions.sh` resolves `S6_OVERLAY_VERSION` from the latest GitHub release when the tool cache is cold. A fix for FCGy or fFSX that depends on an undocumented internal of one s6-overlay release can therefore break silently on a later rebuild. Both tasks' Requirements carry this constraint.

## `up -d` call sites that (re)start the ai-sandbox container

- `src/index.sh`: the `start`/`enter` arm (`docker compose ... up -d --remove-orphans`, then `run_enter_shell_if_requested`).
- `src/create.sh`: `do_create()` step 4 (then optional `start_shell` for `create --enter`).
- `src/utils.sh`: `fix_ssh()` (`up -d --force-recreate --no-deps ai-sandbox firewall-init`).
- `src/claude-credentials.sh`: re-runs `up -d --force-recreate` against `COMPOSE_FILES` (see the comment near its line 451).

## fism: where mounts are dropped today

Mounts are dropped in two independent layers:

1. **`bin/profile-installer.js`**, before `AI_SANDBOX_MOUNTS` or the `ai.sandbox.mounts` label is produced:
   - `compose()` drops a later profile's `mounts:` entry that collides on normalized `dst` with an earlier (leftmost) profile's entry. It warns when the two differ.
   - `validateMounts()` drops an `optional: true` entry whose `src` is missing, with a warning.
   Because these drops happen before rendering, entries dropped here are **absent** from the `ai.sandbox.mounts` label, which is the "silently hidden" direction.
2. **`src/volume-override.sh` `generate_volume_override()`**, at emission time:
   - `_vo_claim_mount()` implements first-claim-wins across four sources (volume-maps > profile `mounts:` > `~/.<plugin>` dot-dirs > `file://` marketplaces). It drops losers, warning when they differ.
   - A profile `mounts:` entry whose destination is under `${HOME}/playground` is skipped with a warning.
   These entries are **present** in the label, so `ai-sandbox detail` shows them as mounted when they are not. That is the "falsely shown" direction.

`src/status.sh` `_status_gather_mounts()` reads only the `ai.sandbox.mounts` label. That label is also compared by `running_config_matches()` in `src/utils.sh` as part of container identity, so its meaning must not change.

## AK1Z: allow-list precedent

`docker/init-firewall.sh` section 2.5 (`proxy.golang.org`) already sets the pattern for an unconditional allow-list entry for a host with no stable, narrow, published CIDR. It resolves the host per boot with `getent ahostsv4`, collapses duplicates with `sort -u`, adds one ACCEPT rule on port 443 per IP, and wraps the resolution in `|| true` so a failure warns and continues. `test/integration/container_spec.sh` has the matching reachability example (`still allows egress to proxy.golang.org`).

## RbKz: current doc coverage

- `README.md` "Network access" → "Security caveat" already covers `--allow-egress` CIDR breadth ("no minimum-prefix restriction … down to `0.0.0.0/0`"). It does not mention profile `network.allow` or state operator responsibility in general terms.
- `docs/ai-sandbox-profiles-spec.md` `#### network (object)` has no breadth caveat at all. The decision's conditional ("if it doesn't already carry an equivalent caveat") therefore resolves to: add one.

## DFR8: current spec coverage

The "Destination-keyed list" row of `docs/ai-sandbox-profiles-spec.md`'s "Merge rules by field type" table does not say what happens when the winning entry is later dropped as an `optional: true` missing-src. The code matches the ruling being ratified: `validateMounts()` runs on the post-merge winners only, and the losing duplicate is discarded during `compose()`.
