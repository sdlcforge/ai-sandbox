#!/bin/bash
# Egress allow-list + default-deny for the ai-sandbox network namespace. Runs
# only inside the firewall-init sidecar (docker/init-firewall-sidecar.sh),
# which holds CAP_NET_ADMIN and shares ai-sandbox's network namespace.
#
# NEVER-OPEN INVARIANT (plan phase-01 task 003, "close raw-exec boot window"):
# once the sidecar has started, the namespace's filter OUTPUT chain must never
# be in a state that accepts a packet outside the baseline plus the final
# allow-list -- not even for the few milliseconds a flush-then-rebuild would
# take. A raw `docker exec` into ai-sandbox bypasses the launcher entirely, so
# the only defense is for the chain itself never to pass through an open state.
# The mechanism has three parts:
#
#   1. Baseline (`init-firewall.sh --baseline`, which the sidecar runs as its
#      very first action, before it waits for 03-init-firewall's token): one
#      atomic `iptables-restore` commit of loopback ACCEPT, DNS to the
#      configured resolvers, and a logged catch-all DROP (IPv6: loopback plus
#      the catch-all). It is skipped when the namespace already carries the
#      full ruleset (a re-run against a live instance -- `docker compose up -d`
#      restarts this one-shot sidecar on every idempotent `start`/`enter`), so
#      a live session never drops back to baseline-only. Building it needs no
#      DNS lookup.
#   2. Build: every allow-list rule below is appended with ordinary `iptables`
#      calls -- so hostname resolution and the per-rule `|| true` best-effort
#      behavior are exactly what plain `iptables -A` has always done -- but
#      into STAGING chains (${STAGE_OUTPUT} and friends) that nothing jumps to.
#      The live OUTPUT chain (the baseline on a first boot, the previous full
#      ruleset on a re-run) keeps governing traffic, untouched, for the whole
#      build, and it allows DNS to the resolvers, so this script's own lookups
#      keep working.
#   3. Promote: the staged chains are read back (`iptables -S`, which shows
#      each hostname already expanded to one rule per resolved address),
#      renamed to their final names (${STAGE_OUTPUT} -> OUTPUT,
#      ${STAGE_PREFIX}<X> -> AI_SANDBOX_<X>), and committed as the whole filter
#      table in ONE `iptables-restore` call. The image's iptables uses the
#      nf_tables backend, where a restore is a single atomic transaction: the
#      namespace moves straight from the old ruleset to the new one, and a
#      failed restore leaves the old one in place.
#
# If this script aborts at any point (`set -e`), the live table is whatever it
# was before the run -- the baseline or the previous full ruleset -- never
# open. Leftover staging chains from an aborted run are unreferenced (no rule
# jumps to them) and are reset at the start of the next run.
#
# ADDING A FUTURE ALLOW-LIST ENTRY: follow the proxy.golang.org block (section
# 2.5) -- resolve with `getent ahostsv4 ... | awk '{print $1}' | sort -u ||
# true`, then append one rule per address with
#     iptables -A "${STAGE_OUTPUT}" -p tcp -d "<ip>" --dport 443 -j ACCEPT || true
# i.e. exactly the old `iptables -A OUTPUT ...` pattern with the chain name
# swapped for "${STAGE_OUTPUT}". Place it anywhere above section 7. Do NOT
# append to OUTPUT directly: on a live namespace such a rule would land after
# the catch-all DROP (dead), and the promote step replaces OUTPUT wholesale, so
# it would never take effect. A new sub-chain is created as
# "${STAGE_PREFIX}<NAME>" and becomes AI_SANDBOX_<NAME> on promote (see the
# web-search block). If the target host sits behind a shared CDN/anycast edge
# routed by SNI rather than destination IP (Cloudflare, etc.), an
# unconditional per-IP ACCEPT there is a wider grant than it looks -- see the
# registry.npmjs.org block (section 2.6) for that reasoning and its gated
# shape (`_claude_binary_prebaked()`, defined below the other helpers): do not
# assume the proxy.golang.org block is always the right shape to copy.
# EXCEPTION: the GitHub CIDR block (section 2) does not follow this
# per-entry `iptables -A` pattern -- it is the one allow-list block whose
# entry count is externally controlled (AI_SANDBOX_GITHUB_CIDRS, up to
# GITHUB_CIDRS_MAX_ENTRIES) and can reach into the hundreds, so it batches
# its non-floor entries into a single `iptables-restore --noflush` payload
# instead of forking one `iptables -A` per port per entry. See that block's
# own comment for the mechanism and why it is safe. Every other block in
# this file, including any you add, should still follow the `iptables -A`
# pattern above -- this exception does not generalize.
set -euo pipefail  # Exit on error, undefined vars, and pipeline failures
IFS=$'\n\t'        # Stricter word splitting (excludes space to handle filenames safely)

# Upstream resolvers Docker's embedded DNS (127.0.0.11) forwards to, from
# inside this network namespace -- so those queries traverse this namespace's
# filter OUTPUT chain and need an explicit ACCEPT in both the baseline and the
# final ruleset. Coupled to docker/docker-compose.yaml's ai-sandbox `dns:`
# block: if those resolvers ever change, change this list too.
DNS_RESOLVERS=(8.8.8.8 8.8.4.4)

# LOG prefixes. The two FINAL_* prefixes are what init-firewall-sidecar.sh
# (and, via its completion markers, test/integration/container_spec.sh) treat
# as proof that the full ruleset landed. The baseline's prefixes deliberately
# do NOT contain either of those strings, so a namespace holding only the
# baseline can never pass that verification. (--log-prefix is capped at 29
# characters.)
FINAL_LOG_PREFIX_V4='ai-sandbox-egress-DROP: '
FINAL_LOG_PREFIX_V6='ai-sandbox-egress-ipv6-DROP: '
BASELINE_LOG_PREFIX_V4='ai-sandbox-baseline-DROP: '
BASELINE_LOG_PREFIX_V6='ai-sandbox-baseline6-DROP: '

# Staging chains (see the header). Chain names are capped at 28 characters,
# which is why the prefix is short.
STAGE_PREFIX='AIS_STAGE_'
STAGE_OUTPUT="${STAGE_PREFIX}OUTPUT"
STAGE_WEB_SEARCH="${STAGE_PREFIX}WEB_SEARCH"
STAGE_HOST_ACCESS="${STAGE_PREFIX}HOST_ACCESS"

# GitHub range-list floor and cap (see the section 2 rule block and
# _resolve_github_cidrs() below for the full contract).
GITHUB_FLOOR_CIDR='140.82.112.0/20'
GITHUB_CIDRS_MAX_ENTRIES=256

# True when the family's OUTPUT chain already carries the full ruleset's
# catch-all (i.e. this is a re-run against a live, fully-firewalled namespace).
# $1: iptables or ip6tables; $2: that family's FINAL_LOG_PREFIX.
_has_full_ruleset() {
    "$1" -S OUTPUT 2>/dev/null | grep -qF -- "--log-prefix \"$2\""
}

# Commit the baseline for one family in a single atomic restore, unless the
# full ruleset is already live (see the header, part 1). Replacing the whole
# filter table also discards any staging chains an aborted earlier run left
# behind.
_apply_baseline_v4() {
    _has_full_ruleset iptables "${FINAL_LOG_PREFIX_V4}" && return 0
    local resolver
    {
        printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]'
        printf '%s\n' '-A OUTPUT -o lo -j ACCEPT'
        for resolver in "${DNS_RESOLVERS[@]}"; do
            printf -- '-A OUTPUT -d %s/32 -p udp -m udp --dport 53 -j ACCEPT\n' "${resolver}"
            printf -- '-A OUTPUT -d %s/32 -p tcp -m tcp --dport 53 -j ACCEPT\n' "${resolver}"
        done
        printf -- '-A OUTPUT -j LOG --log-prefix "%s" --log-level 4\n' "${BASELINE_LOG_PREFIX_V4}"
        printf '%s\n' '-A OUTPUT -j DROP' 'COMMIT'
    } | iptables-restore
}

_apply_baseline_v6() {
    _has_full_ruleset ip6tables "${FINAL_LOG_PREFIX_V6}" && return 0
    {
        printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]'
        printf '%s\n' '-A OUTPUT -o lo -j ACCEPT'
        printf -- '-A OUTPUT -j LOG --log-prefix "%s" --log-level 4\n' "${BASELINE_LOG_PREFIX_V6}"
        printf '%s\n' '-A OUTPUT -j DROP' 'COMMIT'
    } | ip6tables-restore
}

# Map a staging chain name to its final name.
_final_chain_name() {
    if [ "$1" = "${STAGE_OUTPUT}" ]; then
        printf 'OUTPUT'
    else
        printf 'AI_SANDBOX_%s' "${1#"${STAGE_PREFIX}"}"
    fi
}

