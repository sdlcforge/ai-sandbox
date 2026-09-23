# shellcheck shell=bash
# shellcheck disable=SC2016 # findmnt's script arg is sent unexpanded, to expand inside the container
#
# Regression coverage for followup fFSX (plan decided-followups, phase 2 task
# 003): `start`/`enter`/`instances create`/`fix-ssh` must not return -- or
# attach -- before this boot's whole cont-init.d chain has actually
# completed. Before this task, `docker compose up -d` (and so the launcher
# command wrapping it) returned as soon as the container process started,
# well before 02-overlay-config's `~/.config` overlay mount, 03-init-firewall's
# handshake, and every later stage had run -- see docs/next-steps.md's
# (now-removed) "Boot-window race" entry and
# test/integration/config_overlay_ownership_spec.sh's own header comment for
# a documented instance of the race this closes.
#
# This spec proves the fix through the real launcher: a probe run
# IMMEDIATELY after `start` returns, with no extra polling of its own,
# checks state that only exists once the chain has actually finished
# (docker/rootfs/etc/cont-init.d/12-mark-boot-complete's marker, and the
# `~/.config` overlay mount). The forced-firewall-failure case (`start`
# exiting nonzero with the diagnostic instead of hanging until the full
# ready-timeout) is covered by
# test/integration/firewall_fail_closed_launcher_spec.sh, which already
# exercises the real launcher against a sabotaged sidecar; this file does
# not duplicate that scenario.
Describe 'start blocks until this boot'"'"'s cont-init chain completes (fFSX)' integration
  instance_name="$(unique_instance_name start-ready-wait)"
  container_name="ai-sandbox-${instance_name}"
  launcher_log="./.ai-sandbox.${instance_name}.log"

  launcher() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "$@" 2>>"${launcher_log}"
  }

  create_instance() {
    launcher instances create "${instance_name}" --quiet >/dev/null || {
      cat "${launcher_log}" >&2
      echo "Instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  delete_instance() {
    launcher "${instance_name}" delete --quiet >/dev/null 2>&1 || true
    rm -f "${launcher_log}"
  }

  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  config_overlay_fstype() {
    launcher "${instance_name}" user-exec zsh -c 'findmnt -n -o FSTYPE "$HOME/.config"' 2>/dev/null
  }
  boot_complete_marker_present() {
    docker exec -u root "${container_name}" test -f /var/lib/ai-sandbox-firewall/boot-complete
  }

  Describe 'repeated stop/start (matches the task doc'"'"'s manual check)'
    # Five stop/start cycles, each followed IMMEDIATELY by the probes above
    # with no extra sleep or poll -- if `start` returned before the chain
    # finished, at least one of five would very likely catch the overlay
    # still absent or the marker still missing, since 02-overlay-config's
    # mount and 12-mark-boot-complete's write are real, measurable work
    # that `up -d` alone does not wait for.
    run_five_cycles() {
      local i
      for i in 1 2 3 4 5; do
        launcher "${instance_name}" stop --quiet >/dev/null || {
          echo "cycle ${i}: stop failed"
          return 1
        }
        launcher "${instance_name}" start --quiet >/dev/null || {
          echo "cycle ${i}: start exited nonzero on a boot that should have succeeded"
          return 1
        }
        case "$(config_overlay_fstype)" in
          overlay) : ;;
          *)
            echo "cycle ${i}: ~/.config overlay not mounted immediately after start returned"
            return 1
            ;;
        esac
        boot_complete_marker_present || {
          echo "cycle ${i}: cont-init completion marker absent immediately after start returned"
          return 1
        }
      done
      echo "5/5 cycles: overlay mounted and completion marker present immediately after start returned"
    }

    It 'the ~/.config overlay is mounted and the completion marker is present every time, right after start returns'
      When call run_five_cycles
      The output should include '5/5 cycles'
      The status should be success
    End
  End

  Describe 'idempotent start against an already-running, unchanged instance'
    # Runs after the cycles above, which leave the instance running with no
    # config-changing flags -- the common "just reconnect" case
    # should_reset_firewall_handshake() (src/utils.sh) already treats as a
    # no-op `up -d`. wait_for_container_ready() must see the still-valid
    # marker on its very first check and return without sleeping.
    idempotent_start_is_prompt() {
      local start_ts end_ts elapsed
      start_ts=$(date +%s)
      launcher "${instance_name}" start --quiet >/dev/null || return 1
      end_ts=$(date +%s)
      elapsed=$((end_ts - start_ts))
      printf 'elapsed=%ss\n' "${elapsed}"
      # Generous bound: an idempotent `up -d` plus one docker exec poll,
      # nowhere near AI_SANDBOX_FIREWALL_WAIT_TIMEOUT's default 60s -- this
      # is checking "did not wait out a real chain", not micro-timing.
      [ "${elapsed}" -le 20 ]
    }

    It 'returns promptly, without waiting out any part of the firewall/cont-init timeout budget'
      When call idempotent_start_is_prompt
      The output should include 'elapsed='
      The status should be success
    End
  End
End
