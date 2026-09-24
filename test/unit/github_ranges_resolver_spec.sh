# shellcheck shell=bash
# shellcheck disable=SC2034,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

# Unit coverage for src/github-ranges.sh's resolve_github_cidrs() -- the
# host-side resolver that produces AI_SANDBOX_GITHUB_CIDRS's value (task
# phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md).
# See that task and plan/notes/github-egress-design.md for the full design;
# test/unit/init_firewall_github_ranges_spec.sh (task 001) covers the
# sidecar-side consumption/re-validation this resolver's output feeds.
#
# `Include`s bin/ai-sandbox.sh (requires `make build` to have run) rather
# than src/github-ranges.sh directly, matching this project's established
# unit-test convention (test/unit/ai_sandbox_spec.sh) -- the rolled-up
# bundle is what actually ships, and Including it exercises
# resolve_github_cidrs() alongside the exact copies of is_valid_ipv4_literal/
# is_valid_ipv4_cidr/qecho (src/utils.sh) it depends on.
#
# `curl` is stubbed on PATH (not overridden as a shell function) so this
# spec matches Requirement 7's "PATH-shimmed curl" wording and the same
# mock-bin convention test/unit/overlay_config_metacopy_verification_spec.sh
# already establishes for a comparable external-command stub. `jq` is left
# real (already a hard dependency of src/index.sh) so JSON parsing is
# exercised faithfully rather than mocked away.
Describe 'src/github-ranges.sh: resolve_github_cidrs()'
  Include "$PWD/bin/ai-sandbox.sh"

  setup() {
    WORK_DIR="$(mktemp -d)"
    export XDG_CACHE_HOME="${WORK_DIR}/cache"
    mkdir -p "${XDG_CACHE_HOME}"
    export PROJECT_ROOT="${WORK_DIR}/project"
    mkdir -p "${PROJECT_ROOT}/docker"
    # Default vendored snapshot fallback: one valid entry, distinct from
    # every value used in the fetch/cache fixtures below so an example that
    # asserts "fell back to the vendored snapshot" can't be confused with
    # one that actually hit the cache or a live fetch.
    printf '%s\n' '192.30.252.1' > "${PROJECT_ROOT}/docker/github-meta-ipv4.txt"

    MOCK_BIN="${WORK_DIR}/mockbin"
    mkdir -p "${MOCK_BIN}"
    CURL_CALL_LOG="${WORK_DIR}/curl_calls.log"
    : > "${CURL_CALL_LOG}"
    export CURL_CALL_LOG
    # Defaults simulate a successful fetch of a single, distinct-from-every-
    # other-fixture GitHub-owned CIDR; most examples override CURL_EXIT
    # and/or CURL_OUTPUT to reach a different branch.
    export CURL_EXIT=0
    export CURL_OUTPUT='{"web":["172.182.252.133/32"],"api":[],"git":[],"actions":["10.0.0.0/8"]}'
    cat > "${MOCK_BIN}/curl" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${CURL_CALL_LOG}"
if [ "${CURL_EXIT}" != "0" ]; then
  exit "${CURL_EXIT}"
fi
printf '%s' "${CURL_OUTPUT}"
MOCK
    chmod +x "${MOCK_BIN}/curl"
    export PATH="${MOCK_BIN}:${PATH}"

    unset AI_SANDBOX_GITHUB_META_TTL_SECS
  }
  cleanup() {
    rm -rf "${WORK_DIR}"
  }
  Before 'setup'
  After 'cleanup'

  cache_file() {
    printf '%s/ai-sandbox/github-meta-ipv4.txt' "${XDG_CACHE_HOME}"
  }

  It 'never fails/exits nonzero, even on total failure (vendored snapshot itself invalid)'
    printf '%s\n' '2001:db8::/32' > "${PROJECT_ROOT}/docker/github-meta-ipv4.txt"
    CURL_EXIT=7
    When call resolve_github_cidrs
    The output should eq ''
    The status should be success
    The error should include 'vendored GitHub range snapshot'
  End

  It 'fresh cache hit makes no fetch'
    mkdir -p "$(dirname "$(cache_file)")"
    printf '%s\n' '192.30.252.1' > "$(cache_file)"
    When call resolve_github_cidrs
    The output should eq '192.30.252.1'
    The contents of file "${CURL_CALL_LOG}" should eq ''
  End

  It 'stale cache plus successful fetch rewrites the cache'
    mkdir -p "$(dirname "$(cache_file)")"
    printf '%s\n' '10.1.1.1/32' > "$(cache_file)"
    touch -t 202001010000 "$(cache_file)"
    export AI_SANDBOX_GITHUB_META_TTL_SECS=60
    When call resolve_github_cidrs
    The output should eq '172.182.252.133/32'
    The contents of file "${CURL_CALL_LOG}" should not eq ''
    The path "$(cache_file)" should be file
    The contents of file "$(cache_file)" should include '172.182.252.133/32'
    The contents of file "$(cache_file)" should not include '10.1.1.1/32'
  End

  It 'cache-write failure during a successful fetch warns once but still returns the fetched value'
    # Point XDG_CACHE_HOME at a path whose parent component is a plain file
    # (not a directory), so _github_ranges_write_cache()'s `mkdir -p
    # "${cache_dir}"` fails deterministically -- task
    # phase-01-github-cidr-hardening/003's chosen failure mode -- without
    # relying on chmod-based unwritable-directory tricks that can behave
    # inconsistently for a root/CI user.
    CACHE_BLOCKER="${WORK_DIR}/cache-blocker"
    touch "${CACHE_BLOCKER}"
    export XDG_CACHE_HOME="${CACHE_BLOCKER}/nested"
    export QUIET=0
    When call resolve_github_cidrs
    The status should be success
    # qecho() (src/utils.sh) prints to stdout, not stderr -- matching this
    # module's existing "could not fetch" qecho call a few lines above the
    # one this task adds -- so the warning shares this call's stdout with
    # the resolved value itself; assert both are present via `include`
    # rather than an exact `eq`, since a real caller only ever captures
    # this combined stream (see resolve_github_cidrs()'s only call site,
    # src/index.sh's `AI_SANDBOX_GITHUB_CIDRS="$(resolve_github_cidrs)"`).
    The output should include '172.182.252.133/32'
    The output should include 'could not write the GitHub ranges cache directory'
    The output should include 'not being honored'
    The path "$(cache_file)" should not be exist
  End

  It 'fetch failure falls back to the stale cache'
    mkdir -p "$(dirname "$(cache_file)")"
    printf '%s\n' '10.2.2.2/32' > "$(cache_file)"
    touch -t 202001010000 "$(cache_file)"
    export AI_SANDBOX_GITHUB_META_TTL_SECS=60
    CURL_EXIT=7
    When call resolve_github_cidrs
    The output should eq '10.2.2.2/32'
  End

  It 'no cache plus fetch failure falls back to the vendored snapshot'
    CURL_EXIT=7
    When call resolve_github_cidrs
    The output should eq '192.30.252.1'
    The path "$(cache_file)" should not be exist
  End

  It 'invalid fetch output (no entries survive validation) is rejected and not cached'
    CURL_OUTPUT='{"web":["2001:db8::/32"],"api":["2001:db8::1"],"git":[],"actions":["10.0.0.0/8"]}'
    When call resolve_github_cidrs
    The output should eq '192.30.252.1'
    The path "$(cache_file)" should not be exist
  End

  It 'oversized fetch output (over the entry cap) is rejected and not cached'
    entries=''
    i=1
    while [ "${i}" -le 260 ]; do
      entry="\"10.$(( i / 256 )).$(( i % 256 )).1/32\""
      entries="${entries}${entries:+,}${entry}"
      i=$(( i + 1 ))
    done
    CURL_OUTPUT="{\"web\":[${entries}],\"api\":[],\"git\":[]}"
    When call resolve_github_cidrs
    The output should eq '192.30.252.1'
    The path "$(cache_file)" should not be exist
  End

  It 'exactly-at-cap fetch output (255 distinct entries) succeeds and is returned in full'
    # 255 distinct, valid /32s -- base-256 split of i across the last two
    # octets keeps every octet in 0-255 (and every entry distinct) for the
    # whole i=1..255 range, landing exactly on GITHUB_RANGES_MAX_ENTRIES
    # (255) -- one less than docker/init-firewall.sh's GITHUB_CIDRS_MAX_
    # ENTRIES (256) so floor+this list never exceeds the sidecar's cap.
    # resolve_github_cidrs() joins its result with '|' (not newlines), so the
    # expected value is built the same way, then compared for exact equality
    # to prove all 255 entries survive untruncated.
    entries=''
    expected=''
    i=1
    while [ "${i}" -le 255 ]; do
      plain="10.$(( i / 256 )).$(( i % 256 )).1/32"
      entry="\"${plain}\""
      entries="${entries}${entries:+,}${entry}"
      expected="${expected}${expected:+|}${plain}"
      i=$(( i + 1 ))
    done
    CURL_OUTPUT="{\"web\":[${entries}],\"api\":[],\"git\":[]}"
    When call resolve_github_cidrs
    The output should eq "${expected}"
    The path "$(cache_file)" should be file
  End

  It 'one-past-cap fetch output (256 distinct entries) is rejected and not cached'
    # 256 distinct, valid /32s -- one more than the exactly-at-cap case above,
    # to lock in the new 255 threshold explicitly (the existing 260-entry
    # case above already covers "well past the cap").
    entries=''
    i=1
    while [ "${i}" -le 256 ]; do
      entry="\"10.$(( i / 256 )).$(( i % 256 )).1/32\""
      entries="${entries}${entries:+,}${entry}"
      i=$(( i + 1 ))
    done
    CURL_OUTPUT="{\"web\":[${entries}],\"api\":[],\"git\":[]}"
    When call resolve_github_cidrs
    The output should eq '192.30.252.1'
    The path "$(cache_file)" should not be exist
  End

  It 'never includes entries from the actions key'
    CURL_OUTPUT='{"web":["140.82.112.0/20"],"api":[],"git":[],"actions":["10.0.0.0/8","172.16.0.0/12"]}'
    When call resolve_github_cidrs
    The output should eq '140.82.112.0/20'
  End

  It 'filters an entry narrower than the /16 floor while keeping a valid entry (task 001)'
    CURL_OUTPUT='{"web":["10.9.0.0/15","10.9.0.0/16"],"api":[],"git":[]}'
    When call resolve_github_cidrs
    The output should eq '10.9.0.0/16'
  End
End
