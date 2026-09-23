# Gate Npm Registry Allow-List On Binary Absence

## Purpose and scope

This task fixes a **major security finding** from Phase 2's boundary-gate security review of task 001 (AK1Z, `001-allow-list-npm-registry.md`). This is security-critical egress-boundary work, not a quick patch — the `## Procedure` in the security role's standards applies with the same rigor Phase 1's firewall work used.

Task 001 added an unconditional, per-boot `getent`-resolved allow-list entry for `registry.npmjs.org` to `docker/init-firewall.sh`, following the existing `proxy.golang.org` pattern. The review found that `registry.npmjs.org` resolves to a set of shared Cloudflare anycast IPs (12 addresses observed, `104.16.0.34`–`104.16.11.34`). Cloudflare routes HTTPS by SNI/Host header, not by destination IP — a per-IP `ACCEPT` rule to a shared Cloudflare edge address is therefore not scoped to `registry.npmjs.org` traffic specifically; it is effectively an `ACCEPT` for **any** hostname an attacker can get Cloudflare to proxy from that same edge (including a hostname on a free Cloudflare account), for the whole container lifetime.

The rule's only real consumer, `docker/rootfs/etc/cont-init.d/05-install-claude`'s `bun install` fallback, is a no-op on every image built from the current `docker/Dockerfile.base` — layer 10 already pre-installs the `claude` binary at build time, so the fallback path this rule was added for essentially never executes in a normal image. The unconditional rule therefore widens every sandbox's default egress-allow surface to serve a code path that normally never runs.

The decision (2026-09-23, this session): gate the rule on the fallback actually being reachable — add it only when the image's pre-baked `claude` binary is absent — rather than leaving it unconditional and accepting the SNI-fronting residual undocumented.

In scope:

- `docker/init-firewall.sh`: make the `registry.npmjs.org` allow-list entry (added in section 2.6 by task 001) conditional on the pre-baked `claude` binary's absence, using the same path `05-install-claude` itself checks.
- Passing whatever signal `init-firewall.sh` needs to make that check (an environment variable set by the sidecar/compose, or an equivalent mechanism already used elsewhere in this codebase for build-time-vs-runtime state).
- `test/integration/container_spec.sh`: update or add coverage proving the entry is present only when the binary is absent, and absent (unreachable) when it is pre-baked — matching the image variants this project already builds.
- `README.md` and `docs/ai-sandbox-profiles-spec.md`/`docs/architecture.md`: correct the default-allow-list wording task 001 wrote (it currently describes the entry as unconditional) to describe the conditional behavior, and note the SNI-fronting rationale briefly in the Rule shape section so a future editor doesn't "simplify" it back to unconditional.

Out of scope:

