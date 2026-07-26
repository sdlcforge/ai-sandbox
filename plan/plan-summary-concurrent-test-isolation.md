# Plan Closeout Summary: concurrent-test-isolation

## What was planned and why

`make test.integration` gates on `./bin/ai-sandbox.sh detail --test-check`, a
pure `pgrep` sweep (`gather_plugin_conflicts()`, `src/plugin-conflicts.sh`)
for host-side `claude`/plugin-worker processes. That check has no awareness
of what the eventual test run would actually mount, so it refuses to run
whenever *any* claude-like process is live on the host — which is always
true from inside an orchestrating Claude Code session (such as the one that
authored and ran this plan). The check exists as a proxy for a real hazard
documented in README.md's "Concurrency invariant": in `mirror` mode,
ai-sandbox bind-mounts the real host `~/.claude` (rw) and plugin dot-dirs
(e.g. `~/.claude-mem`) into the container, so a live host process and a live
container process could write the same SQLite files concurrently and
corrupt state.

The plan's goal was to make the check **mount-aware** rather than bypass or
defang it: `make test.integration` should be runnable (a) from inside a live
Claude Code session, and (b) concurrently with other such sessions or normal
interactive `ai-sandbox` usage — without weakening protection against the
real hazard (host and container both mirroring and writing the *same*
identity's live claude-mem state in `mirror` mode). Success criteria (from
`plan/overview.md`):

- **(a)** `make test.integration` runs from inside a live Claude Code
  session without `--force`/`AI_SANDBOX_SKIP_PLUGIN_CHECK=1`.
- **(b)** Multiple such runs, or a test run alongside interactive
  `ai-sandbox` usage, execute concurrently without corrupting shared state,
  container-name collisions, or image-cache collisions.
- **(c)** The real-hazard protection is not weakened — test runs become
  genuinely non-colliding with a live session's real state, not exempted
  from the check.

The plan also closed four already-tracked followups it named up front
(`nJNu`, `RUNI`, `Jis0`, `DvGv` — see "What shipped" and "Follow-up items"
below) and folded in a closely-related latent bug (`1C2m`, `do_create()`'s
error-swallowing under `set -e`).

## What shipped

### Phase 1 — Test Isolation Foundation (`test-isolation-foundation`)

Made it possible to run `make test.integration` from inside a live Claude
Code session at all, via three coupled pieces plus an end-to-end validation
task.

1. **Key Image Tag To Mirrored Home** (`001-key-image-tag-to-mirrored-home.md`,
   merge `8fa9362f747329871b94eff8fc3e9d881f062a2a`). Extended
   `profile_image_suffix()` (`src/utils.sh`) to fold a short shasum digest of
   `$HOME` into the image tag (`profile-<hash>-home<home-hash>`), closing the
   collision gap between builds sharing a profile composition but differing
   mirrored home — the load-bearing precondition for a staged-HOME test
   build never reusing/corrupting the interactive image cache. All
   `AI_SANDBOX_IMAGE_TAG`/`profile_image_suffix()`/`variant_image_tag()`
   consumers confirmed to resolve correctly with no further changes;
   `is_build_stale()` needed no separate home-aware logic. Docs and unit
   tests updated.

2. **Build Home Staging Fixture** (`002-build-home-staging-fixture.md`,
   merge `072af49219e2de44697ce19e11169bee3ff25ca2`). Added
   `test/integration/support/stage-home.sh`: an idempotent helper creating a
   fixed-path, isolated `HOME` fixture
   (`${TMPDIR:-/tmp}/ai-sandbox-test-home`) with a minimal `.claude.json`
   stub and correctly-owned empty `playground/`/`.claude/` directories —
   deliberately never staging `.claude-mem` or other live plugin-worker
   state, preserving the safety property task 3's check depends on. Wired
   `make/60-test.integration-bash.mk`'s two recipe lines to invoke it via
   `HOME=$(...)`, keeping the generated-file diff to exactly those two
   prefixes (flagged per the plan's hard constraint on `make/*.mk` edits —
   see followup `ZTNl`).

