# Sandbox Volumes Reown Verb

## Purpose and scope

Add an on-demand ownership re-run to the in-container `sandbox-volumes` tool, covering the residual
case that task 001's one-shot boot-time pass cannot: a host file created under `~/.config` **after**
the container booted reads back as `uid=0` and is unreadable at `0600` until the next pass.

Scope is exactly one file: `docker/rootfs/usr/local/bin/sandbox-volumes` (including its in-script
`usage()` text). No `README.md` or `docs/architecture.md` edits — task 004 owns those. No test file
edits — task 003 owns those, and it will cover this verb. No `src/` changes, so no `make build`.

There is no standard skill for this task; follow [Procedure](#procedure).

### Why this task exists at all

The phase summary leaves the choice open: *"Whether to also offer an on-demand re-run —
`sandbox-volumes` is the natural home — is a decision this phase makes; documenting the limitation
is the floor."* The decomposition decided **in**, on four grounds: a second pass over an
already-copied-up tree costs ~0.015 s; the motivating consumer (a host-side credential written or
rotated mid-session) lands squarely in the residual case; the only other remedy is recreating the
container, which is disruptive mid-session; and `sandbox-volumes` already owns the registry, the
path-resolution helper, and the `sudo` idiom this needs. Documentation of the limitation (task 004)
happens either way.

## Requirements

### Verify the premise before implementing anything

**The claim that an on-demand re-run actually fixes an after-boot-created host file is asserted in
the notes but was never measured.** [The root-cause note](../notes/config-overlay-uid-root-cause.md)
says "an on-demand re-run (a `sandbox-volumes` verb, or simply recreating the container) covers it";
[the verification note](../notes/overlay-ownership-fix-verification.md) §2 measured only that the
file reads back `uid=0` after the boot pass, not that a re-run repairs it.

So, first, in a live container built with task 001 merged:

1. Create a `0600` file on the host under `~/.config` **after** the container is up.
2. Confirm from a `user-exec` session that it stats non-host-uid and is unreadable.
3. Run `sudo chown -Rh "${HOST_USER}:${HOST_USER}" "$HOME/.config"` inside the container.
4. Confirm the file now stats as the host uid/gid and its content reads back as the mirrored host
   user.

If step 4 does not hold — the guest attribute-cache window, overlayfs's "the lower layer must not
change underneath the mount" contract, or something else defeating it — **halt and report**. Do not
ship a verb that does not fix the case it exists for; the phase's stated floor (documentation only,
task 004) then covers the gap, and task 003 drops its `reown` group.

### Verb shape

`sandbox-volumes reown [<path>]`, taking no flags in this task.

- **No `<path>`** — reown every registered volume that qualifies (see the gate below).
- **With `<path>`** — resolve it through the existing `resolve_path()` helper to a volume plus a
  relative subpath and reown only that subtree, exactly like `status`/`diff`/`sync` do. A path not
  under any registered volume dies with `resolve_path()`'s existing error; do not add a second one.

### The `metacopy=on` gate is mandatory

Refuse to chown through an overlay that is **not** mounted `metacopy=on`. This is the same asymmetry
task 001 encodes in the cont-init fallback, for the same measured reason: a chown through a
non-metacopy overlay copies file data into the upper (164 MB for `~/.config`) and converts the
overlay from read-through into a frozen snapshot. It is not a degraded fix, it is worse than doing
nothing.

The gate also is what keeps this verb away from the `playground` overlay. `06-overlay-playground` is
deliberately unchanged by this phase (`ai-sandbox` followup **`XZgW`**), so its mount carries no
`metacopy=on` and a `reown` against it is refused by construction — which is the desired outcome,
given the measured ~11 min cold / ~3.5 min warm cost and the tens of thousands of `EIO`/`ESTALE`
failures a `playground` pass produces against a live tree. Do **not** implement the gate as a
hardcoded `[ "$name" = config ]` check; the mount-option test is the correct, general rule and stays
correct if another overlay gains `metacopy=on` later.

Detect it by reading the mount options for the volume's registered container path — e.g.
`findmnt -n -o FSTYPE,OPTIONS --target "<container_path>"` or the corresponding `/proc/mounts` entry
— and require both an `overlay` filesystem type and `metacopy=on` in the option list.

Behavior when a volume does not qualify:

- With an explicit `<path>`: fail with a clear stderr message naming the volume and the reason, exit
  non-zero, run no chown.
- With no `<path>`: skip that volume with a one-line note and carry on with the qualifying ones.
  A `--static-playground` container must not have its whole `reown` invocation fail just because
  the `playground` overlay is present.

### Ownership target

