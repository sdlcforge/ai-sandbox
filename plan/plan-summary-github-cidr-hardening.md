# Plan Summary: github-cidr-hardening

## What was planned and why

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

## What shipped

### Phase 01 — GitHub CIDR Egress Hardening

1. **Tighten GitHub CIDR Validation Floor** (`001-tighten-github-cidr-validation-floor.md`, tier `sonnet-med`) — Tightened the GitHub CIDR allow-list floor from /8 to /16 consistently across docker/init-firewall.sh's _is_valid_github_cidr_entry() and src/github-ranges.sh's _github_ranges_is_valid_entry(), per followup l27x. Updated comments/contract block/skip-log line, updated boundary tests, added new resolver spec example. Re-ran vendored-snapshot prefix check (unchanged: 2x /20, 2x /22, 74x /32). All validation passed.
   Commit `5983e1c`, merged at `535fe17`.

2. **Align GitHub CIDR Entry Caps** (`002-align-github-cidr-entry-caps.md`, tier `sonnet-med`) — Changed GITHUB_RANGES_MAX_ENTRIES from 256 to 255 so floor+host-list never exceeds GITHUB_CIDRS_MAX_ENTRIES=256; added two boundary unit tests; confirmed via ad hoc check.
   Commit `5d0cd31`, merged at `f770047`.

3. **Distinguish GitHub Cache-Write Failure From Cache Miss** (`003-distinguish-github-cache-write-failure.md`, tier `sonnet-med`) — Replaced resolve_github_cidrs()'s discarded cache-write status with an explicit check; on failure it now emits one qecho warning before continuing with the freshly-fetched value and returning 0. Added a unit test forcing the write to fail during a successful fetch. Confirmed single production call site. All validation passed.
   Commit `8391fc5`, merged at `8b90b9f`.

4. **Batch GitHub CIDR Rules Via Iptables-Restore** (`004-batch-github-cidr-rules-via-iptables-restore.md`, tier `sonnet-high`) — Replaced docker/init-firewall.sh's per-entry iptables -A loop over non-floor GitHub CIDR entries with a single batched iptables-restore --noflush payload appended to STAGE_OUTPUT, preserving floor rules and skipping the restore call when there are no non-floor entries. Full live validation executed: unit suite (747 examples), required integration specs (75 examples, 0 failures across two runs), and full make test.integration (288 examples) with no new failures (3 non-clean_container_spec.sh failures confirmed pre-existing via A/B re-run). Measured ~24% reduction in firewall-init sidecar duration at 78 non-floor entries.
   Commit `d44fc42`, merged at `31cf9c5`.

5. **Investigate Dropped-Profile Delete Output Flake** (`005-investigate-dropped-profile-delete-output-flake.md`, tier `sonnet-med`) — Reproduced the flake deterministically and confirmed root cause: docker volume rm/docker rm -f leak the removed-resource name to stdout on success, and qecho's deleted message never prints because QUIET is unconditionally 1. Fixed by redirecting stdout on all 5 docker volume rm/docker rm -f call sites in delete and clean arms of src/index.sh, and updated the flaky assertion to check for empty stdout. All validations pass; full-suite's other failures are pre-existing/environmental (Keychain access).
   Commit `06c6e48`, merged at `d32b6e7`.

6. **Document GitHub Subdomain Egress Coverage** (`006-document-github-subdomain-egress-coverage.md`, tier `sonnet-med`) — Re-verified 185.199.108.0/22 is GitHub's own dedicated RIPE allocation and that raw.githubusercontent.com fetches in src/tool-versions.sh are host-side/out-of-scope. Booted a real disposable ai-sandbox instance with a GitHub-hosted marketplace under the live firewall and exercised marketplace-add/update plus a fresh plugin install while polling connections; observed traffic landed only on already-allow-listed GitHub floor and Anthropic ranges, no subdomain-specific traffic. Documented in docker/init-firewall.sh and docs/architecture.md. Outcome (b): no allow-list code change; followups ciX4/KMrt close as investigated, no action needed. make lint and make test.unit (743 examples) pass.
   Commit `efc0dbe`, merged at `f364f48`.

