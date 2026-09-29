# Persisted Playground Upper: Metacopy Remount Behaviour

## Purpose and scope

Measured answers to the five questions in phase 1 task 001 (verify persisted-upper metacopy),
so the `06-overlay-playground` mount-ladder task encodes facts rather than assumptions. Context
and the open risks being retired are in
[the design note](static-playground-ownership-design.md). Research only; no production code
changed.

## Method

- Kernel `6.12.76-linuxkit` (Docker Desktop 29.6.1). Container from a real `ai-sandbox:profile-*`
  image, entrypoint overridden to `bash` (the normal entrypoint halts without a firewall), with
  `--cap-add SYS_ADMIN --cap-add SYSLOG --security-opt apparmor=unconfined`.
- Lower: synthetic tree bind-mounted `:ro` from the host (virtiofs), never the real
  `~/playground`. Small tree: 300 files in `dir0/` (every 10th is `0600`), `sub/deep/nested.txt`
  (`0600`), `dirA/a.txt`, symlinks (`dir0/link1`, `dirA/link2`, dangling `dangling`), 311 entries.
  Big tree: same shape with 50,000 files (50,110 entries, 5,000 of them `0600`).
- Upper and work: a fresh Docker named volume per experiment at `/up` (`/up/upper`, `/up/work`),
  mounted with `mount -t overlay overlay -o lowerdir=/lower,upperdir=/up/upper,workdir=/up/work[,metacopy=on] /merged`.
  Remounts happen in a new container against the same volume, matching a stop/start.
- Note the image's coreutils is a uutils build: `stat`/`ls` errors read
  `...: Input/output error (os error 5)` while `chown` reads `cannot access '<p>': Input/output error`.
  Classify by the errno text substring, not by a full-line match.
- Raw logs are in the task worktree under `.flow/validation-logs/` (not committed).
- Throwaway volumes and containers were removed; a before/after diff of `docker ps -a` and
  `docker volume ls` is empty. No image was built.

## Q1. Plain-created upper, remounted with `metacopy=on`

Upper created by a plain mount with 11 files copied up (append), one new file, one dir rename:

```
mount rc=0                        (plain; no metacopy/redirect options reported)
13 files in upper; copied-up f1.txt: -rw-r--r-- uid 0 blocks=8
```

Remounted with `metacopy=on`:

```
mount rc=0
redirect_dir=on metacopy=on
read copied-up: content 1 more        read 0600 untouched lower file (dir0/f20.txt): content 20
read newfile: new                      ls /merged/dirA_renamed -> a.txt
chown -Rh 1000:1000 /merged: rc=0, real 0m0.139s
stat after: 1000:1000 dir0/f20.txt
new stub files: 291   zero-block new stubs: 291   nonzero-block: 0   (apparent size > 0: 291)
old copied-up file blocks (unchanged): 8
read-through after chown: content 20
kernel messages (dmesg | grep overlay): none
```

Answer: it mounts, stays readable, untouched files still read through, and the later `chown -Rh`
is metadata-only (every new stub has 0 allocated blocks with apparent size preserved; the
previously copied-up files keep their data). An existing plain-created `--static-playground`
instance therefore upgrades safely.

## Q2. `metacopy=on` upper (stubs present) remounted WITHOUT `metacopy=on`

Upper created with `metacopy=on`, `chown -Rh 1000:1000` (303 zero-block stubs; stub xattrs
`trusted.overlay.origin` and `trusted.overlay.metacopy`). Remounted plain:

```
mount rc=0
overlay /merged overlay rw,relatime,lowerdir=/lower,upperdir=/up/upper,workdir=/up/work 0 0
ls: 4 entries   find /merged: 311 names, 0 errors     (readdir works)
stat: cannot stat '/merged/dir0/f20.txt': Operation not permitted (os error 1)
cat:  cat: /merged/dir0/f20.txt: Operation not permitted
dd:   failed to open '/merged/dir0/f20.txt': Permission denied
append (echo >>): bash: /merged/dir0/f30.txt: Operation not permitted
chown -h: chown: cannot access '/merged/dir0/f40.txt': Operation not permitted
chown -Rh /merged: rc=1, 303 "cannot access ...: Operation not permitted" lines (one per stub)
cat over all files: 303 errors; md5 of all files differs from the lower (c311185c... vs 41a9b61b...)
kernel: overlayfs: refusing to follow metacopy origin for (dir0/f20.txt)   (two per access)
stubs in upper afterwards: 303 (unchanged)
```

