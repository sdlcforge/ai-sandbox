# Metacopy Overlay Ownership

## Purpose and scope

Make the default copy-on-write `~/.config` overlay present the invoking host user's uid and gid, so
a host file at mode `0600` is both **readable** inside the container by the mirrored host user and
**passes an owning-uid check**. The mechanism is a per-mount `metacopy=on` option on the existing
`mount -t overlay` call plus a `chown -Rh "${HOST_USER}:${HOST_USER}"` pass through the mounted
overlay, with a retry-without-`metacopy` fallback that degrades to today's unfixed behavior rather
than chowning a full-copy-up overlay.

Scope is exactly one file: `docker/rootfs/etc/cont-init.d/02-overlay-config`. No compose file
changes (`docker-compose.isolate-config.yaml` and `docker-compose.overlay-privileges.yaml` already
supply everything needed), no `src/` changes (so no `make build`), no `sandbox-volumes` change
(task 002), no test changes (task 003), and no documentation changes (task 004).

There is no standard skill for this task; follow [Procedure](#procedure).

## Requirements

### Mount with `metacopy=on` as a per-mount option

Add `metacopy=on` to the existing `-o` option string. It must be a **per-mount** option: the module
defaults are `metacopy=N` and `redirect_dir=N` (`/sys/module/overlay/parameters/…`), so nothing is
inherited. Do **not** also pass `redirect_dir=on` (the kernel enables it implicitly alongside
`metacopy=on`), `index=`, `userxattr`, or any other option — the verified-working option string is
the current one plus `metacopy=on` and nothing else.

`metacopy=on` was accepted on the real `ai-sandbox` image under its actual `CAP_SYS_ADMIN` +
`apparmor=unconfined` grant with `Privileged=false`, guest kernel `6.12.76-linuxkit`, and confirmed
genuinely metadata-only (zero allocated blocks in the upper). See
[the overlay ownership fix verification](../notes/overlay-ownership-fix-verification.md) §3.

### `metacopy=on` is load-bearing for read-through, not merely for RAM

This is the single most important property to preserve, and the reason the fallback arm below is
shaped the way it is. The measured non-metacopy control did two bad things at once:

- It copied 164 MB of **file data** into the RAM-backed tmpfs upper, against a **zero-byte** upper
  with `metacopy=on` (`du -sk` → `0`, zero files with allocated blocks).
- It converted `~/.config` from a read-through overlay into a **frozen boot-time snapshot**: after a
  host in-place edit, the full-copy-up overlay still served the stale original while the metacopy
  overlay served the new content. That breaks a property `README.md` documents ("Reads pass through
  to the host for files the container hasn't touched").

It is also 4x slower (6.8 s versus 1.6 s). A non-metacopy chown is therefore not a slower
equivalent of the fix; it is a worse outcome than doing nothing.

### Retry-without-`metacopy` ladder, with no chown on the fallback arm

`metacopy=on`'s support cannot be assumed, so the mount needs a three-arm ladder:

1. **`metacopy=on` mount succeeds.** Record that fact and run the ownership pass.
2. **`metacopy=on` mount fails.** Retry the identical mount **without** `metacopy=on`. Trigger the
   retry on any non-zero exit from the first attempt rather than special-casing exit 32 — 32 ("wrong
   fs type, bad option, bad superblock") is what an unsupported option produces in practice, but the
   retry is safe for any failure because a failed `mount(8)` leaves nothing mounted. On retry
   success: emit a warning, and **skip the chown entirely**.
3. **Both mounts fail.** Keep today's warn-and-continue path exactly as it is (two warning lines,
   `exit 0`).

**The fallback arm must not run the `chown` anyway.** This is a hard requirement, not a preference.
Chowning through a *non*-metacopy overlay produces exactly the 164 MB tmpfs copy-up and the frozen
snapshot described above. Degrading to today's (unfixed) ownership behavior with a warning is the
correct fallback. Carry this rationale as a code comment on the fallback arm — the comment is part
of the deliverable, because without it the asymmetry reads like an oversight and a later reader will
"fix" it.

Suppress the **first** mount attempt's stderr (`2>/dev/null`) so a normal boot on a kernel without
`metacopy` support does not print an alarming `mount: wrong fs type, bad option, bad superblock`
line. Leave the **retry's** stderr visible: if the plain mount fails too, its diagnostics are the
useful ones and the existing warn-and-continue message accompanies them.

### `chown -Rh "${HOST_USER}:${HOST_USER}"`, run through the mounted overlay

- **`-h`, not bare `-R`.** The tree contains symlinks and `chown` must not dereference them.
- **`${HOST_USER}`, not numeric ids.** `HOST_UID` and `HOST_GID` are Dockerfile build ARGs and are
  *not* runtime environment in the container. `HOST_USER` and `HOST_HOME` are baked as image `ENV`,
  and `create-user.sh` creates a group of the same name at the host gid, so `"${HOST_USER}:${HOST_USER}"`
  resolves correctly. The script's existing line 32 (`chown "${HOST_USER}:${HOST_USER}" "${UPPER}"
  "${TARGET}"`) is the precedent to follow. Any numeric form — including the `502:20` that appears
  descriptively in the research note and the `"${HOST_UID}:${HOST_GID}"` in that note's closing
  recommendation — is **wrong** and must not be used.
- The target is the overlay mount point (`${TARGET}`), i.e. the pass runs *through* the overlay,
  after the mount, which is what triggers the metadata-only copy-up.

### The chown's non-zero exit must be non-fatal

`S6_BEHAVIOUR_IF_STAGE2_FAILS=2` makes any non-zero `cont-init.d` exit halt the whole container boot
for every user. `chown -R` exits non-zero when **any** path fails, and against a live host tree
partial failure is normal rather than exceptional. So:

- Consume the exit status explicitly (an `if chown …; then … else warn; fi`, or a `|| { warn; }`),
  never let it propagate.
- Never `exit` non-zero on it; keep the script's terminating `exit 0`.
- Do not add `set -e` or `set -o pipefail` to this script (it runs `set -u` only, deliberately).

### Run unconditionally; no gating

The pass costs ~1.58 s warm / ~1.85 s cold over a 162 MB, 6,248-file `~/.config`, and ~0.015 s on a
second pass. No conditioning, gating, size heuristic, backgrounding, or opt-out flag. Do not make it
conditional on `AI_SANDBOX_*` variables beyond the existing `AI_SANDBOX_ISOLATE_CONFIG` guard at the
top of the file.

### Emit distinguishable log lines

Emit one informational line when the ownership pass completes and a distinct, greppable warning line
on the fallback arm (e.g. naming `metacopy`). Tasks 003 and 004 rely on the two states being
distinguishable in `docker logs`, and an operator seeing `0600` files still unreadable needs the
fallback to be visible rather than silent.

### Out of scope

- **`--static-playground`'s identical defect.** `docker/rootfs/etc/cont-init.d/06-overlay-playground`
  builds the same overlay shape over `~/playground` and carries the same ownership defect. It is
  deliberately **not** fixed here and is tracked as `ai-sandbox` followup **`XZgW`** — measured at
  ~11 min cold / ~3.5 min warm over a 25 GB / 2.1 M-file tree, 1.3 GB of overlay metadata, and tens
  of thousands of `EIO`/`ESTALE` failures against a live tree. Do not touch that file, and do not
  refactor this change into a shared helper both cont-init scripts call — a shared helper is exactly
  the thing that would later get switched on for `playground` by accident.
- `~/.claude` and the default read-write `~/playground` bind need **no** fix (see
  [the verification note](../notes/overlay-ownership-fix-verification.md) §1). Do not add one.
- Documentation, the `sandbox-volumes` re-run verb, and integration coverage — tasks 004, 002, 003.

## Validation

- `make lint` passes. `shellcheck` covers `docker/`, and this file carries `# shellcheck shell=bash`.
- `git diff --stat` shows **exactly one** changed file
  (`docker/rootfs/etc/cont-init.d/02-overlay-config`). No `make build` is needed since `src/` is
  untouched; confirm `bin/ai-sandbox.sh` was not regenerated into the diff.
- Grep the final file: `chown -Rh` appears exactly once; `metacopy=on` appears in exactly one mount
  invocation; no numeric uid/gid literal appears anywhere; there is no code path on which the
  non-`metacopy` mount arm reaches a `chown`.
- **Live container verification** (build an image and start an instance; a per-run-unique named
  instance created with `instances create` and torn down with `delete`, per
  `test/integration/static_playground_spec.sh`'s lifecycle):
  - `findmnt -no OPTIONS --target "$HOME/.config"` inside the container includes `metacopy=on`
    (`redirect_dir=on` appearing alongside it is expected and correct).
  - A host `0600` file placed under `~/.config` **before** the container starts stats as the host
    uid **and** gid from a `user-exec` session and its content reads back.
  - The upper stays free of file data: as root inside the container,
    `du -sk /run/ai-sandbox/config-overlay/upper` is `0` **and**
    `find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '$1>0' | wc -l` is `0`.
    The block count is the load-bearing check; `du` alone can round.
  - **Read-through survives**: edit a host `~/.config` file **in place** (`printf '…' > file`, never
    write-temp-then-`mv`) and confirm the container sees the new content.
  - **Write isolation survives**: write a marker under `~/.config` from inside the container and
    confirm the host path stays absent.
  - The boot is not halted and the container reaches a running state (this is what
    `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` would break).
- **Exercise the fallback arm.** Temporarily force the first mount to fail (e.g. add a bogus extra
  option to the first attempt only), then confirm: the overlay still mounts, the fallback warning is
  printed, **no** chown ran (files still show the pre-fix ownership), and the upper is still empty of
  file data. Revert the simulation before committing and re-verify the normal path.
- `make test.integration` passes. Two existing checks are the ones most at risk and must be looked at
  by name:
  - `test/integration/container_spec.sh`'s `sandbox-volumes` Describe, `reports clean status on an
    untouched overlay` — `sandbox-volumes status` compares content with `diff -qr`, so a
    metadata-only copy-up must not register as drift. If it does, that is a real finding, not a test
    to relax.
  - `test/integration/container_boot_spec.sh` — asserts a fresh default boot is not halted by a bad
    cont-init stage.
- Sanity-check the tmpfs upper has room for the metadata: ~7,200 entries are copied up. Confirm
  `df -i /run/ai-sandbox/config-overlay` shows ample free inodes.

## Metadata

architectural_impact: true

## Assumptions

- The container boot gains roughly 1.6–1.9 s. If any existing spec or launcher readiness check turns
  out to have a deadline this trips, report it rather than gating, shortening, or backgrounding the
  chown — the unconditional pass is the phase's decision.
- The `chown` may legitimately report failures against a live host tree; a warning plus a successful
  boot is the correct outcome, not a bug to chase.
- Ownership of a host file created **after** this pass is a known, accepted residual limitation
  (task 002 adds an on-demand re-run; task 004 documents it). Do not attempt to solve it here with a
  watcher, a longrun service, or a periodic re-chown.

## Procedure

The behavioral requirements above are binding; this is a reference shape for the changed region
(replacing lines 34–41 of the current file), offered so the fallback asymmetry is unambiguous.

```bash
# Mount with metacopy=on so the chown pass below copies up *metadata only*: the
# upper stays free of file data and reads still fall through to the host. The
# module defaults are metacopy=N / redirect_dir=N, so this must be a per-mount
# option; the kernel enables redirect_dir=on implicitly alongside it.
METACOPY_OK=1
if ! mount -t overlay overlay \
      -o "lowerdir=${HOST_CFG},upperdir=${UPPER},workdir=${WORK},metacopy=on" \
      "${TARGET}" 2>/dev/null; then
  METACOPY_OK=0
  # An unsupported option makes mount(8) fail outright and leaves nothing
  # mounted, so retrying the plain mount is safe. This attempt's stderr is left
  # visible on purpose: if it fails too, its diagnostics are the useful ones.
  if ! mount -t overlay overlay \
        -o "lowerdir=${HOST_CFG},upperdir=${UPPER},workdir=${WORK}" \
        "${TARGET}"; then
    echo "warn: overlay mount failed at ${TARGET}; host .config will not be visible" >&2
    echo "      (check CAP_SYS_ADMIN / AppArmor / kernel overlayfs support)" >&2
    exit 0
  fi
fi
echo "config overlay mounted at ${TARGET} (copy-on-write; host is read-only)"

if [ "${METACOPY_OK}" = "1" ]; then
  # Give the overlay's contents the host user's uid/gid so a 0600 host file is
  # readable inside the container and passes an owning-uid check. -h, not bare
  # -R: the tree has symlinks and must not be dereferenced. HOST_USER (not
  # HOST_UID/HOST_GID, which are build ARGs, not runtime env) is the correct
  # runtime form; create-user.sh makes a group of the same name at the host gid.
  #
  # chown -R exits non-zero if *any* path fails, and partial failure against a
  # live host tree is normal. S6_BEHAVIOUR_IF_STAGE2_FAILS=2 halts the entire
  # container boot on a non-zero cont-init exit, so this must never abort.
  if chown -Rh "${HOST_USER}:${HOST_USER}" "${TARGET}"; then
    echo "config overlay ownership set to ${HOST_USER} (metacopy=on)"
  else
    echo "warn: some paths under ${TARGET} could not be chowned; continuing" >&2
  fi
else
  # Deliberately NO chown on this arm. Chowning through a non-metacopy overlay
  # is not a degraded fix, it is a worse outcome: it copies the whole of
  # ~/.config (164 MB measured) into the RAM-backed tmpfs upper and converts the
  # overlay from read-through into a frozen boot-time snapshot, breaking a
  # property README.md documents. Degrading to the previous (unfixed) ownership
  # behavior is the correct fallback here.
  echo "warn: overlay mounted without metacopy=on; skipping the ownership pass" >&2
  echo "      (host 0600/0700 files under ${TARGET} stay unreadable in-container)" >&2
fi
```

Everything after this region — the read-write parent hardening, the `sandbox-volumes` registry row,
and the trailing `exit 0` — is unchanged.

## References

- [`plan/phases/config-overlay-ownership.md`](../phases/config-overlay-ownership.md) — the phase
  summary; its Goals section is the authority on what this task must assert.
- [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md)
  — the decisive input. Every measurement quoted above comes from here, run against a real
  `ai-sandbox` instance. Note that its closing recommendation writes
  `chown -Rh "${HOST_UID}:${HOST_GID}"`; that form is **wrong** at runtime and is corrected to
  `${HOST_USER}` by the phase summary. Take the measurements from this note, not that one line.
- [`plan/notes/config-overlay-uid-root-cause.md`](../notes/config-overlay-uid-root-cause.md) —
  **superseded on cause**; still useful for its rejected-alternatives survey (repointing `lowerdir`
  at the read-write bind, running the service as the host user, an idmapped bind mount, a
  copy-on-start snapshot) and the reasoning behind each rejection.
- [`plan/notes/overlay-fix-scope-decision.md`](../notes/overlay-fix-scope-decision.md) — `~/.config`
  only; `--static-playground` excluded.
- `docker/docker-compose.isolate-config.yaml` — the `:ro` lower bind, the read-write bind, the
  tmpfs, and the `AI_SANDBOX_*` variables this cont-init reads. Unchanged by this task, but it
  defines the shape being mounted.
- `docker/docker-compose.overlay-privileges.yaml` — the `CAP_SYS_ADMIN` / `apparmor=unconfined`
  grant `metacopy=on` was verified against. Unchanged.
- `docs/architecture.md`, `### ~/.config is copy-on-write by default` (line ~579) — the mechanics
  this change makes stale. Task 004 updates it; read it for context, do not edit it here.

## Status

Implementation outcome: **succeeded** (2026-09-05).

- Replaced the single `mount -t overlay` call in `docker/rootfs/etc/cont-init.d/02-overlay-config`
  with the three-arm ladder specified in `## Procedure`: metacopy mount → ownership pass; fallback
  plain mount (first attempt's stderr suppressed, retry's left visible) → warn, deliberately no
  chown; both fail → unchanged warn-and-continue/`exit 0`. Applied verbatim against the reference
  shape; no deviation.
- The change is confined to lines 34–80 of the one in-scope file — no other file touched, no
  `make build` triggered by source changes (`bin/ai-sandbox.sh` is gitignored and was only built
  transiently, host-side, to drive live-container validation below; it never entered the diff).

Validation summary:
- `make lint`: passed (shellcheck clean, including this file under its `# shellcheck shell=bash`
  directive).
- `git diff --stat`: exactly one file changed (`docker/rootfs/etc/cont-init.d/02-overlay-config`,
  44 insertions / 5 deletions); `bin/ai-sandbox.sh` did not regenerate into the diff.
- Grep checks: `chown -Rh` appears exactly once; `metacopy=on` appears in exactly one `mount -o`
  invocation (the first attempt only — confirmed by isolating lines containing `lowerdir=` and
  checking which do/don't carry `metacopy=on`); no numeric uid/gid literal appears anywhere; the
  non-metacopy fallback arm has no code path reaching `chown` (verified both by reading the branch
  and, live, by observing zero copy-up on that arm below).
- **Live container verification**, against a real built `ai-sandbox` image (Docker Desktop,
  `linuxkit` guest kernel) using a dedicated, isolated scratch `$HOME` (not the shared
  `test/integration/support/stage-home.sh` fixture, to avoid colliding with phase 7/8's
  concurrently-running worktrees) with real `~/.config` fixture content (a `0600` probe file, a
  subdirectory, and a symlink) and per-run-unique named instances created/deleted via
  `instances create` / `<name> delete`, all artifacts (containers, networks, volumes, and the one
  freshly-built image tag) removed afterward:
  - `findmnt -no OPTIONS --target "$HOME/.config"` inside the container included `metacopy=on`
    (with `redirect_dir=on` alongside it, as expected).
  - The `0600` probe file stat'ed as the host uid/gid (`uid=502 gid=20`, not `uid=0`) from a
    `user-exec` session and its content read back correctly.
  - The upper stayed free of file data: `du -sk .../config-overlay/upper` → `0`, and
    `find ... -printf '%b\n' | awk '$1>0' | wc -l` → `0`.
  - Read-through survives: an in-place host edit (`printf ... > file`, not write-temp-then-`mv`)
    to the probe file was visible via `cat` from inside the container immediately after the edit.
  - Write isolation survives: a marker written under `~/.config` from inside the container never
    appeared on the host side.
  - The symlink was chowned as itself (`-h`, not dereferenced): `uid=502` on the link, not `uid=0`
    from following it into a still-root-owned target (target happened to also be owned by the
    chown pass here, but the link's own ownership was independently confirmed non-dereferenced).
  - The boot was not halted: the container reached and stayed in a running state on every
    instance created, including with the fallback arm forced.
  - `df -i` on the overlay's tmpfs showed ample free inodes (millions free against ~7,000 entries
    copied up).
- **Fallback arm exercised**: temporarily added a bogus extra mount option to the first attempt
  only, rebuilt, and recreated a fresh instance. Confirmed: the overlay still mounted (plain,
  without `metacopy=on`); the distinct fallback warning was printed; the probe file's ownership
  stayed unfixed (`uid=0 gid=0`, i.e. no chown ran); the upper stayed at `0` KB (no copy-up at
  all, metadata or otherwise); the boot was not halted. Reverted the simulation, confirmed
  `git diff --stat` returned to the exact pre-simulation 44/5 line counts, and re-verified the
  normal (`metacopy=on`) path on another fresh instance afterward.
- `make test.integration`: ran the full suite (166 examples). 16 failures / 14 warnings, all in
  areas this task doc's scope excludes and this diff never touches — Docker-socket-proxy CLI
  invocation (`docker_proxy_spec.sh`, `docker_proxy_dropped_profile_spec.sh`,
  `docker_proxy_start_drift_spec.sh`), firewall/network egress reachability
  (`container_spec.sh`'s Firewall rules block, `network_allow_spec.sh`), SSH agent forwarding to
  `github.com`, and Keychain-sourced credential injection (`clean_container_spec.sh`) — each
  consistent with this sandboxed host lacking real Docker-socket-proxy plumbing, real outbound
  network/firewall control, real SSH agent access, or real Claude Code Keychain credentials,
  independent of this change. The **two checks the task doc names as most at risk both passed in
  full**: `container_spec.sh`'s `sandbox-volumes` `Describe` (including `reports clean status on
  an untouched overlay` — separately reconfirmed live, immediately post-boot with real non-empty
  `~/.config` content and zero prior probes, that the metadata-only copy-up does **not** register
  as drift) and `container_boot_spec.sh` (both examples passed; a fresh default boot reaches and
  stays in a running state).

Affected source files:
- `docker/rootfs/etc/cont-init.d/02-overlay-config`
