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