# Empty ${STAGE_OUTPUT} (creating it if needed) and delete every other staging
# chain, so this run's build starts from nothing. Only a re-run against a live
# full ruleset, or a run after an aborted one, finds anything to reset. The
# chains are unreferenced from OUTPUT, so none of this touches live traffic.
_reset_staging_chains() {
    local staged chain
    staged="$(iptables -S | sed -n "s/^-N \(${STAGE_PREFIX}[A-Za-z0-9_]*\)\$/\1/p")"
    {
        printf '%s\n' '*filter' ":${STAGE_OUTPUT} - [0:0]"
        while IFS= read -r chain; do
            if [ -n "${chain}" ] && [ "${chain}" != "${STAGE_OUTPUT}" ]; then
                printf ':%s - [0:0]\n' "${chain}"
            fi
        done <<< "${staged}"
        printf '%s\n' 'COMMIT'
    } | iptables-restore --noflush   # --noflush: empties only the chains declared here
    while IFS= read -r chain; do
        if [ -n "${chain}" ] && [ "${chain}" != "${STAGE_OUTPUT}" ]; then
            iptables -X "${chain}"
        fi
    done <<< "${staged}"
}

# Render the staged chains as a complete filter table under their final names
# and commit it atomically (see the header, part 3). `iptables -S` prints rules
# in the same syntax iptables-restore reads, so each staged rule is copied
# verbatim apart from the chain name in `-A <chain>` and a `-j`/`-g` jump
# target. INPUT and FORWARD come out empty with policy ACCEPT, as they always
# have (only OUTPUT is restricted -- see the note after section 7); nothing
# else, Docker included, writes to this namespace's filter table.
_promote_staged_chains() {
    local rules line chain rest table last_output_rule
    rules="$(iptables -S)"
    table="$(
        printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]'
        while IFS= read -r line; do
            case "${line}" in
                "-N ${STAGE_OUTPUT}") ;;
                "-N ${STAGE_PREFIX}"*) printf ':%s - [0:0]\n' "$(_final_chain_name "${line#-N }")" ;;
            esac
        done <<< "${rules}"
        while IFS= read -r line; do
            case "${line}" in
                "-A ${STAGE_PREFIX}"*)
                    chain="${line#-A }"
                    chain="${chain%% *}"
                    rest="${line#"-A ${chain}"}"
                    if [[ "${rest}" =~ ^(.*\ -[jg]\ )(${STAGE_PREFIX}[A-Za-z0-9_]+)(\ .*)?$ ]]; then
                        rest="${BASH_REMATCH[1]}$(_final_chain_name "${BASH_REMATCH[2]}")${BASH_REMATCH[3]}"
                    fi
                    printf -- '-A %s%s\n' "$(_final_chain_name "${chain}")" "${rest}"
                    ;;
            esac
        done <<< "${rules}"
        printf '%s\n' 'COMMIT'
    )"
    # Refuse to commit a table whose OUTPUT chain does not end in the
    # unconditional DROP, so the never-open invariant holds by construction
    # even if the staged chain were somehow incomplete (e.g. a future edit
    # appending after section 7). Aborting here leaves the live table as is.
    last_output_rule="$(grep '^-A OUTPUT ' <<< "${table}" | tail -n1 || true)"
    if [ "${last_output_rule}" != '-A OUTPUT -j DROP' ]; then
        echo "init-firewall.sh: staged OUTPUT chain does not end in the catch-all DROP (last rule: '${last_output_rule}'); refusing to commit" >&2
        return 1
    fi
    printf '%s\n' "${table}" | iptables-restore
}

# Whether the `claude` binary this image pre-bakes at build time
# (docker/Dockerfile.base layer 10) is present at the same path
# docker/rootfs/etc/cont-init.d/05-install-claude itself checks
# (${HOST_HOME}/.bun/bin/claude). Gates the registry.npmjs.org allow-list
# entry below (section 2.6, security-002) -- see that section's comment for
# why the entry must not be unconditional.
#
# The firewall-init sidecar (docker/docker-compose.yaml) runs the exact same
# image tag as ai-sandbox and mounts nothing over ${HOST_HOME}/.bun, so this
# checks the identical image-baked filesystem fact 05-install-claude would
# see -- no extra ENV or compose plumbing is needed to get a build-time
# signal into the sidecar; it already has direct, reliable read access to it
# (confirmed empirically during this task's implementation: two independent
# containers started from the same image tag, with no shared volume over the
# checked path, see the identical baked file -- a basic consequence of
# Docker's layered filesystem model, not something specific to this image).
# HOST_HOME itself is a baked ENV (docker/Dockerfile.base), not a
# runtime-supplied var, so it is present in the sidecar the same way it is in
# ai-sandbox.
#
# Unset/empty HOST_HOME (should never happen, given the above) is treated as
# "binary present" -- i.e. skip the allow-list entry -- so a detection
# failure narrows the egress surface rather than widening it: the whole
# point of gating this entry is to avoid an unconditional ACCEPT to a shared
# Cloudflare edge, so an uncertain signal must fail toward "don't add the
# rule", not toward "add it anyway".
_claude_binary_prebaked() {
    [ -z "${HOST_HOME:-}" ] && return 0
    [ -x "${HOST_HOME}/.bun/bin/claude" ]
}

# Mirrors src/utils.sh's is_octet(): return 0 if $1 is a valid dotted-decimal
# octet (0-255, no leading zero), 1 otherwise. This script cannot source
# src/utils.sh (it runs inside the firewall-init sidecar, a separate
# container invocation with no access to the host checkout -- see this
# task's References), so this is a deliberate, minimal duplicate of just the
# one check _is_valid_github_cidr_entry() below needs; keep it in sync with
# src/utils.sh's is_octet() if that rule ever changes.
_github_is_octet() {
    local octet="$1"
    case "${octet}" in
        ''|*[!0-9]*) return 1 ;;
        0) return 0 ;;
        0*) return 1 ;;
    esac
    [ "${octet}" -le 255 ]
}

# Return 0 if $1 is well-formed enough to add to the GitHub allow-list: a
# dotted-quad IPv4 address (bare, meaning /32) or IPv4 CIDR, every octet
# 0-255 with no leading zero, and -- for a CIDR -- a prefix of /16-/32.
# IPv6 and anything else fails the leading dotted-quad shape check and is
# rejected. /0-/15 are rejected outright as a safety cap against an
# accidental whole-internet (or large-swath-of-the-internet) grant, per this
# task's Requirement 3 -- AI_SANDBOX_GITHUB_CIDRS comes from the host (task
# 002), but this script re-validates every entry anyway, the same
# defense-in-depth stance src/utils.sh's restore_saved_config() takes toward
# persisted labels.
#
# The floor was tightened from /8 to /16 in
# plan/phase-01-github-cidr-hardening/001-tighten-github-cidr-validation-floor.md
# (closing followup l27x): a /8 grants ACCEPT to 16.7M addresses from a
# single list entry, undermining this very safety-cap goal. GitHub's
# currently published api.github.com/meta ranges (docker/github-meta-ipv4.txt,
# the .web/.api/.git union src/github-ranges.sh consumes) never publish
# anything wider than /20 today, so /16 (65,536 addresses) still accepts
# every published range with 16x headroom for GitHub to widen a range in the
# future, while capping worst-case single-entry exposure at 65,536 addresses
# instead of /8's 16.7M -- a ~256x tightening.
_is_valid_github_cidr_entry() {
    local entry="$1" addr prefix
    case "${entry}" in
        */*)
            addr="${entry%%/*}"
            prefix="${entry#*/}"
            [[ "${prefix}" =~ ^[0-9]{1,2}$ ]] || return 1
            [ "${prefix}" -ge 16 ] && [ "${prefix}" -le 32 ] || return 1
            ;;
        *)
            addr="${entry}"
            ;;
    esac
    [[ "${addr}" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
    local -a octets
    IFS='.' read -ra octets <<< "${addr}"
    [ "${#octets[@]}" -eq 4 ] || return 1
    local octet
    for octet in "${octets[@]}"; do
        _github_is_octet "${octet}" || return 1
    done
    return 0
}

# ---------------------------------------------------------------------------
# AI_SANDBOX_GITHUB_CIDRS contract (this is the sidecar-side consumption
# point task 002's host-side resolver builds against -- see this task's
# References and plan/notes/github-egress-design.md for the full design):
#
#   - A '|'-joined list of IPv4 addresses or IPv4 CIDRs, using the same '|'
#     convention as AI_SANDBOX_MARKETPLACES/AI_SANDBOX_NETWORK_ALLOW (see
#     section 6 below).
#   - Empty or unset is valid and means "floor only" -- i.e. today's
#     behavior (the three GITHUB_FLOOR_CIDR rules only). An empty/missing
#     value can therefore never regress below what this script already
#     allow-lists.
#   - Every entry is re-validated here (_is_valid_github_cidr_entry() above)
#     regardless of any validation the host side already did: well-formed
#     dotted-quad IPv4, each octet 0-255, and an optional /16-/32 prefix (a
#     bare address means /32). IPv6 and anything else -- including /0-/15 --
#     is skipped with one `init-firewall.sh:` log line per skipped entry;
#     this script is IPv4-only (ip6tables keeps its own catch-all DROP,
#     section 8 below).
#   - The floor CIDR is always included and is never duplicated even if it
#     also appears (in any prefix-length form covering the same range) in
#     AI_SANDBOX_GITHUB_CIDRS.
#   - The total number of entries applied (floor included) is capped at
#     GITHUB_CIDRS_MAX_ENTRIES; anything past the cap is logged and ignored.
#
# Set (host side, task 002) on the firewall-init service only in
# docker/docker-compose.yaml -- see that file's firewall-init environment:
# block for why it must not also be declared on the ai-sandbox service.
#
# Parse/validate/dedupe logic lives in this function, separated from the
# rule-appending loop (section 2 below) per this task's Requirement 4, so a
# unit spec can Include this script (test/spec_helper.sh sets __SOURCED__
# for exactly this purpose, per test/unit/init_firewall_npm_registry_gate_
# spec.sh's established pattern) and call this function directly, without
# ever invoking iptables. Emits the final entry list, one per line, floor
# included, in AI_SANDBOX_GITHUB_CIDRS's original order (floor first).
_resolve_github_cidrs() {
    printf '%s\n' "${GITHUB_FLOOR_CIDR}"
    [ -n "${AI_SANDBOX_GITHUB_CIDRS:-}" ] || return 0
    local -a entries
    IFS='|' read -ra entries <<< "${AI_SANDBOX_GITHUB_CIDRS}"
    local -A seen=(["${GITHUB_FLOOR_CIDR}"]=1)
    local entry applied_count=1   # floor already emitted and counted
    for entry in "${entries[@]}"; do
        [ -n "${entry}" ] || continue
        if ! _is_valid_github_cidr_entry "${entry}"; then
            echo "init-firewall.sh: AI_SANDBOX_GITHUB_CIDRS entry '${entry}' is not a valid IPv4 address/CIDR (or is IPv6, or narrower than /16); skipping" >&2
            continue
        fi
        if [ -n "${seen["${entry}"]:-}" ]; then
            continue
        fi
        if [ "${applied_count}" -ge "${GITHUB_CIDRS_MAX_ENTRIES}" ]; then
            echo "init-firewall.sh: AI_SANDBOX_GITHUB_CIDRS exceeds the ${GITHUB_CIDRS_MAX_ENTRIES}-entry cap; ignoring '${entry}' and any further entries" >&2
            continue
        fi
        seen["${entry}"]=1
        applied_count=$((applied_count + 1))
        printf '%s\n' "${entry}"
    done
}

# Test hook: when sourced with __SOURCED__ set (test/spec_helper.sh's
# spec_helper_configure(), the same convention src/index.sh establishes),
# return here so a unit spec can `Include` this file to exercise
# _claude_binary_prebaked() (and the other helpers above) in isolation,
# without running any iptables/getent command below. Not exported by
# spec_helper.sh for the same reason src/index.sh's own guard isn't: a real,
# separately-exec'd `init-firewall.sh` invocation must never see it set. A
# no-op in every real invocation, where __SOURCED__ is unset.
${__SOURCED__:+return}

case "${1:-}" in
    '')
        ;;
    --baseline)
        # The sidecar's pre-token-wait call: close the namespace and stop.
        _apply_baseline_v4
        if command -v ip6tables >/dev/null 2>&1; then
            _apply_baseline_v6
        fi
        exit 0
        ;;
    *)
        echo "init-firewall.sh: unknown argument '$1' (usage: init-firewall.sh [--baseline])" >&2
        exit 2
        ;;
