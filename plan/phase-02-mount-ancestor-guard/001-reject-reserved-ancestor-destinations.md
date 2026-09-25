# Reject Reserved Ancestor Destinations

## Purpose and scope

Resolve followup **e2zY**, a security-hardening fix. `bin/profile-installer.js` validates each profile-declared `mounts:` destination. It rejects a `dst` at or under a reserved destination, but accepts a `dst` that is a strict **ancestor** of one. That lets a profile mount a host directory over `/run`, `/var/run`, `/var/lib`, `/mnt`, `/`, or `${HOME}`. Docker then creates ai-sandbox's own reserved child mountpoints, such as `/run/ai-sandbox/ssh-auth.sock` and `/run/ai-sandbox/exec-pids`, *inside* that host-controlled directory, which gives the profile a persistent, host-visible foothold in the reserved namespace.

The planning investigation confirmed that every such ancestor is accepted today. It also made the scoping decision recorded in [the reserved ancestor scoping note](../notes/reserved-ancestor-scoping.md): reject `dst` when it is a **strict ancestor** of any reserved destination. Check both the literal `dst` and its base-image-symlink-resolved form, and compute the rejected set from the existing reserved list. Paths beside or below a reserved destination stay allowed.

This is novel work; no standard skill covers it. `bin/profile-installer.js` is hand-maintained, tracked source, not a rollup output, so edit it directly.

## Requirements

1. **Extend `reservedMountDestination()`** (`bin/profile-installer.js:433-438`), or the helpers it calls, to also reject a normalized `dst` that is a strict ancestor of any reserved destination. The reserved destinations are:
   - every `RESERVED_MOUNT_PREFIXES` entry
   - the two exact host-identity destinations, `${HOME}/.claude` and `${HOME}/.config`, with `os.homedir()` exactly as `isReservedContainerPath()` uses it today

   Apply the ancestor test to both the literal `dst` and `resolveContainerAliases(dst)`, so that `/var/run` is rejected because it resolves to `/run`. `/` is an ancestor of every reserved destination and must be rejected.
2. **Derive the rejected set; do not hard-code it.** Compute it from `RESERVED_MOUNT_PREFIXES` and the exact-reserved list, so that a future reserved prefix automatically brings its ancestors with it. Hoist the two exact home destinations into one shared list or helper, so the at-or-under check and the ancestor check cannot drift apart.
3. **Keep rejection narrow.** Only the exact ancestor paths may be rejected, never their other descendants. Each of these must still be accepted: `/run/myapp`, `/var/run/myapp`, `/var/lib/myapp`, `/mnt/data`, `/var/lock`, `${HOME}/projects`, and `${HOME}/.claude/plugins/x`.
4. **Give ancestor rejections a distinct error message.** Keep the existing `profile "<name>" (<file>): mounts entry (src="...")` prefix, name the declared `dst`, and name the reserved destination it would contain. Add the "the container's base image resolves it to ..." clause when rejection came through the alias. Say that mounting there would place ai-sandbox's internal mountpoints inside the declared host directory. The message must contain the substring `reserved destination`, so tooling and tests keyed on it keep matching. Exit status stays nonzero via `die()`.
5. **Add fixtures and unit tests.** Add fixture profiles under `test/fixtures/profiles/`, following the existing `mnt-reserved-*` naming and shape and reusing `mnt-data/seed.txt` as `src`. Add examples to the reserved-destination group in `test/unit/profile_installer_spec.sh` (around lines 468-529) that cover:
   - **Rejected:** `/`, `/run`, `/var/run` (alias path; assert that the resolves-to wording names `/run`), `/var`, `/var/lib`, `/mnt`, `${HOME}` (with `HOME` overridden to the fixture directory, as the existing `mnt-home-expansion` example does), and the parent directory of that fixture `HOME`.
   - **Accepted, each emitted with its declared `dst`:** `/run/myapp`, `/var/lib/myapp`, `/mnt/data`, `/var/lock`, `${HOME}/projects`.

   Keep all existing examples in that group passing unchanged.
6. **Update the spec.** Edit `docs/ai-sandbox-profiles-spec.md`'s "Reserved and skipped destinations" section. In the "Rejected at validation time" paragraph and the alias paragraph that follows it, state the new ancestor rule: strict ancestors are rejected as exact destinations only, checked in both literal and alias-resolved form, and derived from the reserved list. Include the one-sentence rationale: Docker would create the reserved child mountpoints inside the declared host directory. Also update the comment block above `RESERVED_MOUNT_PREFIXES` in `bin/profile-installer.js` to match.
7. **Stay in scope.** Do not change mount validation for the other three mount sources in `src/volume-override.sh` (`volume-maps`, dot-dir, and `file://` marketplace); the scoping note records why. Do not add new reserved destinations, and do not address followup vZba.

## Validation

- `make test.unit` passes with zero failures, including every new and existing `profile_installer_spec.sh` example. Also run `shellspec test/unit/profile_installer_spec.sh` on its own.
- `make lint` passes; it covers `test/` shell files.
- Direct check: for each rejected `dst` in Requirement 5, `node bin/profile-installer.js --output json <fixture>` run from `test/fixtures` exits nonzero, and its stderr contains `reserved destination`. For each accepted `dst`, it exits 0 and the JSON contains `"dst":"<declared path>"`.
- `git diff --stat` touches only these (the task doc itself excluded):
  - `bin/profile-installer.js`
  - `test/unit/profile_installer_spec.sh`
  - new fixture files under `test/fixtures/profiles/`
  - `docs/ai-sandbox-profiles-spec.md`

  Nothing under `src/` changes.

