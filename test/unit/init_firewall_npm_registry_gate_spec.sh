# shellcheck shell=bash
# shellcheck disable=SC2034,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

# Unit-level coverage for security-002's fix: docker/init-firewall.sh's
# registry.npmjs.org allow-list entry (section 2.6, followup AK1Z) must be
# gated on the image's pre-baked `claude` binary being absent, not
# unconditional. See this task's doc (plan/phase-02-decided-followup-fixes/
# 006-gate-npm-registry-allow-list.md) for the full rationale.
#
# `docker/init-firewall.sh` itself needs CAP_NET_ADMIN and root to actually
# run (it calls iptables/iptables-restore unconditionally once past its own
# `${__SOURCED__:+return}` guard), so this spec does not exercise the whole
# script end to end -- that is covered by the real, running-container example
# in test/integration/container_spec.sh, run against the project's current
# image (which pre-bakes claude, so it now expects registry.npmjs.org to be
# unreachable). This spec instead `Include`s the script (test/spec_helper.sh
# sets __SOURCED__ for exactly this purpose, the same convention
# src/index.sh's own guard already establishes) to load
# `_claude_binary_prebaked()` -- the exact predicate section 2.6's `if`
# branches on -- without running any iptables/getent command, then stubs the
# detection signal (HOST_HOME and the file it points at) directly.
Describe 'docker/init-firewall.sh: registry.npmjs.org gate (security-002)'
  Include "$PWD/docker/init-firewall.sh"

  setup() {
    GATE_TMP_HOME="$(mktemp -d)"
    mkdir -p "${GATE_TMP_HOME}/.bun/bin"
  }
  cleanup() {
    rm -rf "${GATE_TMP_HOME}"
  }
  Before 'setup'
  After 'cleanup'

  It 'treats the binary as pre-baked when it exists and is executable at the same path 05-install-claude checks'
    touch "${GATE_TMP_HOME}/.bun/bin/claude"
    chmod +x "${GATE_TMP_HOME}/.bun/bin/claude"
    HOST_HOME="${GATE_TMP_HOME}"
    When call _claude_binary_prebaked
    The status should be success
  End

  It 'treats the binary as absent when the path does not exist'
    HOST_HOME="${GATE_TMP_HOME}"
    When call _claude_binary_prebaked
    The status should be failure
  End

  It 'treats the binary as absent when the path exists but is not executable'
    touch "${GATE_TMP_HOME}/.bun/bin/claude"
    chmod -x "${GATE_TMP_HOME}/.bun/bin/claude"
    HOST_HOME="${GATE_TMP_HOME}"
    When call _claude_binary_prebaked
    The status should be failure
  End

  It 'fails closed (treats as pre-baked, i.e. does not widen egress) when HOST_HOME is unset'
    unset HOST_HOME
    When call _claude_binary_prebaked
    The status should be success
  End

  It 'fails closed (treats as pre-baked) when HOST_HOME is empty'
    HOST_HOME=''
    When call _claude_binary_prebaked
    The status should be success
  End
End