esac

# 1. Make sure the namespace is closed before anything else happens (a no-op
# re-commit when the sidecar's --baseline call already did it, and skipped
# when the full ruleset is live), then reset the staging chains. Both
# families are baseline-closed here, independent of whether the caller
# already ran `--baseline` first (today, only init-firewall-sidecar.sh does):
# this is the one place the header's "closed before anything else happens"
# invariant is actually enforced for a full run, so it must not rely on the
# caller's own sequencing. IPv6 is skipped when `ip6tables` itself is
# unavailable, matching the --baseline case arm above. The mangle table is
# flushed as before; it holds no rules of ours and never accepts or drops
# anything, so flushing it opens nothing. The NAT table is deliberately left
# untouched (see note below) -- this script only needs to restrict the filter
# table's OUTPUT chain (see the "only OUTPUT needs restricting" note after
# section 7).
_apply_baseline_v4
if command -v ip6tables > /dev/null 2>&1; then _apply_baseline_v6; fi
_reset_staging_chains
iptables -t mangle -F                  # Flush all rules in the mangle table
iptables -t mangle -X                  # Delete all user-defined chains in mangle table
ipset destroy allowed-domains 2>/dev/null || true  # Destroy existing allowed-domains ipset if it exists

# NAT table: earlier revisions of this script also flushed `-t nat` (to
# reset Docker's embedded-DNS DNAT/SNAT rules on 127.0.0.11, then tried to
# restore just the captured rule lines matching "127.0.0.11"). That restore
# was broken: it captured the `-A ... -j DOCKER_OUTPUT`/`DOCKER_POSTROUTING`
# rule lines but not the `:DOCKER_OUTPUT`/`:DOCKER_POSTROUTING` chain
# declarations those rules jump to (those lines don't contain "127.0.0.11"),
# so once `-t nat -X` deleted the custom chains, restoring the rules alone
# failed silently (swallowed by `|| true`) -- permanently breaking DNS
# resolution for the rest of the container's life, since nothing else
# re-creates Docker's embedded-DNS redirect. This went unnoticed because the
# missing CAP_NET_ADMIN capability (root cause 1) always made every iptables
# call in this script fail before ever reaching this far. Since this
# script's job is the filter table's OUTPUT chain (egress allow-list), not
# NAT, the fix is simply to never touch `-t nat` here and leave Docker's own
# DNS plumbing alone.

# 2. Allow connections to github.com and all subdomains
#
# github.com itself is allow-listed by CIDR (140.82.112.0/20, GitHub's
# long-published, stable range for git/web -- every IP observed for
# github.com during implementation-time testing fell inside it), not by
# resolving the hostname to a single IP. github.com sits behind DNS
# round-robin across a pool of backend IPs with markedly uneven weighting
# (one backend answered only 1 of 60 test queries) -- a single
# `iptables -d github.com` snapshot only allow-lists whichever IP happened
# to answer at container-init time, so most later connections land on a
# different IP and get dropped under default-deny (empirically observed
# failure rates from ~15% up to ~83% across repeated single- and
# many-query-snapshot trials during implementation). The CIDR is
# deterministic and needs no DNS lookup at rule-insertion time at all. This
# floor is unconditional and is never removed or gated -- see
# GITHUB_FLOOR_CIDR above.
iptables -A "${STAGE_OUTPUT}" -p tcp -d "${GITHUB_FLOOR_CIDR}" --dport 22 -j ACCEPT     # Allow SSH to github.com (git push/pull)
iptables -A "${STAGE_OUTPUT}" -p tcp -d "${GITHUB_FLOOR_CIDR}" --dport 443 -j ACCEPT    # Allow HTTPS to github.com
iptables -A "${STAGE_OUTPUT}" -p tcp -d "${GITHUB_FLOOR_CIDR}" --dport 80 -j ACCEPT     # Allow HTTP to github.com
#
# The single /20 above is not GitHub's whole published range (followup vqQr,
# corroborated by BC7Q): `dig +short github.com A` observed a second,
# Azure-fronted /32 (172.182.252.133) outside it in roughly a quarter of
# lookups at planning time, and GitHub's own https://api.github.com/meta
# document lists several dozen such /32s alongside four GitHub-owned CIDRs.
# A per-boot hostname resolution (the pattern the proxy.golang.org/
# registry.npmjs.org blocks below use) was rejected for GitHub specifically,
# for the same round-robin reason the paragraph above already documents: a
# single DNS answer only ever carries one address, so a per-boot snapshot
# would just relocate the ~15-83% miss rate rather than fix it. Instead, the
# additional entries are supplied host-side (task 002's resolver, run where
# there is no firewall in the way) and passed in as a literal list, so no
# DNS lookup is needed here either -- see the AI_SANDBOX_GITHUB_CIDRS
# contract and _resolve_github_cidrs() above, and
# plan/notes/github-egress-design.md for the full evidence and rejected
# options. Every distinct, validated, non-floor entry gets the same three
# port rules as the floor above; _resolve_github_cidrs() already applied the
# entry cap and floor-dedup, so this block just consumes its output. No
# `|| true` needed on the iptables/iptables-restore calls: like the floor and
# Anthropic rules above, every entry here is a literal IP/CIDR that already
# passed strict validation, never a hostname lookup that can fail to resolve.
#
# PERFORMANCE (followup 6xcX): unlike every other block in this file (see the
# header's "ADDING A FUTURE ALLOW-LIST ENTRY" exception note), the non-floor
# entries here are applied via a single batched `iptables-restore --noflush`
# payload instead of a per-entry `iptables -A` loop. This is the one
# allow-list block whose entry count is externally controlled
# (AI_SANDBOX_GITHUB_CIDRS) and capped at GITHUB_CIDRS_MAX_ENTRIES (up to 255
# non-floor entries, task 002) -- a per-entry loop would fork up to ~765
# separate iptables subprocesses (3 ports x 255 entries) on every
# firewall-init boot, and this sidecar reruns on every idempotent
# start/enter/create/up/fix-ssh, not just create. The payload:
#   - Declares `*filter` and `COMMIT` but, deliberately, NO
#     `:${STAGE_OUTPUT} - [0:0]` chain-declaration line -- per
#     _reset_staging_chains()'s own comment above, declaring a chain under
#     `--noflush` empties just that chain, which would wipe the floor's three
#     rules already appended to ${STAGE_OUTPUT} immediately above this block.
#     Omitting the declaration line and using `--noflush` means this restore
#     call only appends the `-A` lines it carries; everything already in
#     ${STAGE_OUTPUT} (the floor) and everything appended to it afterward
#     (section 2.5 onward) is untouched.
#   - Is skipped entirely when there are no non-floor entries (the common
#     case today, until AI_SANDBOX_GITHUB_CIDRS is populated by default) --
#     avoiding an unnecessary subprocess call rather than invoking
#     iptables-restore with a payload that carries zero `-A` lines.
#   - Does not change _promote_staged_chains() (near line 169): that
#     function's final commit reads the *live* rule state back via
#     `iptables -S`, which is agnostic to whether a rule was appended via
#     plain `-A` or via `iptables-restore` -- both leave an identical `-A`
#     line in that readback. Verified empirically as part of this task (see
#     this task's Status section).
declare -a _github_non_floor_cidrs=()
while IFS= read -r _github_cidr; do
    [ "${_github_cidr}" = "${GITHUB_FLOOR_CIDR}" ] && continue
    _github_non_floor_cidrs+=("${_github_cidr}")