### Phase 02 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Updated two passages in docs/architecture.md's egress-firewall section to reflect task 4's GitHub CIDR batching change: separated the unchanged rule shape from the changed mechanism, and named the GitHub non-floor entries as the one documented exception to the file's ordinary-iptables -A pattern. Confirmed docs/ai-sandbox-profiles-spec.md needs no change.
   Commit `4bc3008`, merged at `d122fe6`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`DfUj`** — **Pre-existing (not introduced by this task): q** — Pre-existing (not introduced by this task): qecho() writes to stdout, not stderr, and resolve_github_cidrs()'s only call site captures its stdout via command substitution. Both the pre-existing 'could not fetch' warning and this task's new cache-write-failure warning would leak into AI_SANDBOX_GITHUB_CIDRS's value if QUIET were ever 0 for create/start/enter/up/fix-ssh. Currently unreachable (no CLI flag sets QUIET=0 for those commands today), so out of scope for this task; would need a redesign of how this function's informational output reaches the terminal.

- **`b9Ke`** — **Two pre-existing, unrelated make test.integra** — Two pre-existing, unrelated make test.integration failures beyond the already-known docker_proxy_dropped_profile_spec.sh: docker_proxy_start_drift_spec.sh fails identically against both original and batched-restore versions (likely same root cause task 5 investigates, but task 5's doc only names the dropped-profile spec explicitly); config_overlay_ownership_spec.sh failed once in the full-suite run but did not reproduce on a targeted re-run — an intermittent flake unrelated to this task's scope.

- **`vDYY`** — **Pre-existing, cross-cutting: QUIET is uncondi** — Pre-existing, cross-cutting: QUIET is unconditionally 1 for every ai-sandbox command today (src/utils.sh's source-time default runs before parse_options' Phase 5 QUIET-default logic ever applies), making the detail-command QUIET=0 branch dead code and contradicting CLAUDE.md's 'status defaults to verbose (QUIET=0)' line. Already known/documented elsewhere in the codebase; out of this task's scope per its own escalation guidance. Flagging in case the manager wants to file it as its own followup.

- **`4ogo`** — **Checked the context-note lead about docker_pr** — Checked the context-note lead about docker_proxy_start_drift_spec.sh sharing this root cause: it passed cleanly in isolation (3 examples, 0 failures) and already avoids the qecho/QUIET pitfall via a documented workaround. No fix made there (out of scope); recording as a lead result, not resolved or dismissed.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — GitHub CIDR Egress Hardening

- [x] [001-tighten-github-cidr-validation-floor.md](./phase-01-github-cidr-hardening/001-tighten-github-cidr-validation-floor.md) — tier `sonnet-med` · branch `plan/github-cidr-hardening-01-001` · commit `5983e1c` · merge `535fe17`
- [x] [002-align-github-cidr-entry-caps.md](./phase-01-github-cidr-hardening/002-align-github-cidr-entry-caps.md) — tier `sonnet-med` · branch `plan/github-cidr-hardening-01-002` · commit `5d0cd31` · merge `f770047`
- [x] [003-distinguish-github-cache-write-failure.md](./phase-01-github-cidr-hardening/003-distinguish-github-cache-write-failure.md) — tier `sonnet-med` · branch `plan/github-cidr-hardening-01-003` · commit `8391fc5` · merge `8b90b9f`
- [x] [004-batch-github-cidr-rules-via-iptables-restore.md](./phase-01-github-cidr-hardening/004-batch-github-cidr-rules-via-iptables-restore.md) — tier `sonnet-high` · branch `plan/github-cidr-hardening-01-004` · commit `d44fc42` · merge `31cf9c5`
- [x] [005-investigate-dropped-profile-delete-output-flake.md](./phase-01-github-cidr-hardening/005-investigate-dropped-profile-delete-output-flake.md) — tier `sonnet-med` · branch `plan/github-cidr-hardening-01-005` · commit `06c6e48` · merge `d32b6e7`
- [x] [006-document-github-subdomain-egress-coverage.md](./phase-01-github-cidr-hardening/006-document-github-subdomain-egress-coverage.md) — tier `sonnet-med` · branch `plan/github-cidr-hardening-01-006` · commit `efc0dbe` · merge `f364f48`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/github-cidr-hardening-02-001` · commit `4bc3008` · merge `d122fe6`
