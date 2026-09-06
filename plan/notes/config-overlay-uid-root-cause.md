# Config Overlay Uid Root Cause

## Purpose and scope

Root-cause investigation for gap 6 of this plan — files under the default copy-on-write `~/.config`
overlay appearing as `uid=0 gid=0` inside the container instead of the invoking host user's
uid/gid. The `flow` project's
[`flow-profile-container-verification.md`](/Users/zane/playground/sdlcforge/flow/worktrees/plan/flow-claude-ai-sandbox/plan/notes/flow-profile-container-verification.md)
established the *symptom* correctly and exhaustively; it also stated a *cause* (`:ro` bind
mounts) that this investigation disproves. Every claim below is backed by a command run on this
host (macOS 25.6.0, Docker Engine 29.6.1, Docker Desktop, linuxkit kernel `6.12.76-linuxkit`) on
2026-09-04, against throwaway `ubuntu:24.04` containers and a scratch host directory under
`/Users/zane/.cache/` that was deleted afterwards. No `ai-sandbox` instance was created, no
`ai-sandbox` state was touched, and nothing under `~/.config` or `~/.claude` was written.

## The stated cause is wrong: `:ro` is not the discriminator

The prior note attributes the behavior to the overlay's lowerdir being a **read-only** bind
(`${HOST_HOME}/.config:/mnt/ai-sandbox/host-config:ro`), reasoning that "Docker Desktop's virtiofs
presents a `:ro` bind's contents as `root:root`". Binding one host directory twice into the same
container, once `:ro` and once read-write, and reading both from a **root** process shows the two
are identical:

```text
host: -rw------- 1 502 20  /Users/zane/.cache/aisbx-uidprobe/sub/p600.txt

=== A) :ro bind ===   /probe-ro/sub/p600.txt mode=600 uid=0 gid=0
=== B) rw bind ===    /probe-rw/sub/p600.txt mode=600 uid=0 gid=0
=== C) overlay over :ro lower ===  /mnt/c1/sub/p600.txt mode=600 uid=0 gid=0
=== D) overlay over rw lower ===   /mnt/c2/sub/p600.txt mode=600 uid=0 gid=0
```

Both mounts are the same virtiofs share (`virtiofs0`, the `/Users` share) and differ only in the
`ro` flag:

```text
436 426 0:44 /zane/.cache/aisbx-uidprobe /probe-ro ro,nosuid,nodev,relatime - virtiofs virtiofs0 ...
437 426 0:44 /zane/.cache/aisbx-uidprobe /probe-rw rw,nosuid,nodev,relatime - virtiofs virtiofs0 ...
```

**Consequence for the plan:** the obvious-looking one-line fix — repoint `02-overlay-config`'s
`lowerdir` at the already-present read-write bind (`/var/lib/ai-sandbox-rw/config`) instead of
the `:ro` one — does **not** work. Case D above is exactly that configuration and still yields
`uid=0`.

## The actual mechanism: virtiofs squashes to the container's configured user

Docker Desktop's virtiofs presents every bind-mounted file as owned by the uid/gid the
**container was created with** (`Config.User` / `--user`), not by the host's real owner and not
by the uid of the process doing the `stat`. Two runs of the same image over the same host
directory:

```text
### docker run --user 502:20 ###
/probe-ro uid=502 gid=20 mode=600
/probe-rw uid=502 gid=20 mode=600
read: secret600

### docker run (default: image USER) ###
root-view uid=0 gid=0
```

The reading process's own uid is irrelevant. In a root-created container, dropping to uid 502
(`setpriv --reuid=502 --regid=20`) still sees `uid=0`, and so does a `docker exec -u 502:20`
session — the exact shape `ai-sandbox user-exec` uses:

```text
--- docker exec (default root) ---
/probe-ro uid=0 gid=0   /probe-rw uid=0 gid=0   /mnt/c uid=0 gid=0
--- docker exec -u 502:20 (mirrors ai-sandbox user-exec) ---
proc uid=502
/probe-ro uid=0 gid=0   /probe-rw uid=0 gid=0   /mnt/c uid=0 gid=0
```

