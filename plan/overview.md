# Firewall Anthropic Host

## Purpose and scope

Close out `plan/followups.yaml` item `5bMD` ("Anthropic API host untested/coincidental"): `docker/init-firewall.sh`'s only working Anthropic-host `ACCEPT` rule today is a bare `anthropic.com` hostname resolution — there is no explicit `api.anthropic.com` entry, and the sandbox's core "run Claude Code against the Anthropic API" use case currently works only because `anthropic.com` and `api.anthropic.com` happen to resolve to the same IP at container-init time. This plan makes that reachability structural rather than coincidental, and adds a regression test proving it.

**Design question resolved during planning** (per the change request's explicit instruction not to leave this as an assumption): does Anthropic publish a stable CIDR/IP range analogous to GitHub's `140.82.112.0/20` (why `docker/init-firewall.sh` allow-lists GitHub by CIDR rather than single-hostname resolution), worth adopting for Anthropic too? **Yes.** Anthropic's own documentation (`https://platform.claude.com/docs/en/api/ip-addresses`) states its inbound IP addresses are fixed and "will not change without notice," and publishes `160.79.104.0/23` (IPv4) for exactly this firewall-configuration purpose. ARIN whois confirms this range is a direct allocation to "Anthropic, PBC," not a shared CDN edge. Both `anthropic.com` and `api.anthropic.com` currently resolve inside this range. Full research trail: [Anthropic IP range research](./notes/anthropic-ip-range-research.md).

Given this, the plan adopts a CIDR-based `ACCEPT` rule for `160.79.104.0/23` on port 443, replacing the existing single-hostname `anthropic.com` rule. A single CIDR rule inherently covers both `anthropic.com` and `api.anthropic.com` (and any other Anthropic-owned endpoint resolving inside the /23) without a second per-hostname resolution step — this is what durably closes followup `5bMD`, rather than adding a second hostname-resolution rule that would remain just as coincidental as the first. IPv6 (`2607:6bc0::/48`, also published by Anthropic) is documented in the research note but intentionally **not** adopted here — this project's `ip6tables` policy is a deliberate blanket default-deny with no `ACCEPT` entries beyond loopback, and IPv6 egress is not part of the project's supported surface today.

## Current status

No prior implementation work exists for this change; this is the first planning invocation. `plan/followups.yaml` item `5bMD` is the only followup this plan closes (sibling followups `AK1Z`, `RbKz`, `NlrG`, `PmJ2`, `wyGy`, `KMrt` are related firewall-enforcement context but explicitly out of scope). The plan is single-phase; execution can begin immediately with the single task below.

## Overview

### Phase 1 — Anthropic Egress Fix

One task, since the firewall-rule change and its regression test are a single coherent, security-relevant diff that should be reviewed together rather than split across branches:

- **Adopt Anthropic CIDR Rule** (`phase-01-anthropic-egress-fix/001-adopt-anthropic-cidr-rule.md`) — replace `docker/init-firewall.sh`'s bare `anthropic.com` `ACCEPT` rule with a CIDR-based rule for Anthropic's published `160.79.104.0/23` range, update `docs/architecture.md`'s Rule shape paragraph to reflect the new rationale, and add a `test/integration/container_spec.sh` reachability assertion for `api.anthropic.com` alongside the existing `github.com` check. No parallel-eligible sibling task — this is the plan's only task.

This task touches a security-relevant boundary (the firewall allow-list) and should receive the same security-focused phase-review treatment other firewall-enforcement changes in this project have received — this followup itself originated from a phase-review security/correctness finding on the same file (see `plan/followups.yaml` id `5bMD`).
