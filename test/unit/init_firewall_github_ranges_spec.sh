# shellcheck shell=bash
# shellcheck disable=SC2034,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

# Unit-level coverage for AI_SANDBOX_GITHUB_CIDRS's parse/validate/dedupe
# function, _resolve_github_cidrs() (docker/init-firewall.sh section 2). See
# plan/phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md
# for the full contract this function implements, and
# plan/notes/github-egress-design.md for the design rationale.
#
# `docker/init-firewall.sh` itself needs CAP_NET_ADMIN and root to actually
# run (it calls iptables/iptables-restore unconditionally once past its own
# `${__SOURCED__:+return}` guard), so this spec does not exercise the whole
# script end to end -- the integration smoke check in this task's Validation
# section, plus test/integration/firewall_fail_closed_spec.sh and
# firewall_boot_window_spec.sh, cover that. This spec instead `Include`s the
# script (test/spec_helper.sh sets __SOURCED__ for exactly this purpose, the
# same convention test/unit/init_firewall_npm_registry_gate_spec.sh already
# establishes) to load _resolve_github_cidrs() -- and the helpers it calls,
# _is_valid_github_cidr_entry()/_github_is_octet() -- without running any
# iptables/getent command, then calls it directly. No example in this file
# calls iptables.
Describe 'docker/init-firewall.sh: AI_SANDBOX_GITHUB_CIDRS (_resolve_github_cidrs)'
  Include "$PWD/docker/init-firewall.sh"

  setup() {
    unset AI_SANDBOX_GITHUB_CIDRS
  }
  Before 'setup'

  It 'yields the floor only when AI_SANDBOX_GITHUB_CIDRS is unset'
    When call _resolve_github_cidrs
    The output should equal '140.82.112.0/20'
  End

  It 'yields the floor only when AI_SANDBOX_GITHUB_CIDRS is empty'
    AI_SANDBOX_GITHUB_CIDRS=''
    When call _resolve_github_cidrs
    The output should equal '140.82.112.0/20'
  End

  It 'includes a valid CIDR and a bare IP (implicit /32) alongside the floor'
    AI_SANDBOX_GITHUB_CIDRS='172.182.252.133/32|192.30.252.1'
    When call _resolve_github_cidrs
    The lines of output should equal 3
    The line 1 of output should eq '140.82.112.0/20'
    The line 2 of output should eq '172.182.252.133/32'
    The line 3 of output should eq '192.30.252.1'
  End

  It 'dedupes a repeated valid entry'
    AI_SANDBOX_GITHUB_CIDRS='172.182.252.133/32|172.182.252.133/32'
    When call _resolve_github_cidrs
    The lines of output should equal 2
    The line 2 of output should eq '172.182.252.133/32'
  End

  It 'never duplicates the floor CIDR when it also appears in the variable'
    AI_SANDBOX_GITHUB_CIDRS='140.82.112.0/20|172.182.252.133/32'
    When call _resolve_github_cidrs
    The lines of output should equal 2
    The line 1 of output should eq '140.82.112.0/20'
    The line 2 of output should eq '172.182.252.133/32'
  End

  It 'skips an IPv6 entry, logs it, and still yields the floor'
    AI_SANDBOX_GITHUB_CIDRS='2001:db8::1'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The line 1 of output should eq '140.82.112.0/20'
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '2001:db8::1'"
  End

  It 'skips an out-of-range octet with a log line'
    AI_SANDBOX_GITHUB_CIDRS='999.1.1.1'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '999.1.1.1'"
  End

  It 'skips a leading-zero octet with a log line'
    AI_SANDBOX_GITHUB_CIDRS='192.030.252.1'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '192.030.252.1'"
  End

  It 'skips a non-numeric prefix with a log line'
    AI_SANDBOX_GITHUB_CIDRS='192.30.252.0/abc'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '192.30.252.0/abc'"
  End

  It 'rejects /0 as an over-broad prefix (whole-internet safety cap)'
    AI_SANDBOX_GITHUB_CIDRS='0.0.0.0/0'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '0.0.0.0/0'"
  End

  It 'rejects a prefix narrower than the /16 safety cap'
    AI_SANDBOX_GITHUB_CIDRS='10.0.0.0/15'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '10.0.0.0/15'"
  End

  It 'accepts the /16 boundary prefix'
    AI_SANDBOX_GITHUB_CIDRS='10.0.0.0/16'
    When call _resolve_github_cidrs
    The lines of output should equal 2
    The line 2 of output should eq '10.0.0.0/16'
  End

  It 'skips a malformed prefix past /32 with a log line'
    AI_SANDBOX_GITHUB_CIDRS='10.0.0.0/33'
    When call _resolve_github_cidrs
    The lines of output should equal 1
    The error should include "AI_SANDBOX_GITHUB_CIDRS entry '10.0.0.0/33'"
  End

  It 'enforces the entry cap, logging and ignoring anything past it'
    # 260 distinct, valid /32s -- base-256 split of i across the last two
    # octets keeps every octet in 0-255 (and every entry distinct) for the
    # whole i=1..260 range, comfortably past GITHUB_CIDRS_MAX_ENTRIES (256).
    many=''
    i=1
    while [ "${i}" -le 260 ]; do
      many="${many}${many:+|}10.0.$(( i / 256 )).$(( i % 256 ))/32"
      i=$(( i + 1 ))
    done
    AI_SANDBOX_GITHUB_CIDRS="${many}"
    When call _resolve_github_cidrs
    The lines of output should equal 256
    The error should include 'exceeds the 256-entry cap'
  End
End
