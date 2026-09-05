# Overlay Ownership Fix Verification

## Purpose and scope

Empirical answers to the four research questions phase 9 (`config-overlay-ownership`) raised against
[the config-overlay uid root-cause note](./config-overlay-uid-root-cause.md). Every command below
was run on 2026-09-04/05 against a **real `ai-sandbox` instance** (`flow-research-tmp3`, created
with `ai-sandbox instances create flow-research-tmp3 --profile base`, image
`ai-sandbox:profile-ca449ece-homeddb6abe4`) on macOS 25.6.0 / Docker Desktop, guest kernel
`6.12.76-linuxkit`, `$HOME=/Users/zane`, host uid/gid `502:20` — not against an ad-hoc
`ubuntu:24.04` probe. Nothing under `/Users/zane/playground/ai-sandbox` was modified; the CLI used
is the globally installed package (`/opt/homebrew/bin/ai-sandbox` →
`/opt/homebrew/lib/node_modules/ai-sandbox/`), whose `docker/` tree was diffed against the repo
checkout and is byte-identical for every file this investigation touches.

All artifacts were removed afterwards: the instance (container, sidecar, network, and its
`firewall-handshake` volume), two throwaway probe containers, the `aisbx-q4-upper` named volume, the
newly built `ai-sandbox:profile-ca449ece-homeddb6abe4` image, and every host probe file under
`~/.claude`, `~/.config`, `~/playground`, and `~/.cache`. `docker ps -a`, `docker volume ls`, and
`docker network ls` are clean.

**The headline is a mechanism correction that neither prior note got right, and it changes what
phase 9 must assert.** Both prior notes' *stated causes* are wrong; the symptom record in
`flow-profile-container-verification.md` §4 is correct, and the root-cause note's *remedy* is
correct and reconfirmed here.

## 1. Does an ordinary read-write virtiofs bind present the host uid, or `uid=0`?

**The host uid.** Ten fresh `0600` host files under `~/.claude` (an ordinary read-write bind in
mirror mode), first accessed inside the real container by the mirrored host user:

```text
$ docker exec -u 502:20 ai-sandbox-flow-research-tmp3 bash -c '...stat/cat each of 10 files...'
### A. rw bind ~/.claude   — uid=502: 10/10   uid!=502: 0/10   readable: 10/10
### B. ~/.config overlay   — uid=502:  0/10   uid!=502: 10/10  readable:  0/10
### D. :ro lower bind /mnt/ai-sandbox/host-config (10 further fresh files, never touched
                              through the overlay)
                           — uid=502: 10/10   uid!=502: 0/10   readable: 10/10
```

The real container's mount shape, for the record — `~/.claude` and `~/playground` are plain
read-write virtiofs binds, `~/.config` is the overlay over a `:ro` lower:

```text
virtiofs0 /Users/zane/.claude            virtiofs rw,nosuid,nodev,relatime,...
virtiofs0 /Users/zane/playground         virtiofs rw,nosuid,nodev,relatime,...
virtiofs0 /mnt/ai-sandbox/host-config    virtiofs ro,nosuid,nodev,relatime,...
overlay   /Users/zane/.config            overlay  rw,lowerdir=/mnt/ai-sandbox/host-config,
                                                  upperdir=/run/ai-sandbox/config-overlay/upper,...
```

Real host files behave the same as the synthetic probes — after a clean recreate, with the uid-502
session as first accessor:

```text
/Users/zane/.claude/settings.json                    uid=502 gid=20 mode=600
/Users/zane/.claude/plugins/known_marketplaces.json  uid=502 gid=20 mode=644
/Users/zane/playground/_aisbx_uidprobe_600.txt       uid=502 gid=20 mode=600
/Users/zane/.config/_aisbx_uidprobe_600.txt          uid=0   gid=0  mode=600   <-- overlay
```

### The actual mechanism, which both prior notes state incorrectly

