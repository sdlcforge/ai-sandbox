# Fix do_create() Error Swallowing on Provisioning Failure

## Purpose and scope

Close followup 1C2m: `src/index.sh:604` invokes `do_create || exit $?`. Under
bash's documented `set -e` exception for a compound command used as the left
operand of `||`, this suppresses `errexit` for `do_create()`'s entire
function body (`src/create.sh:9-57`) — not just its own top-level return
status. A real failure inside it (e.g. `docker compose ... up -d` failing on
a container-name conflict, exactly the kind of failure a concurrent-creation
race could trigger) is currently silently swallowed: `do_create()` still
reaches and executes its final `qecho "Sandbox '...' created and started."`
line and returns 0, even though provisioning actually failed. The new
concurrency-focused tests this plan adds (this phase and phase 3) need to be
able to trust `do_create()`'s reported success/failure, so this must be
fixed before those tests are meaningful.

Scope is `do_create()` itself (`src/create.sh`). `src/index.sh:604`'s
`do_create || exit $?` call site does not need to change: once `do_create()`
explicitly checks and propagates its own internal command failures (rather
than relying on `errexit` to catch them implicitly, which is what the `||`
compound-command context defeats), the existing call site already forwards
`do_create()`'s return status correctly — the same way it already correctly
forwards the two existing explicit `return 1` collision-check failures
(`src/create.sh`'s steps 1-2), which are unaffected by this bug because an
explicit `return` statement, unlike an unguarded command relying on
`errexit`, is never subject to the `||`-compound-command exemption.

No dedicated implementation-standard doc applies (bash CLI, no bash entry in
the technology-standards registry); use the generic `developer.md` role doc
and this project's own shellcheck/style conventions (`CLAUDE.md`).

## Requirements

1. In `src/create.sh`'s `do_create()`, add an explicit exit-status check
   after each of the two currently-unguarded steps whose failure is
   presently swallowed by the `||`-compound-command `errexit` exemption
   described above:
   - **Step 3, `ensure_image`** (currently a bare statement) — a failure
     here (e.g. `do_build()`'s `docker compose ... build` failing) must
     abort `do_create()` with a nonzero return, not fall through to `docker
     compose ... up -d`.
   - **Step 4, `docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} up
     -d`** (currently a bare statement) — a failure here (e.g. a
     container-name conflict from a concurrent creation race, the
     motivating case from the investigation) must abort `do_create()` with
     a nonzero return, before reaching `warn_if_ssh_mount_stale`, the
     optional `start_shell` (`ENTER_AFTER_CREATE`), or the final success
     message.
   The minimal, idiomatic fix is appending `|| return $?` directly to each
   of these two simple-command statements (this is safe and does *not*
   reintroduce the same exemption, since the exemption specifically applies
   to a *compound command* — a function call — used as the left operand of
   `||`; a single simple command like `docker compose ... up -d || return
   $?` is checked normally). An equivalent explicit
   `local rc=$?; if [ "${rc}" -ne 0 ]; then return "${rc}"; fi` pattern
   after each command is also acceptable if judged clearer; either is fine
   as long as the externally-observable behavior in Validation holds.
2. Emit a clear `Error: ...` message to stderr when the step-4 `up -d`
   failure path is taken (Docker Compose's own error output will already
   have gone to stderr, but an explicit `ai-sandbox`-authored line, in the
   same style as the existing collision-check errors in `do_create()`,
   makes the failure mode unambiguous to a caller/log-reader). A message is
   not required for the step-3 `ensure_image`/`do_build()` path if
   `do_build()`'s own `docker compose ... build` failure output is already
   sufficiently clear on its own — use judgment, keep the diff minimal, and
   note the choice in the task report.
3. Do not alter `do_create()`'s existing two name-collision checks (steps
   1-2, `SANDBOX_NAME` validation and the instance/profile collision
   checks) — they already `return 1` explicitly and are unaffected by this
   bug; they are already covered by `test/unit/ai_sandbox_spec.sh`'s
   existing `Describe 'do_create() — name-collision checks'` block
   (currently ~line 3320-3343). Confirm those two existing examples still
   pass unchanged after this task's edit.
4. Run `make build` after editing `src/create.sh` — `bin/ai-sandbox.sh` is
   the rollup output and must reflect the change; never edit it directly.

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`); no new
  `shellcheck disable` is expected.
- Add at least one new example to `test/unit/ai_sandbox_spec.sh`'s
  `Describe 'do_create() — name-collision checks'` block (or a new,
  adjacent `Describe 'do_create() — provisioning failure'` block within the
  same top-level `Describe 'ai-sandbox.sh'`) that reproduces the swallowed
  failure: mock `docker` (and, if needed, stub `ensure_image` directly, the
  same pattern the existing collision-check examples already use for
  `docker()`/`profile_exists()`) so that no instance/profile collision is
  found but the `compose ... up -d` step fails, e.g.:
  ```sh
  It 'fails and does not print success when "docker compose up -d" fails'
    SANDBOX_NAME="newbox"
    docker() {
      case "$1" in
        ps) return 1 ;;      # no existing instance/profile collision
        compose) return 1 ;; # simulate 'up -d' failure (e.g. name conflict)
        *) return 0 ;;
      esac
    }
    profile_exists() { return 1; }
    ensure_image() { return 0; }
    When run do_create
    The status should be failure
    The output should not include 'created and started'
  End
  ```
  Adjust the mock shape as needed to match `do_create()`'s actual call
  pattern (confirm via the existing `Describe 'do_create() — name-collision
  checks'` examples and `Describe 'ensure_image()'`/`Describe 'do_build()'`
  blocks, if present, for the established mocking idiom in this file) —
  the exact mock plumbing is an implementation detail; the two `The status
  should be failure` / `The output should not include 'created and
  started'` assertions are the load-bearing behavior this task must
  establish.
