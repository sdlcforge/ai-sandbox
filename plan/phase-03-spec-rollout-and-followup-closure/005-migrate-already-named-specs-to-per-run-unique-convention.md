# Migrate Already-Named Specs to Per-Run-Unique Convention

## Purpose and scope

Four files in this plan's original enumeration of "specs still using the
shared, unnamed default instance" turn out, on re-verification against the
current checkout, to already use a *named* instance — but with a fixed,
per-spec-literal name (not a per-run-unique one), so two concurrent `make
test.integration` invocations can still collide on the same literal name
even though neither is touching the truly-anonymous default instance:

- `test/integration/static_playground_spec.sh` — fixed name
  `playground-test` (`instance_name="playground-test"`).
- `test/integration/flow_tools_provision_spec.sh` — fixed names
  `flowtoolstest` and (a second nested `Describe`) another fixed literal —
  re-check the file for all `instance_name=` assignments.
- `test/integration/plugin_install_spec.sh` — fixed literal `plugintest`
  (passed directly to `instances create plugintest ...`, no variable).
- `test/integration/firewall_fail_closed_spec.sh` — a distinct case: it
  bypasses the `ai-sandbox` CLI's instance mechanism entirely, calling
  `docker run` directly with fixed literal container names
  (`ai-sandbox-failclosed-test`, `ai-sandbox-failopen-test`) rather than
  `./bin/ai-sandbox.sh instances create`.

**Re-enumerate this list against the current checkout before starting** —
confirm each file's current instance-naming approach; phase 2 lands before
this task runs and, per its own scope (naming-convention/helper plus the six
`docker_proxy_*_spec.sh` files), may or may not have already touched some of
these four files. If phase 2 already migrated any of them, skip that file
and note it in your report rather than re-doing the work.

This is standard developer implementation work; governed by the generic
developer role and this project's shellcheck/shellspec conventions.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged, so this task's validation can run these specs
  live.
- Phase 2's per-run-unique sandbox-instance-naming convention/helper must be
  landed and merged. As of this task's authoring, phase 2's task doc
  (`../phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md`)
  specifies a `unique_instance_name <label>` function (expected home:
  `test/spec_helper.sh`, or a sourced support file) that echoes a name
  unique to this test-run process (PID + per-run counter), already validated
  against `validate_sandbox_name()`'s `^[a-z0-9][a-z0-9_-]*$` pattern and the
  40-character length cap. Re-verify the actual landed function
  name/signature against the checkout before converting these files.

### 1. `static_playground_spec.sh`, `flow_tools_provision_spec.sh`, `plugin_install_spec.sh`

