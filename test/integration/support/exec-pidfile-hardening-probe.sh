#!/usr/bin/env bash
# shellcheck shell=bash
#
# exec-pidfile-hardening-probe.sh -- Run ONE pid-file hardening scenario
# against a real, live sandbox instance and report what happened as KEY=VALUE
# lines on stdout.
#
# Used by test/integration/exec_transport_spec.sh. Companion to
# exec-signal-probe.sh, which covers the *functional* signal grid; this one
# covers what phase-06 task 006 added on top of it: the invocation binding
# (`<pid> <start-time>`) and the symlink/TOCTOU guards on both sides of the
# pid-file rendezvous.
#
# Why a live container rather than a unit test: every mechanic under test is
# a property of Linux (`/proc/<pid>/stat` field 22, `O_EXCL` refusing to
# follow a symlink, file-vs-process ownership) evaluated by the container's
# own /bin/sh. A stubbed `docker` on a macOS host -- which has no /proc at
# all -- cannot prove any of it.
#
# The in-container scripts under test are read out of the built CLI rather
# than restated here (`AI_SANDBOX_EXEC_SIGNAL_HELPER` and
# `AI_SANDBOX_EXEC_PID_FILE_PROBE`, src/utils.sh), so these scenarios exercise
# the exact text that ships. Sourcing happens inside a command substitution:
# bin/ai-sandbox.sh sets `set -euo pipefail` at the top, and a subshell keeps
# that out of this script.
#
# Usage:
#   exec-pidfile-hardening-probe.sh <instance> <case>
#
#   write-symlink        a symlink pre-placed at the pid-file path is refused
#                        by the shim rather than followed
#   write-existing-file  a regular file already at the path is not truncated
#   write-binding        the happy-path record identifies the exec'd process
#   read-symlink         the delivery helper and the backstop probe both
#                        refuse a symlink at the pid-file path
#   read-legacy-pid      a bare-pid (pre-hardening) record is refused
#   read-wrong-starttime a pid whose recorded start time does not match is
#                        refused, and the process is not signalled
#   read-foreign-uid     a user-owned pid file naming a ROOT-owned process is
#                        refused -- the escalation this hardening exists to
#                        stop, since delivery itself is always `-u root`
#   read-valid           an untampered record is still delivered (the guards
#                        did not break the happy path)
#
# Exit status: 0 when the scenario RAN to completion (whatever it observed --
# the spec, not this script, decides whether the observations are correct);
# non-zero only when the harness itself could not set the scenario up.

set -u

_instance="${1:-}"
_case="${2:-}"

if [ "$#" -ne 2 ]; then
  echo "exec-pidfile-hardening-probe.sh: usage: $0 <instance> <case>" >&2
  exit 2
fi

_repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
_cli="${_repo_root}/bin/ai-sandbox.sh"
# docker/docker-compose.yaml's `container_name: ai-sandbox-${SANDBOX_NAME}`,
# i.e. src/utils.sh's sandbox_container_name() -- the same derivation
# exec-signal-probe.sh uses.
_container="ai-sandbox-${_instance}"
_pid_dir=/run/ai-sandbox/exec-pids
# The container mirrors the host's uid, so the numeric form works whether or
# not the mirrored user has a passwd entry in this image variant.
_uid="$(id -u)"
_tag="hardening-$$-${RANDOM}"
_pid_file="${_pid_dir}/${_tag}"
_decoy="/tmp/${_tag}.decoy"

# shellcheck disable=SC1090 # path is derived at runtime (the built CLI, whose
# own sources are checked directly by this same `make lint` invocation)
_helper="$( __SOURCED__=1; . "${_cli}"; printf '%s' "${AI_SANDBOX_EXEC_SIGNAL_HELPER}" )"
# shellcheck disable=SC1090 # ditto
_probe="$( __SOURCED__=1; . "${_cli}"; printf '%s' "${AI_SANDBOX_EXEC_PID_FILE_PROBE}" )"
if [ -z "${_helper}" ] || [ -z "${_probe}" ]; then
  echo "exec-pidfile-hardening-probe.sh: could not read the in-container scripts from ${_cli}" >&2
  exit 2
fi

# `-u 0` for teardown and for every observation: the pid directory is sticky
# (1777), so only root can clear an entry regardless of who created it.
as_user() { docker exec -u "${_uid}" "${_container}" "$@"; }
as_root() { docker exec -u 0 "${_container}" "$@"; }

