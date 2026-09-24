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

## Assumptions

- `172.182.252.133/32` is a GitHub-published `web`/`git` meta entry as of 2026-09-23 (`plan/notes/github-egress-design.md`). If GitHub has since dropped it, substitute any current non-`140.82.112.0/20` `/32` from `https://api.github.com/meta`'s `web` key.
- The implementing agent must not use `git stash` (CLAUDE.md).

## References

- `plan/notes/github-egress-design.md`: evidence, rejected options, chosen approach, and the sidecar-only wiring rationale.
- `docker/init-firewall.sh`: the header (never-open invariant, "ADDING A FUTURE ALLOW-LIST ENTRY"), section 2 (GitHub/Anthropic), and sections 2.5/2.6 (per-entry loop style).
- `docker/docker-compose.yaml`: the `firewall-init` service `environment:` block (`AI_SANDBOX_NETWORK_ALLOW`/`AI_SANDBOX_ALLOW_EGRESS` precedents).
- `test/unit/init_firewall_npm_registry_gate_spec.sh`: the `Include`-the-script unit-test pattern.
- `src/utils.sh`: `is_octet()`/`is_valid_egress_host()`, host-side IPv4/CIDR validation whose rules the in-script validator should match. They can't be sourced into the sidecar script, so mirror the rules rather than importing them.
