# Reserved Ancestor Scoping

## Purpose and scope

Records the scoping decision for followup e2zY, the ancestor-path bypass in the reserved mount destination check. Task `phase-02-mount-ancestor-guard/001` implements it. Line numbers are for the plan-branch base commit `2997f6a`.

## Current behavior

The check lives in `bin/profile-installer.js`. `bin/profile-installer.js` is hand-maintained source that git tracks; it is not a build output. The check has these parts:

- `RESERVED_MOUNT_PREFIXES` (lines 102-108): `/run/ai-sandbox`, `/mnt/ai-sandbox`, `/var/lib/ai-sandbox-rw`, `/var/lib/ai-sandbox-overlay`, `/var/lib/ai-sandbox-firewall`.
- `${HOME}/.claude` and `${HOME}/.config`, reserved as exact destinations only (`isReservedContainerPath()`, lines 423-427).
- `CONTAINER_DIR_SYMLINKS`: `/var/run` resolves to `/run`, and `/var/lock` resolves to `/run/lock`. `reservedMountDestination()` (lines 433-438) checks both the literal `dst` and its alias-resolved form.

The check rejects a `dst` that is at or under a reserved destination. It does not reject a `dst` that is a strict ancestor of one.

I tested this against the current installer with scratch profiles, each declaring one mount with the given `dst`. Every one of these exits 0 today:

`/`, `/run`, `/var/run`, `/var`, `/var/lib`, `/mnt`, `${HOME}`, `/Users` (the parent of `${HOME}` on macOS), `/run/myapp`, `/var/lib/myapp`, `/mnt/data`, `${HOME}/projects`, `/var/lock`.

A control profile with `dst: /run/ai-sandbox/x` is rejected with "targets reserved destination", as expected. e2zY's report says that mounting an ancestor puts the reserved child mountpoints inside a host-controlled directory. It also says Docker creates the real reserved child mountpoints, such as `ssh-auth.sock` and `exec-pids`, inside that directory. Both follow from how Docker applies nested binds, parent before child.

## Decision

**Reject `dst` when it is a strict ancestor of any reserved destination.** Compare both the literal `dst` and its `CONTAINER_DIR_SYMLINKS`-resolved form, the same way the existing at-or-under check does. Compute the rejected set from the existing reserved list rather than hard-coding it.

I made this decision from the project's own conventions. It did not need a user question, for three reasons:

- **The spec anticipates growth.** It says the reserved list uses "prefixes rather than an exact list, so a future internal mount is covered without a spec change" (`docs/ai-sandbox-profiles-spec.md`, "Reserved and skipped destinations"). A computed ancestor rule keeps that property; a hard-coded ancestor list would not.
- **The computed set covers the followup's list and a little more.** For the current reserved list it is `/`, `/run`, `/var/run` (via its alias), `/var`, `/var/lib`, `/mnt`, `${HOME}`, and every ancestor of `${HOME}` (for example `/Users`, or `/home` on Linux hosts). That contains every candidate e2zY named: `/`, `/run`, `/var/run`, `/var/lib`, `/mnt`, `${HOME}`. It adds only `/var` and the ancestors of `${HOME}`, and mounting any of those wholesale has exactly the same foothold effect.
- **It rejects exact destinations only, never whole subtrees.** A strict-ancestor test matches only the finitely many paths *above* a reserved destination. Everything beside or below them stays allowed unless it collides with a reserved destination itself. That includes `/run/myapp`, `/var/lib/myapp`, `/var/run/myapp` (already covered by a unit test), `/mnt/data`, `${HOME}/projects`, `${HOME}/.claude/plugins/x` (already covered by a unit test), and `/var/lock`. This meets the request's hard constraint.

## Out of scope

- **Other mount sources.** `volume-maps`, the dot-dir auto-mounts, and the `file://` marketplace auto-mounts are handled in `src/volume-override.sh`, and none of them goes through the installer's reserved check. `volume-maps` is user-owned and machine-local, so it is trusted by design, per the spec's precedence rationale. The other two are derived from the user's own plugin and marketplace choices. e2zY concerns profile-declared mounts only. Changing this would be a separate decision.
- **Followup vZba.** It covers symlink-blind dedup keys in `_vo_normalize_dst()`. That followup is related but separate, and it is not addressed here.
- **Owned paths outside the reserved list.** The base compose file also binds `${HOME}/playground`, which is skipped rather than rejected. Its only ancestors are `${HOME}` and above, all rejected by this rule anyway. This plan does not add new reserved destinations.
