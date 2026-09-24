# GitHub Egress Design

## Purpose and scope

This note records the design decision for followup `vqQr` (corroborated by `BC7Q`): `github.com` resolves outside the single hardcoded `140.82.112.0/20` allow-list CIDR in `docker/init-firewall.sh`. It covers the evidence gathered at planning time (2026-09-23), the options considered, and the chosen approach that the phase-03 tasks implement.

## Evidence

- **The current rule.** `docker/init-firewall.sh` section 2 (around lines 290-306) ACCEPTs TCP 22, 443, and 80 to `140.82.112.0/20` only. Its own comment explains why this is a CIDR and not a hostname rule: `github.com` is DNS round-robin with markedly uneven weighting, and a per-boot `iptables -d github.com` snapshot failed 15-83% of the time during the original implementation.
- **Observed DNS behavior.** Five `dig +short github.com A` lookups from the planning host returned one A record each: `140.82.116.3` four times and `172.182.252.133` once. That's roughly the ~25% out-of-range rate BC7Q reported, and it confirms that each answer carries a single address. A per-boot `getent ahostsv4 github.com` would allow-list whichever single address answered at boot, and later connections would land elsewhere. This is the same failure the current comment documents.
- **GitHub's published ranges.** `https://api.github.com/meta` (fetched 2026-09-23) lists `172.182.252.133/32` explicitly in both its `web` and `git` arrays. The IPv4 portion of `web`/`api`/`git` is:
  - four GitHub-owned CIDRs shared by all three keys: `192.30.252.0/22`, `185.199.108.0/22`, `140.82.112.0/20`, and `143.55.64.0/20`;
  - several dozen GitHub-specific Azure-fronted `/32`s: `20.x`, `4.x`, `172.182.252.x`, and `48.x`.

  About 38 IPv4 entries are in `web`, 24 in `api`, and 58 in `git`, with heavy overlap. The `actions` key (~5,900 broad Azure CIDRs) and `importer` (AWS/Azure) must not be used. Those are shared cloud ranges, not GitHub-specific endpoints.

## Options considered

1. **Resolve `github.com` per boot, as with `network.allow` entries.** This is the followup's own recommendation. Rejected: it reintroduces the documented round-robin failure mode, because each DNS answer carries a single address. It's infeasible for GitHub specifically, which the planning brief explicitly allowed for.
2. **Widen the static CIDR by hand.** Rejected. Azure-fronted `/32`s can't be covered by any reasonable CIDR widening, and a hand-maintained list goes stale silently.
3. **Vendored snapshot of meta `web`+`api`+`git` IPv4.** Deterministic and needs no network at start time, but still goes stale as GitHub adds endpoints.
4. **The sidecar fetches `api.github.com/meta` at firewall-init time.** Rejected. The sidecar builds rules while only the baseline chain (DNS plus loopback) is live, so the fetch itself would need a temporary allow rule, which violates the never-open invariant in the script's header.
5. **Chosen: a host-side, cached meta fetch with a vendored-snapshot fallback, passed to the sidecar through an environment variable.**

## Chosen approach

- **Source of truth.** GitHub's own published `meta` document, IPv4 entries only, from the union of the `web`, `api`, and `git` keys. No other keys.
- **Host-side resolution.** A new function in `src/` produces the list and runs on the host, where there is no firewall. It is invoked only for commands that bring the firewall-init sidecar up. It tries, in order:
  1. a fresh cache under `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/` (TTL on the order of 24h);
  2. a short-timeout `curl` of `https://api.github.com/meta`, which refreshes the cache on success;
  3. a stale cache;
  4. a git-tracked vendored snapshot file in the repo.

  Every entry must pass strict IPv4-CIDR validation, with a sane cap on the entry count. A failed or oversized fetch never blocks `start`/`create`; the chain simply falls through to the next source.
- **Transport to the sidecar.** A `|`-joined environment variable, `AI_SANDBOX_GITHUB_CIDRS`, set **only** on the `firewall-init` service in `docker/docker-compose.yaml` and never on the `ai-sandbox` service. On the `ai-sandbox` service, a change in the list would alter that service's Compose config-hash and silently recreate the user's container, the exact `9bYu` bug class. `firewall-init` is a one-shot sidecar that `up -d` reruns on every start anyway, so refreshing its environment is harmless.
- **Firewall consumption.** `docker/init-firewall.sh` section 2 applies TCP 22/443/80 ACCEPT rules to `STAGE_OUTPUT` for every entry, following the existing "ADDING A FUTURE ALLOW-LIST ENTRY" staging-chain contract. It re-validates every entry in-script and skips invalid ones with a log line. It always keeps `140.82.112.0/20` as an unconditional floor, so an empty or missing variable can never regress below today's behavior.

## Scope notes and risks

- **Incidental coverage for `KMrt`.** The meta `web`/`api`/`git` sets include `185.199.108.0/22`, the GitHub-owned range that serves `raw.githubusercontent.com` / `*.githubassets.com`. Adopting the published set therefore incidentally opens those hosts on 443/80. This is a trivial byproduct rather than a scope expansion, but it does **not** resolve `KMrt`'s open question of which subdomains ai-sandbox actually needs. Task reports should state that coverage explicitly so the manager can decide whether to update `KMrt`.
- **Egress widening.** The allow-list grows from one `/20` to four GitHub-owned CIDRs plus GitHub-specific `/32`s, all attributed to GitHub by GitHub's own published document. This is a deliberate, bounded widening of default egress. It should be called out in the phase-review security lens and in `docs/architecture.md`.
- **Host network call.** The live fetch adds a host-side network call on cache miss, so it needs a short timeout, has to be silent on failure apart from a `qecho`-level note, and must never be fatal.
