# Record The Playground Metacopy Xattr Trust Assumption

## Purpose and scope

Fixes finding OGlj from this plan's `plan/findings.yaml`. The work targets the plan branch `plan/static-playground-uid-fix` and lands through the ordinary per-task loop. Scope is documentation only: `docs/architecture.md`. No code changes.

## Requirements

1. In `docs/architecture.md`'s static-playground overlay section, state that the playground overlay mounts `metacopy=on` (`redirect_dir` implied) over an upper on a container-writable persisted named volume, and that overlayfs follows `trusted.overlay.*` origin/redirect/metacopy xattrs from that upper.
2. State the actual trust basis correctly: the container holds `CAP_SYS_ADMIN` and the user has passwordless sudo, so upper xattrs are not protected from the in-container agent. This adds nothing beyond the already-accepted model (a compromised agent runs arbitrary code as root and can already unmount the overlay or write the sudo-reachable RW bind), and the egress firewall is the boundary. Link the existing cap-set trade-off paragraph instead of restating it.
3. Note that the upper volume must not be seeded from or shared with an untrusted source (e.g. never attached to another instance).

## Validation

1. The paragraph exists, is consistent with the `docs/architecture.md` cap-set paragraphs (~1283 and ~1449) and `docker/docker-compose.overlay-privileges.yaml`, and does not claim the user lacks `CAP_SYS_ADMIN`.
2. `make lint` (markdown checks, if any) passes; no code changed.

## References

- OGlj: finding in this plan's `plan/findings.yaml` (metacopy xattr trust assumption).
- `docs/architecture.md`, `docker/docker-compose.overlay-privileges.yaml`

## Status

- Outcome: succeeded (2026-09-29).
- Added "Metacopy xattr trust assumption" paragraph to the static-playground section of `docs/architecture.md`; links the `~/.config` cap-set paragraph, states CAP_SYS_ADMIN and sudo are held (no claim otherwise), and warns against seeding or sharing the upper volume.
- Validation: paragraph consistent with cap-set paragraphs; `make lint` exit recorded at run time (no code changed).
