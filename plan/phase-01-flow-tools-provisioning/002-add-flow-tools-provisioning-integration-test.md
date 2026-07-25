# Add Integration Test For Flow Tools Provisioning

## Purpose and scope

Add ShellSpec integration-test coverage (`test/integration/`) for the
`docker/rootfs/etc/cont-init.d/11-flow-tools-provision` stage added by task
001, following this project's existing integration-test conventions (see
`test/integration/plugin_install_spec.sh` for the closest precedent: a
`file://` test-fixture marketplace, `instances create --add-marketplace
... --enable-plugin ...`, then polling `user-exec` for the expected
in-container effect). No standard skill covers this; it is ordinary
ShellSpec integration-test authoring within this project's established
pattern.

## Requirements

### 1. Test fixture

Add `test/fixtures/plugins/fake-flow-marketplace/`, structured exactly like
`test/fixtures/plugins/hello-world-marketplace/` (`.claude-plugin/marketplace.json`
declaring a plugin named `flow` sourced from `./plugins/flow`, plus
`plugins/flow/.claude-plugin/plugin.json`), **plus** — the part
`hello-world-marketplace` doesn't need — a repo-root `scripts/`
directory containing a trivial, network-free
`scripts/provision-flow-tools.sh`:

```sh
#!/bin/sh
# Test double for sdlcforge/flow's real provisioning script. Writes a marker
# file so the integration test can assert this ran, and appends on every
# invocation so a re-run (idempotency check) is distinguishable from a
# single run without needing any other side effect.
set -eu
echo "ran $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> /tmp/flow-tools-provision-marker
```

Make it executable (`chmod +x`) and commit it as such (`git update-index
--chmod=+x` if the working tree doesn't already reflect it after `chmod`).

Name the fixture's marketplace something distinct from any real developer's
own `flow@sdlcforge` (e.g. `"name": "fake-flow-marketplace"` in
`marketplace.json`) — task 001's script design deliberately loops over every
`flow@<marketplace>` match rather than assuming exactly one, precisely
because a `mirror`-mode dev host may already have a real `flow@sdlcforge`
enabled independently of this test's own fixture (this is expected,
pre-existing behavior of `mirror` mode's host-state visibility, not
something this test needs to suppress — just something its assertions must
not be confused by: assert on the marker file this fixture's own script
writes, not on the absence of any other `flow@*` activity).

### 2. Integration spec

Add `test/integration/flow_tools_provision_spec.sh`, modeled on
`plugin_install_spec.sh`'s `BeforeAll`/`AfterAll` named-instance pattern (use
a distinct instance name, e.g. `flowtoolstest`, to avoid colliding with
`plugintest`/other named instances other specs create). Cover:

- **Enabled case.** `instances create flowtoolstest --clean --quiet
  --add-marketplace "file://${PWD}/test/fixtures/plugins/fake-flow-marketplace"
  --enable-plugin flow`, then poll (same 15-attempt/1s-sleep pattern as
  `plugin_install_spec.sh`'s `plugin_list()`, since `cont-init.d` completion
  is not synchronized with `docker compose up -d` returning — see that
  spec's comment) for `/tmp/flow-tools-provision-marker` to exist inside the
  container via `user-exec`. Assert it exists and contains at least one
  `ran ...` line.
- **Idempotent re-run.** Recreating or restarting the same instance (or
  re-triggering the stage another way appropriate to this project's
  container lifecycle — check whether `ai-sandbox <name> stop` +
  `start` re-runs `cont-init.d`, which it should since s6 stages run fresh
  on every container start) should append a second `ran ...` line rather
  than erroring — assert the marker file ends up with 2 lines, not that the
  stage merely doesn't crash.
- **Absent case.** A plain instance created with no `flow`-named plugin
  enabled (the project's existing default/bare `instances create` fixture,
  or a fresh minimal instance) never creates
  `/tmp/flow-tools-provision-marker` — assert its absence. Be mindful that
  on a `mirror`-mode dev host with a *real* `flow@sdlcforge` already enabled
  on the host, this "absent" case cannot actually be constructed under
  `mirror` mode (the real flow plugin would already be enabled via host
  mirroring, independent of this test). Use `--mode static` for this
  specific assertion so no host `~/.claude` state leaks in, matching how
  other specs in this suite isolate mode-sensitive assertions (check
  `static_playground_spec.sh` for the project's existing `--mode static`
  usage pattern before writing this).
- **Non-fatal-on-failure.** Point `--add-marketplace` at a fixture variant
  (or a second fixture) whose `plugins/flow` is enabled but whose
  `scripts/provision-flow-tools.sh` exits non-zero (e.g. `exit 1`) or is
  missing entirely — assert the container still finishes booting
  successfully (e.g. `ai-sandbox <name> detail --test-check` still passes,
  or an ordinary `user-exec` command still succeeds) rather than the whole
  container failing to start. This is the single most important assertion
  in this task, given `plan/overview.md` finding 5 (`S6_BEHAVIOUR_IF_STAGE2_FAILS=2`):
  a regression here would silently break every container on this host, not
  just flow's own tooling.

Add `AfterAll` cleanup deleting every named instance this spec creates,
matching `plugin_install_spec.sh`'s `delete_instance()` convention, so a
failed run doesn't leak containers into subsequent spec runs.

## Validation

- `shellspec test/integration/flow_tools_provision_spec.sh` passes when run
  after `./bin/ai-sandbox.sh status --test-check` reports clean (per this
  project's `make test.integration` gate — see `AGENTS.md`/root `CLAUDE.md`'s
  build/test section).
- `make lint` passes for the new fixture script and spec file (shellcheck
  covers `test/`).
- Confirm the fixture's `scripts/provision-flow-tools.sh` is committed with
  the executable bit set (`git ls-files -s
  test/fixtures/plugins/fake-flow-marketplace/scripts/provision-flow-tools.sh`
  should show mode `100755`).
- Confirm the non-fatal-on-failure case is actually exercised — do not skip
  it as "hard to construct"; it is the task's highest-value assertion.

## Assumptions

- Task 001's script is already merged/available in this working tree before
  this task starts (sequential dependency; not parallel-eligible with task
  001).
- The project's existing `make test.integration` gate (host-side
  `claude`/plugin-worker preflight) applies unchanged; this task adds no new
  preflight requirement.