Use `"${owner}:${owner}"` where `owner` is `${HOST_USER}` when set, falling back to `id -un`.

- **Compute `owner` before escalating with `sudo`.** An `id -un` evaluated on the `sudo` side yields
  `root` and would silently chown the tree to root — the exact defect this phase exists to fix.
- Numeric forms are wrong: `HOST_UID`/`HOST_GID` are Dockerfile build ARGs and are not runtime
  environment. `HOST_USER` is image `ENV`, and `create-user.sh` creates a group of the same name at
  the host gid.

### `chown -Rh`, run under `sudo`, tolerant of partial failure

- **`-h`, not bare `-R`** — the tree contains symlinks and must not be dereferenced.
- **`sudo`** — `chown` needs root, and passwordless sudo is already granted in the image;
  `cmd_sync`'s `sudo rsync` on the `--match-container` path is the existing precedent for the idiom.
- **Partial failure is normal on a live tree.** The script runs `set -euo pipefail` (line 18), so a
  bare `sudo chown -Rh …` would abort the whole run on a single unreadable path. Capture the exit
  status, print a warning to stderr naming that some paths could not be reowned, and **exit 0** — a
  partial failure must not be reported as a total failure. Only a real error (unresolvable path,
  non-qualifying volume with an explicit path, absent registry) exits non-zero.
- Print a one-line summary of what was done, in the same voice as `cmd_sync`'s existing
  `sandbox-volumes: sync …` line — naming the volume, the path, and the owner.

### Wiring and consistency

- Add the verb to the `usage()` heredoc alongside `list`/`status`/`diff`/`sync`, with a one-line
  description that mentions the after-boot residual case it addresses.
- Add the `reown)` arm to `main()`'s `case`.
- Honor the file's existing header contract: in `--no-isolate-config` mode the registry is absent and
  the tool is a no-op or a clear failure. Match `status`'s shape (`no overlay volumes (running with
  --no-isolate-config?)` on stderr, return 0) for a no-argument invocation, and `diff`/`sync`'s shape
  (`die "no overlay volumes registered"`) when a path was given.
- Follow the repo convention from `CLAUDE.md`: shellcheck must pass, and any disable carries an
  inline reason comment.

### Out of scope

- `--dry-run`, `--delete`, recursion-depth flags, or any other option on this verb.
- Any change to `06-overlay-playground`, `docker-compose.static-playground.yaml`, or the
  `--static-playground` path — followup `XZgW`.
- Any change to the boot-time pass in `02-overlay-config` (task 001).
- Any host-side `src/` verb (e.g. an `ai-sandbox reown` wrapper). The tool is reachable today via
  `ai-sandbox user-exec sandbox-volumes …`, which is the documented pattern.

## Validation

- `make lint` passes.
- `git diff --stat` shows exactly one changed file
  (`docker/rootfs/usr/local/bin/sandbox-volumes`).
- `sandbox-volumes --help` and a bare `sandbox-volumes` both list `reown`.
- Grep the final file: `chown -Rh` (never bare `-R`); no numeric uid/gid literal; the owner is
  computed outside the `sudo` invocation; no code path chowns a volume whose mount lacks
  `metacopy=on`.
- **Live container verification**, against an instance built with task 001 merged (per-run-unique
  named instance, `instances create` / `delete`, per `test/integration/static_playground_spec.sh`):
  - The premise check above passes end to end: an after-boot host `0600` file goes from
    unreadable/`uid=0` to host-owned and readable after `sandbox-volumes reown`.
  - `sandbox-volumes reown "$HOME/.config/<subdir>"` scopes the pass to that subtree.
  - `sandbox-volumes reown /etc/passwd` (or any path outside a registered volume) fails with
    `resolve_path()`'s existing error and a non-zero exit.
  - The upper stays free of file data after the re-run:
    `find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '$1>0' | wc -l` is `0`.
  - Read-through still works after the re-run (host in-place edit visible in the container) and
    container writes still stay container-local.
  - **On a `--static-playground` instance**: `sandbox-volumes reown` with no path reowns `config`,
    skips `playground` with a clear note, and exits 0; `sandbox-volumes reown "$HOME/playground"`
    fails with a clear message and a non-zero exit. In both cases confirm no chown touched the
    playground overlay — `du -sh` of `/var/lib/ai-sandbox-overlay/playground/upper` is unchanged and
    the tree's ownership is unchanged.
  - A second `reown` immediately after the first is fast (sub-second) and still exits 0.
- `make test.integration` passes unchanged (task 003 adds the new coverage; this task must not
  regress the existing `sandbox-volumes` Describe in `test/integration/container_spec.sh`, in
  particular `reports clean status on an untouched overlay`).

## Assumptions

- Task 001 has merged, so the config overlay is mounted `metacopy=on`. Against an unfixed image the
  verb correctly refuses — that is a valid intermediate state, not a bug.
- Passwordless `sudo` is available inside the container for the mirrored host user (already relied
  on by `sandbox-volumes sync --match-container`).
- A `chown` may legitimately report failures against a live host tree; a warning plus exit 0 is the
  correct outcome.

## Procedure

1. Do the [premise verification](#verify-the-premise-before-implementing-anything) first, in a live
   container. Halt and report if it does not hold.
2. Add a `_overlay_is_metacopy <container_path>` helper returning success only when the path's
   topmost mount is an `overlay` carrying `metacopy=on`.
3. Add `cmd_reown()`, following `cmd_status()`'s structure for the no-argument/one-argument split and
   `cmd_sync()`'s structure for the `sudo` invocation and the summary line.
4. Wire `reown` into `usage()` and `main()`.
5. Run the validation checklist end to end, including the `--static-playground` refusal case.

## References

- [`plan/phases/config-overlay-ownership.md`](../phases/config-overlay-ownership.md) — the phase
  summary; see its Goals bullet on the two documented non-regressions, of which the after-boot
  residual case is the one this task addresses.
- [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md)
  — §2 for the residual-limitation observation and the metacopy-versus-full-copy-up measurements;
  §4 and the closing recommendation for why the `playground` overlay must stay out.
- [`plan/notes/config-overlay-uid-root-cause.md`](../notes/config-overlay-uid-root-cause.md) — the
  "Residual limitation of this approach" section, which is where the on-demand re-run idea
  originates (as an assertion, not a measurement).
- `docker/rootfs/usr/local/bin/sandbox-volumes` — the file being changed. `load_registry()`,
  `resolve_path()`, `cmd_status()`, and `cmd_sync()` are the shapes to follow.
- `docker/rootfs/etc/cont-init.d/02-overlay-config` — task 001's boot-time pass, and the source of
  the registry rows this verb reads.
- `README.md`, "Inspecting and syncing overlay volumes: `sandbox-volumes`" (line ~165) and
  `docs/architecture.md`, `#### sandbox-volumes: inspecting and syncing overlay state` (line ~614) —
  the documentation surfaces this verb will appear in. Task 004 edits them; read for context only.

