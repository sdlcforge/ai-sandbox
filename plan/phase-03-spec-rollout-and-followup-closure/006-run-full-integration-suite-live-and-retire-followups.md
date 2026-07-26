# Run Full Integration Suite Live and Retire Followups

## Purpose and scope

This is the plan's own end-to-end proof of success criteria **(a)** and
**(b)** (`plan/overview.md`): run the complete `make test.integration` suite
live, from inside this running Claude Code session, without
`--force`/`AI_SANDBOX_SKIP_PLUGIN_CHECK=1` for the normal case — including
every spec previously blocked entirely by the mount-blind `--test-check`
(`container_spec.sh`'s Firewall block, `network_allow_spec.sh`,
`docker_proxy_spec.sh`, `flow_tools_provision_spec.sh`). This task depends on
every other task in this phase having landed (the full naming rollout and
the Jis0 drift-assertion fix), plus both phase 1 and phase 2's mechanisms.
Once the full suite is confirmed green, formally retire followups **nJNu**,
**RUNI**, **Jis0**, and **DvGv**.

This is standard developer/validation work; governed by the generic
developer role and this project's shellcheck/shellspec/`make`-target
conventions. No source-code edits are expected from this task under normal
circumstances — if the live run surfaces a genuine regression, fix it
following the same conventions as the other tasks in this phase (shellcheck
clean, `src/` edited then `make build`, etc.) and note the fix in your
report.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism, image-tagging/staleness fix, and
  mount-aware `--test-check` must be landed and merged.
- Phase 2's per-run-unique naming convention/helper, docker-proxy
  sidecar-scoping fix, and `do_create()` error-swallowing fix must be landed
  and merged.
- Every other task in this phase (spec-rollout across all groups: the
  `container_spec.sh` conversion + Jis0 fix, the network/egress batch, the
  capability/proxy batch, the anonymous-instance-lock batch, and the
  already-named-specs migration batch) must have landed — this task is the
  final, whole-suite confirmation that all of that work composes correctly
  together, not just file-by-file.

### 1. Run the full suite live

