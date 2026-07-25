# Add proxy.golang.org to Firewall Allow-List

## Purpose and scope

Resolve investigation finding 4 (see `plan/overview.md`'s "Investigation
findings" section, updated by this amendment) per the user's decision: give
`docker/init-firewall.sh` a dedicated, always-on allow-list entry for
`proxy.golang.org` (the Go module proxy), so a cold Go module cache no longer
needs the `web-search` capability opt-in to satisfy the new
`11-flow-tools-provision` stage's `make build.mcp` -> `go build` dependency
resolution (finding 4's original non-fatal warn-and-continue caveat is
unaffected by this task and remains the fallback for any host where this
entry's own resolution fails at boot — see Requirement 6).

This task edits `docker/init-firewall.sh` only — a different file from task
001's new `cont-init.d` script — so it carries no hard dependency on task 001
and may be implemented, validated, and merged independently of it, in either
order or in parallel.

No standard skill covers this; it is a small, self-contained addition to an
existing script. Follow that script's own established conventions closely
(see References) rather than inventing a new rule shape.

## Requirements

1. **File to edit:** `docker/init-firewall.sh`.

2. **Rule pattern — no hardcoded CIDR.** `proxy.golang.org` has no known
   narrow, stable, published CIDR the way `github.com` (`140.82.112.0/20`)
   and `anthropic.com`/`api.anthropic.com` (`160.79.104.0/23`) do — both of
   those were hardcoded specifically because a single-IP DNS snapshot was
   empirically unreliable against their round-robin pools, and both fixed
   CIDRs came from the vendor's own published, stable-range documentation
   (confirmed via testing/whois during those tasks). Google does not publish
   a narrow, dedicated CIDR specifically for `proxy.golang.org` the way
   GitHub/Anthropic do for their own endpoints — Google's own published
   network ranges (e.g. Google Cloud's netblocks) are broad, shared-service
   ranges spanning far more than this one host, and are exactly the CIDR-
   breadth risk class flagged by open followup `eDtU`. **Do not hardcode any
   such broad range on a guess.** Instead, follow this file's existing
   precedent for a single, fixed, known hostname that has no narrow published
   CIDR: the `host-access` capability's `host.docker.internal` resolution
   (further down in the same file) via `getent ahostsv4` — **not**
   `getent hosts`, which this image's `getent` returns as IPv6-only results
   for ordinary dual-stack hosts, per that same block's (and the
   `--allow-egress` block's) own documented findings — converted into a
   per-resolved-IP `iptables -A OUTPUT ... -j ACCEPT` rule.

3. **Placement.** Add a new block directly after the existing GitHub/Anthropic
   CIDR block (the file's numbered comment section "2") and before the
   loopback block (section "3"). Do not renumber sections 3-8; follow this
   file's own precedent of inserting numbered sub-blocks without renumbering
   later sections (sections "6.5" and "6.6" already do this for later
   insertions). Label the new block's comment header "2.5. proxy.golang.org
   (Go module proxy)".

4. **Unconditional, not capability-gated.** Resolve and apply this rule on
   every container boot, unconditionally — matching the always-on posture of
   the GitHub/Anthropic block, not the opt-in posture of `web-search` /
   `host-access` / `--allow-egress` / `network.allow`. This host is a fixed
   part of the platform's own default provisioning path (the new
   `11-flow-tools-provision` stage, which runs whenever the `flow` plugin is
   enabled, not behind any capability flag), not a per-user/per-profile
   opt-in, so its allow-list entry should not require one either.

5. **Port:** 443 (HTTPS) only — matching every existing static entry in this
   file (GitHub, Anthropic, marketplace hosts, `network.allow` entries all
   use 443-only; only `lan-access`, out of scope here, opens all ports).

6. **Fail-soft.** Guard the `getent` call and the resulting `iptables` call so
   a resolution failure never aborts the script — the same `|| true` posture
   the `host-access`/`--allow-egress` blocks already use, for the same
   reason: under this file's `set -euo pipefail`, an unguarded `getent`
   failure would be the pipeline's only non-zero stage and would abort the
   whole script. On resolution failure, print a warning to stderr naming the
   hostname (matching the `--allow-egress` block's
   `"init-firewall.sh: ... did not resolve; skipping"` wording style) and
   continue. Do **not** add a new `AI_SANDBOX_FIREWALL_MARKER_DIR` marker
   file for this — that mechanism exists for the `host-access` capability's
   own operator-visible status surface (`ai-sandbox detail`/`status`), not for
   a static default entry, and adding one here is out of scope. A resolution
   failure here simply means finding 4's original warn-and-continue caveat
   (documented by Phase 2) still applies for that boot.

7. **Comment density.** Match the file's existing documentation density for
   this block: explain (a) why no CIDR is hardcoded here (reference followup
   `eDtU`), (b) why `getent ahostsv4` and not `getent hosts`, (c) why this
   entry is unconditional rather than capability-gated, and (d) what depends
   on it (the `11-flow-tools-provision` stage's `make build.mcp` cold-cache
   path; reference `plan/overview.md`'s investigation finding 4).

8. **Scope boundary — no other Go-toolchain host.** Do not add
   `sum.golang.org` (the Go checksum database) or any other host in this
   task; the decision this task implements is scoped to `proxy.golang.org`
   only. If a committed `go.sum` in the flow checkout already carries
   checksums for every currently-pinned dependency, `go build`/`go mod
   download` verifies against that local `go.sum` rather than contacting
   `sum.golang.org` over the network for those already-recorded entries — so
   this may not be a live gap in practice. If implementation-time testing
   surfaces an actual, reproducible `sum.golang.org` requirement, do not add
   it silently; flag it as a new follow-up/decision point instead of
   expanding this task's scope.

## Validation

- `make lint` passes (shellcheck covers `docker/`, including this edit).
- Manual/inspection check: confirm the new block sits between the existing
  section-2 CIDR block and the section-3 loopback block, uses
  `getent ahostsv4` (not `getent hosts`), guards every fallible call with
  `|| true`, and introduces no bare command whose failure could abort the
  script under `set -euo pipefail`.
- End-to-end reachability check, modeled directly on
  `test/integration/container_spec.sh`'s existing allow-list regression tests
  (see its `'still allows egress to a default-allow-listed host'` and
  `'still allows egress to api.anthropic.com (5bMD CIDR fix)'` examples in
  the same `Describe` block): add a new `It` example there asserting
  ```sh
  ./bin/ai-sandbox.sh --quiet user-exec zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://proxy.golang.org"
  ```
  succeeds (status success) and returns a real HTTP status code proving an
  actual response was received (not a connection failure). Confirm the exact
  expected status code empirically during implementation — proxy.golang.org's
  root-path response behavior was not verified during planning, so do not
  assume `200`/`404` without checking; assert on whatever value
  implementation-time testing shows. Place the new example immediately after
  the `api.anthropic.com` example, with a comment naming this task as its
  provenance (mirroring the existing `5bMD`-referencing comment on that
  example).
- Confirm the existing disallowed-host regression test
  (`curl ... https://example.com` expected to fail) still fails as before —
  this change must not broaden the default-deny in any unintended way.
- Manually confirm, during implementation, that `getent ahostsv4
  proxy.golang.org` actually resolves on a real host — the one variable this
  task's static review cannot fully control end-to-end.

## Assumptions

- Google does not publish a narrow, dedicated, stable CIDR for
  `proxy.golang.org` specifically (as distinct from a broad shared-service
  range covering many unrelated Google properties). Treat this as
  authoritative unless the implementing agent finds documented evidence of an
  officially-published, narrow, dedicated range for this exact host — if such
  evidence turns up, flag it as a decision point rather than silently
  switching to a CIDR-based rule, since that would be a different rule shape
  than this task specifies.
- `sum.golang.org` is out of scope for this task (Requirement 8); a
  discovered live need for it is a new follow-up, not a silent scope
  expansion here.
- Task 001's `11-flow-tools-provision` stage does not need to exist yet for
  this task to be implemented or validated — this task only touches
  `docker/init-firewall.sh`, independent of the cont-init script.

## References

- `docker/init-firewall.sh` — the file this task edits. Read its section-2
  (GitHub/Anthropic CIDR) block and its `host-access`/`--allow-egress`
  (`getent ahostsv4`) blocks in full before implementing, for the exact
  comment-density and guard-idiom precedent to match.
- `plan/overview.md`'s "Investigation findings" (finding 4, as updated by
  this amendment) — the caveat this task resolves.
- `test/integration/container_spec.sh` — the existing allow-list
  regression-test precedent (`'still allows egress to a default-allow-listed
  host'`, `'still allows egress to api.anthropic.com (5bMD CIDR fix)'`) this
  task's own validation extends.
- `plan/followups.yaml` item `eDtU` — the open CIDR-breadth-risk followup
  this task's Requirement 2 deliberately avoids adding to.

## Status

- **Outcome:** succeeded
- **Date:** 2026-07-25
- **Summary:** Added a new "2.5. proxy.golang.org (Go module proxy)" block to
  `docker/init-firewall.sh`, directly after the section-2 GitHub/Anthropic
  CIDR block and before the section-3 loopback block, without renumbering
  later sections. The block resolves `proxy.golang.org` unconditionally on
  every boot via `getent ahostsv4` (confirmed, via `docker run ubuntu:latest`,
  that `getent hosts proxy.golang.org` returns only an IPv6 address on this
  image while `getent ahostsv4` returns the IPv4 A-record `142.251.214.49`),
  allow-lists the resolved IP on tcp/443 only, and guards both the `getent`
  call and the `iptables` call with `|| true` so a resolution failure
  cannot abort the script under `set -euo pipefail` (prints
  `"init-firewall.sh: proxy.golang.org did not resolve; skipping"` to stdout
  on that path, matching the `--allow-egress` block's wording style). No
  `AI_SANDBOX_FIREWALL_MARKER_DIR` marker was added, per Requirement 6.
  `sum.golang.org` and all other Go-toolchain hosts were left out of scope,
  per Requirement 8 — implementation-time testing did not surface a live
  `sum.golang.org` need.
- **Validation:**
  - `make lint` — passed (shellcheck clean across `src/`, `docker/`, `test/`,
    including this edit).
  - Manual/inspection check — confirmed: new block sits between section 2
    and section 3, uses `getent ahostsv4` (not `getent hosts`), both
    fallible calls guarded with `|| true`, no bare command whose failure
    could abort the script under `set -euo pipefail`.
  - End-to-end reachability check — added a new `It 'still allows egress to
    proxy.golang.org (phase-01 task 003)'` example to
    `test/integration/container_spec.sh`, immediately after the
    `api.anthropic.com` (5bMD) example. Empirically confirmed (both on the
    host and via `docker run ubuntu:latest curl ...`) that an unauthenticated
    GET to `https://proxy.golang.org`'s root path returns HTTP `200` (a real
    response, not a route match), so the test asserts on `200`. Ran via
    `shellspec "test/integration/container_spec.sh:259"` (the new example's
    own line, since the `-E`/`--example` ShellSpec filter flags were found to
    return 0 matches against any pattern in this project's ShellSpec
    0.28.1/`.shellspec` setup — flagged below) — 1 example, 0 failures.
  - Disallowed-host regression (`https://example.com`) — still fails as
    before (curl exit 28, connection timeout, non-success status); confirmed
    via `shellspec "test/integration/container_spec.sh:226"` — 0 failures
    (ShellSpec reports it as a WARNED, not FAILED, example: an unrelated,
    pre-existing diagnostic about unasserted stdout/stderr content, not a
    test failure, and not something this task's diff touches).
  - Also spot-ran the adjacent `'still allows egress to a
    default-allow-listed host'` (github.com) and `'still allows egress to
    api.anthropic.com (5bMD CIDR fix)'` examples (lines 236, 244) alongside
    the disallowed-host example in the same run — both still pass
    unaffected by this change.
  - A full, unfiltered `shellspec test/integration/container_spec.sh` run
    was also done for a broader regression sanity check: 31 examples, 2
    failures, 2 warnings. The 2 failures are both pre-existing
    `sandbox-volumes` overlay-drift examples (`'reports clean status on an
    untouched overlay'`, `'shows a diff for the drifted path'`) unrelated to
    this task's diff — environmental host-config drift against this
    worktree's `~/.config`, not caused by this change. The 2 warnings are
    the same pre-existing, non-failing diagnostics noted above
    (`'cannot flush the firewall...'` and the disallowed-host example).
- **Manual host-resolution confirmation (Requirement/Validation item):**
  `getent ahostsv4 proxy.golang.org` was confirmed to resolve (via `docker
  run --rm ubuntu:latest getent ahostsv4 proxy.golang.org`, since this task's
  implementation host is macOS and has no native `getent`) to
  `142.251.214.49`, matching the image `docker/Dockerfile.base` builds from.
- **Assumptions applied:** Per the task doc's `## Assumptions`, no evidence
  of an officially-published, narrow, dedicated CIDR for `proxy.golang.org`
  was found or searched for beyond the task doc's own framing; the
  `getent ahostsv4`-based rule shape was implemented as specified without
  reopening that question.
- **Files touched:** `docker/init-firewall.sh`,
  `test/integration/container_spec.sh`,
  `plan/phase-01-flow-tools-provisioning/003-add-proxy-golang-org-firewall-allow-list.md`.

## Metadata

architectural_impact: true