Docker Desktop's virtiofs does **not** transmit the host's numeric owner and does **not** squash to
`Config.User`. It presents a host-owned file as owned by the **uid/gid of the process making the
request**. The guest's virtiofs attribute cache then makes the first requester's answer sticky for
the other users of that inode for a while, which is what produced the two prior notes' contradictory
readings. Four experiments pin this down, all in the same real container:

```text
File A: root stats first, then uid 502   -> root: uid=0 gid=0     | 502 (+0s): uid=0 gid=0
File H: root stats first, sleep 3, uid502-> root: uid=0 gid=0     | 502 (+3s): uid=0 gid=0
File B: uid 502 stats first, then root   -> 502 : uid=502 gid=20  | root:      uid=502 gid=20
File I: uid 502 first, sleep 3, then root-> 502 : uid=502 gid=20  | root(+3s): uid=502 gid=20
```

Overlayfs is deterministic where a raw bind is racy, because **overlayfs resolves the lower layer
with the credentials of the process that mounted the overlay** (`ovl_override_creds()`), and
`02-overlay-config` mounts as root. Two fresh `0600` host files under `~/.config`, differing only in
which path resolved them first, prove it:

```text
File E: first resolved through the :ro lower bind, as uid 502
          ro-lower as502: uid=502 gid=20 mode=600
          overlay  as502: uid=502 gid=20 mode=600   read: "cfg-E"          <-- works
File F: first resolved through the OVERLAY, as uid 502
          overlay  as502: uid=0   gid=0  mode=600   read: Permission denied
          ro-lower as502: uid=0   gid=0  mode=600                          <-- lower now poisoned
```

Consequences for phase 9's inputs:

- `flow-profile-container-verification.md` §4's **observation** (rw binds keep `uid=502`, the
  overlay does not) is correct and reproducible. Its stated cause — "virtiofs presents a `:ro`
  bind's contents as `root:root`" — is wrong: case D above shows a `:ro` bind presenting `uid=502`
  10/10 when a uid-502 process resolves it first.
- `config-overlay-uid-root-cause.md` is right that `:ro` is not the discriminator and right that
  repointing `lowerdir` at the read-write bind does not help (overlayfs would still resolve it as
  root). Its stated cause — "virtiofs presents every bind file as owned by the uid the container was
  created with (`Config.User`)" — is wrong: the real container's `Config.User` is `root`
  (`docker inspect --format '{{.Config.User}}'` → `root`, `CapAdd=[CAP_SYS_ADMIN]`,
  `SecurityOpt=[apparmor=unconfined]`, `Privileged=false`) and it still presents `uid=502` to a
  uid-502 reader. Its `uid=0` readings came from probes in which *every* process was root, plus
  attribute-cache carry-over from an earlier root `docker exec`.
- The plan's "unresolved discrepancy" is therefore resolved in favour of the `flow` note: **no fix
  is needed for `~/.claude` or the default read-write `~/playground` bind.** A `0600` host file
  reached through either presents the host uid to the host user's own process and is readable, so
  `flow-mcp`'s owning-UID gate passes there today. The residual caveat is narrow and worth one line
  of documentation rather than engineering: an inode a root process resolved moments earlier can
  read back as `uid=0` for the duration of the attribute-cache window.

**Verdict: HOST UID (502) — `flow-profile-container-verification.md` §4 was right and this plan's
earlier `uid=0` reading was an artifact of an all-root probe; the discriminator is the credentials
of the resolving process, which for the overlay's lower layer are always the root mounter's.**

## 2. Wall-clock cost of `chown -R` through a `metacopy=on` overlay over `~/.config`

Host size first:

```text
$ du -sh ~/.config                     -> 162M
$ find ~/.config -type f | wc -l       -> 6248        (7229 entries including directories)
$ find ~/.config -type f \( -perm 0600 -o -perm 0700 -o -perm 0400 \) | wc -l -> 64
```

Inside the real container, as root, over the same `:ro` lower `02-overlay-config` uses:

