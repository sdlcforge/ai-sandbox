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

## Status

**succeeded** — 2026-09-05.

### Empirical verdict: CONFIRMED EXPLOITABLE

The security review's finding is correct, and the bypass reproduces end-to-end through the real
`docker compose` code path — not merely at the `mount(2)` pathname level. Verified against Docker
Desktop 4.82.0 / Engine 29.6.1 (linux/arm64) using an already-built ai-sandbox image
(`ai-sandbox:profile-49a9dbc1-home74b3707d`).

**1. `/var/run` is a symlink to `/run` in the actual ai-sandbox image** (not only in stock
`ubuntu:latest`), so no repo layer undoes the `base-files` FHS layout:

```
$ docker run --rm --entrypoint /bin/sh ai-sandbox:profile-49a9dbc1-home74b3707d \
    -c 'ls -ld /var/run; readlink /var/run'
lrwxrwxrwx 1 root root 4 Jun 27 02:08 /var/run -> /run
/run
```

**2. A bind mount declared at `/var/run/ai-sandbox/probe` is created at the reserved
`/run/ai-sandbox/probe`.** `/proc/self/mountinfo` reports the *resolved* destination:

```
$ docker run --rm --entrypoint /bin/sh -v "$SP/probe-src":/var/run/ai-sandbox/probe \
    ai-sandbox:profile-49a9dbc1-home74b3707d \
    -c 'cat /run/ai-sandbox/probe/marker.txt; grep ai-sandbox /proc/self/mountinfo'
ATTACKER-CONTENT
573 561 0:46 .../probe-src /run/ai-sandbox/probe rw,... - virtiofs virtiofs2 ...
```

**3. It shadows an existing reserved mount rather than colliding with it.** With the legitimate
`/run/ai-sandbox/x` bind declared *first* and the alias form second, the alias mount stacks on top
(mount id 574, parent 573) and wins what the container sees:

```
$ docker run --rm --entrypoint /bin/sh \
    -v "$SP/legit-src":/run/ai-sandbox/x -v "$SP/probe-src":/var/run/ai-sandbox/x ... \
    -c 'cat /run/ai-sandbox/x/marker.txt; grep "ai-sandbox/x" /proc/self/mountinfo'
ATTACKER-CONTENT
573 561 0:46 .../legit-src  /run/ai-sandbox/x rw,... - virtiofs ...
574 573 0:46 .../probe-src  /run/ai-sandbox/x rw,... - virtiofs ...
```

**4. The phase-6 exec-pid tmpfs is shadowed the same way** — the alias bind stacks over the
`--tmpfs /run/ai-sandbox/exec-pids:mode=1777` mount, replacing the pid rendezvous directory with a
host-controlled one:

```
573 561 0:147 / /run/ai-sandbox/exec-pids rw,... - tmpfs tmpfs rw
574 573 0:46 .../probe-src /run/ai-sandbox/exec-pids rw,... - virtiofs ...
```

**5. `docker compose` does not merge the two entries, so the exploit survives the real emission
path.** With the SSH-agent socket in a base file and the alias form in an override (exactly the
`${GENERATED_COMPOSE}`-appended-last shape `src/index.sh` uses), `docker compose config` shows
*both* volumes — target-keyed replacement cannot dedupe them because the literal targets differ —
and the container reads the attacker's file at `/run/ai-sandbox/ssh-auth.sock`:

```
$ docker compose -f base.yaml -f override.yaml config
    volumes:
      - {source: .../legit-sock, target: /run/ai-sandbox/ssh-auth.sock}
      - {source: .../evil-sock,  target: /var/run/ai-sandbox/ssh-auth.sock}
$ docker compose -f base.yaml -f override.yaml run --rm probe
ATTACKER-SOCK-STANDIN
573 561 0:46 .../legit-sock /run/ai-sandbox/ssh-auth.sock ...
574 573 0:46 .../evil-sock  /run/ai-sandbox/ssh-auth.sock ...
```

A pre-hardening `profile-installer.js` accepts `dst: /var/run/ai-sandbox/x` and emits it verbatim,
confirmed by the A/B run below.

### Alias audit

Enumerated every directory symlink the built image ships
(`find / -xdev -type l` filtered to targets that are directories):

