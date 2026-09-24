# shellcheck shell=bash

# ---------------------------------------------------------------------------
# Host-side resolver for AI_SANDBOX_GITHUB_CIDRS (task
# phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md).
#
# Sibling task 001 defined and landed the contract this module builds
# against: docker/init-firewall.sh's _resolve_github_cidrs() consumes a
# '|'-joined list of IPv4 addresses/CIDRs from AI_SANDBOX_GITHUB_CIDRS,
# re-validates every entry itself (defense in depth), always keeps
# 140.82.112.0/20 as an unconditional floor, and is wired onto the
# firewall-init sidecar's environment: block only -- never onto the
# ai-sandbox service, which would otherwise change that service's Compose
# config-hash and silently recreate the user's container on every list
# change (the 9bYu bug class; see docker/docker-compose.yaml's firewall-init
# environment: block and plan/notes/github-egress-design.md).
#
# This module produces the *value* of that variable, host-side, where there
# is no firewall in the way (see plan/notes/github-egress-design.md's
# "Chosen approach" -- fetching from inside the firewall-init sidecar itself
# was rejected because the sidecar only ever runs with the DNS/loopback-only
# baseline chain live, and opening a temporary allow rule just for this
# fetch would violate docker/init-firewall.sh's own never-open invariant).
#
# resolve_github_cidrs() is the only entry point src/index.sh calls. It never
# fails (always prints something, even if empty) and never raises an error
# exit -- a network hiccup fetching GitHub's own published ranges must never
# block `create`/`start`/`enter`/`up`/`fix-ssh`. Resolution order, each
# falling through to the next on failure (defined as: the source produced no
# valid entries, or more than GITHUB_RANGES_MAX_ENTRIES valid entries):
#   1. A fresh host-side cache file (mtime within AI_SANDBOX_GITHUB_META_TTL_SECS,
#      default ~24h).
#   2. A short-timeout live fetch of https://api.github.com/meta (IPv4
#      entries of the .web/.api/.git keys ONLY -- .actions, ~5,900 broad
#      Azure CIDRs, and .importer, shared AWS/Azure ranges, are neither
#      GitHub-specific nor safe to allow-list, and must never be used).
#      Success atomically rewrites the cache.
#   3. A stale cache file, if one exists.
#   4. The git-tracked vendored snapshot shipped at
#      docker/github-meta-ipv4.txt (resolved via PROJECT_ROOT), regenerated
#      from the same live document at implementation time.
#
# Depends on src/utils.sh's is_valid_ipv4_literal()/is_valid_ipv4_cidr()
# (already sourced by src/index.sh ahead of this file) and qecho(). Not
# re-sourced here -- this file follows the same "index.sh owns source order"
# convention every other src/*.sh module in this project already follows.
# ---------------------------------------------------------------------------

# Entry cap -- deliberately ONE LESS than docker/init-firewall.sh's
# GITHUB_CIDRS_MAX_ENTRIES=256 (task 001), not equal to it: the sidecar's
# _resolve_github_cidrs() always adds one more entry on top of whatever this
# module returns (the unconditional floor CIDR, pre-counted into its own
# applied_count), so a host-resolved list validating to exactly this many
# entries plus the floor lands exactly at, never past, GITHUB_CIDRS_MAX_ENTRIES
# on the sidecar side. A source (cache/fetch/snapshot) that validates to more
# than this many distinct entries is treated as failed here too, per this
# task's Requirement 2, rather than silently truncating and forwarding a
# still-oversized-relative-to-intent list to the sidecar.
GITHUB_RANGES_MAX_ENTRIES=255

# Default cache TTL in seconds (~24h). Overridable via
# AI_SANDBOX_GITHUB_META_TTL_SECS (see resolve_github_cidrs() below) -- both
# for an operator who wants a shorter/longer refresh cadence and, more
# importantly, so unit tests can force an immediate "stale" or "fresh"
# outcome without waiting a day or faking the clock.
GITHUB_RANGES_DEFAULT_TTL_SECS=86400