_targets=''
# shellcheck disable=SC2329 # invoked indirectly, by the `trap cleanup EXIT` below
cleanup() {
  as_root rm -f "${_pid_file}" "${_decoy}" "/tmp/${_tag}.pid" >/dev/null 2>&1 || true
  for _t in ${_targets}; do
    as_root kill -KILL "${_t}" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

# Start a `sleep` inside the container as <uid> and leave its pid in
# _spawned_pid. Sets a global rather than echoing, so the pid also lands in
# _targets for cleanup() -- a command substitution would run the whole thing
# in a subshell and lose that.
#
# The command writes its own $$ and then `exec`s, exactly as the shim does,
# so the pid it reports is the pid of the surviving process.
_spawned_pid=''
spawn_target() {
  local user="$1" marker="/tmp/${_tag}.pid" i=0
  _spawned_pid=''
  docker exec -u "${user}" -d "${_container}" \
    sh -c "printf '%s\n' \$\$ > ${marker}; exec sleep 300" >/dev/null 2>&1
  while [ "${i}" -lt 100 ]; do
    _spawned_pid="$(as_root cat "${marker}" 2>/dev/null | tr -d '\r\n ')"
    [ -n "${_spawned_pid}" ] && break
    sleep 0.1
    i=$((i + 1))
  done
  as_root rm -f "${marker}" >/dev/null 2>&1 || true
  [ -n "${_spawned_pid}" ] || return 1
  _targets="${_targets} ${_spawned_pid}"
}

# /proc/<pid>/stat field 22 (start time), read the same way the shim and the
# delivery helper read it: split on the LAST ') ' because the comm field is
# parenthesized and may contain spaces.
# shellcheck disable=SC2016 # expanded by the container's /bin/sh, not here
starttime_of() {
  as_root sh -c 'read -r l < "/proc/$1/stat" || exit 1
r=${l##*") "}
[ "$r" != "$l" ] || exit 1
set -- $r
printf "%s\n" "${20}"' sh "$1" 2>/dev/null | tr -d '\r\n '
}

# yes when the pid names a live, non-zombie process. The zombie exclusion
# matters: the image's pid 1 reaps, but a just-signalled process can be
# briefly <defunct>, and `kill -0` succeeds on a zombie.
alive() {
  local stat
  stat="$(as_root ps -o stat= -p "$1" 2>/dev/null | tr -d '\r\n ')"
  case "${stat}" in
    '' | Z*) echo no ;;
    *) echo yes ;;
  esac
}

# Poll for a signalled target to actually go away, bounded, so a delivery
# regression reports as an assertion failure rather than a flaky sleep.
wait_gone() {
  local i=0
  while [ "${i}" -lt 100 ]; do
    [ "$(alive "$1")" = no ] && break
    sleep 0.1
    i=$((i + 1))
  done
}

run_helper() {
  local rc=0
  # 2 iterations: nothing here waits on a pid file that is about to appear,
  # so the bound only needs to be non-zero.
  as_root sh -c "${_helper}" sh "${_pid_file}" TERM 2 >/dev/null 2>&1 || rc=$?
  echo "${rc}"
}

run_probe() {
  local rc=0
  as_root sh -c "${_probe}" sh "${_pid_file}" >/dev/null 2>&1 || rc=$?
  echo "${rc}"
}

# Run the shim directly (nested inside an outer `docker exec`), with an
# AI_SANDBOX_EXEC_PID_FILE of this scenario's choosing. Stdout and stderr are
# merged so a caller can assert on the shim's own warning.
run_shim() {
  docker exec -u "${_uid}" -e "AI_SANDBOX_EXEC_PID_FILE=${_pid_file}" "${_container}" \
    /usr/local/bin/sandbox-exec-shim "$@" 2>&1
}

echo "CASE=${_case}"
echo "PID_FILE=${_pid_file}"

case "${_case}" in
  write-symlink)
    as_user sh -c "printf 'DECOY-ORIGINAL\n' > ${_decoy}" || exit 2
    as_user ln -s "${_decoy}" "${_pid_file}" || exit 2
    _out="$(run_shim sh -c 'echo COMMAND-RAN')"
    case "${_out}" in
      *COMMAND-RAN*) echo "COMMAND_RAN=yes" ;;
      *) echo "COMMAND_RAN=no" ;;
    esac
    case "${_out}" in
      *'already exists at the pid-file path'*) echo "SHIM_WARNED=yes" ;;
      *) echo "SHIM_WARNED=no" ;;
    esac
    if [ "$(as_root cat "${_decoy}" 2>/dev/null | tr -d '\r\n')" = 'DECOY-ORIGINAL' ]; then
      echo "DECOY_INTACT=yes"
    else
      echo "DECOY_INTACT=no"
    fi
    if as_root test -L "${_pid_file}"; then
      echo "PATH_STILL_SYMLINK=yes"
    else
      echo "PATH_STILL_SYMLINK=no"
    fi
    ;;

  write-existing-file)
    as_user sh -c "printf 'ORIGINAL\n' > ${_pid_file}" || exit 2
    _out="$(run_shim sh -c 'echo COMMAND-RAN')"
    case "${_out}" in
      *COMMAND-RAN*) echo "COMMAND_RAN=yes" ;;
      *) echo "COMMAND_RAN=no" ;;
    esac
    case "${_out}" in
      *'already exists at the pid-file path'*) echo "SHIM_WARNED=yes" ;;
      *) echo "SHIM_WARNED=no" ;;
    esac
    if [ "$(as_root cat "${_pid_file}" 2>/dev/null | tr -d '\r\n')" = 'ORIGINAL' ]; then
      echo "FILE_INTACT=yes"
    else
      echo "FILE_INTACT=no"
    fi
    ;;

  write-binding)
    # The shim's exec'd command reports its own identity; the record must
    # name that same process, which is what makes the binding meaningful
    # (the pid survives execve, and so does the start time).
    # shellcheck disable=SC2016 # expanded by the container's /bin/sh, not here
    _out="$(run_shim sh -c 'read -r rp rt < "$1"
