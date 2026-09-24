# Firewall Consume GitHub Range List

## Purpose and scope

This is the first half of the `vqQr` fix (corroborated by `BC7Q`). Replace `docker/init-firewall.sh`'s three static `140.82.112.0/20` GitHub rules with rules driven by a list of GitHub-published IPv4 CIDRs, delivered in a new environment variable, `AI_SANDBOX_GITHUB_CIDRS`. The existing `/20` stays as an unconditional floor. Wire the variable onto the `firewall-init` sidecar service only.

This task defines the **contract**: variable name, format, and wiring. Sibling task 002 produces the value host-side. The design and evidence are in `plan/notes/github-egress-design.md`.

No standard Flow skill covers this. Follow the Requirements below.

Files expected to change: `docker/init-firewall.sh`, `docker/docker-compose.yaml` (the `firewall-init` service's `environment:` only), and a new `test/unit/init_firewall_github_ranges_spec.sh`. Out of scope:
- the host-side sourcing of the list (task 002);
- any change to the Anthropic, proxy.golang.org, or registry.npmjs.org rules;
- resolving followup `KMrt`.

## Requirements

1. **Contract.**
   - `AI_SANDBOX_GITHUB_CIDRS` is a `|`-joined list of IPv4 addresses or IPv4 CIDRs, using the same `|` convention as `AI_SANDBOX_MARKETPLACES`/`AI_SANDBOX_NETWORK_ALLOW`.
   - Empty or unset is valid and means "floor only", which is today's behavior.
   - Document the contract in a comment at the consumption site. Task 002 builds against it.
2. **Firewall rules.** In section 2 of `docker/init-firewall.sh`, keep the three `140.82.112.0/20` rules (TCP 22, 443, 80) unconditionally. Then, for each distinct entry in `AI_SANDBOX_GITHUB_CIDRS` that passes validation and isn't already the floor CIDR, add the same three port rules to `"${STAGE_OUTPUT}"`.
   - Follow the header's "ADDING A FUTURE ALLOW-LIST ENTRY" contract: rules go to the staging chain, never directly to `OUTPUT`.
   - Preserve the never-open invariant. No DNS lookup is involved, since the entries are literals.
3. **In-script validation.** The variable comes from the host, but re-validate every entry anyway, the same defense-in-depth stance `restore_saved_config()` takes toward persisted labels.
   - Accept only well-formed dotted-quad IPv4, with each octet 0-255 and an optional `/0`-`/32` prefix. Reject `/0`, or anything broader than a sane minimum prefix such as `/8`, as a safety cap on accidental whole-internet grants.
   - Skip anything else, and IPv6, with a single `init-firewall.sh:` log line per skipped entry. The script is IPv4-only, and `ip6tables` keeps its catch-all DROP.
   - Cap the total number of entries applied, for example at 256. Anything past the cap is logged and ignored.
   - An invalid entry must never abort the script under `set -euo pipefail`.
4. **Testable shape.** Put the parse/validate/dedupe logic in a function that emits the final entry list, one per line, floor included, without calling `iptables`. The rule-appending loop then consumes that output. The new unit spec `Include`s the script, as `test/unit/init_firewall_npm_registry_gate_spec.sh` does, and tests the function directly.
5. **Compose wiring.** Add `- AI_SANDBOX_GITHUB_CIDRS=${AI_SANDBOX_GITHUB_CIDRS:-}` to the **`firewall-init`** service's `environment:` in `docker/docker-compose.yaml`, with a comment.
   - Do **not** add it to the `ai-sandbox` service. On that service a change in the list would alter its Compose config-hash and silently recreate the user's container, the `9bYu` bug class. `init-firewall.sh` only ever runs in the sidecar.
   - State this constraint in the comment.
6. **Comment hygiene.** Rewrite the section-2 comment block to describe the new rule shape. Keep the round-robin history explaining why a per-boot hostname snapshot is not used for GitHub, and add a pointer to where the list comes from (task 002's host-side resolver). Update the section-6 comment's "Unlike the GitHub/Anthropic rules above (both CIDR-based...)" wording if it becomes inaccurate.

## Validation

- `npm install`, then `make build`, succeed. `docker/` isn't rolled up, but the image build picks up `init-firewall.sh`; confirm with `ai-sandbox build` or an equivalent image rebuild if the integration check below needs it.
- `make lint` passes. shellcheck covers `docker/`.
- `make test.unit` passes, including new unit examples for the validation function:
  - empty/unset gives the floor only;
  - valid CIDRs and bare IPs are included and deduplicated;
  - the floor is not duplicated;
  - IPv6, malformed octets, bad prefixes, and over-broad prefixes are skipped;
  - the entry cap is enforced;
  - no example calls `iptables`.
- Grep:
  - `grep -n 'AI_SANDBOX_GITHUB_CIDRS' docker/docker-compose.yaml` shows exactly one hit, inside the `firewall-init` service block;
  - `grep -n '140.82.112.0/20' docker/init-firewall.sh` still shows the floor rules.
- Integration smoke, live with the staged HOME: create a per-run-unique instance and pass `AI_SANDBOX_GITHUB_CIDRS='172.182.252.133/32'` through the host environment. Task 002 hasn't wired host-side production yet, so exporting it before the `instances create` is sufficient because Compose interpolates it. From inside the instance, `curl -sS --max-time 5 -o /dev/null -w '%{http_code}' --resolve github.com:443:172.182.252.133 https://github.com` returns an HTTP status rather than a timeout. Record the result. If this is left as a manual check, say so in the report; task 002 adds the permanent integration spec.
- `test/integration/firewall_fail_closed_spec.sh` and `test/integration/firewall_boot_window_spec.sh` still pass live, since they cover the firewall build/promote invariants.

## Metadata

architectural_impact: true

## Status

**Outcome: succeeded.** 2026-09-23.

**Implementation.**
- `docker/init-firewall.sh`: added `GITHUB_FLOOR_CIDR`/`GITHUB_CIDRS_MAX_ENTRIES`
  constants; added `_github_is_octet()`/`_is_valid_github_cidr_entry()`
  (mirroring `src/utils.sh`'s `is_octet()`/IPv4-CIDR validation, since this
  script can't source `src/utils.sh`) and `_resolve_github_cidrs()` (the
  testable parse/validate/dedupe function — emits the final entry list, one
  per line, floor included, no `iptables` call), all defined above the
  `${__SOURCED__:+return}` guard per Requirement 4. Section 2's rule block
  keeps the three unconditional floor rules and adds a loop over
  `_resolve_github_cidrs()`'s output (skipping the floor line, already
  applied) for the three port rules per distinct, validated, non-floor
  entry. Rewrote the section-2 comment block per Requirement 6, pointing to
  the `AI_SANDBOX_GITHUB_CIDRS` contract and task 002's host-side resolver;
  confirmed the section-6 comment's "Unlike the GitHub/Anthropic rules
  above (both CIDR-based, no DNS lookup involved)" wording is still
  accurate (GitHub remains CIDR-only, just with more than one CIDR now) and
  left it unchanged.
- `docker/docker-compose.yaml`: added
  `AI_SANDBOX_GITHUB_CIDRS=${AI_SANDBOX_GITHUB_CIDRS:-}` to the
  `firewall-init` service's `environment:` block only, with a comment
  stating the contract and the "sidecar-only, never on `ai-sandbox`"
  constraint (9bYu bug class) — the one place this task's wiring
  deliberately departs from the "declared on both services" precedent
  `AI_SANDBOX_MARKETPLACES`/`AI_SANDBOX_NETWORK_ALLOW`/
  `AI_SANDBOX_ALLOW_EGRESS`/`AI_SANDBOX_CAPABILITIES` follow.
- `test/unit/init_firewall_github_ranges_spec.sh` (new): `Include`s
  `docker/init-firewall.sh` (same pattern as
  `init_firewall_npm_registry_gate_spec.sh`) and calls
  `_resolve_github_cidrs()` directly — 14 examples covering: unset/empty
  variable gives the floor only; valid CIDR and bare-IP entries are
  included; a repeated entry is deduped; the floor is never duplicated even
  when it also appears in the variable; an IPv6 entry, an out-of-range
  octet, a leading-zero octet, a non-numeric prefix, `/0`, `/7` (just under
  the `/8` safety cap), and `/33` are each skipped with a log line; the
  `/8` boundary itself is accepted; and the 256-entry cap is enforced
  (a 260-entry input yields exactly 256 lines of output plus a cap-exceeded
  log line). No example calls `iptables`.

**Validation.**
- `npm install` (no-op, already current) and `make build` (rollup) both
  succeeded.
- `./bin/ai-sandbox.sh build` rebuilt the image; the build log's `COPY
  init-firewall.sh init-firewall-sidecar.sh /usr/local/bin/` step confirms
  the updated script is picked up.
- `make lint` passed clean (shellcheck across `src/`, `docker/`, `test/`,
  including the new spec and the edited `docker/init-firewall.sh`).
- `make test.unit` passed: 735 examples, 0 failures (includes the 14 new
  GitHub-range examples plus the full pre-existing suite; no regressions).
- Grep checks: `grep -n 'AI_SANDBOX_GITHUB_CIDRS' docker/docker-compose.yaml`
  shows exactly one hit, inside the `firewall-init` service block (line
  319, between the `firewall-init:` header at 264 and `volumes:` at 365).
  `grep -n '140.82.112.0/20' docker/init-firewall.sh` still shows the floor
  (now via the `GITHUB_FLOOR_CIDR='140.82.112.0/20'` constant definition
  plus the section-2 comment, rather than three separate literal
  occurrences — the three rule lines reference the constant, matching this
  script's existing `STAGE_OUTPUT`/`DNS_RESOLVERS`-style idiom of naming
  repeated literals once).
- Integration smoke, live with the staged HOME
  (`test/integration/support/stage-home.sh`), automated rather than left
  manual: built the image, then created a per-run-unique instance
  (`instances create`, `--mode static`) with
  `AI_SANDBOX_GITHUB_CIDRS='172.182.252.133/32'` exported host-side before
  creation (Compose interpolation, per the task doc's note that task 002
  hasn't wired host-side production yet). From inside that instance,
  `curl -sS --max-time 5 -o /dev/null -w '%{http_code}' --resolve
  github.com:443:172.182.252.133 https://github.com` returned `200`.
  As a negative control, a second instance created with
  `AI_SANDBOX_GITHUB_CIDRS` unset ran the identical curl and got `curl: (28)
  Connection timed out` — confirming the 200 above is attributable to the
  new variable/rule path, not to the pre-existing floor (172.182.252.133 is
  outside 140.82.112.0/20) or to some other already-open rule. Both
  instances were deleted after the check; no leftover containers/images
  from this task remain running.
- `test/integration/firewall_fail_closed_spec.sh`: 29 examples, 0 failures
  (live, staged HOME).
- `test/integration/firewall_boot_window_spec.sh`: 13 examples, 0 failures
  (live, staged HOME).

**Incidental coverage note (per `plan/notes/github-egress-design.md`'s
"Scope notes and risks").** No production values have been wired into
`AI_SANDBOX_GITHUB_CIDRS` yet (task 002's job) — the only value this task
exercised was the Validation section's own manual smoke-test literal. The
"incidental `185.199.108.0/22` coverage for followup `KMrt`" risk the design
note flags only materializes once task 002 supplies GitHub's actual
published range set; this task doesn't do that, so `KMrt` is unaffected by
this change and remains unresolved, as scoped.

## Assumptions

- `172.182.252.133/32` is a GitHub-published `web`/`git` meta entry as of 2026-09-23 (`plan/notes/github-egress-design.md`). If GitHub has since dropped it, substitute any current non-`140.82.112.0/20` `/32` from `https://api.github.com/meta`'s `web` key.
- The implementing agent must not use `git stash` (CLAUDE.md).

## References

- `plan/notes/github-egress-design.md`: evidence, rejected options, chosen approach, and the sidecar-only wiring rationale.
- `docker/init-firewall.sh`: the header (never-open invariant, "ADDING A FUTURE ALLOW-LIST ENTRY"), section 2 (GitHub/Anthropic), and sections 2.5/2.6 (per-entry loop style).
- `docker/docker-compose.yaml`: the `firewall-init` service `environment:` block (`AI_SANDBOX_NETWORK_ALLOW`/`AI_SANDBOX_ALLOW_EGRESS` precedents).
- `test/unit/init_firewall_npm_registry_gate_spec.sh`: the `Include`-the-script unit-test pattern.
- `src/utils.sh`: `is_octet()`/`is_valid_egress_host()`, host-side IPv4/CIDR validation whose rules the in-script validator should match. They can't be sourced into the sidecar script, so mirror the rules rather than importing them.