- Replace each fixed per-spec literal instance name with the output of
  `unique_instance_name <label>` (e.g. `unique_instance_name
  static-playground`, `unique_instance_name flow-tools`, `unique_instance_name
  plugin-install`, using a distinct label per file/scenario), so two
  concurrent runs of the same spec file (or a test run alongside another
  concurrent worktree's run) don't collide on
  `playground-test`/`flowtoolstest`/`plugintest`.
- Preserve every other behavior: `static_playground_spec.sh`'s
  `--static-playground` overlay-volume assertions (note its
  `overlay_volume="${compose_project}_playground-overlay"` derivation —
  confirm this still resolves correctly once `compose_project` is derived
  from the new per-run-unique name), `flow_tools_provision_spec.sh`'s
  marker-file polling and multiple named-instance scenarios (enabled
  marker-write, idempotent re-run, absent-case, non-fatal-on-failure boot —
  re-verify how many distinct `instance_name` assignments the file has and
  convert each), and `plugin_install_spec.sh`'s plugin-list polling.
- Where a file's existing comment explains *why* it uses a distinct fixed
  name (e.g. `flow_tools_provision_spec.sh`'s "Distinct instance name...to
  avoid colliding with... other named instances other specs create"),
  update the comment to reflect the per-run-unique mechanism rather than
  leaving a stale rationale in place.

### 2. `firewall_fail_closed_spec.sh` — raw-`docker run` case

- This file does not go through the `ai-sandbox` CLI's `instances
  create`/`COMPOSE_PROJECT` mechanism at all (see its header comment: it
  runs the built image directly via `docker run` to control the sidecar's
  absence and the firewall-wait timeout without going through the launcher's
  full compose assembly), so phase 2's `instances create`-oriented naming
  helper does not directly apply here.
- Give `fail_closed_container` (`ai-sandbox-failclosed-test`) and
  `fail_open_container` (`ai-sandbox-failopen-test`) per-run-unique names.
  Phase 2's `unique_instance_name <label>` returns an already-valid,
  already-unique (PID + per-run counter) token shaped for
  `validate_sandbox_name()`'s constraints (`^[a-z0-9][a-z0-9_-]*$`, <= 40
  chars) — those constraints are a strict subset of what Docker itself
  accepts for a raw container `--name`, so calling
  `unique_instance_name firewall-failclosed` /
  `unique_instance_name firewall-failopen` directly as the two `docker run
  --name` values is simpler than deriving a separate ad hoc suffix, even
  though this file never calls `instances create`. Confirm at execution time
  that `unique_instance_name` is callable standalone (no side effects
  beyond echoing a name) before relying on it this way; if it turns out to
  have `instances create`-specific side effects, fall back to a lightweight
  local suffix (e.g. derived from `$$` and/or a timestamp, kept macOS
  bash-3.2-compatible) instead and note the deviation in the report.
- Preserve every other aspect of the file: the `resolve_ai_sandbox_image()`
  fallback build, the `wait_until_stopped`/`container_is_running`/
  `try_exec_session`/`container_logs` helpers, and both `Describe` blocks'
  assertions.

## Validation

- `shellcheck` must pass on every edited file (`make lint` or a direct
  `shellcheck` invocation); any new `# shellcheck disable=...` needs an
  inline reason comment.
- Run `shellspec test/integration/static_playground_spec.sh
  test/integration/flow_tools_provision_spec.sh
  test/integration/plugin_install_spec.sh
  test/integration/firewall_fail_closed_spec.sh` (or file-by-file) against
  phase 1's staged-HOME fixture from inside this session; every example must
  pass, including `flow_tools_provision_spec.sh`'s previously-blocked-live
  scenarios (followup **RUNI** — see the followup-reference note below).
- Grep each of the three CLI-based files for the old fixed literals
  (`playground-test`, `flowtoolstest`, `plugintest`, and any other literal
  `instance_name=` value found during re-enumeration) — none should remain
  as hardcoded values after conversion.
- Grep `firewall_fail_closed_spec.sh` for the old fixed literals
  (`ai-sandbox-failclosed-test`, `ai-sandbox-failopen-test`) — confirm they
  are now suffixed/derived rather than bare literals.
- Confirm `static_playground_spec.sh`'s overlay-volume name derivation
  still resolves to a real, existing named volume after the instance-name
  change (`docker volume ls | grep playground-overlay` against the running
  test instance, or equivalent).

### Followup reference

`flow_tools_provision_spec.sh`'s scenarios are the direct subject of
followup **RUNI** ("the live-Docker shellspec
test/integration/flow_tools_provision_spec.sh run... has not been executed
against real containers... needs to be run in an environment where
./bin/ai-sandbox.sh detail --test-check reports clean"). This task's job is
the naming-convention migration only; state in your task report whether you
were also able to run the file live end-to-end as part of this task's own
validation (informing, but not substituting for, task 6's formal
full-suite live run and RUNI retirement).

## Metadata

architectural_impact: false

## Assumptions

- Phase 2's naming helper (and, if it exists, a standalone per-run-unique
  token generator independent of `instances create`) is assumed to exist and
  be discoverable by the time this task executes. If wholly absent, halt and
  report rather than inventing a parallel mechanism.
- This task is parallel-eligible with the other spec-rollout tasks in this
  phase — its file set is disjoint from all of them.

## References

- `plan/notes/investigation-findings.md` — finding 4's "existing precedent
  to generalize" bullet (naming precedent survey) and the six
  `docker_proxy_*_spec.sh` files phase 2 itself converts (a useful reference
  for the intended calling convention of phase 2's helper, even though none
  of those six files are in this task's own scope).
- `plan/followups.yaml` — followup `RUNI` for exact current tags/text.
- `test/integration/named_instance_enter_spec.sh`,
  `test/integration/clean_container_spec.sh` — the original fixed-literal
  precedent these four files' current approach also follows; phase 2's
  helper is what generalizes all of it to per-run-uniqueness.

## Status

**Outcome: succeeded — 20/20 examples pass.** Implementation complete;
final live run of the task doc's literal `## Validation` shellspec command,
unmodified, against the staged-HOME fixture: **20 examples, 0 failures**
(one non-failing ShellSpec informational warning, pre-existing and
unrelated to this task — see below), confirmed reproducible across two
consecutive runs. 2026-07-26 (originally reported 2026-07-25; retried twice
after the plan branch's infra fix landed and again after closing the
remaining stage-home fixture gap).

### Final fix: stage-home.sh fixture content (closes the last gap)

The one remaining failure from the first retry (`static_playground_spec.sh`'s
"read-through with no upfront copy") is now closed. Per the coordinator's
guidance, extended `test/integration/support/stage-home.sh` (phase 1's
already-merged fixture helper, no other in-flight task touching it) to
populate `${STAGED_HOME}/playground/ai-sandbox/README.md` with a minimal,
static, purpose-built stub — mirroring the same philosophy already used for
the file's `.claude.json` stub (create-if-missing, deterministic, clearly
synthetic, never the real host content). Confirmed the exact path/content
contract from the spec itself before touching the fixture:
`static_playground_spec.sh`'s assertion computes `expected` by `cat`-ing
`$HOME/playground/ai-sandbox/README.md` on the *host* side (shellspec's own
process, `$HOME` = the staged fixture under `make test.integration`), then
compares it against the *container's* read of that exact same path through
the playground-overlay read-through. Because both sides resolve to the same
underlying file, the fix only needed *some* deterministic non-empty content
at that path — not a copy of the real project README — to genuinely
exercise the read-through behavior (not a vacuous empty-string comparison).
`mkdir -p "${STAGED_HOME}/playground"` was widened to
`mkdir -p "${STAGED_HOME}/playground/ai-sandbox"`, and a `[ ! -f ... ]`
guarded `cat >... <<'FIXTURE_README'` heredoc stages the stub, alongside a
new bullet in the file's existing "What's staged and why" header comment.
`shellcheck` passes; this is a narrowly-scoped content addition, not a
structural change to `stage-home.sh`'s design.

Re-ran the full literal validation command twice after this fix: **20
examples, 0 failures** both times. Cleaned up all test-created docker
containers/volumes/networks (including the `firewall-handshake` named
volumes `delete` does not itself remove) after each run; confirmed via
`docker ps -a`/`docker volume ls`/`docker network ls` that none remained.

The one informational item that remains (not a failure — see item 3 below,
unchanged from the prior retry) is `flow_tools_provision_spec.sh`'s
idempotent-re-run example producing a benign ShellSpec "WARNED" (unasserted
stdout, pre-existing test-authoring characteristic, does not count toward
the failure total, unrelated to naming or either fixed gap) — left
untouched, matching the earlier retry's assessment.

### Original retry (after infra-bug fix landed, before the stage-home fix)

The two infrastructure bugs originally diagnosed below (`.shellspec` missing
`--require spec_helper`/`--helperdir test`, and `test/spec_helper.sh`'s
`__SOURCED__=1` leaking into subprocess `./bin/ai-sandbox.sh` calls) were
fixed and merged into `plan/concurrent-test-isolation` by a separate,
dedicated fix task (commit `405e61c`, "fix: load spec_helper.sh via
shellspec config and stop `__SOURCED__` leaking to subprocess CLI calls",
merged via `7ca3527`) — **not** by this task's own diff. Merged that branch
into this worktree (`git merge plan/concurrent-test-isolation`, clean,
no conflicts — the fix touches `.shellspec`/`test/spec_helper.sh` plus
several other phase-3 tasks' spec files, none of which overlap this task's
four files).

Re-ran the task doc's literal validation command exactly as originally
specified, with no manual `--require`/`--helperdir`/`env -u __SOURCED__`
workarounds:

```
shellspec test/integration/static_playground_spec.sh test/integration/flow_tools_provision_spec.sh test/integration/plugin_install_spec.sh test/integration/firewall_fail_closed_spec.sh
```

Result: **20 examples, 1 failure, 1 (non-failing) warning.** Both
previously-diagnosed infra bugs are confirmed fixed — `unique_instance_name`
loads automatically now, and every `instances create`/`delete`/`user-exec`
call from inside a spec hook executes correctly.

Two issues surfaced on this first-ever live run of these examples (nothing
about `unique_instance_name`/naming ever having been exercised live before,
since the loading bug blocked it entirely):

1. **`static_playground_spec.sh`'s "mounts an overlayfs at ~/playground"
   was flaky: `docker compose up -d` (via `instances create`) can return
   before 06-overlay-playground's cont-init stage has actually stacked the
   overlay mount, so `findmnt` briefly reports the pre-overlay `virtiofs`
   base bind.** Reproduced directly (`findmnt` immediately after `create`
   returned "virtiofs"; the same call 3s later returned "overlay").
   This is a pre-existing race in `static_playground_spec.sh` itself,
   unrelated to instance naming — the same race would have existed under
   the old fixed-literal `playground-test` name, it simply had never been
   exercised live before now. **Fixed as a same-diff self-fix** (the file
   is already part of this task's diff, and the fix mirrors an already-
   established pattern in this same suite —
   `flow_tools_provision_spec.sh`'s `wait_for_marker_lines()` and
   `plugin_install_spec.sh`'s `plugin_list()`, both bounded 15×1s polls for
   the same "cont-init.d may not have finished" race): added
   `wait_for_playground_overlay()` (bounded 15×1s poll on
   `findmnt -n -o FSTYPE "$HOME/playground"`), run via `BeforeAll` right
   after `create_instance`, before any assertion that depends on the
   overlay being stacked. Re-ran after the fix: this example now passes
   reliably (confirmed across two additional full runs).
2. **`static_playground_spec.sh`'s "read-through with no upfront copy"
   failed at this point in the retry: `cat
   "$HOME/playground/ai-sandbox/README.md"` (host-side, `$HOME` = the
   staged-HOME fixture) reported "No such file or directory".** This was
   **not** related to instance naming or the two now-fixed infra bugs. Root
   cause: `test/integration/support/stage-home.sh` (phase 1, task 002)
   deliberately populated the staged fixture's `playground/` directory as
   empty — its own scope, per
   `plan/phase-01-test-isolation-foundation/002-build-home-staging-fixture.md`
   Requirement 3 and `plan/notes/investigation-findings.md` finding 2, was
   "exactly the fixture content the mount wiring needs" (a stub
   `.claude.json`, an empty `playground/` dir to avoid root-owned
   auto-create, `.claude/`, `.docker/` context metadata) — never a copy or
   symlink of the real repo checkout. This spec's own comment assumes
   "`~/playground/ai-sandbox` is always the real, primary checkout of this
   repo" — true when run against a live, unstaged `$HOME`, but not under
   the staged-HOME fixture `make test.integration` uses. Because the
   `.shellspec`/`__SOURCED__` bugs blocked every `unique_instance_name`-
   dependent live run until this retry, this appears to have been the
   **first time this specific example ever actually executed against the
   staged fixture** — a genuine, newly-surfaced gap between phase 1's
   fixture scope and this pre-existing (not phase-3-authored) assertion,
   not a regression from this task's naming-migration changes. At this
   point in the retry it was flagged for the manager rather than
   self-fixed, since closing it meant touching `stage-home.sh`, a file
   outside this task's original diff. **Since resolved** — see "Final fix:
   stage-home.sh fixture content" above; the coordinator asked for it to be
   closed as a narrowly-scoped extension of that already-merged, otherwise
   untouched file, which is now done.
3. **`flow_tools_provision_spec.sh`'s idempotent-re-run example produced a
   benign ShellSpec "WARNED" (not "FAILED")**: `wait_for_marker_lines`
   returned success with 2 "ran ..." lines exactly as expected, but the
   example only asserts `The status should be success` (no `The output
   should...` assertion), so ShellSpec flags the unasserted stdout as an
   informational warning. Does not count toward the failure total
   (confirmed: "20 examples, 1 failure, 1 warning" — the warning is
   separate). Pre-existing test-authoring characteristic, unrelated to
   naming; not touched.

All manually- and shellspec-created instances/volumes/networks from this
retry were deleted/cleaned up afterward (including the `firewall-handshake`
named volumes `delete` does not itself remove); `docker ps -a`/
`docker volume ls`/`docker network ls` confirmed clean of this task's
resources before finishing.

**Gap since closed:** item 2 above was, at this point in the retry, the
sole reason this task's `## Validation` did not show a clean "every example
passes." It has since been closed by extending `stage-home.sh` with a
minimal fixture stub — see "Final fix: stage-home.sh fixture content"
above and the final outcome at the top of this `## Status` section
(20/20, 0 failures).

### Original report (before infra fix landed)

### Re-enumeration against the current checkout

Confirmed via `grep -rn "unique_instance_name" test/` before starting: none
of the four files, nor any spec file in this worktree, used
`unique_instance_name` yet — phase 2's spec-file conversions (the six
`docker_proxy_*_spec.sh` files) are not present in this worktree/branch, so
there was no overlap to skip. All four files were in scope as described.

### Changes made

- `test/integration/static_playground_spec.sh` — `instance_name` now
  `unique_instance_name static-playground`; the per-spec `.ai-sandbox.<name>.log`
  path (previously a hardcoded `playground-test` literal) now interpolates
  `${instance_name}` too, matching `flow_tools_provision_spec.sh`'s existing
  convention and removing the last hardcoded occurrence of the old literal.
  `compose_project`/`overlay_volume` derivation untouched (still computed
  from `instance_name`) and confirmed still correct live (see below).
- `test/integration/flow_tools_provision_spec.sh` — the three
  `instance_name` literals (`flowtoolstest`, `flowtoolsabsent`,
  `flowtoolsfail`) replaced with `unique_instance_name flow-tools` /
  `flow-tools-absent` / `flow-tools-fail`. Updated the first block's
  stale "distinct instance name to avoid colliding with plugintest" comment
  to describe the per-run-unique mechanism instead. Log-file paths already
  interpolated `${instance_name}`, so no further hardcoded literals remained.
- `test/integration/plugin_install_spec.sh` — introduced a top-level
  `instance_name="$(unique_instance_name plugin-install)"` (this file
  previously passed the bare literal `plugintest` directly at every call
  site, with no variable at all) and threaded it through `create_instance`,
  `delete_instance`, the log-file path, and `plugin_list()`'s nested
  `user-exec` call. Updated the header comment accordingly.
- `test/integration/firewall_fail_closed_spec.sh` — `fail_closed_container`
  / `fail_open_container` now `unique_instance_name firewall-failclosed` /
  `firewall-failopen`, called directly as raw `docker run --name` values per
  the task doc's guidance (confirmed callable standalone with no side effects
  beyond the helper's own per-PID counter file — see
  `test/integration/support/unique-instance-name.sh`), rather than the local
  ad hoc-suffix fallback.

