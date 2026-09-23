#!/bin/bash
# Test-only instrumentation for test/integration/firewall_boot_window_spec.sh.
# NEVER baked into an image: the spec copies this file into a temp directory
# under the names iptables, ip6tables, iptables-restore and ip6tables-restore,
# bind-mounts that directory into the firewall-init sidecar, and prepends it to
# the sidecar's PATH.
#
# Each invocation runs the real binary with the same arguments and stdin, then
# records the resulting IPv4 and IPv6 filter tables (`*-save -t filter`) as
# one numbered snapshot in ${FW_STATE_LOG_DIR}, and exits with the real
# binary's status. Because every change to the namespace's rules goes through
# one of these four commands, the snapshots are every state the namespace
# passed through while the sidecar ran -- which the spec then checks for an
# open state. (A state inside a single `*-restore` commit is never observable:
# the nf_tables backend commits it as one transaction.) Read-only calls
# (`iptables -S`, ...) are snapshotted too; they simply repeat the previous
# state, which keeps this shim free of any argument parsing.
set -uo pipefail

name="$(basename "$0")"
real="/usr/sbin/${name}"
if [ ! -x "${real}" ]; then
  echo "firewall-state-shim: no real ${name} at ${real}" >&2
  exit 127
fi

"${real}" "$@"
rc=$?

log_dir="${FW_STATE_LOG_DIR:?FW_STATE_LOG_DIR must be set}"
# Commands run one at a time inside the sidecar, so a plain counter file is
# enough to order the snapshots.
counter_file="${log_dir}/.counter"
n="$(cat "${counter_file}" 2>/dev/null || echo 0)"
n=$((n + 1))
echo "${n}" > "${counter_file}"
snap="$(printf '%s/%04d' "${log_dir}" "${n}")"
printf '%s %s\n' "${name}" "$*" > "${snap}.cmd"
/usr/sbin/iptables-save -t filter > "${snap}.v4" 2>/dev/null || true
/usr/sbin/ip6tables-save -t filter > "${snap}.v6" 2>/dev/null || true

exit "${rc}"
