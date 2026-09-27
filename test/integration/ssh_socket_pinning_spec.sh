# shellcheck shell=bash
#
# Real-Docker integration coverage for
# plan/phase-02-ssh-socket-pinning/002-ssh-rotation-integration-specs.md,
# proving select_ssh_render_source()'s (src/utils.sh) SSH render-source
# pinning end to end, against the rules in
# plan/notes/resolved-design.md's "SSH render source selection (phase 2)"
# table:
#
#   - a rotated host SSH_AUTH_SOCK no longer recreates a RUNNING instance
#     (pins to the recorded socket unconditionally), and
#     warn_if_ssh_mount_stale() now fires on `start` (not just `attach`);
#   - the same holds for a STOPPED instance whose recorded socket is still
#     live;
#   - `fix-ssh` still adopts whatever is live right now, on either state;
#   - a STOPPED instance whose recorded socket has died falls through to the
#     live value -- silently recreating (no consent gate exists yet; that is
#     phase 3's job, see plan/notes/resolved-design.md's "Consent gate
#     (phase 3)" section and stopped_start_identity_spec.sh's own header
#     comment) when the live value is itself live, or failing closed with the
#     shared "Host SSH agent is not reachable." message when it isn't --
#     never rendering a dead path into Docker's raw `runc`/OCI mount error
#     (plan/notes/ssh-bind-source-liveness.md, Q1/Q2).
#
# Private test agents only, never the invoking user's own SSH_AUTH_SOCK
# (Requirement 1): every agent below is started with `ssh-agent -a <path>`
# against a throwaway ed25519 key generated fresh for this spec run, so
# "agent reachable" (the throwaway key is listed) and "no agent" are always
# unambiguous, independent of whatever the host's own real agent is doing.
#
# Socket location caveat (Requirement 2, from
# plan/notes/ssh-bind-source-liveness.md's own "Socket location (important
# harness caveat)" section): a unix socket created under this agent's own
# scratchpad (/private/tmp/claude-*) comes through inside the container as an
# empty directory, even while live -- cont-init logs
# "... is not a socket" and in-container ssh-add -l reports "Permission
# denied". A socket under /Users/... forwards correctly. SOCK_DIR below is
# therefore rooted at /Users/$(id -un), never $TMPDIR -- and the very first
# example in this file is a sanity check (docker exec ... stat -c %F) that
# fails loudly, rather than letting every following assertion pass
# vacuously, if that assumption ever stops holding on the test host.
#
# Requirement 3: every in-container `ssh-add -l` below is wrapped in
# `timeout 10` -- booting a container against a stale (but still `-S`-true)
# socket file hangs rather than failing
# (plan/notes/ssh-bind-source-liveness.md, Q1(e)).
#
# Grouping (Requirement 5): each `create` is slow, so this file uses the
# fewest instances that keep the six required examples independent --
# three, not six:
#   - "a running container" (run_* below) -- covers the running-rotation
#     example, then chains fix-ssh's live-socket adoption and the
#     running/dead-recorded/no-drift no-op off the SAME instance, in
#     sequence (each step's assertions read the state the previous step
#     left behind).
#   - "a stopped container, recorded socket still live" (sl_* below) -- the
#     stopped rotation example.
#   - "a stopped container whose recorded socket has died" (sd_* below) --
#     covers the both-dead (fail closed) example first, then revives a live
#     agent on the SAME instance for the recorded-dead/live-live
#     (recreate-and-adopt) example.
#
# Naming: every per-instance variable AND function below carries that
# instance's prefix (run_/sl_/sd_), and every nested-Describe-local one
# additionally carries its own sub-scope prefix (run_rot_/run_fix_/
# run_noop_, sd_bd_/sd_lr_) -- never a bare, reused name like
# "container_name" or "delete_instance". This mirrors
# stopped_start_identity_spec.sh's identity_*/profile_change_* precedent and
# its own header comment's explanation: bash has no per-Describe scoping,
# every top-level statement (including a function definition) runs once
# during ShellSpec's up-front tree-evaluation pass into one shared global
# namespace, so two Describes reusing the same name would silently clobber
# each other by the time any example actually runs, well after every
# Describe body's own assignments and function definitions have already
# executed in file order.
#
# Conventions mirrored from elsewhere in this suite:
#   - unique_instance_name()'s per-run-unique naming (test/spec_helper.sh):
#     firewall_handshake_restart_spec.sh and others.
#   - stderr+stdout redirected to a per-invocation log file, checked on
#     failure only: docker_proxy_explicit_profile_override_spec.sh.
#   - A `${TMPDIR:-/tmp}/<instance>.state` scratch directory for
#     inter-example state, cleaned up in AfterAll:
#     firewall_fail_closed_launcher_spec.sh's state_dir.
#   - Capturing "before" container state to a state FILE inside a
#     BeforeAll-run function, not a bare Describe-level assignment (which
#     would run during ShellSpec's up-front tree-evaluation pass, before any
#     BeforeAll hook, and capture stale/empty state): same precedent.
#   - The `.Id` snapshot pattern: profiles_label_start_no_recreate_spec.sh.
#   - `fix-ssh` coverage: docker_proxy_fix_ssh_explicit_override_spec.sh.
#   - `delete --quiet --yes` in AfterAll (Requirement 5).
Describe 'SSH_AUTH_SOCK rotation, pinning, and fix-ssh adoption (phase-02-ssh-socket-pinning/002)' integration
  # --- Shared fixtures: a forwarding-capable socket directory, a throwaway
  # key, and private-test-agent bookkeeping, for every instance below. ---
  #
  # This assignment (like unique_instance_name() calls elsewhere in this
  # suite) runs directly in the Describe body during ShellSpec's up-front
  # tree-evaluation pass, not inside a hook -- so `exit 1` (not `return 1`)
  # is correct here.
  SOCK_DIR="$(mktemp -d "/Users/$(id -un)/.ai-sandbox-test-sock.XXXXXX")" || exit 1
  THROWAWAY_KEY="${SOCK_DIR}/throwaway_key"
  AGENT_PIDS_FILE="${SOCK_DIR}/agent-pids"
  ssh-keygen -t ed25519 -f "${THROWAWAY_KEY}" -N '' -C ai-sandbox-ssh-rot-test-key -q || exit 1
  : > "${AGENT_PIDS_FILE}"

  # spawn_test_agent LABEL -- starts a private ssh-agent bound to
  # SOCK_DIR/LABEL.sock, adds the shared throwaway key to it, and records its
  # pid both to AGENT_PIDS_FILE (so the final AfterAll below can kill every
  # test agent, per Requirement 2) and to SOCK_DIR/LABEL.pid (so
  # kill_test_agent, below, can target this one agent specifically later).
  # Echoes the socket path on success. Genuinely shared (unprefixed) across
  # every instance below -- deliberately, unlike the per-instance
  # names/functions this file otherwise prefixes.
  spawn_test_agent() {
    local label="$1" sockpath out pid
    sockpath="${SOCK_DIR}/${label}.sock"
    out="$(ssh-agent -a "${sockpath}")" || return 1
    pid="$(printf '%s\n' "${out}" | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')"
    [ -n "${pid}" ] || return 1
    printf '%s\n' "${pid}" >> "${AGENT_PIDS_FILE}"
    printf '%s\n' "${pid}" > "${SOCK_DIR}/${label}.pid"
    SSH_AUTH_SOCK="${sockpath}" ssh-add "${THROWAWAY_KEY}" >/dev/null 2>&1 || return 1
    printf '%s\n' "${sockpath}"
  }

  # kill_test_agent LABEL -- SIGTERMs the agent spawn_test_agent started for
  # LABEL and waits (bounded, 10s) for its socket file to actually disappear.
  # macOS ssh-agent removes its own socket on SIGTERM
  # (plan/notes/ssh-bind-source-liveness.md, Q3) but not synchronously with
  # signal delivery, and the dead-recorded-socket examples below depend on
  # the path genuinely failing `-S` by the time they re-invoke the CLI.
  kill_test_agent() {
    local label="$1" pid waited=0
    pid="$(cat "${SOCK_DIR}/${label}.pid" 2>/dev/null)"
    if [ -n "${pid}" ]; then
      kill -TERM "${pid}" 2>/dev/null
    fi
    while [ -S "${SOCK_DIR}/${label}.sock" ] && [ "${waited}" -lt 10 ]; do
      sleep 1
      waited=$((waited + 1))
    done
  }

  # Kills every test agent spawned above (Requirement 2's AfterAll cleanup)
  # and removes SOCK_DIR. Registered as the outermost AfterAll, so it runs
  # last, after every nested instance's own AfterAll has already deleted its
  # sandbox instance.
  cleanup_shared_fixtures() {
    local pid
    while IFS= read -r pid; do
      if [ -n "${pid}" ]; then
        kill -TERM "${pid}" 2>/dev/null
      fi
    done < "${AGENT_PIDS_FILE}"
    rm -rf "${SOCK_DIR}"
  }
  AfterAll 'cleanup_shared_fixtures'

  Describe 'a running container'
    run_instance_name="$(unique_instance_name ssh-rot-run)" || exit 1
    run_container_name="ai-sandbox-${run_instance_name}"
    run_state_dir="${TMPDIR:-/tmp}/${run_instance_name}.state"
    run_create_log="./.ai-sandbox.${run_instance_name}.create.log"
    run_sanity_stat_file="${run_state_dir}/sanity-stat"

    run_create_with_agent_a() {
      mkdir -p "${run_state_dir}"
      local sock_a
      sock_a="$(spawn_test_agent "${run_instance_name}-a")" || {
        echo "failed to start test agent A" >&2
        return 1
      }
      printf '%s\n' "${sock_a}" > "${run_state_dir}/sock-a"
      # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: see firewall_handshake_restart_spec.sh's
      # identical comment -- avoids a spurious preflight failure on a host
      # with a live claude/plugin-worker process, unrelated to what this
      # spec verifies.
      SSH_AUTH_SOCK="${sock_a}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${run_instance_name}" --quiet \
        2> "${run_create_log}" || {
        cat "${run_create_log}" >&2
        echo "Instance '${run_instance_name}' failed to be created" >&2
        return 1
      }
    }
    BeforeAll 'run_create_with_agent_a'

    run_delete_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${run_instance_name}" delete --quiet --yes 2>/dev/null || true
      rm -rf "${run_state_dir}"
    }
    AfterAll 'run_delete_instance'

    run_container_id() {
      docker inspect -f '{{.Id}}' "${run_container_name}" 2>/dev/null
    }
    run_ssh_label() {
      docker inspect -f '{{index .Config.Labels "ai.sandbox.ssh-auth-sock-host"}}' "${run_container_name}" 2>/dev/null
    }
    run_in_container_ssh_add_l() {
      docker exec "${run_container_name}" timeout 10 ssh-add -l 2>&1
    }

    run_capture_sanity_stat() {
      docker exec "${run_container_name}" stat -c %F /run/ai-sandbox/ssh-auth.sock > "${run_sanity_stat_file}" 2>&1
    }
    BeforeAll 'run_capture_sanity_stat'

    It 'sanity: the private test-agent socket forwards into the container as a real socket, not an empty directory (Requirement 2 caveat)'
      The contents of file "${run_sanity_stat_file}" should eq 'socket'
    End

    Describe 'SSH_AUTH_SOCK rotates to a new agent while the container is running'
      run_rot_id_before_file="${run_state_dir}/id-before-b-start"
      run_rot_start_log="./.ai-sandbox.${run_instance_name}.start-b.log"

      run_rot_start_with_rotated_agent() {
        local sock_b
        sock_b="$(spawn_test_agent "${run_instance_name}-b")" || return 1
        printf '%s\n' "${sock_b}" > "${run_state_dir}/sock-b"
        run_container_id > "${run_rot_id_before_file}"
        SSH_AUTH_SOCK="${sock_b}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${run_instance_name}" start --quiet \
          > "${run_rot_start_log}" 2>&1 || {
          cat "${run_rot_start_log}" >&2
          return 1
        }
      }
      BeforeAll 'run_rot_start_with_rotated_agent'

      It 'succeeds'
        The contents of file "${run_rot_start_log}" should not include 'Error'
      End

      It 'leaves the container ID unchanged (pinned to the recorded socket, not recreated)'
        The value "$(run_container_id)" should eq "$(cat "${run_rot_id_before_file}")"
      End

      It 'produces no Compose "Recreate" for the ai-sandbox service'
        The contents of file "${run_rot_start_log}" should not include 'Recreate'
      End

      It 'warns that the host SSH_AUTH_SOCK has changed since the container was created'
        The contents of file "${run_rot_start_log}" should include 'warn: host SSH_AUTH_SOCK has changed since the container was created.'
      End
    End

    Describe 'fix-ssh adopts the rotated live socket'
      run_fix_id_before_file="${run_state_dir}/id-before-fixssh"
      run_fix_log="./.ai-sandbox.${run_instance_name}.fixssh.log"
      run_fix_ssh_add_file="${run_state_dir}/ssh-add-after-fixssh"

      run_fix_with_rotated_agent() {
        run_container_id > "${run_fix_id_before_file}"
        SSH_AUTH_SOCK="$(cat "${run_state_dir}/sock-b")" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${run_instance_name}" fix-ssh --quiet \
          > "${run_fix_log}" 2>&1 || {
          cat "${run_fix_log}" >&2
          return 1
        }
        run_in_container_ssh_add_l > "${run_fix_ssh_add_file}"
      }
      BeforeAll 'run_fix_with_rotated_agent'

      It 'succeeds'
        The contents of file "${run_fix_log}" should not include 'Error'
      End

      It 'recreates the container (adopts the live socket)'
        The value "$(run_container_id)" should not eq "$(cat "${run_fix_id_before_file}")"
      End

      It 'records the rotated socket as the new ai.sandbox.ssh-auth-sock-host label'
        The value "$(run_ssh_label)" should eq "$(cat "${run_state_dir}/sock-b")"
      End

      It 'lists the throwaway key inside the container (SSH actually works, timeout-wrapped per Requirement 3)'
        The contents of file "${run_fix_ssh_add_file}" should include 'ai-sandbox-ssh-rot-test-key'
      End
    End

    Describe 'the recorded socket then dies with no other drift: a running-container start is a no-op'
      run_noop_id_before_file="${run_state_dir}/id-before-dead-start"
      run_noop_start_log="./.ai-sandbox.${run_instance_name}.dead-start.log"
      run_noop_exit_file="${run_state_dir}/dead-start.exit"

      run_noop_kill_recorded_agent_and_restart() {
        run_container_id > "${run_noop_id_before_file}"
        kill_test_agent "${run_instance_name}-b"
        local rc=0
        SSH_AUTH_SOCK="$(cat "${run_state_dir}/sock-b")" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${run_instance_name}" start --quiet \
          > "${run_noop_start_log}" 2>&1 || rc=$?
        printf '%s\n' "${rc}" > "${run_noop_exit_file}"
      }
      BeforeAll 'run_noop_kill_recorded_agent_and_restart'

      It 'exits 0'
        The contents of file "${run_noop_exit_file}" should eq '0'
      End

      It 'leaves the container ID unchanged (pinning a dead recorded socket on a running, matching container is a no-op)'
        The value "$(run_container_id)" should eq "$(cat "${run_noop_id_before_file}")"
      End
    End
  End

  Describe 'a stopped container, recorded socket still live'
    sl_instance_name="$(unique_instance_name ssh-rot-stop-live)" || exit 1
    sl_container_name="ai-sandbox-${sl_instance_name}"
    sl_state_dir="${TMPDIR:-/tmp}/${sl_instance_name}.state"
    sl_create_log="./.ai-sandbox.${sl_instance_name}.create.log"
    sl_stop_log="./.ai-sandbox.${sl_instance_name}.stop.log"
    sl_start_log="./.ai-sandbox.${sl_instance_name}.start.log"
    sl_id_before_file="${sl_state_dir}/id-before-start"

    sl_setup_stopped_instance() {
      mkdir -p "${sl_state_dir}"
      local sock_a sock_b
      sock_a="$(spawn_test_agent "${sl_instance_name}-a")" || return 1
      printf '%s\n' "${sock_a}" > "${sl_state_dir}/sock-a"
      SSH_AUTH_SOCK="${sock_a}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${sl_instance_name}" --quiet \
        2> "${sl_create_log}" || {
        cat "${sl_create_log}" >&2
        echo "Instance '${sl_instance_name}' failed to be created" >&2
        return 1
      }
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sl_instance_name}" stop --quiet --yes \
        > "${sl_stop_log}" 2>&1 || {
        cat "${sl_stop_log}" >&2
        return 1
      }
      # Agent A is deliberately left running here -- this scenario is
      # "recorded socket still live", not dead.
      sock_b="$(spawn_test_agent "${sl_instance_name}-b")" || return 1
      printf '%s\n' "${sock_b}" > "${sl_state_dir}/sock-b"
    }
    BeforeAll 'sl_setup_stopped_instance'

    sl_delete_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sl_instance_name}" delete --quiet --yes 2>/dev/null || true
      rm -rf "${sl_state_dir}"
    }
    AfterAll 'sl_delete_instance'

    sl_container_id() {
      docker inspect -f '{{.Id}}' "${sl_container_name}" 2>/dev/null
    }
    sl_container_running() {
      docker inspect -f '{{.State.Running}}' "${sl_container_name}" 2>/dev/null
    }

    Describe 'start with the rotated (live) agent while the previously-recorded agent A is still live'
      sl_rot_start_with_rotated_agent() {
        sl_container_id > "${sl_id_before_file}"
        SSH_AUTH_SOCK="$(cat "${sl_state_dir}/sock-b")" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sl_instance_name}" start --quiet \
          > "${sl_start_log}" 2>&1 || {
          cat "${sl_start_log}" >&2
          return 1
        }
      }
      BeforeAll 'sl_rot_start_with_rotated_agent'

      It 'succeeds'
        The contents of file "${sl_start_log}" should not include 'Error'
      End

      It 'leaves the container ID unchanged (pinned to the still-live recorded socket, not recreated)'
        The value "$(sl_container_id)" should eq "$(cat "${sl_id_before_file}")"
      End

      It 'produces no Compose "Recreate" for the ai-sandbox service'
        The contents of file "${sl_start_log}" should not include 'Recreate'
      End

      It 'warns that the host SSH_AUTH_SOCK has changed since the container was created'
        The contents of file "${sl_start_log}" should include 'warn: host SSH_AUTH_SOCK has changed since the container was created.'
      End

      It 'leaves the container running'
        The value "$(sl_container_running)" should eq 'true'
      End
    End
  End

  Describe 'a stopped container whose recorded socket has died'
    sd_instance_name="$(unique_instance_name ssh-rot-stop-dead)" || exit 1
    sd_container_name="ai-sandbox-${sd_instance_name}"
    sd_state_dir="${TMPDIR:-/tmp}/${sd_instance_name}.state"
    sd_create_log="./.ai-sandbox.${sd_instance_name}.create.log"
    sd_stop_log="./.ai-sandbox.${sd_instance_name}.stop.log"

    sd_setup_stopped_dead_instance() {
      mkdir -p "${sd_state_dir}"
      local sock_a
      sock_a="$(spawn_test_agent "${sd_instance_name}-a")" || return 1
      printf '%s\n' "${sock_a}" > "${sd_state_dir}/sock-a"
      SSH_AUTH_SOCK="${sock_a}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${sd_instance_name}" --quiet \
        2> "${sd_create_log}" || {
        cat "${sd_create_log}" >&2
        echo "Instance '${sd_instance_name}' failed to be created" >&2
        return 1
      }
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sd_instance_name}" stop --quiet --yes \
        > "${sd_stop_log}" 2>&1 || {
        cat "${sd_stop_log}" >&2
        return 1
      }
      kill_test_agent "${sd_instance_name}-a"
    }
    BeforeAll 'sd_setup_stopped_dead_instance'

    sd_delete_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sd_instance_name}" delete --quiet --yes 2>/dev/null || true
      rm -rf "${sd_state_dir}"
    }
    AfterAll 'sd_delete_instance'

    sd_container_id() {
      docker inspect -f '{{.Id}}' "${sd_container_name}" 2>/dev/null
    }
    sd_container_status() {
      docker inspect -f '{{.State.Status}}' "${sd_container_name}" 2>/dev/null
    }
    sd_ssh_label() {
      docker inspect -f '{{index .Config.Labels "ai.sandbox.ssh-auth-sock-host"}}' "${sd_container_name}" 2>/dev/null
    }
    sd_in_container_ssh_add_l() {
      docker exec "${sd_container_name}" timeout 10 ssh-add -l 2>&1
    }

    Describe 'both the recorded and live sockets are dead: start must fail closed, never rendering the dead path'
      sd_bd_id_before_file="${sd_state_dir}/id-before-both-dead"
      sd_bd_log="./.ai-sandbox.${sd_instance_name}.both-dead.log"
      sd_bd_exit_file="${sd_state_dir}/both-dead.exit"
      sd_bd_dead_sock="${SOCK_DIR}/never-existed-${sd_instance_name}.sock"

      sd_bd_start_with_both_dead() {
        sd_container_id > "${sd_bd_id_before_file}"
        local rc=0
        SSH_AUTH_SOCK="${sd_bd_dead_sock}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sd_instance_name}" start --quiet \
          > "${sd_bd_log}" 2>&1 || rc=$?
        printf '%s\n' "${rc}" > "${sd_bd_exit_file}"
      }
      BeforeAll 'sd_bd_start_with_both_dead'

      It 'exits 1'
        The contents of file "${sd_bd_exit_file}" should eq '1'
      End

      It "prints the shared 'host SSH agent is not reachable' message"
        The contents of file "${sd_bd_log}" should include 'Host SSH agent is not reachable.'
      End

      It 'never renders the dead path into a raw OCI/runc mount failure'
        The contents of file "${sd_bd_log}" should not include 'OCI runtime create failed'
      End

      It 'leaves the container ID unchanged'
        The value "$(sd_container_id)" should eq "$(cat "${sd_bd_id_before_file}")"
      End

      It 'leaves the container exited (untouched -- not recreated, not left "created")'
        The value "$(sd_container_status)" should eq 'exited'
      End
    End

    Describe 'the recorded socket is dead but a live agent is reachable: start recreates and adopts the live socket'
      sd_lr_id_before_file="${sd_state_dir}/id-before-live-recovers"
      sd_lr_log="./.ai-sandbox.${sd_instance_name}.live-recovers.log"
      sd_lr_exit_file="${sd_state_dir}/live-recovers.exit"
      sd_lr_ssh_add_file="${sd_state_dir}/ssh-add-after-recover"

      sd_lr_start_with_live_agent() {
        local sock_c rc=0
        sock_c="$(spawn_test_agent "${sd_instance_name}-c")" || return 1
        printf '%s\n' "${sock_c}" > "${sd_state_dir}/sock-c"
        sd_container_id > "${sd_lr_id_before_file}"
        SSH_AUTH_SOCK="${sock_c}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${sd_instance_name}" start --quiet \
          > "${sd_lr_log}" 2>&1 || rc=$?
        printf '%s\n' "${rc}" > "${sd_lr_exit_file}"
        sd_in_container_ssh_add_l > "${sd_lr_ssh_add_file}"
      }
      BeforeAll 'sd_lr_start_with_live_agent'

      It 'exits 0'
        The contents of file "${sd_lr_exit_file}" should eq '0'
      End

      It 'recreates the container (adopts the live socket, since the recorded one was dead)'
        The value "$(sd_container_id)" should not eq "$(cat "${sd_lr_id_before_file}")"
      End

      It 'records the live socket as the new ai.sandbox.ssh-auth-sock-host label'
        The value "$(sd_ssh_label)" should eq "$(cat "${sd_state_dir}/sock-c")"
      End

      It 'lists the throwaway key inside the container (SSH actually works, timeout-wrapped per Requirement 3)'
        The contents of file "${sd_lr_ssh_add_file}" should include 'ai-sandbox-ssh-rot-test-key'
      End
    End
  End
End
