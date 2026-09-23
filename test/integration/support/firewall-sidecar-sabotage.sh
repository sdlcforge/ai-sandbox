#!/bin/bash
# shellcheck shell=bash
#
# firewall-sidecar-sabotage.sh -- TEST-ONLY stand-in for
# /usr/local/bin/init-firewall.sh inside the firewall-init sidecar, used by
# test/integration/firewall_fail_closed_spec.sh's "sidecar present but fails"
# example (plan decided-followups, phase 1 task 002). Never baked into an
# image: the spec bind-mounts it read-only over the sidecar's
# init-firewall.sh for one throwaway container.
#
# It reproduces the realistic failure shape: the real sidecar entrypoint
# (docker/init-firewall-sidecar.sh) runs unmodified, applies the real
# baseline (the real init-firewall.sh, bind-mounted at REAL below, runs the
# `--baseline` call), reads this boot's token, and then the full ruleset run
# fails. The sidecar therefore exits nonzero under `set -e` without ever
# writing the completion marker, exactly as a genuine init-firewall.sh
# failure (a bad allow-list entry, a missing binary, ...) would.
set -euo pipefail

REAL=/opt/ai-sandbox-test/init-firewall.real.sh

if [ "${1:-}" = '--baseline' ]; then
  exec bash "${REAL}" --baseline
fi

echo 'firewall-sidecar-sabotage: failing the full init-firewall.sh run on purpose (test only)' >&2
exit 1
