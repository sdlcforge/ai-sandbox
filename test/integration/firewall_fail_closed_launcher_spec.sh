# shellcheck shell=bash
#
# Launcher-path regression coverage for followup FCGy (plan decided-followups,
# phase 1 task 002: independent verification of task 001's fail-closed halt).
#
# firewall_fail_closed_spec.sh proves the halt through a raw `docker run` of
# the image. This spec proves it through the real launcher and compose
# wiring, where the firewall-init sidecar IS present, runs, and fails:
#
#   - `start` after `stop` (the container's writable layer still holds the
#     previous, successful boot's firewall confirmation file, and the
#     launcher's reset_firewall_handshake() runs first);
#   - `fix-ssh`, which force-recreates both the ai-sandbox container and the
#     sidecar;
#   - recovery: once the sidecar works again, a plain `start` boots fully.
#
# The success-path controls (create, idempotent start, stop/start) are
# covered by container_boot_spec.sh, firewall_handshake_restart_spec.sh, and
# firewall_handshake_idempotent_start_spec.sh; this spec only re-checks the
# create boot it builds on.
#
# How the sidecar is made to fail, deterministically and without a scratch
# image or compose override: the instance's own handshake volume gets a
# DIRECTORY named expected-token. 03-init-firewall's `mv` of its fresh token
# then lands inside that directory, and the sidecar
# (docker/init-firewall-sidecar.sh), after applying its baseline, sees
# expected-token exist, fails to `cat` it, and exits nonzero under `set -e`
# without writing a marker -- a present-but-failing sidecar. The launcher's
# reset_firewall_handshake() uses `rm -f`, which cannot remove a directory, so
# the sabotage survives the reset (the launcher warns and carries on). If
# that reset ever learns to remove directories, the failure examples below
# fail loudly (the container boots) rather than passing vacuously.
#
# Timing: the launcher does not pass AI_SANDBOX_FIREWALL_WAIT_TIMEOUT into the
# container, so each failing boot waits out 03's default 60s before it halts.
#
# Phase 2 task 003 (followup fFSX) landed wait_for_container_ready()
# (src/utils.sh): `start`/`fix-ssh` now block until this halt actually
# happens and then exit nonzero, rather than returning immediately the way
# they did when this spec was first written. stop_sabotage_start() and
# fix_ssh_with_sabotage() below measure elapsed time around the (now
# blocking) launcher call itself, and their Describe blocks assert the
# nonzero exit and the firewall diagnostic alongside the existing
# container-state assertions.
Describe 'launcher-path fail-closed halt when the firewall-init sidecar fails (FCGy)' integration
  instance_name="$(unique_instance_name fw-failclosed-launch)"
  container_name="ai-sandbox-${instance_name}"
  sidecar_name="${container_name}-firewall-init-1"
  handshake_volume="${container_name}_firewall-handshake"
  launcher_log="./.ai-sandbox.${instance_name}.log"
  # 03's default wait (60s) + s6-overlay's shutdown grace (S6_KILL_GRACETIME,
  # 3s) + headroom for s6's own boot and the launcher's `up -d`. Tied to the
  # wait timeout, not to the remaining stages, which must not run at all.
  halt_bound_secs=90
  state_dir="${TMPDIR:-/tmp}/${instance_name}.state"

  launcher() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "$@" 2>> "${launcher_log}"
  }

  create_instance() {
    mkdir -p "${state_dir}"
    launcher instances create "${instance_name}" --quiet >/dev/null || {
      cat "${launcher_log}" >&2
      echo "Instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  delete_instance() {
    launcher "${instance_name}" delete --quiet >/dev/null 2>&1 || true
    rm -rf "${state_dir}" "${launcher_log}"
  }

  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  container_image() {
    docker inspect -f '{{.Config.Image}}' "${container_name}"
  }

  # Root shell snippet against the instance's handshake volume (0700,
  # root-owned), from a throwaway container of the instance's own image.
  on_handshake_volume() {
    docker run --rm -u root --entrypoint sh \
      -v "${handshake_volume}:/var/lib/ai-sandbox-firewall" "$(container_image)" -c "$1"
  }
  sabotage_sidecar() {
    on_handshake_volume 'rm -f /var/lib/ai-sandbox-firewall/expected-token && mkdir /var/lib/ai-sandbox-firewall/expected-token'
  }
  repair_sidecar() {
    on_handshake_volume 'rm -rf /var/lib/ai-sandbox-firewall/expected-token'
  }

  # Logs from the container's CURRENT boot only (`docker logs` accumulates
  # across starts, and the earlier boots here succeeded).
  logs_this_boot() {
    local started
    started="$(docker inspect -f '{{.State.StartedAt}}' "${container_name}" 2>/dev/null)" || return 1
    docker logs --since "${started}" "${container_name}" 2>&1
  }

  # Poll until the current boot logs its full-boot marker. Fails if the
  # container stops first or the bound runs out.
  wait_for_full_boot() {
    local elapsed=0
    while [ "${elapsed}" -lt 90 ]; do
      logs_this_boot | grep -q 'legacy-services successfully started' && return 0
      [ "$(docker inspect -f '{{.State.Running}}' "${container_name}" 2>/dev/null)" = 'true' ] || return 1
      sleep 1
      elapsed=$((elapsed + 1))
    done
    return 1
  }

  # Poll until the container is no longer running; writes the whole seconds
  # waited to $1. Returns 0 either way so the examples assert the real state.
  wait_until_stopped() {
    local out="$1" elapsed=0
    while [ "${elapsed}" -lt 150 ]; do
      [ "$(docker inspect -f '{{.State.Running}}' "${container_name}" 2>/dev/null)" = 'false' ] && break
      sleep 1
      elapsed=$((elapsed + 1))
    done
    printf '%s\n' "${elapsed}" > "${out}"
    return 0
  }

  halted_within_bound() {
    local elapsed
    elapsed="$(cat "$1")"
    printf 'stopped after ~%ss (bound %ss)\n' "${elapsed}" "${halt_bound_secs}"
    [ -n "${elapsed}" ] && [ "${elapsed}" -le "${halt_bound_secs}" ]
  }

  container_state() {
    docker inspect -f '{{.State.Running}} {{.State.Status}} {{.State.ExitCode}}' "${container_name}"
  }

  # The sidecar container is restarted, not recreated, by `up -d`, so its
  # logs also accumulate: scope them to its latest run.
  sidecar_evidence() {
    local started
    docker inspect -f 'sidecar-exit={{.State.ExitCode}}' "${sidecar_name}" 2>&1
    started="$(docker inspect -f '{{.State.StartedAt}}' "${sidecar_name}" 2>/dev/null)" || return 1
    docker logs --since "${started}" "${sidecar_name}" 2>&1
  }

  try_exec_session() {
    docker exec "${container_name}" sh -c 'echo REACHED' 2>&1
  }

  # fix-ssh refuses to run without a reachable host SSH agent (ssh_preflight,
  # src/utils.sh); its examples are skipped on such hosts.
  no_ssh_agent() {
    [ -z "${SSH_AUTH_SOCK:-}" ] && return 0
    [ -S "${SSH_AUTH_SOCK}" ] || return 0
    local rc=0
    ssh-add -l >/dev/null 2>&1 || rc=$?
    [ "${rc}" -eq 2 ]
  }

  Describe 'control: the create boot'
    It 'boots fully with every stage run'
      When call wait_for_full_boot
      The status should be success
    End
  End

  Describe 'start after stop, with the sidecar failing'
    stop_sabotage_start() {
      launcher "${instance_name}" stop --quiet >/dev/null || return 1
      sabotage_sidecar || return 1
      # start now blocks on wait_for_container_ready() (fFSX) until the
      # container actually stops, so the elapsed time around THIS call is
      # the real halt-bound measurement -- there is no separate race to
      # poll for afterward the way there was before fFSX landed.
      local start_ts end_ts rc=0
      start_ts=$(date +%s)
      launcher "${instance_name}" start --quiet >/dev/null || rc=$?
      end_ts=$(date +%s)
      printf '%s\n' "${rc}" > "${state_dir}/start.exit"
      printf '%s\n' "$((end_ts - start_ts))" > "${state_dir}/start.elapsed"
    }
    BeforeAll 'stop_sabotage_start'

    It 'the sidecar ran and exited nonzero without a marker'
      When call sidecar_evidence
      The output should include 'default-deny in place'
      The output should include 'expected-token: Is a directory'
      The output should not include 'sidecar-exit=0'
      The output should not include 'applied and verified'
    End

    It 'halts the container, nonzero'
      When call container_state
      The output should start with 'false exited'
      The output should not include 'exited 0'
    End

    It 'halted within the bound'
      When call halted_within_bound "${state_dir}/start.elapsed"
      The output should include 'stopped after'
      The status should be success
    End

    It 'start itself exits nonzero instead of reporting success on a boot that then halts (fFSX)'
      # Phase 1 task 002's adversarial verification (scenario L1) found that
      # `start` used to exit 0 here. wait_for_container_ready() closes that.
      When call cat "${state_dir}/start.exit"
      The output should not equal '0'
    End

    It "start's own diagnostic names the firewall as the likely cause"
      When call cat "${launcher_log}"
      The output should include "stopped while it was still initializing"
      The output should include 'egress firewall could not be confirmed'
      The output should include "docker logs ${container_name}"
    End

    It 'the previous boot confirmation did not open the gate: no stage after 03 ran, no service started'
      When call logs_this_boot
      The output should include 'refusing to start the sandbox without a confirmed egress firewall'
      The output should include '[04-write-credentials] not running: 03-init-firewall did not confirm the egress firewall'
      The output should include '[11-flow-tools-provision] not running: 03-init-firewall did not confirm the egress firewall'
      The output should not include 'egress firewall confirmed applied'
      The output should not include 'legacy-services successfully started'
    End

    It 'leaves no session reachable after the halt'
      When call try_exec_session
      The output should not include 'REACHED'
      The status should not be success
    End
  End

  Describe 'fix-ssh (force-recreate of both containers), with the sidecar still failing'
    fix_ssh_with_sabotage() {
      no_ssh_agent && return 0
      docker inspect -f '{{.Id}}' "${container_name}" > "${state_dir}/pre-fixssh.id"
      # As with start above (fFSX), fix-ssh now blocks on
      # wait_for_container_ready() until the recreated container actually
      # stops, so the elapsed time around THIS call is the real halt-bound
      # measurement.
      local start_ts end_ts rc=0
      start_ts=$(date +%s)
      launcher "${instance_name}" fix-ssh --quiet >/dev/null || rc=$?
      end_ts=$(date +%s)
      printf '%s\n' "${rc}" > "${state_dir}/fixssh.exit"
      printf '%s\n' "$((end_ts - start_ts))" > "${state_dir}/fixssh.elapsed"
    }
    BeforeAll 'fix_ssh_with_sabotage'

    recreated() {
      local before after
      before="$(cat "${state_dir}/pre-fixssh.id")"
      after="$(docker inspect -f '{{.Id}}' "${container_name}")"
      [ -n "${before}" ] && [ -n "${after}" ] && [ "${before}" != "${after}" ]
    }

    It 'recreated the ai-sandbox container'
      Skip if 'no reachable host SSH agent (fix-ssh refuses to run)' no_ssh_agent
      When call recreated
      The status should be success
    End

    It 'halts the recreated container, nonzero'
      Skip if 'no reachable host SSH agent (fix-ssh refuses to run)' no_ssh_agent
      When call container_state
      The output should start with 'false exited'
      The output should not include 'exited 0'
    End

    It 'halted within the bound'
      Skip if 'no reachable host SSH agent (fix-ssh refuses to run)' no_ssh_agent
      When call halted_within_bound "${state_dir}/fixssh.elapsed"
      The output should include 'stopped after'
      The status should be success
    End

    It 'fix-ssh itself exits nonzero instead of reporting success on a boot that then halts (fFSX)'
      # Phase 1 task 002's adversarial verification (scenario L2) found that
      # `fix-ssh` used to exit 0 here. wait_for_container_ready() closes that.
      Skip if 'no reachable host SSH agent (fix-ssh refuses to run)' no_ssh_agent
      When call cat "${state_dir}/fixssh.exit"
      The output should not equal '0'
    End

    It 'no stage after 03 ran and no service started'
      Skip if 'no reachable host SSH agent (fix-ssh refuses to run)' no_ssh_agent
      When call logs_this_boot
      The output should include 'refusing to start the sandbox without a confirmed egress firewall'
      The output should include '[04-write-credentials] not running: 03-init-firewall did not confirm the egress firewall'
      The output should not include 'legacy-services successfully started'
    End
  End

  Describe 'recovery: start once the sidecar works again'
    repair_and_start() {
      repair_sidecar || return 1
      launcher "${instance_name}" start --quiet >/dev/null || return 1
    }
    BeforeAll 'repair_and_start'

    It 'boots fully with every stage run'
      When call wait_for_full_boot
      The status should be success
    End

    It 'the gate opened for this boot'
      When call logs_this_boot
      The output should include 'egress firewall confirmed applied'
      The output should not include 'not running: 03-init-firewall did not confirm'
    End
  End
End
