# Plan Summary: lifecycle-egress-fixes

## What was planned and why

Targeted bug fixes and one egress-robustness improvement to the existing, mature `ai-sandbox` CLI. The plan was requested for four followup items or groups from `plan/followups.yaml`: `AQag` (corroborated by `EBRa` and `W4df`), `9bYu` (corroborated by `5bp3` item (c)), `M8ya`, and `vqQr` (corroborated by `BC7Q`, with `KMrt` as context). None of this is new feature work or a refactor.

**`M8ya` is not planned.** At planning time it did not reproduce against current source: two live create → delete cycles, including a proxy-sidecar, recreated, stopped-before-delete instance, removed the handshake volume cleanly. The fix commit (`1876bb0`, 2026-07-29) predates the followup. The evidence is in [current-state verification](./notes/current-state-verification.md). It is reported back to the manager as apparently already resolved.

**What must change:**

1. Integration specs that invoke stale CLI grammar are modernized to the current `src/options.sh` grammar. Stale grammar here means ai-sandbox's own flags placed after a forwarding verb, or the retired `status` verb. After this, those specs no longer fail for grammar reasons.
2. A config-unchanged bare `start` (or `enter`) no longer implicitly recreates an instance that was created with an explicit `--profile` list.
3. Default GitHub egress covers the addresses `github.com` actually resolves to, including GitHub's Azure-fronted endpoints, instead of a single static `/20`.

**What must not change:**

- The documented CLI grammar, including the passthrough boundary: README.md's "Passthrough boundary and the end-of-options marker". The specs adapt to the grammar, not the other way round.
- The "explicit invocation always wins" and "no silent recreate without consent" invariants (docs/architecture.md, "Matches" subsection).
- The firewall's never-open invariant and staging-chain build/promote contract (header of `docker/init-firewall.sh`).
- `plan/followups.yaml`. The manager owns it; tasks report which followups they close.

**Hard constraints (every task):**

- Never use `git stash` in a task worktree. Use Read/Write content swaps or a worktree-local scratch commit instead (CLAUDE.md).
- `make lint` (shellcheck) must pass. Any disabled check carries an inline reason comment.
- Preserve and extend the `qecho` convention: `qecho` for informational output, which respects `QUIET`; plain `echo`/`printf` to stderr for errors and warnings that must always show.
- Edit `src/`, then run `make build`. Never edit `bin/ai-sandbox.sh`, which is generated and gitignored.
- The plan worktree was created without dependencies. Each task worktree must install Node dependencies (`npm install`) before `make build` can run.
- Validate with `make lint`, `make test.unit`, and targeted `shellspec` / `make test.integration` runs. Do **not** treat `make qa`'s exit code as a single gate: it halts at the first failing prerequisite before reaching lint/unit. That is a known limitation and out of scope here.

**Success criteria:**

- The edited spec files pass live, or fail only for diagnosed, non-grammar reasons that the task report names. `clean_container_spec.sh` needs host Keychain access that a dispatched agent session lacks (CLAUDE.md). It is verified statically from agent sessions and needs a human-terminal run for positive validation.
- A named instance created with `--profile base --profile mirror` keeps the same container ID across a bare `start` while running and across `stop` then `start`, with no Compose "Recreate".
- `curl --resolve github.com:443:<Azure-fronted GitHub /32>` from inside a default instance succeeds, and a non-allow-listed host is still blocked.

Phases run in order. Phase 1 comes first because a clean integration baseline de-risks validation for the later phases. Phase 2 benefits from that baseline but doesn't hard-depend on it. Phase 3 is independent of Phases 1-2, so its tasks could run in parallel with Phase 2 if the manager chooses. Phase 4 documents what Phases 2-3 changed.

### Phase 1: Test-suite grammar hygiene

- [`001-modernize-stale-integration-spec-grammar`](./phase-01-test-grammar-hygiene/001-modernize-stale-integration-spec-grammar.md) (`sonnet-med`). Move ai-sandbox's own flags in front of `user-exec` in `docker_proxy_spec.sh` and `network_allow_spec.sh`, and fix those files' stale header comments. Replace the retired `status` verb with `detail` in `named_instance_enter_spec.sh`. Live-confirm that `clean_container_spec.sh` and `lifecycle_spec.sh`, both already grammar-clean, pass. Run the full `make test.integration` once and triage any residual failures without fixing them.

A single task, so there is no parallelism.

### Phase 2: Lifecycle correctness

- [`001-stabilize-profiles-label-across-lifecycle`](./phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle.md) (`sonnet-high`, followups `9bYu` and `5bp3`(c)).
  - Make the `ai.sandbox.profiles` label value identical between `create` and every later restoring command, by deriving `SANDBOX_PROFILES` from the effective `PROFILES` after `restore_saved_config()` instead of only on `create`.
  - Add `ai.sandbox.profiles` to `running_config_matches()` so a genuine profile-list change prompts before recreating.
  - Audit for any other create-vs-start Compose config drift.
  - Add unit coverage and a no-recreate integration spec.