- Run `shellspec test/unit/ai_sandbox_spec.sh` (the whole file, to catch
  regressions in the adjacent `do_create()`/`ensure_image()`/`do_build()`
  examples) and confirm all examples pass.
- `make test.unit` passes.
- Live/manual smoke check (best-effort, only if a Docker daemon is
  reachable and this task's own environment is not itself blocked by the
  `--test-check` live-session preflight — see this plan's phase 1; if
  blocked, this step is not required, note why in the task report):
  deliberately provoke a real container-name conflict, e.g.
  `./bin/ai-sandbox.sh instances create smoketest --quiet` followed
  immediately by a second, colliding `up -d` scenario if one can be
  arranged (a plain second `instances create smoketest` will legitimately
  be caught by the existing step-2 collision check before ever reaching
  step 4, so this specific manual repro is not straightforward without
  deeper Docker-level interference — the unit test above is the primary,
  reliable validation for this task; treat this manual step as optional
  corroboration, not a required check, and clean up (`./bin/ai-sandbox.sh
  smoketest delete --quiet --yes`) whatever instance is created during the
  attempt).

## Assumptions

- `src/index.sh:604`'s `do_create || exit $?` call site is left unchanged
  (see Purpose and scope) — this task's fix lives entirely in
  `src/create.sh`. If code review during implementation finds a reason the
  call site itself also needs to change, make that change too and explain
  the reasoning in the task report, but the default expectation is that it
  does not.
- Line numbers cited above (`src/index.sh:604`, `src/create.sh:9-57`) are as
  of the investigation baseline (`main` at `c75492a`) and may have drifted
  slightly; re-verify against the current checkout before editing.

## References

- [Investigation finding 4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home) — the `do_create()` error-swallowing bullet (followup 1C2m) this task is based on; re-verify line numbers against the current checkout.
- `test/unit/ai_sandbox_spec.sh`'s existing `Describe 'do_create() — name-collision checks'` block (~line 3320-3343) — the established mocking pattern this task's new example should follow.
- `plan/followups.yaml` (main working branch) followup **1C2m** — the tracked followup this task closes (closure itself is recorded by the manager via `apply-task-report`, not by this task directly).

## Status

- **Outcome:** succeeded
- **Date:** 2026-07-25
- **Implementation:** `src/create.sh`'s `do_create()` — appended `|| return $?`
  to step 3's `ensure_image` call, and wrapped step 4's
  `docker compose ... up -d` in `... || { local rc=$?; echo "Error: ..." >&2;
  return "${rc}"; }` (preserves the original nonzero exit code rather than
  hard-coding `1`). Per Requirement 2, added an explicit `Error: failed to
  start sandbox '<name>' (docker compose up -d failed).` stderr line for the
  step-4 path; no message was added for step 3 since `do_build()`'s own
  `docker compose ... build` failure output was judged sufficiently clear
  on its own, keeping the diff minimal. `src/index.sh:604`'s
  `do_create || exit $?` call site was left unchanged, per the task doc's
  default `## Assumptions` expectation — no reason surfaced during
  implementation to change it. `make build` was run after editing
  `src/create.sh`; `bin/ai-sandbox.sh` is gitignored in this repo so the
  rollup output itself is not part of the tracked diff.
- **Tests:** Added `Describe 'do_create() — provisioning failure'` (new
  `It` example) adjacent to the existing `Describe 'do_create() —
  name-collision checks'` block in `test/unit/ai_sandbox_spec.sh`, following
  the task doc's suggested mock shape (with `COMPOSE_PROJECT`/`COMPOSE_FILES`
  additionally set, required because `do_create()` runs under `set -u` and
  step 4 references both unconditionally once execution reaches it).
- **Validation:**
  - `make lint` — passed, no new shellcheck disables.
  - `shellspec test/unit/ai_sandbox_spec.sh` (whole file) — 335 examples,
    7 failures, all 7 pre-existing and confirmed present on this same
    worktree's pre-change baseline (`git stash` + rerun: 334 examples,
    same 7 failures) — all in unrelated `command dispatch` `Describe` blocks
    (teardown/dropped-profile/fix-ssh regressions), already tracked
    elsewhere in `plan/followups.yaml` (e.g. lines 353, 452, 590) as a
    known environment/fixture issue independent of any single task's diff.
    The new `do_create() — provisioning failure` example and both existing
    `do_create() — name-collision checks` examples all pass.
  - `make test.unit` — same 7 pre-existing failures (exit 101); no
    failures attributable to this task's diff.
  - Live/manual smoke check — not performed. The CLI's global-command
    dispatch grammar in this checkout differs from the `status
    --test-check` form named in `CLAUDE.md`/the task doc (a documented,
    already-tracked drift per `plan/followups.yaml`'s docs-restructure
    followups), and the task doc itself flags this manual repro as
    "not straightforward" and optional corroboration only; the unit test
    above is the primary, reliable validation and was prioritized instead.

## Metadata

architectural_impact: false