Answer: stub inodes do NOT read back and do NOT return EIO. Every lookup of a stub fails with
`EPERM` (`Operation not permitted`) and the kernel logs `overlayfs: refusing to follow metacopy
origin for (<path>)`. The mount itself succeeds, directory listing works, and non-stub entries
(e.g. files the chown never touched) work. Nothing is corrupted: the stubs are untouched, and
remounting the same upper with `metacopy=on` restores full service (0 read errors, merged md5
equals the lower md5, `stat` shows `1000:1000`). Variants that do not help, all still `EPERM` on
stub paths with `mount rc=0`: an explicit `metacopy=off`, a `ro` plain mount of that upper, and
using the upper as a lowerdir under the real lower.

## Q3. Stub whose lower origin vanished

Mounted with `metacopy=on`, all files stubbed, then origins removed from the host side.

Warm (same mount, dentries already looked up, origins removed from the host):

```
stat  dir0/f1.txt   -> succeeds (cached; shows stub attrs)
cat   dir0/f1.txt   -> cat: /merged/dir0/f1.txt: No such file or directory
chown -h            -> rc=0 (stub metadata only; no lower access)
find /merged/dir0 -> 303 entries, 0 stderr; chown -Rh / find ! -perm /077 -exec chown: rc=0, 0 stderr
```

Later on the same mount, after the kernel/virtiofs cache expired:

```
stat: cannot stat '/merged/dir0/f1.txt': Stale file handle (os error 116)
cat:  cat: /merged/dir0/f1.txt: Stale file handle
```

Cold (unmount, origins removed, remount `metacopy=on`, no prior lookup):

```
stat: cannot stat '/merged/dir0/f4.txt': Input/output error (os error 5)
cat:  cat: /merged/dir0/f4.txt: Input/output error
chown: cannot access '/merged/dir0/f4.txt': Input/output error        (chown -h rc=1)
ls -l: ls: unknown io error: '/merged/dir0/f5.txt', 'Os { code: 5, ... "Input/output error" }'
whole subtree removed (sub/): stub sub/deep/nested.txt -> Input/output error; `ls /merged/sub` still lists it
find /merged                          -> 309 names, 0 stderr, rc=0 (readdir only)
find /merged -type f -exec stat {} +   -> 6 "cannot stat ...: Input/output error (os error 5)" lines
chown -Rh 1000:1000 /merged            -> rc=1, exactly 6 "cannot access '<p>': Input/output error" lines, continues past each
find /merged ! -perm /077 -exec chown -h {} +  -> rc=1, 12 lines ('<p>': Input/output error, from find and chown), continues
find -print0 | xargs -0 -n1 chown -h   -> 6 errors, rest processed
kernel: overlayfs: metacopy with no lower data found - abort lookup (dir0/f4.txt)
```

Answer: the exact errnos are `Stale file handle` (`ESTALE`, 116) and `Input/output error` (`EIO`, 5),
plus `No such file or directory` (`ENOENT`) on a data read against a warm entry. Which appears depends on cache
state, not on the operation. Recommended classification for the reown engine: treat
`Stale file handle`, `Input/output error` (and, when reading, `No such file or directory` on a
path `find` just produced) as vanished-origin skips. `chown -Rh` and `find -exec ... {} +`
continue past every failing entry (they exit 1, so the exit status must be ignored or mapped
to 0 by the engine); `find` alone never fails. A cold stub failure is per-entry; siblings are
unaffected. This matches the design note's evidence (ESTALE cold, EIO warm on the live
tree; the ordering here happened to differ because the virtiofs cache aged out).

## Q4. Mount cost and `--owner-only` basis

Mount cost (fresh upper, 300 vs 50,000-file lower):

```
small plain 0m0.021s   small metacopy=on 0m0.009s
big   plain 0m0.008s   big   metacopy=on 0m0.009s
```

Answer: constant (about 10 ms), independent of tree size and of the option.

Per-entry cost on the 50,110-entry tree, `chown -h` to `1000:1000`, cold fresh upper each time, `metacopy=on`:

| Method | Entries chowned | Run 1 | Run 2 | Rerun on owned tree |
|---|---|---|---|---|
| `chown -Rh` | 50,003 stubs | 16.6 s | not repeated | 0.36 s |
| `find -exec chown -h {} +` (all) | 50,110 | 17.4 s | 18.7 s | 0.38 s |
| `find ! -perm /077 -exec chown -h {} +` | 5,001 | 6.7 s | 6.8 s | 0.16 s |
| stat every entry, no chown (`find -exec stat {} +`) | 0 | 4.9 s | | |
| `find ! -perm /077` only (warm) | 0 | 0.07 s | | |

Upper afterwards: 50,110 entries, 2,016 KiB for the all-entries run, 0 allocated blocks per stub;
5,104 entries for the owner-only run. First `chown -Rh` cold was 16.6 s and 17.4-18.7 s for the
`find` form.