| Symlink | Target | Aliases a reserved destination? |
|---------|--------|---------------------------------|
| `/var/run` | `/run` | **yes** — `/var/run/ai-sandbox` ≡ `/run/ai-sandbox` |
| `/var/lock` | `/run/lock` | no (nothing reserved under `/run/lock`) |
| `/bin`, `/sbin`, `/lib` | `/usr/bin`, `/usr/sbin`, `/usr/lib` | no |
| `/var/spool/mail` | `/var/mail` | no |
| `/run/shm` | `/dev/shm` | no |
| per-package doc/version aliases under `/usr/share`, `/usr/lib`, `/package` | — | no |

`/var/lib` and `/mnt` are real directories, so `/var/lib/ai-sandbox-*` and `/mnt/ai-sandbox` have no
alias form; `${HOME}` has no symlink component either. `/var/tmp` is a real directory on Ubuntu (it
is *not* a symlink to `/tmp`), and nothing reserved lives under it. So `/var/run` is the only real
aliasing found — but the fix is written generically over `RESERVED_MOUNT_PREFIXES` rather than
hardcoding `/var/run/ai-sandbox`, so it stays correct if the reserved list grows.

### What was hardened

`bin/profile-installer.js`:

- New `CONTAINER_DIR_SYMLINKS` table (`/var/run` → `/run`, `/var/lock` → `/run/lock`) recording the
  base image's directory symlinks that reach into a tree a reserved destination occupies, with the
  audit above captured in its comment.
- New `resolveContainerAliases(dst)` rewrites a leading alias to the path the kernel actually
  reaches. Deliberately *not* a `realpath()` — the installer runs host-side with no view of the
  container filesystem, so it resolves only the aliases the base image is known to ship.
- `isReservedMountDestination()` split into `isReservedContainerPath()` (the unchanged predicate)
  and `reservedMountDestination(dst)`, which returns the reserved destination `dst` would actually
  claim (`dst` itself, or its resolved form) or `null`. Both forms are checked, so the rule holds
  whether `RESERVED_MOUNT_PREFIXES` ever lists a canonical path or an alias of one.
- The rejection message now names the resolved path when it differs: `targets reserved destination
  "/var/run/ai-sandbox/x": the container's base image resolves it to "/run/ai-sandbox/x", which is
  managed internally by ai-sandbox...`. The message for a literal reserved `dst` is byte-identical
  to before.

**Why this is sufficient against the threat.** The threat is a profile-declared `dst` whose
*effective* mount destination differs from its literal one. Effective-destination divergence inside
the container can only come from a symlink in the destination path (lexical `.`/`..` divergence is
already eliminated upstream by `normalizeContainerPath()`, which runs before this check and is what
is emitted downstream). The set of symlinks in a *freshly created* container's destination path is
fixed by the image, because Docker/runc resolve every bind target during container creation, before
any cont-init script or in-container process can plant a new symlink — so an image-derived table is
complete for that resolution, not merely a best-effort blocklist. The table was derived by
enumerating the built image exhaustively rather than from assumption, and the check compares the
resolved form for *every* reserved entry rather than special-casing `/run`.

**No existing protection was weakened.** `isReservedContainerPath()` carries the previous predicate
verbatim; the alias check is purely additive (`reservedMountDestination()` returns `dst` unchanged
on the pre-existing path before ever consulting the table). All 46 pre-existing
`profile_installer_spec.sh` examples still pass, including the "strict subpath of `${HOME}/.claude`
is allowed" carve-out. A new negative-control test pins that resolution does not *over*-reject: a
`dst` of `/var/run/myapp` resolves to the non-reserved `/run/myapp`, is accepted, and is still
emitted as the declared `/var/run/myapp` — resolution feeds the check only, it does not rewrite
emission.

### Defense in depth in `src/volume-override.sh` (considered, not added)

The reviewing lens's secondary recommendation was a second reserved-destination check in
`generate_volume_override()`. Not added, deliberately: `profile-installer.js` is the trust boundary
where profile YAML enters the system, and the System Design standard's "validate at boundaries,
trust within" directive argues against a second enforcement point that would obscure where the rule
is actually enforced (and would need its own copy of the alias table to be equivalent, which is a
drift hazard rather than a redundancy). The bash side also serves three other mount sources whose
origin is machine-local user config, not shared profile content, so a blanket re-check there would
newly restrict things the spec deliberately allows. Flagged to the manager rather than decided
unilaterally.

### Documentation-currency fixes (requirement 6)

- `docs/architecture.md` "Plugin mount generation" — replaced the stale pre-phase-7 three-layer
  description with the four mount sources in explicit highest-precedence-first order
  (`volume-maps` > profile `mounts:` > dot-dir > `file://` marketplace), noting `volume-maps` is now
  highest rather than a last-resort escape hatch, and forward-referencing
  `docs/ai-sandbox-profiles-spec.md`'s "Declared mounts and mount-source precedence" for the
  normative detail (matching how the "Profile system" section forward-references the spec).