3. **Make Test Check Mount Aware** (`003-make-test-check-mount-aware.md`,
   merge `bd463bb0dbefedcd8c85ad7a288ecf21627b8e42`). Added
   `home_differs_from_canonical_system_home()` (`src/utils.sh`) — a
   security-load-bearing predicate comparing `$HOME` against the OS's
   canonical home directory via `dscl`, not against `$HOME` itself, so it
   cannot be spoofed by exporting a different `$HOME`. `do_status()`'s
   `STATUS_TEST_CHECK` branch now skips the host-process conflict check only
   when the home is demonstrably different *and* `EFFECTIVE_MODE` is
   `mirror`. The real start/enter/up gate
   (`check_host_plugin_conflicts()`) was left completely untouched (verified
   via grep/diff). Manually confirmed both the real-hazard path (still
   exits 1 against the live session's real `$HOME`) and the new skip path
   (exits 0 against the staged fixture).

4. **Validate Staged Home Test Run** (`004-validate-staged-home-test-run.md`,
   merge `8b013280131582459b4a30a19d29cbba7a456c53`). Validated the whole
   mechanism end-to-end live, confirming criteria (a)/(c). Found and fixed
   forward an unanticipated gap: the Docker CLI itself can't resolve its
   daemon socket under a staged HOME lacking `~/.docker/config.json`/context
   metadata, so `docker info` failed regardless of tasks 1–3's correctness.
   Fixed in `stage-home.sh` by mirroring the host's current Docker context
   name and its non-secret endpoint metadata into the fixture. After the
   fix, a real build and named-instance container boot in `mirror` mode
   succeeded with full image-cache isolation from pre-existing default-HOME
   images, and cleanup left no residual state.

5. **Harden Mount Aware Home Comparison**
   (`005-harden-mount-aware-home-comparison.md`, commit `2e8ccca`, no
   separate merge SHA recorded). Closed two review findings against
   `home_differs_from_canonical_system_home()`: both sides of the comparison
   are now canonicalized via `cd ... && pwd -P` before comparing (closing a
   path-aliasing/trailing-slash/case-folding spoof), and `dscl`/`id` are now
   invoked by absolute path (`/usr/bin/dscl`, `/usr/bin/id`) rather than via
   `$PATH`. Gating and the `do_status()` call site untouched.

6. **Fix Staged Home Mirror Mode Validation**
   (`006-fix-staged-home-mirror-mode-validation.md`, commit `d886098`, no
   separate merge SHA recorded). Fixed a critical defect the phase-1
   correctness review found: the validation spec passed `--clean`, which
   `src/index.sh` unconditionally resolves to `EFFECTIVE_MODE=static`
   regardless of any `--mode` flag, so the spec's boot-completion-only
   assertions never actually exercised `mirror` mode. Removed `--clean` and
   added a genuine positive mount assertion (a PID-suffixed marker file
   round-tripped through the staged fixture's `.claude/`). Re-ran live: 3/3
   examples passing, now actually exercising mirror mode.

### Phase 2 — Concurrent Resource Namespacing (`concurrent-resource-namespacing`)

Established per-run-unique resource naming so concurrent runs don't collide,
independent in substance of phase 1's HOME-staging mechanism.

1. **Add Unique Per-Run Instance-Naming Helper**
   (`001-add-unique-naming-helper.md`, merge
   `aa4f05db497bfcb92f65654e70934fe98d853598`). Added
   `unique_instance_name()` (`<label>-$$-<counter>`), satisfying
   `validate_sandbox_name()`'s character-class rule and `do_create()`'s
   40-char limit by truncating only the label. The task doc's literal
   "global variable incremented on each call" mechanism doesn't survive
   command substitution's implicit subshell fork; implemented as a
   functionally equivalent file-backed per-PID counter instead (followup
   `YrpG`).

2. **Scope Docker-Proxy Sidecar Container Name Per Instance**
   (`002-scope-docker-proxy-sidecar-name.md`, merge
   `24b871c2d0efac19e254c6c45ea6d94a164e0408`). Scoped the docker-socket-proxy
   sidecar's `container_name` in `docker/docker-compose.proxy.yaml` from the
   fixed literal `ai-sandbox-docker-proxy` to `${COMPOSE_PROJECT}-docker-proxy`,
   matching existing `-p ${COMPOSE_PROJECT}` scoping precedent — **closing
   followup `DvGv`**. Updated all six dependent spec files' hardcoded
   references. 26/27 live examples passing (one pre-existing, unrelated
   stdout-assertion failure).

3. **Fix do_create Error Swallowing on Provisioning Failure**
   (`003-fix-do-create-error-swallowing.md`, merge
   `2ab498f0cb9995eac58af279f133034cc39d65c0`). Fixed the `set -e`/`||`
   compound-command errexit exemption that let a real `do_create()`
   provisioning failure (e.g. `docker compose up -d` failing on a
   container-name conflict) fall through silently while still printing the
   success message — **addressing followup `1C2m`**. Both previously
   unguarded steps (`ensure_image`, `docker compose up -d`) now explicitly
   check and propagate exit status. Added a dedicated unit test reproducing
   the swallowed-failure scenario. (Note: `1C2m`'s entry in
   `plan/followups.yaml` is tagged to an older, unrelated plan
   (`fix-orphaned-sidecar-teardown`) and was not removed as part of this
   fix — a small housekeeping gap for a future pass, not touched here per
   this task's file scope.)

### Phase 3 — Spec Rollout and Followup Closure (`spec-rollout-and-followup-closure`)

Rolled the phase 2 naming convention out across the remaining integration
specs, fixed the drift assertions, and proved the whole mechanism live.

1. **Convert Container Spec and Fix Volume Drift Assertions**
   (`001-convert-container-spec-and-fix-volume-drift-assertions.md`, merge
   `b2e9a72c74a5df8bb31d810b17b97c29e1688f76`). Converted
   `container_spec.sh`'s shared provisioning to a named instance via
   `unique_instance_name()`, added `user_exec()`/`root_exec()` wrappers used
   by all ~34 call sites. **Closed followup `Jis0`**: the `sandbox-volumes`
   drift assertions now pass meaningfully against phase 1's pristine fixture
   — root cause was pointing `diff` at the drifted file rather than its
   containing directory, since GNU diffutils 3.12 hard-errors when the
   top-level `diff` argument is a directory on one side and absent on the
   other.

2. **Roll Out Naming to Network and Egress Specs**
   (`002-roll-out-naming-to-network-and-egress-specs.md`, merge
   `cfff221161b0993d4dbb6ffa7c837ba23b0431f7`). Converted five
   network-capability/egress-flag specs to the naming convention. First to
   discover the `.shellspec` infrastructure gap (never actually
   `--require`s `spec_helper`, so `unique_instance_name()` was never
   auto-loaded) — worked around per-file via explicit `Include`. 25/25
   examples passing live.

3. **Roll Out Naming to Capability and Proxy Specs**
   (`003-roll-out-naming-to-capability-and-proxy-specs.md`, merge
   `6cd84ff9cce77a21db648caaefbf98e334ed3a4e`). Converted
   `web_search_spec.sh`, `multi_capability_spec.sh`, and
   `docker_proxy_spec.sh`; updated the sidecar teardown literal to the
   scoped name — the last piece of `DvGv`'s closure. Independently
   reconfirmed the `.shellspec` gap, worked around the same way.

4. **Serialize Anonymous-Instance Lifecycle Specs**
   (`004-serialize-anonymous-instance-lifecycle-specs.md`, merge
   `16d5dc2c426495ee092124eaaf19a0d17f112c37`). Added an mkdir-based mutex
   (`acquire_anonymous_instance_lock()`/`release_anonymous_instance_lock()`,
   180s bounded wait) to `test/spec_helper.sh`, wired into
   `container_boot_spec.sh` and `lifecycle_spec.sh`'s `BeforeAll`/`AfterAll`
   hooks, without renaming either file's shared anonymous instance. A
   "proper" `.shellspec` fix (adding `--require spec_helper`) turned out to
   leak `export __SOURCED__=1` into every subprocess CLI call and break the
   whole suite, so a narrower per-file `Include` was used instead, with the
   underlying gap flagged (followups `QXCp`/`qbYF`). Concurrent two-process
   run directly demonstrated the lock's serialization, including correct
   release after a failing example.

5. **Migrate Already-Named Specs to Per-Run-Unique Convention**
   (`005-migrate-already-named-specs-to-per-run-unique-convention.md`, merge
   `93596a0df9be55cb63a3ad63ad68ef79ac8de059`). Migrated
   `static_playground_spec.sh`, `flow_tools_provision_spec.sh`,
   `plugin_install_spec.sh`, `firewall_fail_closed_spec.sh`. Across two
   coordinator-directed retries: merged the plan branch's `.shellspec`/
   `__SOURCED__` infrastructure fix, fixed a newly-surfaced
   `static_playground_spec.sh` overlay-mount race, and closed a fixture gap
   by staging a minimal `playground/ai-sandbox/README.md` stub in
   `stage-home.sh`. 20/20 examples passing.

6. **Run Full Integration Suite Live and Retire Followups**
   (`006-run-full-integration-suite-live-and-retire-followups.md`, merge
   `4e203a77ed87e845f23e5b35609d514df75952ce`). Ran `make test.integration`
   live, twice, from inside the orchestrating session itself — the exact
   condition the plan exists to make survivable. First run: 128 examples,
   12 failures, 1 error. Fixed a missing
   `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypass in `lifecycle_spec.sh`/
   `web_search_spec.sh` (small, already-precedented in 5 sibling files).
   Second run: 128 examples, 6 failures — `clean_container_spec.sh` (5,
   Keychain access denied to the agent's own Bash tool, not a code
   regression — see followup `DCkM`) and
   `docker_proxy_dropped_profile_spec.sh` (1, pre-existing, already tracked
   as followup `8Y3t`). Directly demonstrated concurrent-run safety: two
   independently-staged fixtures, two truly-concurrent shellspec runs,
   distinct image tags and instance names, clean pass. **Confirmed and
   retired followups `nJNu`, `RUNI`, `Jis0`, `DvGv`.**

### Post-task-6 gate-review fix-first pass (not a numbered plan task)

Phase 3's gate review, run after task 6 landed, found two live defects in
the just-merged spec-rollout work and dispatched a same-session fix-first
pass (branch `2026-07-26-fix-phase-3-gate-review-findin`, fix commit
`a4a1097` "fix: correct AfterAll hook ordering and stop/delete leaks in
phase-3 spec rollout", merged via `bdc933f`) before plan closeout:

- **Critical: AfterAll-hook-ordering bug defeating the anonymous-instance
  lock.** ShellSpec runs same-type hooks in *reverse* declaration order.
  Task 4's lock-release `AfterAll` was declared second in
  `container_boot_spec.sh`/`lifecycle_spec.sh`, so it ran *before*
  teardown/cleanup completed — releasing the mutex while the anonymous
  container was still being torn down, defeating the entire point of the
  lock (preventing concurrent runs from mutating the same shared instance
  mid-teardown). Fixed by swapping declaration order in both files so
  teardown (now last-declared, runs first) completes before the lock
  releases (now first-declared, runs last).
- **Three resource-leak bugs (`stop` vs `delete`).** `docker_proxy_spec.sh`,
  `multi_capability_spec.sh`, and `web_search_spec.sh`'s final teardown tore
  down their per-run-unique named instances with `stop` instead of
  `delete`, leaving stopped-but-never-removed containers/networks behind on
  every run — inconsistent with every sibling spec already converted to
  `delete` in this same phase. Fixed to `delete` in all three.

The gate review also filed one new followup afterward, `1ej4` (stale
`.shellspec`-gap comments left in 10 spec files after the phase's own later
diff actually added `--helperdir test`/`--require spec_helper` — the
per-file `Include` workarounds and their explanatory comments are now
harmless but misleading).

## Key decisions

- **Mount-aware, not bypassed.** The entire phase-1 design keys the
  `--test-check` skip on a security-load-bearing, unspoofable predicate
  (`home_differs_from_canonical_system_home()`, canonical-OS-home comparison
  via absolute-path `dscl`/`id`, `cd && pwd -P` canonicalization on both
  sides) plus an `EFFECTIVE_MODE=mirror` gate — never on trusting `$HOME`
  itself or disabling the check outright. The real start/enter/up gate
  (`check_host_plugin_conflicts()`) was never touched.
- **Image-cache isolation via home-hash tagging.** Folding a `$HOME` digest
  into the image tag (phase 1 task 1) is what makes it safe for a
  staged-HOME test build to exist at all without corrupting or aliasing the
  interactive image cache — this had to land before the fixture mechanism
  could be trusted.
- **Fixed-path fixture over `mktemp -d`, deliberately.** `stage-home.sh`
  uses a fixed path so the image tag stays stable across
  `make test.integration` runs, at the accepted cost of the fixed-fixture
  path not being concurrency-safe on its own (followup `mdOQ`) — mitigated
  by phase 2's per-run-unique naming, not the fixture path itself.
  Followup `fkD2` (low-confidence symlink risk on a shared/multi-tenant
  host) documents a caveat on this choice.
- **Push logic into a versioned helper, not the generated Makefile.** Per
  the plan's hard constraint, `make/60-test.integration-bash.mk`'s diff was
  kept to two `HOME=$(...)` prefixes invoking `test/integration/support/
  stage-home.sh`, with the resulting stale `gen-make` hash comment flagged
  explicitly (followup `ZTNl`) rather than silently left for a future
  regeneration to clobber.
- **File-backed counter over an in-process global.** `unique_instance_name()`
  cannot use a literal incrementing shell variable because its own
  echo/command-substitution calling convention forks a subshell on every
  call; a small per-PID state file was substituted as the functionally
  equivalent mechanism (followup `YrpG`).
- **Fix real defects at the source rather than defer to a followup.** Both
  the phase-2/3 error-swallowing (`1C2m`) and the post-task-6 gate-review's
  AfterAll-ordering/stop-vs-delete findings were fixed directly in the same
  pass that found them, rather than filed as followups and deferred —
  consistent with this plan's own emphasis on genuine, not superficial,
  concurrency safety.
- **`.shellspec` infrastructure gap surfaced repeatedly, fixed once,
  centrally.** At least six phase-3 tasks independently rediscovered that
  `.shellspec` never loads `test/spec_helper.sh`
  (`QXCp`/`qbYF`/`qtsh`/`3pBm`/`Ssp0`/`iS5I`) and worked around it locally
  via per-file `Include`; a dedicated plan-level fix (adding
  `--helperdir test`/`--require spec_helper`, while avoiding the
  `__SOURCED__` subprocess-leak trap task 4 hit) landed within phase 3, per
  followup `1ej4`'s confirmation — the per-file `Include`s are now harmless
  belt-and-suspenders rather than load-bearing.
- **Digest-first plan-closeout methodology.** This summary itself was
  compiled digest-first from each task's recorded `digest` field (all 15
  tasks completed with a digest on record; no fallback to task-doc reads was
  needed), per the plan's own closeout convention.

## Follow-up items

Drawn from `plan/followups.yaml`'s current contents, filtered to items
tagged to this plan's phases (`test-isolation-foundation`,
`concurrent-resource-namespacing`, `spec-rollout-and-followup-closure`, and
their `phase-0N-...` tag variants). Four related followups this plan
targeted for closure — `nJNu`, `RUNI`, `Jis0`, `DvGv` — were confirmed
resolved and removed from `followups.yaml` during phase 3 task 6; they are
not relisted below.

**Phase 1 (test-isolation-foundation):**

- `7UqC` — `src/index.sh` exports an apparently dead/unused `PROFILE_IMAGE_TAG` variable; the real image tag flows solely through `profile_image_suffix()`/`PROFILE_COMPOSITION_HASH`. Cleanup candidate.
- `Mms1` — A task doc's validation bullet expected `git diff --stat` to show a regenerated `bin/ai-sandbox.sh`, but `bin/` is gitignored and never tracked; regeneration was verified by inspection instead.
- `WWp5` / `O17j` / `Z3rk` / `MnCe` — `make test.unit` does not exit 0 due to 7 pre-existing, unrelated dispatch-command failures (confirmed present on baseline via git stash across multiple tasks); not caused by this plan, but affects how "validation passes" reads for any task in this plan.
- `ZTNl` — `make/60-test.integration-bash.mk` (a `@sdlcforge/gen-make`-generated file) was hand-edited to add the `HOME=` staging prefix to its two recipe lines; its trailing gen-make hash comment is now stale, and a future regeneration will silently drop the wiring unless reapplied.
- `mdOQ` — The fixed-path staged-HOME fixture is not concurrency-safe against two simultaneous staged-HOME runs on its own (both would target the same fixture directory and image tag); mitigated in practice by phase 2/3's per-run-unique instance naming, not by the fixture path itself.
- `Xa30` — Whether Docker/macOS would gracefully auto-create a missing `.claude/` directory on its own was never actually exercised, since validation never reached a real `docker compose up`/bind-mount step in that task.
- `b2tA` / `ShH9` — `delete`/`stop`/`clean`'s `docker compose down` never removes the compose-project-scoped firewall-handshake named volume, leaving orphaned per-instance volumes behind; duplicates already-tracked followup `K4K8` from an earlier plan.
- `vmfw` — The untracked per-run log file `create_instance()` redirects stderr to isn't covered by `.gitignore`'s existing pattern; duplicates already-tracked followup `MVL1`.
- `ralq` — A dscl-unavailable fail-soft unit test case couldn't be preserved as originally written (real `dscl`/`id`, called by absolute path, can't be forced to fail deterministically); substituted an equivalent-class deterministic test instead.
- `fkD2` — `stage-home.sh`'s fixed, predictable fixture path is a low-confidence, minor symlink-redirection risk on a shared/multi-tenant host with a world-writable temp directory; not realistic on the project's primary macOS-first, single-user target.
- `G0Kd` — `docs/architecture.md`'s "Per-variant image tagging" section is still framed around removed `--no-chromium`/`--no-docker` build flags, now redundant with the doc's later, correct "Image tagging by composition hash" section; worth folding together or rewriting.

**Phase 2 (concurrent-resource-namespacing):**

- `YrpG` — `unique_instance_name()`'s counter is a file-backed per-PID counter rather than the task doc's literal "global variable incremented on each call" (not achievable given the function's echo/command-substitution calling convention); documented in code and task Status.
- `COx9` — A task's optional manual-smoke-check step named a `status --test-check` invocation the current CLI dispatch grammar doesn't support (it's `detail --test-check`); looks like doc/CLI drift already tracked elsewhere, not a defect.
- `8Y3t` — `docker_proxy_dropped_profile_spec.sh:66` asserts stdout includes the literal `deleted` text under `--quiet`, but `qecho` correctly suppresses it; likely the same pre-existing `qecho`/`QUIET` stdout-leak inconsistency as followups `Trit`/`zSwd`.
- `mj50` — Two stopped-but-not-removed containers remain from `docker_proxy_spec.sh`'s pre-existing stop-only (not delete) teardown for its default/unnamed instance; that spec's existing designed behavior, not a leak introduced by this plan.

**Phase 3 (spec-rollout-and-followup-closure):**

- `QXCp` / `qbYF` / `qtsh` / `3pBm` / `Ssp0` / `iS5I` — Six independent confirmations that `.shellspec` was missing `--helperdir test`/`--require spec_helper` (so `test/spec_helper.sh`/`unique_instance_name()` was never auto-loaded), and that a naive fix leaks `export __SOURCED__=1` into subprocess CLI calls. **Resolved** by a dedicated fix within phase 3 (confirmed by `1ej4`); the six entries remain in `followups.yaml` as historical record of the workarounds, now superseded.
- `KLXP` — Three pre-existing ShellSpec "unasserted output" warnings in `web_search_spec.sh`'s firewall-block assertions, unrelated to this plan's naming changes.
- `0N1q` — Two lifecycle specs will serialize (bounded ~180s wait) under the anonymous-instance lock when two `make test.integration` runs overlap on them specifically — an accepted, intentional trade-off, not a complete instance of success criterion (b) for those two files.
- `lnXP` — An early, overly-broad manual validation run touched/created a few containers likely belonging to concurrently-running sibling worktrees sharing the Docker daemon; cleaned up via each container's own named-instance CLI path.
- `ypaH` — `sandbox-volumes`' `cmd_diff()` (`diff -urN`) hard-errors when diffing a top-level directory that exists only on one side (GNU diffutils 3.12 behavior); worked around in tests by diffing the file directly. A real UX fix (e.g. `mkdir -p` the absent side first) is out of scope here.
- `qxxG` — An unexplained mid-session anomaly where `.shellspec` briefly picked up a stray, content-identical modification during validation, likely from a stray `cd` into a sibling worktree; recovered and re-validated, root cause not determined.
- `d1Wp` — **Process-hazard finding, not code**: `git stash` operates on a single repo-wide `refs/stash`, not per-worktree, so a `git stash`/`pop` in one task worktree can apply a *different* concurrently-running sibling worktree's uncommitted WIP. Recommends a hard rule for future task-agent dispatches in this and similar Flow-managed repos: never use `git stash` inside a task worktree when sibling worktrees may be concurrently active.
- `DCkM` — `clean_container_spec.sh` cannot be positively validated from inside a dispatched coding agent's Bash-tool session because the session's permission classifier denies the Keychain reads `ensure_clean_slate_credentials()` needs; needs a genuine interactive terminal session with real Keychain access.
- `Xp1s` — `make qa` cannot serve as a single pass/fail gate today since `make` halts at the first failing prerequisite before reaching `lint`/`test.unit`; future phase-closeout validation should verify `make lint` and `make test.unit` separately.
- `1ej4` — Ten integration spec files still carry explicit `Include`/comment workarounds asserting `.shellspec` never auto-loads `spec_helper.sh`, but this same phase's diff fixed that gap — the `Include`s are now harmless but the comments are stale/misleading. Recommend removing the redundant `Include`s or updating the comments.

**Note on `1C2m`:** phase 2 task 3 fixed the underlying `do_create()`
error-swallowing bug this followup describes, but `1C2m`'s entry in
`plan/followups.yaml` is tagged to an older, unrelated plan
(`fix-orphaned-sidecar-teardown`) and was not removed as part of this fix —
a small housekeeping gap for whoever next tidies `followups.yaml`.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Test Isolation Foundation

- [x] [001-key-image-tag-to-mirrored-home.md](./phase-01-test-isolation-foundation/001-key-image-tag-to-mirrored-home.md) — tier `sonnet-med` · branch `phase-01-task-01-key-image-tag-to-mirrored-home` · commit `f0869ae` · merge `8fa9362f747329871b94eff8fc3e9d881f062a2a`
- [x] [002-build-home-staging-fixture.md](./phase-01-test-isolation-foundation/002-build-home-staging-fixture.md) — tier `sonnet-high` · branch `phase-01-task-02-build-home-staging-fixture` · commit `91fc827` · merge `072af49219e2de44697ce19e11169bee3ff25ca2`
- [x] [003-make-test-check-mount-aware.md](./phase-01-test-isolation-foundation/003-make-test-check-mount-aware.md) — tier `sonnet-high` · branch `phase-01-task-03-make-test-check-mount-aware` · commit `ea8749d` · merge `bd463bb0dbefedcd8c85ad7a288ecf21627b8e42`
- [x] [004-validate-staged-home-test-run.md](./phase-01-test-isolation-foundation/004-validate-staged-home-test-run.md) — tier `sonnet-high` · branch `phase-01-task-04-validate-staged-home-test-run` · commit `18b3bb5` · merge `8b013280131582459b4a30a19d29cbba7a456c53`
- [x] [005-harden-mount-aware-home-comparison.md](./phase-01-test-isolation-foundation/005-harden-mount-aware-home-comparison.md) — tier `sonnet-med` · branch `phase-01-task-05-harden-mount-aware-home-compar` · commit `2e8ccca` · merge `…`
- [x] [006-fix-staged-home-mirror-mode-validation.md](./phase-01-test-isolation-foundation/006-fix-staged-home-mirror-mode-validation.md) — tier `sonnet-high` · branch `phase-01-task-06-fix-staged-home-mirror-mode-va` · commit `d886098` · merge `…`

### Phase 02 — Concurrent Resource Namespacing

- [x] [001-add-unique-naming-helper.md](./phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md) — tier `sonnet-med` · branch `phase-02-task-01-add-unique-naming-helper` · commit `aa74e18` · merge `aa4f05db497bfcb92f65654e70934fe98d853598`
- [x] [002-scope-docker-proxy-sidecar-name.md](./phase-02-concurrent-resource-namespacing/002-scope-docker-proxy-sidecar-name.md) — tier `sonnet-med` · branch `phase-02-task-02-scope-docker-proxy-sidecar-nam` · commit `c9c64fc` · merge `24b871c2d0efac19e254c6c45ea6d94a164e0408`
- [x] [003-fix-do-create-error-swallowing.md](./phase-02-concurrent-resource-namespacing/003-fix-do-create-error-swallowing.md) — tier `sonnet-med` · branch `phase-02-task-03-fix-do-create-error-swallowing` · commit `ba36956` · merge `2ab498f0cb9995eac58af279f133034cc39d65c0`

### Phase 03 — Spec Rollout and Followup Closure

- [x] [001-convert-container-spec-and-fix-volume-drift-assertions.md](./phase-03-spec-rollout-and-followup-closure/001-convert-container-spec-and-fix-volume-drift-assertions.md) — tier `sonnet-high` · branch `phase-03-task-01-convert-container-spec-fix-vol` · commit `ab26876` · merge `b2e9a72c74a5df8bb31d810b17b97c29e1688f76`
- [x] [002-roll-out-naming-to-network-and-egress-specs.md](./phase-03-spec-rollout-and-followup-closure/002-roll-out-naming-to-network-and-egress-specs.md) — tier `sonnet-med` · branch `phase-03-task-02-roll-out-naming-to-network-and` · commit `a44531e` · merge `cfff221161b0993d4dbb6ffa7c837ba23b0431f7`
- [x] [003-roll-out-naming-to-capability-and-proxy-specs.md](./phase-03-spec-rollout-and-followup-closure/003-roll-out-naming-to-capability-and-proxy-specs.md) — tier `sonnet-med` · branch `phase-03-task-03-roll-out-naming-to-capability` · commit `a862bcb` · merge `6cd84ff9cce77a21db648caaefbf98e334ed3a4e`
- [x] [004-serialize-anonymous-instance-lifecycle-specs.md](./phase-03-spec-rollout-and-followup-closure/004-serialize-anonymous-instance-lifecycle-specs.md) — tier `sonnet-med` · branch `phase-03-task-04-serialize-anonymous-instance-l` · commit `6180336` · merge `16d5dc2c426495ee092124eaaf19a0d17f112c37`
- [x] [005-migrate-already-named-specs-to-per-run-unique-convention.md](./phase-03-spec-rollout-and-followup-closure/005-migrate-already-named-specs-to-per-run-unique-convention.md) — tier `sonnet-med` · branch `phase-03-task-05-migrate-already-named-specs-to` · commit `2abe6f9` · merge `93596a0df9be55cb63a3ad63ad68ef79ac8de059`
- [x] [006-run-full-integration-suite-live-and-retire-followups.md](./phase-03-spec-rollout-and-followup-closure/006-run-full-integration-suite-live-and-retire-followups.md) — tier `sonnet-high` · branch `phase-03-task-06-run-full-integration-suite-liv` · commit `ad65899` · merge `4e203a77ed87e845f23e5b35609d514df75952ce`