```text
$ mount -t overlay overlay -o lowerdir=/mnt/ai-sandbox/host-config,\
        upperdir=/run/probecfg/u,workdir=/run/probecfg/w,metacopy=on /run/probecfg/m
$ time chown -Rh 502:20 /run/probecfg/m
real  0m1.579s        user 0m0.023s        sys 0m0.450s
$ du -sk /run/probecfg/u     -> 0            # tmpfs upper: zero file data
$ find /run/probecfg/u | wc -l -> 7233 ; -type f -> 6252
$ time chown -Rh 502:20 /run/probecfg/m       # second pass, everything already copied up
real  0m0.015s
```

Repeated on a freshly recreated container (cold cache), with an explicit block-allocation check:

```text
real  0m1.849s ; chown exit=0
upper: 0 KiB, entries=7265, nonzero-block files=0
```

The control — the identical `chown -R` over the same lower **without** `metacopy=on` (the module
default is `metacopy=N`, `redirect_dir=N`) — shows what the option buys:

```text
$ mount -t overlay overlay -o lowerdir=/mnt/ai-sandbox/host-config,upperdir=...,workdir=... /run/probecfg2/m
$ time chown -Rh 502:20 /run/probecfg2/m
real  0m6.814s        user 0m0.035s        sys 0m2.921s
$ du -sh /run/probecfg2/u   -> 164M         # the whole of ~/.config copied into the RAM-backed upper
```

Correctness of the remedy, verified as uid 502 through the metacopy overlay:

```text
_aisbx_uidprobe_600.txt                        uid=502 gid=20 mode=600  read=[cfg600]
/…/gcloud/application_default_credentials.json uid=502 gid=20 mode=600  head-ok=yes
/…/gcloud/access_tokens.db                     uid=502 gid=20 mode=600  head-ok=yes
host edits f.txt in place  -> container reads "EDITED-ON-HOST"      # read-through survives
container writes f.txt     -> host still "EDITED-ON-HOST"           # isolation survives
host creates new.txt after the pass -> uid=0, Permission denied     # known residual limitation
```

Two findings here that phase 9 should carry into implementation:

- **`metacopy=on` is load-bearing for read-through, not only for RAM.** The non-metacopy control
  copies file *data* up, so the container thereafter serves a frozen snapshot: after a host in-place
  edit, a full-copy-up overlay still returned `ORIGINAL-b` while the metacopy overlay returned
  `EDITED-IN-PLACE-A`. A plain `chown -R` would silently convert `~/.config` from a read-through
  overlay into a boot-time snapshot, breaking a property `README.md` documents.
- **`chown -R` exits non-zero when any path fails** (`chown -Rh … /nonexistent` → `exit=1`), so
  `02-overlay-config` must not let it abort the stage; the file also has symlinks, so `-h`
  (`chown -Rh`, no symlink dereference) is the correct form rather than bare `-R`.

One behaviour that looks like a regression but is **not** one: a host-side atomic rewrite
(write-temp-then-`rename`) makes the file vanish inside the container (`No such file or directory`)
rather than reading through. This reproduces with **no `chown` and no `metacopy` at all**, on
today's shipping overlay configuration, so it is a pre-existing consequence of overlayfs's
"lower must not change underneath the mount" contract and not something this fix introduces.

**Verdict: ~1.6–1.9 s cold over a 162 MB / 6,248-file `~/.config`, with a zero-byte upper — cheap
enough to run unconditionally in `cont-init`, and 4x faster than the non-`metacopy` alternative
which would also copy 164 MB into the tmpfs upper and freeze read-through.**

## 3. Is `metacopy=on` accepted and metadata-only on the real image and privilege set?

The real container's privilege set, from `docker inspect` (compose sources:
`docker/docker-compose.overlay-privileges.yaml` and `docker/docker-compose.isolate-config.yaml`):

