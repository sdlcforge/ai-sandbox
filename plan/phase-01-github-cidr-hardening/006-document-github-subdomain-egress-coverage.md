# Document GitHub Subdomain Egress Coverage

## Purpose and scope

Closes followup `ciX4` (judgment call; may resolve as documentation-only).
Followup `KMrt`'s original, never-resolved question: which GitHub web/asset
subdomains — `raw.githubusercontent.com`, `*.githubassets.com`,
`github.githubassets.com`, etc. — does ai-sandbox's in-container traffic
actually need, beyond the git/API CIDR ranges `AI_SANDBOX_GITHUB_CIDRS`
already covers? This is now live in production (the mechanism is wired and
populated by default, not theoretical), per followup `ciX4`'s framing. This
task investigates and either (a) adds concretely-justified entries with
documented rationale, or (b) documents the open question explicitly with
recorded reasoning and closes it as "investigated, no action needed at this
time," or (c) flags for manager escalation if genuinely unresolvable from
static/light-empirical investigation alone. Do not guess.

## Requirements

1. **Independently re-verify this plan's own planning-time finding before
   relying on it — do not simply transcribe it into documentation.** During
   this plan's investigation (2026-09-24), the following was found and
   should be re-confirmed live (results can drift):
   - `docker/github-meta-ipv4.txt` (the vendored `api.github.com/meta`
     snapshot, `.web`/`.api`/`.git` union) already contains `185.199.108.0/22`
     — i.e. this range is already part of `AI_SANDBOX_GITHUB_CIDRS` whenever
     host-side resolution succeeds (live fetch or vendored fallback), with
     no code change needed.
   - Live `dig +short <host> A` at planning time resolved
     `raw.githubusercontent.com`, `github.githubassets.com`,
     `objects.githubusercontent.com`, and `avatars.githubusercontent.com`
     all to addresses within `185.199.108.0/22` (specifically the
     `185.199.108-111.x` block).
   - `whois` against an address in that range (e.g. `185.199.108.1`) shows
     `netname: US-GITHUB-20170413`, `org-name: GitHub, Inc.` — i.e. this is
     GitHub's own dedicated allocation, not a shared CDN edge (unlike
     `registry.npmjs.org`'s Cloudflare situation, which required the
     `_claude_binary_prebaked()` gate in `docker/init-firewall.sh` section
     2.6 — that gating rationale does NOT transfer here if this finding
     holds, since the range is GitHub-attributed, not shared).
   Re-run the equivalent checks (`dig`, `whois`) at implementation time and
   confirm they still hold. If they no longer hold, or reveal a materially
   different picture (e.g. a subdomain now resolving outside this range),
   treat this as a fresh finding, not a rubber-stamp of the planning-time
   result.