# Cache file basename, written under "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/"
# -- the same directory src/index.sh's TOOL_CACHE_DIR already mkdir -p's for
# other host-side tool caches. Computed independently below (not read from
# TOOL_CACHE_DIR) so this resolver -- and its unit tests -- work correctly
# even when called before that phase runs, or in isolation with only
# XDG_CACHE_HOME/HOME set.
GITHUB_RANGES_CACHE_BASENAME='github-meta-ipv4.txt'

# Return 0 if $1 is a valid GitHub-range entry: a bare IPv4 literal (an
# implicit /32) or an IPv4 CIDR with a prefix of /16-/32, 1 otherwise. Mirrors
# docker/init-firewall.sh's _is_valid_github_cidr_entry() (task 001) --
# same /16 floor, rejecting /0-/15 as a safety cap against an accidental
# whole/large-swath-of-the-internet grant. See that function's comment block
# for the full rationale behind tightening the floor from /8 to /16
# (plan/phase-01-github-cidr-hardening/001-tighten-github-cidr-validation-floor.md,
# closing followup l27x) -- not duplicated here verbatim, but both
# validators must stay consistent on the chosen /16 value. Built on
# src/utils.sh's existing is_valid_ipv4_literal()/is_valid_ipv4_cidr()
# (Requirement 2: "reuse src/utils.sh's existing IPv4/CIDR helpers where
# they fit") rather than duplicating octet-level validation a second time.
# init-firewall.sh can't do the same because it never has access to a
# host-side src/utils.sh source (it runs inside a separate sidecar
# container); this module has no such constraint, since it runs host-side
# in the same process as src/utils.sh.
function _github_ranges_is_valid_entry() {
    local entry="$1" prefix
    case "${entry}" in
        */*)
            is_valid_ipv4_cidr "${entry}" || return 1
            prefix="${entry##*/}"
            [ "${prefix}" -ge 16 ] || return 1
            ;;
        *)
            is_valid_ipv4_literal "${entry}" || return 1
            ;;
    esac
    return 0
}

# Read one entry per line from stdin (blank lines and '#'-prefixed comment
# lines skipped -- Requirement 5's "teach the parser to skip # comment
# lines", applied uniformly to every source rather than only the vendored
# snapshot, since it costs nothing extra and lets an operator hand-annotate
# a cache file too), validate each with _github_ranges_is_valid_entry()
# above, and dedupe while preserving first-seen order. Prints the resulting
# list, one entry per line, and returns 0 -- UNLESS the result is empty or
# exceeds GITHUB_RANGES_MAX_ENTRIES, in which case nothing is printed and
# the function returns 1 (Requirement 2: "a source whose result is empty
# after validation or over the cap counts as failed, and resolution falls
# through to the next source").
#
# Dedup is a linear scan over the (bounded, <=GITHUB_RANGES_MAX_ENTRIES + 1)
# `out` array rather than an associative-array membership test: this file
# runs host-side, where CLAUDE.md/src/utils.sh's existing macOS-stock-
# bash-3.2 floor applies (unlike docker/init-firewall.sh's own
# _resolve_github_cidrs(), which runs inside the Linux sidecar's modern bash
# and can use `local -A`) -- bash 3.2 has no associative arrays at all.
# docs/ai-sandbox-profiles-spec.md's declared-mounts dedup check establishes
# the same "bounded entry count -> plain array, linear scan, deliberate
# O(n^2)" precedent this function follows.
function _github_ranges_validate_source() {
    local line seen already
    local -a out=()
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        case "${line}" in
            ''|'#'*) continue ;;
        esac
        _github_ranges_is_valid_entry "${line}" || continue
        already=0
        for seen in "${out[@]+"${out[@]}"}"; do
            if [ "${seen}" = "${line}" ]; then
                already=1
                break
            fi
        done
        [ "${already}" -eq 1 ] && continue
        out+=("${line}")
    done
    [ "${#out[@]}" -gt 0 ] || return 1
    [ "${#out[@]}" -le "${GITHUB_RANGES_MAX_ENTRIES}" ] || return 1
    printf '%s\n' "${out[@]}"
}

