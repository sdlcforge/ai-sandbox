# Build Home Staging Fixture

## Purpose and scope

Build the HOME-staging fixture mechanism: an isolated, pristine directory
tree that `make test.integration` points `HOME` at instead of the live
host's real `$HOME`, so the container mirrors fixture state rather than
live host state (in particular, never the live, mutable plugin-worker state
such as `~/.claude-mem` — cloning that would reintroduce the exact
collision hazard task 003's mount-aware check exists to prevent). Wire
`make test.integration`'s recipe (`make/60-test.integration-bash.mk`, a
generated file — see Requirement 4) to export the staged `HOME` for both
the `./bin/ai-sandbox.sh detail --test-check` preflight and the `shellspec`
run itself, via a small helper script rather than inline edits to the
generated fragment.

Depends on task 001 (image tag/staleness must already be home-aware before
this task's own validation performs the first staged-HOME image build, or
that build risks corrupting/being corrupted by the normal interactive image
cache). Out of scope: the `--test-check` mount-awareness logic itself
(task 003) and the end-to-end validation run (task 004) — this task's own
validation is limited to confirming the fixture assembles correctly and
that `ai-sandbox` commands run against it without erroring on missing
fixture content; it does not need `--test-check` to already report success
against a live host claude process (that's task 003 + 004).

No dedicated implementation-standard doc applies (bash CLI, no bash entry in
the technology-standards registry); use the generic `developer.md` role
doc and this project's own shellcheck/style conventions (`CLAUDE.md`).

## Requirements

1. **Create a helper script** (suggested location:
   `test/integration/support/stage-home.sh`; no `test/integration/support/`
   directory exists yet — create it) that, when run, ensures a staged-HOME
   fixture directory exists and is populated, and prints (or otherwise
   communicates, e.g. via a documented env var) the absolute path to use as
   `HOME`. The script must be safe to call repeatedly (idempotent:
   create-if-missing, do not error on re-run, do not accumulate stale
   content across runs of the generated fixture pieces).
2. **Use a fixed, well-known fixture path, not a fresh path per invocation.**
   E.g. `${TMPDIR:-/tmp}/ai-sandbox-test-home` (confirm the exact location
   against this project's scratch conventions; no existing convention was
   found in `README.md`/`CLAUDE.md`, so document whatever is chosen). This
   is a deliberate choice: task 001 keys the Docker image tag off the
   effective `$HOME`, so a fresh, uniquely-named fixture directory on every
   test run would force a full image rebuild on every single
   `make test.integration` invocation, defeating the per-variant image
   cache. A fixed path keeps the image tag (and therefore the build cache)
   stable across repeated runs while still being fully isolated from the
   live host's real `$HOME`. Note explicitly in the task report that this
   fixed path is not itself concurrency-safe against two *simultaneous*
   staged-HOME runs (both would target the same fixture directory and
   image tag) — that is deferred to phase 2/3's broader concurrent-run
   namespacing work, consistent with this phase's scope (criterion (a):
   runnable from inside a live session; full concurrent-run safety is
   criterion (b), phase 2/3's job). Flag this deferral in the structured
   report.
3. **Populate exactly the fixture content the mount wiring needs**, per
   [investigation finding 2](../notes/investigation-findings.md#2-mount-wiring-already-keys-off-hosthome-derived-dynamically-from-home) —
   re-verify current line numbers before editing:
   - `<fixture>/.claude.json` — required unconditionally. `src/tool-versions.sh:53`
     (`resolve_and_download_tools()`, called for `CMD` in
     `{enter, start, up, build, create}`, `src/index.sh:596-598`) does
     `cp ${HOST_HOME}/.claude.json ...` with no existence guard under
     `set -euo pipefail`; every one of those commands hard-fails without
     this file. Default to a minimal stub (e.g. `{}`) — sufficient for
     every current integration spec, none of which exercise real `claude`
     auth-dependent behavior. Do not copy the real host `~/.claude.json`.
   - `<fixture>/playground/` — an empty, correctly-owned directory. Per
     `docker/Dockerfile.base:116` (image-build-time
     `mkdir -p ${HOST_HOME}/playground`) and
     `docker/docker-compose.yaml:121` (unconditional
     `${HOST_HOME}/playground:${HOST_HOME}/playground` bind), the
     **host-side** directory must exist before `docker compose up` or
     Docker will auto-create it (typically root-owned, causing permission
     friction for the non-root container user). Pre-create it with correct
     host-user ownership.
   - `<fixture>/.claude/` — pre-create this too (empty is fine), for the
     same auto-create/root-ownership reason as `playground/` above, since
     `docker/docker-compose.mirror-claude.yaml:8` binds
     `${HOST_HOME}/.claude:${HOST_HOME}/.claude` in `mirror` mode. This
     directory is not called out explicitly in the investigation findings
     (which focus on `playground/`) — verify during this task's own
     validation (Requirement 6) whether it is actually needed, since
     Docker/macOS bind-mount auto-creation behavior may already handle it
     gracefully; if verification shows it's unnecessary, note that in the
     task report rather than silently dropping it.
   - Do **not** stage `.claude-mem` or any other live, mutable plugin-worker
     state. This is the critical safety property task 003's mount-aware
     check depends on — a fixture that cloned live plugin-worker state
     would make the mount-aware check pass while reintroducing the exact
     collision it exists to prevent.
   - No fixture content is needed for `~/.config` beyond what's already
     empty/absent-safe: `bin/profile-installer.js`'s
     `XDG_CONFIG_HOME`/`XDG_CACHE_HOME` resolution already follows an
     overridden `$HOME` via Node's `os.homedir()`
     ([finding 5](../notes/investigation-findings.md#5-non-findingsconfirmed-non-issues)),
     and `src/volume-override.sh:generate_volume_override()`'s optional
     `${HOME}/.config/ai-sandbox/volume-maps` file is safe to leave absent
     (no current spec relies on it). SSH agent forwarding needs no fixture
     content — `SSH_AUTH_SOCK` does not follow `$HOME`
     ([finding 2](../notes/investigation-findings.md#2-mount-wiring-already-keys-off-hosthome-derived-dynamically-from-home)).
4. **Wire `make test.integration`'s recipe** (`make/60-test.integration-bash.mk`,
   generated by `@sdlcforge/gen-make`, carries a "Do not edit manually"
   header and trailing hash comment) to export `HOME` as the staged fixture
   path for both the `./bin/ai-sandbox.sh detail --test-check` preflight
   line and the `$(SDLC_SHELLSPEC) $(SHELL_TESTS)/integration` line in the
   recipe body. Keep the literal diff to this generated file minimal — push
   the actual staging logic into the helper script from Requirement 1,
   which the Makefile recipe merely invokes (e.g.
   `HOME="$$(test/integration/support/stage-home.sh)" ./bin/ai-sandbox.sh detail --test-check`
   and the equivalent for the `shellspec` line). Flag the direct edit to
   the generated fragment explicitly in the task report (per this plan's
   hard constraints), since a future `gen-make` regeneration will not know
   about it and could silently drop the wiring.
5. Document the fixture mechanism (its fixed path, what it stages and why,
   and the `HOME`-export contract other scripts/specs should follow) in a
   short comment block at the top of the helper script — this is the
   reference task 003's and 004's implementers, and any future phase 2/3
   task, will read rather than re-deriving the design from this task doc.
6. Run `make build` if any `src/` file needs touching (not expected — this
   task should be containable to `test/integration/support/` and the
   generated Makefile fragment — but if a change to fixture-consuming
   source is needed, follow the standard rollup step).

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`,
  including the new helper script — give it a `# shellcheck shell=bash`
  directive per this project's existing convention for extensionless/
  helper scripts).
- Run the helper script directly (`test/integration/support/stage-home.sh`
  or equivalent) twice in a row and confirm: it succeeds both times
  (idempotency), the fixture directory exists with `.claude.json`,
  `playground/`, and (if kept per Requirement 3) `.claude/`, and ownership
  is the invoking user's (not root).
- With the fixture staged, run `HOME=<fixture path> ./bin/ai-sandbox.sh
  detail` (default human-readable mode, not `--test-check` — that's task
  003's job to make meaningful against a live session) and confirm it does
  not error on missing fixture content (e.g. no `.claude.json`-related
  failure from `resolve_and_download_tools()`). This may still report
  `AI_SANDBOX_SKIP_PLUGIN_CHECK`-gated conflicts as today; that's expected
  and out of scope for this task.
- `cat make/60-test.integration-bash.mk` (or `git diff`) to confirm the
  edit to the generated fragment is minimal (a `HOME=` prefix / helper
  invocation on the existing two lines, not restructured logic) and that
  the file's "Do not edit manually" header and trailing
  `# @sdlcforge/gen-make hash: ...` comment are still present (expect the
  hash comment to now be stale/mismatched given the manual edit — note
  this explicitly in the task report per Requirement 4, rather than
  attempting to recompute or fake the hash).
- `make test.unit` still passes unaffected (this task should not touch
  unit-tested `src/` functions).
- Do not run the full `make test.integration` from this task — that
  requires task 003 (mount-aware `--test-check`) to be meaningful from
  inside a live session, and is task 004's explicit job.

## Assumptions

- The fixture's fixed path lives outside the git-tracked tree (under
  `/tmp` or `$TMPDIR`), so it is never committed; only the helper script
  and Makefile wiring are checked in.
- Expect pre-task test failures/inapplicability for the full
  `make test.integration` target if run before task 003 lands (the
  preflight will still refuse to run from inside this live session) — this
  is expected and not a regression this task needs to fix.

## Checkpoint hints

- After the helper script exists and stages the fixture correctly
  (Requirements 1-3).
- After the Makefile recipe wiring (Requirement 4).
- After documentation/comment updates (Requirement 5).

## References

- [Investigation findings §2](../notes/investigation-findings.md#2-mount-wiring-already-keys-off-hosthome-derived-dynamically-from-home) and [§5](../notes/investigation-findings.md#5-non-findingsconfirmed-non-issues) — full file/line detail this task is based on; re-verify line numbers against the current checkout.
- `README.md`'s "Playground isolation" section — design precedent for the host-side pre-creation requirement.

## Metadata

architectural_impact: false

## Status

- **Outcome:** succeeded (2026-07-25).
- **Implementation:**
  - `test/integration/support/stage-home.sh` (new) — idempotent, fixed-path
    (`${TMPDIR:-/tmp}/ai-sandbox-test-home`) HOME-staging fixture builder.
    Prints the fixture's absolute path to stdout. Creates `.claude.json`
    (minimal `{}` stub, only if missing), `playground/`, and `.claude/`
    (both `mkdir -p`, so pre-existing content and ownership are left
    untouched on re-run). Does not stage `.claude-mem` or any other
    live/mutable plugin-worker state. Header comment documents the fixed-
    path rationale, the HOME-export contract, and what's staged and why, for
    task 003/004 and future phase 2/3 tasks to read directly.
  - `make/60-test.integration-bash.mk` — **generated file, manually edited**
    (per this plan's hard constraint). Both the `./bin/ai-sandbox.sh detail
    --test-check` preflight line and the `$(SDLC_SHELLSPEC)
    $(SHELL_TESTS)/integration` line now get `HOME="$$(test/integration/support/stage-home.sh)"`
    prefixed via shell command substitution; no other lines changed. The
    file's "Do not edit manually" header and trailing
    `# @sdlcforge/gen-make hash: 305f7ef684ee` comment are unchanged/still
    present, and are now **stale** (the hash was computed before this manual
    edit) — a future `gen-make` regeneration will not know about this
    customization and could silently drop the `HOME=` wiring; whoever next
    regenerates `make/` needs to reapply this change (or move the staging
    invocation into a `gen-make`-aware extension point if one exists).
- **Validation results:**
  - `make lint` — passed; `test/integration/support/stage-home.sh` is picked
    up automatically by the existing `.sh`-glob lint scope (no extensionless-
    file handling needed) and shellchecks clean with the `# shellcheck
    shell=bash` directive plus a normal `#!/usr/bin/env bash` shebang.
  - Ran `test/integration/support/stage-home.sh` twice in a row: both runs
    exit 0, print the same fixed path, and the fixture directory contains
    `.claude.json`, `playground/`, and `.claude/`, all owned by the invoking
    user (verified via `stat -f %Su`, not root). A marker file dropped into
    `.claude/` after run 1 survived run 2 unchanged, confirming idempotency
    doesn't reset/accumulate content.
  - `HOME=<fixture> ./bin/ai-sandbox.sh detail` (default human-readable
    mode) — exit 0, no `.claude.json`-related or other missing-fixture-
    content failure. It does report `Runnable: no` due to this live
    session's own real `claude` processes (the `AI_SANDBOX_SKIP_PLUGIN_CHECK`-
    gated conflict path) — expected and out of scope per the task doc.
  - `cat make/60-test.integration-bash.mk` / `git diff` — confirmed the edit
    is exactly the two `HOME=` prefixes described above; header, footer, and
    (now-stale) hash comment untouched.
  - `make test.unit` — still fails the same 7 pre-existing examples (profile-
    restore-warning / dropped-docker-capability / fix-ssh regression specs
    in `test/unit/ai_sandbox_spec.sh`) both before and after this task's
    changes. Reproduced independently against the pre-task baseline commit
    (`c959803`, the commit this task's worktree branched from) in a scratch
    worktree: identical 7 failures, identical count (363 examples, 7
    failures) — confirmed pre-existing, not a regression introduced by this
    task. This task did not touch any `src/` file.
  - Full `make test.integration` deliberately not run from this task, per
    the task doc (`--test-check` mount-awareness is task 003's job; this
    live session would still be correctly refused).
- **`.claude/` directory pre-creation (Requirement 3):** kept, per the
  requirement's own default-safe instruction. Could not be independently
  verified as necessary or unnecessary from *within this task's declared
  validation scope* — the validation checks (`stage-home.sh` directly, and
  `ai-sandbox detail` without `--test-check`) never reach an actual `docker
  compose up`/mount step, which is the only place Docker's bind-mount
  auto-create behavior would actually matter. Verifying this would require
  an actual container start (task 003/004's job, explicitly out of scope
  here). Kept as a defensive default consistent with the `playground/`
  precedent rather than silently dropped.
- **Assumptions applied:** fixture path lives outside the git-tracked tree
  (confirmed: `${TMPDIR:-/tmp}/ai-sandbox-test-home`, nothing added to
  `.gitignore` since nothing under it is ever committed). Pre-task
  `make test.integration` inapplicability (task 003 not yet landed) was not
  independently exercised since this task's validation explicitly excludes
  running the full integration target.
- **Known limitation flagged per Requirement 2:** the fixed fixture path is
  not concurrency-safe against two *simultaneous* staged-HOME runs (both
  would target the same fixture directory and the same task-001 image tag).
  Deferred to phase 2/3's broader concurrent-run namespacing work, per this
  phase's stated scope.
