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
