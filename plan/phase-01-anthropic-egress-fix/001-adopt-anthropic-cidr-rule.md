# Adopt Anthropic CIDR Rule

## Purpose and scope

Close out `plan/followups.yaml` item `5bMD` ("Anthropic API host untested/coincidental"). `docker/init-firewall.sh`'s only working Anthropic-host `ACCEPT` rule today is a bare, resolve-once `anthropic.com` hostname rule; there is no explicit `api.anthropic.com` entry. The sandbox's core "run Claude Code against the Anthropic API" use case currently works only because `anthropic.com` and `api.anthropic.com` happen to share an IP at container-init time — untested, coincidental. This task replaces that single-hostname rule with a CIDR-based `ACCEPT` rule for Anthropic's officially published, stable inbound IP range, which structurally covers both hosts regardless of which specific IP either currently resolves to, and adds a regression test proving `api.anthropic.com` reachability. This is a direct file edit; no standard skill covers this specific change (see `## Procedure` below for the exact diff shape).

This touches a security-relevant boundary (the egress firewall allow-list in `docker/init-firewall.sh`) and should receive the same security-focused phase-review scrutiny other firewall-enforcement changes in this project have received — this followup itself originated from a phase-review security/correctness finding on this same file.

## Requirements

1. **Design decision, already resolved during planning — do not re-litigate.** Anthropic publishes a stable, dedicated IPv4 range for inbound connections to its API/Console at `https://platform.claude.com/docs/en/api/ip-addresses`, which states: *"Anthropic services use fixed IP addresses for both inbound and outbound connections... These addresses will not change without notice."* The published **Inbound** IPv4 range is `160.79.104.0/23`. ARIN whois (`whois 160.79.104.10`) confirms this space is a **direct allocation to "Anthropic, PBC"** (`NetName: AP-2440`, `NetType: Direct Allocation`, `RegDate: 2023-09-14`) — not a shared CDN edge network, so allow-listing the /23 does not open a broad, multi-tenant range the way a Cloudflare/Fastly CIDR would. `dig +short anthropic.com A` and `dig +short api.anthropic.com A` both currently resolve to `160.79.104.10`, which falls inside this /23. Full research trail: [`plan/notes/anthropic-ip-range-research.md`](../notes/anthropic-ip-range-research.md).

   Adopt the same "stable, published CIDR" rule shape already used for GitHub (`140.82.112.0/20`) for Anthropic too, rather than continuing single-hostname resolution. A single CIDR-based `ACCEPT` rule for `160.79.104.0/23` on port 443 inherently covers **both** `anthropic.com` and `api.anthropic.com` (and any other Anthropic-owned endpoint that resolves inside the /23) without a second per-hostname `getent`-style resolution step. This is what durably closes followup `5bMD` — reachability no longer depends on which specific IP a hostname happens to resolve to at container-init time, only on Anthropic's own published, stable range. Do **not** implement this as "add a second bare `-d api.anthropic.com` rule alongside the existing `-d anthropic.com` rule" — that would still be exactly as coincidental/untested as today's single-hostname approach; the point of this task is to make it structural instead.

   Port scope: 443 only. Unlike GitHub (which needs port 22 for git-over-SSH and port 80/443 for the web/API), Anthropic's API and Console traffic is HTTPS-only — there is no SSH or plain-HTTP analog to preserve.

   **IPv6 is explicitly out of scope for this task.** Anthropic's docs also publish an IPv6 inbound range (`2607:6bc0::/48`), noted in the research note for completeness, but this project's `ip6tables` policy is a deliberate blanket default-deny with no `ACCEPT` entries beyond loopback (see `docs/architecture.md`'s Rule shape section) — no currently allow-listed host is confirmed IPv6-reachable, and IPv6 egress is not part of this project's supported surface today (`test/integration/container_spec.sh`'s own IPv6 test comments note Docker Desktop's default bridge network has no IPv6 route at all). Do not add an `ip6tables` `ACCEPT` rule for Anthropic as part of this task.

2. **Edit `docker/init-firewall.sh`.** In section 2 (currently the block from the `# 2. Allow connections to github.com and all subdomains` comment through the `anthropic.com` `ACCEPT` line, roughly lines 31-72):
   - Remove the line `iptables -A OUTPUT -p tcp -d anthropic.com --dport 443 -j ACCEPT || true` and its immediately-preceding rationale comment explaining that "anthropic.com...resolved to the same single stable IP across every implementation-time test — no CIDR/round-robin handling needed for it" (now inaccurate — replace with the CIDR rationale below).
   - Add, in its place, an **un-guarded** rule (no `|| true` — a literal CIDR, like the GitHub CIDR lines above it, never fails to parse the way a hostname lookup can): `iptables -A OUTPUT -p tcp -d 160.79.104.0/23 --dport 443 -j ACCEPT`. Precede it with an inline comment identifying the range as Anthropic's officially published, stable inbound range, citing the source URL (`https://platform.claude.com/docs/en/api/ip-addresses`) and the ARIN-whois confirmation of direct allocation to Anthropic, PBC, and noting explicitly that this one rule covers both `anthropic.com` and `api.anthropic.com`.
   - Preserve the separate historical paragraph documenting why the old leading-dot/bare-subdomain entries (`.github.com`, `.githubusercontent.com`, `.githubassets.com`, `.anthropic.com`) were removed (already-resolved followups `KMrt`/`tZrJ`) — that paragraph is unrelated to this change; do not delete it, only excise the superseded single-hostname Anthropic rationale that currently sits alongside it.
   - Match the file's existing conventions: comment density/style, `set -euo pipefail` posture, no gratuitous `|| true`.

3. **Update `docs/architecture.md`.** In the "Egress firewall: default-deny, enforced by a privilege-isolated sidecar" section's **Rule shape** paragraph, update the parenthetical currently describing only GitHub's CIDR rationale so it also reflects Anthropic's now-CIDR-based rule. Keep GitHub's round-robin rationale as-is; add Anthropic's own, independent rationale (officially published, explicitly "will not change without notice" range; confirmed via ARIN whois as a direct Anthropic, PBC allocation) as a second, separately-justified case for the same rule shape — do not imply Anthropic needed a CIDR for GitHub's round-robin reason; the two hosts land on the same rule shape for different reasons.

4. **Add a test to `test/integration/container_spec.sh`.** In the `Describe 'Firewall rules'` block, add a new `It` example immediately after the existing `'still allows egress to a default-allow-listed host'` example (the `github.com` check), asserting reachability to `https://api.anthropic.com`. Mirror that example's style: `curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://api.anthropic.com`, asserting `The status should be success`. Do **not** assume the expected HTTP status code is `200` — confirm empirically (ideally from inside a container with this task's fix applied, using the same DNS resolvers `docker-compose.yaml` configures) what `api.anthropic.com`'s root path actually returns before locking in the exact code assertion. At plan-authoring time, an unauthenticated `GET https://api.anthropic.com/` returned HTTP `404` from outside the container (a real API response — proof of reachability, not a route match, since there is no root route); confirm this still holds and adjust the asserted code if it has changed by the time this task runs. Do not gate this new example behind `AI_SANDBOX_SKIP_EGRESS_NET` — mirror the existing allowed-host example's unconditional pattern (only the disallowed-host probe carries that opt-out today, per `plan/followups.yaml` item `Qp8z`).