done < <(_resolve_github_cidrs)
if [ "${#_github_non_floor_cidrs[@]}" -gt 0 ]; then
    {
        printf '%s\n' '*filter'
        for _github_cidr in "${_github_non_floor_cidrs[@]}"; do
            printf -- '-A %s -p tcp -d %s --dport 22 -j ACCEPT\n'  "${STAGE_OUTPUT}" "${_github_cidr}"   # Allow SSH to GitHub-published range
            printf -- '-A %s -p tcp -d %s --dport 443 -j ACCEPT\n' "${STAGE_OUTPUT}" "${_github_cidr}"   # Allow HTTPS to GitHub-published range
            printf -- '-A %s -p tcp -d %s --dport 80 -j ACCEPT\n'  "${STAGE_OUTPUT}" "${_github_cidr}"   # Allow HTTP to GitHub-published range
        done
        printf '%s\n' 'COMMIT'
    } | iptables-restore --noflush
fi
unset _github_non_floor_cidrs
#
# This block previously also carried leading-dot entries (`.github.com`,
# `.githubusercontent.com`, `.githubassets.com`, `.anthropic.com`) intended to
# mean "and all subdomains", plus bare `githubusercontent.com` and
# `githubassets.com` entries. All eight were dead on arrival: plain
# `iptables -d` has no wildcard syntax, so a leading-dot entry tries to
# resolve the literal string ".github.com" (not a valid hostname, never
# resolves), and `githubusercontent.com`/`githubassets.com` have no DNS record
# of their own -- only their subdomains (e.g. raw.githubusercontent.com,
# github.githubassets.com) do. They were `|| true` best-effort no-ops
# granting zero actual egress, so they have been removed outright rather than
# left in place.
#
# RESOLVED (followups ciX4/KMrt, plan/phase-01-github-cidr-hardening task 006):
# whether ai-sandbox's traffic actually needs real subdomain/wildcard coverage
# for github's web/asset domains is no longer an open question -- investigated
# and closed as "no action needed", not left stale. GitHub's own published
# `https://api.github.com/meta` document already lists `185.199.108.0/22`
# under its `.web` key, and this range is *already* part of the entry set
# `_resolve_github_cidrs()` above applies whenever `AI_SANDBOX_GITHUB_CIDRS`
# resolution succeeds (live fetch or the vendored `docker/github-meta-ipv4.txt`
# fallback both carry it) -- no code change was needed. Re-verified at this
# task's implementation time (2026-09-24): `dig +short A` for
# raw.githubusercontent.com, github.githubassets.com,
# objects.githubusercontent.com, and avatars.githubusercontent.com all
# resolved exclusively inside the `185.199.108.0-185.199.111.255` block, and
# RIPE whois for that block (`inetnum: 185.199.108.0 - 185.199.111.255`,
# `netname: US-GITHUB-20170413`, `org: GitHub, Inc.`) confirms it is GitHub's
# own dedicated allocation, not a shared CDN edge -- unlike the
# registry.npmjs.org/Cloudflare situation above (section 2.6), so that
# gating rationale does not transfer here and no capability gate is needed.
# Independently, an empirical check of the actual in-container consumer --
# `docker/rootfs/etc/cont-init.d/10-plugin-setup`'s `claude plugins
# marketplace add`/`install` calls, the one place this project's own code
# invokes third-party (Anthropic product) marketplace/plugin machinery under
# this firewall -- found no traffic to any GitHub web/asset subdomain at all:
# a real `ai-sandbox` instance was booted with a GitHub-hosted marketplace
# (`https://github.com/anthropics/claude-plugins-official`) under the live
# default-deny firewall, and `marketplace add`, `marketplace update`, `plugin
# update`, and a fresh `plugin install` (confirmed to land real plugin file
# content, not a metadata stub) were exercised while polling in-container
# `ss -tn` output. Every observed connection landed on either
# `140.82.112.0/20` (the existing GitHub floor) or `160.79.104.0/23`
# (Anthropic's own API range) -- never on `185.199.108.0/22` or any other
# unlisted host -- so the marketplace/plugin machinery does not appear to need
# github.githubassets.com/raw.githubusercontent.com-style hosts directly; it
# reaches GitHub only via ordinary git/web endpoints already inside the floor.
# (Watching for logged `DROP`s via `dmesg`, this codebase's other established
# empirical method, was attempted first but proved unusable in this specific
# Docker-Desktop-for-macOS environment: even a deliberately-blocked
# `curl https://1.1.1.1` -- confirmed blocked by its own connection timeout --
# produced no visible kernel log line from a privileged sibling container
# sharing the same VM kernel, so absence of a DROP line there cannot be used
# as evidence one way or the other; the `ss -tn` connection-polling method
# above was used instead and is the one this finding actually rests on.)
# `src/tool-versions.sh`'s `raw.githubusercontent.com` fetches
# (`resolve_and_download_tools()`) are a separate, unrelated case: they run
# host-side during image build, before any container or its firewall exists,
# so they were never subject to this allow-list in the first place. See
# docs/architecture.md's "GitHub's range list" subsection for the
# reader-facing version of this finding.
#
# anthropic.com and api.anthropic.com are allow-listed by CIDR
# (160.79.104.0/23), the same rule shape as GitHub above, for an
# independent reason: Anthropic's own published documentation
# (https://platform.claude.com/docs/en/api/ip-addresses) lists this range
# under "Inbound IP addresses" and states "these addresses will not change
# without notice" -- a stable, dedicated range confirmed via ARIN whois
# (`whois 160.79.104.10`) as a direct allocation to Anthropic, PBC (NetName
# AP-2440), not a shared CDN/hosting range. A single CIDR rule here covers
# both anthropic.com and api.anthropic.com (both currently resolve inside
# this /23) without a second per-hostname resolution step, so reachability
# no longer depends on which specific IP either hostname happens to resolve
# to at container-init time. No `|| true` needed: a literal CIDR, unlike a
# hostname lookup, never fails to parse.
iptables -A "${STAGE_OUTPUT}" -p tcp -d 160.79.104.0/23 --dport 443 -j ACCEPT    # Allow HTTPS to anthropic.com/api.anthropic.com

# 2.5. proxy.golang.org (Go module proxy)
#
# Unlike github.com/anthropic.com above, this entry is resolved per-boot via
# `getent ahostsv4` rather than hardcoded as a CIDR: Google does not publish
# a narrow, dedicated, stable CIDR for proxy.golang.org specifically the way
# GitHub/Anthropic do for their own endpoints -- Google's own published
# network ranges (e.g. Google Cloud's netblocks) are broad, shared-service
# ranges spanning far more than this one host, and hardcoding one of those on
# a guess would be exactly the CIDR-breadth risk class flagged by open
# followup eDtU. A per-boot hostname resolution is an accepted tradeoff here
# (unlike github.com, which needed the CIDR specifically because a
# single-IP DNS snapshot was empirically unreliable against its
# heavily-weighted round-robin pool). proxy.golang.org sits behind Google
# infra that can plausibly exhibit that same multi-IP behavior, so -- unlike
# the single-IP snapshot this block used to take -- every distinct IPv4
# address `getent` returns is allow-listed below, not just the first.
#
# `getent ahostsv4`, not `getent hosts`: confirmed empirically (same finding
# as the host-access capability block further down in this file) that this
# image's `getent hosts proxy.golang.org` returns only an IPv6 address, even
# though the host also has an IPv4 (A) record -- `getent ahostsv4` returns
# the IPv4 address this IPv4-only firewall script (`iptables`, not
# `ip6tables`) actually needs.
#
# Unconditional, not capability-gated: this host is a fixed part of the
# platform's own default provisioning path (the `11-flow-tools-provision`
# cont-init.d stage, which runs whenever the `flow` plugin is enabled, not
# behind any capability flag), not a per-user/per-profile opt-in -- so its
# allow-list entry does not require one either. That stage's `make
# build.mcp` -> `go build` dependency resolution needs this reachable on a
# cold Go module cache (see plan/overview.md's investigation finding 4).
#
# `sort -u`, not `head -n1`: ahostsv4 repeats each IP once per socket type
# (STREAM/DGRAM/RAW); `sort -u` collapses that down to the distinct resolved
# IPs so a multi-IP hostname doesn't get triplicate identical ACCEPT rules --
# same rationale as the --allow-egress hostname-resolution block below.
#
# `|| true` on both the resolution and each resulting iptables call: under
# this file's `set -euo pipefail`, an unguarded `getent` failure would be the
# pipeline's only non-zero stage and would abort the whole script (same
# hazard the host-access/--allow-egress blocks below document). A resolution
# failure here must not abort container startup -- it just means finding 4's
# original warn-and-continue caveat (the `web-search` capability opt-in)
# still applies for that boot.
#
# This block is the template for a new allow-list entry (see the header's
# "ADDING A FUTURE ALLOW-LIST ENTRY"): rules go to "${STAGE_OUTPUT}", never
# straight to OUTPUT.
_proxy_golang_org_resolved="$(getent ahostsv4 proxy.golang.org 2>/dev/null | awk '{print $1}' | sort -u || true)"
if [ -z "${_proxy_golang_org_resolved}" ]; then
    echo "init-firewall.sh: proxy.golang.org did not resolve; skipping"
