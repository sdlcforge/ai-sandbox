# Mount The Playground Overlay With A Metacopy Ladder

## Purpose and scope

Make `docker/rootfs/etc/cont-init.d/06-overlay-playground` mount the playground overlay with
`metacopy=on` so a later on-demand chown copies up metadata only. This adds a mount option and a
verification, never a walk: there must be NO chown, `find` or other recursive operation added to
this script. It is a prerequisite for `sandbox-volumes reown` to qualify (`_overlay_is_metacopy`)
against the playground overlay.

## Requirements

1. Mirror the mount ladder in `docker/rootfs/etc/cont-init.d/02-overlay-config` (attempt with
   `metacopy=on`, confirm with `findmnt -n -o OPTIONS --target` that `metacopy=on` is really in effect,
   unmount and treat as failure if not, then retry a plain mount), but omit its chown block entirely.
2. Apply the recommendation in `plan/notes/playground-persisted-upper-metacopy.md` (from task 001)
   for the fallback arm. If the note says a plain remount over a stub-bearing upper is unsafe,
   the fallback must not mount plain over such an upper; degrade to the existing safe read-only
   view (the `:ro` bind declared in `docker/docker-compose.static-playground.yaml`) with a clear
   warning instead. Implement exactly what the note recommends and cite it in a code comment.
3. Keep every existing behaviour: warn-and-continue exit 0 on mount failure, the fail-closed
   firewall gate as the first command (enforced by `test/unit/cont_init_firewall_gate_spec.sh`),
   the RW-parent hardening, and the registry row emission.
4. Update the script's header comment: state the overlay now mounts `metacopy=on`, that ownership
   is deliberately NOT fixed at boot, and that `sandbox-volumes reown <path>` is the remedy.
5. Follow `test/unit/overlay_config_metacopy_verification_spec.sh` for how the ladder's
   `findmnt` verification is unit-tested (stubbed `mount`/`findmnt`) and add an equivalent spec
   for `06-overlay-playground` covering: metacopy accepted and verified, accepted-but-not-in-effect
   falls back, option rejected falls back, both fail warns and exits 0, and the stub-bearing-upper
   guard if the note requires one.

## Validation

- `make lint` and `make test.unit` pass; the new spec fails against the pre-change script and
  passes after.
- The firewall-gate spec still passes (gate remains the first command).
- `grep -nE 'chown -R|find ' docker/rootfs/etc/cont-init.d/06-overlay-playground` shows no recursive
  operation added.
- Live check on a dedicated `--static-playground` instance: `findmnt -n -o OPTIONS $HOME/playground`
  reports `metacopy=on`; `./test/integration/static_playground_spec.sh` (via `shellspec`) still
  passes its write-isolation and read-through assertions; the instance boots in seconds.
- Restart the instance (persisted upper) and confirm it remounts `metacopy=on` and stays readable.

## Metadata

architectural_impact: true

## Assumptions

- The recommendation section of task 001's note is available; if it is missing, halt and report
  rather than guessing the fallback behaviour.

## References

- [Design note](../notes/static-playground-ownership-design.md)
- `docker/docker-compose.static-playground.yaml`, `docker/rootfs/etc/cont-init.d/02-overlay-config`

## Status

- Outcome: succeeded (live-instance checks not run; see below). Date: 2026-09-29.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground` now mounts `metacopy=on`, verifies with `findmnt`, falls back to a plain mount only when the upper cannot hold stubs, and refuses a plain mount over a stub-bearing upper (`.metacopy-used` marker, per `plan/notes/playground-persisted-upper-metacopy.md`), leaving the base `:ro` view with a warning. No chown or walk added.
- New spec: `test/unit/overlay_playground_metacopy_spec.sh` (6 examples; fails against the pre-change script).
- Validation: `make lint` pass; `make test.unit` 1142 examples 0 failures; firewall-gate spec passes; `grep -nE 'chown -R|find '` on the script matches nothing.
- Not run: live `--static-playground` instance checks (findmnt, integration spec, restart remount) -- need a real container; manager/operator action.
- Decisions: the note's optional `find` stub probe was omitted (the marker is exact and the validation grep forbids `find `); the marker is removed again only when this run created it and metacopy never took effect, so a kernel without metacopy is not permanently blocked from the plain fallback.