A single task, so there is no parallelism. `M8ya` was dropped; see Purpose and scope.

### Phase 3: GitHub egress robustness

The design is in [GitHub egress design](./notes/github-egress-design.md). It replaces the static `140.82.112.0/20` rule with GitHub's own published `api.github.com/meta` IPv4 ranges (union of `web`, `api`, and `git`). Those ranges are resolved host-side with a cache and a vendored-snapshot fallback, then passed to the firewall-init sidecar only.

- [`001-firewall-consume-github-range-list`](./phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md) (`sonnet-med`). `docker/init-firewall.sh` applies 22/443/80 rules for every validated entry of a new `AI_SANDBOX_GITHUB_CIDRS` variable, with `140.82.112.0/20` as an unconditional floor. It also wires that variable onto the `firewall-init` service only, and adds a unit spec.
- [`002-source-github-ranges-from-meta`](./phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md) (`sonnet-high`). A host-side resolver in `src/`: fresh cache, then live meta fetch, then stale cache, then vendored snapshot. It validates strictly, caps the entry count, is never fatal, and exports `AI_SANDBOX_GITHUB_CIDRS`. Also adds a vendored snapshot file, unit tests, and a deterministic `curl --resolve` integration spec.

**Sequential:** 002 depends on 001's variable contract (name, `|`-join format, sidecar-only wiring).

### Phase 4: Documentation updates

