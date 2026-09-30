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

Outcome: **blocked (spec delivered; passes only with a production fix that is out of scope here)**, 2026-09-29.

- Added `test/integration/playground_overlay_ownership_spec.sh` (29 examples, 0 production files touched, `make lint` clean).
  Covers all seven requirements plus a teardown group (overlay volume removed, host probes gone).
- The spec exposed a real production defect (finding `uJvv`): `_overlay_is_metacopy()` in `docker/rootfs/usr/local/bin/sandbox-volumes`
  reads only the first `findmnt --target` row, which for the stacked `:ro` virtiofs bind + overlay at `~/playground` is the virtiofs row, so
  `reown <path>` always refuses the playground on a real instance. Against unmodified production: 27 examples, 14 failures (log
  `01-spec-run1.log`). With the one-line `| tail -n1` fix applied temporarily (reverted before commit): 29 examples, 0 failures, repeated 3 times.
- Non-vacuity: with `06-overlay-playground` temporarily mounting without `metacopy=on` (and the temp sandbox-volumes fix): 27 examples, 16 failures
  (`02-spec-nonvacuous-reverted.log`); restored afterwards.
- Design notes for the spec: post-boot fixture directories are created together with their files just before the first reown that lists them,
  because overlayfs caches a merged directory's listing and never sees later host additions (finding `Gd3I`); the read-through example polls
  (bounded) and uses a same-length edit because a file the container already read can show stale content for a few seconds (virtiofs keep_cache).
  The warm-cache tolerance example asserts only the summary shape; the cold-remount example (after stop/start) asserts `skipped >= 1`.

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
ESTALE was not observed in this environment (cache-state dependent); the reducer's regex covers it. `find -exec chown -h {} +` continued past all
1,000 failing entries on the real userland (later entries were still chowned).

Validation summary: shellspec (temp fix) passed; non-vacuity run failed as required; `make lint` clean; teardown: instance and `playground-overlay`
volume removed, host probes removed. Assumptions: none beyond the task doc.
