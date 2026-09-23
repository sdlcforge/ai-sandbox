# Plan Summary: decided-followups

## What was planned and why

This plan implements six followup items from `plan/followups.yaml` that the user and manager decided on 2026-09-23. The decisions are final, so this plan only breaks them into tasks and does not revisit them. The items are:

| Id | Kind | Decision, in brief |
|---|---|---|
| FCGy | code, **critical security** | Fail-closed boot must actually be fail-closed. (a) Set `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, **and** (b) halt as soon as `03-init-firewall` fails, instead of after every later `cont-init.d` script has run with an unrestricted OUTPUT policy. |
| AK1Z | code | Add `registry.npmjs.org` (and bun's own registry host, if different) to the default egress allow-list, so the `05-install-claude` runtime fallback works. Check which hosts bun and npm actually contact before adding them. |
| fism | code | `ai-sandbox detail`'s Mounts section must list the effective (post-precedence, post-skip) mounts as the primary listing. It must also list every dropped mount, with its reason when one is known. |
| fFSX | code | `<name> start` must not return until the container's cont-init chain has completed. This wait lives in the `start` path itself and is not a separate readiness verb. Update README.md. |
| RbKz | doc-only | Document that CIDR breadth on `network.allow` / `--allow-egress` is the operator's responsibility. No validation floor is added. |
| DFR8 | doc-only | Ratify a merge-rule ruling in the spec. When a winning `mounts:` entry is dropped as an `optional: true` missing-src, its destination is absent from the output. It is never re-opened to a lower-precedence profile. |

**Added after plan review (2026-09-23):** the user also asked to fix the raw-`docker exec` sub-case of the `docs/next-steps.md` boot-window race. That item is not in `plan/followups.yaml`. It becomes Phase 1 task 003, which shrinks the window during which the ai-sandbox network namespace has no egress restriction at all. fFSX still closes the race for launcher code paths.

**Out of scope:** PmJ2 (deferred pending separate `--allow-egress` CLI work) and a46K (already removed).

**Must not change:**

- The `ai.sandbox.mounts` label's meaning and its role in `running_config_matches()`.
- The profile composition hash and image identity.
- The nonce/token firewall handshake protocol.
- The existing fail-closed regression coverage (`test/integration/firewall_fail_closed_spec.sh`, and `container_spec.sh`'s `S6_BEHAVIOUR_IF_STAGE2_FAILS` assertion).
- No CIDR validation floor may be added anywhere (RbKz decision).

**Success criteria:** every task's `## Validation` passes, `make lint` and `make test.unit` pass, and the integration specs each task names pass under `make test.integration`.