## Status

Implementation outcome: **succeeded** (2026-09-05).

- Verified the premise first, per `## Procedure` step 1, in a live `ai-sandbox` container built with
  task 001 merged (isolated scratch `$HOME`, mirror/default mode so `AI_SANDBOX_ISOLATE_CONFIG=1`):
  created a `0600` file under `~/.config` **after** boot, confirmed it stat'ed `uid=0 gid=0` and was
  unreadable (`Permission denied`) from a `user-exec` session, then ran
  `sudo chown -Rh "${HOST_USER}:${HOST_USER}" "$HOME/.config"` by hand and confirmed the file then
  stat'ed as the host uid/gid and its content read back, with the container's overlay upper staying
  at `0` bytes / `0` files with allocated blocks. Premise held; proceeded to implement.
- Added `_overlay_is_metacopy()` (a `findmnt -n --raw -o FSTYPE,OPTIONS --target` check requiring both
  `overlay` fstype and a `metacopy=on` token) and `cmd_reown()` to
  `docker/rootfs/usr/local/bin/sandbox-volumes`, following `cmd_status()`'s no-argument/one-argument
  split and `cmd_sync()`'s `sudo`/summary-line shape, plus the `usage()` entry and the `reown)` arm in
  `main()`'s case. `owner` is computed as `"${HOST_USER:-$(id -un)}"` before any `sudo` escalation.
  The explicit-path branch `die`s (via the existing `resolve_path()` error, or a metacopy-gate
  refusal) with a non-zero exit; the no-path branch skips a non-qualifying volume with a one-line
  stderr note and always returns 0; a partial `chown -Rh` failure on either branch is reported as a
  stderr warning, never a hard failure, matching `02-overlay-config`'s partial-failure contract.
  `--dry-run`/`--delete`/depth flags, `06-overlay-playground`, and any host-side `src/` verb were
  left untouched, per scope.

Validation summary:
- `make lint`: passed (`shellcheck` clean on the changed file, no new disables needed).
- `git diff --stat`: exactly one file changed (`docker/rootfs/usr/local/bin/sandbox-volumes`,
  91 insertions, 0 deletions).
