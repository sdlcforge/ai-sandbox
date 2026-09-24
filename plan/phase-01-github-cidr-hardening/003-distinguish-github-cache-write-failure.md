# Distinguish GitHub Cache-Write Failure From Cache Miss

## Purpose and scope

Closes followup `dFNK` (efficiency/reliability). `src/github-ranges.sh`'s
`resolve_github_cidrs()` treats "no cache file" and "cache write failed"
identically, and discards the cache-write outcome entirely
(`_github_ranges_write_cache "${cache_file}" "${validated}" || true`). If
the cache directory (`${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox`) is
unwritable (read-only `$HOME`, restricted sandbox, permission error, full
disk), every invocation of `create`/`start`/`enter`/`up`/`fix-ssh` repeats a
full `curl` fetch of `https://api.github.com/meta` instead of respecting
`AI_SANDBOX_GITHUB_META_TTL_SECS` — converting "network cost bounded by TTL"
into "network cost scales with caller frequency," notably on `start`/`enter`,
a session's most frequent commands. Fix: distinguish a cache-write failure
from a cache-miss internally, and surface it once via `qecho` so an operator
running verbose output can at least see it, without becoming noisy on every
invocation.

## Requirements

1. **Detect and log a cache-write failure, once.** In
   `resolve_github_cidrs()`'s live-fetch branch (the block that calls
   `_github_ranges_write_cache "${cache_file}" "${validated}" || true`),
   check `_github_ranges_write_cache`'s actual return status instead of
   discarding it with `|| true`. On failure, emit one `qecho` line
   describing the failure (cache directory path, that writes to it are
   failing, and that this means the TTL is not being honored) before
   continuing exactly as today (the resolved value must still be printed
   and the function must still return 0 — a cache-write failure is not
   fatal and must never block `create`/`start`/`enter`/`up`/`fix-ssh`,
   matching this function's existing "never fails" contract, Requirement 1
   of the module's own header).

2. **"Once" means once per invocation of this function, not once ever.**
   `resolve_github_cidrs()` is called at most once per CLI invocation (see
   the module header: "`src/index.sh` calls this only for the commands that
   bring the firewall-init sidecar up"), so "log once" here simply means:
   do not add a second, separate log line anywhere else for the same
   failure within this one call — there is no cross-invocation state to
   manage or persist (no sentinel file, no counter). Confirm this reading
   is consistent with the module header before implementing a
   heavier-than-necessary mechanism (e.g. a persisted "already warned"
   marker) — the change request's "log-once-per-boot or similar is
   acceptable" phrasing maps directly onto "once per invocation" for this
   function's actual call pattern; do not add persisted state unless
   investigation shows `resolve_github_cidrs()` can otherwise be invoked
   multiple times within a single CLI invocation (it is not, per current
   `src/index.sh` wiring — verify this holds before implementing, and flag
   if it does not).

3. **Do not change `_github_ranges_write_cache()`'s own contract.** It
   already returns 0/1 correctly (atomic write-to-temp-then-`mv`, returns 1
   on `mkdir`/`mktemp`/write/`mv` failure) — the fix is entirely in how
   `resolve_github_cidrs()` consumes that return value, not in the write
   function itself.

4. **Do not change resolution behavior or precedence.** The fresh-cache →
   live-fetch → stale-cache → vendored-snapshot fallback order, and every
   existing pass/fail branch's actual resolved output, must be byte-for-byte
   unchanged — this task only adds visibility into one previously-silent
   failure mode, not new fallback logic. In particular, a cache-write
   failure must still fall through to printing the freshly-fetched
   `validated` value on this same call (today's behavior for a *successful*
   fetch whose cache-write then fails) — do not turn this into a stale-cache
   or vendored-snapshot fallback path; the live-fetched value is still the
   best available result for this call.

5. **Test the failure path.** Add a unit test to
   `test/unit/github_ranges_resolver_spec.sh` that forces
   `_github_ranges_write_cache()` to fail (e.g. make the cache directory
   unwritable, or point `XDG_CACHE_HOME` at a path that cannot be created —
   match whichever approach is cleanest given `_github_ranges_write_cache()`'s
   actual failure modes: `mkdir -p` failure, `mktemp` failure, or `mv`
   failure) during a successful live fetch, and assert: (a) the function
   still returns the freshly-fetched value on stdout, (b) it still returns
   status 0, and (c) the new `qecho`/stderr warning appears. Follow this
   spec's existing `setup()`/`cleanup()` and `MOCK_BIN`/`CURL_OUTPUT`
   conventions rather than introducing a new fixture style. Note: `qecho`
   only prints when `QUIET=0` (see `src/utils.sh`) — set `QUIET=0` in the
   test before asserting on the warning's presence, and confirm this
   spec file's existing `Include "$PWD/bin/ai-sandbox.sh"` convention
   already exposes `qecho` in this test's scope (it should, since
   `src/utils.sh` is part of the rolled-up bundle).

## Validation

- `make lint` passes.
- `make build` succeeds (`npm install` first if dependencies are not yet
  installed in this worktree).
- `shellspec test/unit/github_ranges_resolver_spec.sh` passes, including the
  new cache-write-failure test from Requirement 5.
- `make test.unit` passes in full.
- Manual check: with `QUIET=0` and a deliberately unwritable
  `XDG_CACHE_HOME`, invoke `resolve_github_cidrs` directly (e.g. via a
  scratch `shellspec` example or a manual sourced-shell call) and confirm
  exactly one warning line appears on stderr, the resolved value is still
  printed, and the function's exit status is 0.
- Confirm (per Requirement 2) that `resolve_github_cidrs()`'s call sites in
  `src/index.sh` are still exactly the ones the module header states, so
  "once per invocation" is in fact "once" in practice; record this
  confirmation in the task's Status section.

## Assumptions

- `resolve_github_cidrs()` is called at most once per CLI invocation today
  (per the module header and current `src/index.sh` wiring) — Requirement 2
  depends on this; verify rather than assume blindly, and flag if it no
  longer holds.
- This is purely a visibility/logging improvement; it does not change what
  value ends up in `AI_SANDBOX_GITHUB_CIDRS` for any existing scenario.

## References

- `src/github-ranges.sh` — `resolve_github_cidrs()` (near line 222),
  specifically the live-fetch branch (near line 242) and
  `_github_ranges_write_cache()` (near line 194).
- `src/utils.sh` — `qecho()` (near line 6) and the `QUIET` default/override
  chain (see this project's `CLAUDE.md`: "`qecho` respects `QUIET` — use it
  for informational output").
- `test/unit/github_ranges_resolver_spec.sh` — existing fixture/mock
  conventions (near lines 24-66) and the "stale cache plus successful fetch
  rewrites the cache" test (near line 89) as the closest existing example of
  the code path this task modifies.
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `dFNK`'s original
  text.

## Status

- **Outcome:** succeeded
- **Date:** 2026-09-24
- **Summary:** `resolve_github_cidrs()`'s live-fetch branch now checks
  `_github_ranges_write_cache()`'s return status instead of discarding it
  with `|| true`. On a cache-write failure it emits one `qecho` line naming
  the cache directory, that writes to it are failing, and that the TTL is
  not being honored — then continues exactly as today: the freshly-fetched
  value is still printed and the function still returns 0. No change to
  `_github_ranges_write_cache()` itself, resolution order, or any other
  pass/fail branch's output.
- **Call-site confirmation (Requirement 2 / Validation's last bullet):**
  `resolve_github_cidrs()` (`src/github-ranges.sh`) has exactly one
  production call site, `src/index.sh:798`
  (`AI_SANDBOX_GITHUB_CIDRS="$(resolve_github_cidrs)"`), gated to
  `create`/`start`/`enter`/`up`/`fix-ssh` — matching the module header
  exactly. (`docker/init-firewall.sh`'s `_resolve_github_cidrs()` is a
  distinct, separate sidecar-side function with a different name/contract,
  not a second call site of this function; a test-only call exists in
  `test/integration/github_egress_spec.sh`.) So "once per invocation" is
  in fact "once" in practice, and no persisted "already warned" marker was
  added.
- **Validation:**
  - `make lint` — passed.
  - `make build` (dependencies already installed) — passed.
  - `shellspec test/unit/github_ranges_resolver_spec.sh` — passed, 9
    examples including the new cache-write-failure test.
  - `make test.unit` — passed, 744 examples, 0 failures.
  - Manual check (`QUIET=0`, `XDG_CACHE_HOME` pointed at a path whose
    parent is a plain file so `mkdir -p` fails deterministically): exactly
    one warning line appeared, the resolved value was still printed, and
    the function returned exit status 0.
- **Affected files:** `src/github-ranges.sh`,
  `test/unit/github_ranges_resolver_spec.sh`.
- **Note on the warning's stream:** `qecho()` (`src/utils.sh`) writes to
  stdout, not stderr, and this function's only call site captures its
  stdout via command substitution
  (`AI_SANDBOX_GITHUB_CIDRS="$(resolve_github_cidrs)"`). This is
  pre-existing behavior shared by this function's other `qecho` call (the
  "could not fetch" message a few lines above the one this task adds), not
  something introduced here, and today it is unreachable in practice
  because `create`/`start`/`enter`/`up`/`fix-ssh` always run with
  `QUIET=1` (no CLI flag currently sets `QUIET=0` for those commands — see
  `src/options.sh`'s Phase 5 QUIET default). Flagged for the manager's
  awareness in case a future `--verbose`-style flag ever sets `QUIET=0` for
  these commands, since at that point either `qecho` call's output would
  land inside `AI_SANDBOX_GITHUB_CIDRS` itself.