# Return 0 if cache file $1 exists and its mtime is within $2 seconds of now,
# 1 otherwise (missing file, unreadable mtime, or too old). Uses `stat -f
# '%m'` (BSD/macOS) first, falling back to `stat -c '%Y'` (GNU/Linux) --
# the standard portable-mtime-epoch idiom for scripts that must run
# unmodified on both platforms (Requirement 1: "the mtime check must be
# portable across macOS (BSD stat) and Linux"). Deliberately epoch-second
# arithmetic rather than `find -mmin` (minute granularity): the TTL is
# env-var overridable specifically so unit tests can use a short,
# sub-minute TTL (Requirement 1's "which also helps testing") and get a
# deterministic fresh/stale result without a real-time sleep.
function _github_ranges_cache_is_fresh() {
    local cache_file="$1" ttl_secs="$2" mtime now
    [ -f "${cache_file}" ] || return 1
    if ! mtime="$(stat -f '%m' "${cache_file}" 2>/dev/null)"; then
        if ! mtime="$(stat -c '%Y' "${cache_file}" 2>/dev/null)"; then
            return 1
        fi
    fi
    now="$(date +%s)"
    [ "$(( now - mtime ))" -lt "${ttl_secs}" ]
}

# Fetch https://api.github.com/meta with a short timeout and print the union
# of the IPv4-and-IPv6-mixed .web/.api/.git arrays, one entry per line
# (IPv6 and anything else that isn't a valid GitHub-range entry is filtered
# out downstream by _github_ranges_validate_source(), not here -- this
# function's only job is the network call plus key selection). Returns 1 on
# any curl or jq failure (unreachable network, non-2xx status, timeout,
# empty body, malformed JSON) rather than letting `set -e` propagate out of
# this function -- every step is explicitly guarded so a failure here is
# always a clean, non-fatal "no output" outcome for the caller. Never reads
# .actions (thousands of broad, shared Azure CIDRs) or .importer (shared
# AWS/Azure ranges) -- Requirement 1: "Never use other meta keys."
function _github_ranges_fetch_meta() {
    local meta parsed
    if ! meta="$(curl -fsS --max-time 5 --max-filesize 5242880 https://api.github.com/meta 2>/dev/null)"; then
        return 1
    fi
    [ -n "${meta}" ] || return 1
    if ! parsed="$(printf '%s' "${meta}" | jq -r '(.web // []) + (.api // []) + (.git // []) | .[]' 2>/dev/null)"; then
        return 1
    fi
    printf '%s' "${parsed}"
}

# Atomically (write-to-temp-file-then-mv) rewrite cache file $1 with content
# $2 (a newline-separated entry list, no trailing pipe-joining). Best-effort:
# returns 1 on any failure (unwritable cache dir, mktemp/mv failure) without
# ever raising a fatal error -- a cache-write failure must never block the
# caller from returning the value it already resolved this run (Requirement
# 1: "the mtime check ... a short-timeout curl ... atomically rewrite the
# cache").
function _github_ranges_write_cache() {
    local cache_file="$1" content="$2" cache_dir tmp_file
    cache_dir="$(dirname "${cache_file}")"
    if ! mkdir -p "${cache_dir}" 2>/dev/null; then
        return 1
    fi
    if ! tmp_file="$(mktemp "${cache_dir}/.${GITHUB_RANGES_CACHE_BASENAME}.XXXXXX" 2>/dev/null)"; then
        return 1
    fi
    if ! printf '%s\n' "${content}" > "${tmp_file}" 2>/dev/null; then
        rm -f "${tmp_file}" 2>/dev/null || true
        return 1
    fi
    if ! mv -f "${tmp_file}" "${cache_file}" 2>/dev/null; then
        rm -f "${tmp_file}" 2>/dev/null || true
        return 1
    fi
    return 0
}