## Assumptions

- Docker applies nested binds parent before child and creates the missing child mountpoint inside the parent bind's source. That is what makes an ancestor mount a foothold. The followup reports it as empirically verified, and this task does not need to re-verify it against a live container. The installer-level unit tests are the regression gate.
- The container's `${HOME}` equals the host's `${HOME}`: the Dockerfile creates the user with `useradd -d "$HOST_HOME"`. The host-side `os.homedir()` ancestors are therefore the right container paths to reject.

## References

- [the reserved ancestor scoping note](../notes/reserved-ancestor-scoping.md): the decision, the derived ancestor set, and what is out of scope.
- `bin/profile-installer.js:96-139` (the reserved list and alias table) and `410-484` (`resolveContainerAliases`, `isReservedContainerPath`, `reservedMountDestination`, `resolveMountEntry`).
- `docs/ai-sandbox-profiles-spec.md`, the "Reserved and skipped destinations" section (around lines 536-546).
- `test/unit/profile_installer_spec.sh:468-529`: the existing reserved-destination examples.
- `docker/docker-compose.yaml:147-183`: the base mounts and tmpfs the reserved list protects.

## Checkpoint hints

- After the `bin/profile-installer.js` change and a direct `node` smoke check.
- After adding fixtures and unit examples.
- After the spec paragraph update.

## Status

**Outcome:** succeeded (2026-09-25).

Implemented per the Requirements and the scoping decision recorded in `plan/notes/reserved-ancestor-scoping.md`. `reservedMountDestination()` (`bin/profile-installer.js`) now also rejects a `dst` (literal or alias-resolved) that is a strict ancestor of any reserved destination. The rejected-ancestor set is derived from `RESERVED_MOUNT_PREFIXES` plus a new `homeReservedExactDestinations()` helper (hoisting `${HOME}/.claude` and `${HOME}/.config` into one shared list, per Requirement 2), via two new helpers: `allReservedDestinations()` and `reservedDestinationBelowAncestor()`. The ancestor rejection carries a distinct error message (still containing the substring `reserved destination`, naming the declared `dst` and the reserved destination it is an ancestor of, with the existing "resolves it to ..." clause added when the hit came through the alias table).

Added 13 new fixtures under `test/fixtures/profiles/` (`mnt-reserved-ancestor-*` for the 8 rejected cases — `/`, `/run`, `/var/run` (alias), `/var`, `/var/lib`, `/mnt`, `${HOME}`, and the parent of the fixture `${HOME}` via a `${HOME}/..` dst — and `mnt-ancestor-ok-*` for the 5 accepted siblings/descendants: `/run/myapp`, `/var/lib/myapp`, `/mnt/data`, `/var/lock`, `${HOME}/projects`), and 13 corresponding unit examples in `test/unit/profile_installer_spec.sh`'s reserved-destination group. All prior examples in that group still pass unchanged.

Updated `docs/ai-sandbox-profiles-spec.md`'s "Reserved and skipped destinations" section (the "Rejected at validation time" paragraph and the alias paragraph following it) and the `RESERVED_MOUNT_PREFIXES` comment block in `bin/profile-installer.js` to describe the new ancestor rule and its rationale.

**Validation:** `make test.unit` (765 examples, 0 failures), `shellspec test/unit/profile_installer_spec.sh` standalone (65 examples, 0 failures), `make lint` (clean), and the direct `node bin/profile-installer.js --output json <fixture>` checks for every new fixture (all rejected fixtures exit nonzero with `reserved destination` in stderr; all accepted fixtures exit 0 with `"dst":"<declared path>"` in the JSON) — all green. `git diff --stat` touches only `bin/profile-installer.js`, `test/unit/profile_installer_spec.sh`, the new fixtures under `test/fixtures/profiles/`, and `docs/ai-sandbox-profiles-spec.md` (plus this task document); nothing under `src/` changed.

**Affected source files:**
- `bin/profile-installer.js`
- `test/unit/profile_installer_spec.sh`
- `test/fixtures/profiles/mnt-reserved-ancestor-root.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-run.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-var-run.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-var.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-var-lib.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-mnt.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-home.yaml`
- `test/fixtures/profiles/mnt-reserved-ancestor-home-parent.yaml`
- `test/fixtures/profiles/mnt-ancestor-ok-run-myapp.yaml`
- `test/fixtures/profiles/mnt-ancestor-ok-var-lib-myapp.yaml`
- `test/fixtures/profiles/mnt-ancestor-ok-mnt-data.yaml`
- `test/fixtures/profiles/mnt-ancestor-ok-var-lock.yaml`
- `test/fixtures/profiles/mnt-ancestor-ok-home-projects.yaml`
- `docs/ai-sandbox-profiles-spec.md`

No assumptions in `## Assumptions` were contradicted; both were relied on as stated (Docker's parent-before-child nested-bind ordering, and `${HOME}` parity between host and container).
