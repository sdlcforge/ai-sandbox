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

(to be filled in by the implementing agent)
