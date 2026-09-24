# Align GitHub CIDR Entry Caps

## Purpose and scope

Closes followup `qcAD` (bug). `docker/init-firewall.sh`'s
`GITHUB_CIDRS_MAX_ENTRIES=256` counts the floor CIDR as one of the 256
(`_resolve_github_cidrs()`'s `applied_count` starts at 1, pre-counting the
floor), while `src/github-ranges.sh`'s `GITHUB_RANGES_MAX_ENTRIES=256` caps
only the host-resolved list *before* the floor is added on the sidecar side.
A host source that validates to exactly 256 distinct entries presents the
sidecar with floor+256=257 total entries, and the sidecar's own cap then
silently drops the 256th host entry even though `src/github-ranges.sh`
reported success (`resolve_github_cidrs()` returned normally, no failure
signaled to the caller). Not reachable today — GitHub's actual published set
is roughly 78-94 entries — but a latent correctness gap: a successful
host-side resolution should never silently lose an entry at the sidecar
boundary.

## Requirements

1. **Set `src/github-ranges.sh`'s `GITHUB_RANGES_MAX_ENTRIES` to `255`** —
   one less than `docker/init-firewall.sh`'s `GITHUB_CIDRS_MAX_ENTRIES`
   (256), so that floor (1) + host-resolved list (up to 255) never exceeds
   the sidecar's 256-entry cap. Do NOT change
   `GITHUB_CIDRS_MAX_ENTRIES=256` in `docker/init-firewall.sh` — that
   constant already correctly counts the floor as one of the 256; this task
   aligns the other side to match it, not the reverse.

