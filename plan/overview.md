# GitHub CIDR Egress Hardening

## Purpose and scope

This plan addresses a batch of six open followups (`l27x`, `qcAD`, `6xcX`,
`dFNK`, `olny`, `ciX4`) surfaced by the 2026-09-24 phase review of the
`lifecycle-egress-fixes` plan's `phase-03-github-egress-robustness` phase.
All six concern the GitHub CIDR egress mechanism: `src/github-ranges.sh`
resolves GitHub's published IP ranges (via `api.github.com/meta`, cached,
with a hardcoded `140.82.112.0/20` floor CIDR) host-side, and
`docker/init-firewall.sh` re-validates and materializes the resolved list as
`iptables` `ACCEPT` rules in the firewall-init sidecar. This plan does not
touch any other part of the firewall/egress system (Anthropic CIDR,
`proxy.golang.org`/`registry.npmjs.org` gates, capability-driven dynamic
rules, marketplace/`network.allow`/`--allow-egress` handling) except where a
task's own fix incidentally shares a helper function.

In scope:

1. **`l27x` (security)** — both entry validators
   (`docker/init-firewall.sh`'s `_is_valid_github_cidr_entry()` and
   `src/github-ranges.sh`'s `_github_ranges_is_valid_entry()`) accept any
   prefix `/8`-`/32`, so a spoofed/malicious `/8` entry would grant `ACCEPT`
   (ports 22/443/80) to 16.7M addresses from one list entry, undermining the
   "safety cap against an accidental whole-internet-ish CIDR grant" design
   goal already stated in both files' comments. Tighten the floor to `/16`
   (see task 1 for the chosen rationale) in both validators.
2. **`qcAD` (bug)** — `docker/init-firewall.sh`'s
   `GITHUB_CIDRS_MAX_ENTRIES=256` counts the floor CIDR as one of the 256
   (`applied_count` starts at 1), while `src/github-ranges.sh`'s
   `GITHUB_RANGES_MAX_ENTRIES=256` caps only the host-resolved list before
   the floor is added — so a host source that validates to exactly 256
   entries presents the sidecar with 257 total and the sidecar silently
   drops the 256th. Align the caps so a successful host-side resolution can
   never silently lose an entry at the sidecar boundary.
3. **`6xcX` (efficiency)** — the loop over `_resolve_github_cidrs()`'s
   output in `docker/init-firewall.sh` issues three individual `iptables -A`
   invocations per non-floor entry (up to ~768 subprocess forks/lock
   acquisitions on every firewall-init sidecar boot, which reruns on every
   idempotent `start`/`enter`/`create`/`up`/`fix-ssh`). Fold these rules into
   an atomic `iptables-restore` payload instead, following the pattern this
   script already uses elsewhere (`_apply_baseline_v4()`,
   `_reset_staging_chains()`), while preserving exact rule semantics (same
   three ports, same `ACCEPT` behavior, same ordering relative to other
   rules). This is the riskiest, most involved task in this batch.
4. **`dFNK` (efficiency/reliability)** — `src/github-ranges.sh`'s
   `resolve_github_cidrs()` treats "no cache file" and "cache write failed"
   identically and discards the cache-write result
   (`_github_ranges_write_cache ... || true`), so an unwritable cache
   directory silently converts "network cost bounded by TTL" into "network
   cost on every `create`/`start`/`enter`/`up`/`fix-ssh` invocation." Log
   once (log-once-per-invocation is sufficient; a repeated warning on every
   call is noisy) via `qecho` when the cache write fails, so this failure
   mode is at least visible under verbose output.
5. **`olny` (needs investigation)** —
   `test/integration/docker_proxy_dropped_profile_spec.sh:62` fails in a
   full `make test.integration` run (`The output should include "deleted"`
   got `ai-sandbox-docker-td-capdrop_firewall-handshake"` instead), never
   root-caused by the `lifecycle-egress-fixes` plan. Reproduce, root-cause,
   and fix directly, or confirm it is organically fixed/exposed by task 4's
   iptables-restore refactor (in which case this task runs after task 4 and
   re-verifies), or document clearly why it is out of scope and should be
   re-filed if genuinely unrelated.
6. **`ciX4` (judgment call, may resolve as documentation-only)** — followup
   `KMrt`'s original question (which GitHub web/asset subdomains —
   `raw.githubusercontent.com`, `*.githubassets.com`, etc. — does
   ai-sandbox's in-container traffic actually need beyond the git/API CIDR
   ranges already covered?) was never resolved, and is now live in
   production rather than theoretical. Investigate and either add
   concretely-justified entries with documented rationale, or document the
   open question explicitly and close it as "investigated, no action needed"
   with recorded reasoning, or flag for manager escalation if genuinely
   unresolvable from static/light-empirical investigation alone.

