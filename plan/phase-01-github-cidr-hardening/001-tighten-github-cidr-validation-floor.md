# Tighten GitHub CIDR Validation Floor

## Purpose and scope

Closes followup `l27x` (security). Both `docker/init-firewall.sh`'s
`_is_valid_github_cidr_entry()` and `src/github-ranges.sh`'s
`_github_ranges_is_valid_entry()` currently accept any CIDR prefix `/8`
through `/32` for an `AI_SANDBOX_GITHUB_CIDRS` entry. A `/8` grants `ACCEPT`
(ports 22/443/80) to 16.7M addresses from a single list entry, which
undermines the "safety cap against an accidental whole-internet-ish CIDR
grant" design goal both files' own comments already state. Tighten the
accepted floor from `/8` to `/16` in both validators, consistently, and
document the rationale in both files.

No new subsystem or architectural surface is introduced; this is a scoped
change to two existing validation functions and their tests.

## Requirements

1. **Chosen floor: `/16`.** Reject any prefix `/0`-`/15`; continue accepting
   `/16`-`/32` (plus a bare IPv4 literal, treated as `/32`). Rationale to
   record in both files' comments:
   - GitHub's currently published `api.github.com/meta` ranges (the
     `.web`/`.api`/`.git` union `src/github-ranges.sh` consumes) never
     publish anything wider than `/20` today — confirmed against the
     repo's vendored snapshot, `docker/github-meta-ipv4.txt`: the widest
     prefixes present are two `/20` entries (one of which is the
     unconditional `GITHUB_FLOOR_CIDR` itself) and two `/22` entries; the
     remaining 74 entries are `/32`. A `/16` floor accepts every one of
     these with room to spare.
   - `/16` (65,536 addresses) is roughly 16x wider than the widest entry
     GitHub currently publishes (`/20` = 4,096 addresses), giving headroom
     for GitHub to widen a range somewhat in the future without breaking
     resolution, while still capping the worst-case single-entry exposure
     at 65,536 addresses instead of `/8`'s 16.7M — a ~256x tightening.
   - The task doc's Requirements name `/16` as the chosen floor per this
     plan's own investigation (see this task's `## Assumptions`); this is
     not a placeholder for the implementing agent to re-derive from
     scratch, but re-confirm the vendored-snapshot prefix distribution
     still holds (rerun the check below) before committing to it, and note
     in the task's Status/report if it does not.
     ```bash
     awk -F/ '{print $2}' docker/github-meta-ipv4.txt | grep -E '^[0-9]+$' | sort -n | uniq -c
     ```
   - A cross-check against a hardcoded allow-list of GitHub's known parent
     blocks/ASNs (the heavier alternative the followup mentions) is
     explicitly NOT required — a tightened floor is the change request's
     preferred approach absent a strong reason otherwise. If investigation
     surfaces a strong reason to prefer the heavier alternative instead,
     stop and flag it (via `flagged_for_manager` in the task report) rather
     than silently implementing something materially different from what
     this task doc specifies.