2. **Confirm this repo's own code has no in-container need for these
   subdomains beyond what's already covered.** `src/tool-versions.sh` fetches
   `raw.githubusercontent.com` URLs (`golangci-lint`/`nvm` install scripts),
   but this runs **host-side**, during image build (`resolve_and_download_tools()`,
   invoked from the Docker build context assembly, before any container or
   its firewall exists) — confirm this remains true (it is not subject to
   `docker/init-firewall.sh`'s allow-list at all) and is therefore NOT
   evidence of an in-container traffic need. Grep sweep to confirm no other
   in-container-executed script references these subdomains:
   ```bash
   grep -rn "githubusercontent\|githubassets" --include="*.sh" --include="*.md" --include="*.yaml" --include="*.json" . \
     | grep -v '^\./plan/' | grep -v '^\./worktrees/'
   ```
   Review every hit; classify each as host-side (out of scope for the
   firewall) or in-container (relevant).

3. **The harder, genuinely judgment-call part: does the `claude` CLI
   running *inside* the container (subject to the firewall) need these
   subdomains for its own marketplace/plugin machinery?**
   `docker/rootfs/etc/cont-init.d/10-plugin-setup`'s `claude plugins
   marketplace add`/`install` calls run in-container, under default-deny,
   per `docs/architecture.md`'s "Flow-tools provisioning" section. This
   project's own code does not control what Claude Code's marketplace/plugin
   machinery fetches internally — that is external, third-party (Anthropic
   product) behavior not fully knowable from static grep alone. Attempt
   empirical verification, matching this codebase's own established method
   (see `docker/init-firewall.sh` section 2.6's comment: "Verified
   empirically... under `strace -f -e trace=connect`" for the
   `registry.npmjs.org` gate, and the `proxy.golang.org`/host-access blocks'
   similar empirical-verification precedent):
   - Boot a test `ai-sandbox` instance (or exercise the equivalent
     `10-plugin-setup` logic directly) with a GitHub-hosted marketplace
     configured, under the real default-deny firewall.
   - Exercise `claude plugins marketplace add`/`install` (and, if relevant,
     an actual plugin install from that marketplace) and watch for firewall
     `DROP` log lines (`ai-sandbox-egress-DROP: `, per
     `docker/init-firewall.sh`'s `FINAL_LOG_PREFIX_V4`) naming a destination
     outside the already-allow-listed ranges — or use `strace -f -e
     trace=connect` against the relevant process the same way the
     `registry.npmjs.org` gate's task originally did, if that's more direct.
   - If no connection attempts to `raw.githubusercontent.com`/
     `*.githubassets.com`/other GitHub CDN subdomains are observed outside
     what's already covered by Requirement 1's finding, that is itself a
     positive result worth recording, not an inconclusive one.

4. **Outcome (a): add entries, only if concretely justified.** If
   Requirement 3 finds an actual, reproducible traffic need not already
   covered by `185.199.108.0/22` (or whatever Requirement 1's re-verification
   finds), add the narrowest concretely-justified allow-list entry — prefer
   extending the existing GitHub CIDR/floor mechanism if the need maps
   cleanly onto a GitHub-owned range (matching this codebase's stated
   preference for narrow, dedicated, stable ranges over broad shared-CDN
   grants, per the `proxy.golang.org`/`registry.npmjs.org` blocks'
   documented reasoning) rather than inventing a new mechanism. Document the
   rationale inline, matching this file's existing comment density and
   style for allow-list entries.

5. **Outcome (b): document the open question, if no concrete need is found
   (the expected outcome given this plan's planning-time findings).**
   Update:
   - `docker/init-firewall.sh`'s existing comment block (near lines 456-469,
     "Whether ai-sandbox's traffic actually needs real subdomain/wildcard
     coverage for github's web/asset domains... remains an open, undecided
     question") — replace or extend it with this task's finding: that
     GitHub's own published `api.github.com/meta` `.web` key already
     includes `185.199.108.0/22` (GitHub's own CDN range serving
     `raw.githubusercontent.com`/`*.githubassets.com`/
     `objects.githubusercontent.com`), so this range is already covered
     whenever `AI_SANDBOX_GITHUB_CIDRS` resolution succeeds — and state
     plainly whether any further, unresolved traffic need was found via
     Requirement 3's empirical check.
   - `docs/architecture.md`'s "GitHub's range list" subsection (see
     `## References` below) — add a short note recording this finding so a
     future reader does not have to re-derive it, and explicitly closes
     followup `ciX4`/`KMrt`'s open question with recorded reasoning (cite
     the specific evidence: the vendored snapshot's `185.199.108.0/22`
     entry, the DNS resolution results, and the whois attribution).
   - Close followup `ciX4` in the task report as "investigated, no action
     needed at this time" (or the equivalent phrasing this project's
     followup-resolution convention uses), with the reasoning recorded per
     above — do NOT silently leave the open question unaddressed.

6. **Outcome (c): escalate if genuinely unresolvable.** If Requirement 3's
   empirical verification is not feasible in this task's dispatch
   environment (e.g. no Docker access, or the `claude` CLI's marketplace
   machinery cannot be meaningfully exercised in isolation) and Requirement
   1's re-verification alone does not give reasonable confidence one way or
   the other, do not guess — flag this explicitly via `flagged_for_manager`
   in the task report, state precisely what could not be verified and why,
   and still write up Requirement 1/2's findings (which are independently
   useful) rather than abandoning the task's documentation output entirely.

## Validation

- If code changed (Outcome (a)): `make lint` passes, `make test.integration`
  coverage exercises the new entry (add a spec if none reasonably covers
  it), and the change follows this file's existing allow-list-entry
  conventions (comment density, `STAGE_OUTPUT` targeting, etc., per the
  "ADDING A FUTURE ALLOW-LIST ENTRY" guidance in `docker/init-firewall.sh`'s
  header).
- If documentation-only (Outcome (b), the expected path): confirm
  `docker/init-firewall.sh`'s open-question comment (lines ~456-469) and
  `docs/architecture.md`'s "GitHub's range list" subsection both reflect
  this task's finding, with no remaining unaddressed "this cleanup does not
  answer it" framing left stale in either location once the finding is
  recorded.
