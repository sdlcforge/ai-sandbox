# Verify Metacopy Behavior On A Persisted Playground Upper

## Purpose and scope

The `playground-overlay` upper is a Docker named volume that survives stop/start. Before changing
how `06-overlay-playground` mounts it, measure what happens when the same upper is remounted with a
different `metacopy` setting, so the mount-ladder task encodes facts rather than assumptions. Produces
a research note only; no production code changes.

## Requirements

Run inside a throwaway container built from the real image (see how the evidence was gathered in
[the design note](../notes/static-playground-ownership-design.md); shape: `--cap-add SYS_ADMIN
--security-opt apparmor=unconfined`, a `:ro` bind of a small synthetic lower tree, a named volume
as upper/work). Use a synthetic lower (a few hundred files including `0600` files, a subdirectory,
symlinks), never the real `~/playground`. Answer, with the commands and outputs quoted:

1. Upper created by a plain mount (today's behaviour), containing some copied-up files, then
   remounted with `metacopy=on`: does it mount, stay readable, keep read-through for untouched
   files, and does a subsequent `chown -Rh` stay metadata-only (zero allocated blocks for new stubs)?
2. Upper created with `metacopy=on` and chowned (stubs present), then remounted WITHOUT
   `metacopy=on` (the fallback arm, or a downgrade): do stub inodes read back correctly, fail with
   EIO, or emit kernel warnings? State exactly which.
3. A stub whose lower origin is deleted while mounted, then stat / read / `chown -h` / `find`: the
   exact errno and stderr strings (`Stale file handle`, `Input/output error`), and whether `find`
   and `chown -Rh` continue past them. This fixes the strings the reown engine will classify.
4. Cost of the `metacopy=on` mount itself (should be constant; confirm) and, on the synthetic tree
   scaled up (for example 50k files), the per-entry cost of `chown -h` versus `chown -h` restricted
   by `find ! -perm /077`, to give `--owner-only` a measured basis.
5. Whether `redirect_dir=on` (implicitly enabled) changes directory rename behaviour on the
   persisted upper compared with a plain mount.

Write findings to `plan/notes/playground-persisted-upper-metacopy.md` in the plan worktree, ending
with a "Recommendation for the mount ladder" section that says whether the fallback arm may mount
plain over a stub-bearing upper, and if not, what to do instead. Remove every throwaway container,
volume and image afterwards.

## Validation

- The note answers all five questions with quoted command output, not inference.
- The recommendation section is unambiguous enough for task 002 to implement without new research.
- `docker ps -a` and `docker volume ls` show no leftovers from the experiment.
- No file outside `plan/notes/` is modified.

## Metadata

architectural_impact: false

## References

- [Design note](../notes/static-playground-ownership-design.md)
- `docker/rootfs/etc/cont-init.d/06-overlay-playground`, `docker/rootfs/etc/cont-init.d/02-overlay-config`

## Status

- Outcome: succeeded (2026-09-29).
- Findings note: [playground-persisted-upper-metacopy.md](../notes/playground-persisted-upper-metacopy.md) answers all five questions with quoted output and ends with the mount-ladder recommendation.
- Headline: a stub-bearing upper remounted plain mounts but every stub path returns EPERM (kernel: "refusing to follow metacopy origin"), so the fallback arm must not mount plain over it; plain-created uppers remount `metacopy=on` cleanly.
- Validation: all four checks passed; throwaway volumes/containers removed (docker ps -a and docker volume ls unchanged); only files under plan/ changed.
