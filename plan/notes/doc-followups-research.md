# Documentation-Fix Followups Research — ai-sandbox

Source: `/Users/zane/playground/ai-sandbox/plan/followups.yaml` (read in full, 2 pages, lines 1-988, all 989 lines / ~89 items covered). No `followups_list` MCP tool was available in this agent's toolset, so the YAML file was read directly via the `Read` tool — this was read-only, no edits were made.

Scope note: "documentation" is interpreted per the tech-writer role — project-facing docs such as `README.md`, `docs/architecture.md`, `profiles/README.md`, `CLAUDE.md`, and doc-adjacent comments in source/config files (e.g. a stale comment in `docker-compose.yaml`, or CLI help text in `src/help.sh` that should stay in sync with README). Internal Flow plan/task docs (`plan/phase-*/00X-*.md`) are excluded as out of this role's remit unless a group explicitly needed the distinction noted.

This note is copied verbatim into the plan from the manager-supplied research file at `/private/tmp/claude-502/-Users-zane-playground/a0c3123b-262f-4ccf-a933-5b9dcda5f602/scratchpad/doc-followups-research.md`. See `plan/overview.md`'s "Pre-task verification finding" for this planning pass's own re-verification of each group against current source — several groups below were already resolved by since-landed work by the time this plan was authored.

---

## Groups (qualifying documentation-fix followups)

### Group 1 — `profiles/README.md`: Available-profiles table missing new profiles
- **IDs:** `MUou`
- **File:** `profiles/README.md`
- **What's wrong:** The "Available profiles" table lists `docker`/`chromium`/`mirror`/`static` but was never updated for the `web-search` profile, and will also need `host-access`/`lan-access` rows added since those landed later. This file is separate from `docs/ai-sandbox-profiles-spec.md` and was explicitly out of scope for the phase-4 doc-updates task.

### Group 2 — README.md link-chain gaps (orphaned docs)
- **IDs:** `TfdZ`, `ZVSP`
- **Files:** `README.md` (link chain), `next-steps.md` (root-level), `docs/next-steps.md`, `profiles/README.md`, `CLAUDE.md`
- **What's wrong:** Two separate link-chain audits (2026-09-05 and 2026-09-14) each found docs unreachable from `README.md`'s link chain. `TfdZ` flags a root-level `next-steps.md` that looks like an older, possibly-superseded duplicate of `docs/next-steps.md`, plus `profiles/README.md` (whose content-gap is separately tracked in Group 1/`MUou`) as structurally unlinked — needs an editorial call on which `next-steps.md` is authoritative before linking/removing. `ZVSP` separately found `CLAUDE.md` itself — this project's de facto agent-instructions doc (no `AGENTS.md` exists) — is not linked from `README.md`, and recommends adding a direct link per the by-convention rule that would normally apply to `AGENTS.md`.

### Group 3 — README.md: Network access section missing `--add-host` coverage
- **IDs:** `t1on`
- **File:** `README.md`
- **What's wrong:** The Network access section documents `--allow-egress` in prose but has no equivalent coverage for `--add-host` — a pre-existing convention gap (not a regression), explicitly flagged as a candidate follow-up doc task.

### Group 4 — README.md / src/help.sh: `AI_SANDBOX_CLAUDE_TOKEN_FILE` undocumented
- **IDs:** `n7tg`
- **Files:** `README.md`, `src/help.sh`
- **What's wrong:** The CLI's own `--help` text (`src/help.sh`) never mentions the `AI_SANDBOX_CLAUDE_TOKEN_FILE` env var, and neither does README — a small drift between in-CLI help and README that should be closed together so they don't diverge further.

### Group 5 — README.md / docs/architecture.md: `ANTHROPIC_API_KEY` precedence undocumented
- **IDs:** `Inni`
- **Files:** `README.md`, `docs/architecture.md`
- **What's wrong:** `ANTHROPIC_API_KEY` precedence over the placed credential file is now stated in a fragment header and warned about at runtime, but this is not yet reflected in either `README.md` or `docs/architecture.md` — currently the fragment header is the only place this precedence (and an EBUSY dependency on a specific Claude Code version) is recorded.