# Resolve the value of AI_SANDBOX_GITHUB_CIDRS: a '|'-joined list of GitHub-
# published IPv4 addresses/CIDRs (see the module header above for the full
# resolution order and design). Prints the resolved value (possibly empty)
# to stdout and ALWAYS returns 0 -- Requirement 1: "It is never fatal."
# src/index.sh calls this only for the commands that bring the firewall-init
# sidecar up (create/start/enter/up/fix-ssh), per Requirement 3, so a
# network call is never paid for detail/stop/delete/clean/user-exec/
# root-exec/attach/build/ls.
function resolve_github_cidrs() {
    local ttl="${AI_SANDBOX_GITHUB_META_TTL_SECS:-${GITHUB_RANGES_DEFAULT_TTL_SECS}}"
    local cache_dir cache_file snapshot_file
    cache_dir="${XDG_CACHE_HOME:-${HOME}/.cache}/ai-sandbox"
    cache_file="${cache_dir}/${GITHUB_RANGES_CACHE_BASENAME}"
    snapshot_file="${PROJECT_ROOT:-}/docker/github-meta-ipv4.txt"
    local validated fetched

    # 1. Fresh cache -- no fetch.
    if _github_ranges_cache_is_fresh "${cache_file}" "${ttl}" \
        && validated="$(_github_ranges_validate_source < "${cache_file}" 2>/dev/null)"; then
        printf '%s' "${validated}" | tr '\n' '|'
        return 0
    fi

    # 2. Live fetch; refresh the cache on success. A failed/rejected fetch is
    # informational, not an error -- Requirement 4: "A failed live fetch that
    # falls back is informational, so use qecho." Never written to the cache
    # when validation fails (empty or over-cap) -- Requirement 2: "Never
    # write an invalid or oversized fetch result to the cache."
    if fetched="$(_github_ranges_fetch_meta)"; then
        if validated="$(printf '%s\n' "${fetched}" | _github_ranges_validate_source)"; then
            # A cache-write failure (unwritable cache dir, mktemp/mv failure
            # -- see _github_ranges_write_cache() above) must never block
            # returning the value this call already resolved (task
            # phase-01-github-cidr-hardening/003's "never fails" contract),
            # so the fetched/validated value is still printed and this
            # function still returns 0 below either way. But silently
            # discarding the write's own status (as the prior `|| true` did)
            # meant a persistently-unwritable cache dir converted this
            # function's "network cost bounded by the TTL" into "network
            # cost scales with caller frequency" with no visible symptom --
            # surface it once via qecho, per invocation, instead.
            if ! _github_ranges_write_cache "${cache_file}" "${validated}"; then
                qecho "ai-sandbox: could not write the GitHub ranges cache directory (${cache_dir}); writes to it are failing, so the ${ttl}s cache TTL is not being honored and every invocation will re-fetch from GitHub's API until this is fixed"
            fi
            printf '%s' "${validated}" | tr '\n' '|'
            return 0
        fi
    else
        qecho "ai-sandbox: could not fetch GitHub's published IP ranges (https://api.github.com/meta); falling back to a cached or vendored GitHub range list"
    fi

    # 3. Stale cache, if present (covers both "fetch failed" and "fetch
    # succeeded but validation rejected it" -- either way, an existing,
    # previously-valid cache is a better fallback than skipping straight to
    # the vendored snapshot).
    if [ -f "${cache_file}" ] && validated="$(_github_ranges_validate_source < "${cache_file}" 2>/dev/null)"; then
        printf '%s' "${validated}" | tr '\n' '|'
        return 0
    fi

    # 4. Vendored snapshot, shipped in the repo. A missing or invalid
    # snapshot is a packaging bug, not a runtime hiccup -- Requirement 4:
    # "Only the case where the vendored snapshot itself is missing or
    # invalid is a warning worth plain `echo ... 1>&2`."
    if [ -f "${snapshot_file}" ]; then
        if validated="$(_github_ranges_validate_source < "${snapshot_file}" 2>/dev/null)"; then
            printf '%s' "${validated}" | tr '\n' '|'
            return 0
        fi
        echo "ai-sandbox: vendored GitHub range snapshot (${snapshot_file}) contains no valid IPv4/CIDR entries; GitHub egress will be limited to the firewall's unconditional floor CIDR" 1>&2
    else
        echo "ai-sandbox: vendored GitHub range snapshot not found at ${snapshot_file}; GitHub egress will be limited to the firewall's unconditional floor CIDR" 1>&2
    fi

    # Total failure: print empty. docker/init-firewall.sh's
    # _resolve_github_cidrs() already treats an empty/unset
    # AI_SANDBOX_GITHUB_CIDRS as "floor only" (today's behavior), so this can
    # never regress egress below what already exists.
    printf ''
    return 0
}
