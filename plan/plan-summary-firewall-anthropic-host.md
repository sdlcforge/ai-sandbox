# Plan Summary: Firewall Anthropic Host

## What was planned and why

This plan closed out `plan/followups.yaml` item `5bMD` ("Anthropic API host untested/coincidental"): `docker/init-firewall.sh`'s only working Anthropic-host `ACCEPT` rule was a bare `anthropic.com` hostname resolution, with no explicit `api.anthropic.com` entry. The sandbox's core "run Claude Code against the Anthropic API" use case only worked because `anthropic.com` and `api.anthropic.com` happened to resolve to the same IP at container-init time — a coincidental, untested dependency rather than a structural guarantee.

During planning, the change request explicitly required resolving (not assuming) whether Anthropic publishes a stable CIDR/IP range analogous to GitHub's `140.82.112.0/20` (the reason `docker/init-firewall.sh` already allow-lists GitHub by CIDR rather than single-hostname resolution). The answer was yes: Anthropic's own documentation (`https://platform.claude.com/docs/en/api/ip-addresses`) states its inbound IP addresses are fixed and "will not change without notice," publishing `160.79.104.0/23` (IPv4) for exactly this firewall-configuration purpose. ARIN whois confirmed this range is a direct allocation to "Anthropic, PBC," not a shared CDN edge, and both `anthropic.com` and `api.anthropic.com` resolve inside it. The full research trail is recorded at `plan/notes/anthropic-ip-range-research.md`.

Given this, the plan adopted a CIDR-based `ACCEPT` rule for `160.79.104.0/23` on port 443, replacing the single-hostname `anthropic.com` rule — mirroring the existing GitHub CIDR rule shape. A single CIDR rule structurally covers both `anthropic.com` and `api.anthropic.com` (and any other Anthropic-owned endpoint resolving inside the /23) without a second per-hostname resolution step, which is what durably closes followup `5bMD` rather than adding a second hostname rule that would remain just as coincidental as the first. IPv6 (`2607:6bc0::/48`, also published by Anthropic) was documented in the research note but deliberately **not** adopted, since the project's `ip6tables` policy is a blanket default-deny with no `ACCEPT` entries beyond loopback and IPv6 egress is not part of the project's supported surface today.

The plan was single-phase, single-task by design: the firewall-rule change and its regression test were treated as one coherent, security-relevant diff warranting joint review rather than a split across branches. As a security-boundary change, it received the same security-focused phase-review treatment other firewall-enforcement changes in this project have received — appropriately, since this followup itself originated from a phase-review finding on the same file.

## What shipped

### Phase 1 — Anthropic Egress Fix

- **Task 001 — Adopt Anthropic CIDR Rule** (`phase-01-anthropic-egress-fix/001-adopt-anthropic-cidr-rule.md`, done)
  - Replaced `docker/init-firewall.sh`'s single-hostname, best-effort `anthropic.com` `ACCEPT` rule with an unguarded CIDR rule for `160.79.104.0/23` (Anthropic's officially published, ARIN-confirmed direct-allocation inbound range), which structurally covers both `anthropic.com` and `api.anthropic.com` without depending on coincidental same-IP resolution at container-init time — durably closing followup `5bMD`'s "untested/coincidental" concern.
  - Updated `docs/architecture.md`'s Rule shape paragraph to document Anthropic's independent (published-range/ARIN) rationale for the same CIDR rule shape GitHub already uses for a different reason (DNS round-robin).
  - Added an unconditional `api.anthropic.com` reachability regression test to `test/integration/container_spec.sh`, asserting the empirically-reconfirmed 404 root-path response.
  - Validation: `make lint` and `make test.unit` green (7 unit failures confirmed pre-existing via stash-and-rerun). `make test.integration` (the authoritative end-to-end check) could not run this session because the implementing environment had live `claude`/`claude-mem` processes — an environment constraint, not a defect.
  - Git: commit `91d3bfe` on branch `phase-01-task-01-adopt-anthropic-cidr-rule`, merged at `cfc1f7e`.

### Phase review (combined correctness/efficiency/security pass)

A phase-review covering correctness, efficiency, and security found zero critical or major findings. One minor finding — two unrelated comments elsewhere in `docker/init-firewall.sh` still referencing the old GitHub/Anthropic "hostname rule" framing, now inaccurate since both rules are CIDR-based — was fixed directly by the manager in a follow-up commit (not spun out as a separate task) and is part of the plan's final state.

## Key decisions

- **CIDR over hostname, once structurally justified**: Adopting `160.79.104.0/23` was contingent on finding an authoritative, stable, Anthropic-published range (not just an empirically-observed IP) — the same bar GitHub's existing CIDR rule was held to. This was confirmed via Anthropic's own IP-addresses documentation plus independent ARIN whois verification that the range is a direct allocation to Anthropic, PBC, not a shared CDN edge.
- **Single CIDR rule, not a second hostname rule**: A second per-hostname `api.anthropic.com` rule was explicitly rejected as a fix, since it would remain just as coincidental/untested as the original — only a range-based rule structurally guarantees coverage of both hostnames (and any other Anthropic endpoint in the range).
- **IPv6 deliberately out of scope**: Anthropic also publishes an IPv6 range (`2607:6bc0::/48`), documented in the research note for completeness, but not adopted — the project's `ip6tables` policy is an intentional blanket default-deny with no `ACCEPT` entries beyond loopback, and IPv6 egress is not part of the supported surface.
- **Single task, not split**: The firewall-rule change, its architecture-doc update, and its regression test were kept as one task/diff since they form one coherent, security-relevant change that should be reviewed together.
- **Stale-comment fix folded into the manager's own commit**: The phase-review's one minor finding (outdated "hostname rule" comments) was corrected directly rather than spawning a new task, since it was a trivial documentation-accuracy fix within the same file already touched.

## Follow-up items

- **`RJoS`** — `make test.integration` must be re-run in a clean environment (no live host `claude`/`claude-mem` processes) before this task's `api.anthropic.com` reachability assertion and the full Firewall rules block are considered fully validated end-to-end. This is the direct carry-forward from this session's inability to run the authoritative integration suite due to live host processes.
- Followup `5bMD`, which this plan closed, has been removed from `plan/followups.yaml`.
- No other new follow-up items were recorded by this plan. Sibling firewall-enforcement followups (`AK1Z`, `RbKz`, `NlrG`, `PmJ2`, `wyGy`, `KMrt`) remain open in `plan/followups.yaml` but were explicitly out of scope for this plan and are unaffected by it.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Anthropic Egress Fix

- [x] [001-adopt-anthropic-cidr-rule.md](./phase-01-anthropic-egress-fix/001-adopt-anthropic-cidr-rule.md) — tier `sonnet-high` · branch `phase-01-task-01-adopt-anthropic-cidr-rule` · commit `91d3bfe` · merge `cfc1f7e`