else
    while IFS= read -r _proxy_golang_org_ip; do
        iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_proxy_golang_org_ip}" --dport 443 -j ACCEPT || true   # Allow HTTPS to proxy.golang.org
    done <<< "${_proxy_golang_org_resolved}"
fi

# 2.6. registry.npmjs.org (npm registry, followup AK1Z, gated per
# security-002)
#
# Consumer: docker/rootfs/etc/cont-init.d/05-install-claude's runtime
# fallback. That script installs claude at build time (Dockerfile.base layer
# 9) for images that pre-bake it, but if the claude binary is ever missing
# from a running container it falls back to
# `bun install -g @anthropic-ai/claude-code` as the host user. Under
# default-deny that fallback used to fail silently (caught and logged as a
# non-fatal warning by 05-install-claude, per its own fail-soft contract) --
# this entry makes it actually succeed instead.
#
# Verified empirically (see AK1Z task 001's Status section for the method and
# raw evidence): running the real fallback command -- clean bun cache, HOME
# set the way 05-install-claude sets it -- under `strace -f -e trace=connect`
# shows every connection lands on an address `getent ahostsv4
# registry.npmjs.org` also resolves; no other host is contacted. Neither a
# `bunfig.toml` nor an `.npmrc` is present in the image or the mirrored home
# to redirect the registry, and the install pulls no platform-specific
# optional dependency or postinstall download from a separate host, so
# registry.npmjs.org is the only host this entry needs to allow-list.
#
# GATED on the pre-baked claude binary's absence (security-002), NOT
# unconditional like proxy.golang.org above. Task 001 originally added this
# entry unconditionally, following the proxy.golang.org precedent, but a
# follow-up boundary-gate security review (finding security-002, major)
# found that precedent doesn't transfer here: every address
# registry.npmjs.org resolves to sits behind Cloudflare's shared anycast edge
# (104.16.0.0/13), and Cloudflare routes HTTPS by SNI/Host header, not by
# destination IP. A per-IP ACCEPT rule to a shared Cloudflare edge address is
# therefore not scoped to registry.npmjs.org traffic specifically -- it is
# effectively an ACCEPT for *any* hostname an attacker can get Cloudflare to
# proxy from that same edge (including one on a free Cloudflare account), for
# the whole container lifetime. That residual is worth accepting only when
# the fallback this entry exists to serve can actually run -- and on every
# image built from the current docker/Dockerfile.base, layer 10 already
# pre-installs claude at build time, so 05-install-claude's fallback is a
# no-op and this entry would otherwise widen every sandbox's default egress
# surface to serve a code path that normally never executes. Gating on
# _claude_binary_prebaked() (defined above, near the other helpers) --
# checking the identical build-time-baked path 05-install-claude itself
# checks -- closes that gap: the entry is added only when the fallback it
# serves is actually reachable. See docs/architecture.md's "Rule shape"
# paragraph for the reader-facing version of this rationale.
#
# Still resolved per-boot via `getent ahostsv4`, not hardcoded as a CIDR, on
# the (now-gated) path where it is added: unlike github.com/anthropic.com
# above, registry.npmjs.org has no narrow, dedicated, stable CIDR of its own
# to pin, and hardcoding a slice of a broad, shared-service CDN range would
# be exactly the CIDR-breadth risk the proxy.golang.org block above (and
# followup eDtU) rejects -- independent of, and in addition to, the
# SNI-fronting reasoning above for why the entry is gated at all. `ahostsv4`,
# not `getent hosts`: confirmed empirically (same finding as the
# proxy.golang.org and host-access blocks) that this image's `getent hosts
# registry.npmjs.org` returns only an IPv6 address, even though the host also
# has IPv4 (A) records.
#
# One-shot resolution caveat: like proxy.golang.org, this address list is
# resolved once, here, at container-init time, on a boot where the entry is
# added at all. A Cloudflare IP rotation after boot is not covered until the
# container is recreated.
#
# `sort -u`, not `head -n1`: ahostsv4 repeats each IP once per socket type
# (STREAM/DGRAM/RAW); `sort -u` collapses that down to the distinct resolved
# IPs so a multi-IP hostname doesn't get duplicate ACCEPT rules -- same
# rationale as the proxy.golang.org block above. `|| true` on both the
# resolution and each resulting iptables call: same `set -euo pipefail`
# hazard the proxy.golang.org block documents -- a resolution failure here
# must not abort container startup; 05-install-claude's own fallback is
# already best-effort (warn-and-continue) when claude can't be installed.
if _claude_binary_prebaked; then
    echo "init-firewall.sh: claude binary pre-baked at ${HOST_HOME:-<unset>}/.bun/bin/claude; 05-install-claude's bun-install fallback is unreachable, skipping registry.npmjs.org allow-list entry (security-002)"
else
    _registry_npmjs_org_resolved="$(getent ahostsv4 registry.npmjs.org 2>/dev/null | awk '{print $1}' | sort -u || true)"
    if [ -z "${_registry_npmjs_org_resolved}" ]; then
        echo "init-firewall.sh: registry.npmjs.org did not resolve; skipping"
    else
        while IFS= read -r _registry_npmjs_org_ip; do
            iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_registry_npmjs_org_ip}" --dport 443 -j ACCEPT || true   # Allow HTTPS to registry.npmjs.org
        done <<< "${_registry_npmjs_org_resolved}"
    fi
fi

# 3. Loopback -- required for any process talking to itself/other local
# services over lo. This blanket loopback ACCEPT already covers the claude-mem
# MCP server on 127.0.0.1:37777 (an earlier revision had a separate rule for
# that single destination; it was a strict subset of this one, so it has been
# folded in here) as well as any other localhost-bound tooling. Docker's
# embedded-DNS redirect (127.0.0.11) also rides loopback and is permitted here.
iptables -A "${STAGE_OUTPUT}" -o lo -j ACCEPT             # Allow all outbound loopback traffic

# 4. DNS resolution -- allow UDP/TCP 53 to the resolvers docker-compose.yaml's
# `dns:` block configures (DNS_RESOLVERS, near the top of this file, which the
# baseline uses too -- one list for both). Loopback (section 3) and these DNS
# rules are also the whole IPv4 baseline (see the header, part 1): the minimum
# that keeps this script's own `getent`/`-d <hostname>` lookups working, since
# Docker's embedded resolver forwards upstream from inside this namespace.
for resolver in "${DNS_RESOLVERS[@]}"; do
    iptables -A "${STAGE_OUTPUT}" -p udp -d "${resolver}" --dport 53 -j ACCEPT   # Allow DNS (UDP) to ${resolver}
    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${resolver}" --dport 53 -j ACCEPT   # Allow DNS (TCP, for large responses) to ${resolver}
done

# 5. docker capability (docker-compose.proxy.yaml, enabled via --profile
# docker): the docker-socket-proxy sidecar is itself outbound traffic from
# this container's netns and needs an explicit rule under default-deny.
# Presence is inferred from DOCKER_HOST, which docker-compose.proxy.yaml sets
# only when the proxy overlay is in play -- the same "DOCKER_HOST doubles as
# a runtime detector" idiom already used in src/utils.sh's start_shell(). No
# other capability-state signal reaches the container at init time yet (see
# plan/phase-02-network-capabilities/001-*.md for AI_SANDBOX_CAPABILITIES,
# which generalizes this for the other network capabilities). This sidecar
# is a single Compose-managed container (not a round-robin/anycast service
# like github.com above), so a single resolution is sufficient and reliable.
if [ -n "${DOCKER_HOST:-}" ]; then
    docker_proxy_host="${DOCKER_HOST#tcp://}"
    docker_proxy_host="${docker_proxy_host%%:*}"
    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${docker_proxy_host}" --dport 2375 -j ACCEPT   # Allow HTTP to the docker-socket-proxy sidecar
fi

