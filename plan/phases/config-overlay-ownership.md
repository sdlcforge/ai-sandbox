# Config Overlay Ownership

## Purpose and scope

Phase 9 of the federated `flow-claude-ai-sandbox` plan. It makes the default copy-on-write
`~/.config` overlay present the invoking host user's uid and gid, so that a host file at mode
`0600` is both **readable** inside the container by the mirrored host user and **passes an
owning-uid check** — neither of which is true today. The blast radius is wider than the motivating
case: every host `~/.config` file at `0600`/`0700` is currently unreadable inside the container,
including a personal-tier config and `flow-claude`'s own multi-account store, not just
`flow-mcp`'s relay credentials.

## Goals

- **A `0600` host file under `~/.config`, owned by the host user, reads back inside the container
  with the host's uid/gid and is readable by the mirrored host user.** This is stated behaviorally
  on purpose — see the mechanism note below for why a mechanism-shaped criterion would be the
  wrong thing to assert against.
- **Without weakening the isolation the overlay exists for.** Container writes under `~/.config`
  must still stay container-local and must still never reach the host, and read-through of host
  content for files the container has not written must still work — both are documented
  properties in `README.md` and `docs/architecture.md`.
- **Without a RAM cost proportional to the config tree.** The upper layer is a tmpfs; a fix that
  copies every file's data up would put `~/.config` in RAM.
- **Fail soft, like everything else in this cont-init stage.** `02-overlay-config` already
  warns-and-continues when the overlay mount fails, and `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` means any
  non-zero `cont-init.d` exit halts the whole container boot for every user. Whatever this phase
  adds must not become the thing that stops a container from starting.
- **Decide the `~/playground` question explicitly.** `06-overlay-playground` builds the identical
  overlay shape when `--static-playground` is active and carries the identical defect. The remedy
  applies in principle but its cost profile does not: a recursive metadata walk over a 19 GB+
  multi-repo tree is a very different proposition from the same walk over `~/.config`, and
  `README.md` already warns that unscoped recursive operations there take minutes. In scope,
  deferred, or documented-as-known-gap is a decision this phase must make rather than leave
  implicit.
- **Correct the record.** `docs/architecture.md`'s `~/.config` copy-on-write section and the
  `sandbox-volumes` section describe the overlay's mechanics in detail and will be wrong once this
  lands; the same is true of the incoming research note's stated cause.

## Inputs

- [Config overlay uid root cause](../notes/config-overlay-uid-root-cause.md) — the decisive input.
  It disproves the incoming evidence's stated cause (read-only bind mounts; the obvious
  "repoint `lowerdir` at the read-write bind" fix is verified **not** to work), establishes the
  real mechanism (Docker Desktop's virtiofs presents bind contents with the *container-created*
  uid — root, which `ai-sandbox` requires for s6-overlay — and overlayfs enforces that presented
  ownership where virtiofs itself does not), and verifies a candidate remedy end to end: mount the
  overlay with `metacopy=on` and `chown -R "${HOST_UID}:${HOST_GID}"` through it after mounting.
  That remedy was measured to copy **zero bytes** of file data (`du -sk` of the upper stays `0`
  across an 8 MiB file), to leave host read-through of subsequent content edits working, and to
  leave container-write isolation intact. It also records the one residual limitation — a file
  created on the host *after* container start is not covered by the one-shot pass — and the
  alternatives considered and why each was rejected.
- `docker/rootfs/etc/cont-init.d/02-overlay-config` — the `mount -t overlay` call, its
  warn-and-continue failure path, its `chown` of the upper and target, and its idempotent
  `sandbox-volumes` registry row.
- `docker/docker-compose.isolate-config.yaml` — the `:ro` lower bind, the read-write bind at
  `/var/lib/ai-sandbox-rw/config`, the tmpfs, and the `AI_SANDBOX_*` variables the cont-init reads.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground` and
  `docker/docker-compose.static-playground.yaml` — the parallel overlay, for the scope decision.
- `docker/rootfs/usr/local/bin/sandbox-volumes` — the overlay-inspection tool, which may be the
  right home for an on-demand re-run covering the residual limitation.
- The empirical symptom record: `flow-profile-container-verification.md` §4 in the `flow` plan
  worktree — accurate on symptoms and blast radius, superseded on cause.
- **Outstanding before task breakdown:** two narrow confirmations, raised with this plan's
  `needs input` return — whether an ordinary read-write bind (`~/.claude`, `~/playground`) really
  does present the host uid as the incoming note reports, since this investigation's probes say it
  presents `uid=0` and that changes whether the owning-uid acceptance criterion is met for paths
  *outside* the overlay too; and the wall-clock cost of the `chown -R` pass over a realistic
  `~/.config`, which decides whether it is unconditional or bounded.
- Independent of phases 5, 6, 7, and 8.

## Outputs

- A `~/.config` overlay whose contents carry the host uid/gid, with the mount options and the
  post-mount pass it needs, and a fallback path for a kernel that rejects the option.
- An explicit decision, recorded, on `~/playground` / `--static-playground`.
- Whatever coverage of the residual "created on the host after container start" case the phase
  decides on — an on-demand re-run, or documentation of the limitation, or both.
- Updated `docs/architecture.md` (the `~/.config` copy-on-write section, and the playground
  section if in scope) and `README.md`'s config-isolation section.
- Integration coverage asserting the behavioral goal directly: a `0600` host fixture file under
  `~/.config`, stat'ed and read from inside the container as the mirrored host user.
- **For the `flow` side:** whether `flow-mcp`'s relay-credential contract (regular file, owned by
  the invoking UID, mode exactly `0600`) can be satisfied from inside an `ai-sandbox` container
  without relaxing the contract, and whether `flow-claude`'s `~/.config/flow-claude/config.json`
  multi-account store becomes reachable. Both are currently listed as unsolved external
  dependencies on the `flow` side.
