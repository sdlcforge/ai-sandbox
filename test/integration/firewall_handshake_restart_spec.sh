# shellcheck shell=bash
#
# Regression coverage for followup 2ST6
# (plan/phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md;
# full root-cause analysis in plan/notes/root-cause-analysis.md).
#
# Prior to this fix, the firewall-handshake named volume persisted across a
# `stop`/`start` cycle (only `delete`/`clean` removed it), so the previous
# lifecycle's `expected-token` file was still present the instant the
# firewall-init sidecar's existence-only wait loop
# (docker/init-firewall-sidecar.sh) started polling on a restart -- well
# before this boot's own `ai-sandbox` cont-init.d chain reached
# 03-init-firewall (much later in its own boot) and overwrote it with a
# fresh, per-boot token. The sidecar read the stale token, applied the
# firewall correctly, and signed its completion marker with that stale
# value; 03-init-firewall's (correct) content-equality check against its own
# fresh token then never matched, so it timed out at
# AI_SANDBOX_FIREWALL_WAIT_TIMEOUT (default 60s, reported failure at ~66s)
# and the `ai-sandbox` container exited 1 -- on every restart, not just the
# first.
#
# reset_firewall_handshake() (src/utils.sh) closes this host-side, before
# `up -d` runs, by clearing the previous lifecycle's
# expected-token/applied/applied-ipv6 files from the volume. This spec
# exercises the real fix end-to-end against a real Docker daemon: a fresh
# create, then TWO stop/start cycles on the SAME instance (per the followup
# and the user's own explicit instruction, to rule out a fix that merely
# shifts the failure to the second restart), asserting at each step that the
# container reaches -- and, past the old ~66s failure mark, STAYS in -- a
# running state, verified via `docker inspect`'s actual state rather than
# `start`'s own exit code (docs/architecture.md's "boot-window race" caveat:
# `start`/`enter` return before the firewall handshake completes).
#
# Conventions mirrored from elsewhere in this suite:
#   - wait_for_full_boot()'s bounded-poll-on-log-marker pattern:
#     container_boot_spec.sh.
#   - unique_instance_name()'s per-run-unique naming (avoids two concurrent
#     `make test.integration` runs colliding on the same instance):
#     test/integration/support/unique-instance-name.sh, and this suite's
#     docker_proxy_start_drift_spec.sh for the named-instance
#     create/stop/start/delete shape.
Describe 'Firewall handshake survives repeated stop/start restarts (regression: 2ST6)' integration
  instance_name="$(unique_instance_name fw-handshake-restart)"
  container_name="ai-sandbox-${instance_name}"
  startup_log="./.ai-sandbox.${instance_name}.log"

  # AI_SANDBOX_FIREWALL_WAIT_TIMEOUT defaults to 60s and the reported failure
  # fires at ~66s; wait comfortably past both before asserting the container
  # is still running.
  post_boot_margin_secs=80

  create_instance() {
    # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: `create` in mirror mode runs
    # check_host_plugin_conflicts() (src/plugin-conflicts.sh), which would
    # otherwise fail this test on any host with a live claude/plugin-worker
    # process -- an environmental precondition unrelated to what this test
    # verifies, matching every other create/start/enter call in this suite.
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet \
      2> "${startup_log}" || {
      cat "${startup_log}" >&2
      echo "Instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  delete_instance() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
  }
  # Unconditional teardown regardless of which assertion failed, mirroring
  # this suite's existing cleanup style (e.g. docker_proxy_start_drift_spec.sh).
  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  # Poll (bounded) until the container's own boot log reports the
  # legacy-cont-init stage's terminal success marker, or until the container
  # stops running (whichever comes first). Mirrors container_boot_spec.sh's
  # wait_for_full_boot() exactly. Under the pre-fix bug, 03-init-firewall
  # blocks every later cont-init.d stage (including the one that logs this
  # marker) for the full AI_SANDBOX_FIREWALL_WAIT_TIMEOUT before exiting 1,
  # so this marker never appears on a broken restart -- the container-running
  # check below catches that case as soon as s6-overlay halts the container.
  wait_for_full_boot() {
    local name="$1" max_secs="${2:-90}" elapsed=0
    while [ "${elapsed}" -lt "${max_secs}" ]; do
      if docker logs "${name}" 2>&1 | grep -q 'legacy-services successfully started'; then
        return 0
      fi
      if [ "$(docker inspect -f '{{.State.Running}}' "${name}" 2>/dev/null)" != 'true' ]; then
        return 1
      fi
      sleep 1
      elapsed=$((elapsed + 1))
    done
    return 1
  }

  container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = 'true' ]
  }

  # Stop then start the same instance. Shared by both restart-cycle Describe
  # blocks below so the SAME instance/volume is exercised twice in a row, per
  # the followup's explicit requirement to rule out a fix that merely shifts
  # the failure to the second restart.
  restart_once() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" stop --quiet \
      2>> "${startup_log}" || return 1
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" start --quiet \
      2>> "${startup_log}" || return 1
  }

  Describe 'fresh create (regression guard: no regression from this change)'
    It 'boots cleanly and reaches a fully-booted, running state'
      When call wait_for_full_boot "${container_name}" 90
      The status should be success
    End

    It 'stays running afterward'
      When call container_running "${container_name}"
      The status should be success
    End
  End

  Describe 'first stop/start cycle (the reported failure: stale expected-token read by the sidecar before this boot overwrites it)'
    BeforeAll 'restart_once'

    It 'boots cleanly after the restart instead of timing out on a stale handshake token'
      When call wait_for_full_boot "${container_name}" 90
      The status should be success
    End

    It 'is still running well past the ~66s mark that currently fails, verified via docker inspect (not start''s own exit code)'
      sleep "${post_boot_margin_secs}"
      When call container_running "${container_name}"
      The status should be success
    End
  End

  Describe 'second stop/start cycle on the SAME instance (rules out a fix that merely shifts the failure to the second restart)'
    BeforeAll 'restart_once'

    It 'boots cleanly after the second restart'
      When call wait_for_full_boot "${container_name}" 90
      The status should be success
    End

    It 'is still running well past the ~66s mark after the second restart too'
      sleep "${post_boot_margin_secs}"
      When call container_running "${container_name}"
      The status should be success
    End
  End
End
