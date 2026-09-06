# Harden The Reserved-Destination Check Against Filesystem Aliases

## Purpose and scope

Phase 7's phase-boundary security review (`review-changes-security`, escalated/full mode, dispatched
by the manager against the phase's cumulative diff) found a critical-severity, medium-confidence gap
in the reserved-destination rejection list `bin/profile-installer.js`'s `isReservedMountDestination()`
enforces (task 002): the check is a pure string-prefix comparison against the literal `dst` path and
has no way to know that the target container's base image resolves some paths through a symlink.

Ubuntu (this project's base image, `docker/Dockerfile.base: FROM ubuntu:latest`) ships `/var/run` as a
symlink to `/run` via the standard `base-files` FHS layout, unmodified anywhere in this repo's
Dockerfile or cont-init scripts. A declared mount with `dst: /var/run/ai-sandbox/<anything>` is not
textually under the `/run/ai-sandbox` reserved prefix and passes `isReservedMountDestination()`
cleanly — but ordinary Linux `mount(2)` pathname resolution (which Docker/runc perform when creating
a bind mount inside the container's own mount namespace) follows symlinks in every path component,
including the final one. If this resolves the way ordinary Linux mount-target resolution normally
does, the *effective* mount destination would be the real, reserved `/run/ai-sandbox/...` — silently
replacing the SSH-agent socket (`docker/docker-compose.yaml`'s `/run/ai-sandbox/ssh-auth.sock`) or the
exec-pid tmpfs (`docker/rootfs/usr/local/bin/sandbox-exec-shim`'s `/run/ai-sandbox/exec-pids`) — the
exact class of collision the reserved-destination list exists to prevent, and with a real blast
radius (SSH forwarding broken, or exec-signal-forwarding's pid rendezvous mechanism from phase 6
compromised).

The reviewing lens could not empirically verify the exact Docker/runc bind-mount destination
resolution behavior against a live container in its own pass (no container access in that review
context) and rated the finding medium confidence for that reason. **This task's first job is
empirical verification; its second is the fix if verification confirms the bypass.**

`src/volume-override.sh`'s `generate_volume_override()` (task 003) deliberately does not
re-validate reserved destinations, trusting `profile-installer.js`'s output completely — so
`isReservedMountDestination()` is the *only* enforcement point for this rule today, and there is no
defense-in-depth if it is bypassed.

## Inputs

- `bin/profile-installer.js`'s `isReservedMountDestination()` and `RESERVED_MOUNT_PREFIXES` — the
  single enforcement point this task hardens.
- `docker/Dockerfile.base` — confirms the `ubuntu:latest` base image and that no Dockerfile layer
  changes `/var/run`'s symlink status.
- `docker/docker-compose.yaml` — the SSH-agent socket mount at `/run/ai-sandbox/ssh-auth.sock`.
- `docker/rootfs/usr/local/bin/sandbox-exec-shim` — the exec-pid tmpfs at `/run/ai-sandbox/exec-pids`
  (from phase 6).
- `docs/ai-sandbox-profiles-spec.md`'s "Reserved and skipped destinations" section — the normative
  contract this check implements.
- Docker Desktop is available on this host for live-container empirical verification.

## Requirements

1. **Empirically verify the bypass, first, against a real container.** Build (or reuse) an
   ai-sandbox image, and confirm directly — e.g. via `docker inspect`'s `Mounts` field, or by
   checking `/proc/<pid>/mountinfo` inside a running container — whether a bind mount declared at a
   container-side destination of `/var/run/ai-sandbox/probe` actually lands at (or otherwise
   interacts with) `/run/ai-sandbox/probe`, given that `/var/run` is a symlink to `/run` inside the
   container. State the empirical result plainly in your completion report: confirmed exploitable,
   confirmed NOT exploitable (and why — e.g. if bind-mount target resolution turns out not to follow
   a final-component symlink the way this finding assumed), or inconclusive.
2. **If confirmed exploitable:** harden `isReservedMountDestination()` (or `RESERVED_MOUNT_PREFIXES`)
   to also reject the known filesystem-alias form of each reserved path as it exists in the actual
   base image — at minimum `/var/run/ai-sandbox` alongside `/run/ai-sandbox`. Audit whether any other
   Debian/Ubuntu `base-files` symlinks (e.g. `/var/lock`, `/var/tmp`) create aliases for the
   remaining reserved prefixes (`/mnt/ai-sandbox`, `/var/lib/ai-sandbox-rw`,
   `/var/lib/ai-sandbox-overlay`, `/var/lib/ai-sandbox-firewall`, and the exact `${HOME}/.claude`/
   `${HOME}/.config` destinations) and extend the fix to cover any real aliasing found — do not
   hardcode a `/run`-specific fix if the same class of gap exists elsewhere.
3. **If confirmed NOT exploitable:** do not change `isReservedMountDestination()`'s enforcement
   logic. Instead, document the empirical finding — what you tested and what you observed — in this
   task's own Status section, so a future reader does not need to re-investigate the same question.
   Even in this case, consider whether the reviewing lens's secondary recommendation (a
   defense-in-depth second check in `src/volume-override.sh`'s `generate_volume_override()`) is
   still worth adding; use your judgment, and state your reasoning either way.
4. **New test coverage.** Regardless of the verification outcome, add a fixture and test case
   (e.g. `test/fixtures/profiles/mnt-reserved-prefix-alias.yaml` or similar, alongside
   `test/unit/profile_installer_spec.sh`'s existing reserved-destination coverage) asserting that
   `dst: /var/run/ai-sandbox/x` is rejected the same way `dst: /run/ai-sandbox/x` already is (if the
   fix confirms the alias is real) — or, if verification found no bypass, a test that documents and
   pins the actual observed behavior so a regression would be caught either way.
5. **Do not weaken or remove any existing reserved-destination protection** while making this
   change — this is an additive hardening pass.
6. **Also fix an adjacent, small documentation-currency gap** the same phase-boundary review's
   architecture-conformance lens found (minor severity, unrelated to the security finding above,
   batched into this task since it's small): `docs/architecture.md`'s "Plugin mount generation"
   section still describes the pre-phase-7 three-source model (`~/.config` wholesale, dot-dir
   auto-mount, `volume-maps` "escape hatch") with no precedence order stated. Update it to name the
   fourth mount source (profile `mounts:`) and the new four-source precedence order
   (`volume-maps` > profile `mounts:` > dot-dir > `file://` marketplace — note `volume-maps` is now
   highest-precedence, not last, a change from what the stale text implies), forward-referencing
   `docs/ai-sandbox-profiles-spec.md`'s "Declared mounts and mount-source precedence" section for
   the normative detail rather than duplicating it (matching how the "Profile system" section
   already forward-references the spec). Also add the new `ai.sandbox.mounts` container-identity
   label to wherever `docs/architecture.md` documents labels like `ai.sandbox.marketplaces`.

## Validation

- `make build`, `make lint`, and `make test.unit` all pass, with no new failures.
- The new test case(s) genuinely discriminate: they fail against the pre-hardening code (if a fix
  was made) and pass against the hardened code — verify this via a quick before/after comparison
  (checking out the pre-task state without using `git stash` in this worktree — see the project's
  own git-stash-in-worktree prohibition — a scratch commit + reset, or a separate throwaway
  worktree, works fine).
- If a live-container empirical test was performed, capture the exact commands and observed output
  in your completion report so the finding (confirmed or refuted) is independently checkable.
- **Report deliverable:** state plainly, in the task's completion report, the empirical verdict
  (exploitable / not exploitable / inconclusive) and — if exploitable — exactly what was hardened
  and why that's sufficient against the threat this task closes.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- [Task 002 — implement mounts in profile installer](002-implement-mounts-in-profile-installer.md)
- [Task 003 — emit declared mounts in compose override](003-emit-declared-mounts-in-compose-override.md)