- `docs/architecture.md` `running_config_matches()` label list — added `ai.sandbox.mounts` (eight →
  nine additional derived labels) plus `AI_SANDBOX_MOUNTS` in the parallel value list, with a clause
  explaining it is the one label derived purely from profile *content* with no CLI flag feeding it,
  and that both sides compare in `${...:-}` default form so a pre-label container does not
  false-prompt.
- `docs/ai-sandbox-profiles-spec.md` "Reserved and skipped destinations" — the normative contract
  this check implements, updated to state that the rejection matches the destination Linux actually
  resolves (task-caused drift from the hardening above).

### Validation

- `make build` — **passed**.
- `make lint` — **passed** (shellcheck clean, no new suppressions).
- `make test.unit` — **passed**: 612 examples, **0 failures**. (Task 002's Status recorded 7
  pre-existing `ai_sandbox_spec.sh` failures; they are no longer present on this branch, so this
  task neither introduces nor inherits any failure.) `profile_installer_spec.sh` alone: 49 examples
  (46 pre-existing + 3 new), 0 failures.
- **Discriminating A/B**, per the Validation section's requirement. Swapped
  `bin/profile-installer.js` back to its committed `HEAD` content via `git show HEAD:...` into a
  scratchpad copy (no `git stash`, per the project's worktree prohibition), re-ran the spec, and
  restored. Result: the two new rejection examples **fail** against pre-hardening code
  (`expected: failure (non-zero) / got: success (zero)`, and the pre-hardening stdout shows the
  bypass concretely — `"dst":"/var/run/ai-sandbox"` accepted and emitted) and **pass** against the
  hardened code. The third new example (the `/var/run/myapp` negative control) passes on both by
  design — it exists to pin that hardening does not over-reject.

### Affected files

- `bin/profile-installer.js`
- `test/unit/profile_installer_spec.sh`
- `test/fixtures/profiles/mnt-reserved-prefix-alias.yaml` (new)
- `test/fixtures/profiles/mnt-reserved-alias-exact.yaml` (new)
- `test/fixtures/profiles/mnt-alias-nonreserved-ok.yaml` (new)
- `docs/ai-sandbox-profiles-spec.md`
- `docs/architecture.md`

### Flagged for the manager

- **A second, distinct gap in the same check, found while verifying this one and left unfixed:** the
  reserved-destination rule rejects a `dst` at or under a reserved prefix, but not a `dst` that is
  an **ancestor** of one. `dst: /run`, `dst: /var/run`, and `dst: /var/lib` are all accepted by the
  installer today (verified directly). Empirically, mounting a host directory at `/run` does not
  break the reserved child mounts — the engine mounts parents before children, so
  `/run/ai-sandbox/ssh-auth.sock` and the exec-pids tmpfs still apply on top — but it replaces the
  container's entire `/run` with a profile-supplied host directory, and Docker then *creates the
  child mountpoints inside that host directory* (observed: `ai-sandbox/ssh-auth.sock` and
  `ai-sandbox/exec-pids` appeared in the host source dir after the run). That gives a shared profile
  a persistent, host-visible foothold in the reserved namespace and a place to pre-plant entries
  before container create. Not folded in: closing it is a normative spec change (it implies
  rejecting `/`, `/run`, `/var`, `/var/lib`, `/mnt`, and `${HOME}` as ancestors of reserved paths),
  with its own compatibility question, and belongs to the planner rather than to this task's
  additive-hardening scope.
- **Minor, related:** `_vo_normalize_dst()` (`src/volume-override.sh`) deliberately does not resolve
  symlinks, so its cross-source dedup key has the same alias blind spot — `/var/run/myapp` and
  `/run/myapp` declared by two different sources would both be emitted and silently stack rather
  than being deduped with a warning. With reserved destinations now rejected upstream the residual
  risk is confined to collisions among user-declared mounts, so this is low severity, but the
  "Deduplication" spec paragraph asserts symlinks are never resolved without noting the consequence.
- **Naming drift in historical plan docs:** `isReservedMountDestination()` is now
  `isReservedContainerPath()` / `reservedMountDestination()`. Task docs 002 and 006 name the old
  function in their Status/Requirements text. No live documentation under `docs/` names it, so
  nothing user-facing drifted; noting it only so the manager is not surprised.
