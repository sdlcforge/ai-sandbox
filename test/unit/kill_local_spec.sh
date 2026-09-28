# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

Describe 'kill_local_ai() (src/kill-local.sh)'
  Include "$PWD/bin/ai-sandbox.sh"

  # Stubs: no real process is ever enumerated or signalled.
  KILL_LOG=""
  setup() {
    KILL_LOG="$(mktemp)"
    ENUM_COUNT="$(mktemp)"
    : > "${ENUM_COUNT}"
    AUTO_YES=false
    TARGETS=$'101 /usr/bin/claude --foo\n202 node /home/u/.claude/plugins/x/worker.js'
    TTY=true
    kill() { echo "kill $*" >> "${KILL_LOG}"; }
    sleep() { :; }
    # The first two enumerations (initial listing, then the pre-kill
    # re-derive of attempt 1) return TARGETS; later ones (post-kill) return
    # nothing, i.e. every process died. Tests needing survivors override this.
    _kill_local_targets() {
      if [ "$(wc -l < "${ENUM_COUNT}" | tr -d ' ')" -ge 2 ]; then return 0; fi
      echo x >> "${ENUM_COUNT}"
      printf '%s\n' "${TARGETS}"
    }
    _kill_local_stdin_is_tty() { [ "${TTY}" = "true" ]; }
  }
  cleanup() { rm -f "${KILL_LOG}" "${ENUM_COUNT}"; }
  Before 'setup'
  After 'cleanup'

  It 'reports nothing to kill and exits 0'
    TARGETS=""
    When call kill_local_ai
    The status should be success
    The stderr should include 'No host claude or plugin processes running.'
    The contents of file "${KILL_LOG}" should equal ''
  End

  It '--dry-run lists the processes and kills nothing'
    When call kill_local_ai --dry-run
    The status should be success
    The stderr should include 'The following host processes will be killed:'
    The stderr should include '101  /usr/bin/claude --foo'
    The stderr should include '202  node'
    The contents of file "${KILL_LOG}" should equal ''
  End

  It 'kills only the listed PIDs after a "y" answer on a TTY'
    Data 'y'
    When call kill_local_ai
    The status should be success
    The stderr should include 'Kill these 2 processes? [y/N]'
    The stderr should include 'Stopped 2 processes.'
    The contents of file "${KILL_LOG}" should equal 'kill 101 202'
  End

  It 'aborts with exit 1 and kills nothing after an "n" answer'
    Data 'n'
    When call kill_local_ai
    The status should eq 1
    The stderr should include 'Aborted.'
    The contents of file "${KILL_LOG}" should equal ''
  End

  It 'refuses without a TTY and without -y (exit 3)'
    TTY=false
    When call kill_local_ai
    The status should eq 3
    The stderr should include '-y'
    The stderr should include '--dry-run'
    The contents of file "${KILL_LOG}" should equal ''
  End

  It 'kills without a TTY when -y was given'
    TTY=false
    AUTO_YES=true
    When call kill_local_ai
    The status should be success
    The stderr should include 'Stopped 2 processes.'
    The contents of file "${KILL_LOG}" should equal 'kill 101 202'
  End

  It 'never signals a PID that appears after confirmation'
    AUTO_YES=true
    CALLS_FILE="$(mktemp)"
    : > "${CALLS_FILE}"
    _kill_local_targets() {
      local n
      n=$(wc -l < "${CALLS_FILE}" | tr -d ' ')
      echo x >> "${CALLS_FILE}"
      case "${n}" in
        0|1) printf '101 a\n202 b\n' ;;
        2) printf '202 b\n999 new\n' ;;
        *) printf '999 new\n' ;;
      esac
    }
    When call kill_local_ai
    The status should be success
    The stderr should include 'Stopped 2 processes.'
    The contents of file "${KILL_LOG}" should equal $'kill 101 202\nkill 202'
    rm -f "${CALLS_FILE}"
  End

  It 'never signals a confirmed PID that dropped out before the first kill'
    AUTO_YES=true
    CALLS_FILE="$(mktemp)"
    : > "${CALLS_FILE}"
    _kill_local_targets() {
      local n
      n=$(wc -l < "${CALLS_FILE}" | tr -d ' ')
      echo x >> "${CALLS_FILE}"
      case "${n}" in
        0) printf '101 a\n202 b\n' ;;
        1) printf '202 b\n' ;;
        *) return 0 ;;
      esac
    }
    When call kill_local_ai
    The status should be success
    The stderr should include 'Stopped 2 processes.'
    The contents of file "${KILL_LOG}" should equal 'kill 202'
    rm -f "${CALLS_FILE}"
  End

  It 'exits 2 on an unknown argument'
    When call kill_local_ai --bogus
    The status should eq 2
    The stderr should include "unknown argument '--bogus'"
    The contents of file "${KILL_LOG}" should equal ''
  End
End