5. **Out of scope.** Do not touch the marketplace / `network.allow` / `--allow-egress` / `web-search` / `host-access` / `lan-access` code paths, or any other file not named above.

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`) with no new warnings on `docker/init-firewall.sh` or `test/integration/container_spec.sh`.
- `make test.unit` passes with no new regressions.
- `grep -n 'anthropic.com' docker/init-firewall.sh` shows no remaining bare-hostname `-d anthropic.com` or `-d api.anthropic.com` `ACCEPT` rule — only the new CIDR rule (hostnames may still legitimately appear in comments/URLs).
- `grep -n '160.79.104.0/23' docker/init-firewall.sh` shows the new rule.
- `grep -n '160.79.104.0/23' docs/architecture.md` confirms the Rule shape paragraph was updated.
- `grep -n 'api.anthropic.com' test/integration/container_spec.sh` shows the new assertion.
- `make test.integration` (full container boot, ShellSpec) is the authoritative end-to-end validation for both the new firewall rule and the new reachability assertion. Per this project's documented constraint (`CLAUDE.md`), it is gated by `./bin/ai-sandbox.sh status --test-check`, which refuses to run while a host `claude` session is active — this orchestrating/implementing session likely counts as exactly that live session. If blocked for this reason, do not silently skip: record it explicitly in this task's status/report (mirroring the precedent already recorded in `plan/followups.yaml` items `nJNu`/`PjAl`/`Icw2`), and note that the manager should re-run `make test.integration` in a clean environment (no live host `claude` session) before considering this task fully validated. `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` or `--force` bypasses the preflight if that is judged safe for the environment at hand — use judgment, matching this project's existing precedent for when that bypass is and isn't appropriate.
- If a live container is available: manual smoke check `./bin/ai-sandbox.sh user-exec curl -sS --max-time 5 -o /dev/null -w '%{http_code}\n' https://api.anthropic.com` returns the asserted code (not a curl connection-failure exit).

## Metadata

architectural_impact: false

## Assumptions

- The "CIDR vs. single-hostname" design question the change request explicitly delegated to planning has already been resolved (see Requirement 1 and `plan/notes/anthropic-ip-range-research.md`) — this is not an open question for the implementer to re-decide.
- `make test.integration` may be blocked in the implementing session by the host-claude-session preflight; this is a known, previously-documented environment constraint (see `plan/followups.yaml` items `nJNu`, `PjAl`, `Icw2`), not a defect to fix in this task.
- Anthropic's published range may cover other services/ports not addressed here (e.g. inbound webhook or MCP-tunnel endpoints); out of scope — this task only concerns the container's own outbound HTTPS traffic to the Anthropic API/Console.
- The exact HTTP status code returned by `https://api.anthropic.com/`'s root path may change between plan authoring and task execution; Requirement 4 already accounts for this by asking the implementer to re-confirm rather than blindly trust the `404` observed at plan-authoring time.