`ai-sandbox`'s image is created as root — `docker image inspect --format '{{.Config.User}}'
ai-sandbox:profile-e07636c9-homeddb6abe4` prints `root`, which it must be so s6-overlay's `/init`
can run — so every virtiofs bind in an `ai-sandbox` container is presented as `uid=0 gid=0`.

## Why only the overlay breaks, when the raw bind does not

The presented ownership is wrong for *both* the raw bind and the overlay, but only the overlay is
*unusable*. From the same container, as uid 502, against the same `0600` host file:

```text
/probe-ro read: secret600
/probe-rw read: secret600
/mnt/c   read: cat: /mnt/c/sub/p600.txt: Permission denied
```

virtiofs does not enforce the ownership it reports — the FUSE server performs the open on the
host, where the real owner does match, so the read succeeds despite the `uid=0`/`0600` pair the
guest kernel was shown. overlayfs sits in the guest VFS *above* that, so it enforces the
attributes it was given before ever delegating to the lower filesystem, and the read is refused.

**This is the real statement of gap 6**, and it is broader than the prior note's framing:

- Anything that *reads* a `0600`/`0700` host file through the overlay gets `EACCES`.
- Anything that *gates on the owning uid* — `flow-mcp`'s relay-credential contract is the
  motivating example — sees `uid=0` and refuses, through the overlay **and** through a raw bind.
  A caller that only needs the bytes is fine through a raw bind; a caller that checks ownership
  is not.

## A verified fix: post-mount `chown -R` with `metacopy=on`

`chown`ing through the overlay triggers a copy-up into the tmpfs upper, and the copied-up inode
carries the ownership the container asked for. With `metacopy=on` that copy-up is
**metadata-only**, so the upper stays empty of file data. The linuxkit kernel accepts the option:

```text
+ mount -t overlay overlay -o lowerdir=/probe-ro,upperdir=/ovl/u,workdir=/ovl/w,metacopy=on /mnt/c
metacopy=on ACCEPTED
+ chown -R 502:20 /mnt/c
/mnt/c/sub/p600.txt uid=502 gid=20 mode=600
/mnt/c/sub/big.bin  uid=502 gid=20 mode=644     # 8 MiB file
+ du -sk /ovl/u
0       /ovl/u                                   # metadata-only: zero bytes copied
+ setpriv --reuid=502 --regid=20 --clear-groups cat /mnt/c/sub/p600.txt
secret600
```

Note the module default is `metacopy=N` (`/sys/module/overlay/parameters/metacopy`), so the
per-mount `-o metacopy=on` option is load-bearing — without it the same `chown -R` would copy up
every byte of every file into a RAM-backed tmpfs.

The two properties this must not break both survive. Read-through of subsequent **host** content
edits still works for a file that was metadata-copied-up, and container writes still stay
container-local:

```text
--- initial container view ---   /mnt/c/f.txt uid=502 ; "ORIGINAL"
(host rewrites f.txt and g.txt, and creates new.txt)
--- after host edits ---         "EDITED-ON-HOST" ; "g-edited-on-host" ; "NEWFILE"
--- container write ---          echo CONTAINER-WRITE > /mnt/c/f.txt  -> "CONTAINER-WRITE"
host f.txt now: EDITED-ON-HOST   # host untouched by the container write
```

### Residual limitation of this approach

A file created on the host **after** container start is not covered by the one-shot pass:

```text
new.txt uid=0
```

`new.txt` appeared on the host after `chown -R` had already run, so it is read through from the
lower with the squashed ownership. This is a real, documentable limitation, not a blocker: it
affects only files created host-side mid-session, and an on-demand re-run (a `sandbox-volumes`
verb, or simply recreating the container) covers it. It should be stated in the docs rather than
silently accepted.

### Other candidates considered

- **Repoint `lowerdir` at the read-write bind.** Disproved above (case D).
- **Run the service as `user: "${HOST_UID}:${HOST_GID}"`.** Would fix the squash at the source,
  but the container must start as root for s6-overlay's `/init`, the firewall handshake, and the
  `cont-init.d` chain. Not viable.
- **An idmapped bind mount (`mount_setattr` + `MOUNT_ATTR_IDMAP`) as the lowerdir.** The most
  principled fix, and the kernel is new enough (6.12) — but whether Docker Desktop's virtiofs
  server advertises idmapped-mount support is unverified, and it needs a small C/Go helper in the
  image since no shipped userspace tool exposes `mount_setattr`. Worth a bounded spike only if
  `metacopy` turns out to have a problem.
- **Replace the overlay with a copy-on-start snapshot** (rsync host `~/.config` into a
  container-local volume, `chown` it). Simple and robust, but loses read-through freshness for
  untouched files — a property `README.md` documents today.

## Unresolved discrepancy worth confirming

The prior note reports that a `0600` file placed on the host under `~/.claude` (a plain
read-write bind in mirror mode) reads back inside the container as `uid=502`, and that files
written from inside the container under `~/playground` land on the host as `502:20`. The second
half is consistent with everything above (a container-side write carries the writer's uid through
to the host). The first half is **not** reproducible in this investigation's probes: an
equivalent host-created `0600` file under `/Users/zane/.cache/...`, read through an ordinary
read-write bind in a root-created container, reports `uid=0`.

That difference does not change the fix for the overlay, but it does change one acceptance
criterion: if a raw bind really does present `uid=0`, then **`flow-mcp`'s owning-UID gate on
`~/.config/flow/relay-credentials.json` will still fail after the overlay is fixed unless the
`chown` pass also lands**, and the same gate would fail for any `0600` file reached through
`~/.claude` as well. The phase's acceptance criterion is therefore stated behaviorally — a host
`0600` file owned by the host user must `stat` as the host uid/gid inside the container **and**
be readable by the mirrored host user — rather than in terms of any particular mechanism.

## Applies to `~/playground` too

`docker/rootfs/etc/cont-init.d/06-overlay-playground` builds the identical overlay shape over
`${HOST_HOME}/playground` when `--static-playground` is active, so it carries the identical
defect. The `metacopy=on` + `chown -R` remedy applies unchanged in principle, but a recursive
metadata walk over a 19 GB+ multi-repo tree is a materially different cost from the same walk
over `~/.config`, and `README.md` already warns that unscoped recursive operations on that tree
take minutes. Whether to apply the same fix there, apply it lazily, or document the gap is a
scope decision for the phase.
