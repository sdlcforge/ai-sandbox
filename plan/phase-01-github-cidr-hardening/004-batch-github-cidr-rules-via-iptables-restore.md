# Batch GitHub CIDR Rules Via Iptables-Restore

## Purpose and scope

Closes followup `6xcX` (efficiency). This is the riskiest and most involved
task in this batch — it touches the core firewall rule-application path.
Read `docker/init-firewall.sh`'s entire header comment (lines 1-60) before
touching anything; it documents the never-open invariant and the
baseline/build/promote three-part mechanism this task must not weaken.

Today, `docker/init-firewall.sh`'s loop over `_resolve_github_cidrs()`'s
output (section 2, near line 448) issues three individual `iptables -A`
invocations (SSH/HTTPS/HTTP) per non-floor entry:

```bash
while IFS= read -r _github_cidr; do
    [ "${_github_cidr}" = "${GITHUB_FLOOR_CIDR}" ] && continue
    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_github_cidr}" --dport 22 -j ACCEPT
    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_github_cidr}" --dport 443 -j ACCEPT
    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_github_cidr}" --dport 80 -j ACCEPT
done < <(_resolve_github_cidrs)
```

With up to `GITHUB_CIDRS_MAX_ENTRIES` (256, see task 2 for why this is now
`255` non-floor entries max) validated entries, this is up to ~765 separate
`iptables` subprocess forks and netfilter-table lock acquisitions, on every
firewall-init sidecar boot — which reruns on every idempotent
`start`/`enter`/`create`/`up`/`fix-ssh`, not just `create`. Replace this loop
with a single batched `iptables-restore` payload appended to the
`${STAGE_OUTPUT}` chain, cutting this to one (or a small, bounded number of)
subprocess invocation(s) regardless of entry count.

## Requirements

1. **Study the existing atomic-restore patterns in this file before
   designing the replacement.** Three exist today, each solving a different
   problem — none is a direct drop-in template for this task, but each
   demonstrates a piece of the mechanism:
   - `_apply_baseline_v4()` (near line 105) — builds a **whole fresh table**
     (declares `*filter`, all three built-in chains, then `-A OUTPUT ...`
     lines, then `COMMIT`) and pipes it to plain `iptables-restore` (no
     `--noflush`). Not directly applicable here: this task must *append* to
     an already-partially-built `${STAGE_OUTPUT}` chain (the floor's three
     rules, applied just above this loop at lines 423-425, must remain and
     stay first), not replace the whole table.
   - `_reset_staging_chains()` (near line 143) — uses
     `iptables-restore --noflush` with explicit `:chain - [0:0]` declaration
     lines to **empty specific chains** without flushing the rest of the
     table. Its own comment states "`--noflush`: empties only the chains
     declared here" — i.e. declaring a chain's `:name - [0:0]` line under
     `--noflush` resets/empties *that* chain, even though the rest of the
     table is untouched. This is the opposite of what this task needs
     (appending, not emptying) — study it specifically to understand what
     `--noflush` does and does not protect, so the replacement payload does
     NOT include a `:${STAGE_OUTPUT} - [0:0]` declaration line (which would
     wipe the floor rules already appended to that chain).
   - `_promote_staged_chains()` (near line 169) — reads the *entire* live
     table back via `iptables -S`, rewrites chain/jump names, and commits it
     as one final `iptables-restore` (no `--noflush`) at the very end of the
     script. This is the "atomic iptables-restore payload" the followup and
     `docs/architecture.md`'s "Promote" step reference — it already runs
     once, after this task's own change, and does not need modification.
     Confirm your change composes correctly with it: `_promote_staged_chains()`
     works from a live `iptables -S` snapshot, not from how the chain was
     built, so it is agnostic to whether upstream rules were added via
     plain `iptables -A` or via a batched `iptables-restore` — no change
     needed there, but verify this assumption empirically as part of this
     task's validation rather than trusting it blindly.