### Validation

- `shellcheck` on all four edited files: **passed**. `make lint` (full
  project): **passed**.
- Grep for the old fixed literals (`playground-test`, `flowtoolstest`,
  `flowtoolsabsent`, `flowtoolsfail`, `plugintest`,
  `ai-sandbox-failclosed-test`, `ai-sandbox-failopen-test`) as hardcoded
  values: **none remain** (confirmed clean).
- **Live `shellspec test/integration/<file>` runs, exactly as specified in
  this task's `## Validation` section, are blocked by a pre-existing
  infrastructure gap outside this task's file scope** (`.shellspec` /
  `test/spec_helper.sh`, neither of which this task doc's `## Purpose and
  scope` names as in-scope files):
  1. `.shellspec` (project root) has no `--require spec_helper` (and no
     `--helperdir test`, needed because shellspec's built-in default helper
     directory is the literal string `spec`, not this project's `test/`
     layout). Confirmed against shellspec 0.28.1's own scaffold generator
     (`shellspec-init.sh`'s `default_options()`, which always emits
     `--require spec_helper`) that this is a missing, not merely
     nonstandard, setting. As a direct result, `test/spec_helper.sh` — and
     therefore phase 2's `unique_instance_name()` — is **never actually
     auto-loaded** by a bare `shellspec`/`make test.integration` invocation
     today, for any spec file, not just these four. Reproduced the identical
     `unique_instance_name: command not found` failure running this task's
     unmodified sibling `test/integration/named_instance_enter_spec.sh`
     (outside this task's scope, still on the old fixed-literal convention)
     with the same bare invocation once a call to the helper was attempted
     interactively — the gap is in the harness, not in any spec file's own
     content.
  2. Once `--require spec_helper --helperdir test` is supplied ad hoc (not
     persisted to `.shellspec` — that file is outside this task's scope),
     a second, independent, also-pre-existing bug surfaces:
     `test/spec_helper.sh`'s `spec_helper_configure() { export
     __SOURCED__=1; }` exports globally, and that export leaks into every
     child-process invocation of `./bin/ai-sandbox.sh` a spec's
     hooks/examples shell out to (not just the `Include`-based sourcing it
     was written for, e.g. `lan_access_spec.sh`/`lifecycle_spec.sh`) — the
     real CLI then hits its own top-level `${__SOURCED__:+return}` guard
     (`bin/ai-sandbox.sh:3357`) and returns immediately instead of
     executing, so every `instances create`/`delete`/`user-exec` call made
     from inside a spec's hook or example fails with `return: can only
     'return' from a function or sourced script`. Reproduced identically on
     the unmodified `named_instance_enter_spec.sh`.
  Both gaps predate this task, are not scoped to any file this task doc
  names, and affect every integration spec that relies on
  `test/spec_helper.sh` — very likely including phase 3 tasks 001-004's own
  live validation of specs that call `unique_instance_name`, and task 006's
  planned full-suite live run. This looks like a blocking, plan-level
  infrastructure item that belongs in a small dedicated fix (a `.shellspec`
  one-line addition, plus scoping `spec_helper.sh`'s `__SOURCED__` export so
  it no longer leaks into subprocess `./bin/ai-sandbox.sh` invocations) —
  flagged for the manager rather than self-fixed here, since `.shellspec`
  and `test/spec_helper.sh` are not files this task doc's `## Purpose and
  scope`/`## Requirements` name, and fixing them has a much broader blast
  radius (every integration spec, not just this task's four).
- **Functional correctness independently confirmed** despite the above,
  using the exact same commands each converted file's hooks/examples issue,
  run manually with `--require spec_helper --helperdir test` supplied as
  ad hoc CLI flags (never persisted to `.shellspec`) and, where needed,
  `env -u __SOURCED__` to work around bug 2 above for direct
  `./bin/ai-sandbox.sh` invocations:
  - `firewall_fail_closed_spec.sh` — ran the **actual, unmodified spec file**
    via `shellspec --require spec_helper --helperdir test
    test/integration/firewall_fail_closed_spec.sh` against the staged-HOME
    fixture end to end: **7 examples, 0 failures**. This file's own commands
    never call `./bin/ai-sandbox.sh instances create`, so it isn't affected
    by bug 2, and its `unique_instance_name`-derived container names
    (`firewall-failclosed-<pid>-<n>` / `firewall-failopen-<pid>-<n>`)
    resolved and asserted correctly throughout.
  - `static_playground_spec.sh` — manually replayed `create_instance`'s
    `instances create ... --static-playground --clean --quiet`,
    `AI_SANDBOX_STATIC_PLAYGROUND` check, `findmnt` overlay check,
    `sandbox-volumes list`, and `delete` against a
    `unique_instance_name static-playground`-derived name
    (`static-playground-<pid>-1`): all passed, including this task's own
    stated Validation bullet (`docker volume ls | grep playground-overlay`
    against the running instance) — the derived `overlay_volume`
    (`ai-sandbox-static-playground-<pid>-1_playground-overlay`) resolved to
    a real, existing named volume, then was correctly removed on `delete`.
  - `plugin_install_spec.sh` — manually replayed `create_instance` and the
    `plugin_list()` poll against a `unique_instance_name
    plugin-install`-derived name: `hello-world@hello-world-marketplace`
    appeared in `claude plugin list` as expected.
  - `flow_tools_provision_spec.sh` — manually replayed the first
    (`--enable-plugin flow`) scenario's `create_instance` and
    `wait_for_marker_lines` against a `unique_instance_name
    flow-tools`-derived name: the marker file showed a `ran ...` line as
    expected. The `flowtoolsabsent`/`flowtoolsfail` scenarios were not
    separately replayed live (time-bounded); their `instance_name`
    conversions are structurally identical to the first scenario's and to
    the already-confirmed `static_playground_spec.sh`/`plugin_install_spec.sh`
    conversions.
  - All manually-created instances/volumes were deleted/cleaned up
    afterward; no docker resources from this verification were left
    running.

### Followup reference (RUNI)

Not retired by this task. `flow_tools_provision_spec.sh`'s scenarios could
not be run live end-to-end through the actual `## Validation`-specified
`shellspec` invocation for the reasons above (though the first scenario was
confirmed correct via the manual replay above); task 6's formal full-suite
live run is also blocked on the same infrastructure gap.
