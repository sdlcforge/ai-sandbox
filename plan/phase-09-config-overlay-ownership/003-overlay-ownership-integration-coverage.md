# Overlay Ownership Integration Coverage

## Purpose and scope

Add integration coverage asserting this phase's behavioral goal directly: **a `0600` host file under
`~/.config`, owned by the host user, stats with the host's uid/gid inside the container and is
readable by the mirrored host user.** Pair it with guard assertions that the overlay is still
`metacopy=on` and its upper still holds no copied-up file data, so a silent loss of `metacopy=on`
cannot pass the ownership check while regressing read-through and RAM.

Scope is one new file, `test/integration/config_overlay_ownership_spec.sh`. No production code
changes. No edits to `test/integration/container_spec.sh` (see below).

The acceptance criterion is stated **behaviorally on purpose**: the mechanism explanation for this
defect has now been wrong three times, so the test must not depend on it. Assert what a caller
observes; use the mechanism assertions only as the anti-silent-regression guard they are.

There is no standard skill for this task; follow [Procedure](#procedure).

### Why a new spec file rather than `container_spec.sh`

Two reasons, both structural:

- **Fixture ordering.** `container_spec.sh` boots its shared instance from a `BeforeAll` declared in
  the top-level `Describe` body (line ~64). ShellSpec runs `BeforeAll` hooks in declaration order, so
  a host fixture created in any nested `Describe`'s `BeforeAll` is created *after* the container has
  booted — which lands in the after-boot residual case, not the boot-pass case this task must
  assert. The fixture must exist on the host **before** `instances create` runs.
- **An existing ordering contract.** That file's `sandbox-volumes` Describe carries a documented
  "runs first on purpose" requirement (the untouched-upper `status` check). Adding another Describe
  that dirties the overlay puts it at risk.

`test/integration/static_playground_spec.sh` is the model to follow: a dedicated, per-run-unique
named instance with its own `instances create` / `delete` lifecycle, host probe cleanup before and
after, and a bounded readiness poll.

## Requirements

### Host fixtures, created before the instance

Create these on the host in a `BeforeAll` declared **before** the create-instance `BeforeAll`, under
a disposable probe subdirectory of `$HOME/.config` that this spec fully owns:

- a regular file at mode `0600` with known content — the primary fixture;
- a directory at mode `0700` containing a readable file — the phase's blast radius covers `0700` as
  well as `0600`;
- a symlink pointing at the `0600` file — used to assert `chown -Rh` did not dereference it.

Clean the probe directory up on the host both **before** and **after** the run, per
`static_playground_spec.sh`'s `cleanup_host_write_probe` precedent.

Note that under `make test.integration`, `$HOME` is the staged home built by
`test/integration/support/stage-home.sh`, which deliberately does **not** pre-create `.config`;
Docker auto-creates it empty at compose-up time. Creating the probe directory here is therefore what
puts any content in the overlay's lower layer at all — which makes these fixtures the clean,
collision-free case rather than a probe against a live user config tree.

### Wait on the ownership, not just the mount

`docker compose up -d` returns before the cont-init stages have finished, and `findmnt` reports
`overlay` as soon as the mount lands — which is strictly **before** the `chown` pass completes.
A readiness poll on the mount alone would let every ownership assertion race.

Poll instead until the `0600` fixture stats as the host uid from inside the container, bounded at 15
attempts with a 1 s sleep (the convention in `static_playground_spec.sh`'s
`wait_for_playground_overlay()` and `flow_tools_provision_spec.sh`'s `wait_for_marker_lines()`), and
fail with a diagnostic message naming the last-observed uid if it never happens.

### Behavioral assertions

All run as the **mirrored host user**, through the `user-exec` path:

- the `0600` fixture stats with the host's uid **and** gid;
- its content reads back correctly — this is the assertion that would have caught the original
  defect, and the one that must not be dropped in favor of a `stat` check alone;
- the `0700` directory is traversable and its contained file is readable;
- the symlink is still a symlink and still points at the same target (asserts `-h`, not bare `-R`).

### Mechanism-guard assertions

These exist solely so that a silent loss of `metacopy=on` fails loudly instead of passing the
ownership check while regressing read-through and RAM:

- `findmnt -n -o OPTIONS --target "$HOME/.config"` includes `metacopy=on` (`redirect_dir=on`
  appearing alongside is expected and must not be asserted against);
- the overlay upper holds no copied-up file data. Run this through the **root** exec path
  (`/run/ai-sandbox/config-overlay/upper` is root-owned):
  `find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '$1>0' | wc -l` is `0`.
  Use the allocated-block count as the load-bearing check; a `du -sk … == 0` assertion may be added
  alongside but must not be the only one, since `du` rounds.

### Preserved-property assertions

- **Read-through.** Edit the host fixture **in place** (`printf '…' > file`), then assert the
  container sees the new content. Do **not** use a write-temp-then-`mv` atomic replace: a host-side
  atomic rename-replace makes the file vanish inside the container (`No such file or directory`),
  which reproduces with no `chown` and no `metacopy` on today's shipping configuration and is
  documented as a pre-existing non-regression by task 004. A test written with `mv` would fail for a
  reason that has nothing to do with this phase.
- **Write isolation.** Write a marker under `~/.config` from inside the container and assert the
  corresponding host path stays absent.

### `reown` coverage

Covering task 002's verb, in the same file (it needs a fixture created *after* boot, which fits this
file's lifecycle naturally):

- create a `0600` host file under the probe directory **after** the container is up, and assert it
  stats as a non-host uid and is unreadable from a `user-exec` session — this pins the documented
  residual limitation as an asserted, intentional behavior rather than an accident;
- run `sandbox-volumes reown` through `user-exec`, then assert the same file now stats as the host
  uid/gid and its content reads back;
- assert `sandbox-volumes --help` lists `reown`;
- assert the upper still holds no copied-up file data after the re-run.

If task 002 halted on its premise check and did not ship the verb, omit this group entirely and say
so in the task report — do not invent a substitute.

### Conventions to follow

- `# shellcheck shell=bash` header; `Describe '…' integration` tag so the suite's integration
  filtering works.
- Per-run-unique instance name via `unique_instance_name` (`static_playground_spec.sh` calls it
  without an explicit `Include`; `.shellspec` sets `--helperdir test --require spec_helper`). If it
  turns out not to resolve at runtime, follow `container_spec.sh`'s explicit
  `Include "$PWD/test/integration/support/unique-instance-name.sh"` workaround rather than
  hardcoding a name.
- `instances create <name> --quiet` to create (a per-instance `start` is rejected for a name that
  does not already resolve), `<name> delete --quiet` to tear down, with the create's stderr captured
  to a log file and dumped on failure.
- **`</dev/null` on every bare `user_exec`/`root_exec` call made outside a `When`.** ShellSpec's
  executor reads test code from a pipe on stdin and `docker compose exec` inherits and consumes it,
  truncating subsequent tests — see `container_spec.sh`'s comment at line ~115.
- Single-quote command strings sent into the container so `$HOME` expands container-side, and add the
  `# shellcheck disable=SC2016` header comment the sibling specs carry for exactly this reason.

## Validation

- `shellspec test/integration/config_overlay_ownership_spec.sh` passes on its own.
- `make lint` passes (`shellcheck` covers `test/`).
- `make test.integration` passes as a whole, and the report at `qa/integration-shell-test.txt` shows
  the new spec's examples actually ran — the suite is glob-discovered
  (`--pattern '*_spec.sh'`, `--default-path test`) but confirm rather than assume.
- Teardown is clean: after the run, `docker ps -a`, `docker volume ls`, and `docker network ls` show
  no leftover instance, sidecar, network, or volume for the spec's instance name, and the host probe
  directory under `$HOME/.config` is gone.
- **Confirm the test is not vacuous.** Point it at an image built without task 001's change (revert
  `metacopy=on` and the `chown` locally, rebuild, run the spec) and confirm the ownership assertions
  **fail**. Restore before committing. This phase's entire history is of assertions that passed for
  the wrong reason; a test that cannot fail against the unfixed build is worth nothing here.
- The existing `test/integration/container_spec.sh` is unmodified (`git diff --stat` shows only the
  one new file) and still passes.

## Assumptions

- Tasks 001 and 002 have merged.
- Adding a spec file adds a container boot to the integration suite's wall-clock cost. That is
  accepted; `static_playground_spec.sh` sets the precedent for a dedicated per-file instance.
- The boot now takes ~1.6–1.9 s longer than before task 001. If the create step's own readiness
  handling turns out to be marginal, report it rather than padding sleeps.

## Procedure

1. Read `test/integration/static_playground_spec.sh` end to end — its lifecycle, poll helper, probe
   cleanup, and comment style are the template.
2. Read `test/integration/container_spec.sh`'s `Config isolation (default)` Describe (line ~431) for
   the write-isolation assertion shape, and its `sandbox-volumes` Describe (line ~67) for the
   `</dev/null` hazard and the host-path-versus-container-path distinction.
3. Write the new spec: fixtures → instance → ownership poll → behavioral assertions → mechanism
   guards → preserved properties → `reown`.
4. Run the full validation checklist, including the deliberately-vacuous check.

## References

- [`plan/phases/config-overlay-ownership.md`](../phases/config-overlay-ownership.md) — the phase
  summary. Its Outputs section states this coverage requirement, including the upper-layer pairing.
- [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md)
  — §2's correctness block is effectively this spec's assertion list, run by hand: the `0600` probe,
  the real `gcloud` fixtures, read-through after a host in-place edit, container-write isolation, and
  the after-the-pass residual case.
- `plan/phase-09-config-overlay-ownership/001-metacopy-overlay-ownership.md` — the behavior under
  test.
- `plan/phase-09-config-overlay-ownership/002-sandbox-volumes-reown-verb.md` — the `reown` contract.
- `test/integration/static_playground_spec.sh` — the structural model.
- `test/integration/container_spec.sh` — the existing config-isolation and `sandbox-volumes`
  coverage this must not duplicate or disturb.
- `test/integration/support/stage-home.sh` — why `$HOME/.config` is empty under
  `make test.integration` and what that means for the fixtures.

## Status

Implementation outcome: **succeeded** (2026-09-05).

- Added `test/integration/config_overlay_ownership_spec.sh` (one new file, 248 lines; no production
  code changes; `test/integration/container_spec.sh` untouched). Follows `static_playground_spec.sh`'s
  structural model: a dedicated, per-run-unique named instance (`unique_instance_name`), its own
  `instances create`/`delete` lifecycle, host probe cleanup before and after, and a bounded 15×1s
  readiness poll — generalized from "topmost mount is overlay" to "the fixture stats as the host
  uid", since the ownership pass finishes strictly after the mount lands.
- Host fixtures (a `0600` file, a `0700` directory with a readable file inside, and a symlink to the
  `0600` file) are created under a disposable `$HOME/.config` probe subdirectory in a `BeforeAll`
  that runs before the create-instance `BeforeAll`, per the ordering requirement.
- Four `Describe` groups, in the required order: behavioral assertions (stat uid/gid, content
  read-back, `0700` traversal, un-dereferenced symlink) → mechanism guards (`metacopy=on` in
  `findmnt` OPTIONS; the overlay upper's allocated-block count is `0`, with a secondary `du -sk`
  check) → preserved properties (host in-place edit read through; container write stays
  container-local, with the write-isolation marker removed immediately after the isolation check so
  it doesn't linger as a genuine block-allocated file and contaminate the reown group's later
  "upper still holds no copied-up file data" check) → `reown` coverage (task 002 shipped the verb, so
  this group runs: a post-boot `0600` file pins the documented residual limitation — non-host uid,
  unreadable — `sandbox-volumes --help` lists `reown`, `sandbox-volumes reown` repairs both the stat
  and the content read-back, and the upper stays free of file data afterward).
- `chown -Rh` through a *non*-metacopy overlay (task 002's gate) means a `reown` invocation against an
  unfixed image would refuse rather than fix — this is exactly what the deliberately-vacuous check
  below exercises and confirms.

Validation summary:
- `shellspec test/integration/config_overlay_ownership_spec.sh` passes on its own: 16 examples,
  0 failures (re-confirmed on a second standalone run after the deliberately-vacuous check below,
  to rule out a one-off pass).
- `make lint`: passed (`shellcheck` clean on the new file under its `# shellcheck shell=bash`
  header, no new disables needed beyond the file-level `SC2016` the sibling specs already carry).
- `git diff --stat` / `git status --porcelain`: exactly one new, untracked file
  (`test/integration/config_overlay_ownership_spec.sh`); `test/integration/container_spec.sh` and
  every other tracked file are unmodified; `bin/ai-sandbox.sh` did not regenerate into the diff.
- `make test.integration`: full suite, 182 examples (166 baseline + this file's 16), 15 failures /
  14 warnings / 3 skips — one fewer failure than task 001/002's own documented 16-failure baseline
  (environmental flake in this sandboxed host's network/Docker-socket-proxy/SSH/Keychain-dependent
  specs, not attributable to this change), and confirmed by name that the pre-existing failures are
  the same categories task 001/002 already documented (Docker-socket-proxy CLI, firewall/network
  egress reachability, SSH agent forwarding, Keychain-sourced credential injection). Confirmed the
  new spec's 16 examples actually ran (not just glob-discovered): the example count is exactly
  166 + 16, and the report (`qa/integration-shell-test.txt`) contains this run's
  `sandbox-volumes: reown config (…/.config) -> owner zane` line and the
  `ai-sandbox-overlay-ownership-<pid>-<n>_firewall-handshake` volume-teardown line unique to this
  spec's per-run instance name.
- Teardown is clean after every run performed during this task (the passing runs, the vacuous-check
  failing run, and the full-suite run): `docker ps -a`, `docker volume ls`, and `docker network ls`
  show no leftover `overlay-ownership`-named instance, sidecar, network, or volume, and
  `$HOME/.config` has no leftover probe directory.
- **Deliberately-vacuous check**: reverted `docker/rootfs/etc/cont-init.d/02-overlay-config` to its
  pre-task-001 content (no `metacopy=on`, no unconditional `chown -Rh` pass — retrieved via
  `git show <pre-001-commit>:docker/rootfs/etc/cont-init.d/02-overlay-config`), rebuilt the image, and
  ran the new spec alone twice. First run: 6 of 16 examples failed (content read-back, `0700`
  traversal, the `metacopy=on` guard, read-through-after-edit, and both post-`reown` repair
  assertions) — the readiness poll itself happened to observe a stray host-uid match on the `stat`
  check due to the already-documented virtiofs/overlayfs guest attribute-cache non-determinism (task
  002's own flagged quirk), which is why that one assertion did not fail on this run. Second run: all
  16 examples failed, via a clean `BeforeAll` hook failure (`wait_for_config_overlay_ownership` timed
  out after 15 attempts, never observing the host uid — the expected, deterministic failure mode
  against a genuinely unfixed image) that ShellSpec correctly cascades to every example as "failure
  due to a preceding hook error". Both runs conclusively demonstrate the spec is not vacuous — it
  fails against the unfixed build, for the reasons the fix addresses. Reverted the simulation
  (`git checkout -- docker/rootfs/etc/cont-init.d/02-overlay-config`, confirmed byte-identical to the
  pre-simulation content via `diff`), rebuilt, and re-ran the spec once more on the restored (fixed)
  image: 16 examples, 0 failures, clean teardown.

Assumptions applied: tasks 001 and 002 have merged (confirmed via `git log` and by reading both
tasks' own `## Status` sections in this worktree) and task 002 did ship the `reown` verb (it did not
halt on its premise check), so the `reown` coverage group was included rather than omitted.

Flagged for the manager / for task 004 (per the dispatch instructions' existing hand-off chain):
- **Task 001/002's documented `status`/`diff` stale-size quirk** (a boot-chown metadata-copied-up
  file's cached overlay-side stat size stays frozen after a later host-side in-place edit, which can
  read as spurious `sandbox-volumes status`/`diff -qr` drift) is **not naturally exercised by this
  spec**: this file deliberately never calls `sandbox-volumes status`/`diff` (that coverage already
  lives in `container_spec.sh`'s `sandbox-volumes` `Describe`, which this task must not duplicate or
  disturb), and the read-through assertion here checks `cat` content only, never a `stat`-reported
  size. No regression-avoiding test was added for it here because it is out of this task's
  file-scope (one new spec file, asserting this phase's own behavioral goal) and the existing
  `sandbox-volumes` coverage this task must not touch is the file that would exercise it. Left for
  task 004 to document, as task 002 already flagged.
- The virtiofs/overlayfs guest attribute-cache non-determinism task 002 also flagged (a `stat`-reported
  uid that can read one way or another depending on which process resolved a given inode's virtiofs
  attributes first, and for how long the cache entry is sticky) is a pre-existing platform quirk, not
  a defect in this task's own coverage — it is exactly why the deliberately-vacuous check's first run
  showed 6 (not 16) failures while the second run showed all 16; both runs still independently
  confirm the spec is not vacuous. Surfaced here as a factual observation from live testing, not a
  required follow-up beyond what task 002 already flagged.

Affected source files:
- `test/integration/config_overlay_ownership_spec.sh` (new)