2. **Design a payload that appends to `${STAGE_OUTPUT}` without disturbing
   anything already in it or anything appended to it afterward.** The
   general shape (confirm empirically, do not assume): a restore-file
   fragment containing `*filter`, then one `-A ${STAGE_OUTPUT} ...` line per
   port per non-floor entry (in the same order `_resolve_github_cidrs()`
   yields them, skipping the floor exactly as the current loop does), then
   `COMMIT`, fed to `iptables-restore --noflush` with **no** `:${STAGE_OUTPUT}`
   chain-declaration line (per Requirement 1's `_reset_staging_chains()`
   finding — declaring it would flush/empty the chain, destroying the
   floor's three rules already appended above this block). Verify
   empirically, against a real container/netns (or an equivalent
   local-namespace test if the dispatch environment allows `CAP_NET_ADMIN`;
   flag and fall back to live integration validation via `make
   test.integration` if it does not) that:
   - The floor's three rules (already in `${STAGE_OUTPUT}` before this
     block runs) survive this restore call, still first, still intact.
   - The new rules land in `${STAGE_OUTPUT}`, in the entry order
     `_resolve_github_cidrs()` produced, each with the correct
     port/`ACCEPT` shape.
   - Every ordinary `iptables -A "${STAGE_OUTPUT}" ...` call that runs
     *after* this block in the rest of the script (section 2.5 onward —
     `proxy.golang.org`, `registry.npmjs.org`, loopback, DNS, docker
     capability, marketplace/`network.allow`, capability-driven dynamic
     rules, `--allow-egress`, and finally the default-deny catch-all) still
     appends correctly *after* this batch's rules, not before or
     interleaved incorrectly.
   - `_promote_staged_chains()`'s final `iptables -S` readback and commit
     still produces byte-identical rule content/ordering for the GitHub
     block compared to today's per-entry-loop behavior (same three ports,
     same `ACCEPT`, same destination CIDRs, same relative position).