- `sandbox-volumes --help` and a bare `sandbox-volumes` both list `reown [<path>]` alongside
  `list`/`status`/`diff`/`sync`.
- Grep checks: `chown -Rh` appears exactly twice (explicit-path and no-path branches), never bare
  `-R`; no numeric uid/gid literal anywhere; `owner` is computed (`HOST_USER:-$(id -un)`) before the
  `sudo chown` lines; every `chown` is gated by `_overlay_is_metacopy` first (no code path reaches a
  `chown` on a volume whose overlay lacks `metacopy=on`).
- **Live container verification**, against a freshly built image with task 001 merged (isolated
  scratch `$HOME`, per-run-unique named instances via `instances create`/`<name> delete`, all
  containers/networks/volumes/dangling images this run produced removed afterward):
  - The premise re-verification held end to end through the new verb itself: a fresh after-boot
    `0600` file went from `uid=0`/unreadable to host-owned/readable after
    `sandbox-volumes reown` (no-path form).
  - `sandbox-volumes reown "$HOME/.config/<subdir>"` (host-expanded absolute path, since
    `sandbox-volumes` does not itself expand `$HOME` in argv) scoped the pass to that subtree only,
    fixing a second independent after-boot probe file.
  - `sandbox-volumes reown /etc/passwd` failed via `resolve_path()`'s existing
    "not under any registered overlay volume" error, non-zero exit, no chown run.
  - The upper stayed free of file data after every re-run:
    `find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '$1>0' | wc -l` → `0`.
  - Read-through and write isolation both survive a `reown` pass: a host in-place edit after
    `reown` was visible via `cat` in the container, and a container-side write under the reowned
    subtree never appeared on the host.
  - On a `--static-playground` instance: `sandbox-volumes reown` with no path reowned `config`,
    printed `sandbox-volumes: reown: skipping 'playground' (... not mounted metacopy=on)` on
    stderr, and exited 0; `sandbox-volumes reown "$HOME/playground"` failed with the metacopy-gate
    message and a non-zero exit. In both cases `du -sh` of the playground overlay's upper stayed at
    the pre-run `4.0K` (directory-entry metadata only, no file-data copy-up) — the load-bearing
    proof that no chown reached the playground overlay. One caveat: a `stat`-reported uid on an
    individual playground file drifted from `0` to the host uid between checks with no `reown`
    command touching that file in between; this is consistent with the already-documented
    virtiofs/overlayfs guest attribute-cache non-determinism this phase's own research notes
    describe (`plan/notes/config-overlay-uid-root-cause.md`'s "actual mechanism" section) rather
    than anything this verb's (confirmed no-op, by the unchanged upper size) skip path did — flagged
    below for awareness, not treated as a defect in this change.
  - A second `reown` immediately after the first completed in well under a second and exited 0.
- `make test.integration`: full suite, 166 examples, 16 failures / 14 warnings / 3 skips — the same
  count and the same failing examples (Docker-socket-proxy CLI invocation, firewall/network egress
  reachability, SSH agent forwarding to `github.com`, Keychain-sourced credential injection) as task
  001's own baseline run, all pre-existing and independent of this change. The named at-risk checks
  both passed in full: `container_spec.sh`'s `sandbox-volumes` `Describe` (including `reports clean
  status on an untouched overlay`) and `container_boot_spec.sh`.

Assumptions applied: both of task doc's `## Assumptions` held as stated (task 001 is merged so the
config overlay mounts `metacopy=on`; passwordless `sudo` was available for the mirrored host user).

Flagged for the manager (not resolved here, per this task's scope):
- **Task 001's documented `status`/`diff` stale-size quirk** (a boot-chown metadata-copied-up file's
  cached overlay-side stat size stays frozen after a later host-side in-place edit, which can read
  as spurious `sandbox-volumes status`/`diff -qr` drift): this task's scope is the `reown` verb only
  (`docker/rootfs/usr/local/bin/sandbox-volumes`'s `usage()`/`main()`/new verb), not `status`/`diff`'s
  existing comparison logic, and no `README.md`/`docs/architecture.md` edits are in scope here either
  (task 004 owns those) — noted explicitly per the dispatch instructions so it isn't silently dropped;
  left for task 004 to document (and, if in scope there, for task 003's coverage to account for).
- The virtiofs/overlayfs attribute-cache non-determinism noted above (a `stat`-reported uid drifting
  on the *skipped* `playground` overlay with no chown in between) is a pre-existing platform quirk
  already covered by this phase's research notes, not a new defect; surfaced here only as a factual
  observation from live testing, not a required follow-up.

Affected source files:
- `docker/rootfs/usr/local/bin/sandbox-volumes`
