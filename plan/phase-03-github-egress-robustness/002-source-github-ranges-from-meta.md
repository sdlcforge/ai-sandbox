# Source GitHub Ranges From Meta

## Purpose and scope

This is the second half of the `vqQr` fix (corroborated by `BC7Q`). Produce the value of `AI_SANDBOX_GITHUB_CIDRS`, the variable contract defined by task 001, host-side in `src/`. It comes from GitHub's own published `https://api.github.com/meta` document (IPv4 entries of the `web`, `api`, and `git` keys only), with a cache and a git-tracked vendored-snapshot fallback. Default GitHub egress then covers GitHub's Azure-fronted endpoints without a hand-maintained CIDR. The design is in `plan/notes/github-egress-design.md`.

No standard Flow skill covers this. Follow the Requirements below.

Files expected to change:
- a new `src/` module, for example `src/github-ranges.sh`, sourced from `src/index.sh`; or a function group in `src/utils.sh` if that fits the file's organization better;
- `src/index.sh` (invocation and export);
- a new vendored snapshot file, for example `docker/github-meta-ipv4.txt`;
- `test/unit/` (a new or existing spec);
- a new `test/integration/github_egress_spec.sh`.

Out of scope: resolving followup `KMrt`, and any Anthropic or other allow-list changes.

## Requirements

1. **Resolver function.** It prints the final `|`-joined list, and prints empty on total failure. It is never fatal. Resolution order:
   1. A fresh cache file under `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/` (for example `github-meta-ipv4.txt`). Fresh means modified within a TTL of about 24h; make the TTL overridable by an env var, which also helps testing. The mtime check must be portable across macOS (BSD `stat`) and Linux. Follow any existing portable-mtime idiom in `src/`, or use `find -mmin`.
   2. A live fetch: `curl -fsS --max-time <short, e.g. 5>` of `https://api.github.com/meta`, parsed with `jq`, taking the IPv4 entries of `.web`, `.api`, and `.git`, deduplicated. On success, atomically rewrite the cache (temp file plus `mv`).
   3. A stale cache, if present.
   4. The vendored snapshot file shipped in the repo, resolved via `PROJECT_ROOT`.

   Never use other meta keys. `actions` (thousands of broad Azure CIDRs) and `importer` are explicitly excluded.
2. **Validation and cap.** Validate every entry from every source as IPv4 or IPv4 CIDR, using the same rules as task 001's in-script validator. Reuse `src/utils.sh`'s existing IPv4/CIDR helpers where they fit. Drop invalid entries.
   - Apply the same entry cap as task 001. A source whose result is empty after validation or over the cap counts as failed, and resolution falls through to the next source.
   - Never write an invalid or oversized fetch result to the cache.
3. **When it runs.** Resolve only for commands that bring the `firewall-init` sidecar up: `create`, `start`, `enter`, `up`, and `fix-ssh` if it recreates. Don't run it for `detail`, `stop`, `delete`, `clean`, `user-exec`, `root-exec`, `attach`, `build`, or `ls`, so that those commands never pay a network call. Export `AI_SANDBOX_GITHUB_CIDRS` before the compose invocation. Place it so that it doesn't touch the `ai-sandbox` service's rendered config. Task 001 wired it onto `firewall-init` only; confirm this. Don't add it to `running_config_matches()` or to any `ai-sandbox`-service label.
4. **Output conventions.** A failed live fetch that falls back is informational, so use `qecho`. It never produces an error exit. Only the case where the vendored snapshot itself is missing or invalid is a warning worth plain `echo ... 1>&2`, since that is a packaging bug.
5. **Vendored snapshot.** Add the snapshot file with one entry per line, generated from the live meta document at implementation time. Put a comment header at the top: the source URL, the date, the included keys, and the exact regeneration one-liner (`curl ... | jq ...`). Teach the parser to skip `#` comment lines. It must include the Azure-fronted `/32`s, for example `172.182.252.133/32` if still published.
6. **No recreate regression.** On an already-running, config-unchanged instance, a bare `start` whose resolved list differs from the previous run's must not recreate the `ai-sandbox` container. Only `firewall-init` reruns, which it does on every `up -d` anyway. Verify this live, for example by editing the cache file between two `start`s and comparing container IDs. `firewall-init` then rebuilds the full ruleset with the new list through the atomic staging/promote path. Confirm the running container's egress picks up the new list.
7. **Tests.**
   - Unit: cover the resolver with stubs for `curl` and the clock/cache (PATH-shimmed `curl`, a temp `XDG_CACHE_HOME`, and a TTL override):
     - fresh cache hit makes no fetch;
     - stale cache plus successful fetch rewrites the cache;
     - fetch failure falls back to the stale cache;
     - no cache plus fetch failure falls back to the vendored snapshot;
     - invalid or oversized fetch output is rejected and not cached;
     - `actions` entries are never included.
   - Integration: `test/integration/github_egress_spec.sh`, using `unique_instance_name`, skippable via `AI_SANDBOX_SKIP_EGRESS_NET`. It creates a default instance and asserts from inside:
     - `curl --resolve github.com:443:<Azure-fronted /32 taken from the active list>` to `https://github.com` returns an HTTP status (not a timeout). This is deterministic regardless of which IP DNS returns.
     - ten sequential plain `curl https://github.com` attempts all succeed.
     - a host outside every allow-list (for example `https://example.org`) is still blocked.

