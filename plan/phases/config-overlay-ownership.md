# Config Overlay Ownership

## Purpose and scope

Phase 9 of the federated `flow-claude-ai-sandbox` plan. It makes the default copy-on-write
`~/.config` overlay present the invoking host user's uid and gid, so that a host file at mode
`0600` is both **readable** inside the container by the mirrored host user and **passes an
owning-uid check** — neither of which is true today. The blast radius is wider than the motivating
case: every host `~/.config` file at `0600`/`0700` is currently unreadable inside the container,
including a personal-tier config and `flow-claude`'s own multi-account store, not just
`flow-mcp`'s relay credentials.

Scope is **`~/.config`'s overlay only**. `--static-playground`'s identically-defective
`~/playground` overlay is explicitly excluded, per
[the overlay-fix scope decision](../notes/overlay-fix-scope-decision.md), and is now tracked as
`ai-sandbox` followup **`XZgW`** — which already carries the measured cold/warm cost, the
`ESTALE`/`EIO` evidence, and the recommended future shape. Cite that followup; do not re-derive
its numbers or re-litigate the exclusion.

### The root cause, corrected

[The overlay-ownership fix verification](../notes/overlay-ownership-fix-verification.md) — run
against a **real `ai-sandbox` instance** rather than an ad-hoc `ubuntu:24.04` probe — corrects the
mechanism that both earlier notes stated, including
[this plan's own root-cause note](../notes/config-overlay-uid-root-cause.md). The correction
changes what this phase must assert, so it is stated here rather than left in the notes:

- Docker Desktop's virtiofs does **not** transmit the host's numeric owner, and does **not** squash
  to the container's `Config.User`. It presents a host-owned file as owned by **the uid/gid of the
  process making the request**. The guest's attribute cache then makes the first requester's answer
  sticky for other users of that inode for a while, which is what produced the two prior notes'
  contradictory readings.
- The overlay is deterministic where a raw bind is racy because **overlayfs resolves its lower
  layer under the credentials of the process that mounted the overlay** (`ovl_override_creds()`) —
  and `02-overlay-config` mounts as root. That, not `:ro` and not `Config.User`, is the
  discriminator.
- Therefore **`~/.claude` and the default read-write `~/playground` bind need no fix.** A `0600`
  host file reached through either presents `uid=502` to the host user's own process and is
  readable, 10/10, so `flow-mcp`'s owning-UID gate already passes there today. This closes the
  "unresolved discrepancy" the prior note raised, in favour of the `flow` note's reading, and it
  narrows the phase to the overlay alone.

The prior note's *remedy* — `metacopy=on` plus a post-mount `chown` — survives the correction
unchanged and is reconfirmed on the real image. Only the explanation of why it is needed changes.

## Goals

- **A `0600` host file under `~/.config`, owned by the host user, reads back inside the container
  with the host's uid/gid and is readable by the mirrored host user.** Stated behaviorally on
  purpose: the mechanism explanation has now been wrong twice, so the acceptance criterion must not
  depend on it. Verified through the metacopy overlay for both a synthetic `0600` probe and real
  fixtures (`gcloud/application_default_credentials.json`, `gcloud/access_tokens.db`).
- **Implement it as `metacopy=on` on the mount plus `chown -Rh` through it**, in
  `docker/rootfs/etc/cont-init.d/02-overlay-config` only. Four concrete details, each measured:
  - **`metacopy=on` must be a per-mount option.** The module defaults are `metacopy=N` and
    `redirect_dir=N` (`/sys/module/overlay/parameters/…`); the kernel silently enables
    `redirect_dir=on` alongside it. Accepted on the real image under its actual
    `CAP_SYS_ADMIN` + `apparmor=unconfined` grant, `Privileged=false`.
  - **`metacopy=on` is load-bearing for read-through, not merely for RAM.** The non-metacopy
    control copies file *data* up, converting `~/.config` from a read-through overlay into a
    boot-time snapshot: after a host in-place edit, the full-copy-up overlay still served the stale
    original while the metacopy overlay served the new content. It also pulled 164 MB into the
    RAM-backed tmpfs upper, versus a **zero-byte** upper (`du -sk` → `0`, zero files with allocated
    blocks) with `metacopy=on`.
  - **`-h`, not bare `-R`.** The tree contains symlinks; `chown -Rh` must not dereference them.
  - **Use `${HOST_USER}`, not numeric ids.** `HOST_UID`/`HOST_GID` are Dockerfile build ARGs and
    are *not* runtime environment in the container; `HOST_USER`/`HOST_HOME` are baked as image
    `ENV`. The script's existing line 32 already uses `chown "${HOST_USER}:${HOST_USER}"`, and
    `create-user.sh` creates a group of the same name at the host gid, so that form resolves
    correctly. The research note's `502:20` is descriptive, not the shape to copy.
- **Cost is small enough to run unconditionally at boot.** ~1.58 s warm / ~1.85 s cold over a
  162 MB, 6,248-file `~/.config`, and ~0.015 s on a second pass. No conditioning, gating, or
  size heuristic is needed. (The non-metacopy control took 6.8 s *and* broke read-through, so it is
  not merely a slower equivalent.)
- **Fail soft, and be careful about what "fail" means here.** `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`
  makes any non-zero `cont-init.d` exit halt the whole container boot for every user, so:
  - **`chown -R` exits non-zero when *any* path fails**, and against a live host tree partial
    failure is normal rather than exceptional. Its non-zero exit must be treated as non-fatal —
    warn and continue, never abort the stage.
  - **A retry-without-`metacopy` ladder is required**, because the option's support cannot be
    assumed. An unsupported option makes `mount(8)` fail outright with exit 32 ("wrong fs type, bad
    option, bad superblock") and leaves nothing mounted — a clean, detectable condition that the
    script's existing warn-and-continue branch already anticipates.
  - **The fallback arm must not blindly run the `chown` anyway.** Chowning through a *non*-metacopy
    overlay is not a degraded fix, it is an actively worse outcome: 164 MB of file data into a
    tmpfs upper and a silent conversion of `~/.config` into a frozen boot-time snapshot, breaking a
    property `README.md` documents. Degrading to today's behavior with a warning is the correct
    fallback, and stating that explicitly is part of this phase's job.
- **Preserve both properties the overlay exists for**, re-verified after the change: container
  writes under `~/.config` stay container-local and never reach the host, and read-through of host
  content for files the container has not written keeps working.
- **Document two known behaviors as non-regressions rather than fixing them.** Both are real and
  both will look like this phase's bugs if left unstated:
  - **A host file created *after* the chown pass reads back `uid=0`** and is unreadable at `0600`,
    until the next pass (container recreate, or an on-demand re-run). This is inherent to a
    one-shot boot-time pass. Whether to also offer an on-demand re-run — `sandbox-volumes` is the
    natural home — is a decision this phase makes; documenting the limitation is the floor.
  - **A host-side *atomic rename-replace* write makes the file vanish inside the container**
    (`No such file or directory`) rather than reading through. This reproduces with **no `chown`
    and no `metacopy` at all**, on today's shipping configuration, so it is a pre-existing
    consequence of overlayfs's "the lower layer must not change underneath the mount" contract and
    is not introduced here. Document it; do not attempt to fix it in this phase.
  - A third, narrower caveat worth one line: an inode a root process resolved moments earlier can
    read back as `uid=0` for the duration of the guest attribute-cache window. Documentation, not
    engineering.
- **Correct the record.** `docs/architecture.md`'s `~/.config` copy-on-write section (line ~579)
  and its `sandbox-volumes` material describe the overlay's mechanics in detail and will be wrong
  once this lands; the `~/playground` section (line ~648) needs a statement that the same ownership
  defect remains unfixed there. `README.md`'s config-isolation section needs the same treatment.

## Inputs

- [Overlay ownership fix verification](../notes/overlay-ownership-fix-verification.md) — the
  decisive input. Supersedes both prior notes on *mechanism*, confirms the remedy, supplies every
  measurement quoted above, and establishes the `~/.claude` / `~/playground` non-issue.
- [Overlay fix scope decision](../notes/overlay-fix-scope-decision.md) — `~/.config` only;
  `--static-playground` excluded and tracked as followup `XZgW`.
- [Config overlay uid root cause](../notes/config-overlay-uid-root-cause.md) — **superseded on
  cause**, still useful for its rejected-alternatives survey (repointing `lowerdir` at the
  read-write bind, running the service as the host user, an idmapped bind mount, a copy-on-start
  snapshot) and for the reasoning behind each rejection. Read it for the alternatives, not for the
  mechanism.
- `docker/rootfs/etc/cont-init.d/02-overlay-config` — the only file whose behavior changes: its
  `mount -t overlay` call (lines 34–40), its warn-and-continue failure path, its existing
  `chown "${HOST_USER}:${HOST_USER}"` of the upper and target (line 32), and its idempotent
  `sandbox-volumes` registry row.
- `docker/docker-compose.isolate-config.yaml` — the `:ro` lower bind, the read-write bind at
  `/var/lib/ai-sandbox-rw/config`, the tmpfs, and the `AI_SANDBOX_*` variables the cont-init reads.
  Unchanged by this phase, but it defines the shape being mounted.
- `docker/docker-compose.overlay-privileges.yaml` — the `CAP_SYS_ADMIN` / `apparmor=unconfined`
  grant `metacopy=on` was verified against. Unchanged.
- `docker/rootfs/usr/local/bin/sandbox-volumes` — the overlay-inspection tool, the candidate home
  for an on-demand re-run covering the after-boot residual case.
- `docker/rootfs/etc/cont-init.d/06-overlay-playground` and
  `docker/docker-compose.static-playground.yaml` — read only far enough to write the
  "same defect, unfixed here, see followup `XZgW`" documentation. **No code change.**
- The empirical symptom record: `flow-profile-container-verification.md` §4 in the `flow` plan
  worktree — accurate on symptoms, blast radius, and (as it turns out) on the `~/.claude` reading
  the later note vindicated.
- Independent of phases 5, 6, 7, and 8.

## Outputs

- A `~/.config` overlay whose contents carry the host uid/gid: `metacopy=on` on the mount, a
  `chown -Rh "${HOST_USER}:${HOST_USER}"` pass through it, a retry-without-`metacopy` fallback that
  degrades to today's behavior rather than chowning a full-copy-up overlay, and non-fatal handling
  of a partial-failure `chown` exit.
- Whatever coverage of the after-boot residual case the phase decides on — an on-demand re-run, or
  documentation of the limitation, or both.
- Updated `docs/architecture.md` (the `~/.config` copy-on-write section; a note on the `~/playground`
  section that the same defect is unfixed there, citing followup `XZgW`) and `README.md`'s
  config-isolation section, both stating the two documented non-regressions.
- Integration coverage asserting the behavioral goal directly: a `0600` host fixture file under
  `~/.config`, stat'ed and read from inside the container as the mirrored host user. Worth pairing
  with an assertion that the upper layer stays free of copied-up file data, since a silent loss of
  `metacopy=on` would otherwise pass the ownership check while regressing read-through and RAM.
- **For the `flow` side:** `flow-mcp`'s relay-credential contract (regular file, owned by the
  invoking UID, mode exactly `0600`) is satisfiable from inside an `ai-sandbox` container without
  relaxing the contract — under `~/.config` once this phase lands, and under `~/.claude` /
  `~/playground` already today, which is new information. `flow-claude`'s
  `~/.config/flow-claude/config.json` multi-account store likewise becomes reachable. Both are
  currently listed as unsolved external dependencies on the `flow` side and can be struck. Note the
  caveat that `--static-playground` (opt-in, off by default) does **not** get this fix.
