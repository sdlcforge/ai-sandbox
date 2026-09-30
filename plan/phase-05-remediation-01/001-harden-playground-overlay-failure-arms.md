# Harden Playground Overlay Failure Arms And Marker Guard

## Purpose and scope

Fixes findings WyQl, fztX, 6o9d and nGNO from this plan's `plan/findings.yaml`. The work targets the plan branch `plan/static-playground-uid-fix` and lands through the ordinary per-task loop. Scope is `docker/rootfs/etc/cont-init.d/06-overlay-playground` and `test/unit/overlay_playground_metacopy_spec.sh`; nothing else changes.

## Requirements

1. (WyQl) Track whether this script's own overlay mount succeeded (e.g. `MOUNTED=1` only after `mount` exits 0). Call `umount` only when this script mounted, at most once per run, and never when the `metacopy=on` mount was rejected. The compose `:ro` base bind at TARGET must never be unmounted.
2. (WyQl) Do not hide a failed unmount. Before the plain retry or removing the marker, confirm TARGET is no longer this script's overlay (e.g. `findmnt -n -o FSTYPE --target` is not `overlay`). If it still is, warn and exit 0 without the plain retry and without removing the marker.
3. (fztX) Fail closed on the marker. If `[ -e "${MARKER}" ]` is false after the write, warn and skip the `metacopy=on` attempt: go to the plain arm only if the upper cannot hold stubs (marker never existed), otherwise leave the `:ro` view. `metacopy=on` must never be attempted with no marker on disk.
4. (6o9d) Strengthen the "never chowns" example. Assert that no logged chown call carries a recursive flag (regex like `(^| )-[a-zA-Z]*R`), or that the log holds exactly the two expected non-recursive calls. Stub `find` and assert it is never called.
5. Add unit examples: `umount` is not called when the metacopy mount is rejected (marker present and absent); `umount` is called exactly once in the findmnt-mismatch arm with the marker present; a failed `umount` blocks the plain retry and keeps the marker; the marker-write-failure path does not attempt `metacopy=on`.
6. Keep existing behaviour: the firewall gate stays the first command, warn-and-continue exit 0, RW-parent hardening, registry row emission, no `chown -R`/`find` walk. Update the script comments to match the new arms.
7. (nGNO) Once the fix passes unit tests, run the live checks from phase 1 task 002 on a dedicated `--static-playground` instance (not the real `~/playground` workflow instance): `findmnt -n -o OPTIONS $HOME/playground` reports `metacopy=on`; `shellspec test/integration/static_playground_spec.sh` passes; after stop/start (persisted upper) it remounts `metacopy=on` and stays readable. Tear down the instance and its playground-overlay volume afterwards. If Docker is unavailable, report exactly what could not be run rather than claiming it passed.

## Validation

1. `make lint` and `make test.unit` pass; the new examples fail against the current script (the double-umount, rejected-mount umount and marker-write-failure cases) and pass after.
2. `test/unit/cont_init_firewall_gate_spec.sh` still passes.
3. `grep -nE 'chown -R|find ' docker/rootfs/etc/cont-init.d/06-overlay-playground` matches nothing.
4. The report quotes the live `findmnt` output (before and after restart) and the `static_playground_spec.sh` result; `docker ps -a` / `docker volume ls` show no leftovers.

## References

- WyQl: finding in this plan's `plan/findings.yaml` (umount can strip the `:ro` base bind).
- fztX: finding in this plan's `plan/findings.yaml` (silent marker write failure).
- 6o9d: finding in this plan's `plan/findings.yaml` (weak never-chowns assertion).
- nGNO: finding in this plan's `plan/findings.yaml` (live static-playground checks not run).
- `plan/notes/playground-persisted-upper-metacopy.md`

## Status

- Outcome: succeeded (2026-09-29).
- `docker/rootfs/etc/cont-init.d/06-overlay-playground`: `MOUNTED` tracks this script's own mount; `umount` runs only after that mount succeeded, once, never after a rejected mount; unmount is confirmed via `findmnt -o FSTYPE` (still `overlay` means warn, exit 0, no plain retry, marker kept); metacopy=on is skipped when the marker is not on disk after the write (plain arm if the marker never preexisted). Comments updated.
- `test/unit/overlay_playground_metacopy_spec.sh`: strengthened never-chowns example (exactly 2 non-recursive chowns, `find` stubbed and never called, no umount) plus new umount/marker examples. 5 examples fail against the old script and pass now.
- Validation: `make lint` and `make test.unit` (1146 examples, 0 failures) pass; the grep check finds nothing. Live checks (staged HOME, instance `liveovl05001`): `metacopy=on` reported before and after stop/start, still readable; `static_playground_spec.sh` 7 examples, 0 failures; instance and volume removed.