## Validation

- `npm install`, then `make build`, succeed.
- `make lint` passes.
- `make test.unit` passes, including the new resolver examples.
- `test/integration/github_egress_spec.sh` passes live with the staged HOME. `test/integration/network_allow_spec.sh`, `test/integration/allow_egress_spec.sh`, and `test/integration/firewall_handshake_idempotent_start_spec.sh` still pass live.
- The manual Requirement 6 check (container ID unchanged across a list change) is recorded in the report.
- `grep -n 'AI_SANDBOX_GITHUB_CIDRS' src/*.sh docker/*.yaml` shows the export site(s) in `src/` and only the `firewall-init` environment entry in compose.
- `detail`/`stop`/`delete` make no network call. Confirm by code inspection of the gating and, optionally, with a PATH-shimmed `curl` that fails loudly.

## Metadata

architectural_impact: true

## Status

**Outcome: succeeded.** 2026-09-24.

**Implementation.**
- `src/github-ranges.sh` (new): `resolve_github_cidrs()`, the host-side
  resolver. Resolution order per Requirement 1: (1) a fresh cache at
  `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/github-meta-ipv4.txt`, freshness
  determined by a portable epoch-second mtime comparison (`stat -f '%m'`
  BSD/macOS, falling back to `stat -c '%Y'` GNU/Linux -- deliberately not
  `find -mmin`, whose minute granularity would make the TTL override
  (`AI_SANDBOX_GITHUB_META_TTL_SECS`, default 86400) useless for sub-minute
  test TTLs); (2) a `curl -fsS --max-time 5 https://api.github.com/meta` live
  fetch, IPv4-and-IPv6-mixed union of `.web`/`.api`/`.git` only (never
  `.actions`/`.importer`), parsed with `jq`, atomically rewriting the cache
  (temp file + `mv`) on success; (3) a stale cache; (4) the vendored snapshot
  (`docker/github-meta-ipv4.txt`, resolved via `PROJECT_ROOT`). Every source
  is validated by `_github_ranges_validate_source()`: skips blank/`#`-comment
  lines, validates each entry with `_github_ranges_is_valid_entry()` (built
  on `src/utils.sh`'s `is_valid_ipv4_literal()`/`is_valid_ipv4_cidr()` per
  Requirement 2, plus task 001's `/8` floor rejecting `/0`-`/7`), dedupes, and
  treats an empty or over-256-entry (`GITHUB_RANGES_MAX_ENTRIES`, matching
  task 001's cap) result as a failed source that falls through to the next
  one -- an invalid/oversized fetch is therefore never written to the cache.
  `resolve_github_cidrs()` never returns non-zero and prints empty on total
  failure; a failed live fetch is `qecho`'d (informational), while a
  missing/invalid vendored snapshot is a plain `echo ... 1>&2` warning
  (packaging bug), per Requirement 4.
  - **Bash-3.2 correction mid-implementation.** The first draft deduped via
    `local -A seen=()` (an associative array), which is a bash 4+ feature.
    `src/*.sh` runs host-side and this codebase's stated floor is macOS's
    stock bash 3.2 (`CLAUDE.md`, `src/utils.sh`, `src/profiles.sh`,
    `docs/ai-sandbox-profiles-spec.md`) -- confirmed the hard way: a real
    `instances create` under `/bin/bash` (macOS system bash) failed with
    `local: -A: invalid option` and cascading parse errors, while unit tests
    run under Homebrew bash 5 stayed green and hid the bug entirely. Fixed by
    replacing the associative-array dedup with a linear scan over the
    bounded (<=257-element) `out` array, the same "plain array, deliberate
    O(n^2)" precedent `docs/ai-sandbox-profiles-spec.md`'s declared-mounts
    dedup already establishes. Re-verified directly under `/bin/bash`
    (3.2.57) after the fix, both via a bare function call and a live
    `instances create`.
- `docker/github-meta-ipv4.txt` (new): vendored fallback snapshot, one IPv4
  entry per line, header comment with source URL, fetch date (2026-09-24),
  included keys, and the exact regeneration one-liner, per Requirement 5.
  78 entries (the union of `.web`/`.api`/`.git`, well under the 256 cap),
  including the Azure-fronted `172.182.252.133/32` design-note entry.
- `src/index.sh`: `source ./github-ranges.sh` added alongside `./utils.sh`.
  A new phase, gated on `CMD` in `create`/`start`/`enter`/`up`/`fix-ssh`
  (Requirement 3), calls `resolve_github_cidrs()` and exports
  `AI_SANDBOX_GITHUB_CIDRS` (empty string on every other command) before the
  command-dispatch phase, i.e. before every `docker compose` invocation
  including the `up`/other-verb catch-all forwarder and `do_create()`/
  `fix_ssh()` in `src/create.sh`/`src/utils.sh`. `fix-ssh` is included
  unconditionally rather than only "when it recreates": `fix_ssh()`
  unconditionally force-recreates once past its own `ssh_preflight()` gate,
  and that gate runs later than this phase, so there is nothing to
  conditionally predict this early. Confirmed task 001's contract is
  unchanged: `AI_SANDBOX_GITHUB_CIDRS` is not compared in
  `running_config_matches()` and is not an `ai-sandbox`-service label; the
  only compose wiring is the pre-existing `firewall-init` `environment:`
  line from task 001.
- `test/unit/github_ranges_resolver_spec.sh` (new): `Include`s
  `bin/ai-sandbox.sh`, PATH-shims `curl` (a mock-bin script, matching
  Requirement 7's "PATH-shimmed curl" wording and
  `overlay_config_metacopy_verification_spec.sh`'s established mock-bin
  convention) and uses a temp `XDG_CACHE_HOME`/`PROJECT_ROOT` plus the
  `AI_SANDBOX_GITHUB_META_TTL_SECS` override -- 8 examples: fresh cache hit
  makes no fetch; stale cache + successful fetch rewrites the cache; fetch
  failure falls back to the stale cache; no cache + fetch failure falls back
  to the vendored snapshot; invalid fetch output is rejected and not cached;
  oversized (260-entry) fetch output is rejected and not cached; `actions`
  entries are never included; and total failure (fetch fails, vendored
  snapshot itself invalid) prints empty and still exits zero. `jq` is left
  real throughout (already a hard host dependency).
- `test/integration/github_egress_spec.sh` (new): `unique_instance_name`,
  skippable via `AI_SANDBOX_SKIP_EGRESS_NET`, creates one `--mode static`
  default instance (matching task 001's own smoke-test precedent) and
  asserts from inside: a `curl --resolve github.com:443:<ip> https://github.com`
  against an Azure-fronted `/32` reaches github.com regardless of DNS; ten
  sequential plain `curl https://github.com` attempts all succeed; and
  `https://example.org` is still blocked. The Azure-fronted `/32` is not
  hardcoded -- `resolve_active_github_list()` reproduces the exact host-side
  resolution (`source`s `bin/ai-sandbox.sh` with `__SOURCED__=1`, then calls
  `resolve_github_cidrs()` directly) so the probe always targets whichever
  IP this run's actual resolution landed on.

**Validation.**
- `npm install` (no-op, already current) and `make build` succeeded.
- `make lint` passed clean (shellcheck across `src/`, `docker/`, `test/`,
  including the two new files and `src/index.sh`'s edits).
- `make test.unit`: 743 examples, 0 failures (735 pre-existing + 8 new
  resolver examples; no regressions).
- Live, staged HOME (`test/integration/support/stage-home.sh`):
  `test/integration/github_egress_spec.sh` (3 examples, 0 failures),
  `test/integration/network_allow_spec.sh` (8 examples, 0 failures),
  `test/integration/allow_egress_spec.sh` (8 examples, 0 failures),
  `test/integration/firewall_handshake_idempotent_start_spec.sh` (4
  examples, 0 failures) -- 20 total live examples across the three
  pre-existing files plus the new one shown here, all 0 failures (4
  pre-existing, unrelated warnings about unasserted curl-timeout
  stdout/stderr on other files' own "still blocks" examples -- not this
  task's files, not regressions).
- Requirement 6 (no-recreate), verified live end to end, not just by code
  inspection: created a named instance (`instances create ghcheck --mode
  static`), recorded both container IDs, then edited the host cache file
  between two `start`s to change the resolved list twice (floor-only ->
  floor+`203.0.113.5/32`; then floor+`203.0.113.5/32` -> floor+
  `172.182.252.133/32`; then back to floor-only). Across all three `start`s,
  `ai-sandbox-ghcheck`'s container ID (`docker inspect -f '{{.Id}}'`) never
  changed, while `firewall-init`'s container ID changed every time
  (`docker compose up -d` reruns the one-shot sidecar unconditionally, as
  expected). Confirmed the running container's egress actually followed the
  list, not just that firewall-init "succeeded": `docker exec ai-sandbox-
  ghcheck curl --resolve github.com:443:172.182.252.133 https://github.com`
  returned `200` while that entry was in the list, and `curl: (28)
  Connection timed out` once the list was reverted to floor-only (negative
  control) -- ruling out the floor CIDR or some other rule as the actual
  cause of the `200`. Also confirmed via `docker inspect` that
  `firewall-init`'s own `AI_SANDBOX_GITHUB_CIDRS` env value matched the
  edited cache file exactly each time. All debug instances/volumes/cache
  entries were deleted/cleaned up after the check.
- Grep: `grep -n 'AI_SANDBOX_GITHUB_CIDRS' src/*.sh docker/*.yaml` shows the
  export site in `src/index.sh` (plus the `source`/doc-comment references in
  `src/github-ranges.sh`) and exactly the one pre-existing `firewall-init`
  `environment:` line in `docker/docker-compose.yaml` -- no new compose
  wiring was needed or added, since task 001 already landed it.
  `grep -n '140.82.112.0/20' docker/init-firewall.sh` still shows the floor
  (via `GITHUB_FLOOR_CIDR`, unchanged from task 001).
- `detail`/`stop`/`delete` make no network call: confirmed by code
  inspection of the `CMD` gate in `src/index.sh`, and live with a PATH-
  shimmed `curl` that logs every invocation to a file (not stderr, since
  `_github_ranges_fetch_meta()` itself redirects curl's stderr to
  `/dev/null` by design) -- `detail`/`stop`/`delete` against a real instance
  produced zero log entries, while a `start` on the same instance did call
  `curl -fsS --max-time 5 https://api.github.com/meta` (confirmed present in
  the call log), proving the gate discriminates correctly in both
  directions rather than merely "coincidentally not calling curl."

**Incidental `KMrt` coverage confirmed live.** `plan/notes/github-egress-
design.md`'s flagged risk -- the meta `web`/`api`/`git` union includes
`185.199.108.0/22`, the range serving `raw.githubusercontent.com`/
`*.githubassets.com` -- is present in the live-fetched entry set this task's
resolver actually returns (confirmed in the 78-entry live fetch performed
while writing the vendored snapshot, and present in that snapshot itself).
Unlike task 001 (which never wired a production value), this task's
resolver is the first to make that incidental coverage real whenever
`create`/`start`/`enter`/`up`/`fix-ssh` runs. `KMrt`'s own open question --
which subdomains ai-sandbox actually needs -- remains unresolved; this task
does not decide that question, it only reports that the coverage now
exists in practice.

## Assumptions

- Task 001 has landed. `AI_SANDBOX_GITHUB_CIDRS` (`|`-joined IPv4/CIDR list, empty means floor only) is consumed by `docker/init-firewall.sh` and wired onto `firewall-init` only.
- `curl` and `jq` are available on the host. `jq` is already a hard dependency of `src/index.sh`.
- The implementing agent must not use `git stash` (CLAUDE.md).

## References

- `plan/notes/github-egress-design.md`: chosen approach, evidence, excluded keys, and risks, including the incidental `185.199.108.0/22` / `KMrt` coverage the report must call out.
- `plan/phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md`: the variable contract.
- `src/index.sh`: the command-dispatch phases, and where other `AI_SANDBOX_*` firewall inputs such as `AI_SANDBOX_NETWORK_ALLOW` are derived and exported.
- `src/utils.sh`: IPv4/CIDR validation helpers, `qecho`.
- `test/integration/network_allow_spec.sh`: an example egress-probe spec, including the `AI_SANDBOX_SKIP_EGRESS_NET` skip idiom.

## Checkpoint hints

- After the resolver function and its unit tests.
- After the vendored snapshot file is added.
- After `src/index.sh` wiring plus the no-recreate check.
- After the integration spec passes live.
