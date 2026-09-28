# shellcheck shell=bash
#
# Regression coverage for followup 9bYu / 5bp3(c)
# (plan/phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle.md).
#
# Root cause (see the task doc's own Purpose and scope, and
# plan/notes/current-state-verification.md's "9bYu / 5bp3(c)" section): the
# `ai.sandbox.profiles` container label used to be populated only on
# `create` (`SANDBOX_PROFILES`, src/options.sh's parse_options() Phase 4).
# Every later command left it empty, which changed Compose's own
# `com.docker.compose.config-hash` and caused `docker compose ... up -d` to
# silently recreate the container on a bare `start` -- discarding whatever
# was running or changed inside it, with no confirm-before-recreate prompt
# (`running_config_matches()`, src/utils.sh, didn't compare this label
# either). The fix derives `SANDBOX_PROFILES` in src/index.sh, via
# `sandbox_profiles_label()` (src/utils.sh), from the effective `PROFILES`
# array for every command, after `restore_saved_config()` runs -- so the
# label renders identically regardless of which verb was typed -- and adds
# it as the last field `running_config_matches()` compares, closing the
# confirm-before-recreate gate gap for a genuine profile-list change too.
#
# This spec exercises the real fix end-to-end against a real Docker daemon,
# covering both restart paths the task doc's Requirement 1 reproduction
# used: a bare `start` while the instance is still running, and a bare
# `start` after an explicit `stop`.
#
# Conventions mirrored from elsewhere in this suite:
#   - unique_instance_name()'s per-run-unique naming (test/spec_helper.sh):
#     firewall_handshake_restart_spec.sh, docker_proxy_start_drift_spec.sh.
#   - stderr/stdout redirected to a per-invocation log file, checked on
#     failure only: docker_proxy_explicit_profile_override_spec.sh.
#   - A `${TMPDIR:-/tmp}/<instance>.state` scratch directory for
#     inter-example state (container IDs captured mid-run), cleaned up in
#     AfterAll rather than left in the repo working tree:
#     firewall_fail_closed_launcher_spec.sh's state_dir.
#   - Capturing a "before" container ID to a state FILE inside a BeforeAll-
#     run function, rather than a bare Describe-level variable assignment:
#     firewall_fail_closed_launcher_spec.sh's fix_ssh_with_sabotage()/
#     recreated(). A plain `id_before="$(container_id)"` written directly at
#     Describe level would run during ShellSpec's up-front tree-evaluation
#     pass -- before any BeforeAll hook has executed -- and would capture an
#     empty/stale value instead of the actual pre-action container ID.
Describe 'A bare start does not recreate a profile-created instance (regression: followup 9bYu / 5bp3(c))' integration
  instance_name="$(unique_instance_name profiles-label)"
  container_name="ai-sandbox-${instance_name}"
  state_dir="${TMPDIR:-/tmp}/${instance_name}.state"
  id_before_running_start_file="${state_dir}/id-before-running-start"
  id_before_stop_start_file="${state_dir}/id-before-stop-start"
  created_before_stop_start_file="${state_dir}/created-before-stop-start"

  create_instance() {
    mkdir -p "${state_dir}"
    # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: see firewall_handshake_restart_spec.sh's
    # identical comment on its own create_instance() -- avoids a spurious
    # preflight failure on a host with a live claude/plugin-worker process,
    # unrelated to what this spec verifies.
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${instance_name}" \
      --profile base --profile mirror --quiet \
      2> "./.ai-sandbox.${instance_name}.create.log" || {
      cat "./.ai-sandbox.${instance_name}.create.log" >&2
      echo "Instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  delete_instance() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" delete --quiet --yes 2>/dev/null || true
    rm -rf "${state_dir}"
  }
  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  container_id() {
    docker inspect -f '{{.Id}}' "${container_name}" 2>/dev/null
  }

  container_created() {
    docker inspect -f '{{.Created}}' "${container_name}" 2>/dev/null
  }

  profiles_label() {
    docker inspect -f '{{index .Config.Labels "ai.sandbox.profiles"}}' "${container_name}" 2>/dev/null
  }

  It 'records the ai.sandbox.profiles label at create time'
    The value "$(profiles_label)" should eq 'base,mirror'
  End

  Describe 'a bare start while the instance is still running'
    capture_id_before_running_start() {
      container_id > "${id_before_running_start_file}"
    }
    BeforeAll 'capture_id_before_running_start'

    start_while_running() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" start --quiet \
        > "./.ai-sandbox.${instance_name}.start1.log" 2>&1 || {
        cat "./.ai-sandbox.${instance_name}.start1.log" >&2
        return 1
      }
    }
    BeforeAll 'start_while_running'

    It 'succeeds'
      The contents of file "./.ai-sandbox.${instance_name}.start1.log" should not include 'Error'
    End

    It 'leaves the container ID unchanged (not recreated)'
      The value "$(container_id)" should eq "$(cat "${id_before_running_start_file}")"
    End

    It 'produces no Compose "Recreate" for the ai-sandbox service'
      The contents of file "./.ai-sandbox.${instance_name}.start1.log" should not include 'Recreate'
    End

    It 'still reads the original ai.sandbox.profiles label'
      The value "$(profiles_label)" should eq 'base,mirror'
    End
  End

  Describe 'a bare start after an explicit stop'
    capture_id_before_stop_start() {
      container_id > "${id_before_stop_start_file}"
      # .Created, alongside .Id: phase-01/001 (stopped-start identity specs)
      # extends this example so it asserts .Created too, not just .Id -- the
      # sharper of the two signals for "not recreated" (a stop/start cycle
      # changes .State.StartedAt but never .Created unless the container is
      # genuinely recreated; see plan/notes/root-cause-investigation.md's Q1
      # snapshot diff for A).
      container_created > "${created_before_stop_start_file}"
    }
    BeforeAll 'capture_id_before_stop_start'

    stop_then_start() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" stop --quiet --yes \
        > "./.ai-sandbox.${instance_name}.stop.log" 2>&1 || {
        cat "./.ai-sandbox.${instance_name}.stop.log" >&2
        return 1
      }
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" start --quiet \
        > "./.ai-sandbox.${instance_name}.start2.log" 2>&1 || {
        cat "./.ai-sandbox.${instance_name}.start2.log" >&2
        return 1
      }
    }
    BeforeAll 'stop_then_start'

    It 'succeeds'
      The contents of file "./.ai-sandbox.${instance_name}.start2.log" should not include 'Error'
    End

    It 'leaves the container ID unchanged (not recreated)'
      The value "$(container_id)" should eq "$(cat "${id_before_stop_start_file}")"
    End

    It 'leaves the container .Created unchanged (not recreated)'
      The value "$(container_created)" should eq "$(cat "${created_before_stop_start_file}")"
    End

    It 'produces no Compose "Recreate" for the ai-sandbox service'
      The contents of file "./.ai-sandbox.${instance_name}.start2.log" should not include 'Recreate'
    End

    It 'still reads the original ai.sandbox.profiles label'
      The value "$(profiles_label)" should eq 'base,mirror'
    End
  End
End