2. **Update `src/github-ranges.sh`'s comment above `GITHUB_RANGES_MAX_ENTRIES`**
   (currently: "Entry cap, matching `docker/init-firewall.sh`'s
   `GITHUB_CIDRS_MAX_ENTRIES`... a source... that validates to more than
   this many distinct entries is treated as failed here too"). Correct it to
   state the actual relationship: this cap is deliberately **one less than**
   `GITHUB_CIDRS_MAX_ENTRIES`, not equal to it, because the sidecar always
   adds one more entry (the floor) on top of whatever this module returns —
   so a host-resolved list validating to exactly `GITHUB_RANGES_MAX_ENTRIES`
   entries plus the floor lands exactly at, never past,
   `GITHUB_CIDRS_MAX_ENTRIES` on the sidecar side. Name the specific
   sidecar-side constant and file (`docker/init-firewall.sh`'s
   `GITHUB_CIDRS_MAX_ENTRIES=256`) so a future reader does not have to
   rediscover the relationship from source.

3. **Do not touch `_github_ranges_is_valid_entry()`, `_resolve_github_cidrs()`,
   or either file's floor-prefix validation** — this task is scoped to the
   cap constant and its comment only. (Task 1 in this same phase changes the
   prefix floor; the two tasks are independent and touch disjoint regions of
   `src/github-ranges.sh`.)

4. **Add or extend a unit test proving the alignment holds**, in
   `test/unit/github_ranges_resolver_spec.sh`: a fetch (or cache) source
   that validates to exactly 255 distinct entries should succeed and be
   returned in full (not truncated) by `resolve_github_cidrs()`; a source
   validating to 256 should still be rejected as oversized (this behavior
   is unchanged — the existing 260-entry oversized test already covers "well
   past the cap," but add a tighter boundary case at exactly one-past-cap,
   256, to lock in the new threshold explicitly, mirroring the boundary-test
   style `test/unit/init_firewall_github_ranges_spec.sh`'s existing
   256-entry-cap test already uses on the sidecar side). Use the same
   base-256-split-across-octets idiom the existing oversized-fetch test uses
   to keep every generated entry syntactically valid and distinct.

5. **Cross-file consistency check (manual, not a new test):** after this
   change, confirm by inspection (or a small ad hoc combined test if
   convenient — not required to be a permanent spec) that a
   `_github_ranges_validate_source()` result of exactly 255 entries, fed
   through `docker/init-firewall.sh`'s `_resolve_github_cidrs()` as
   `AI_SANDBOX_GITHUB_CIDRS`, yields exactly 256 applied entries (floor +
   255) with no "exceeds the 256-entry cap" log line. Record this
   confirmation in the task's Status section.

## Validation

- `make lint` passes.
- `make build` succeeds (`npm install` first if dependencies are not yet
  installed in this worktree).
- `shellspec test/unit/github_ranges_resolver_spec.sh` passes, including the
  new boundary test(s) from Requirement 4.
- `make test.unit` passes in full.
- `grep -n 'GITHUB_RANGES_MAX_ENTRIES\|GITHUB_CIDRS_MAX_ENTRIES'
  src/github-ranges.sh docker/init-firewall.sh` shows `255` in
  `src/github-ranges.sh` and `256` (unchanged) in `docker/init-firewall.sh`,
  with both comments explaining the deliberate one-off relationship.
- The Requirement 5 cross-file confirmation is recorded in this task
  document's Status section.

## Assumptions

- Not reachable in production today (GitHub's live-fetched set is ~78-94
  entries, far below either cap), so this is a correctness fix with no
  expected behavior change against current real-world inputs — validation
  should confirm no regression in the existing "high-70s-to-low-90s" live
  integration path, not attempt to force a 255/256-entry scenario against a
  live `api.github.com/meta` fetch.

## References

- `src/github-ranges.sh` — `GITHUB_RANGES_MAX_ENTRIES` (near line 54),
  `_github_ranges_validate_source()` (near line 118).
- `docker/init-firewall.sh` — `GITHUB_CIDRS_MAX_ENTRIES` (near line 92),
  `_resolve_github_cidrs()`'s `applied_count` handling (near line 330).
- `test/unit/github_ranges_resolver_spec.sh` — the existing 260-entry
  oversized-fetch test (near line 126) as the pattern to mirror for the new
  boundary test.
- `test/unit/init_firewall_github_ranges_spec.sh` — the existing 256-entry
  cap-enforcement test (near line 122) on the sidecar side, for comparison.
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `qcAD`'s original
  text.

## Status

- **Outcome:** succeeded
- **Date:** 2026-09-24
- **Summary:** `src/github-ranges.sh`'s `GITHUB_RANGES_MAX_ENTRIES` changed
  from `256` to `255`, matching `docker/init-firewall.sh`'s
  `GITHUB_CIDRS_MAX_ENTRIES=256` minus the pre-counted floor entry. The
  comment above the constant was rewritten to state the deliberate one-off
  relationship and name the sidecar-side constant/file. No changes were made
  to `_github_ranges_is_valid_entry()`, `_resolve_github_cidrs()`, or either
  file's floor-prefix validation (Requirement 3).
- **Tests added:** `test/unit/github_ranges_resolver_spec.sh` gained two
  boundary cases: a 255-distinct-entry fetch succeeds and is returned in
  full (untruncated, exact-match assertion against the pipe-joined expected
  list), and a 256-distinct-entry fetch is rejected as oversized (falls back
  to the vendored snapshot, cache untouched) — mirroring the existing
  260-entry "well past the cap" case and
  `test/unit/init_firewall_github_ranges_spec.sh`'s sidecar-side 256-entry
  boundary test style.
- **Requirement 5 cross-file consistency confirmation:** an ad hoc combined
  check (source `src/utils.sh` + `src/github-ranges.sh`, feed
  `_github_ranges_validate_source()` exactly 255 distinct valid `/32`
  entries, confirm it returns all 255, then source `docker/init-firewall.sh`
  with `__SOURCED__=1` and pass that 255-entry list as
  `AI_SANDBOX_GITHUB_CIDRS` into `_resolve_github_cidrs()`) confirmed: the
  host side validated exactly 255 entries; the sidecar's
  `_resolve_github_cidrs()` applied exactly 256 entries (floor + all 255,
  none dropped), with no `"exceeds the 256-entry cap"` log line on stderr.
- **Validation run:**
  - `make lint` — passed (empty `qa/shell-lint.txt`, no shellcheck findings).
  - `make build` — succeeded (dependencies already installed in this
    worktree).
  - `shellspec test/unit/github_ranges_resolver_spec.sh` — 10 examples, 0
    failures.
  - `make test.unit` — passed in full (see structured report for the exact
    example/failure counts).
  - `grep -n 'GITHUB_RANGES_MAX_ENTRIES\|GITHUB_CIDRS_MAX_ENTRIES'
    src/github-ranges.sh docker/init-firewall.sh` — confirmed `255` in
    `src/github-ranges.sh` and `256` (unchanged) in
    `docker/init-firewall.sh`, both with comments explaining the deliberate
    one-off relationship.
- **Assumptions applied:** per the task doc's `## Assumptions`, no attempt
  was made to force a 255/256-entry scenario against a live
  `api.github.com/meta` fetch; the existing live-fetch integration coverage
  (high-70s-to-low-90s entry count) was left untouched and is unaffected by
  this change.
