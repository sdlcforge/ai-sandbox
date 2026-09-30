# Playground Ownership Integration Coverage

## Purpose and scope

Add a dedicated-instance integration spec asserting the behavioural goal end to end for
`--static-playground`: a `0600` host file under `~/playground` becomes readable and owner-correct
after `sandbox-volumes reown <path>`, with the mechanism guards that keep it cheap and safe. Model
it on `test/integration/config_overlay_ownership_spec.sh` and `static_playground_spec.sh`
(per-run-unique instance name via `unique_instance_name`, host probe cleanup before and after,
bounded readiness poll).

## Requirements

New file `test/integration/playground_overlay_ownership_spec.sh` covering, all against a probe
subtree the spec fully owns under `$HOME/playground` (never an existing repo):

1. Mechanism guards: the overlay mounts `metacopy=on`; a fresh instance boots with no boot-time
   walk (boot does not chown the tree: a pre-created `0600` fixture still stats `uid=0` before
   any `reown`).
2. After `sandbox-volumes reown <probe dir>` (via `user-exec`): the `0600` file, a `0700` directory
   with a file, and a symlink stat as the host uid/gid, the `0600` file is readable by the mirrored
   user, and the symlink target is not dereferenced.
3. Zero-copy-up: the overlay upper has no files with allocated blocks after the reown; read-through
   still works (host in-place edit visible) and write isolation still holds (container write not
   visible on host).
4. `--owner-only` chowns the `0600` fixture but leaves a `0644` fixture at `uid=0`.
5. The no-path `reown` skips `playground` (message asserted) and does not walk it.
6. Tolerance: create a host file, reown so it becomes a stub, delete it on the host, then reown the
   subtree again: exit 0 and a skipped-count summary, no error flood.
7. Persisted upper: `stop` then `start` the instance; the overlay remounts `metacopy=on` and the
   previously reowned fixture is still readable.

## Validation

- `shellspec test/integration/playground_overlay_ownership_spec.sh` passes; run it against a
  temporarily reverted `06-overlay-playground` (revert, `make build`/rebuild image, observe failure,
  restore) to confirm it is non-vacuous.
- The instance and its `playground-overlay` volume are removed on teardown; host probe files are gone.
- `make lint` clean; no production code touched.

## Metadata

architectural_impact: false

## References

- [Design note](../notes/static-playground-ownership-design.md)
- `test/integration/config_overlay_ownership_spec.sh`, `test/integration/static_playground_spec.sh`

## Status

Outcome: **succeeded**, 2026-09-29 (scope expanded by the manager to include the production fix below).

- Added `test/integration/playground_overlay_ownership_spec.sh` (28 examples) covering all seven requirements plus a teardown group.
- Production fix (found by this spec, finding `uJvv`): `_overlay_is_metacopy()` in `docker/rootfs/usr/local/bin/sandbox-volumes` read only the first
  `findmnt --target` row; at `~/playground` the `:ro` virtiofs base bind is stacked under the overlay, so `reown <path>` always refused the playground
  on a real instance. It now inspects the topmost (last) row (`| tail -n1`); the single-row `~/.config` case is unchanged.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground`: the OPTIONS check happened to work with two rows (the overlay row is last and carries
  `metacopy=on`), but the post-umount FSTYPE check compared `virtiofs\noverlay` to `overlay`, so a failed unmount would have been missed and a plain
  mount retried over our own overlay. Both checks now use the topmost row.
- Unit coverage added: `test/unit/sandbox_volumes_reown_spec.sh` (two-row stub qualifies; two-row stub with a non-metacopy overlay on top refuses) and
  `test/unit/overlay_playground_metacopy_spec.sh` (two-row OPTIONS confirmed; two-row without metacopy on top rejected; two-row FSTYPE with a failed unmount blocks the plain retry).
- Spec design notes: negative ownership assertions ("not chowned") check for an absent upper entry, not `stat` uid, because the uid an untouched lower file
  presents varies with the virtiofs attribute cache (observed 0 in some runs and the host uid in others); post-boot fixture directories are created with
  their files just before the first reown that lists them (overlayfs caches merged directory listings and never sees later host additions, finding `Gd3I`);
  the read-through example edits a never-read, same-length file and polls (a file the container already read served stale content for over 15 s once).
  The warm-cache tolerance example asserts only the summary shape; the cold-remount example (after stop/start) asserts `skipped >= 1`.

Validation (no temporary patch): `shellspec test/integration/playground_overlay_ownership_spec.sh` 28 examples, 0 failures, three consecutive runs on the
real image; non-vacuity (06 mounting without `metacopy=on`): 28 examples, 16 failures, then restored; `make lint` clean; `make test.unit` 1191 examples, 0 failures.
Teardown: instance and `playground-overlay` volume removed, host probes removed.

Measured on the real image (Docker Desktop, uutils find/chown, staged HOME, synthetic host trees; indicative only, not asserted in the spec):

| Run | Entries | Wall clock |
|---|---|---|
| scoped `reown ~/playground/treeB`, default, cold | 20,201 | 9.29 s |
| scoped `reown --owner-only ~/playground/treeA`, cold (identical tree, 10% mode 0600) | 20,201 | 4.78 s (about 1.9x faster) |
| default on treeA afterwards (remaining 90%) | 20,201 | 7.44 s |
| default rerun on an already-owned tree | 20,201 | 0.30 s |
| no-path `reown`, config volume (about 6,000 new post-boot entries, cold; playground skipped) | about 6,000 | 2.48 s (rerun 0.07 s) |
| warm reown after deleting 1,000 stubbed host files | 20,201 | 0.83 s, 0 skipped (cached origins, chown is metadata-only) |
| cold reown after `stop`/`start` with those 1,000 origins deleted (+50 new 0600 files in a fresh dir) | 20,251 | 2.32 s, `1000 skipped (vanished origin), 0 other error(s)`, exit 0, all 50 new files chowned |

Real wording observed cold: `chown: cannot access '<path>': Input/output error` (no `(os error N)` suffix from chown); classified as skipped.
ESTALE was not observed here (cache-state dependent); the reducer regex covers it. `find -exec chown -h {} +` continued past all 1,000 failing entries on the
real userland (later entries were still chowned). Timings are indicative only and are not asserted in the spec.