Interpretation: a cold walk costs about 0.1 ms per entry just to `lstat` the virtiofs lower
(4.9 s for 50k), and each `chown -h` adds roughly 0.25-0.35 ms. `! -perm /077` still has to
`lstat` every entry (so the floor is the ~4.9 s traversal) but skips 90% of the chowns:
17.4-18.7 s becomes 6.7-6.8 s, about 2.6x faster, not 10x. Extrapolated to the real
playground's 2.1 M entries (an estimate, not a measurement): all-entries about 12 min
(consistent with the recorded 11 min cold), owner-only about 5 min. `--owner-only` is worth
offering but should be described as "roughly 2-3x faster", not "a tenth of the cost". The
synthetic lower is warm on the host between runs, so absolute times are indicative only.

## Q5. `redirect_dir=on` and directory rename

```
plain mount, fresh upper:      rename tree -> tree_r: errno 18 Invalid cross-device link
                               mv tree2 tree2_mv: rc=0 via copy fallback (data copied into upper: 1 file)
                               redirects in upper: 0
metacopy=on (redirect_dir=on): rename tree -> tree_r: OK (atomic); upper holds only dirs, 0 files
                               trusted.overlay.redirect on tree_r = 'tree', on tree2_mv = 'tree2'
upper with redirects remounted plain:  reads and lists through the redirect fine (cat tree_r/a/b/x ok);
                               a further lower-dir rename -> errno 18 EXDEV
plain-created upper remounted metacopy=on: existing files fine; rename tree/a -> tree/a_r: OK
```

Answer: yes, it changes rename of a directory that lives (partly) in the lower layer. Plain
mount: `rename(2)` returns `EXDEV`, so `mv` silently falls back to a recursive copy-up of the
whole subtree (large upper growth on a big repo directory). With `metacopy=on`: the rename is
an atomic O(1) rename with a `trusted.overlay.redirect` xattr and no data copied. Programs
that only call `rename(2)` and treat `EXDEV` as an error start succeeding; nothing that worked
before breaks. A redirect-bearing upper stays readable when remounted plain (redirects are
followed), unlike stubs, but is no longer renamable in place. No file in the repo's
static-playground specs references rename behaviour (`grep -i rename` over
`docs/*static*` and `test/integration/*static*` is empty).

## Recommendation for the mount ladder

Facts the ladder must respect:

1. Plain upper remounted `metacopy=on`: safe. No migration needed.
2. A `metacopy=on` upper that holds stubs must never be mounted plain: it mounts successfully
   but every stub path returns `EPERM` (not EIO) and a `ro` or `metacopy=off` mount does not
   help. So the fallback arm "retry plain" is NOT allowed over a stub-bearing upper.
3. Remounting with `metacopy=on` again recovers everything; stubs are never damaged by a bad
   plain mount.

Concretely, `06-overlay-playground` should:

1. Record a marker: create `${OVERLAY_ROOT}/.metacopy-used` (a sibling of `upper/` and
   `work/`, on the persisted volume) immediately before attempting the `metacopy=on` mount, and
   never remove it. Stubs can only exist once an image has mounted `metacopy=on` (the
   `reown` verb is gated on it), so the marker is exact and O(1). As a belt-and-braces
   check for an upper written by something else, an unmounted-upper probe also works and exits at the first stub:
   `find "${UPPER}" -type f -size +0 -printf '%b\n' | grep -m1 -qx 0`
   (a zero-block file with non-zero size; this can false-positive on a sparse copied-up file, which errs
   on the safe side, but is O(upper) when there are none, so use it only when the marker is absent
   and the upper is non-empty).
2. Try `mount ... -o lowerdir=...,upperdir=...,workdir=...,metacopy=on`, then verify with
   `findmnt -no OPTIONS "${TARGET}" | tr ',' '\n' | grep -qx metacopy=on`.
3. If `metacopy=on` mounted and verified: done (no walk at boot).
4. If it failed or did not take effect:
   - Marker present, or stub probe positive: do NOT mount plain over this upper. Unmount if
     mounted, print a single warning naming the marker/probe and the fix (rerun on a kernel
     that supports `metacopy`, or discard the `playground-overlay` volume), and `exit 0`
     leaving the base compose `:ro` view of the host in place (the script's existing
     warn-and-continue contract). A read-only or `metacopy=off` mount is not an
     acceptable "read-only view": it returns `EPERM` for stub paths.
   - Marker absent and probe negative: mount plain (the upper cannot hold stubs), mirroring
     the existing behaviour, and do not create the marker.
5. Do not chown or walk at boot (unchanged from the design).

For the later reown work: the classification strings are
`Stale file handle`, `Input/output error` (plus `No such file or directory` on a warm read);
treat `chown`'s exit 1 as non-fatal; and describe `--owner-only` as roughly 2-3x faster (walk
floor about 0.1 ms/entry), not an order of magnitude.
