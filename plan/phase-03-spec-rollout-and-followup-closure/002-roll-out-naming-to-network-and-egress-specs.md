# Roll Out Naming to Network and Egress Specs

## Purpose and scope

Convert a batch of integration specs that currently provision the shared,
unnamed default sandbox instance to instead use phase 2's per-run-unique
naming convention/helper, closing the "spec teardown-target correctness" gap
(a concurrent sibling run's `BeforeAll`/`AfterAll` no longer tears down
another run's container). At task-authoring time (before phase 1/phase 2
land), this batch is confirmed to be: `test/integration/add_host_spec.sh`,
`test/integration/allow_egress_spec.sh`,
`test/integration/network_allow_spec.sh`,
`test/integration/host_access_spec.sh`, and
`test/integration/lan_access_spec.sh`. **Re-enumerate this list against the
current checkout before starting** — confirm each file still provisions the
bare, unnamed default instance (grep for `./bin/ai-sandbox.sh start`/`stop`
calls with no instance name preceding the verb) rather than trusting this
list verbatim; phase 1 and phase 2 land before this task runs and may have
touched these files incidentally.

This is standard developer implementation work (no dedicated skill beyond
edit-and-validate); governed by the generic developer role and this
project's shellcheck/shellspec conventions.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged, so this task's validation can run these specs
  live.
- Phase 2's per-run-unique sandbox-instance-naming convention/helper must be
  landed and merged. As of this task's authoring, phase 2's task doc
  (`../phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md`)
  specifies a `unique_instance_name <label>` function (expected home:
  `test/spec_helper.sh`, or `test/integration/support/unique-instance-name.sh`
  sourced from it) that echoes a name unique to this test-run process (PID +
  per-run counter), already validated against `validate_sandbox_name()`'s
  `^[a-z0-9][a-z0-9_-]*$` pattern and the 40-character length cap —
  re-verify the actual landed function name/signature against the checkout
  before converting these files.

### For each file in the (re-verified) batch

- Replace the bare, unnamed `start`/`stop` (and any `user-exec`/passthrough
  calls implicitly targeting the default instance) with a call to
  `unique_instance_name <label>` (a distinct, descriptive label per file,
  e.g. `add-host`, `allow-egress`, `network-allow`, `host-access`,
  `lan-access`), following the existing precedent shape already in the suite
  (`named_instance_enter_spec.sh`'s `enter-test`, `clean_container_spec.sh`'s
  `credtest`, both via `instances create <name> [options]` then `<name>
  delete --quiet`), generalized to the per-run-unique name rather than a
  fixed literal.
- Preserve every file's existing test semantics (profile flags, egress
  rules, `--add-host` values, marketplace refs, host-listener setup/teardown
  in `host_access_spec.sh`, etc.) — this is purely a scoping change. Do not
  alter assertions, timing, or comments beyond what's needed to thread the
  instance name through.
- Several of these files run multiple `BeforeAll`/`AfterAll` pairs across
  nested `Describe` blocks with distinct capability combinations (e.g.
  `allow_egress_spec.sh`'s IP/hostname/multiple-egress variants,
  `network_allow_spec.sh`'s profile and marketplace variants,
  `lan_access_spec.sh`'s/`host_access_spec.sh`'s on/off pairs). Each such
  pair needs its own instance name (or a shared per-file name reused across
  the file's nested blocks, whichever matches how phase 2's helper is
  designed to be called — check phase 2's own converted specs for the
  intended granularity before deciding).
- `host_access_spec.sh` has an outer-scope `stop_host_listener`/
  `start_host_listener` `BeforeAll`/`AfterAll` pair unrelated to the
  container instance itself (a host-side TCP listener for the
  `host.docker.internal` reachability assertions) — leave that mechanism
  untouched; only the container instance provisioning needs renaming.
- Confirm `instances create <name> ...` is used (not `<name> start`) for
  any name being freshly provisioned, per the verb-gating behavior
  documented in `clean_container_spec.sh`'s comments
  (`parse_options()` Phase 3.5: a per-instance verb like `start` against a
  name that doesn't already resolve to a known instance/profile is
  rejected).

## Validation

- `shellcheck` must pass on every edited file (`make lint` or a direct
  `shellcheck` invocation); any new `# shellcheck disable=...` needs an
  inline reason comment per project convention.
- Run `shellspec test/integration/add_host_spec.sh
  test/integration/allow_egress_spec.sh test/integration/network_allow_spec.sh
  test/integration/host_access_spec.sh test/integration/lan_access_spec.sh`
  (or file-by-file) against phase 1's staged-HOME fixture from inside this
  session; every example must pass.
- Grep each edited file afterward for any remaining bare
  `./bin/ai-sandbox.sh start`/`stop`/`user-exec` call with no instance name
  preceding the verb — none should remain (the outer `host_access_spec.sh`
  host-listener helpers are the one legitimate exception, since they don't
  touch the sandbox CLI at all).
- If the re-enumeration in Purpose and scope turns up additional or fewer
  files than the five listed (e.g. a file already converted by phase 2, or a
  new default-instance spec added since plan authoring), adjust scope
  accordingly and note the discrepancy in the task report rather than
  silently deviating from what's reported.

## Metadata

architectural_impact: false

## Assumptions

- Phase 2's naming helper is assumed to exist and be documented/discoverable
  by the time this task executes. If absent, halt and report rather than
  inventing a parallel naming scheme.
- This task is parallel-eligible with the other spec-rollout tasks in this
  phase (`convert-container-spec-and-fix-volume-drift-assertions`,
  `roll-out-naming-to-capability-and-proxy-specs`,
  `serialize-anonymous-instance-lifecycle-specs`,
  `migrate-already-named-specs-to-per-run-unique-convention`) — its file set
  is disjoint from all of them, so no merge conflicts are expected regardless
  of dispatch order.

## References

- `plan/notes/investigation-findings.md` — finding 4 (shared-resource
  collisions independent of HOME) for the original spec-enumeration
  rationale and grep signal.
- `test/integration/named_instance_enter_spec.sh`,
  `test/integration/clean_container_spec.sh` — naming precedent to
  generalize through phase 2's helper.