- [`001-update-architecture-docs`](./phase-04-doc-updates/001-update-architecture-docs.md) (`sonnet-high`, mandated tier). Reconcile `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and README.md with the Phase 2 lifecycle changes and the Phase 3 egress-policy change.

## What shipped

### Phase 01 — Test-Suite Grammar Hygiene

1. **Modernize Stale Integration Spec Grammar** (`001-modernize-stale-integration-spec-grammar.md`, tier `sonnet-med`) — Rewrote the three stale-grammar integration specs to current CLI grammar (prescan '--quiet name user-exec' form, config flags dropped not moved, status->detail). All three pass live; both verify-only files confirmed (lifecycle_spec.sh green, clean_container_spec.sh grammar valid with documented Keychain-limitation failures). Repo-wide sweep found no further stale-grammar hits. build/lint/test.unit green. One out-of-scope full-suite anomaly (docker_proxy_dropped_profile_spec.sh) diagnosed and flagged, not fixed.
   Commit `3cf87d5`, merged at `b7d7bd03b0ffff93f50c1327e7b0f3350d174e17`.

### Phase 02 — Lifecycle Correctness

1. **Stabilize Profiles Label Across Lifecycle** (`001-stabilize-profiles-label-across-lifecycle.md`, tier `sonnet-high`) — Fixed followup 9bYu / 5bp3(c): the ai.sandbox.profiles label was previously derived only on create, so every later command rendered it empty, silently recreating profile-created instances on a bare start/enter. Moved the derivation to a new sandbox_profiles_label() helper (src/utils.sh) called from src/index.sh after restore_saved_config() runs, for every command, and added the label as the 17th/last field running_config_matches() compares, so a genuine profile-list change now correctly prompts instead of a spurious one recreating silently. Verified live before and after against a real Docker daemon. Broader invariant audit found no other instance of the create-only-assignment bug class. All validation green: lint, 721 unit examples, and 36 live integration examples across 5 spec files (1 new).
   Commit `67b5739`, merged at `11bf6ab7227424b387016d568ca455bc1d53134c`.

### Phase 03 — GitHub Egress Robustness

1. **Firewall Consume GitHub Range List** (`001-firewall-consume-github-range-list.md`, tier `sonnet-med`) — Implemented the AI_SANDBOX_GITHUB_CIDRS contract end-to-end at the sidecar consumption site: docker/init-firewall.sh now parses/validates/dedupes the '|'-joined range list via a standalone, iptables-free, unit-testable function (_resolve_github_cidrs()), keeps the existing 140.82.112.0/20 floor unconditional, and applies the same three port rules to each additional valid entry; docker/docker-compose.yaml wires the variable onto the firewall-init sidecar only, with an explicit comment on why it must never also go on the ai-sandbox service. All validation passed, including a live integration smoke test with a negative control confirming attribution. No decisions required manager input.
   Commit `7db6bda`, merged at `4e479ed73fd2c9c78d7e56a14cf729e48d958759`.

2. **Source GitHub Ranges From Meta** (`002-source-github-ranges-from-meta.md`, tier `sonnet-high`) — Implemented src/github-ranges.sh's resolve_github_cidrs() (fresh-cache -> live-fetch-with-cache-rewrite -> stale-cache -> vendored-snapshot fallback chain, IPv4/CIDR validation reusing src/utils.sh helpers plus task 001's floor and 256-entry cap), wired into src/index.sh gated to exactly the five commands that bring firewall-init up, added the vendored snapshot (78 live-fetched entries), and added unit plus live-integration coverage. Confirmed task 001's contract untouched. Hit and fixed one real bug: an associative-array dedup broke live bash 3.2 despite passing unit tests under Homebrew bash 5. Fully live-verified Requirement 6 (no-recreate) with positive/negative curl probes.
   Commit `b0c753e`, merged at `2f34b3d0b1cc37478d22436439eca45fd50726c5`.

### Phase 04 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Updated docs/architecture.md (Rule shape, Command flow, env-var passthrough pattern, proxy.golang.org contrast paragraph) and docs/ai-sandbox-profiles-spec.md (mounts-label restore-source correction) to reflect phase 2's ai.sandbox.profiles/running_config_matches() changes and phase 3's GitHub egress floor-plus-dynamic-list design. Both architecture-conformance findings from phase 3's review are now closed. README.md and docs/next-steps.md reviewed, no changes needed. All validation checks passed; no plan/phase/task-name references introduced into the docs.
   Commit `b6d52f6`, merged at `b11bdc0e8c994682916baab0c5cc40d89fc2898a`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`olny`** — **test/integration/docker_proxy_dropped_profile** — test/integration/docker_proxy_dropped_profile_spec.sh:62 ('succeeds (no hard-abort, task 002) when deleting with no --profile flag against the now-unresolvable profile') fails in the full make test.integration run: 'The output should include "deleted"' got 'ai-sandbox-docker-td-capdrop_firewall-handshake' instead. Outside this task's in-scope and verify-only lists, not stale grammar, doesn't match vqQr or 9bYu. Undiagnosed beyond this observation; recommend routing to a new or existing followup.

- **`Wjzc`** — **docs/architecture.md's 'Rule shape' section s** — docs/architecture.md's 'Rule shape' section still describes GitHub as matched by its singular stable CIDR, literally true today since AI_SANDBOX_GITHUB_CIDRS is empty by default until task 002 lands; not task-caused drift, left untouched, but flagged as a likely follow-up once task 002 populates the variable by default.

- **`Hy03`** — **Per plan/notes/github-egress-design.md's scop** — Per plan/notes/github-egress-design.md's scope notes, once task 002 supplies GitHub's actual published range set, the union will incidentally include 185.199.108.0/22 (raw.githubusercontent.com / *.githubassets.com), bearing on open followup KMrt. Not affected by this task specifically since it populates no production values, but relevant once task 002 lands.

- **`VNAf`** — **docs/architecture.md's 'Rule shape' section s** — docs/architecture.md's 'Rule shape' section still describes GitHub as matched by its stable, long-published CIDR (singular framing) -- no longer reflects the combined task-001+002 reality (a dynamically host-resolved, cached, ~78-entry multi-CIDR list with a vendored fallback). plan/notes/github-egress-design.md's own scope notes flagged this should be called out in docs/architecture.md, but it wasn't listed in either task's 'Files expected to change'. Recommend phase 4 (doc-updates) or the manager address this.

- **`ciX4`** — **KMrt's incidental coverage (185.199.108.0/22,** — KMrt's incidental coverage (185.199.108.0/22, raw.githubusercontent.com/*.githubassets.com) is now live in practice, not just theoretical, since this task is the first to wire a production AI_SANDBOX_GITHUB_CIDRS value. KMrt's own open question (which subdomains are actually needed) remains unresolved; not decided by this task.

- **`l27x`** — **GitHub CIDR /8 prefix floor too permissive** — [phase-03-github-egress-robustness, security review] Both docker/init-firewall.sh's _is_valid_github_cidr_entry() and src/github-ranges.sh's _github_ranges_is_valid_entry() reject /0-/7 but accept any prefix /8-/32. A /8 still grants an ACCEPT rule (ports 22/443/80) to 16.7M addresses from a single list entry -- nothing checks that a returned CIDR is plausibly GitHub-owned, only that it's syntactically valid. A compromised or spoofed (but TLS-trusted) api.github.com/meta response containing one spuriously broad but syntactically valid entry (e.g. "3.0.0.0/8") would pass both host-side and sidecar-side validation, undermining the stated "safety cap against an accidental whole-internet-ish CIDR grant" design goal. Exploitability requires an attacker capable of getting a malicious response accepted by curl's TLS verification for api.github.com -- a very high bar, hence minor severity. Recommendation: tighten the accepted prefix floor (e.g. /12 or /16), or cross-check each returned entry against a small hardcoded allow-list of GitHub's known parent blocks/ASNs before accepting anything wider than some threshold. At minimum, document this as an accepted residual risk if /8 is intentional.

- **`qcAD`** — **GitHub CIDR entry-cap semantics inconsistent** — [phase-03-github-egress-robustness, correctness review] docker/init-firewall.sh's GITHUB_CIDRS_MAX_ENTRIES=256 counts the floor CIDR as one of the 256 (applied_count starts at 1 for the floor), while src/github-ranges.sh's GITHUB_RANGES_MAX_ENTRIES=256 caps only the host-resolved list before the floor is added. A host source that validates to exactly 256 distinct entries would present the sidecar with floor+256=257 total entries; the sidecar's own cap then silently drops the 256th host entry even though src/github-ranges.sh reported success. Not reachable today since GitHub's actual published set (~78 entries) is far below either cap, and a dropped entry still degrades safely (narrower egress, not wider). Optional: set GITHUB_RANGES_MAX_ENTRIES to one less than GITHUB_CIDRS_MAX_ENTRIES (e.g. 255), or note in both files' comments that the two caps are deliberately independent and the sidecar's is binding. Not required by either task's stated Requirements.

- **`6xcX`** — **GitHub CIDR loop uses per-entry iptables** — [phase-03-github-egress-robustness, efficiency review] docker/init-firewall.sh's new loop over _resolve_github_cidrs()'s output issues three individual `iptables -A` invocations (SSH/HTTPS/HTTP) per non-floor entry, bounded at up to GITHUB_CIDRS_MAX_ENTRIES=256 (typical live-fetched size ~78-94) -- i.e. up to ~768 separate iptables subprocess calls, each acquiring the netfilter table lock, on every firewall-init sidecar boot (which reruns on every idempotent start/enter/create/up/fix-ssh). This script's existing per-entry-loop precedents (proxy.golang.org, registry.npmjs.org) iterate over getent-resolved IPs, typically single digits -- an order of magnitude smaller. Recommendation: build the additional GitHub rules as part of the existing atomic iptables-restore payload this script already uses for its baseline commit, rather than a loop of individual iptables -A calls, to avoid O(n) process forks and lock acquisitions scaling with the externally-controlled, up-to-256-entry range list size on every sidecar boot. Not benchmarked; actual latency impact on firewall-init boot time is an estimate based on typical iptables subprocess-spawn cost.

- **`dFNK`** — **Cache-write failure not distinguished** — [phase-03-github-egress-robustness, efficiency review] src/github-ranges.sh's resolve_github_cidrs() treats "no cache file" and "cache write failed" identically -- both fall through to a live fetch, and a successful fetch's cache-write result is discarded (`_github_ranges_write_cache ... || true`) with no distinction surfaced to the caller. If the cache directory (${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox) is not writable (read-only $HOME, restricted sandbox, permission error, full disk), the cache file never gets created, so every subsequent invocation of create/start/enter/up/fix-ssh repeats the full curl fetch instead of paying it once per AI_SANDBOX_GITHUB_META_TTL_SECS window -- converting "network cost bounded by TTL" into "network cost scales with caller frequency" in this failure mode, on commands (start/enter) that are typically a session's most frequent. Recommendation: distinguish a cache-write failure from a cache miss (e.g. log once via qecho on write failure, or track a short-lived sentinel) so a persistently-unwritable cache directory doesn't force a live fetch on every invocation.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Test-Suite Grammar Hygiene

- [x] [001-modernize-stale-integration-spec-grammar.md](./phase-01-test-grammar-hygiene/001-modernize-stale-integration-spec-grammar.md) — tier `sonnet-med` · branch `plan/lifecycle-egress-fixes-01-001` · commit `3cf87d5` · merge `b7d7bd03b0ffff93f50c1327e7b0f3350d174e17`

### Phase 02 — Lifecycle Correctness

- [x] [001-stabilize-profiles-label-across-lifecycle.md](./phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle.md) — tier `sonnet-high` · branch `plan/lifecycle-egress-fixes-02-001` · commit `67b5739` · merge `11bf6ab7227424b387016d568ca455bc1d53134c`

### Phase 03 — GitHub Egress Robustness

- [x] [001-firewall-consume-github-range-list.md](./phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md) — tier `sonnet-med` · branch `plan/lifecycle-egress-fixes-03-001` · commit `7db6bda` · merge `4e479ed73fd2c9c78d7e56a14cf729e48d958759`
- [x] [002-source-github-ranges-from-meta.md](./phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md) — tier `sonnet-high` · branch `plan/lifecycle-egress-fixes-03-002` · commit `b0c753e` · merge `2f34b3d0b1cc37478d22436439eca45fd50726c5`

### Phase 04 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-04-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/lifecycle-egress-fixes-04-001` · commit `b6d52f6` · merge `b11bdc0e8c994682916baab0c5cc40d89fc2898a`