read -r l < /proc/$$/stat
r=${l##*") "}
set -- $r
printf "RECORD=[%s][%s] SELF=[%s][%s]\n" "$rp" "$rt" "$$" "${20}"' sh "${_pid_file}")"
    echo "SHIM_OUTPUT=${_out}"
    _rp="$(printf '%s' "${_out}" | sed -n 's/^RECORD=\[\([^]]*\)\]\[\([^]]*\)\] SELF=\[\([^]]*\)\]\[\([^]]*\)\].*$/\1/p')"
    _rt="$(printf '%s' "${_out}" | sed -n 's/^RECORD=\[\([^]]*\)\]\[\([^]]*\)\] SELF=\[\([^]]*\)\]\[\([^]]*\)\].*$/\2/p')"
    _sp="$(printf '%s' "${_out}" | sed -n 's/^RECORD=\[\([^]]*\)\]\[\([^]]*\)\] SELF=\[\([^]]*\)\]\[\([^]]*\)\].*$/\3/p')"
    _st="$(printf '%s' "${_out}" | sed -n 's/^RECORD=\[\([^]]*\)\]\[\([^]]*\)\] SELF=\[\([^]]*\)\]\[\([^]]*\)\].*$/\4/p')"
    [ -n "${_rp}" ] && [ "${_rp}" = "${_sp}" ] && echo "RECORD_PID_MATCHES=yes" || echo "RECORD_PID_MATCHES=no"
    [ -n "${_rt}" ] && [ "${_rt}" = "${_st}" ] && echo "RECORD_STARTTIME_MATCHES=yes" || echo "RECORD_STARTTIME_MATCHES=no"
    ;;

  read-symlink)
    as_user sh -c "printf 'DECOY-ORIGINAL\n' > ${_decoy}" || exit 2
    as_user ln -s "${_decoy}" "${_pid_file}" || exit 2
    echo "HELPER_RC=$(run_helper)"
    echo "PROBE_RC=$(run_probe)"
    ;;

  read-legacy-pid)
    spawn_target "${_uid}" || exit 2
    _target="${_spawned_pid}"
    as_user sh -c "printf '%s\n' ${_target} > ${_pid_file}" || exit 2
    echo "TARGET_PID=${_target}"
    echo "HELPER_RC=$(run_helper)"
    echo "TARGET_ALIVE=$(alive "${_target}")"
    ;;

  read-wrong-starttime)
    spawn_target "${_uid}" || exit 2
    _target="${_spawned_pid}"
    _st="$(starttime_of "${_target}")"
    [ -n "${_st}" ] || { echo "exec-pidfile-hardening-probe.sh: no start time for ${_target}" >&2; exit 2; }
    as_user sh -c "printf '%s %s\n' ${_target} $((_st + 1)) > ${_pid_file}" || exit 2
    echo "TARGET_PID=${_target}"
    echo "HELPER_RC=$(run_helper)"
    echo "TARGET_ALIVE=$(alive "${_target}")"
    ;;

  read-foreign-uid)
    # A correctly-formed, start-time-accurate record -- for a process the pid
    # file's owner does not own. Delivery runs as root, so without the
    # ownership check this is a same-uid process escalating to "root signals
    # an arbitrary process group".
    spawn_target 0 || exit 2
    _target="${_spawned_pid}"
    _st="$(starttime_of "${_target}")"
    [ -n "${_st}" ] || { echo "exec-pidfile-hardening-probe.sh: no start time for ${_target}" >&2; exit 2; }
    as_user sh -c "printf '%s %s\n' ${_target} ${_st} > ${_pid_file}" || exit 2
    echo "TARGET_PID=${_target}"
    echo "TARGET_UID=$(as_root stat -c %u "/proc/${_target}" 2>/dev/null | tr -d '\r\n ')"
    echo "PID_FILE_UID=$(as_root stat -c %u "${_pid_file}" 2>/dev/null | tr -d '\r\n ')"
    echo "HELPER_RC=$(run_helper)"
    echo "TARGET_ALIVE=$(alive "${_target}")"
    ;;

  read-valid)
    spawn_target "${_uid}" || exit 2
    _target="${_spawned_pid}"
    _st="$(starttime_of "${_target}")"
    [ -n "${_st}" ] || { echo "exec-pidfile-hardening-probe.sh: no start time for ${_target}" >&2; exit 2; }
    as_user sh -c "printf '%s %s\n' ${_target} ${_st} > ${_pid_file}" || exit 2
    echo "TARGET_PID=${_target}"
    echo "HELPER_RC=$(run_helper)"
    wait_gone "${_target}"
    echo "TARGET_ALIVE=$(alive "${_target}")"
    ;;

  *)
    echo "exec-pidfile-hardening-probe.sh: unknown case '${_case}'" >&2
    exit 2
    ;;
esac

exit 0