```text
User=root  CapAdd=[CAP_SYS_ADMIN]  CapDrop=[]  SecurityOpt=[apparmor=unconfined]  Privileged=false
CapEff: 00000000a82425fb
  = cap_chown,cap_dac_override,cap_fowner,cap_fsetid,cap_kill,cap_setgid,cap_setuid,cap_setpcap,
    cap_net_bind_service,cap_net_raw,cap_sys_chroot,cap_sys_admin,cap_mknod,cap_audit_write,cap_setfcap
```

`CAP_NET_ADMIN` is absent as designed (it lives on the `firewall-init` sidecar) and is not needed
here. With exactly that set:

```text
$ cat /sys/module/overlay/parameters/metacopy      -> N
$ cat /sys/module/overlay/parameters/redirect_dir  -> N
$ mount -t overlay overlay -o lowerdir=/mnt/ai-sandbox/host-config,upperdir=…,workdir=…,metacopy=on /run/probecfg/m
metacopy=on ACCEPTED
$ grep ' /run/probecfg/m ' /proc/mounts
overlay /run/probecfg/m overlay rw,relatime,lowerdir=/mnt/ai-sandbox/host-config,
        upperdir=/run/probecfg/u,workdir=/run/probecfg/w,redirect_dir=on,uuid=on,metacopy=on 0 0
```

Note the kernel silently enables `redirect_dir=on` alongside `metacopy=on`; the per-mount option is
required because both module defaults are `N`.

Metadata-only is confirmed two ways. On the tmpfs upper, `du -sk` stays `0` and no upper file has an
allocated block (`find … -type f -printf '%b\n' | awk '$1>0' | wc -l` → `0`). On the disk-backed
upper of the much larger `~/playground` run in §4, upper files carry the lower's *apparent* size
while allocating zero blocks — i.e. they are metadata stubs, not copies:

```text
size=221449 blocks=0 blksize=512  /ovl/u/sdlcforge/flow-dashboard/frontend/dist/assets/index-_go70-Oi.js
du -sh /ovl/u                 -> 1.3G     (directory + inode metadata only)
du -sh --apparent-size /ovl/u -> 20G
files with allocated blocks   -> 0
```

