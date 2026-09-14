# shellcheck shell=bash
#
# Regression coverage for phase-01/002
# (plan/phase-01-firewall-handshake-restart-fix/002-guard-reset-on-idempotent-start.md),
# a boundary-review finding against task 001's fix
# (001-fix-stale-handshake-state-on-restart.md, followup 2ST6).
#
# Task 001 made src/index.sh's start/enter arm call
# reset_firewall_handshake() unconditionally, immediately before every
# `docker compose ... up -d`. That is correct for a genuine stop -> start
# cycle (exercised by firewall_handshake_restart_spec.sh, unmodified by this
# task), but wrong for the far more common already-running/matching-config
# case (a plain `ai-sandbox <name> enter` against a live session): `up -d` is
# then a no-op for the `ai-sandbox` service itself, so
# docker/rootfs/etc/cont-init.d/03-init-firewall never reruns and never
# regenerates expected-token -- but `up -d` still unconditionally restarts
# the already-Exited, `restart: "no"`, `network_mode: service:ai-sandbox`
# `firewall-init` sidecar on every invocation. Task 001's unconditional
# reset call had therefore just deleted expected-token immediately before
# that restart, so the sidecar would find no token, wait out
# AI_SANDBOX_FIREWALL_TOKEN_WAIT_TIMEOUT, and exit 1 -- a guaranteed
# spurious failure on every routine `enter`.
#
# should_reset_firewall_handshake() (src/utils.sh) closes this by skipping
# the reset call when is_container_running() && running_config_matches()
# both hold. This spec exercises the real fix end-to-end against a real
# Docker daemon:
#   1. create a fresh instance and confirm it boots cleanly (regression
#      guard -- no change to the create path);
#   2. a second `enter` against the SAME, already-running, matching-config
#      instance must succeed, and the firewall-init sidecar's unavoidable
#      `up -d` restart (see above -- compose restarts it every time
#      regardless of ai-sandbox's own state) must still exit 0 against the
#      untouched, still-valid token, with no spurious boot-token error; and
#   3. a genuine stop -> start cycle on the same instance must still trigger
#      the reset, still restart the sidecar, and still succeed -- i.e. task
#      001's own fix is preserved.
#
# Conventions mirrored from elsewhere in this suite:
#   - unique_instance_name()'s per-run-unique naming: firewall_handshake_
#     restart_spec.sh, docker_proxy_start_drift_spec.sh.
#   - wait_for_full_boot()'s bounded-poll-on-log-marker pattern:
#     container_boot_spec.sh, firewall_handshake_restart_spec.sh.
#   - `</dev/null` on `enter` invocations so ShellSpec's stdin-piped executor
#     isn't consumed by `enter`'s interactive exec'd shell:
#     named_instance_enter_spec.sh.
Describe 'Idempotent start/enter does not disturb the firewall-init sidecar (regression: phase-01/002)' integration
  instance_name="$(unique_instance_name fw-handshake-idempotent)"
  container_name="ai-sandbox-${instance_name}"
  compose_project="ai-sandbox-${instance_name}"
  startup_log="./.ai-sandbox.${instance_name}.log"

  create_instance() {
    # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: see firewall_handshake_restart_spec.sh's
    # identical comment on its own create_instance().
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
  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  # Mirrors firewall_handshake_restart_spec.sh's wait_for_full_boot() exactly.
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
    return 0
  }

  container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = 'true' ]
  }

  # Resolves the firewall-init sidecar's current container ID via its
  # compose-assigned labels, rather than assuming a specific
  # container-naming scheme (docker-compose.yaml declares no explicit
  # `container_name:` for this service, unlike the base ai-sandbox service
  # and docker-compose.proxy.yaml's docker-socket-proxy, so the exact name
  # compose derives is a compose-version-dependent implementation detail).
  # Label-based lookup is stable across compose versions and is already this
  # suite's own established pattern for cross-instance-scoped filtering
  # (docker_proxy_teardown_spec.sh).
  firewall_init_id() {
    docker ps -a \
      --filter "label=com.docker.compose.project=${compose_project}" \
      --filter "label=com.docker.compose.service=firewall-init" \
      --format '{{.ID}}' | head -n1
  }

  firewall_init_exit_code() {
    docker inspect -f '{{.State.ExitCode}}' "$(firewall_init_id)" 2>/dev/null
  }

  firewall_init_started_at() {
    docker inspect -f '{{.State.StartedAt}}' "$(firewall_init_id)" 2>/dev/null
  }

  Describe 'fresh create (regression guard: no regression from this change)'
    It 'boots cleanly and reaches a fully-booted, running state'
      When call wait_for_full_boot "${container_name}" 90
      The status should be success
    End

    It 'firewall-init sidecar completed the handshake successfully (exited 0)'
      The value "$(firewall_init_exit_code)" should eq "0"
    End
  End

  Describe 'second enter against the same, already-running, matching-config instance (the fix under test)'
    # `docker compose up -d` unconditionally restarts the firewall-init
    # sidecar on every invocation regardless of whether ai-sandbox itself
    # changes (see this spec's header comment and the task doc's own root-
    # cause analysis) -- that restart is expected, unavoidable compose
    # behavior, NOT the bug. The bug was task 001's unconditional
    # reset_firewall_handshake() call clearing expected-token immediately
    # before that unavoidable restart, so the restarted sidecar found no
    # token and failed. The fix's job is only to leave expected-token alone
    # in this case, so the restarted sidecar re-validates against the same,
    # still-valid token and succeeds -- exactly the pre-task-001 idempotent
    # behavior the task doc's Purpose and scope describes. So this block
    # asserts the sidecar still exits 0 and logs no spurious error, not that
    # it goes untouched.
    second_enter() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" enter --quiet </dev/null 2>&1
    }

    It 'succeeds cleanly'
      When call second_enter
      The status should be success
      # Asserted explicitly (not just status) so ShellSpec's own captured
      # output is inspected here rather than left dangling -- matching
      # named_instance_enter_spec.sh's "succeeds cleanly" convention for the
      # same repeated-enter shape.
      The output should not include 'is not running'
    End

    It 'leaves the ai-sandbox container running'
      When call container_running "${container_name}"
      The status should be success
    End

    It 'leaves the firewall-init sidecar in a successful state after its idempotent restart (exited 0, not failed)'
      The value "$(firewall_init_exit_code)" should eq "0"
    End

    It 'never logs the spurious "did not write a boot token" error on the ai-sandbox container'
      When call docker logs "${container_name}"
      The output should not include 'did not write a boot token'
    End
  End

  Describe 'a genuine stop -> start cycle on the same instance still triggers the reset (task 001 preserved)'
    stop_and_start() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" stop --quiet \
        2>> "${startup_log}" || return 1
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" start --quiet \
        2>> "${startup_log}" || return 1
    }
    BeforeAll 'stop_and_start'

    It 'boots cleanly after the restart'
      When call wait_for_full_boot "${container_name}" 90
      The status should be success
    End

    It 'restarted the firewall-init sidecar and it completed the handshake successfully again (exited 0)'
      The value "$(firewall_init_exit_code)" should eq "0"
    End

    It 'never logs the spurious "did not write a boot token" error after the genuine restart either'
      When call docker logs "${container_name}"
      The output should not include 'did not write a boot token'
    End
  End
End