# 6. Marketplace hosts and profile `network.allow` entries -- both are
# computed on the host by src/index.sh (AI_SANDBOX_MARKETPLACES from
# --add-marketplace / profile `marketplaces:`, AI_SANDBOX_NETWORK_ALLOW from
# profile `network.allow:`) and passed through as container env vars by
# docker/docker-compose.yaml's environment: block. Both use the same '|'-join
# convention as the rest of the codebase (see AI_SANDBOX_MARKETPLACES in
# src/index.sh); split with the same `IFS='|' read -ra` idiom src/utils.sh's
# restore_saved_config() already uses for the same kind of value. Both
# default to port 443 -- see docs/ai-sandbox-profiles-spec.md's `network`
# field reference for the rationale (network.allow's example host is an
# HTTPS API; marketplace refs are validated elsewhere to be https:// or
# file://). Unlike the GitHub/Anthropic rules above (both CIDR-based, no
# DNS lookup involved), these entries are still one-time-resolution,
# best-effort (`|| true`): a hostname that doesn't currently resolve fails
# outright rather than aborting the whole script.
if [ -n "${AI_SANDBOX_MARKETPLACES:-}" ]; then
    IFS='|' read -ra _marketplace_entries <<< "${AI_SANDBOX_MARKETPLACES}"
    for _mp_entry in "${_marketplace_entries[@]}"; do
        case "${_mp_entry}" in
            file://*)
                continue    # No network component -- local path, nothing to allow-list.
                ;;
            https://*)
                _mp_host="${_mp_entry#https://}"
                _mp_host="${_mp_host%%/*}"
                if [ -n "${_mp_host}" ]; then
                    iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_mp_host}" --dport 443 -j ACCEPT || true   # Allow HTTPS to marketplace host
                fi
                ;;
            *)
                # profile-installer.js already rejects any scheme other than
                # https:// or file:// at composition time; this is defensive.
                continue
                ;;
        esac
    done
fi

if [ -n "${AI_SANDBOX_NETWORK_ALLOW:-}" ]; then
    IFS='|' read -ra _network_allow_entries <<< "${AI_SANDBOX_NETWORK_ALLOW}"
    for _na_entry in "${_network_allow_entries[@]}"; do
        # `iptables -d` accepts a bare hostname or a CIDR natively -- no extra
        # parsing/branching needed to distinguish the profiles-spec's
        # `10.0.0.0/8`-style CIDR example from a plain hostname like
        # `api.example.com`; both get the same port-443-only rule.
        iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_na_entry}" --dport 443 -j ACCEPT || true   # Allow HTTPS to network.allow entry
    done
fi

# -----------------------------------------------------------------------------
# Further capability/profile/CLI-driven dynamic rules are appended here by
# later init-firewall.sh revisions -- see
# plan/phase-02-network-capabilities/001-*.md
# -----------------------------------------------------------------------------

# 6.5. Capability-driven dynamic rules. AI_SANDBOX_CAPABILITIES (set by
# docker/docker-compose.yaml from the host's PROFILE_CAPABILITIES -- see
# src/index.sh and plan/notes/investigation-findings.md) is a space-separated
# list of the resolved profile's capability names. Each recognized
# network-capability token gets its rule block appended here, before the
# default-deny block below. A plain `case` inside a `for`-loop over the
# space-separated list is whole-token iteration, not substring matching, so
# it already satisfies the whole-token matching discipline
# src/plugin-conflicts.sh establishes elsewhere in this codebase (path-
# component/argv-token match, not substring) -- no regex-based matcher is
# needed here.
# This file's global `IFS=$'\n\t'` (top of file) excludes space, so plain
# `for _cap in ${AI_SANDBOX_CAPABILITIES:-}` would treat a multi-capability
# value (e.g. "web-search host-access") as a single token and silently match
# no `case` pattern. Split explicitly with the same command-scoped
# `IFS=' ' read -ra` idiom the marketplace/network.allow blocks above use for
# their '|'-delimited values, so this loop doesn't depend on the file-wide IFS.
IFS=' ' read -ra _capability_entries <<< "${AI_SANDBOX_CAPABILITIES:-}"

# Stale-marker guard (phase-01-review-fixes/002): the host-access-unresolved
# marker (written by the host-access case arm below, on the shared
# firewall-handshake volume that persists across container delete/recreate --
# see AI_SANDBOX_FIREWALL_MARKER_DIR's comment further down) is otherwise
# only ever cleared from inside that same case arm's own resolution-success
# branch. If a container is later recreated WITHOUT host-access in its
# capability set (e.g. switching profiles), that case arm never runs at all,
# so a marker left over from an earlier boot would survive indefinitely and
# src/status.sh's _status_gather_host_access() would keep reporting a false
# "host-access did not resolve" warning even though host-access is no longer
# active. Clear it here, unconditionally and independent of the
# per-capability dispatch loop below, whenever host-access is absent from
# this boot's capability list -- making the marker track "host-access is
# currently active AND currently unresolved" rather than "host-access was
# ever unresolved at some point in this volume's history". Best-effort
# (`|| true`), matching this whole script's fail-soft posture for marker I/O
# elsewhere (e.g. the host-access case arm's own `rm -f ... || true` below).
_host_access_requested=false
for _cap in "${_capability_entries[@]}"; do
    if [ "${_cap}" = "host-access" ]; then
        _host_access_requested=true
        break
    fi
done
if [ "${_host_access_requested}" = false ]; then
    rm -f "${AI_SANDBOX_FIREWALL_MARKER_DIR:-/var/lib/ai-sandbox-firewall}/host-access-unresolved" 2>/dev/null || true
fi

