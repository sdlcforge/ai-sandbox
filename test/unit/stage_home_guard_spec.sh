# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

# Exercises the ownership/symlink guard in test/integration/support/stage-home.sh
# against a throwaway TMPDIR. No Docker required (the script only calls
# `docker context show` opportunistically).
Describe 'stage-home.sh path guard (test/integration/support/stage-home.sh)'
  SCRIPT="${SHELLSPEC_PROJECT_ROOT}/test/integration/support/stage-home.sh"

  setup() {
    T="$(mktemp -d)"
    FAKEBIN="$(mktemp -d)"
    # Shim `id -u` to report a different uid, simulating a foreign owner.
    printf '#!/bin/sh\necho 999999\n' >"${FAKEBIN}/id"
    chmod +x "${FAKEBIN}/id"
  }
  cleanup() { rm -rf "${T}" "${FAKEBIN}"; }
  Before 'setup'
  After 'cleanup'

  run_script() { TMPDIR="${T}" "${SCRIPT}"; }
  run_script_symlink() {
    mkdir "${T}/elsewhere"
    ln -s "${T}/elsewhere" "${T}/ai-sandbox-test-home"
    TMPDIR="${T}" "${SCRIPT}"
  }
  run_script_twice() { TMPDIR="${T}" "${SCRIPT}" >/dev/null && TMPDIR="${T}" "${SCRIPT}"; }
  run_script_foreign_existing() {
    mkdir "${T}/ai-sandbox-test-home"
    TMPDIR="${T}" PATH="${FAKEBIN}:${PATH}" "${SCRIPT}"
  }

  It 'stages normally when the path does not exist'
    When call run_script
    The status should be success
    The output should equal "${T}/ai-sandbox-test-home"
  End

  It 'stages normally (idempotent) when the path is a real user-owned dir'
    When call run_script_twice
    The status should be success
    The output should equal "${T}/ai-sandbox-test-home"
  End

  It 'refuses a symlink at the fixture path and writes nothing through it'
    When call run_script_symlink
    The status should equal 1
    The stderr should include 'it is a symlink'
    The path "${T}/elsewhere/.claude.json" should not be exist
  End

  It 'refuses an existing directory not owned by the invoking user'
    When call run_script_foreign_existing
    The status should equal 1
    The stderr should include 'not owned by the invoking user'
  End
End