2. **`docker/init-firewall.sh`'s `_is_valid_github_cidr_entry()`.** Change
   the prefix-range check (currently `[ "${prefix}" -ge 8 ] && [ "${prefix}"
   -le 32 ]`) to enforce `/16`-`/32`. Update the function's leading comment
   block (currently states "prefix of /8-/32" and "/0-/7 are rejected
   outright as a safety cap...") to state the new `/16` floor and its
   rationale from Requirement 1. Update the `AI_SANDBOX_GITHUB_CIDRS
   contract` comment block above `_resolve_github_cidrs()` (references
   "/8-/32" and "including /0-/7") to match. Update the per-entry skip log
   line's wording if it references the old floor value (currently "or
   narrower than /8").

3. **`src/github-ranges.sh`'s `_github_ranges_is_valid_entry()`.** Change
   the prefix check (currently `[ "${prefix}" -ge 8 ] || return 1`) to
   enforce `>= 16`. Update the function's leading comment (currently "same
   `/8` floor, rejecting `/0`-`/7`... but built on `src/utils.sh`'s existing
   `is_valid_ipv4_cidr()`") to state `/16` and mirror the rationale from
   Requirement 1 (or link back to `docker/init-firewall.sh`'s comment rather
   than duplicating the whole rationale verbatim — keep both files
   consistent about the chosen value, duplication of the full "why" is not
   required in both places as long as neither is left stating the old `/8`
   value).

4. **Keep both validators consistent.** The two functions must accept and
   reject exactly the same set of prefixes (`/16`-`/32` accepted,
   everything else rejected) — this task's whole point is closing the gap
   where an attacker-controlled or malformed entry could slip past one
   validator with a wider grant than the other allows. Do not introduce a
   new inconsistency while fixing this one.

5. **Update `test/unit/init_firewall_github_ranges_spec.sh`.** This spec
   currently has explicit boundary tests for the old `/8` floor
   (`'accepts the /8 boundary prefix'`, `'rejects a prefix narrower than the
   /8 safety cap'` with a `/7` entry). Update these to exercise the new
   `/16` boundary: an entry at exactly `/16` should be accepted, and an
   entry at `/15` should be rejected (with the existing `/0` rejection test
   and the entry-cap test at lines ~122-136 kept as-is — neither depends on
   the floor value). Update the test names/comments if they reference `/8`
   literally.

6. **Add equivalent boundary coverage for `src/github-ranges.sh`'s
   validator.** `test/unit/github_ranges_resolver_spec.sh` currently has no
   test that directly exercises `_github_ranges_is_valid_entry()`'s prefix
   floor (its existing tests exercise `resolve_github_cidrs()` end-to-end
   through the mocked `curl`/`jq` fetch path). Add at least one example
   proving the new `/16` floor is enforced on that path too — e.g. a
   `CURL_OUTPUT` containing a `/15` entry alongside a valid `/16`+ entry in
   the `.web` array, asserting the `/15` entry is filtered out by
   `_github_ranges_validate_source()` (via `_github_ranges_is_valid_entry()`)
   while the valid entry survives. Match this spec's existing conventions
   (the `Before 'setup'` fixture, `MOCK_BIN`/`CURL_OUTPUT` pattern already
   established in the file) rather than introducing a new test style.

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`).
- `make build` succeeds after editing `src/github-ranges.sh` (rolls into
  `bin/ai-sandbox.sh`); `npm install` first if dependencies are not yet
  installed in this worktree.
- `shellspec test/unit/init_firewall_github_ranges_spec.sh` — all examples
  pass, including the updated `/16`-boundary tests.
- `shellspec test/unit/github_ranges_resolver_spec.sh` — all examples pass,
  including the new `/16`-floor example from Requirement 6.
- `make test.unit` passes in full (no regression in unrelated specs).
- Manual/grep check: confirm no remaining reference to the old `/8` floor
  value survives in either validator's comments or either updated spec file
  (`grep -n '/8' docker/init-firewall.sh src/github-ranges.sh
  test/unit/init_firewall_github_ranges_spec.sh
  test/unit/github_ranges_resolver_spec.sh` — review each hit; some `/8`
  occurrences may be unrelated, e.g. RFC 1918 references elsewhere in
  `docker/init-firewall.sh`'s `web-search` block, which must NOT be
  touched by this task).
- Confirm the vendored snapshot re-check from Requirement 1 was actually
  run and its result recorded in this task document's Status section
  (required even if the result is unchanged from this plan's own finding).

## Assumptions

- This plan's own investigation (2026-09-24) confirmed via
  `docker/github-meta-ipv4.txt` that GitHub's currently published ranges
  never exceed `/20`, and via live `dig`/`whois` checks that
  `raw.githubusercontent.com`, `github.githubassets.com`,
  `objects.githubusercontent.com`, and `avatars.githubusercontent.com` all
  resolve within `185.199.108.0/22` (owned by GitHub, Inc. per RIPE whois),
  itself within a `/16`-or-wider mask. These findings are not required
  inputs to this task's own scope (task 6 owns the subdomain-coverage
  question), but they corroborate that `/16` is a safe floor relative to
  GitHub's actual current address usage.
- No production instance has ever presented an entry narrower than `/20` to
  either validator (per the `lifecycle-egress-fixes` plan's summary, the
  live-fetched set lands in the high 70s to low 90s of entries, all `/20` or
  narrower), so this change carries no known regression risk against
  today's actual GitHub meta document.

## References

- `docker/init-firewall.sh` — `_is_valid_github_cidr_entry()` (near line
  264), the `AI_SANDBOX_GITHUB_CIDRS contract` comment block (near line
  288), `_resolve_github_cidrs()` (near line 324).
- `src/github-ranges.sh` — `_github_ranges_is_valid_entry()` (near line 82).
- `test/unit/init_firewall_github_ranges_spec.sh` — boundary tests near
  lines 101-113.
- `test/unit/github_ranges_resolver_spec.sh` — fixture/mock conventions near
  lines 24-66.
- `docker/github-meta-ipv4.txt` — vendored GitHub range snapshot used for
  the prefix-distribution re-check.
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `l27x`'s original
  text and the phase this mechanism was built in.

## Status

- **Outcome:** succeeded.
- **Date:** 2026-09-24.
- **Vendored-snapshot re-check (Requirement 1):** re-ran
  `awk -F/ '{print $2}' docker/github-meta-ipv4.txt | grep -E '^[0-9]+$' | sort -n | uniq -c`
  and confirmed the distribution is unchanged from this plan's own finding:
  two `/20` entries, two `/22` entries, and 74 `/32` entries — nothing wider
  than `/20`. The `/16` floor holds with room to spare.
- **Changes:**
  - `docker/init-firewall.sh`: `_is_valid_github_cidr_entry()`'s
    prefix-range check tightened from `/8`-`/32` to `/16`-`/32`; the
    function's leading comment, the `AI_SANDBOX_GITHUB_CIDRS contract`
    comment block above `_resolve_github_cidrs()`, and the per-entry skip
    log line all updated to state `/16` and the tightening rationale.
  - `src/github-ranges.sh`: `_github_ranges_is_valid_entry()`'s prefix check
    tightened from `>= 8` to `>= 16`; leading comment updated to state `/16`
    and link back to `docker/init-firewall.sh`'s fuller rationale rather
    than duplicating it.
  - `test/unit/init_firewall_github_ranges_spec.sh`: the `/8`-boundary
    examples (`'accepts the /8 boundary prefix'`,
    `'rejects a prefix narrower than the /8 safety cap'`) replaced with
    `/16`-boundary equivalents (`10.0.0.0/16` accepted, `10.0.0.0/15`
    rejected); the `/0`-rejection and entry-cap tests left unchanged.
  - `test/unit/github_ranges_resolver_spec.sh`: added a new example
    (`'filters an entry narrower than the /16 floor while keeping a valid
    entry (task 001)'`) exercising `_github_ranges_is_valid_entry()`'s
    `/16` floor through the mocked `curl` fetch path — a `/15` entry is
    filtered out while a `/16` entry in the same `.web` array survives.
- **Manual grep check:** `grep -n '/8' docker/init-firewall.sh
  src/github-ranges.sh test/unit/init_firewall_github_ranges_spec.sh
  test/unit/github_ranges_resolver_spec.sh` still surfaces hits, all
  reviewed and confirmed unrelated to the tightened floor or intentional
  rationale text: (1) the new comments in both validators that document
  "tightened from /8 to /16" as history/rationale, not as the current
  floor; (2) three `"actions":["10.0.0.0/8", ...]` fixture values in
  `github_ranges_resolver_spec.sh` — the `.actions` key is never read by
  `_github_ranges_fetch_meta()`, so these are inert, unrelated fixture
  data proving the actions-key exclusion, not floor-boundary tests; (3)
  `docker/init-firewall.sh`'s `AI_SANDBOX_NETWORK_ALLOW`
  `10.0.0.0/8`-style-CIDR-example comment (unrelated mechanism) and the
  `web-search` block's RFC 1918 / loopback / "this network" CIDRs
  (explicitly out of scope per this task's Validation section) — none
  touched.
- **Validation:** `make lint` passed; `make build` succeeded;
  `shellspec test/unit/init_firewall_github_ranges_spec.sh` (14 examples, 0
  failures) and `shellspec test/unit/github_ranges_resolver_spec.sh` (9
  examples, 0 failures) both passed. `make test.unit` passed in full: 744
  examples, 0 failures — no regression in unrelated specs.
- **Affected files:** `docker/init-firewall.sh`, `src/github-ranges.sh`,
  `test/unit/init_firewall_github_ranges_spec.sh`,
  `test/unit/github_ranges_resolver_spec.sh`,
  `plan/phase-01-github-cidr-hardening/001-tighten-github-cidr-validation-floor.md`.
