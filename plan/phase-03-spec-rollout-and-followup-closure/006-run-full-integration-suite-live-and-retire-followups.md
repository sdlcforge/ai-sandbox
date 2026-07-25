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