- Execute `make test.integration` (or the equivalent direct invocation
  phase 1's staged-HOME mechanism documents) from inside this live Claude
  Code session, without disabling the safety check via
  `--force`/`AI_SANDBOX_SKIP_PLUGIN_CHECK=1` for the normal path. Confirm
  `./bin/ai-sandbox.sh status --test-check`/`detail --test-check` reports
  clean under phase 1's mount-aware logic despite this orchestrating session
  itself being a live host `claude` process — this is success criterion
  (a)'s direct proof.
- Confirm every spec file passes, with explicit attention to the
  specs previously blocked entirely (documented in followups nJNu/RUNI):
  `container_spec.sh`'s `Describe 'Firewall rules'` block,
  `network_allow_spec.sh`, `docker_proxy_spec.sh`, and
  `flow_tools_provision_spec.sh`.
- If any spec fails, distinguish a genuine regression (fix it, following
  this project's conventions, and re-run) from an environmental artifact
  (e.g. a stray leftover container/volume from a previous manual run — clean
  it and re-run, noting the cause in your report rather than silently
  masking it).

### 2. Attempt a direct concurrent-run demonstration (best effort)

- **Known, documented limitation to account for first.** Phase 1's
  HOME-staging fixture task
  (`../phase-01-test-isolation-foundation/002-build-home-staging-fixture.md`,
  Requirement 2) deliberately uses a **fixed, well-known fixture path** (not
  a fresh per-invocation path), specifically so the image-tag/build-staleness
  cache (phase 1 task 001) stays stable across repeated runs — and that same
  task doc explicitly flags "this fixed path is not itself concurrency-safe
  against two *simultaneous* staged-HOME runs (both would target the same
  fixture directory and image tag)," deferring that gap to "phase 2/3's
  broader concurrent-run namespacing work." Neither phase 2's naming/sidecar
  work nor this phase's spec-rollout tasks actually remediate the *fixture
  path itself* — they only fix sandbox-instance/container/volume naming
  downstream of it. Two literal concurrent `make test.integration`
  invocations (e.g. from two worktrees) may therefore still collide at the
  image-build/tag or fixture-staging level, independent of anything this
  phase's other tasks fixed.
- Re-verify this analysis against the actual landed phase 1 mechanism before
  attempting the demonstration (the task doc reference above is this task's
  authoring-time understanding, not a guarantee of what phase 1 actually
  ships). If the fixture path does turn out to be per-run-unique by the time
  this task executes, the limitation below does not apply — attempt the full
  demonstration in that case.
- If the limitation is confirmed still present: a full two-worktree
  `make test.integration` demonstration is expected to hit this known gap
  and is **not** a required deliverable of this task. Instead, demonstrate
  what *is* actually fixed by this plan's phases 1-3 at a narrower,
  meaningful scope — e.g. two concurrent runs against two *independently
  staged* `HOME` directories (bypassing the shared fixed-path fixture by
  invoking `ai-sandbox`/`shellspec` directly against two manually-staged
  fixture copies, rather than through the shared `make test.integration`
  recipe) to isolate and confirm the naming/scoping fixes (tasks
  `roll-out-naming-to-network-and-egress-specs`,
  `roll-out-naming-to-capability-and-proxy-specs`,
  `migrate-already-named-specs-to-per-run-unique-convention`,
  `serialize-anonymous-instance-lifecycle-specs`) hold under genuine
  concurrency, independent of the fixture-path gap.
- Either way, this is explicitly a stretch goal ("ideally" per the phase
  summary), not a hard blocker for this task's completion — the single,
  non-concurrent full-suite green run from Requirement 1 still satisfies
  criterion (a) and demonstrates the naming/scoping mechanics criterion (b)
  depends on. State clearly in your report: whether the fixed-fixture-path
  limitation was confirmed, whether any concurrent demonstration was
  attempted (full or narrowed), and its outcome. If the fixed-fixture-path
  gap is confirmed and blocks a full criterion-(b) demonstration, record it
  as a new follow-up item (via `followups_add`, referencing
  `test/integration/support/stage-home.sh` and this limitation) rather than
  silently leaving it undocumented — this plan's phases as scoped do not
  close it.

### 3. Re-verify and formally retire followups nJNu, RUNI, Jis0, DvGv

- Before closing anything, re-check each followup's current status/tags in
  `plan/followups.yaml` (`followups_list` MCP command or a direct read) —
  their state may have shifted since this plan was authored (2026-07-25).
  If any of the four is already retired or its text no longer matches the
  condition this task addresses, note the discrepancy in your report rather
  than assuming the plan's original description still applies verbatim.
- **nJNu** ("Full integration suite not run live" —
  `container_spec.sh` Firewall block, `network_allow_spec.sh`,
  `docker_proxy_spec.sh` never run live because `--test-check` blocked
  it): closed once Requirement 1's live run confirms these three specs pass.
- **RUNI** (`flow_tools_provision_spec.sh` never run live, same root
  cause): closed once Requirement 1's live run confirms this spec passes.
- **Jis0** (`sandbox-volumes` drift tests fail against a live, drifted
  host `~/.config`): closed once Requirement 1's live run, running against
  phase 1's pristine staged-HOME fixture, confirms task
  `convert-container-spec-and-fix-volume-drift-assertions`'s fix holds
  end-to-end (not just in that task's own isolated `shellspec` run).
- **DvGv** (docker-socket-proxy sidecar's fixed, non-project-scoped
  container name collides across concurrent runs): substantively closed by
  phase 2's compose-file fix and five converted specs, plus this phase's
  `roll-out-naming-to-capability-and-proxy-specs` task's
  `docker_proxy_spec.sh` sidecar-name recomputation; this task's job is to
  confirm no regression via Requirement 1's live run (and, if attempted,
  Requirement 2's concurrent demonstration) and record the retirement here
  alongside the other three.
- State each of the four followup IDs explicitly by name in your task
  report's Requirements-closure summary (`nJNu`, `RUNI`, `Jis0`, `DvGv`) so
  the manager's `apply-task-report` resolved-followup scan can find and
  retire them. Do not remove the entries from `plan/followups.yaml`
  yourself — retirement is the manager's action via `apply-task-report`,
  triggered by this task's report.

## Validation

- `./bin/ai-sandbox.sh status --test-check` (or `detail --test-check`)
  reports clean from inside this live session, without
  `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`/`--force`.
- `make test.integration` (full suite) exits 0, with every spec file's
  every example passing — capture and report the full run's summary output.
- `make qa` (lint + tests) should be green as the final gate for this phase;
  run it explicitly and report its result.
- No orphaned containers, compose projects, or named volumes remain after
  the run (`docker ps -a --filter 'name=ai-sandbox'`, `docker volume ls
  --filter 'name=ai-sandbox'` should show nothing left over that isn't
  expected to persist).
- If a concurrent-run demonstration was attempted (Requirement 2), report
  its pass/fail outcome and any collision observed explicitly, even if
  informal.
- Confirm the four followup IDs (`nJNu`, `RUNI`, `Jis0`, `DvGv`) are named
  explicitly in this task's own final report, each with a one-line
  closure justification, per Requirement 3.

## Metadata

architectural_impact: false

## Assumptions

- This task assumes every other task in this phase has landed and merged
  before it starts — it is the phase's sole non-parallel-eligible task,
  gated on the other five. If, at dispatch time, any of the other five
  tasks' work is incomplete or has an unresolved deviation noted in its own
  report, read that report before starting and adjust scope/expectations
  accordingly (e.g. if the concurrent-run demonstration in
  `serialize-anonymous-instance-lifecycle-specs` reported a caveat, account
  for it here rather than assuming a clean slate).
- If the live full-suite run surfaces a failure whose root cause lies in
  phase 1's or phase 2's mechanism itself (not in this phase's spec edits),
  halt and report rather than attempting to patch around it — that would be
  out of this phase's stated scope and needs manager visibility.

## References

- `plan/overview.md` — success criteria (a), (b), (c) and the followups
  section this task's Requirement 3 implements.
- `plan/followups.yaml` — followups `nJNu`, `RUNI`, `Jis0`, `DvGv` for exact
  current tags/text; re-verify before closing.
- `plan/notes/investigation-findings.md` — background on all four
  followups' root causes.
- `make/60-test.integration-bash.mk` — the generated Makefile fragment this
  task's `make test.integration` invocation runs; do not edit it directly
  (see this plan's hard constraints in `plan/overview.md`).
- `../phase-01-test-isolation-foundation/002-build-home-staging-fixture.md`
  — the fixed-fixture-path design (Requirement 2) and its explicit
  concurrency-safety deferral note, background for this task's Requirement 2.

## Status

- **Outcome:** succeeded (2026-07-26), with two known, pre-existing,
  non-regression gaps left open (see below) and one small in-scope test fix
  applied.
- **Requirement 1 (full suite live):**
  - `HOME="$(test/integration/support/stage-home.sh)" ./bin/ai-sandbox.sh
    detail --test-check` exits 0 from inside this live session (multiple
    live host `claude`/plugin-worker processes confirmed present via
    `pgrep`), while the identical bare invocation against the real, unstaged
    `$HOME` still exits 1 — directly reconfirms phase 1's mount-aware
    `--test-check` mechanism survives this orchestrating session's own live
    process for the plan's whole duration (success criterion (a)).
  - `make test.integration` was run live, twice, end-to-end (no `--force`/
    `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` set externally for either run). First
    run: 128 examples, 12 failures, 1 error. Investigating each failure
    (isolated re-runs against a cleaned docker environment) resolved to:
    - `container_boot_spec.sh` (1) and cascading `lifecycle_spec.sh`/
      `web_search_spec.sh` failures: **not regressions**. `lifecycle_spec.sh`
      and `web_search_spec.sh`'s `start_default()` call `start` against a
      mirror-mode instance without the `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`
      inline bypass that 5 sibling files in this same suite
      (`container_boot_spec.sh`, `docker_proxy_start_drift_spec.sh`,
      `docker_proxy_explicit_profile_override_spec.sh`,
      `docker_proxy_fix_ssh_explicit_override_spec.sh`,
      `firewall_fail_closed_spec.sh`) already use — `check_host_plugin_conflicts()`
      (`src/plugin-conflicts.sh`) is deliberately, provably unchanged by
      phase 1 task 003 (confirmed by re-reading that task's own Purpose and
      scope/Status), so it is not mount-aware and always requires this
      bypass from a live session. Phase-03 task 004's own report already
      flagged this exact gap in `lifecycle_spec.sh` as "pre-existing... out
      of this task's scope." **Fixed here** (small, mechanical, matches
      established in-file precedent exactly): added the same
      `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` inline prefix + explanatory comment to
      `lifecycle_spec.sh`'s `start_fresh()`/`ensure_running()` and
      `web_search_spec.sh`'s `start_default()`. Re-verified in isolation
      (`lifecycle_spec.sh` 6/6, `web_search_spec.sh` 4/4, both 0 failures)
      and in a second full-suite run (see below) — both files' `FAILED`
      examples are gone, replaced by the same benign, pre-existing `WARNED`
      unasserted-output pattern already documented by tasks 002/003/005.
      `container_boot_spec.sh` itself re-ran clean (2/2) both in isolation
      and in the second full run once the environment was clean — its one
      original failure (45s boot-wait timeout) is attributed to transient
      resource contention on this shared, heavily-loaded dev host (many
      concurrent live Claude Code sessions were running throughout, per
      `pgrep`), consistent with already-documented followup r3Q2's identical
      "heavy concurrent load" pattern; not reproduced in 2 clean re-runs.
    - `clean_container_spec.sh` (5): **not a regression; an
      execution-environment limitation of this validation session
      specifically.** `ensure_clean_slate_credentials()`
      (`src/credentials.sh`) needs real macOS Keychain access (or a real
      `~/.claude/.credentials.json`) to synthesize the container's
      clean-slate credentials; this dispatched task agent's own `Bash` tool
      is subject to a permission classifier that explicitly denies direct
      `security find-generic-password` invocations (confirmed by direct
      test — denied outright), and the staged-HOME fixture deliberately has
      no credentials file either (correct, intentional, per phase 1 task
      002's own scope). `clean_container_spec.sh` was never touched by any
      task in this plan and was very likely never run live before (blocked
      entirely by the pre-mount-aware `--test-check`, same root cause as
      followups nJNu/RUNI) — this is plausibly the first live execution of
      this specific file, surfacing a gap between its assumption (real host
      credentials available) and this specific agent-driven validation
      environment. Not fixed (unrelated file/mechanism, credential
      provisioning is orthogonal to this plan's test-isolation/naming
      scope). Flagged for the manager below; recommend re-validating this
      one file from a genuine interactive terminal session with real
      Keychain access if full certainty is wanted.
    - `docker_proxy_dropped_profile_spec.sh` (1): **not a regression —
      confirmed pre-existing, predates this whole plan** (introduced in
      commit `cc12d8d`, the unrelated `phase-01-fix-orphaned-sidecar-teardown`
      plan). The assertion checks `delete --quiet`'s stdout for the literal
      text `deleted`, but `qecho` (which prints `Sandbox '...' deleted.`)
      correctly suppresses that text under `--quiet` — a real, deterministic
      test-authoring bug, unrelated to naming/concurrency/test-isolation.
      Manually reproduced the underlying behavior directly: the
      docker-proxy-label fallback and sidecar/network teardown this spec
      exists to regression-test both work correctly (confirmed via manual
      `instances create --profile <dropped-profile>` + `delete` replay,
      profile-drop warning correctly printed to stderr, sidecar/network
      fully removed) — only the stdout "deleted" text assertion itself is
      broken. **Already tracked** as followup `8Y3t` (filed 2026-07-26,
      phase 2's own task), independently confirming the identical diagnosis;
      not fixed here (out of scope — the fix would touch a file this task's
      diff never otherwise opens, and `8Y3t` already carries the finding).
    - Second full run (after the `lifecycle_spec.sh`/`web_search_spec.sh`
      fix, clean docker environment): **128 examples, 6 failures, 14
      warnings, 2 skips** — exactly the `clean_container_spec.sh` (5) +
      `docker_proxy_dropped_profile_spec.sh` (1) failures above, nothing
      else. All 14 warnings are the same pre-existing, benign
      "unasserted-output-on-an-expected-blocked-probe" pattern already
      documented by tasks 002/003/005 (WARNED, not FAILED — does not affect
      exit status). The 2 skips are the expected `AI_SANDBOX_LAN_TEST_TARGET`
      opt-in LAN-peer examples.
  - `make qa` (lint + `test.all` = `test.integration` + `test.unit`): run
    explicitly. Overall exit is non-zero because `make` stops at the first
    failing prerequisite (`test.integration`, same 6 failures as the second
    run above; `make` does not continue to `test.unit`/`lint` after a
    prerequisite fails, since `-k` was not passed). Ran `make lint` and
    `make test.unit` separately as a result: `make lint` — **passed, 0
    findings** (includes both edited spec files). `make test.unit` — 374
    examples, **7 failures**, exactly the long-documented, pre-existing set
    (`ai_sandbox_spec.sh` teardown-commands/dropped-profile/fix-ssh
    clean-slate regressions — tracked by followups TJDw, BV5P, WWp5, Z3rk,
    MnCe and others across this whole plan and predating it); confirmed by
    name-matching against those prior reports, not new.
  - Docker resources: verified clean (`docker ps -a --filter
    'name=ai-sandbox'` / `docker volume ls --filter 'name=ai-sandbox'` both
    empty) after every run in this task, including pre-existing debris left
    by earlier sibling-task validation sessions (predating this task's own
    dispatch) that was cleaned up as part of establishing a true baseline.
- **Requirement 2 (concurrent-run demonstration):**
  - Re-verified the fixed-fixture-path limitation against the actual landed
    `test/integration/support/stage-home.sh`: **confirmed still present**
    (hardcoded `STAGED_HOME="${_tmpdir%/}/ai-sandbox-test-home"`, no
    per-invocation override). Already tracked as followup `mdOQ` (filed by
    phase 1 task 002); this task's re-verification confirms it still
    applies and is not superseded by anything phase 2/3 landed.
  - Per the task doc's guidance, attempted the narrower demonstration
    instead of a full two-worktree `make test.integration` run: copied the
    staged fixture to two independent paths
    (`/tmp/ai-sandbox-test-home-concurrent-a`/`-b`), then ran two
    `shellspec test/integration/add_host_spec.sh` invocations truly
    concurrently (background jobs), one per fixture. **Result: both passed
    cleanly (5/5 examples each, 0 failures), with zero collision** — the two
    processes built and used genuinely distinct image tags
    (`ai-sandbox:profile-49a9dbc1-home5c511d87` vs
    `...-homeab43e633`, confirming `profile_image_suffix()`'s home-hash
    keys off the fixture path string, not shared content) and genuinely
    distinct per-run-unique instance names (PID-derived suffixes from the
    two different shellspec processes, e.g. `add-host-52392-1` vs
    `add-host-52504-1`, confirmed via the resulting `_firewall-handshake`
    volume names). This directly confirms the naming/scoping fixes from
    tasks `roll-out-naming-to-network-and-egress-specs` (task 002) hold
    under genuine concurrency, independent of the fixture-path gap, per the
    task doc's Requirement 2 guidance. All resources from this demonstration
    (2 images, 4 named volumes, 2 fixture directories) cleaned up afterward.
  - Did not attempt the full two-worktree `make test.integration`
    demonstration (expected, per the task doc, to hit the confirmed
    fixed-fixture-path gap and explicitly not required).
- **Requirement 3 (followup retirement) — see summary below.**
- **Files touched:** `test/integration/lifecycle_spec.sh`,
  `test/integration/web_search_spec.sh` (both: added an inline
  `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` bypass, matching established in-suite
  precedent, to the `start` calls that lacked it), and this task document.
  No `src/` changes.
- **Assumptions applied:** re-read all five prior phase-3 tasks' reports
  before starting (per this task doc's own Assumptions section) — all five
  landed/merged with no unresolved blocking deviation; task 004's
  concurrent-run demonstration reported an accepted serialization trade-off
  for the anonymous-instance lock (not a collision), and task 004's report
  also directly named the `lifecycle_spec.sh` plugin-check gap this task
  went on to fix. No failure surfaced whose root cause was in phase 1's or
  phase 2's own mechanism itself (the mount-aware `--test-check` and the
  naming/sidecar-scoping fixes both held); the two remaining failure
  categories are, respectively, an execution-environment limitation of this
  validation session and a pre-existing, already-tracked, unrelated test
  bug — so the doc's halt condition for phase-1/2-mechanism failures was not
  triggered.
- **Decisions made:**
  - Fixed the `lifecycle_spec.sh`/`web_search_spec.sh` missing
    `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` gap rather than treating it as
    out-of-scope, since it directly blocked a literal, external-bypass-free
    `make test.integration` run (this task's core deliverable), the fix is
    minimal/mechanical/already-precedented identically 5 times in this same
    suite, and phase-03 task 004's own report had already flagged it and
    implicitly deferred it to a later task.
  - Left `clean_container_spec.sh`'s Keychain-access gap and
    `docker_proxy_dropped_profile_spec.sh`'s `--quiet`/`deleted` assertion
    bug unfixed — both are unrelated, pre-existing issues outside this
    plan's test-isolation/naming/concurrency scope, and the latter is
    already tracked (`8Y3t`).
  - Cleaned up pre-existing docker debris (containers/volumes left over
    from earlier sibling-task validation sessions, predating this task's own
    dispatch) before and during this task's runs, to obtain a true clean
    baseline and a true clean final state, per this task's Validation
    section.

### Requirement 3 — followup retirement summary

Re-verified all four followups' current text/tags in `plan/followups.yaml`
before closing anything; none were already retired and none had drifted
from the plan's original description.

- **nJNu** ("Full integration suite not run live" —
  `container_spec.sh` Firewall block, `network_allow_spec.sh`,
  `docker_proxy_spec.sh` never run live). **Close.** All three now
  confirmed passing live in this task's runs:
  `container_spec.sh`'s Firewall-rules block ran (2 benign WARNed
  unasserted-output examples on expected-blocked probes, 0 FAILED, matching
  task 001's own prior isolated-run finding); `network_allow_spec.sh` ran (4
  examples, 0 FAILED, 2 benign WARNs); `docker_proxy_spec.sh` ran with 0
  reported failures in both full-suite runs.
- **RUNI** (`flow_tools_provision_spec.sh` never run live, same root
  cause). **Close.** Ran live in both full-suite runs: 0 FAILED (1 benign,
  pre-existing WARNed unasserted-stdout example on the idempotent-re-run
  scenario, already documented by task 005 as unrelated to naming).
- **Jis0** (`sandbox-volumes` drift tests fail against a live, drifted host
  `~/.config`). **Close.** `container_spec.sh`'s two `sandbox-volumes`
  drift assertions (task 001's fix) ran live against phase 1's pristine
  staged-HOME fixture in both full-suite runs with 0 failures, confirming
  the fix holds end-to-end, not just in task 001's own isolated run.
- **DvGv** (docker-socket-proxy sidecar's fixed, non-project-scoped
  container name collides across concurrent runs). **Close.** No regression
  observed in either full-suite live run; `docker_proxy_spec.sh` and all
  five sibling `docker_proxy_*_spec.sh` files (all now using the
  project-scoped `${COMPOSE_PROJECT}-docker-proxy` sidecar name) ran with 0
  related failures. Requirement 2's concurrent demonstration additionally
  confirmed the underlying per-run-unique naming/scoping mechanism holds
  under genuine concurrency (a different pair of files, but the same
  `unique_instance_name()`/compose-project-scoping mechanism DvGv's fix
  depends on).

### Flagged for manager

- **New, previously-undocumented environmental finding:**
  `clean_container_spec.sh`'s 5 assertions cannot pass when
  `make test.integration` is driven from inside a dispatched coding-agent's
  `Bash` tool session (this task's own execution context) because that
  session's permission classifier denies direct macOS Keychain reads
  (`security find-generic-password`), which
  `ensure_clean_slate_credentials()` (`src/credentials.sh`) needs as its
  primary credential source; the staged-HOME fixture's fallback path
  (`~/.claude/.credentials.json`) is deliberately absent by design. This is
  not a code regression and is unrelated to this plan's scope, but it means
  `clean_container_spec.sh` cannot be fully, positively validated live from
  within an agent-dispatched session — only from a genuine interactive
  terminal with real Keychain access. Recommend the manager decide whether
  to file a new followup for this (e.g. referencing `src/credentials.sh`
  and `test/integration/clean_container_spec.sh`) or treat it as
  sufficiently covered by this report.
- **`docker_proxy_dropped_profile_spec.sh:66`'s `--quiet`/`deleted`
  assertion bug** — already tracked as followup `8Y3t`; this task
  independently reproduced and confirmed the identical diagnosis (not a
  regression, predates this plan). No new followup needed; noting for the
  manager's awareness that task 006 also hit and confirmed it.
- **Fixed-fixture-path concurrency gap** (Requirement 2) — already tracked
  as followup `mdOQ`; re-confirmed still present and unresolved by anything
  in phases 2/3. No new followup needed, but flagging per the task doc's
  explicit instruction not to leave this undocumented.
- **`make qa` cannot be used as a single green/red gate today** because
  `make` halts at the first failing prerequisite (`test.integration`)
  before reaching `test.unit`/`lint` — not something this task's scope
  authorizes changing (the Makefile fragments are generated), but worth the
  manager's awareness when interpreting "run `make qa`" as this phase's
  final gate: `make lint` (passed) and `make test.unit` (7 pre-existing
  failures, all previously tracked) had to be verified as separate
  invocations instead.
