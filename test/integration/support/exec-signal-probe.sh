#!/usr/bin/env bash
# shellcheck shell=bash
#
# exec-signal-probe.sh -- Run ONE host-signal-forwarding scenario against a
# real, live sandbox instance and report what happened as KEY=VALUE lines on
# stdout.
#
# Used by test/integration/exec_transport_spec.sh. It lives here, as a
# standalone executable (the stage-home.sh precedent) rather than as a
# sourced function library (the unique-instance-name.sh precedent), for one
# specific reason: the scenario REQUIRES `set -m` in the launching shell (see
# "Harness constraint 1" below), and flipping job control on inside the
# ShellSpec process itself would change the execution environment of every
# other example in the run. A separate process contains it.
#
# Scenario shape (the one this whole phase exists to fix):
#
#   ai-sandbox <instance> user-exec zsh -c 'echo READY-<marker>; sleep N; ...'
#
# The `zsh -c` FORKS for the `sleep` -- that fork is the point. Signalling
# only the recorded shell leaves the `sleep` running, reparented onto pid 1
# inside the container: the orphan documented in
# plan/notes/user-exec-interactive-verification.md Q3 and eliminated by
# process-group delivery (plan/notes/exec-signal-forwarding-design.md s5).
# PRE_FORKED_CHILD below asserts that fork actually happened, so a scenario
# that silently degraded to a single-process command could not pass by
# accident.
#
# Usage:
#   exec-signal-probe.sh <instance> <transport> <signal> <target>
#     transport  pty | no-pty   -- whether the wrapper runs under a real PTY
#     signal     INT | TERM | HUP | QUIT
#     target     pid | pgrp     -- signal the wrapper, or its process group
#
# Exit status: 0 when the probe RAN to completion (whatever it observed --
# the spec, not this script, decides whether the observations are correct);
# non-zero only when the harness itself could not set the scenario up, with
# a diagnostic on stderr. Every observation goes to stdout as KEY=VALUE:
#
#   JOB_CONTROL=on|off             harness constraint 1, see below
#   TRANSPORT / SIGNAL / TARGET    echo of the requested scenario
#   WRAPPER_PID / WRAPPER_PGID     the host-side `ai-sandbox` process
#   WRAPPER_IS_PGRP_LEADER=yes|no  harness constraint 2, see below
#   READY=yes|no                   the in-container command reached its marker
#   CONTAINER_PGID=<n>             process group of the in-container command
#   PRE_SURVIVORS=<n>              live processes in that group before the signal
#   PRE_FORKED_CHILD=yes|no        PRE_SURVIVORS >= 2 (the orphan precondition)
#   SIGNAL_SENT=yes|no
#   WRAPPER_EXIT=<n>|timeout-...   status the host wrapper propagated
#   POST_SURVIVORS=<n>             live/zombie processes in that group after
#   POST_SURVIVOR_DETAIL=<ps lines>  only when POST_SURVIVORS is non-zero
#
# PRE_/POST_ prefixes on both census keys, rather than a bare `SURVIVORS=`,
# so a caller's substring assertion (ShellSpec's `The output should include`)
# cannot match the wrong line.
#
# --- Harness constraints (plan/notes/exec-signal-forwarding-design.md,
#     "Constraints tasks 003, 004, and 005 must honor") ------------------
#
# 1. `set -m` is MANDATORY, not stylistic. Bash sets SIGINT/SIGQUIT to
#    SIG_IGN for an asynchronous list when job control is OFF, and a signal
#    ignored on entry to a shell cannot be trapped by it. Launching
#    `ai-sandbox ... user-exec ... &` from an ordinary non-interactive shell
#    therefore hands the wrapper a process in which `trap ... INT` silently
#    does nothing -- so no SIGINT scenario launched that way can EVER pass,
#    for reasons entirely outside ai-sandbox's control. JOB_CONTROL is
#    reported so a regression in this harness surfaces as a failed assertion
#    rather than as a phantom product bug.
#
# 2. A process-group scenario needs the wrapper to actually BE a group
#    leader, or `kill -<sig> -<pid>` fails with ESRCH and the test silently
#    proves nothing. WRAPPER_IS_PGRP_LEADER reports it; the pgrp target uses
#    the wrapper's real PGID either way.
#
# 3. Do not assert a specific exit disposition for a forwarded SIGQUIT (it
#    does not terminate `zsh -c` at all) or SIGHUP (1 under a PTY, 129
#    without). This script deliberately reports WRAPPER_EXIT rather than
#    interpreting it, so callers can assert delivery and the absence of
#    orphans for those signals without asserting a disposition the target
#    chooses.
#
# Survivor accounting is by PROCESS GROUP, not by grepping for the marker: a
# forked `sleep 300` does not carry the marker in its own argv, and an
# orphaned process keeps its process group when it is reparented onto pid 1
# -- so the group is the only census that catches exactly the failure mode
# under test. It also catches `<defunct>`, so a reaping failure in the
# image's own pid 1 cannot be mistaken for a clean exit.
#
# PTY allocation uses BSD `script -q /dev/null <cmd>`, matching this
# project's macOS-first stance (CLAUDE.md); util-linux's incompatible
# `script` argument order is not handled, and a `script` that cannot
# allocate a PTY is reported as a harness failure rather than silently
# downgrading the scenario to the no-pty case it is supposed to complement.