- Confirm the specific re-verification commands from Requirement 1 (`dig`,
  `whois`) were actually re-run during this task (not merely copied from
  this task document), and their output is recorded in the task's Status
  section.
- Confirm the grep sweep from Requirement 2 was run and its results
  reviewed (record which hits were host-side vs. in-container).
- Confirm Requirement 3's empirical-verification attempt (or the explicit
  statement that it was not feasible, per Outcome (c)) is recorded in the
  task's Status section.
- `make lint`/`make test.unit` pass if any file under lint/test scope was
  touched (documentation-only changes to `.md` files are not covered by
  `make lint`, but any code-adjacent comment change in `docker/init-firewall.sh`
  should still pass shellcheck, since it's a `.sh` file).

## Assumptions

- This plan's own planning-time investigation (DNS resolution and whois
  checks performed 2026-09-24) found strong, but not implementation-time-
  verified, evidence that Outcome (b) is the likely correct resolution —
  this task must independently re-confirm rather than treat that finding as
  settled fact, per Requirement 1.
- Requirement 3's in-container empirical verification is the part most
  likely to require escalation if the dispatch environment lacks Docker
  access or a way to meaningfully exercise `claude plugins marketplace
  add`/`install` against a real GitHub-hosted marketplace — this is
  anticipated, not a sign the task was scoped incorrectly; Outcome (c)
  exists specifically for this case.

## References

- `docker/init-firewall.sh` — the open-question comment block (lines
  456-469), section 2's GitHub CIDR handling generally, section 2.6's
  `registry.npmjs.org` gate (the closest precedent for "shared CDN, must be
  gated" reasoning, contrasted against this task's finding that
  `185.199.108.0/22` is GitHub-owned, not shared).
- `docker/rootfs/etc/cont-init.d/10-plugin-setup` — the in-container
  `claude plugins marketplace add`/`install` invocation this task's
  Requirement 3 investigates.
- `docs/architecture.md` — "GitHub's range list" subsection (under "Egress
  firewall"), and "Flow-tools provisioning: the `11-flow-tools-provision`
  stage and its firewall entry" (for the `10-plugin-setup` ordering
  context).
- `src/tool-versions.sh` — the host-side `raw.githubusercontent.com` fetches
  (`resolve_and_download_tools()`, near lines 43 and 46) this task's
  Requirement 2 confirms are out of scope.
- `docker/github-meta-ipv4.txt` — the vendored snapshot containing
  `185.199.108.0/22`.
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `ciX4`'s original
  text and its cross-reference to `Hy03` and `KMrt`.

## Status

**Outcome: succeeded — documentation-only (Outcome (b)).** Investigated and
closed followup `ciX4`/`KMrt` as "investigated, no action needed at this
time." Implemented 2026-09-24.

**Requirement 1 re-verification (re-run live, not transcribed from planning
time):**
- `docker/github-meta-ipv4.txt` (checked directly): still contains
  `185.199.108.0/22` on its own line — confirmed present, no code change
  needed.
- `dig +short <host> A`, re-run live:
  - `raw.githubusercontent.com` → `185.199.108.133`, `185.199.109.133`,
    `185.199.110.133`, `185.199.111.133`
  - `github.githubassets.com` → `185.199.108.215`, `185.199.109.215`,
    `185.199.110.215`, `185.199.111.215`
  - `objects.githubusercontent.com` → `185.199.108.133`, `185.199.109.133`,
    `185.199.110.133`, `185.199.111.133`
  - `avatars.githubusercontent.com` → `185.199.108.133`, `185.199.109.133`,
    `185.199.110.133`, `185.199.111.133`
  - All four resolved exclusively inside `185.199.108.0/22`; the
    planning-time finding holds.
- `whois 185.199.108.1`, re-run live: `inetnum: 185.199.108.0 -
  185.199.111.255` (exactly `185.199.108.0/22`), `netname:
  US-GITHUB-20170413`, `org-name: GitHub, Inc.` (RIPE, `org: ORG-GI58-RIPE`).
  Confirms GitHub's own dedicated allocation, not a shared CDN edge — the
  `registry.npmjs.org`/Cloudflare gating rationale does not transfer here.