Planning research, including where the current code already differs from the followup text, is in [investigation findings](./notes/investigation-findings.md). The main one: FCGy part (a) is **already implemented**. `docker/Dockerfile.base` sets `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, and a regression spec covers it. The remaining FCGy work is part (b), the ordering window, plus confirming that part (a) stays in place.

### Phase 1: fail-closed boot ordering (critical security fix)

This phase was first scoped to FCGy alone, as the request asked. Task 003 was added to it after plan review because it also closes a fail-open exposure window around firewall enforcement at boot. Task 003 does not touch FCGy's halt mechanism. Phase 2's fFSX task depends on the halt semantics this phase settles.

- **001 Halt Boot On Firewall Failure** (`opus-high`). Confirm and preserve the image's `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` (part a). Research and implement earlier-ordered guarding so that nothing after `03-init-firewall` runs once it fails, and the container halts right away (part b). Extend `firewall_fail_closed_spec.sh` to prove this, and update the related code comments and docs.
- **002 Verify Fail-Closed Boot** (`opus-med`, depends on 001). This is the extra review step the request asked for. An independent agent that did not write 001 tries to break it: sidecar absent, sidecar crash, wrong token, the restart and recreate paths (`start` after `stop`, `fix-ssh`), and exec reachability during and after the halt. It adds any missing regression coverage and reports every residual gap. It does not patch non-trivial issues silently.

- **003 Close Raw-Exec Boot Window** (`opus-high`). During a normal, successful boot, the ai-sandbox network namespace has no egress restriction until `docker/init-firewall.sh` appends its final catch-all. The same happens on every sidecar re-run, which includes each idempotent `start`/`enter`. This task makes default-deny take effect from the sidecar's start without breaking the script's own DNS lookups. It adds a deterministic red-then-green spec and narrows the `docs/next-steps.md` boot-window entry to the launcher-path residual, which Phase 2 task 003 then removes. It is independent of 001 and 002 and edits different code files, so it can run in parallel with them.

Tasks 001 and 002 run in sequence: 002 depends on 001. Task 003 is parallel-eligible with both.

### Phase 2: decided followup fixes

These four tasks are independent of each other and can run in parallel. All of them come after Phase 1. Only 003 has a hard dependency on it, but running security first keeps the order simple.

- **001 Allow-List Npm Registry** (`sonnet-med`), for AK1Z. Check empirically which hosts `bun install -g @anthropic-ai/claude-code` contacts. Add them to `docker/init-firewall.sh` using the per-boot `getent ahostsv4` pattern established by `proxy.golang.org`. Add a reachability example to `container_spec.sh`, and correct the "by default only GitHub and Anthropic" wording in README.md and the spec.
- **002 Show Effective And Dropped Mounts** (`sonnet-high`), for fism. Record, at the point the container is created, the effective mount set and every dropped mount with its reason. This covers both the profile-installer layer and the `generate_volume_override()` layer, and must not disturb the `ai.sandbox.mounts` identity label. `detail` (human and `--json`) renders both lists, and the spec section is updated.
- **003 Block Start Until Cont-Init Completes** (`sonnet-high`), for fFSX. It depends on Phase 1. After `up -d`, the `start`/`enter`/`create` paths (and the other `up -d` re-start sites) wait on a per-boot cont-init completion signal. The wait fails loudly if the container halts or the wait times out. README.md is updated, and the `docs/next-steps.md` boot-window race entry is resolved.
- **004 Document CIDR And Mount-Drop Rulings** (`haiku-med`), for RbKz and DFR8. It adds the README Security caveat text and a `network.allow` caveat paragraph to the spec, plus the one-line DFR8 ruling in the spec's merge-rule table.

All four tasks are parallel-eligible. Several edit the same files, but different sections of them:

- README.md: 001, 003 and 004.
- `docs/ai-sandbox-profiles-spec.md`: 001, 002 and 004.

Each task document says which section it owns, so merges stay clean.

### Phase 3: documentation updates

- **001 Update Architecture Docs** (`sonnet-high`). A conformance pass over `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` against what Phases 1 and 2 actually landed. It covers the boot and halt flow, the `start` command flow, the `detail` output contract, and the default egress allow-list.

## What shipped

### Phase 01 — Fail-Closed Boot Ordering - Critical Security Fix

1. **Halt Boot On Firewall Failure** (`001-halt-boot-on-firewall-failure.md`, tier `opus-high`) — When 03-init-firewall cannot confirm the firewall, it now stops the boot itself: writes exit code 1 to /run/s6-linux-init-container-results/exitcode, calls /run/s6/basedir/bin/halt, and exits 1. Since that halt cannot take effect until s6's cont-init runner finishes stepping through every later script, each stage after 03 now starts with a gate command, /usr/local/libexec/ai-sandbox/require-egress-firewall, which refuses to run unless a per-boot confirmation file exists; 03 deletes that file before waiting and writes it only after the nonce/token handshake succeeds. S6_BEHAVIOUR_IF_STAGE2_FAILS=2 stays as the backstop. A new unit spec fails if any stage ordered after 03 does not call the gate first. Handshake protocol unchanged, no capability added. Verified: 03 gave up at ~t+5.1s, all five later stages refused within ~11ms, container exited code 1 ~8.2s total, no 04-write-credentials probe line observed.
   Commit `2a47934`, merged at `5d57bc87a1539043ca39211f3ef2cd91bc38973c`.

2. **Verify Fail-Closed Boot** (`002-verify-fail-closed-boot.md`, tier `opus-med`) — Adversarially tried to break task 001's halt mechanism across all Requirement-1 scenarios (no sidecar, sidecar dying before/after baseline, stale marker + wrong token, raw stop/start with stale confirmation file, launcher start-after-stop with sabotaged sidecar, fix-ssh force-recreate): held every time — all later stages refused by the gate, no service started, container exited 1 ~3.02-3.03s after 03 failed, docker exec refused once exited. Success controls (create, idempotent start, stop/start, recovery after sabotage removed) all passed, stages ran 01-11 in order. S6_BEHAVIOUR_IF_STAGE2_FAILS=2 confirmed still baked in and effective; no capability added; 001's s6-overlay v3.2.3.2 citations verified accurate. Added deterministic specs (red against scratch images) for scenarios 001 had not covered. One requirement fails as worded: an ungated future cont-init.d stage added outside docker/rootfs (e.g. via a derived/capability image) is NOT protected at runtime by this mechanism — only by the unit spec's static scan of docker/rootfs/etc/cont-init.d, which cannot see stages added elsewhere.
   Commit `70024a2`, merged at `dcde05a691c2eb5088cfcd3d049d6af55e73d072`.

3. **Close Raw-Exec Boot Window** (`003-close-raw-exec-boot-window.md`, tier `opus-high`) — Sidecar now applies an atomic iptables-restore baseline (loopback+DNS+DROP) before its token wait via init-firewall.sh --baseline; init-firewall.sh no longer flushes OUTPUT, builds rules in staging chains (AIS_STAGE_*) then atomically promotes via iptables-restore refusing unless OUTPUT ends -j DROP. W2/W3/W4 windows are now zero; W1 (container start to sidecar start) measured median 181.9ms/max 211.8ms, recorded as accepted residual per user decision. Ruleset identical as a set pre/post change. Idempotent enter/start no longer drops live firewall (64/64 curls ok across re-run, 6875/6875 samples closed).
   Commit `4f9f603`, merged at `e01f1623ebf8b636cbb2ab82d15f613a0c2e330e`.

### Phase 02 — Decided Followup Fixes

1. **Allow-List Npm Registry** (`001-allow-list-npm-registry.md`, tier `sonnet-med`) — Verified empirically (strace against the real bun install fallback, confirmed again end-to-end inside the actual built image under the live firewall) that docker/rootfs/etc/cont-init.d/05-install-claude's runtime bun-install fallback contacts exactly one host, registry.npmjs.org, with no config-file redirection and no separate host for platform-specific deps or postinstall. Added an unconditional, per-boot getent-resolved allow-list entry for it in docker/init-firewall.sh (modeled on the existing proxy.golang.org pattern, appending to STAGE_OUTPUT per the current staging-chain mechanism), a matching reachability example in test/integration/container_spec.sh, and corrected the now-stale GitHub + Anthropic default-allow-list wording across README.md, docs/ai-sandbox-profiles-spec.md, and docs/architecture.md's Rule shape paragraph. All validation checks pass, including a manual end-to-end confirmation that removing and reinstalling the claude binary via the real 05-install-claude script now succeeds under the live default-deny firewall.
   Commit `a2ce66e`, merged at `8162ec1e48ee218e41bd4183f0168166920cab3d`.

2. **Show Effective And Dropped Mounts** (`002-show-effective-and-dropped-mounts.md`, tier `sonnet-high`) — Fixed followup fism: ai-sandbox detail now shows the real, effective (post-precedence, post-skip) mount set plus every dropped mount with its reason (destination-collision/optional-src-missing/playground-reserved) and winner, at both the profile layer (bin/profile-installer.js, new PROFILE_JSON.dropped_mounts) and the emission layer (src/volume-override.sh, new _VO_DROP_* tracking). Persistence is a plain per-instance host-side JSON file written only right after a successful up -d, deliberately not a new Docker label, so it cannot itself trigger a Compose recreate; a pre-existing container without the file falls back to the old label-only listing with a one-line unavailable note. ai.sandbox.mounts, running_config_matches(), and the AI_SANDBOX_MOUNTS derivation are all untouched (verified via git diff). Verified end-to-end against a real Docker daemon: unit (699 examples), integration (14 examples, real container), and a manual real-collision detail --json + no-recreate check all pass.
   Commit `d052350`, merged at `360dbcd7fe94463aea0a24e1a92479602e3ce3df`.

3. **Block Start Until Cont-Init Completes** (`003-block-start-until-cont-init-completes.md`, tier `sonnet-high`) — Implemented fFSX by adding a final gated cont-init.d stage (12-mark-boot-complete) that marks a boot complete on the firewall-handshake volume, and a shared wait_for_container_ready() helper that every launcher up-d site (start/enter, create, fix-ssh) now blocks on before attaching or reporting success. Reused Phase 1's existing host-side volume-clearing mechanism (reset_firewall_handshake()) for the new marker rather than inventing a second nonce scheme, closing the stale-marker race by construction. All required and pre-existing unit/integration specs pass, including new coverage for repeated-boot overlay/marker check, idempotent-return-promptly case, and sabotaged-firewall nonzero-exit case (start/fix-ssh now exit nonzero within ~90s under a sabotaged sidecar, not the 300s ready-timeout).
   Commit `9bfef7a`, merged at `df2c3b536674524fa0de98a72e046c5a3928393a`.

4. **Document CIDR And Mount-Drop Rulings** (`004-document-cidr-and-mount-drop-rulings.md`, tier `haiku-med`) — Documented two decided followups (RbKz and DFR8) across README and specification. Extended README's Network access security caveat to explain that profile network.allow CIDR entries are applied verbatim with no breadth validation, making operator responsibility explicit. Added complementary caveat paragraph to the spec's network object section with cross-reference. Ratified the mount-drop behavior (DFR8) in the merge-rules table: when a winning mounts entry is dropped due to missing optional source, the destination remains absent and never reopens to lower-precedence profiles. All validation checks passed; documentation only, no code changes.
   Commit `0ea73f0`, merged at `f3e2770714b9148e51dbc9a777dddb490ef6519f`.

5. **Bind Readiness Marker To Boot Start** (`005-bind-readiness-marker-to-boot.md`, tier `sonnet-high`) — Hardened wait_for_container_ready() (src/utils.sh) against security-001: a bare boot-complete marker test -f success no longer suffices, since it only proves SOME marker exists on the persistent firewall-handshake volume, not that the CURRENT boot wrote it. Added _boot_complete_marker_is_current(), which compares the marker's mtime against the container's .State.StartedAt, computed entirely inside the container via one docker exec to avoid host-side BSD/GNU date-parsing divergence; a stale or unconfirmable marker is treated as not-yet-present (fails closed, keeps polling). Verified GNU coreutils date/stat availability directly against a real locally built image. Fixing this surfaced and required fixing a real regression across 7 pre-existing unit examples whose minimal docker() mocks didn't model the new call shape - all same-diff self-fixes. Documented the hardening and its residual limit (in-container-root forgery, explicitly out of scope) in docs/architecture.md. Inline security review: no critical/major findings; new docker calls pass untrusted-adjacent values as sh -c positional arguments, never interpolated.
   Commit `34dcccf`, merged at `96eeaeecbee56678757ee1bd1a1cb83271fe32c7`.

6. **Gate Npm Registry Allow-List On Binary Absence** (`006-gate-npm-registry-allow-list.md`, tier `sonnet-high`) — Gated the registry.npmjs.org firewall allow-list entry (docker/init-firewall.sh section 2.6) on the pre-baked claude binary's absence, closing security-002 (unconditional per-IP ACCEPT to a shared Cloudflare anycast edge reachable via SNI-fronting). Used a direct filesystem check (_claude_binary_prebaked()) rather than a new env var, since the firewall-init sidecar already shares the same image-baked filesystem fact 05-install-claude checks, confirmed via a minimal two-container test plus Docker's layered-filesystem semantics. Added unit coverage for the gate predicate and converted the integration reachability example to prove the now-blocked outcome against the project's real, binary-pre-baked image. Updated README/profiles-spec/architecture docs to describe the conditional behavior and its SNI-fronting rationale. Inline security review of the diff found no findings.
   Commit `9d9c79e`, merged at `bf68b21960d47035c0caa43f4767950f20c03223`.

### Phase 03 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Conformance-checked docs/architecture.md, docs/ai-sandbox-profiles-spec.md, docs/next-steps.md, and README.md's relevant sections against the final, fully-iterated state of all Phase 1 and Phase 2 code (including the two post-gate security-hardening fixes and the subsequent doc-accuracy correction commit). Found every file already accurate - no edits were needed. Verified this by reading actual source (src/status.sh's _render_status_json, bin/profile-installer.js's dropped_mounts shape, src/volume-override.sh, docker/init-firewall.sh's conditional registry.npmjs.org gate) rather than trusting prior task reports, and by running the task doc's own literal grep-based validation checks plus a script-assisted internal/cross-file anchor-link check (none dangling). This is a negative-finding conformance pass, not a skipped task.
   Commit `9299373`, merged at `d0665e142de0d61665368c9f6e0ca2d475b08783`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`Oe6b`** — **Minor process note: the task doc's own Metada** — [phase-02-doc-updates/001-update-architecture-docs.md] Minor process note: the task doc's own Metadata lines named role_doc: architect-cloud.md and task-procedure: update-architecture-docs/SKILL.md, differing from the architect-backend.md role and implement-task-only skill chain actually dispatched. The agent additionally consulted the task-doc-named update-architecture-docs/SKILL.md procedure on its own initiative since the task doc's own Purpose and scope named it. No impact on output quality, but worth checking whether task-doc authoring and dispatch role-derivation are drifting apart for this task type.

- **`BC7Q`** — **Pre-existing, out of scope: github.com resolv** — Pre-existing, out of scope: github.com resolves to Azure IPs outside allow-listed 140.82.112.0/20 ~25% of the time causing intermittent GitHub HTTPS/SSH failures - likely needs a followup for the GitHub CIDR set

- **`EBRa`** — **Pre-existing: network_allow_spec 'reaches' ex** — Pre-existing: network_allow_spec 'reaches' examples fail due to a launcher argument-order bug (flags after user-exec exec'd as command), unrelated to this change

- **`egYv`** — **docs/next-steps.md's '1-2s' firewall-apply fi** — docs/next-steps.md's '1-2s' firewall-apply figure is task 001's text; measured now as median 296ms/max 394ms from container start

- **`owWq`** — **Residual, pre-existing and owned by Phase 1 t** — Residual, pre-existing and owned by Phase 1 task 003: a raw docker exec is still possible while 03 waits (up to the timeout) and during the ~3s shutdown grace after a failure; this change does not widen it

- **`dHjP`** — **Residual: under a runtime S6_BEHAVIOUR_IF_STA** — Residual: under a runtime S6_BEHAVIOUR_IF_STAGE2_FAILS=0 override, s6 counts legacy-cont-init as successful so legacy-services/user services can start for a few milliseconds before the queued halt stops them; the image defines no such services today and the baked =2 prevents it

- **`bETH`** — **Residual by design: stages that sort before 0** — Residual by design: stages that sort before 03-init-firewall are not gated

- **`RxHO`** — **[design-level, security-relevant] A cont-init** — [design-level, security-relevant] A cont-init.d stage added outside docker/rootfs (e.g. by a derived/capability image) is not protected by task 001's gate mechanism at runtime - only the unit spec's static scan of docker/rootfs/etc/cont-init.d catches an ungated stage, and it cannot see stages added elsewhere. Repro: COPY a new 07-probe with no gate line into a derived image; it runs with open egress during a sidecar failure. Options raised: auto-inject the gate at image build time for every script sorting after 03, or add a Dockerfile RUN assertion that fails the build. No such stage exists in the codebase today, so this is a structural/defense-in-depth gap, not an active vulnerability.

- **`bWRc`** — **[design-level, overlaps Phase 2 task 003 fFSX** — [design-level, overlaps Phase 2 task 003 fFSX] If the sidecar dies or never starts, the namespace stays fully open for the whole wait plus ~3s grace on the launcher-attach path (fFSX's to close) and the raw-exec path (task 003/W1's documented residual). docs/next-steps.md's W1 entry currently says the window is 'a fraction of a second' which understates this failure case - not edited here since it's task 003's text and this diff is scoped to tests.

- **`7UEE`** — **[low, owned by siblings] A session attached d** — [low, owned by siblings] A session attached during the wait can forge the confirmation file via docker exec + sudo touch, letting stages 04-11 run (no service starts, no new privilege gained since that session already has root/egress). Optional hardening: halt_boot could rm -f the confirmation file.

- **`BtSU`** — **[owned by siblings, relevant to fFSX] docker** — [owned by siblings, relevant to fFSX] docker exec can still attach during the ~3s halt grace after 03 fails, with egress equal to whatever the sidecar had achieved (baseline, or fully open if sidecar died before baseline). Confirms launcher start/fix-ssh currently exit 0 on a boot that then halts - fFSX (Phase 2 task 003) needs to fix this.

- **`C35w`** — **[pre-existing, outside this plan] src/tool-ve** — [pre-existing, outside this plan] src/tool-versions.sh's curl | jq pipeline never falls back (pipeline exit status is jq's) - when GitHub API is rate-limited, versions resolve empty and make build 404s. Worked around locally (not committed); likely needs its own followup.

- **`yQdC`** — **[pre-existing, minor] firewall_fail_closed_sp** — [pre-existing, minor] firewall_fail_closed_spec.sh's resolve_ai_sandbox_image takes head -n1 of any ai-sandbox:* image - on a host with stale variants it can pick a pre-gate image, causing a false spec failure (never a false pass).

- **`KWLx`** — **IPv6 not baseline-closed at full-run step 1** — [suggestion, phase-01 review] docker/init-firewall.sh's full-run mode step 1 calls _apply_baseline_v4 only; the header comment says this step ensures the namespace is closed before anything else happens, but IPv6 is left as-found until the final ip6tables-restore near the end of the script, relying on the caller (only docker/init-firewall-sidecar.sh today) having already run --baseline first. Not reachable today since the one production caller always runs --baseline first, but a future caller, manual re-run, or sidecar entrypoint edit that drops --baseline would leave IPv6 open for the length of the IPv4 build. Recommendation: at step 1, alongside _apply_baseline_v4, add `if command -v ip6tables >/dev/null 2>&1; then _apply_baseline_v6; fi` (no-op when already closed) so the closed-before-anything-else property holds for both families independent of the caller.

- **`6QWU`** — **config_overlay_ownership_spec.sh's bounded-po** — config_overlay_ownership_spec.sh's bounded-poll workaround is now redundant (the launcher already waits for the full chain) but still correct; left alone to keep this task's diff scoped — candidate for a follow-up cleanup task.

- **`hUPy`** — **Inherited residual, out of this task's scope:** — Inherited residual, out of this task's scope: a hypothetical non-firewall stage hard failure would not stop the legacy cont-init runner from reaching 12-mark-boot-complete before the aggregate S6_BEHAVIOUR_IF_STAGE2_FAILS=2 halt catches up seconds later — wait_for_container_ready() could then report ready moments before the container stops. Not reachable by any stage in this image today. Fixing it would mean changing what a non-firewall stage does, which is Phase 1's territory.

- **`9bYu`** — **Pre-existing, unrelated defect discovered whi** — Pre-existing, unrelated defect discovered while validating the no-silent-recreate requirement: ai.sandbox.profiles (docker-compose.yaml, sourced from SANDBOX_PROFILES in src/options.sh) is populated only on create and is empty on every other command including a bare start. running_config_matches() does not compare this label, so ai-sandbox's own confirm-before-recreate gate never fires, but Docker Compose's own independent config-hash comparison recreates the container anyway (confirmed via label diff: ai.sandbox.profiles 'base,mirror' -> '' between create and start, alongside a changed com.docker.compose.config-hash). Reproduced against a vanilla base+mirror profile with zero declared mounts, unrelated to fism. Any named instance created with an explicit --profile list silently recreates on its very next bare start in the current codebase state. Not touched by this task; worth a dedicated followup.

- **`cgEL`** — **test/integration/container_spec.sh's pre-exis** — test/integration/container_spec.sh's pre-existing SSH agent forwarding to github.com example failed (port 22 timeout) during validation, unrelated to this diff (section 2 GitHub CIDR untouched) and task 001's own run had 0 failures on this file - looks like an environmental flake (outbound TCP 22 reachability from this host), not a regression.

- **`EDgU`** — **Out of scope per task boundary but worth a fo** — Out of scope per task boundary but worth a follow-up: proxy.golang.org (docker/init-firewall.sh section 2.5) shares a similar shared-front-end/anycast property per the security review's notes - its consumer (11-flow-tools-provision) was not investigated for an equivalent gating condition.

- **`HgH0`** — **Doubled docker exec on stale-marker poll** — [minor, phase-02 gate re-run] wait_for_container_ready() (src/utils.sh) runs a separate docker exec test -f followed by _boot_complete_marker_is_current()'s own docker exec for every poll iteration while a stale-but-present marker persists across polls (bounded by AI_SANDBOX_START_READY_TIMEOUT, default 300s) - doubling Docker API round trips during that window versus the pre-freshness-check cost. The idempotent fast path (fresh marker on iteration 1) is unaffected. Recommendation: fetch started_at once unconditionally at the top of the function (not gated on marker presence) and combine the existence+freshness check into one docker exec per iteration, e.g. `test -f "$1" && marker_epoch=$(stat -c %Y "$1") && started_epoch=$(date -d "$2" +%s) && [ "$marker_epoch" -ge "$started_epoch" ]`, passing values positionally as the current code already does.

- **`F81L`** — **Redundant jq spawns in mounts rendering** — [suggestion, phase-02 gate re-run] Two cold-path (admin-command-only) spots spawn more jq processes than needed over small, already-in-memory JSON: (1) src/status.sh's _render_status_human() mounts block runs jq four separate times over the same mounts_state_json (two `... | length` gating calls plus two `-r` row-extraction calls) - derive the gating booleans from whether the already-extracted TSV rows are non-empty instead of two extra length calls. (2) src/volume-override.sh's _vo_write_mounts_state() spawns one `jq -n` per effective/dropped mount entry inside a bash for loop, then a final `jq -s '.'` to assemble the array, instead of building each array with a single jq invocation over the parallel bash arrays. Both are negligible in absolute cost given typical mount-list sizes; recorded for a future cleanup pass, not urgent.

- **`ZaSa`** — **Further hardening of boot-complete marker** — [minor+suggestion, phase-02 gate re-run, within an already-accepted residual] Two optional hardenings for wait_for_container_ready()'s marker-freshness check (src/utils.sh), both within the explicitly-accepted in-container-root-forgery residual (docs/architecture.md, "Binding the marker to this boot" - see the 2026-09-23 correction describing the actual scope): (1) the mtime comparison follows symlinks and accepts a future-dated marker, letting a single in-container-root forgery persist across multiple later lifecycles rather than just the boot that planted it - cheap reader-side hardening: reject non-regular-file markers (`[ -f "$2" ] && [ ! -L "$2" ]`) and add an upper bound (`marker_epoch <= now`); have 12-mark-boot-complete rm -f a planted symlink before writing instead of following it. A more thorough but scope-changing fix would bind the marker by content (container ID) rather than mtime, but that requires changing the marker producer, which task 005 explicitly scoped out - would need a decision if pursued. (2) Both timestamps are truncated to whole seconds, so an undetected recreate starting within the same wall-clock second as the old boot's marker write is not caught (narrow window, requires a concurrent launcher invocation) - GNU date/stat support sub-second precision if this is ever tightened; the content-binding fix in (1) would remove this too. Neither is reachable by anyone without root inside the container already, and egress stays default-deny once the sidecar's baseline commits regardless.

- **`T23h`** — **Process note, not a doc defect: the task doc'** — Process note, not a doc defect: the task doc's Requirements section names role_doc architect-backend.md, but this dispatch's Role instruction named tech-writer.md (derive-role.sh's high-confidence result for a doc-only task). Followed the dispatch's explicit role as authoritative; no conflict arose since no edits were ultimately needed, but flagging the doc/dispatch role mismatch as a minor planning-time inconsistency worth reconciling for future phases.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Fail-Closed Boot Ordering - Critical Security Fix

- [x] [001-halt-boot-on-firewall-failure.md](./phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md) — tier `opus-high` · branch `plan/decided-followups-01-001` · commit `2a47934` · merge `5d57bc87a1539043ca39211f3ef2cd91bc38973c`
- [x] [002-verify-fail-closed-boot.md](./phase-01-fail-closed-boot-ordering/002-verify-fail-closed-boot.md) — tier `opus-med` · branch `plan/decided-followups-01-002` · commit `70024a2` · merge `dcde05a691c2eb5088cfcd3d049d6af55e73d072`
- [x] [003-close-raw-exec-boot-window.md](./phase-01-fail-closed-boot-ordering/003-close-raw-exec-boot-window.md) — tier `opus-high` · branch `plan/decided-followups-01-003` · commit `4f9f603` · merge `e01f1623ebf8b636cbb2ab82d15f613a0c2e330e`

### Phase 02 — Decided Followup Fixes

- [x] [001-allow-list-npm-registry.md](./phase-02-decided-followup-fixes/001-allow-list-npm-registry.md) — tier `sonnet-med` · branch `plan/decided-followups-02-001` · commit `a2ce66e` · merge `8162ec1e48ee218e41bd4183f0168166920cab3d`
- [x] [002-show-effective-and-dropped-mounts.md](./phase-02-decided-followup-fixes/002-show-effective-and-dropped-mounts.md) — tier `sonnet-high` · branch `plan/decided-followups-02-002` · commit `d052350` · merge `360dbcd7fe94463aea0a24e1a92479602e3ce3df`
- [x] [003-block-start-until-cont-init-completes.md](./phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md) — tier `sonnet-high` · branch `plan/decided-followups-02-003` · commit `9bfef7a` · merge `df2c3b536674524fa0de98a72e046c5a3928393a`
- [x] [004-document-cidr-and-mount-drop-rulings.md](./phase-02-decided-followup-fixes/004-document-cidr-and-mount-drop-rulings.md) — tier `haiku-med` · branch `plan/decided-followups-02-004` · commit `0ea73f0` · merge `f3e2770714b9148e51dbc9a777dddb490ef6519f`
- [x] [005-bind-readiness-marker-to-boot.md](./phase-02-decided-followup-fixes/005-bind-readiness-marker-to-boot.md) — tier `sonnet-high` · branch `plan/decided-followups-02-005` · commit `34dcccf` · merge `96eeaeecbee56678757ee1bd1a1cb83271fe32c7`
- [x] [006-gate-npm-registry-allow-list.md](./phase-02-decided-followup-fixes/006-gate-npm-registry-allow-list.md) — tier `sonnet-high` · branch `plan/decided-followups-02-006` · commit `9d9c79e` · merge `bf68b21960d47035c0caa43f4767950f20c03223`

### Phase 03 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-03-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/decided-followups-03-001` · commit `9299373` · merge `d0665e142de0d61665368c9f6e0ca2d475b08783`