set -u

_instance="${1:-}"
_transport="${2:-}"
_signal="${3:-}"
_target="${4:-}"

if [ "$#" -ne 4 ]; then
  echo "exec-signal-probe.sh: usage: $0 <instance> <pty|no-pty> <INT|TERM|HUP|QUIT> <pid|pgrp>" >&2
  exit 2
fi

case "${_transport}" in
  pty | no-pty) ;;
  *) echo "exec-signal-probe.sh: unknown transport '${_transport}' (want pty|no-pty)" >&2; exit 2 ;;
esac
case "${_target}" in
  pid | pgrp) ;;
  *) echo "exec-signal-probe.sh: unknown target '${_target}' (want pid|pgrp)" >&2; exit 2 ;;
esac
case "${_signal}" in
  INT | TERM | HUP | QUIT) ;;
  *) echo "exec-signal-probe.sh: unknown signal '${_signal}' (want INT|TERM|HUP|QUIT)" >&2; exit 2 ;;
esac

# Harness constraint 1. Must happen before the wrapper is backgrounded.
set -m

_repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
_cli="${_repo_root}/bin/ai-sandbox.sh"
# docker/docker-compose.yaml's `container_name: ai-sandbox-${SANDBOX_NAME}`,
# i.e. src/utils.sh's sandbox_container_name() -- the same derivation
# allow_egress_spec.sh and flow_tools_provision_spec.sh use.
_container="ai-sandbox-${_instance}"

# Restricted to [A-Za-z0-9-] on purpose: the marker is interpolated into a
# single-quoted `bash -c` string in the PTY branch below, and is grepped for
# on both sides of the container boundary.
_marker="EXECSIGPROBE-$$-${RANDOM}"

# Long enough that the command can only end because the signal reached it.
_sleep_secs=300
# Bounded waits, all polled at 0.1s. Every one of these is generous against
# the measured costs in plan/notes/exec-signal-forwarding-design.md (a
# `docker compose exec` round trip is ~72ms, an end-to-end user-exec ~420ms);
# they exist to turn a regression into a failed assertion instead of a hung
# suite, not to be tight.
_ready_timeout_tenths=600     # 60s for the in-container command to say READY
_wrapper_pid_timeout_tenths=200  # 20s to see `script`'s child
_wrapper_exit_timeout_secs=30    # 30s for the wrapper to exit after the signal
_survivor_timeout_tenths=100     # 10s for the container-side group to drain

_out="$(mktemp -t exec-signal-probe.out)" || exit 2
_timeout_flag="${_out}.timeout"
_job=''
_container_pgid=''

# shellcheck disable=SC2329 # invoked indirectly, by the `trap cleanup EXIT` below
cleanup() {
  # Never leave a scenario's processes behind for the next example: kill the
  # host wrapper, then the in-container group. Both are no-ops on the normal
  # path (everything is already gone by then).
  if [ -n "${_job}" ]; then
    kill -KILL "${_job}" 2>/dev/null || true
  fi
  if [ -n "${_container_pgid}" ]; then
    docker exec "${_container}" kill -KILL "-${_container_pgid}" >/dev/null 2>&1 || true
  fi
  rm -f "${_out}" "${_timeout_flag}"
}
trap cleanup EXIT

case $- in
  *m*) echo "JOB_CONTROL=on" ;;
  *) echo "JOB_CONTROL=off" ;;
esac
echo "TRANSPORT=${_transport}"
echo "SIGNAL=${_signal}"
echo "TARGET=${_target}"

_body="echo READY-${_marker}; sleep ${_sleep_secs}; echo LATE-${_marker}"

if [ "${_transport}" = pty ]; then
  if ! script -q /dev/null true >/dev/null 2>&1; then
    echo "exec-signal-probe.sh: BSD 'script -q /dev/null <cmd>' is unavailable; cannot allocate a PTY" >&2
    exit 2
  fi
  # `exec` matters: it replaces the intermediate bash so that script's direct
  # child IS the ai-sandbox wrapper, which makes `pgrep -P` an exact lookup
  # rather than a search, and makes the wrapper the session (and therefore
  # process-group) leader of script's PTY session. `stty` first, because the
  # PTY script allocates inherits this process's window size -- and this
  # process has no controlling terminal, so that size is 0x0.
  script -q /dev/null bash -c \
    "stty rows 24 cols 80 2>/dev/null; exec '${_cli}' --quiet '${_instance}' user-exec zsh -c '${_body}'" \
    >"${_out}" 2>&1 </dev/null &
  _job=$!
  _wrapper=''
  _i=0
  while [ "${_i}" -lt "${_wrapper_pid_timeout_tenths}" ]; do
    _wrapper="$(pgrep -P "${_job}" 2>/dev/null | head -1)"
    [ -n "${_wrapper}" ] && break
    sleep 0.1
    _i=$((_i + 1))
  done
  if [ -z "${_wrapper}" ]; then
    echo "exec-signal-probe.sh: script(1) never spawned a child to signal" >&2
    exit 2
  fi
