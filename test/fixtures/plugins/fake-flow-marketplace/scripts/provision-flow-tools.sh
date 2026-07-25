#!/bin/sh
# Test double for sdlcforge/flow's real provisioning script. Writes a marker
# file so the integration test can assert this ran, and appends on every
# invocation so a re-run (idempotency check) is distinguishable from a
# single run without needing any other side effect.
set -eu
echo "ran $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> /tmp/flow-tools-provision-marker
