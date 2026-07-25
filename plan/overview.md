# Concurrent Test Isolation

## Purpose and scope

Make `make test.integration` safely runnable (1) from inside a live Claude
Code session (this orchestrating session included) and (2) concurrently with
other running Claude/ai-sandbox sessions — without disabling the safety check
(`AI_SANDBOX_SKIP_PLUGIN_CHECK=1` / `--force`) for the normal case, and
without weakening the real-hazard protection that check exists for.

### Background

`make test.integration` (`make/60-test.integration-bash.mk`) runs
`./bin/ai-sandbox.sh detail --test-check` as a preflight. That command calls
`gather_plugin_conflicts()` (`src/plugin-conflicts.sh`), a pure `pgrep`
sweep for host-side `claude`/plugin-worker processes, with no awareness of
what the eventual test run would actually mount. It refuses to run whenever
*any* claude-like process is live on the host — which is always true when an
orchestrating Claude Code session (such as the one authoring/running this
plan) is active. The check is a proxy for the real hazard documented in
README.md's "Concurrency invariant": in `mirror` mode, ai-sandbox
bind-mounts the real host `~/.claude` (rw) and plugin dot-dirs (e.g.
`~/.claude-mem`) into the container, so a live host claude/plugin-mem
process and a live container claude/plugin-mem process could write the same
SQLite files concurrently and corrupt state. The fix is to make the check
mount-aware (skip only when this run's container genuinely will not mirror
the live session's real `~/.claude`), not to bypass or defang it.

### Success criteria

- **(a)** `make test.integration` can be run from inside a live Claude Code
  session, without `--force`/`AI_SANDBOX_SKIP_PLUGIN_CHECK=1`.
- **(b)** Multiple such runs — or a test run alongside normal interactive
  `ai-sandbox` usage — can execute concurrently without corrupting shared
  state (claude-mem, `~/.config` drift), without container-name collisions,
  and without image-cache collisions.
- **(c)** The real-hazard protection (don't let host and container both
  write live claude-mem state in `mirror` mode against the *same* identity)
  is not weakened. The fix makes test runs genuinely non-colliding with a
  live session's real state, not bypassed for it.

### Hard constraints

- macOS-first bash CLI (see `CLAUDE.md`): shellcheck must pass on every
  edited `src/`/`docker/` file (inline reason comment required for any new
  `shellcheck disable`); `src/` is edited, never `bin/ai-sandbox.sh`
  (regenerate via `make build`); `make lint`/`make test`/`make qa` gate
  changes.
- `make/*.mk` files are **generated** by `@sdlcforge/gen-make` (`Do not edit
  manually` header, trailing `# @sdlcforge/gen-make hash: ...` comment). Any
  task that must change `make/60-test.integration-bash.mk`'s behavior should
  keep the in-generated-file diff minimal — push new logic into a versioned
  helper script under `test/integration/support/` (or similar) that the
  Makefile recipe merely invokes — and flag the direct edit explicitly in
  its own commit/task report, since a future `gen-make` regeneration will
  not know about it.
- This project targets macOS host bash 3.2 in places (see existing
  `src/utils.sh` comments, e.g. `is_reserved_add_host_name()`); avoid bash
  4+-only constructs in any new host-side shell code.
- Test/validation strategy is itself part of what's being fixed: live-Docker
  integration testing is exactly the constrained resource this plan
  unblocks, so an early, small-scale validation loop (Phase 1) must prove
  the mechanism works before it's rolled out broadly (Phase 3).

### Related, already-tracked followups this plan is expected to close

(Re-verify current status via the plan's `followups.yaml` before closing —
these may have shifted since this plan was authored.)

- **nJNu** — full integration suite (`container_spec.sh` Firewall block,
  `network_allow_spec.sh`, `docker_proxy_spec.sh`) never run live because
  `--test-check` blocks it from inside the authoring session. Closed once
  Phase 1's mount-aware check + Phase 3's full-suite validation run land.
- **RUNI** — `test/integration/flow_tools_provision_spec.sh` never run live,
  same root cause as nJNu. Closed the same way.
- **Jis0** — `container_spec.sh`'s `sandbox-volumes` drift tests fail
  because they diff against the live host's real, non-pristine `~/.config`.
  Closed by Phase 1's staged-HOME fixture (guaranteed-pristine `~/.config`)
  plus Phase 3's verification that the drift assertions now pass
  meaningfully (not just "don't crash").
- **DvGv** — the docker-socket-proxy sidecar's fixed, non-project-scoped
  container name (`ai-sandbox-docker-proxy`,
  `docker/docker-compose.proxy.yaml`) collides across concurrent runs.
  Closed by Phase 2's sidecar-scoping task.

A closely related, not-explicitly-named followup — **1C2m** (`do_create()`
invoked as `do_create || exit $?` in `src/index.sh`, which under bash's `set
-e` compound-command exception suppresses errexit inside `do_create()`'s own
body, silently swallowing a real creation failure such as a container-name
conflict) — is judged in-scope for Phase 2: the new concurrency-focused
tests this plan adds need to trust `do_create()`'s own success/failure
signal, and a concurrent-creation collision is exactly the kind of failure
those tests are meant to catch.

Detailed file/line references backing every finding above are recorded in
[investigation findings](./notes/investigation-findings.md) — later tasks
should re-verify against the current checkout rather than trusting line
numbers to still match exactly, but should not need to re-derive the
findings themselves.

## Current status

No implementation has started. This plan is freshly decomposed into three
sequential-with-partial-parallelism phases (see Overview below); phase 1
must land before phase 3 (which validates against a real, from-inside-a-
live-session `make test.integration` run) can execute meaningfully. Phase 2
is largely independent of phase 1's mechanism and may be dispatched
concurrently with it once both phases' task documents exist, but phase 3
depends on both.

Baseline: current `main`, no local changes. The orchestrating session
itself is a live host claude process for the duration of this plan, which is
precisely the condition this plan's phase 1 must make survivable for test
runs.

## Overview

### Phase 1 — `test-isolation-foundation`

Makes it possible to run `make test.integration` from inside a live Claude
Code session at all, without weakening the real-hazard check. Three
coupled pieces that must land together for the mechanism to be trustworthy:
keying the image cache/build-staleness on the effective mirrored home (so a
staged-HOME test build can never silently reuse or corrupt the image cache
used by normal interactive `ai-sandbox` usage), the HOME-staging fixture
mechanism itself (an isolated, pristine `/tmp` config tree the test harness
points `HOME` at, so the container mirrors fixture state rather than the
live session's real `~/.claude`/`~/.config`), and making `detail
--test-check` mount-aware (skip the host-process block only when this
invocation's effective mirrored home is demonstrably not the live session's
real `$HOME`). A final task validates the whole mechanism end-to-end at
small scale (one or two representative specs) before phase 3's broader
rollout. See [phase summary](./phases/test-isolation-foundation.md).

### Phase 2 — `concurrent-resource-namespacing`

Independent of phase 1's HOME-staging mechanism in substance (though it
benefits from running after or alongside it): establishes a systematic,
per-run-unique sandbox-instance-naming convention (generalizing the
already-precedented named-instance pattern in
`named_instance_enter_spec.sh`/`clean_container_spec.sh`/`docker_proxy_*_spec.sh`),
fixes the docker-socket-proxy sidecar's fixed container name so concurrent
docker-capable runs don't collide (followup DvGv), and fixes the
`do_create() || exit $?` error-swallowing bug (followup 1C2m) so the new
concurrency-focused tests can trust their own failure signals. See [phase
summary](./phases/concurrent-resource-namespacing.md).

### Phase 3 — `spec-rollout-and-followup-closure`

Depends on both phase 1 and phase 2. Rolls the phase 2 naming convention out
across the remaining integration specs that still default to the shared,
unnamed instance; verifies (and where needed, fixes) the `sandbox-volumes`
drift assertions now that they run against phase 1's pristine fixture
`~/.config` (followup Jis0); and runs the full integration suite — including
`container_spec.sh`'s Firewall block, `network_allow_spec.sh`,
`docker_proxy_spec.sh`, and `flow_tools_provision_spec.sh` — live, from
inside a running Claude Code session, as the plan's own end-to-end proof of
success criteria (a) and (b). Formally retires followups nJNu, RUNI, Jis0,
and DvGv. See [phase summary](./phases/spec-rollout-and-followup-closure.md).