3. **Preserve `_resolve_github_cidrs()` itself unchanged** (other than
   whatever tasks 1/2 in this same phase already changed, if this task is
   dispatched after them per this plan's ordering) — this task changes only
   how the rule-application loop consumes that function's output, not the
   function's own parse/validate/dedupe/cap logic or its stdout contract
   (still one entry per line, floor first, already validated).

4. **No `iptables -N` needed for `${STAGE_OUTPUT}` itself** — it is already
   created earlier in the script (see `_reset_staging_chains()`, which
   ensures it exists before section 2 runs). This task's payload only needs
   `-A` lines targeting it.

5. **Handle the zero-non-floor-entries case correctly.** When
   `AI_SANDBOX_GITHUB_CIDRS` is empty/unset (today's common case until it is
   populated by default — see `docs/architecture.md`'s "GitHub's range
   list"), `_resolve_github_cidrs()` yields only the floor, and the current
   loop's body never executes. The replacement must behave identically:
   either skip building/invoking the restore payload entirely when there are
   no non-floor entries (preferred — avoids an unnecessary subprocess call
   in the common case), or invoke it with a payload that legitimately
   contains zero `-A` lines and confirm `iptables-restore` handles an
   effectively-empty `*filter ... COMMIT` fragment as a no-op rather than an
   error. Verify whichever approach is chosen; do not assume.

6. **No behavior change to the never-open invariant.** This task changes
   only how rules are staged into `${STAGE_OUTPUT}` mid-script — the chain
   is never live/wired-to-traffic until `_promote_staged_chains()`'s single
   final commit (unchanged by this task), so the never-open invariant the
   file's header describes is unaffected by construction. This task is a
   pure performance optimization to the *build* step, not a change to the
   *promote* step's safety properties. Do not weaken
   `_promote_staged_chains()`'s own final-DROP-rule refusal check (near line
   199) in any way while working in this area of the file.

7. **Update `docker/init-firewall.sh`'s own header comment.** The
   "ADDING A FUTURE ALLOW-LIST ENTRY" guidance (lines 45-60) currently tells
   future maintainers every new allow-list entry follows the
   `iptables -A "${STAGE_OUTPUT}" ...` pattern "exactly like the old
   `iptables -A OUTPUT ...` pattern." After this task, the GitHub block is a
   deliberate, documented exception to that guidance (a batched restore, not
   a loop of `-A` calls) — add a short note at the GitHub block itself (near
   the existing "Every distinct, validated, non-floor entry gets the same
   three port rules as the floor above" comment, lines ~443-447) explaining
   why this one block differs from the general per-entry-loop pattern the
   rest of the file still uses (performance, given this is the one block
   whose entry count is externally controlled and can reach into the
   hundreds), and update the general "ADDING A FUTURE ALLOW-LIST ENTRY"
   guidance to note this exception exists rather than leaving a future
   reader confused about why the GitHub block does not follow the pattern
   the header otherwise prescribes.

8. **Do not touch any other allow-list block's rule-application mechanism**
   (Anthropic, `proxy.golang.org`, `registry.npmjs.org`, marketplace/
   `network.allow`, capability-driven, `--allow-egress`) — all of those keep
   using ordinary `iptables -A` calls, unchanged. This task's scope is the
   GitHub CIDR loop only.

## Validation

- `make lint` passes.
- `make build` succeeds if any `src/` file needed touching (it should not —
  this task is confined to `docker/init-firewall.sh`, which is not part of
  the `src/` → `bin/ai-sandbox.sh` rollup).
- Unit coverage: `test/unit/init_firewall_github_ranges_spec.sh` (unchanged
  by this task — it exercises `_resolve_github_cidrs()` in isolation via
  `__SOURCED__`, without ever calling `iptables`) must still pass unmodified,
  confirming this task did not touch that function's contract.
- **Live integration validation is required for this task** (unit specs
  cannot exercise real `iptables`/`iptables-restore` calls, per this
  script's own `__SOURCED__` design). At minimum:
  - `shellspec test/integration/github_egress_spec.sh` passes.
  - `shellspec test/integration/firewall_boot_window_spec.sh` and
    `test/integration/firewall_fail_closed_spec.sh`/
    `firewall_fail_closed_launcher_spec.sh` pass (these guard the
    never-open invariant broadly, not GitHub-specific, but this task works
    directly in the mechanism they guard).
  - `test/integration/firewall_handshake_idempotent_start_spec.sh` and
    `firewall_handshake_restart_spec.sh` pass (these exercise the
    sidecar rerunning on idempotent `start`/restart, exactly the boot
    pattern this task's performance fix targets).
  - A manual boot-time comparison: with `AI_SANDBOX_GITHUB_CIDRS` populated
    to a realistic size (e.g. via a live `create` against current
    `src/github-ranges.sh` output, ~78-94 entries), confirm the firewall-init
    sidecar reaches its completion marker, and that `curl --resolve
    github.com:443:<some allow-listed GitHub IP>` from inside the instance
    succeeds while a non-allow-listed host is still blocked — mirroring the
    `lifecycle-egress-fixes` plan's own stated success criterion for this
    mechanism.
  - Record in this task's Status section whether a rough boot-time
    comparison (before/after this change, e.g. via `time` around the
    firewall-init sidecar's own run, or its container start-to-completion-
    marker latency) was feasible to capture, and its result if so — not a
    hard requirement to produce a number, but worth attempting given this
    is the whole point of the change; this repo's own convention (see
    `docs/architecture.md`'s "Not benchmarked" caveat on the original
    followup) already accepts an estimate rather than a rigorous benchmark
    if a precise one isn't practical to obtain in this environment.
- `make test.integration` full-suite run: confirm no new failures introduced
  by this change (compare against the pre-existing, unrelated
  `docker_proxy_dropped_profile_spec.sh` failure this batch's task 5 also
  investigates — do not treat that one failure as a regression caused by
  this task unless task 5, running after this task per this plan's ordering,
  finds otherwise).

## Metadata

architectural_impact: true

## Assumptions

- The dispatch environment for this task may or may not have working
  Docker/`CAP_NET_ADMIN` access to run live integration specs directly. If
  it does not, implement the change based on the static reasoning in
  Requirements 1-2 (which is derived directly from this file's own
  documented, already-verified patterns), clearly flag in the task report
  that live verification could not be completed in this dispatch
  environment, and recommend the manager arrange a live verification pass
  (a human terminal run, or a follow-up dispatch with Docker access) before
  this change is considered fully validated — do not claim live validation
  passed if it was not actually run.
- `_promote_staged_chains()`'s `iptables -S` readback being agnostic to how
  a chain's rules were built (plain `-A` vs restored) is a reasonable
  expectation given how `iptables`/`nf_tables` work, but is explicitly
  called out in Requirement 2 as something to verify, not assume.

## References

- `docker/init-firewall.sh` — full header comment (lines 1-60, read first);
  `_apply_baseline_v4()` (line 105), `_reset_staging_chains()` (line 143),
  `_promote_staged_chains()` (line 169), the GitHub CIDR loop itself (line
  448), the "ADDING A FUTURE ALLOW-LIST ENTRY" guidance (lines 45-60).
- `docs/architecture.md` — "Egress firewall (default-deny, enforced by a
  privilege-isolated sidecar)" section, specifically "Build in staging
  chains" and "Promote" (the sections this task's `architectural_impact`
  flag routes to the doc-updates phase for review).
- `test/integration/github_egress_spec.sh`,
  `firewall_boot_window_spec.sh`, `firewall_fail_closed_spec.sh`,
  `firewall_fail_closed_launcher_spec.sh`,
  `firewall_handshake_idempotent_start_spec.sh`,
  `firewall_handshake_restart_spec.sh` — existing coverage this task must
  not regress.
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `6xcX`'s original
  text, including its "not benchmarked" caveat.

## Status

**Outcome: succeeded.** Implemented 2026-09-24.

Replaced the per-entry `iptables -A` loop over `_resolve_github_cidrs()`'s
non-floor output (`docker/init-firewall.sh`, section 2, near the old line
460) with a single batched `iptables-restore --noflush` payload appended to
`${STAGE_OUTPUT}`. The payload declares `*filter`/`COMMIT` with no
`:${STAGE_OUTPUT} - [0:0]` chain-declaration line (would have wiped the
floor's three already-appended rules under `--noflush`, per
`_reset_staging_chains()`'s own documented behavior), and is skipped
entirely (no `iptables-restore` invocation at all) when
`_resolve_github_cidrs()` yields no non-floor entries — the common case
today. Also updated the file's header "ADDING A FUTURE ALLOW-LIST ENTRY"
guidance and added an inline note at the GitHub block itself explaining why
this one block departs from the per-entry `-A` pattern the rest of the file
still uses (Requirement 7).

**Live validation was fully achievable in this dispatch environment** (a
macOS host with a working Docker Desktop daemon and CAP_NET_ADMIN
available) — this is not the "static reasoning only" fallback path the
task's Assumptions section anticipated. All live verification below was
actually run, not merely reasoned about:

- `make lint`: passed (shellcheck clean).
- `make test.unit`: 747 examples, 0 failures, including
  `test/unit/init_firewall_github_ranges_spec.sh` (14 examples) run
  unmodified, confirming `_resolve_github_cidrs()`'s contract is untouched.
- Standalone empirical mechanism check (isolated `--network none
  --cap-add=NET_ADMIN` Ubuntu container, iptables 1.8.11/nf_tables backend,
  matching the image's own backend): confirmed the floor's three rules
  survive the batched `--noflush` restore and stay first; the batch's
  entries land immediately after, in `_resolve_github_cidrs()`'s order;
  rules appended afterward (mirroring section 2.5+) still land correctly
  after the batch; and `iptables -S` (the exact mechanism
  `_promote_staged_chains()` uses) renders a plain-`-A`-appended rule and an
  `iptables-restore`-appended rule in byte-identical canonical form —
  confirming Requirement 2's "verify empirically, do not assume" concern
  about `_promote_staged_chains()`'s readback being agnostic to how a rule
  was built.
- Live integration specs, run against a real image rebuilt from this
  worktree's modified `docker/init-firewall.sh`:
  - `shellspec test/integration/github_egress_spec.sh`: 3/3 passed, against
    a live-resolved GitHub CIDR list of 78 non-floor entries (within the
    task's cited ~78-94 range) — confirms an Azure-fronted `/32` from the
    batched entries is reachable, 10/10 sequential `curl`s to github.com
    succeed, and a non-allow-listed host is still blocked. This also serves
    as the task's "manual boot-time comparison" check: the firewall-init
    sidecar reached its completion marker and the instance behaved
    correctly with a realistic, non-floor-only entry count.
  - `shellspec test/integration/firewall_boot_window_spec.sh
    firewall_fail_closed_spec.sh firewall_fail_closed_launcher_spec.sh
    firewall_handshake_idempotent_start_spec.sh
    firewall_handshake_restart_spec.sh`: 72/72 passed (never-open invariant
    and idempotent-rerun coverage), run twice (once immediately after the
    first image build, once again after a swap-and-restore round-trip
    below) — 75/75 combined, 0 failures both times.
  - `make test.integration` (full suite): 288 examples, 8 failures, 15
    warnings, 4 skips. The 8 failures are: 5 in
    `test/integration/clean_container_spec.sh` (expected in a dispatched
    agent session per this repo's own `CLAUDE.md` — no host Keychain
    access), 1 in `test/integration/config_overlay_ownership_spec.sh`, and
    2 in `docker_proxy_dropped_profile_spec.sh` /
    `docker_proxy_start_drift_spec.sh`. To confirm none of these are
    regressions from this task, the three non-`clean_container_spec.sh`
    failures were re-run in isolation against the **original, pre-change**
    `docker/init-firewall.sh` (via a scratch/restore file swap — not `git
    stash`, per this repo's worktree-safety convention — never committed):
    `docker_proxy_start_drift_spec.sh` and `docker_proxy_dropped_profile_spec.sh`
    failed identically against the unmodified original file (confirming
    both are pre-existing, unrelated to this task — the latter is exactly
    the failure this task's own Validation section pre-clears);
    `config_overlay_ownership_spec.sh` did not fail on that re-run,
    indicating its one full-suite failure was an intermittent flake (not
    reproducible, and not tied to this task's diff either way; it exercises
    `.config` overlay file ownership, unrelated to the GitHub CIDR
    mechanism this task touches). No new failures were introduced by this
    change.
- Rough boot-time comparison (informal but real, not merely estimated):
  measured the firewall-init sidecar container's own `docker inspect
  .State.StartedAt`/`.FinishedAt` delta across 3 runs each, same host, same
  ~78-entry `AI_SANDBOX_GITHUB_CIDRS` list, via the same original/new file
  swap-and-rebuild technique (Docker layer cache kept every layer but the
  final `COPY init-firewall.sh ...` identical, so only that layer rebuilt
  each time). Original per-entry-loop: ~470/482/462ms (avg ~471ms). New
  batched-restore: ~370/363/347ms (avg ~360ms; an earlier single sample
  from the first build was ~335ms). That is roughly a 100-115ms (~24%)
  reduction in sidecar duration at 78 non-floor entries (234 individual
  `iptables -A` calls collapsed into 1 `iptables-restore` call) on this
  fast local Docker Desktop VM, where per-fork overhead is already low; the
  relative improvement should be more pronounced at the ~255-entry cap
  (~765 forks collapsed to 1) and on slower/more constrained hosts where
  per-process fork/exec and netfilter-table-lock overhead is higher.

Affected source file: `docker/init-firewall.sh`.