**Requirement 2 grep sweep (re-run):** `grep -rn "githubusercontent\|githubassets" --include="*.sh" --include="*.md" --include="*.yaml" --include="*.json" . | grep -v '^\./plan/' | grep -v '^\./worktrees/'`
found hits in `docker/init-firewall.sh` (comment prose only — the dead
leading-dot entries this task's edit now supersedes), and
`src/tool-versions.sh` (the `raw.githubusercontent.com` fetches in
`resolve_and_download_tools()`, lines 43/46). Classification:
`resolve_and_download_tools()` is called from `src/index.sh` (line 772) in
the host-side "tool-version resolution + downloads" phase, gated on
`create`/`start`/`up`/`build`/`enter`, which runs entirely before any
`docker compose` invocation and therefore before any container or its
firewall exists — confirmed **host-side, out of scope** for
`docker/init-firewall.sh`'s allow-list. No other in-container-executed
script references these subdomains.

**Requirement 3 empirical verification (performed, not escalated — Docker
access was available):**
- Booted a real, uniquely-named `ai-sandbox` test instance (`--clean`, so it
  did not touch host `~/.claude` state) with a GitHub-hosted marketplace —
  `./bin/ai-sandbox.sh instances create github-egress-test --clean --quiet
  --add-marketplace "https://github.com/anthropics/claude-plugins-official"
  --enable-plugin github` — and let the real `firewall-init` sidecar apply
  the live default-deny ruleset. Confirmed via `docker logs` that
  `10-plugin-setup` ran under that firewall and both the marketplace add and
  plugin enable succeeded ("Clone complete... Successfully added
  marketplace", "enabling plugin: github", exit 0) — and via `claude plugin
  list` inside the container.
- Attempted this codebase's `dmesg`-based DROP-log-watching method first
  (matching the `registry.npmjs.org` gate's precedent). Found it unusable in
  this specific Docker-Desktop-for-macOS environment: a deliberately-blocked
  control case (`curl https://1.1.1.1` from inside the container, confirmed
  blocked by its own connection timeout) produced **no** visible kernel log
  line via `dmesg` from a privileged sibling container sharing the same VM
  kernel — so silence there cannot be used as evidence either way. Recording
  this as an explicit negative-method finding rather than silently relying on
  an unverified check.
- Pivoted to the task's alternative, more-direct method: observed actual TCP
  connections via in-container `ss -tn` polling (tight loop, no `sleep`)
  during three real operations run under the live firewall: `claude plugin
  marketplace update claude-plugins-official`, `claude plugin update github`,
  and a fresh `claude plugin install code-simplifier@claude-plugins-official`
  (confirmed to land real plugin file content under
  `~/.claude/plugins/marketplaces/.../code-simplifier/agents/code-simplifier.md`,
  not a metadata stub). Across all three operations the only IPv4
  destinations observed were `160.79.104.10:443` (Anthropic's already-covered
  API range) and `140.82.116.3:443` (inside the existing
  `140.82.112.0/20` GitHub floor) — **no connection to `185.199.108.0/22` or
  any other GitHub subdomain-specific address was observed**, and no
  SYN-SENT/blocked-attempt evidence appeared either. This is the positive
  result the task doc anticipated: the in-container marketplace/plugin
  machinery does not appear to need GitHub web/asset subdomains beyond what
  the floor + dynamic CIDR list already cover.
- Test instance deleted afterward (`ai-sandbox github-egress-test delete
  --quiet`); host `claude plugin`/`marketplace list` state confirmed
  unchanged before/after.

**Outcome:** (b) — documentation updated, no allow-list code change. Updated
`docker/init-firewall.sh`'s open-question comment block (near former lines
465-469) and `docs/architecture.md`'s "GitHub's range list" subsection with
this finding and evidence trail. Followup `ciX4` (and the underlying `KMrt`
question it surfaced) is closed as **investigated, no action needed at this
time** — GitHub's web/asset subdomain traffic is already covered by
`185.199.108.0/22`'s inclusion in the standard CIDR resolution path, and no
unmet in-container traffic need was found.

**Files touched:**
- `docker/init-firewall.sh` (comment-only; `shellcheck` passes)
- `docs/architecture.md`
- `plan/phase-01-github-cidr-hardening/006-document-github-subdomain-egress-coverage.md` (this Status section)

**Validation run:** `shellcheck docker/init-firewall.sh` (clean), `make lint`
(clean, full repo, `qa/.shell-lint.passed`), `make test.unit` (743 examples,
0 failures, `qa/unit-shell-test.txt`).