### Group 6 — docs/architecture.md: stale config-record/`running_config_matches()` enumeration
- **IDs:** `PMFk`
- **File:** `docs/architecture.md`
- **What's wrong:** Two places are stale: (1) the config-record field enumeration still states "ten fields" and needs `claude_credentials`/`ai.sandbox.claude-credentials` added; (2) the `running_config_matches()` label list needs the same addition, and that list is also separately missing `ai.sandbox.mounts` (from an earlier, unrelated phase-07 task). Deliberately left unedited to avoid conflicting with a concurrently-dispatched doc-owning task — still open. (See also the closely related but more ambiguous `PmJ2`, flagged below — same section of `docs/architecture.md`, different missing field, but that one hinges on an unresolved code-vs-doc decision.)

### Group 7 — docs/architecture.md / src/help.sh: dispatch-word enumeration missing `up`
- **IDs:** `cfdc`
- **Files:** `docs/architecture.md`, `src/help.sh`
- **What's wrong:** Both `src/help.sh`'s per-instance commands list and `architecture.md`'s step-11 dispatch-word enumeration omit the `up` word, which is present in `PER_INSTANCE_COMMANDS`. Pre-dates the CLI restructure entirely (never documented before either); was out of the scope of the task that discovered it.

### Group 8 — docker/docker-compose.yaml: stale firewall-handshake volume comment
- **IDs:** `ZiET`
- **File:** `docker/docker-compose.yaml`
- **What's wrong:** The firewall-handshake volume's inline comment ("the wait stage clears any stale marker before polling") describes the pre-task-006 mechanism. Marker-clearing was later moved from the consumer (`03-init-firewall`) to the producer (`init-firewall-sidecar.sh`, at the start of its run) to fix a cross-container race, but the comment was never updated to reflect the producer-clears-first invariant.

### Group 9 — Stale `.shellspec`-workaround comments across integration spec files
- **IDs:** `1ej4`, `Tpp0`, `ykz5`
- **Files:** Ten+ files under `test/integration/`: `add_host_spec.sh`, `allow_egress_spec.sh`, `host_access_spec.sh`, `lan_access_spec.sh`, `network_allow_spec.sh`, `container_spec.sh`, `docker_proxy_spec.sh`, `multi_capability_spec.sh`, `web_search_spec.sh`, `container_boot_spec.sh`, `lifecycle_spec.sh`
- **What's wrong:** All three items describe the same drift from different discovery angles: these spec files carry an explicit `Include "$PWD/test/spec_helper.sh"` plus a comment asserting that `.shellspec` never auto-loads `spec_helper.sh` via `--require`/`--helperdir`. A later fix actually added `--helperdir test` and `--require spec_helper` to `.shellspec`, so the comments (and in `container_spec.sh`'s case, a longer header block at lines ~4-20) now misdescribe the current state. The explicit `Include` calls are harmless (idempotent) but should either be removed as redundant, or the comments updated to note `.shellspec` has since been fixed and the `Include` is now belt-and-suspenders. `Tpp0` specifically calls out `container_spec.sh`'s header as needing verification + a fix; `ykz5` independently re-confirms the same drift in three more files (`add_host_spec.sh`, `docker_proxy_spec.sh`, `host_access_spec.sh`).

### Group 10 — Published docs: undocumented CLI grammar narrowing (prescan flags)
- **IDs:** `V8Za`
- **Files:** Unspecified published docs (likely `README.md`/CLI reference) — currently only documented in `src/options.sh`'s own header comment
- **What's wrong:** The four prescan flags (`--force`/`--yes|-y`/`--quiet|-q`/`--help|-h`) are no longer accepted inside the two-word noun grammar (e.g. `ai-sandbox instances --force ls` now errors), a deliberate grammar narrowing pinned by a test and documented only in `src/options.sh`'s header. The followup explicitly says this "should be carried into the published docs" unless the manager wants the old behavior restored instead.

### Group 11 — mirror-mode-credentials: leftover zero-length credentials file undocumented
- **IDs:** `nOYH`
- **Files:** Likely `README.md`/`docs/architecture.md` (credentials/config-persistence sections)
- **What's wrong:** A skipped cross-instance credential-file removal leaves a permanent zero-length 0600 file at `${HOME}/.claude/.credentials.json` (not a secret, tolerated by Claude Code, reused by the next instance, overwritten by a host `claude` login) — the followup explicitly says this behavior is "worth documenting."

