#!/bin/sh
# Test double exercising 11-flow-tools-provision's non-fatal-on-failure path:
# this script always fails, network-free, so the integration spec can assert
# the failure is swallowed (warned, not fatal) and container boot still
# completes -- see docker/rootfs/etc/cont-init.d/11-flow-tools-provision's
# `|| printf ... warn` fallback plus its unconditional trailing `exit 0`.
set -eu
exit 1
