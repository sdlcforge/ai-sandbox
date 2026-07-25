# Phase: Test Isolation Foundation

## Goals

Make it possible to run `make test.integration` from inside a live Claude
Code session at all — success criterion (a) — without weakening the real
`start`/`enter`/`up` concurrency-invariant check (criterion (c)). This is
the foundation phase: nothing in phase 2 or phase 3 can be meaningfully
validated with a real `make test.integration` invocation until it lands,
since the orchestrating session authoring/running this plan is itself a
live host `claude` process for the whole duration.

Three pieces must land together, in this order within the phase, because
each is a prerequisite for safely validating the next:

1. **Image tagging/build-staleness keyed on the effective mirrored home.**
   Today's image tag (`ai-sandbox:profile-<hash>`) and
   `is_build_stale()`/`profile_image_suffix()` (`src/utils.sh`) never
   account for `HOST_HOME`, even though `docker/Dockerfile.base` bakes the
   build-time `HOST_HOME` into the image's own Linux user (`useradd -d
   "$HOST_HOME"`, `docker/scripts/create-user.sh`) and `WORKDIR`. Without a
   fix here, the very first staged-HOME test build in this phase's own
   validation task would either corrupt or be corrupted by the image cache
   normal interactive `ai-sandbox` usage relies on. This must land first.
2. **The HOME-staging fixture mechanism.** An isolated, pristine directory
   tree under `/tmp` (or the project's scratch convention) that a test run
   points `HOME` at instead of the real host `$HOME`, so the container
   mirrors fixture state rather than live host state. Per [investigation
   finding 2](../notes/investigation-findings.md#2-mount-wiring-already-keys-off-hosthome-derived-dynamically-from-home),
   most host-side lookups already follow `$HOME`/`HOST_HOME` dynamically —
   this task is about assembling the *right fixture content*
   (`.claude.json`, an empty correctly-owned `playground/`, and critically
   **not** a copy of live, mutable plugin-worker state such as
   `~/.claude-mem`) and wiring `make test.integration`'s recipe (via a
   helper script, not extensive inline edits to the generated `.mk`
   fragment) to export the staged `HOME` for both the `--test-check`
   preflight and the `shellspec` run itself.
3. **Mount-aware `--test-check`.** Per [investigation finding
   1](../notes/investigation-findings.md#1-test-check-is-unconditional-and-mount-blind),
   the fix is scoped specifically to the `STATUS_TEST_CHECK` branch of
   `src/status.sh:do_status()` — a code path already distinct from
   `check_host_plugin_conflicts()`, which continues to gate real
   `start`/`enter`/`up` unchanged. Skip the host-process block only when
   this invocation's effective `$HOME` is demonstrably not the live
   session's real system home directory (a comparison independent of the
   `$HOME` env var itself, so it isn't trivially spoofable); apply the
   existing block unchanged otherwise.

A final validation task exercises the full mechanism end-to-end at small
scale (one or two representative, low-risk specs — e.g. a container-boot
smoke check) via a real `make test.integration`-shaped invocation run from
inside this very live session, proving success criterion (a) before phase 3
commits to a full rollout across every remaining spec.

## Inputs

- [Investigation findings](../notes/investigation-findings.md) sections 1-3
  and 5 (mount-blindness of `--test-check`, HOST_HOME mount wiring and its
  known exceptions, image-tag/staleness gap). Re-verify line numbers against
  the current checkout before editing.
- `src/plugin-conflicts.sh`, `src/status.sh`, `src/index.sh`, `src/utils.sh`,
  `src/tool-versions.sh`, `docker/Dockerfile.base`,
  `docker/scripts/create-user.sh`, `make/60-test.integration-bash.mk`.
- README.md's "Concurrency invariant" and "Playground isolation" sections;
  `docs/architecture.md`'s "Per-variant image tagging" and "Status as both
  human and machine interface" sections — the design precedent this phase's
  changes must stay consistent with.
- Project conventions: shellcheck-clean, `src/` edited then `make build`,
  macOS-first bash 3.2 compatibility, generated-Makefile-fragment caution.

## Outputs

- A working, tested staged-HOME fixture mechanism and a documented way for
  `make test.integration` (and any future harness) to invoke `ai-sandbox`
  against it, isolated from the live host's real `~/.claude`/`~/.config`.
- `src/utils.sh`'s image tagging/staleness logic extended so a staged-HOME
  build can never silently collide with the image cache used by normal
  interactive `ai-sandbox` usage.
- `src/status.sh`'s `--test-check` path made mount-aware, so `make
  test.integration` no longer unconditionally refuses to run merely because
  a host claude process is live, while the real `start`/`enter`/`up` gate
  (`src/plugin-conflicts.sh:check_host_plugin_conflicts()`) is provably
  unchanged in behavior.
- A demonstrated, small-scale, real (non-mocked) `make test.integration`
  success run, executed from inside a live Claude Code session, that phase 3
  can build its full-suite validation on top of.
- Consumed by phase 3 directly (its full-suite validation run depends on
  this phase's mechanism); phase 2 does not depend on this phase's output in
  substance but its own validation work benefits from running after or
  alongside it.