- Changing which host(s) are allow-listed (still exactly `registry.npmjs.org`, and bun's own registry host if task 001 found it distinct).
- Any CIDR validation floor (`RbKz`, already decided against, elsewhere in this plan).
- Fixing `05-install-claude`'s own fallback logic.
- The `proxy.golang.org` entry, which has a similar shared-front-end property per the review's notes — out of scope unless you find it trivially shares this task's mechanism; if so, note it for the manager rather than widening this task's diff.

## Requirements

1. **Determine how to detect binary absence from inside `init-firewall.sh`.** The sidecar container runs the same image as `ai-sandbox` but is a separate container (`docker/docker-compose.yaml`'s `firewall-init` service). Investigate whether the sidecar can see the same filesystem layer (it may not, depending on how the image is built) and, if not, find the cleanest existing mechanism in this codebase for passing a build-time fact into the sidecar's environment (e.g. an `ENV` baked into the image at the same layer that installs the binary, readable by both containers since they share the image). Record what you find and why in the report.
2. **Gate the rule.** In `docker/init-firewall.sh`'s section 2.6, only add the `registry.npmjs.org` `${STAGE_OUTPUT}` entries when the detected signal says the binary is absent. When present, skip the entry entirely (no rule added, not just an unused variable).
3. **No change to the staging-chain mechanism.** The entry, when added, still follows Phase 1 task 003's atomic-promote pattern (append to `${STAGE_OUTPUT}`, never directly to `OUTPUT`).
4. **Tests.** `test/integration/container_spec.sh` (or a new spec) proves both states: build/run a variant where the binary is pre-baked and assert `registry.npmjs.org` is **not** reachable; build/run (or reuse an existing fixture for) a variant where it is absent and assert it **is** reachable, exactly as task 001's own example already did. If building a second image variant is prohibitively slow for the test suite, a unit-level test of `init-firewall.sh`'s own conditional logic (stubbing the detection signal) plus one integration example against the current, real image (which pre-bakes the binary, so it should assert `registry.npmjs.org` is now unreachable) is an acceptable substitute — justify the choice in the report.
5. **Docs.** Correct README.md's default-allow-list wording, `docs/ai-sandbox-profiles-spec.md`'s `network.allow` table row and the `web-search` "Absence" paragraph (task 001's edits), and `docs/architecture.md`'s "Rule shape" paragraph, to state the entry is conditional and why (briefly note the SNI-fronting/shared-edge rationale so it reads as a deliberate choice, not an oversight).

## Validation

- `make lint` and `make test.unit` pass.
- The updated/new integration example(s) pass, proving both the present-binary (rule absent) and absent-binary (rule present, `registry.npmjs.org` reachable) states.
- Run against the current, real (binary pre-baked) image: `curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://registry.npmjs.org/` from inside the sandbox now returns a connection failure (blocked), not `200` — the opposite of task 001's own validation, which is the point of this task.
- `grep -n "GitHub + Anthropic\|registry.npmjs.org" README.md docs/ai-sandbox-profiles-spec.md docs/architecture.md` shows wording consistent with the new conditional behavior.

## Metadata

architectural_impact: true

## Assumptions

- The `claude` binary's pre-baked path is the same one `05-install-claude` already checks (task 001's Status section should record the exact path it verified against; use that, don't re-derive).
- A build-time signal (image layer / `ENV`) is preferable to a runtime filesystem check from the sidecar, if the sidecar cannot see the `ai-sandbox` container's filesystem — verify which is actually true for this project's image/compose topology before choosing.

## References

- Phase 2 boundary-gate security review, finding `security-002` (major, medium confidence): npm registry allow-list opens shared Cloudflare anycast IPs reachable via SNI-fronting.
- `plan/phase-02-decided-followup-fixes/001-allow-list-npm-registry.md`: the original AK1Z implementation and its Status section (empirical host verification, the exact binary path `05-install-claude` checks).
- `docker/init-firewall.sh` section 2.5 (`proxy.golang.org`, the pattern this task's gate mechanism should stay consistent with) and section 2.6 (the entry this task gates).
- `docker/rootfs/etc/cont-init.d/05-install-claude`: the fallback this rule exists to serve.
- `docker/Dockerfile.base`: the layer that pre-installs the `claude` binary.

## Checkpoint hints

- After the detection mechanism is chosen and verified against both a pre-baked and non-pre-baked build.
- After the gate is wired in and the integration spec(s) are green.
- After the doc corrections.

## Status

**Outcome:** succeeded. **Date:** 2026-09-23.

**Requirement 1 (detection mechanism).** Investigated whether the
`firewall-init` sidecar (`docker/docker-compose.yaml`) can see the same
filesystem fact `docker/rootfs/etc/cont-init.d/05-install-claude` checks
(`${HOST_HOME}/.bun/bin/claude`, layer 10 of `docker/Dockerfile.base`).
Finding: yes, directly, with no new env var or compose plumbing needed.
`network_mode: "service:ai-sandbox"` only shares the *network* namespace; the
sidecar is otherwise its own container, with its own filesystem — but that
filesystem comes from the exact same image tag as `ai-sandbox`
(`${AI_SANDBOX_IMAGE_TAG:-ai-sandbox:full}`, identical on both services), and
neither service mounts anything over `${HOST_HOME}/.bun`. Docker's layered
filesystem model means every container started from the same image tag,
without an overriding volume, sees the identical baked file — this is not
project-specific behavior, so it was confirmed with a minimal scratch
image/two-container test (build one image that bakes an executable marker
file under a build-arg `ENV`-derived path, then `docker run` it twice with no
shared volume) rather than a full rebuild of this project's multi-layer
image; both runs saw the file. `HOST_HOME` itself is already a baked `ENV`
(`docker/Dockerfile.base`), not a runtime-only var, so it's present in the
sidecar the same way it is in `ai-sandbox`. Chose a direct filesystem check
(`_claude_binary_prebaked()` in `docker/init-firewall.sh`, checking
`[ -x "${HOST_HOME}/.bun/bin/claude" ]`) over adding a new `ENV`/compose var:
simpler, no coordination/staleness risk between the value and the actual
build, and reads the identical fact 05-install-claude itself checks, at the
identical path. Unset/empty `HOST_HOME` is treated as "binary present" (rule
skipped) — a detection failure narrows the egress surface rather than
widening it, matching this task's whole point.

**Requirement 2 (gate the rule).** `docker/init-firewall.sh` section 2.6 now
wraps the `registry.npmjs.org` resolution/allow-list block in
`if _claude_binary_prebaked; then <skip, log> else <resolve + allow-list, as
before> fi` — no entry is added at all when the binary is pre-baked, not
just an unused variable. `_claude_binary_prebaked()` is defined alongside
the file's other helpers, with a `${__SOURCED__:+return}` guard placed
immediately before the `case "${1:-}"` dispatch (mirroring `src/index.sh`'s
own established `__SOURCED__` idiom) so a unit spec can `Include` the file
and exercise the predicate without running any `iptables`/`getent` command.

**Requirement 3 (staging-chain mechanism).** Unchanged: the entry, when
added, still appends to `${STAGE_OUTPUT}` only, per Phase 1 task 003's
atomic-promote pattern — the `if`/`else` wraps the existing
resolve-then-append block verbatim.

**Requirement 4 (tests).** Used the task doc's own named substitute rather
than building a second image variant: (a) a new unit spec,
`test/unit/init_firewall_npm_registry_gate_spec.sh`, `Include`s
`docker/init-firewall.sh` (via `test/spec_helper.sh`'s existing
`__SOURCED__=1`) and exercises `_claude_binary_prebaked()` directly against a
stubbed `HOST_HOME`/binary path — present+executable, absent, present but
non-executable, and unset/empty `HOST_HOME` (fail-closed default) — 5
examples, all passing; (b) `test/integration/container_spec.sh`'s existing
AK1Z reachability example was converted (not left alongside) to assert the
opposite outcome against the project's current, real image, which always
pre-bakes `claude`: `blocks egress to registry.npmjs.org when the claude
binary is pre-baked (security-002)` now asserts the curl call does **not**
succeed (mirroring the existing `blocks egress to a disallowed host`
example's shape/skip-guard). Building and booting a second image variant
with the binary genuinely absent (e.g. a Dockerfile without layer 10) was
judged prohibitively slow for the suite for a path this task's own Purpose
section already establishes as normally unreachable in every shipped image
today, and the unit spec already gives direct, fast coverage of the actual
conditional logic the gate depends on — matching the task doc's own named
acceptable substitute.

**Requirement 5 (docs).** `README.md`'s "Network access" intro,
`docs/ai-sandbox-profiles-spec.md`'s `network.allow` YAML example comment,
its `network.allow` table row, and its `web-search` "Absence" paragraph, and
`docs/architecture.md`'s "Rule shape" paragraph were all updated to state the
`registry.npmjs.org` entry is conditional (added only when the image's
pre-baked `claude` binary is absent) rather than unconditional.
`docs/architecture.md`'s paragraph also states the SNI-fronting/shared-edge
rationale briefly, matching `docker/init-firewall.sh` section 2.6's own
(considerably fuller) in-code rationale, so a future editor sees why the
entry can't just be "simplified" back to unconditional.

**Validation summary:**
- `make lint`: passed, zero shellcheck findings across the full file set
  (including the two new/modified spec files).
- `make test.unit`: 712 examples, 0 failures (includes the 5 new
  `init_firewall_npm_registry_gate_spec.sh` examples).
- `shellspec test/integration/container_spec.sh` (staged HOME, per this
  project's own isolation convention): 33 examples, 1 failure, 3 warnings.
  The new/modified `registry.npmjs.org` example passed (warning-only, same
  stdout/stderr-content-not-asserted shape as the pre-existing `blocks
  egress to a disallowed host` example): `curl` to
  `https://registry.npmjs.org/` timed out (exit 28, `000`) against the
  current, real, binary-pre-baked image — the intended, opposite-of-task-001
  outcome. The one failure, `SSH agent forwarding authenticates to
  github.com over SSH` (port 22 connection timeout), is unrelated to this
  task's diff: section 2 (GitHub's CIDR allow-list, ports 22/443/80) was not
  touched by this change, and task 001's own Status section recorded `0
  failures` for this same file. Flagged below rather than investigated
  further, since fixing it is out of this task's scope regardless of cause.
- Ran the task doc's own literal validation command against the running,
  binary-pre-baked instance during the `container_spec.sh` run above:
  `curl -sS --max-time 5 -o /dev/null -w '%{http_code}'
  https://registry.npmjs.org/` → connection failure (curl exit 28, `000`),
  not `200` — confirmed inverted from task 001's own validation, as intended.
- `grep -n "GitHub + Anthropic\|registry.npmjs.org" README.md
  docs/ai-sandbox-profiles-spec.md docs/architecture.md` → every match now
  describes the conditional behavior (verified by inspection; no stale
  unconditional wording remains).

**Assumptions applied:** used `${HOST_HOME}/.bun/bin/claude` as the pre-baked
path, matching `05-install-claude`'s own `CLAUDE_BIN` variable exactly (no
re-derivation, per this task's own `## Assumptions`). Confirmed a build-time
signal is not even necessary as a *separate* var — the sidecar already has
direct, reliable filesystem access to the same image-baked fact, per
Requirement 1 above, which resolves this task's second `## Assumptions` bullet
in the "direct check, no new plumbing" direction rather than the "new ENV"
direction it anticipated as the fallback.

**Files touched:**
- `docker/init-firewall.sh` — added `_claude_binary_prebaked()` and a
  `${__SOURCED__:+return}` sourcing guard (test hook only, no-op in every real
  invocation); gated the `registry.npmjs.org` block (section 2.6) on it;
  updated that block's header comment and the file's top-of-file "ADDING A
  FUTURE ALLOW-LIST ENTRY" note.
- `test/unit/init_firewall_npm_registry_gate_spec.sh` — new; unit coverage
  for `_claude_binary_prebaked()`.
- `test/integration/container_spec.sh` — converted the AK1Z reachability
  example to assert the gated (blocked, binary-pre-baked) outcome.
- `README.md`, `docs/ai-sandbox-profiles-spec.md`, `docs/architecture.md` —
  corrected the default-allow-list wording to describe the conditional
  behavior; `docs/architecture.md` additionally states the SNI-fronting
  rationale.