## References

- `test/integration/plugin_install_spec.sh` — primary structural precedent
  (fixture shape, polling pattern, named-instance `BeforeAll`/`AfterAll`).
- `test/integration/static_playground_spec.sh` — precedent for `--mode
  static` usage in a spec, needed for this task's "absent case" isolation.
- `test/integration/container_boot_spec.sh` — general boot-success assertion
  precedent, useful for the non-fatal-on-failure case.
- `test/fixtures/plugins/hello-world-marketplace/` — the fixture directory
  shape to mirror.

## Status

Implementation outcome: **succeeded** (implementation complete; the live
`shellspec` boot-based checks could not be executed in this run's environment
— see below). Date: 2026-07-25.

- Added `test/fixtures/plugins/fake-flow-marketplace/` (marketplace.json +
  `plugins/flow/.claude-plugin/plugin.json` + executable
  `scripts/provision-flow-tools.sh`, exact test-double text per this doc's
  Requirements).
- Added a second fixture, `test/fixtures/plugins/fake-flow-marketplace-failing/`
  (same shape, `scripts/provision-flow-tools.sh` unconditionally `exit 1`),
  to exercise the non-fatal-on-failure case — Requirements section 2
  explicitly sanctions "a fixture variant (or a second fixture)"; a second
  fixture was chosen over a fixture flag/variant mechanism because this
  project's existing fixtures (`hello-world-marketplace`) have no precedent
  for a single fixture behaving two different ways, and a second fixture
  keeps each fixture's `scripts/provision-flow-tools.sh` a fixed, readable
  file rather than parameterized at test time.
- Added `test/integration/flow_tools_provision_spec.sh` with three nested
  `Describe` blocks, each with its own named instance
  (`flowtoolstest`/`flowtoolsabsent`/`flowtoolsfail`) and scoped
  `BeforeAll`/`AfterAll` create/delete pair, covering all four named cases
  (enabled, idempotent re-run via `stop`+`start`, absent under `--mode
  static`, and non-fatal-on-failure via a bounded poll on the container's own
  boot log for `legacy-services successfully started`, mirroring
  `container_boot_spec.sh`'s `wait_for_full_boot`).
- Renamed the three per-scenario `create_instance`/`delete_instance` helper
  pairs to instance-scoped names (`create_flowtoolstest_instance`, etc.)
  after `make lint` flagged the reused names with SC2329: because Describe
  blocks are not real bash scopes, three same-named function definitions
  shadow each other at the flat-bash level shellcheck analyzes, so the
  earlier two would be genuinely dead code — this is a same-diff self-fix
  within the file the task itself required.

Validation:
- `make lint` — passed (see `validation_results`).
- `git ls-files -s` on both fixtures' `scripts/provision-flow-tools.sh` —
  both show mode `100755`.
- `npx shellspec --syntax-check` and `npx shellspec --dry-run` on the new
  spec file — both passed; dry-run reports exactly the expected 5 examples.
- `shellspec test/integration/flow_tools_provision_spec.sh` run after
  `./bin/ai-sandbox.sh detail --test-check` reports clean — **not run**.
  `detail --test-check` fails in this run's environment because this task
  agent is itself executing as a nested Flow dispatch alongside
  multiple sibling `claude --agent flow-manager` sessions and
  `flow-mcp`/`claude-mem` worker processes on the same host — a genuine,
  environmental host-side `claude`/plugin-worker conflict per the project's
  own preflight gate (`src/plugin-conflicts.sh`), not a defect in this
  task's implementation. Per the dispatching skill's explicit guidance for
  this scenario, this was not bypassed (e.g. via
  `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`); the live-boot checks remain unverified
  by this run and are flagged for the manager to re-run in a clean
  environment (e.g. CI, or a host with no other live Flow sessions).