## References

- `docker/init-firewall.sh` — file to edit (Anthropic `ACCEPT` rule and its comments).
- `docs/architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar` — Rule shape paragraph to update.
- `test/integration/container_spec.sh` — `Describe 'Firewall rules'` block, new `It` example.
- `plan/followups.yaml`, item id `5bMD` — the followup this task closes (reference it explicitly in the task's commit/report so the manager's `apply-task-report` step knows to remove it via `followups_remove`). Related, out-of-scope sibling items in the same file: `AK1Z`, `RbKz`, `NlrG`, `PmJ2`, `wyGy`, `KMrt`.
- [`plan/notes/anthropic-ip-range-research.md`](../notes/anthropic-ip-range-research.md) — full research trail (DNS resolution, ARIN whois, Anthropic's published IP-addresses documentation).
- `https://platform.claude.com/docs/en/api/ip-addresses` — Anthropic's published stable IP ranges (primary source for the CIDR adopted here).

## Checkpoint hints

- After updating `docker/init-firewall.sh`'s Anthropic rule and its comments.
- After updating `docs/architecture.md`'s Rule shape paragraph.
- After adding the `api.anthropic.com` reachability assertion to `test/integration/container_spec.sh`.

## Status

**Outcome: succeeded**, with `make test.integration` deferred to a clean environment (date: 2026-07-23).

- `docker/init-firewall.sh`'s Anthropic `ACCEPT` rule replaced with `iptables -A OUTPUT -p tcp -d 160.79.104.0/23 --dport 443 -j ACCEPT` (un-guarded, no `|| true`), preceded by a comment citing `https://platform.claude.com/docs/en/api/ip-addresses` and the ARIN-whois direct-allocation confirmation, and noting the single rule covers both `anthropic.com` and `api.anthropic.com`. The superseded single-hostname rationale comment was removed; the unrelated historical leading-dot-entries paragraph was preserved untouched and now sits immediately before the new Anthropic paragraph (both directly precede the CIDR rule, mirroring the original file's "explain, then rule" shape).
- `docs/architecture.md`'s Rule shape paragraph updated to describe Anthropic's CIDR rule and its independent rationale (published stable range + ARIN allocation), alongside GitHub's unchanged round-robin rationale.
- `test/integration/container_spec.sh` gained a new `It 'still allows egress to api.anthropic.com (5bMD CIDR fix)'` example immediately after the existing `github.com` allow-listed-host example, unconditional (not gated by `AI_SANDBOX_SKIP_EGRESS_NET`, matching that sibling example). Re-confirmed empirically during implementation that an unauthenticated `GET https://api.anthropic.com/` still returns `404` (same as at plan-authoring time), so the test asserts `The output should include '404'` and `The status should be success`.
- Validation run this session: `make lint` passed with no new warnings (empty `qa/shell-lint.txt`); `make test.unit` showed 360 examples / 7 failures, and the same 7 failures were confirmed present after `git stash`-ing this task's changes (i.e. pre-existing on the base commit, not a regression — same signature already tracked by followup `TJDw`). All four `grep` validation checks in `## Validation` pass (verified directly).
- `make test.integration` **could not be run this session**: `./bin/ai-sandbox.sh detail --test-check` exits 1 (confirmed via direct invocation and via `make test.integration`'s own preflight), because this orchestrating/implementing environment has multiple live host `claude` processes and a live `claude-mem` plugin-worker process (`worker-service.cjs --daemon`) at the time of this task's execution — exactly the concurrency hazard `plugin-conflicts.sh`'s preflight exists to catch. Per the task doc's `## Assumptions` and this project's established precedent (`plan/followups.yaml` items `nJNu`, `PjAl`, `Icw2`, all of which recorded the same constraint rather than bypassing it), I did **not** pass `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`/`--force`: a live `claude-mem` worker process is currently running, and bypassing here risks the exact host/container concurrent-writer corruption the preflight is designed to prevent — this is not a judgment call this session's environment supports safely. The "manual smoke check" validation item (which requires a live container) is likewise deferred for the same reason.
- **Manager action needed before this task is considered fully validated**: re-run `make test.integration` (specifically the new `api.anthropic.com` `It` example in `test/integration/container_spec.sh`'s `Describe 'Firewall rules'` block, plus the pre-existing `github.com` example and the full firewall suite) in an environment with no live host `claude`/`claude-mem` processes, then close out `plan/followups.yaml` item `5bMD`.

Affected files:
- `docker/init-firewall.sh`
- `docs/architecture.md`
- `test/integration/container_spec.sh`
- `plan/phase-01-anthropic-egress-fix/001-adopt-anthropic-cidr-rule.md` (this file)