Out of scope: anything in the two alternative followup batches the project
owner did not select this round (test-suite-integrity, mount/security
hardening); any change to the Anthropic CIDR rule, the `web-search`/
`host-access`/`lan-access` capability blocks, or the
`proxy.golang.org`/`registry.npmjs.org` per-boot resolution blocks, except
where a shared helper (e.g. `qecho`, `is_valid_ipv4_cidr`) is touched
incidentally; any change to `AI_SANDBOX_GITHUB_CIDRS`'s wire format or the
`docker-compose.yaml` env-var wiring.

## Current status

No code has been changed yet. This plan registers a single phase,
`phase-01-github-cidr-hardening`, with six tasks. Execution starts at task 1.

## Overview

Single phase: **GitHub CIDR Egress Hardening**
(`plan/phase-01-github-cidr-hardening/`). All six tasks touch a small,
coherent area (`docker/init-firewall.sh`, `src/github-ranges.sh`, their unit
specs, one integration spec, and `docs/architecture.md`), so this plan does
not need a multi-phase decomposition or research delegation — every task's
scope was fully determined during this planning session's own investigation
(see the per-task `## References`/`## Assumptions` sections for what was
already confirmed, including live DNS/whois checks for task 6).

1. [`001-tighten-github-cidr-validation-floor.md`](./phase-01-github-cidr-hardening/001-tighten-github-cidr-validation-floor.md)
   (`sonnet-med`) — followup `l27x`. Tighten both entry validators' accepted
   prefix floor from `/8` to `/16`; update both files' rationale comments and
   both unit specs' boundary tests.
2. [`002-align-github-cidr-entry-caps.md`](./phase-01-github-cidr-hardening/002-align-github-cidr-entry-caps.md)
   (`sonnet-med`) — followup `qcAD`. Set `GITHUB_RANGES_MAX_ENTRIES` to 255
   (one less than `GITHUB_CIDRS_MAX_ENTRIES`); update the comment explaining
   the offset and add a boundary-alignment test.
3. [`003-distinguish-github-cache-write-failure.md`](./phase-01-github-cidr-hardening/003-distinguish-github-cache-write-failure.md)
   (`sonnet-med`) — followup `dFNK`. Distinguish a cache-write failure from a
   cache miss in `resolve_github_cidrs()` and log it once via `qecho`.
4. [`004-batch-github-cidr-rules-via-iptables-restore.md`](./phase-01-github-cidr-hardening/004-batch-github-cidr-rules-via-iptables-restore.md)
   (`sonnet-high`) — followup `6xcX`. Replace the per-entry `iptables -A`
   loop with a single batched `iptables-restore` payload appended to the
   `STAGE_OUTPUT` chain. Highest risk/complexity task in this batch;
   `architectural_impact: true` (changes the mechanism `docs/architecture.md`
   documents in its "Build in staging chains" paragraph).
5. [`005-investigate-dropped-profile-delete-output-flake.md`](./phase-01-github-cidr-hardening/005-investigate-dropped-profile-delete-output-flake.md)
   (`sonnet-med`) — followup `olny`. Investigate and fix (or definitively
   scope out) the full-suite-only integration test failure.
6. [`006-document-github-subdomain-egress-coverage.md`](./phase-01-github-cidr-hardening/006-document-github-subdomain-egress-coverage.md)
   (`sonnet-med`) — followup `ciX4`. Confirm (this planning session found
   strong evidence, requiring live re-verification, not blind trust) whether
   GitHub's own published `.web` meta key already covers the GitHub
   web/asset subdomains in question, and document the outcome.

**Parallel-eligible:** tasks 1, 2, 3, and 6 touch non-overlapping regions of
their files and can run concurrently. Task 4 should start only after tasks 1
and 2 land, to avoid compounding merge risk in the highest-risk task with
two small, unrelated concurrent diffs to the same files (not a hard logical
dependency — task 4's own diff is confined to the rule-application loop,
disjoint from tasks 1/2's edits). Task 5 has a hard dependency: per the
change request, it must run after task 4 lands, so its investigation can
determine whether task 4's refactor already changed or exposed the observed
symptom.

A `doc-updates` phase (phase 2) is added after this phase per the
architectural-implications check, triggered by task 4's
`architectural_impact: true`.
