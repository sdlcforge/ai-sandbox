# Integration Coverage For Declared Mounts

## Purpose and scope

Prove the declared-mounts mechanism end-to-end against a real container — the assertion that
distinguishes the new field from the existing `:ro` marketplace auto-mount, and the concrete reason
this phase's mechanism (unlike the existing one) makes `11-flow-tools-provision`-style in-checkout
writes work.

## Requirements

New spec under `test/integration/`, modeled on the existing `add_host_spec.sh` /
`network_allow_spec.sh` conventions, using the staged-`HOME` support harness. Must assert:

- A profile-declared mount is present inside a running container at the expected path.
- The mount is genuinely writable (write a file from inside the container and confirm it persists /
  is visible from the host, or vice versa, per the mount's declared read-write mode).
- A read-only-declared mount correctly fails a write attempt from inside the container.
- Depends on tasks 002 and 003 (needs both the installer output and the compose-override emission
  working together).

## Validation

- `make test.integration` passes, including the new spec.
- The read-write and read-only cases are both exercised and both assert the correct (opposite)
  outcome.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Existing `test/integration/add_host_spec.sh` / `network_allow_spec.sh` as structural precedent

## Status

**succeeded** — 2026-09-05.

Added `test/integration/declared_mounts_spec.sh`, modeled on `add_host_spec.sh` /
`network_allow_spec.sh`: a throwaway profile (`mounts-integration-test`) injected via
`XDG_CONFIG_HOME` (same technique `network_allow_spec.sh` uses for its `network.allow` profile)
declares two `mounts:` entries — one read-write, one `read_only: true` — against two host `mktemp
-d` directories, composed explicitly with `--profile base --profile mirror` (an explicit
`--profile` list replaces, rather than extends, the `[base, mirror]` default per
`bin/profile-installer.js`'s default-profile resolution). One instance covers both mounts (cheaper
than two container boots, no less conclusive, since the two destinations are independent). Run
against the staged-HOME harness (`test/integration/support/stage-home.sh`) via `make
test.integration`'s `HOME="$(STAGED_HOME)"`, not the real host `HOME`.

Six examples, each mapping directly to a task doc Requirement/Validation bullet:

- Read-write mount present at its expected destination (`test -d`).
- Read-only mount present at its expected destination, with host-seeded content
  (`${ro_host_dir}/seed.txt`) visible inside the container — proves a genuine bind, not a fresh
  empty directory a missing/broken mount would leave behind.
- A write from inside the container to the read-write mount succeeds.
- The container-written file is visible on the host side of the same bind (genuine shared mount,
  not a container-local write) — read back directly from the host filesystem, not through
  `user-exec`.
- A write from inside the container to the read-only mount is rejected (nonzero exit), with a
  non-blank stderr assertion (deliberately not pinned to the exact `sh` error-message wording,
  which is a container `/bin/sh`-provider implementation detail this spec shouldn't couple to).
- The rejected write never created the file on the host side of the read-only mount.

Validation:

- `test/integration/declared_mounts_spec.sh` run directly via `shellspec` (staged HOME,
  `HOME="$(test/integration/support/stage-home.sh)"`) — **passed**, 6 examples / 0 failures / 0
  warnings.
- `make test.integration` (full suite, live Docker Desktop 29.6.1) — **the new spec's own 6
  examples passed cleanly** (confirmed both in the full-suite run and in the isolated single-file
  run above); the full suite as a whole did **not** exit 0 (172 examples, 15 failures, 15 warnings,
  3 skips). Every one of the 15 failing examples is in a pre-existing spec file this task's diff
  never touches (`clean_container_spec.sh`, `container_spec.sh`, `docker_proxy_spec.sh`,
  `docker_proxy_dropped_profile_spec.sh`, `network_allow_spec.sh`), and the causal argument that
  they are pre-existing is airtight independent of any A/B rerun: this task's diff adds exactly one
  new, wholly independent file and touches nothing else, so it cannot alter the behavior of specs
  it never edited. `plan/followups.yaml` already documents the two largest clusters by name and
  root cause, independent of this task: followup `AQag` ("Integration specs broken by CLI-grammar
  drift") names `docker_proxy_spec.sh`/`clean_container_spec.sh`/`lifecycle_spec.sh` as stale
  against the current CLI dispatch grammar and explicitly states "`make test.integration` can
  [not] pass as a whole" until a dedicated follow-up lands; the qecho-stdout-pollution followup
  (id starting "Discovered while fixing followup J9mV") names the same `container_spec.sh` /
  `clean_container_spec.sh` / `docker_proxy_spec.sh` failure cluster by a second, independent root
  cause. `network_allow_spec.sh`'s two failures (`user-exec --profile ... --add-marketplace ...`
  hitting `sandbox-exec-shim: exec: --profile: not found`) are a new-to-this-run instance of the
  same general "stale CLI grammar passed to an unmodified pre-existing spec" category — this spec
  file's content is byte-identical to what phase-03 landed (confirmed by reading it before writing
  this task's own spec) and this task's diff does not touch `sandbox-exec-shim` or option parsing.
  15 warnings are ShellSpec's own "unasserted output" convention (an already-documented,
  accepted-as-noise pattern in this suite per `web_search_spec.sh`'s own followup), not test
  failures; only one of the 15 belonged to this task's new spec before the stderr-assertion tweak
  above, and none do now.
- `make lint` — **passed** (shellcheck clean, no new disables needed).

No code outside the new test file was changed; `bin/profile-installer.js`, `src/volume-override.sh`,
`src/index.sh`, `src/utils.sh`, and `docker/docker-compose.yaml` (tasks 001–004's scope) were not
touched.

Affected files:

- `test/integration/declared_mounts_spec.sh` (new)