The fallback path is clean, so a "try `metacopy=on`, retry without it" ladder is implementable: an
unsupported option makes `mount(8)` fail outright (`exit=32`, "wrong fs type, bad option, bad
superblock") and leaves nothing mounted, which is exactly the condition
`02-overlay-config`'s existing warn-and-continue branch already handles.

**Verdict: YES — `metacopy=on` is accepted on the real `ai-sandbox` image under its actual
`CAP_SYS_ADMIN` + `apparmor=unconfined` grant, is genuinely metadata-only (zero allocated blocks),
and fails cleanly enough for a retry-without-`metacopy` fallback.**

## 4. Cost of the same approach over `~/playground`, for the `--static-playground` decision

Host size first:

```text
$ du -sh ~/playground                                   -> 25G
$ find ~/playground -xdev \( -type f -o -type l \) | wc -l -> 2102687
$ find … \( -perm 0600 -o -perm 0700 -o -perm 0400 \) | wc -l -> 214290   (vs 64 under ~/.config)
```

Measured in a throwaway container built from the same real image, with the same
`--cap-add SYS_ADMIN --security-opt apparmor=unconfined`, `${HOST_HOME}/playground` bound `:ro` as
the lower and a **Docker named volume** (not tmpfs) as the upper — the exact shape
`docker/docker-compose.static-playground.yaml` uses for `playground-overlay`:

```text
$ mount -t overlay overlay -o lowerdir=/mnt/ai-sandbox/host-playground,\
        upperdir=/ovl/u,workdir=/ovl/w,metacopy=on /mnt/target      # accepted, redirect_dir=on

# scoped warm-up: one repository subtree
$ time chown -Rh 502:20 /mnt/target/sdlcforge
real  1m30.207s        (337,063 entries copied up)

# the full tree
$ time chown -Rh 502:20 /mnt/target
real 11m0.879s         user 0m8.149s        sys 4m6.326s
… plus 36 x "chown: cannot access '…': Stale file handle"

# upper cost, and proof it stayed metadata-only
du -sh /ovl/u -> 1.3G ; --apparent-size -> 20G
entries: 2514089   dirs: 319640   files: 2170443   files with allocated blocks: 0

# it does work
stat -c 'uid=%u gid=%g mode=%a' /mnt/target/_aisbx_uidprobe_600.txt -> uid=502 gid=20 mode=600
setpriv --reuid=502 --regid=20 cat …                                -> pg600
find /mnt/target -maxdepth 4 ! -uid 502 | wc -l                     -> 1
```

A second pass over the **persisted** upper — the `stop`/`start` case, since `playground-overlay` is
a named volume that survives container recreation — is materially worse than slow:

```text
$ time chown -Rh 502:20 /mnt/target      # everything already metadata-copied-up
real  3m34.491s
… plus 91,456 x "chown: cannot access '…': Input/output error"
   all confined to sdlcforge/flow/worktrees/task/… and sdlcforge/flow/.git/{logs,refs,worktrees}
```

Those 91,456 `EIO`s are the metacopy stubs whose lower origin disappeared while the container was
alive — here, git worktrees that concurrent Flow agents created and removed during the 11-minute
window. On a live multi-repo developer tree this is the normal case, not an unlucky one. The 36
`ESTALE`s on the cold pass are the same phenomenon caught mid-walk. A non-`metacopy` upper would
degrade to *stale content* instead of `EIO`, which is a different failure but not a better one.

**Verdict: ~11 minutes cold and ~3.5 minutes warm over a 25 GB / 2.1 M-file `~/playground`, 1.3 GB
of metadata in the overlay volume, and tens of thousands of `EIO`/`ESTALE` failures against a live
tree — three orders of magnitude more expensive than `~/.config` and not reliable enough to run at
container boot.**

## Recommendation on `--static-playground` scope

**Keep `--static-playground` out of phase 9.** This confirms
[the existing scope decision](./overlay-fix-scope-decision.md) with numbers rather than changing it:

- **Boot cost is disqualifying.** `06-overlay-playground` runs in `cont-init.d`, and
  `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` means the whole boot waits on it. An 11-minute unconditional
  stall on `ai-sandbox start --static-playground` is not a viable default, and 3.5 minutes on every
  subsequent restart is not either. The equivalent `~/.config` pass is 1.6–1.9 s — a ~350x
  difference, which is the whole argument.
- **It does not even work reliably.** Both passes reported failures against a live host tree (36
  `ESTALE` cold, 91,456 `EIO` warm), so some files keep `uid=0` regardless and a restarted container
  reusing the persisted `playground-overlay` volume serves hard I/O errors for churned subtrees.
  Shipping that as the default behaviour of an opt-in isolation flag would be worse than the defect
  it fixes.
- **Nothing on the integration's critical path depends on it.** `--static-playground` is opt-in and
  off by default; the default `~/playground` bind is read-write and already presents the host uid
  correctly (§1). `flow-mcp`'s relay credential, `flow-claude`'s multi-account store, and every other
  motivating case live under `~/.config`.
- **The blast radius is real but unmeasured in impact.** 214,290 owner-only files sit under
  `~/playground` against 64 under `~/.config`, so the *defect* is far bigger there — which argues
  for tracking it properly, not for rushing a boot-time recursive walk into phase 9.

Concretely, phase 9 should: apply `metacopy=on` + `chown -Rh "${HOST_UID}:${HOST_GID}"` in
`02-overlay-config` only, with a retry-without-`metacopy` fallback and a non-fatal treatment of a
non-zero `chown` exit; state in `docs/architecture.md` and `README.md` that
`--static-playground`'s overlay carries the same ownership defect unfixed; and file the followup the
scope-decision note calls for, citing the 11m/3.5m/1.3 GB/`EIO` numbers above. If `--static-playground`
is ever taken up, the shape to explore is a **scoped, on-demand** pass — a `sandbox-volumes` verb
taking a path, on the evidence that one repository subtree costs 1m30s rather than 11m — not an
unconditional boot-time walk.