### Group 12 — Release-notes/doc mention needed: signal-forwarding degradation for pre-hardening containers
- **IDs:** `3Q5E`
- **Files:** Likely `docs/architecture.md` or a release-notes/upgrade-path doc (phase 10's doc-updates)
- **What's wrong:** Existing running instances lose signal forwarding until rebuilt (the image label bump means a pre-hardening container silently degrades to unshimmed direct-exec with an existing "rebuild" warning). This is the phase's own documented upgrade path already, but the followup flags it as "a user-visible consequence worth mentioning in phase 10's doc-updates/release notes" — i.e., not yet actually written into the docs as of this followup.

---

## Flagged for manager: ambiguous doc-adjacent items (step 5)

These could reasonably be read as either "fix the docs" or "fix the code/behavior," and the underlying followup text does not commit to one path — recommend the manager decide before dispatching:

1. **`AK1Z` — claude-install fallback broken under deny.** `registry.npmjs.org` isn't on the new default-deny allow-list, so a pre-existing bootstrap fallback now silently fails instead of always succeeding. Explicit decision needed: allow-list the npm/bun registry host (code/config fix), or explicitly document that this bootstrap path is now build-time-only (doc fix).

2. **`RbKz` — No CIDR breadth floor on egress-widening.** Neither the profile-installer's `network.allow` schema check nor `--allow-egress`'s CIDR validator enforces a minimum prefix length. Explicit decision needed: add a validation floor (code fix) across both call sites, or document that CIDR breadth is the operator's own responsibility (doc fix).

3. **`PmJ2` — network_allow missing from persist triad.** `docs/architecture.md`'s documented triad pattern (compose `environment:` + `ai.sandbox.<field>` label + `running_config_matches()` comparison) isn't fully implemented for the newer `AI_SANDBOX_NETWORK_ALLOW`. The followup itself frames the resolution as "should be closed then (or explicitly documented as deferred)" — i.e., either implement the missing label/comparison (code) or document the gap as an accepted limitation (doc). Related in topic (same architecture.md section) to Group 6/`PMFk` above, which is an unambiguous pure-doc item for a different missing field.

4. **`FCGy` — CRITICAL S6_BEHAVIOUR_IF_STAGE2_FAILS finding.** Primarily a security/behavior bug (the fail-closed guarantee doesn't actually function because `S6_BEHAVIOUR_IF_STAGE2_FAILS` is unset project-wide) needing a dedicated high-priority code fix, but the followup text also notes the "wait-then-fail-loud" mechanism "does not actually function as documented" per the Phase 1 code comments — so there's a secondary doc/comment-accuracy angle riding along with the primary code fix.

5. **`fism` — detail Mounts shows declared not effective.** `ai-sandbox detail`'s "Mounts:" section shows the declared (pre-precedence, pre-skip) mount set rather than what's actually mounted. The followup's own suggested fix is two-pronged: either reword the section/label (a doc/UI-text fix, e.g. "Declared mounts:" with a clarifying note) or expose the actual post-precedence winners (a code fix) — genuinely either-or.

6. **`DFR8` — Design judgment call on destination-keyed merge dedup.** A merge-rule edge case (losing duplicate later dropped as optional/missing-src) isn't addressed by the current spec's merge-rule table. Suggested resolution is "a one-line ruling in a future spec revision" (which would touch `docs/ai-sandbox-profiles-spec.md`, a doc fix) "or task 003 if the manager wants the alternative" (implying a code/behavior change instead).

7. **`fFSX` — start returns before container usable.** Tagged with `README.md` as one of its affected files alongside `src/`, `docker/`, `bin/ai-sandbox.sh`. The core ask is a behavior fix (a readiness verb, or blocking `start` until cont-init completes) rather than a doc correction, but the explicit `README.md` file tag suggests the filer expected a doc update to accompany whatever fix lands — flagging since it's not purely a doc item but touches doc scope.

8. **`a46K` — Task doc references a non-existent "Requirement 8".** Self-described in the followup text as "a minor doc correction worth making," but the document in question is an internal Flow task doc (`plan/phase-*/00X-*.md` under the mirror-mode-credentials phase), not a project-facing doc (README/architecture/etc.) that this role's remit normally covers. Flagging in case the manager considers task-doc corrections in scope for a documentation-fix dispatch.

---

## Items considered and excluded (not documentation-fix, for completeness / transparency)

The remaining ~70 items in `followups.yaml` are bugs, security findings, optimizations, test-harness constraints, or "carrying forward into task NNN's dispatch" ambiguity notes tied to internal Flow task-doc handoffs (mostly under `plan/phase:exec-transport-fidelity`, `plan/phase:mirror-mode-credentials`, `plan/phase:profile-declared-mounts`) with no documentation angle on project-facing docs. These were reviewed individually and excluded as out of scope for this research pass; not re-listed here to keep the report focused, but available on request.
