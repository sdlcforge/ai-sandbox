# Static-Playground Ownership Fix: Evidence And Design

## Purpose and scope

Records the evidence and the design decisions behind this plan, which resolves followup `XZgW`: the
copy-on-write overlay UID-loss defect fixed for `~/.config` (the `flow-claude-ai-sandbox` plan's
`config-overlay-ownership` phase) also affects `--static-playground`'s `~/playground` overlay. The
source evidence lives in that plan's `overlay-ownership-fix-verification.md` and
`overlay-fix-scope-decision.md` notes. Those notes were removed from that plan's tree on close-out
and are recoverable from git history (`git show 9082524:plan/notes/overlay-ownership-fix-verification.md`
and `git show 315e70e:plan/notes/overlay-fix-scope-decision.md` in the `ai-sandbox` repo). The
numbers below are copied from them so this plan stands alone.

## The defect, in one paragraph

Docker Desktop virtiofs presents a host-owned file as owned by the uid of the requesting process.
Overlayfs resolves its lower layer with the credentials of the process that mounted it (root), so
every file under an overlay presents `uid=0` to the mirrored host user. A `0600` host file is then
unreadable in-container and any owning-uid check (for example `flow-mcp`'s credential gate) fails.
The default read-write `~/playground` bind has no such problem; only the `--static-playground`
overlay does.

## Evidence that constrains the design

| Datum | `~/.config` | `~/playground` |
|---|---|---|
| Size / files | 162 MB / 6,248 | 25 GB / 2.1 M (2,514,089 overlay entries) |
| Owner-only files (`0600`/`0700`/`0400`) | 64 | 214,290 |
| Recursive `chown -Rh` through `metacopy=on` | 1.6-1.9 s | 11m00.9s cold, 3m34.5s warm |
| Failures during the walk | none | 36 ESTALE cold, 91,456 EIO warm |
| One subtree (`~/playground/sdlcforge`) | n/a | 1m30s for 337,063 entries |
| Upper after the walk | 0 bytes (tmpfs) | 1.3 GB metadata, 20 GB apparent, 0 allocated-block files |

Consequences:

- A boot-time (`cont-init`) walk is ruled out: cost (about 350x) and unreliability. The user decision
  is a scoped, on-demand verb. No boot-time walk may be added.
- `metacopy=on` is load-bearing. Without it, `chown` copies file data up (about 164 MB for
  `~/.config`; up to about 20 GB into the `playground-overlay` named volume here) and freezes
  read-through. `06-overlay-playground` currently mounts the overlay WITHOUT `metacopy=on`, so today
  `sandbox-volumes reown` (which gates on `_overlay_is_metacopy`) correctly refuses it. Mounting
  with `metacopy=on` is itself free (no walk); only the chown is expensive.
- The EIO/ESTALE errors are metacopy stubs whose lower origin vanished (git worktrees created and
  removed by concurrent agents). On a live multi-repo tree this is the normal case. Any walk must
  treat them as skip-and-count, never as a failure of the run.
- The upper is a persisted named volume (survives stop/start), so a stub-bearing upper is remounted
  on later boots. This is the reason the mount ladder needs a measured answer for a
  `metacopy=on` upper being remounted plain (see phase 1 task 001).

## What already exists

`sandbox-volumes reown [<path>]` (`docker/rootfs/usr/local/bin/sandbox-volumes`, `cmd_reown`,
`_overlay_is_metacopy`) already accepts a path scoped through `resolve_path`, escalates with `sudo`
after computing the owner host-side, and is gated on `metacopy=on`. The no-path form walks every
registry volume. So the design is mostly making that verb safe and useful for the playground
overlay, not inventing a new one.

## Design decisions

These follow from the evidence and the user's constraints. Items marked (assumed) were not
explicitly decided by the user and are surfaced for confirmation in the plan report.

1. **Extend `sandbox-volumes reown`; no new verb (assumed).** The user asked for a
   "`sandbox-volumes`-style verb"; the existing verb already has the right shape, and a second verb
   would duplicate the gate, the owner computation and the registry resolution.
2. **Trigger is explicit only (assumed).** No lazy on-first-write trigger: the defect concerns
   host-side files the container never wrote, overlayfs gives no hook for lower-layer reads, and a
   watcher would reintroduce a hidden walk. The README documents the recommended pattern (run
   `reown` on the repo subtree you are about to work in).
3. **Path-scoped; the playground requires a path (assumed).** With a `<path>` under the playground,
   `reown` chowns that subtree. The no-path form keeps reowning `config` but SKIPS `playground`
   with a message naming the scoped command, because an unscoped playground walk is exactly the
   11-minute case. A `<path>` equal to the playground root is allowed but prints a cost warning
   (it is the caller's explicit choice).
4. **Scope narrowing flag `--owner-only` (assumed).** An opt-in flag restricts the chown to entries
   whose mode grants nothing to group/other (`find ... ! -perm /077`). These are the only entries
   that are unreadable, not merely wrongly owned, and are about a tenth of the tree (214,290 of
   about 2.1 M). The default (no flag) chowns everything under the path, so the owning-uid check
   also passes for `0644` files. The flag's actual speedup must be measured, not assumed.
5. **Tolerance.** Walk with `find` (per-entry `chown -h`), capture stderr, classify
   `Stale file handle` / `Input/output error` as a vanished-origin skip, count them, print one
   summary line, and exit 0. Other errors are counted and warned, also exit 0, matching the
   existing "partial failure is normal against a live host tree" contract. Never print one line
   per failure (91,456 lines is a flood). Precondition: `reown` first checks that sudo can run
   non-interactively (`sudo -n true`) and dies with exit 1 if not, before any walk or mount-parent
   pass; otherwise every chown would fail and the run would look like a success. Per-entry
   failures, vanished-origin and other, keep exit 0 with the summary and warning.
   Accepted residual (TOCTOU): `find -exec chown -h {} +` resolves intermediate path components
   again when chown runs, so a concurrent directory-to-symlink swap under the target could redirect
   a chown. Accepted because the owner is fixed to the host user, who already has passwordless
   sudo, and `-xdev`, `-h` and the `readlink -f` containment of `<path>` bound it. `-execdir` would
   close the window but was rejected for its per-directory batching cost.
6. **Mount ladder for the playground overlay.** `06-overlay-playground` mounts with `metacopy=on`,
   verifies via `findmnt` that the option took effect, and otherwise retries plain, mirroring
   `02-overlay-config` minus the chown. No walk at boot. Registry row unchanged.

## Open risks the plan must retire

- Remounting a persisted upper that holds metacopy stubs WITHOUT `metacopy=on` (fallback arm, or a
  downgrade to an older image) may produce EIO on those inodes. Phase 1 task 001 measures this and
  the implementation task encodes whatever it finds (for example: never fall back plain when the
  upper already contains stubs; fail to a read-only view instead).
- An upper created plain and remounted `metacopy=on` (every existing `--static-playground`
  instance after upgrade) must keep working. Also measured in task 001.
- `redirect_dir=on` is enabled implicitly with `metacopy=on`; confirm it does not change rename
  behaviour on the persisted upper in a way the existing static-playground spec notices.
- Atomic rename-replace and stale-cached-size caveats documented for `~/.config` apply equally.
