# Anthropic IP Range Research

## Purpose and scope

Resolves the design question posed by the change request: does Anthropic publish a
stable CIDR/IP range analogous to GitHub's `140.82.112.0/20` (the reason
`docker/init-firewall.sh` allow-lists GitHub by CIDR rather than by resolving a
single hostname), and if so, should `docker/init-firewall.sh`'s Anthropic rule(s)
adopt the same shape instead of continuing single-hostname resolution?

## Findings

1. **DNS resolution (empirical, this session).**
   - `dig +short anthropic.com A` → `160.79.104.10`
   - `dig +short api.anthropic.com A` → `160.79.104.10`
   - No `CNAME` for either host — both resolve directly to an A record, not through
     a third-party CDN edge (contrast: a Cloudflare/Fastly-fronted host would
     typically show a CNAME to the CDN's own domain, and its resolved IP would sit
     inside a shared, multi-tenant CDN range rather than a range dedicated to the
     one organization).

2. **ARIN allocation record (`whois 160.79.104.10`).**
   - `NetRange: 160.79.104.0 - 160.79.111.255` (`CIDR: 160.79.104.0/21`)
   - `NetName: AP-2440`, `NetType: Direct Allocation`
   - `Organization: Anthropic, PBC (AP-2440)`, `RegDate: 2023-09-14`
   - This confirms the resolved IP sits inside a range ARIN has directly allocated
     to Anthropic, PBC — not a shared hosting/CDN provider's range.

3. **Anthropic's own published documentation.**
   `https://platform.claude.com/docs/en/api/ip-addresses` states, verbatim:
   > "Anthropic services use fixed IP addresses for both inbound and outbound
   > connections. You can use these addresses to configure your firewall rules
   > for secure access to the Claude API and Console. These addresses will not
   > change without notice."

   It lists, under **Inbound IP addresses** ("where Anthropic services receive
   incoming connections" — i.e. the addresses a client's outbound firewall rule
   needs to allow):
   - IPv4: `160.79.104.0/23`
   - IPv6: `2607:6bc0::/48`

   `160.79.104.0/23` contains the empirically-resolved `160.79.104.10` for both
   `anthropic.com` and `api.anthropic.com`.

   A separate **Outbound IP addresses** section documents the addresses *Anthropic
   itself* originates from (e.g. MCP connector / web-fetch tool calls) — not
   relevant to this project's firewall, which only needs to allow traffic
   *toward* Anthropic.

## Conclusion feeding into task Requirements

Anthropic's situation is a stronger, more explicit version of GitHub's: GitHub's
CIDR is inferred from testing plus GitHub's own published range for git/web
traffic; Anthropic explicitly documents its inbound range as stable ("will not
change without notice") for exactly this firewall-configuration purpose. The
plan's task adopts `160.79.104.0/23` as a CIDR-based ACCEPT rule, replacing the
existing single-hostname `anthropic.com` resolution, covering both `anthropic.com`
and `api.anthropic.com` without a second per-hostname resolution step. This
durably closes followup `5bMD`'s "untested/coincidental" concern: reachability no
longer depends on which specific IP a hostname happens to resolve to at
container-init time, only on Anthropic's own published, stable range.

IPv6 (`2607:6bc0::/48`) is documented here for completeness but intentionally not
adopted in the paired task — this project's `ip6tables` policy is a deliberate
blanket default-deny with no ACCEPT entries beyond loopback, and IPv6 egress is
not part of the project's supported surface today (see
`docs/architecture.md`'s Rule shape section and
`test/integration/container_spec.sh`'s IPv6 test comments, which note Docker
Desktop's default bridge network has no IPv6 route at all). Adding IPv6 support
is a separate, larger decision out of scope for this change.