for _cap in "${_capability_entries[@]}"; do
    case "${_cap}" in
        web-search)
            # "Any non-private (public) IPv4 destination on port 443."
            # Dedicated chain: RETURN (skip this chain's own ACCEPT, fall
            # back to OUTPUT's later rules -- ultimately the default-deny
            # LOG/DROP below) for each RFC-reserved/private/IANA
            # special-purpose range, then ACCEPT tcp/443 for everything
            # else. The jump rule below is
            # the actual gate -- it only exists when web-search is active --
            # so the chain's own internal logic stays unconditional. Built
            # as the staging chain ${STAGE_WEB_SEARCH}; the promote step
            # (section 7) renames it, and the jump to it, to
            # AI_SANDBOX_WEB_SEARCH. host-access below works the same way.
            iptables -N "${STAGE_WEB_SEARCH}"
            iptables -A "${STAGE_WEB_SEARCH}" -d 10.0.0.0/8 -j RETURN        # RFC 1918
            iptables -A "${STAGE_WEB_SEARCH}" -d 172.16.0.0/12 -j RETURN     # RFC 1918
            iptables -A "${STAGE_WEB_SEARCH}" -d 192.168.0.0/16 -j RETURN    # RFC 1918
            iptables -A "${STAGE_WEB_SEARCH}" -d 127.0.0.0/8 -j RETURN       # loopback (already allowed via -o lo above; excluded here too for this chain's own correctness)
            iptables -A "${STAGE_WEB_SEARCH}" -d 169.254.0.0/16 -j RETURN    # link-local
            iptables -A "${STAGE_WEB_SEARCH}" -d 100.64.0.0/10 -j RETURN     # CGNAT
            iptables -A "${STAGE_WEB_SEARCH}" -d 224.0.0.0/4 -j RETURN       # multicast
            iptables -A "${STAGE_WEB_SEARCH}" -d 240.0.0.0/4 -j RETURN       # reserved
            iptables -A "${STAGE_WEB_SEARCH}" -d 0.0.0.0/8 -j RETURN         # "this network"
            iptables -A "${STAGE_WEB_SEARCH}" -d 192.0.0.0/24 -j RETURN     # IETF protocol assignments
            iptables -A "${STAGE_WEB_SEARCH}" -d 192.0.2.0/24 -j RETURN     # TEST-NET-1
            iptables -A "${STAGE_WEB_SEARCH}" -d 198.51.100.0/24 -j RETURN  # TEST-NET-2
            iptables -A "${STAGE_WEB_SEARCH}" -d 203.0.113.0/24 -j RETURN   # TEST-NET-3
            iptables -A "${STAGE_WEB_SEARCH}" -d 198.18.0.0/15 -j RETURN    # benchmarking
            iptables -A "${STAGE_WEB_SEARCH}" -d 192.88.99.0/24 -j RETURN   # deprecated 6to4 relay anycast
            iptables -A "${STAGE_WEB_SEARCH}" -p tcp --dport 443 -j ACCEPT   # Everything else: public IPv4 HTTPS
            iptables -A "${STAGE_OUTPUT}" -p tcp --dport 443 -j "${STAGE_WEB_SEARCH}"   # Gate: only wired in when web-search is active
            ;;
        host-access)
            # Allow egress to any TCP endpoint currently bound/listening on
            # the host system, reached via host.docker.internal (already
            # resolvable to the host gateway per docker-compose.yaml's
            # extra_hosts: host.docker.internal:host-gateway entry).
            # AI_SANDBOX_HOST_LISTEN_PORTS (space-separated, set by
            # src/index.sh's host-side `lsof -iTCP -sTCP:LISTEN` enumeration,
            # macOS-only -- see plan/phase-02-network-capabilities/003-*.md
            # for the documented Linux gap) is a snapshot taken once at
            # container-start time: a host service started after the
            # container is already running is not covered until the
            # container is recreated. TCP only, matching this whole script's
            # scope.
            #
            # `getent hosts host.docker.internal` (the naive/obvious choice)
            # was tried and confirmed *wrong* here: on both Alpine (musl) and
            # Ubuntu (glibc) test images, Docker Desktop's extra_hosts entry
            # resolves via `getent hosts` to host.docker.internal's IPv6
            # address only (an fdxx:... ULA), never the IPv4 one -- even
            # though /etc/hosts carries both records. Since this whole
            # firewall script is IPv4-only (`iptables`, not `ip6tables`, per
            # the codebase-wide convention -- see the IPv6 default-deny block
            # at the end of this file), an `iptables -d <that-IPv6-address>`
            # rule would either error or silently never match any IPv4
            # traffic, leaving host-access non-functional. `getent ahostsv4`
            # was confirmed (same two test images) to return the IPv4 address
            # host.docker.internal actually needs.
            # `|| true` on the tail of this pipeline is required, not
            # decorative: under `set -euo pipefail` (top of this file), a
            # `getent` resolution failure (e.g. host.docker.internal
            # transiently unresolvable) is the pipeline's only non-zero
            # stage -- awk/head both succeed trivially on empty input -- so
            # without `|| true` here the assignment's own exit status would
            # abort this whole script before the `else` branch below ever
            # got a chance to run. Same best-effort posture as every other
            # hostname-resolution call in this script (GitHub/marketplace/
            # network.allow blocks above).
            _host_access_ip="$(getent ahostsv4 host.docker.internal 2>/dev/null | awk '{print $1}' | head -n1 || true)"
            # Durable operator-visible signal (phase-01/004-host-access-visibility)
            # for this capability's own resolution-failure fail-soft path below,
            # distinct from AI_SANDBOX_FIREWALL_MARKER_DIR's existing
            # applied/applied-ipv6 handshake markers (init-firewall-sidecar.sh):
            # this marker records *this specific* capability's resolve-vs-skip
            # outcome, not the firewall-init handshake's overall completion.
            # This script (docker/init-firewall.sh) only ever runs inside the
            # firewall-init sidecar -- see docker/docker-compose.yaml's
            # firewall-init service (network_mode: service:ai-sandbox, the
            # firewall-handshake volume, AI_SANDBOX_FIREWALL_MARKER_DIR) and
            # init-firewall-sidecar.sh's invocation of
            # /usr/local/bin/init-firewall.sh below its token wait -- so the
            # marker directory is already mounted and writable by the time
            # this branch runs (the sidecar's own mkdir -p/chmod 700 happen
            # before it invokes this script). No coordination with the
            # sidecar script is needed; this script writes the marker
            # directly.
            _host_access_marker_dir="${AI_SANDBOX_FIREWALL_MARKER_DIR:-/var/lib/ai-sandbox-firewall}"
            _host_access_marker="${_host_access_marker_dir}/host-access-unresolved"
            if [ -n "${_host_access_ip}" ]; then
                # Clear any stale marker from a previous container lifecycle
                # now that resolution has succeeded, so the marker's mere
                # presence is an accurate *current*-state signal rather than a
                # leftover from an earlier failed boot. Best-effort (`|| true`)
                # -- matching this whole capability's fail-soft posture --
                # so a transient permission/mount hiccup here can never abort
                # firewall application.
                rm -f "${_host_access_marker}" 2>/dev/null || true

                # Dedicated chain, mirroring web-search's shape: the chain's
                # own ACCEPT rules are unconditional (one per listening
                # port); the OUTPUT jump rule below is the actual gate and
                # only exists when host-access is active. Scoping the jump
                # to -d "${_host_access_ip}" keeps this capability from
                # granting anything beyond the host gateway, regardless of
                # what other capabilities/rules are active.
                iptables -N "${STAGE_HOST_ACCESS}"
                # Same file-wide-IFS hazard as the capability-dispatch loop
                # above: a real host almost always has 2+ listening ports, so
                # a multi-token AI_SANDBOX_HOST_LISTEN_PORTS is the common
                # case, not an edge case. Without an explicit split, the
                # whole value would land in `--dport` as one malformed
                # argument and iptables would reject the call -- and unlike
                # every hostname-resolution call above, this one has no
                # `|| true` to fall back on, so that failure would abort the
                # whole script under `set -e` before the default-deny block
                # below ever runs. Split with the same command-scoped
                # `IFS=' ' read -ra` idiom used above.
                IFS=' ' read -ra _host_listen_ports <<< "${AI_SANDBOX_HOST_LISTEN_PORTS:-}"
                for _port in "${_host_listen_ports[@]}"; do
                    iptables -A "${STAGE_HOST_ACCESS}" -p tcp -d "${_host_access_ip}" --dport "${_port}" -j ACCEPT
                done
                iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_host_access_ip}" -j "${STAGE_HOST_ACCESS}"   # Gate: only wired in when host-access is active
            else
                # host.docker.internal failed to resolve to an IPv4 address --
                # nothing to allow-list. Best-effort, matching this script's
                # existing `|| true` posture for hostnames that don't
                # currently resolve (see the GitHub/marketplace/network.allow
                # blocks above): log and continue rather than aborting the
                # whole script under `set -e`.
                echo "init-firewall.sh: host-access capability active but host.docker.internal did not resolve to an IPv4 address; skipping"
                # Durable marker (phase-01/004-host-access-visibility): the
                # stderr line above only reaches whoever happens to be
                # watching container-init logs at the moment it prints --
                # make the fail-soft skip discoverable after the fact too, via
                # `ai-sandbox detail`/status (src/status.sh's
                # _status_gather_host_access(), which reads this file with
                # `docker exec`, unaffected by the very egress firewall this
                # script builds since it runs host-side against the
                # container's process namespace, not through its network
                # stack). Best-effort end to end (`mkdir -p ... || true`,
                # `|| true` on the write): this is a visibility aid layered on
                # top of the fail-soft contract, never a reason to abort
                # container startup on its own.
                mkdir -p "${_host_access_marker_dir}" 2>/dev/null || true
                printf '%s host-access: host.docker.internal did not resolve to an IPv4 address; host-access allow-list not applied\n' \
                    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "${_host_access_marker}" 2>/dev/null || true
            fi
            ;;
        lan-access)
            # "Allow egress to any IP address and port on the host's LAN
            # (local subnet)." AI_SANDBOX_LAN_CIDR is computed host-side
            # (src/index.sh -> src/utils.sh's compute_lan_cidr(), via macOS's
            # `route get default` + `ipconfig`) and is empty when detection
            # failed (no default route, VPN-only interface, unrecognized
            # netmask, non-macOS host) -- fail-soft by design (see
            # plan/phase-02-network-capabilities/005-*.md Requirement 1), so
            # an empty value here means "no rule to add", not an error.
            # Unlike host-access, this rule targets the CIDR directly (real
            # LAN IPs are routable from the container through Docker
            # Desktop's VM/NAT layer the same way general internet egress
            # already is) rather than host.docker.internal -- see
            # plan/notes/investigation-findings.md's "host.docker.internal is
            # already wired..." section for why the two capabilities need
            # different routing. TCP only (no UDP -- consistent with the rest
            # of this script), all ports (no --dport), per the change
            # request's literal "any IP address and port on the host's LAN";
            # UDP-based LAN use cases (e.g. mDNS/local discovery) are
            # explicitly out of scope for V1.
            if [ -n "${AI_SANDBOX_LAN_CIDR:-}" ]; then
                iptables -A "${STAGE_OUTPUT}" -p tcp -d "${AI_SANDBOX_LAN_CIDR}" -j ACCEPT   # Allow all TCP to the host's LAN CIDR
            fi
            ;;
        *)
            # Unrecognized token (or a capability with no network-runtime
            # effect, e.g. docker/chromium) -- nothing to do here.
            ;;
    esac
done