else
  "${_cli}" --quiet "${_instance}" user-exec zsh -c "${_body}" >"${_out}" 2>&1 </dev/null &
  _job=$!
  _wrapper="${_job}"
fi

echo "WRAPPER_PID=${_wrapper}"
_wrapper_pgid="$(ps -o pgid= -p "${_wrapper}" 2>/dev/null | tr -d ' ')"
echo "WRAPPER_PGID=${_wrapper_pgid}"
if [ -n "${_wrapper_pgid}" ] && [ "${_wrapper_pgid}" = "${_wrapper}" ]; then
  echo "WRAPPER_IS_PGRP_LEADER=yes"
else
  echo "WRAPPER_IS_PGRP_LEADER=no"
fi

_ready=no
_i=0
while [ "${_i}" -lt "${_ready_timeout_tenths}" ]; do
  if grep -q "READY-${_marker}" "${_out}" 2>/dev/null; then
    _ready=yes
    break
  fi
  # A wrapper that died before printing its marker is never going to print
  # it; stop waiting out the full timeout for a scenario that cannot happen.
  kill -0 "${_job}" 2>/dev/null || break
  sleep 0.1
  _i=$((_i + 1))
done
echo "READY=${_ready}"
if [ "${_ready}" != yes ]; then
  echo "exec-signal-probe.sh: the in-container command never reached its READY marker; wrapper output follows" >&2
  sed 's/^/  /' <"${_out}" >&2
  exit 2
fi

_container_pgid="$(docker exec "${_container}" ps -eo pgid=,args= 2>/dev/null \
  | grep "${_marker}" | head -1 | awk '{print $1}')"
if [ -z "${_container_pgid}" ]; then
  echo "exec-signal-probe.sh: could not find the in-container process for marker ${_marker}" >&2
  exit 2
fi
echo "CONTAINER_PGID=${_container_pgid}"

# Live processes in the in-container group, counted before the signal so the
# post-signal census below has a baseline that proves the scenario was real.
container_group_census() {
  docker exec "${_container}" ps -eo pgid=,pid=,ppid=,stat=,args= 2>/dev/null \
    | awk -v g="${_container_pgid}" '$1 == g'
}

_pre="$(container_group_census | grep -c . || true)"
echo "PRE_SURVIVORS=${_pre}"
if [ "${_pre}" -ge 2 ]; then
  echo "PRE_FORKED_CHILD=yes"
else
  echo "PRE_FORKED_CHILD=no"
fi

if [ "${_target}" = pgrp ]; then
  _signal_dest="-${_wrapper_pgid}"
else
  _signal_dest="${_wrapper}"
fi
if kill -"${_signal}" "${_signal_dest}" 2>/dev/null; then
  echo "SIGNAL_SENT=yes"
else
  echo "SIGNAL_SENT=no"
fi

# Bounded `wait`: a watchdog that force-kills the wrapper turns a
# forwarding regression (the wrapper would otherwise block for the full
# ${_sleep_secs}) into a reported timeout instead of a hung suite. The flag
# file distinguishes "the watchdog fired" from "the wrapper genuinely died
# of SIGKILL", which would otherwise both read as 137.
(
  # `trap - EXIT` first, and it is load-bearing: a subshell inherits this
  # script's EXIT trap, so a watchdog that fired and then exited normally
  # would run cleanup() -- deleting the very flag file the parent is about
  # to read, and the wrapper output with it.
  trap - EXIT
  sleep "${_wrapper_exit_timeout_secs}"
  : >"${_timeout_flag}"
  kill -KILL "${_job}" 2>/dev/null || true
) &
_watchdog=$!

_status=0
wait "${_job}" || _status=$?
_job=''

# The watchdog is its own process-group leader (job control is on), so
# signalling the group also takes out its `sleep`; without that the `sleep`
# would linger for the rest of the timeout.
kill -TERM "-${_watchdog}" 2>/dev/null || kill -TERM "${_watchdog}" 2>/dev/null || true
wait "${_watchdog}" 2>/dev/null || true

if [ -e "${_timeout_flag}" ]; then
  echo "WRAPPER_EXIT=timeout-after-${_wrapper_exit_timeout_secs}s"
else
  echo "WRAPPER_EXIT=${_status}"
fi

_survivors=''
_i=0
while [ "${_i}" -lt "${_survivor_timeout_tenths}" ]; do
  _survivors="$(container_group_census | grep -c . || true)"
  [ "${_survivors}" = "0" ] && break
  sleep 0.1
  _i=$((_i + 1))
done
echo "POST_SURVIVORS=${_survivors}"
if [ "${_survivors}" != "0" ]; then
  echo "POST_SURVIVOR_DETAIL=$(container_group_census | tr '\n' '|')"
fi

exit 0