# 6.6. --allow-egress CLI-driven dynamic rules
# (plan/phase-03-allow-egress-flag/002-wire-allow-egress-into-firewall.md).
# AI_SANDBOX_ALLOW_EGRESS is '|'-joined by src/index.sh from CLI_ALLOW_EGRESS
# (repeatable --allow-egress <host-or-ip-or-cidr>:<port>), the same join
# convention as AI_SANDBOX_MARKETPLACES/AI_SANDBOX_NETWORK_ALLOW above; split
# with the same command-scoped `IFS='|' read -ra` idiom those blocks use, so
# this loop doesn't depend on the file-wide IFS either.
#
# Each entry's host-part/port-part shape was already validated syntactically
# at CLI-parse time (src/options.sh's --allow-egress parser calls
# src/utils.sh's is_valid_egress_host()/is_valid_egress_port() directly) --
# this block
# does the semantic resolution: an IPv4-literal/CIDR host-part needs none: it
# is emitted directly. A hostname host-part is resolved here, via
# `getent ahostsv4`, rather than left for `iptables -d <hostname>` to resolve
# internally, because resolution must use the same DNS resolver the
# container's traffic will actually use (the 8.8.8.8/8.8.4.4 resolvers
# docker-compose.yaml's `dns:` block configures) -- resolving with a
# different resolver (e.g. one with split-horizon DNS) could silently
# allow-list the wrong IP(s) for what the container will actually connect to.
# `ahostsv4`, not the plain `getent hosts` this task doc's Requirement 2
# names: confirmed empirically during this task's manual validation (Status
# notes), matching the host-access capability's identical finding directly
# above, that `getent hosts` returns IPv6-only results for ordinary dual-
# stack hostnames on this image (e.g. example.com, registry.npmjs.org) even
# though they also have A records -- this script is IPv4-only (`iptables`,
# not `ip6tables`), so that would make the whole hostname-resolution path
# silently non-functional. `ahostsv4` still satisfies Requirement 2's actual
# rationale (same resolver the container's traffic uses); it just restricts
# results to the address family this script can act on.
#
# Resolution happens once, here, at container-init time: if a name's DNS
# answer changes afterward (DNS rebinding, or the operator's own
# infrastructure changing), the allow-listed IP(s) go stale until the
# container is recreated. The GitHub/Anthropic rules above no longer share
# this exposure -- both are CIDR-based now, with no DNS lookup at all -- but
# this is not a new gap for the hostname-resolution rules that remain (e.g.
# network.allow/marketplace, --allow-egress hostnames; see
# plan/notes/investigation-findings.md), and not solved here (see
# plan/overview.md's "Assumptions and flagged items", item 2).
if [ -n "${AI_SANDBOX_ALLOW_EGRESS:-}" ]; then
    IFS='|' read -ra _ae_entries <<< "${AI_SANDBOX_ALLOW_EGRESS}"
    for _ae_entry in "${_ae_entries[@]}"; do
        _ae_host="${_ae_entry%%:*}"
        _ae_port="${_ae_entry##*:}"
        # IPv4 literal or CIDR host-parts are digits/dots (optionally
        # followed by "/<prefix>") only; a hostname host-part can never take
        # that shape (src/utils.sh's is_valid_egress_host() already rejects
        # any dotted-quad-shaped string that isn't a valid IPv4 literal, so a
        # hostname reaching this script never collides with this check).
        if [[ "${_ae_host}" == */* ]] || [[ "${_ae_host}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
            # IPv4 literal or CIDR -- no resolution needed.
            iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_ae_host}" --dport "${_ae_port}" -j ACCEPT || true   # Allow --allow-egress IP/CIDR entry
        else
            # Hostname -- resolve via getent ahostsv4 (see rationale above).
            # ahostsv4 repeats each IP once per socket type (STREAM/DGRAM/
            # RAW); `sort -u` collapses that down to the distinct resolved
            # IPs so a multi-IP hostname doesn't get triplicate identical
            # ACCEPT rules. `|| true` on the pipeline guards the same
            # set -euo pipefail hazard the host-access capability's getent
            # call above documents: a resolution failure would otherwise be
            # the pipeline's only non-zero stage and abort this whole
            # script. A malformed/unreachable --allow-egress name must not
            # prevent the container from starting -- log a warning and skip
            # it instead.
            #
            # `--` end-of-options marker (followup sakY): src/utils.sh's
            # is_valid_egress_hostname() (^[A-Za-z0-9.-]+$) allows a host-part
            # beginning with '-' (e.g. a crafted "--dport"), so ${_ae_host}
            # can't be assumed option-free by the time it reaches this getent
            # call. Without `--`, glibc getent treats such a value as an
            # unrecognized option and errors out before ever treating it as a
            # hostname argument (confirmed on this project's ubuntu:latest
            # base image: glibc 2.43's getent supports `--` and, with it
            # present, resolves the rest of argv as positional arguments
            # only, so "--dport" is looked up literally as a hostname instead
            # of being parsed as an option) -- already fails closed either way
            # (the `|| true`-guarded pipeline below just logs and skips a
            # resolution failure), but `--` makes that fail-closed behavior
            # driven by "hostname didn't resolve" rather than by an
            # unrecognized-option error that happens to also fail closed.
            # Fixed here (getent call site) rather than in
            # is_valid_egress_hostname() itself: that function lives in
            # src/utils.sh, is shared with --add-host validation
            # (is_valid_add_host_spec()), and a leading '-' is not inherently
            # invalid in a hostname label per se -- this single-line, `--`-
            # only change is the narrower, lower-risk fix and keeps the
            # change scoped to this getent call site.
            _ae_resolved="$(getent ahostsv4 -- "${_ae_host}" 2>/dev/null | awk '{print $1}' | sort -u || true)"
            if [ -z "${_ae_resolved}" ]; then
                echo "init-firewall.sh: --allow-egress hostname '${_ae_host}' did not resolve; skipping"
                continue
            fi
            while IFS= read -r _ae_ip; do
                iptables -A "${STAGE_OUTPUT}" -p tcp -d "${_ae_ip}" --dport "${_ae_port}" -j ACCEPT || true   # Allow --allow-egress resolved IP
            done <<< "${_ae_resolved}"
        fi
    done
fi

# 7. Default-deny: log then drop everything else that didn't match an ACCEPT
# rule above, then promote the staged chains into the live table in one
# atomic commit (see the header, part 3).
#
# The catch-all is kept as explicit LOG + DROP rules rather than an
# `iptables -P OUTPUT DROP` policy: a policy cannot log, and the explicit
# `ai-sandbox-egress-DROP: ` LOG rule is what init-firewall-sidecar.sh (and,
# through its completion marker, test/integration/container_spec.sh) checks as
# proof that the full ruleset landed. Idempotency no longer depends on that
# choice (an earlier revision flushed OUTPUT with `-F` and relied on the
# catch-all being ordinary rules so the flush reopened the chain for the
# re-run's own DNS lookups): nothing in this script flushes the live OUTPUT
# chain any more. A re-run builds under the still-live previous ruleset, and a
# first boot builds under the baseline, and both allow DNS to the resolvers.
#
# These two rules must stay the LAST appends to ${STAGE_OUTPUT}: every ACCEPT
# above has to precede them. New allow-list entries therefore go anywhere
# above this section (see the header's "ADDING A FUTURE ALLOW-LIST ENTRY").
iptables -A "${STAGE_OUTPUT}" -j LOG --log-prefix "${FINAL_LOG_PREFIX_V4}" --log-level 4   # Log every otherwise-unmatched OUTPUT packet
iptables -A "${STAGE_OUTPUT}" -j DROP                                                     # Deny everything not explicitly allowed above
_promote_staged_chains

# Only OUTPUT is restricted here -- INPUT/FORWARD are left at their default
# ACCEPT policy. Return traffic on already-established outbound connections
# isn't gated by the OUTPUT default-deny either way, so this doesn't weaken
# the egress restriction.

# 8. IPv6 default-deny (security-003). The IPv4 policy above establishes
# defense-in-depth against the container's actual attack surface, but the
# `iptables` apt package (docker/Dockerfile.base) installs `ip6tables`
# alongside it, left at its default ACCEPT policy with no rules of its own --
# so any IPv6 route to the internet would bypass every rule above entirely.
# This block mirrors the IPv4 policy's *shape* (loopback, final LOG+DROP
# catch-all) but deliberately does NOT mirror its ACCEPT rules:
#   - No IPv6 DNS resolver ACCEPT: docker-compose.yaml's `dns:` block
#     configures only IPv4 resolvers (8.8.8.8/8.8.4.4), so DNS already works
#     end-to-end over IPv4 and nothing in this container needs to resolve
#     over IPv6.
#   - No IPv6 ACCEPT for GitHub/Anthropic/marketplace/network.allow hosts:
#     none of those are confirmed IPv6-reachable, and this project is
#     macOS/Docker-Desktop-focused (IPv6 egress is not part of its supported
#     surface today).
# The simplest, most defensible default is therefore IPv6 fully blocked --
# loopback plus a catch-all DROP, nothing else -- rather than standing up a
# second allow-list to maintain for an address family nothing here depends
# on. If a host or capability later needs verified IPv6 reachability, add
# its ACCEPT rule in this block explicitly rather than loosening the
# default.
#
# Guarded on `command -v ip6tables`: some hosts/images may not ship
# ip6tables at all, in which case IPv6 is moot -- nothing is listening for
# it -- and a *missing* binary must not fail this script or block container
# startup. Once inside this block, though, no call is wrapped in `|| true`:
# if ip6tables IS present but a call fails outright (e.g. IPv6 disabled at
# the host kernel level), that failure propagates via `set -e` and aborts
# the whole script -- matching Task 002's fail-loud posture for the IPv4
# path (a present-but-broken ip6tables must surface loudly, not be silently
# swallowed).
#
# Like IPv4, the IPv6 table is never flushed in place: it has no allow-list to
# build, so the whole final table is committed in one atomic
# `ip6tables-restore` call. Before that commit the table holds the sidecar's
# IPv6 baseline (identical in effect: loopback plus a catch-all DROP) on a
# first boot, or the previous full ruleset on a re-run.
if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -t mangle -F          # Flush all rules in the mangle table (IPv6)
    ip6tables -t mangle -X          # Delete all user-defined chains in mangle table (IPv6)

    # The --log-prefix string is asserted on by the firewall-init sidecar
    # (docker/init-firewall-sidecar.sh) before it will signal completion, and
    # transitively by test/integration/container_spec.sh's IPv6 assertion via
    # the sidecar's completion marker -- see init-firewall-sidecar.sh for why
    # the check has to live there rather than in-container.
    {
        printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]'
        printf '%s\n' '-A OUTPUT -o lo -j ACCEPT'                                              # Allow all outbound loopback traffic (IPv6)
        printf -- '-A OUTPUT -j LOG --log-prefix "%s" --log-level 4\n' "${FINAL_LOG_PREFIX_V6}"  # Log every otherwise-unmatched IPv6 OUTPUT packet
        printf '%s\n' '-A OUTPUT -j DROP'                                                      # Deny everything not explicitly allowed above (IPv6)
        printf '%s\n' 'COMMIT'
    } | ip6tables-restore
else
    echo "init-firewall.sh: ip6tables not found; skipping IPv6 default-deny (IPv6 egress is moot without it)"
fi
