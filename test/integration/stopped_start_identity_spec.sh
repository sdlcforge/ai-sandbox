# shellcheck shell=bash
#
# Regression coverage for followup 5bp3 part (c)
# (plan/phase-01-stopped-start-idempotency/001-stopped-start-identity-specs.md).
#
# Reported symptom: a bare `stop` then `start`, with no input change,
# recreates the container -- discarding whatever was running or changed
# inside it, with no warning. plan/notes/root-cause-investigation.md's Q1/Q5
# live-Docker investigation found this no longer reproduces on current
# `main`: commit 67b5739 fixed it (its own spec,
# profiles_label_start_no_recreate_spec.sh, already covers a `base+mirror`
# instance's `.Id`). A pre-fix control (67b5739^) confirmed the symptom does
# reproduce there, with `ai.sandbox.profiles` as the only differing label --
# so `5bp3(c)` as originally filed is fixed, and this spec locks that fix in
# for the one case the existing regression spec didn't cover: a **default**
# instance (no `--profile` at all), asserting both `.Id` and `.Created`
# (the investigation's Q1 table shows `.Created` is the sharper signal -- a
# `stop`/`start` cycle changes `.State.StartedAt` but never `.Created` unless
# the container is genuinely recreated).
#
# The second nested Describe below is the complementary regression guard the
# phase summary also asks for: a stopped instance started with a genuine
# composition change (a different effective `--profile` set) must still be
# recreated -- the fix must not have overcorrected into never recreating a
# stopped container at all.
#
# plan/notes/root-cause-investigation.md documents a still-open, separate
# defect class (host-state inputs -- SSH_AUTH_SOCK rotation,
# ANTHROPIC_API_KEY, volume-maps, plugin dot-dirs, network.allow -- silently
# recreating or bypassing the running-instance consent gate). That is out of
# this task's scope (it targets later phases' drift-detection work); this
# file only locks in the `5bp3(c)`-as-filed symptom and its immediate,
# obvious inverse.
#
# Both scenarios below are nested Describe blocks under one top-level
# Describe, each exercising its own separate instance with distinctly
# prefixed variable and function names throughout (identity_*,
# profile_change_*) -- not merely reused/shadowed names in sibling scopes.
# Bash has no per-Describe variable/function scoping: every top-level
# statement in a ShellSpec file, however nested textually, runs once during
# ShellSpec's up-front tree-evaluation pass, in file order, into the same
# single global namespace. Two nested Describes assigning the same variable
# name or defining the same function name would silently clobber each other
# by the time any example actually runs -- the second definition would win
# globally, and (as shellcheck's SC2329 flags for a same-named function that
# is unconditionally overwritten before any possible call site) the first
# would become truly dead code. Distinct prefixes per scenario sidestep this
# entirely, rather than relying on Describe nesting for isolation it doesn't
# provide.
#
# Conventions mirrored from elsewhere in this suite:
#   - unique_instance_name()'s per-run-unique naming (test/spec_helper.sh):
#     firewall_handshake_restart_spec.sh, profiles_label_start_no_recreate_spec.sh.
#   - stderr/stdout redirected to a per-invocation log file, checked on
#     failure only: docker_proxy_explicit_profile_override_spec.sh.
#   - A `${TMPDIR:-/tmp}/<instance>.state` scratch directory for
#     inter-example state, cleaned up in AfterAll rather than left in the
#     repo working tree: firewall_fail_closed_launcher_spec.sh's state_dir.
#   - Capturing a "before" container ID (here, ID *and* Created) to a state
#     FILE inside a BeforeAll-run function, rather than a bare Describe-level
#     variable assignment: profiles_label_start_no_recreate_spec.sh's own
#     header comment explains why -- a plain `id_before="$(container_id)"`
#     written directly at Describe level would run during ShellSpec's
#     up-front tree-evaluation pass, before any BeforeAll hook has executed,
#     and would capture an empty/stale value instead of the actual
#     pre-action state.
#   - The explicit `--profile` override pattern against an existing
#     instance: docker_proxy_explicit_profile_override_spec.sh.

Describe 'Stopped-start identity (regression: followup 5bp3(c), fixed by 67b5739)' integration
  Describe 'a bare stop then start keeps the same container, default instance'
    identity_instance_name="$(unique_instance_name stopped-start-identity)"
    identity_container_name="ai-sandbox-${identity_instance_name}"
    identity_state_dir="${TMPDIR:-/tmp}/${identity_instance_name}.state"
    identity_id_before_file="${identity_state_dir}/id-before"
    identity_created_before_file="${identity_state_dir}/created-before"
    identity_stop_log="./.ai-sandbox.${identity_instance_name}.stop.log"
    identity_start_log="./.ai-sandbox.${identity_instance_name}.start.log"

    create_identity_instance() {
      mkdir -p "${identity_state_dir}"
      # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: see firewall_handshake_restart_spec.sh's
      # identical comment on its own create_instance() -- avoids a spurious
      # preflight failure on a host with a live claude/plugin-worker process,
      # unrelated to what this spec verifies.
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${identity_instance_name}" --quiet \
        2> "./.ai-sandbox.${identity_instance_name}.create.log" || {
        cat "./.ai-sandbox.${identity_instance_name}.create.log" >&2
        echo "Instance '${identity_instance_name}' failed to be created" >&2
        return 1
      }
    }
    delete_identity_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${identity_instance_name}" delete --quiet --yes 2>/dev/null || true
      rm -rf "${identity_state_dir}"
    }
    BeforeAll 'create_identity_instance'
    AfterAll 'delete_identity_instance'

    identity_container_id() {
      docker inspect -f '{{.Id}}' "${identity_container_name}" 2>/dev/null
    }
    identity_container_created() {
      docker inspect -f '{{.Created}}' "${identity_container_name}" 2>/dev/null
    }

    capture_identity_before_state() {
      identity_container_id > "${identity_id_before_file}"
      identity_container_created > "${identity_created_before_file}"
    }
    BeforeAll 'capture_identity_before_state'

    # Requirement 1 asks for a truly bare `stop` / `start` (no flags) --
    # exactly the reported symptom's own shape ("a bare `stop` then `start`,
    # with no input change"). AI_SANDBOX_SKIP_PLUGIN_CHECK=1 is an
    # environment variable, not a CLI flag, kept for the same
    # preflight-bypass reason as create_identity_instance() above. Neither
    # invocation needs `--yes`: confirm_stop_running() (src/utils.sh)
    # auto-confirms whenever stdin is not a TTY, which is always true under
    # ShellSpec.
    stop_then_start_identity() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${identity_instance_name}" stop \
        > "${identity_stop_log}" 2>&1 || {
        cat "${identity_stop_log}" >&2
        return 1
      }
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${identity_instance_name}" start \
        > "${identity_start_log}" 2>&1 || {
        cat "${identity_start_log}" >&2
        return 1
      }
    }
    BeforeAll 'stop_then_start_identity'

    It 'succeeds'
      The contents of file "${identity_start_log}" should not include 'Error'
    End

    It 'keeps the same container .Id (not recreated)'
      The value "$(identity_container_id)" should eq "$(cat "${identity_id_before_file}")"
    End

    It 'keeps the same container .Created (not recreated)'
      The value "$(identity_container_created)" should eq "$(cat "${identity_created_before_file}")"
    End

    It 'produces no Compose "Recreate" for the ai-sandbox service'
      The contents of file "${identity_start_log}" should not include 'Recreate'
    End
  End

  Describe 'a stopped instance started with a genuine --profile change is still recreated (regression guard: the 5bp3(c) fix must not overcorrect into never recreating a stopped container)'
    # Profile change chosen: create with no --profile at all, then restart
    # (after stopping) with an explicit `--profile base --profile mirror`.
    # This is the cheapest, most deterministic composition change available
    # in the staged HOME -- profiles/base.yaml's own header comment says
    # [base, mirror] "reproduces pre-profile ai-sandbox behavior": same
    # capability set (no docker/chromium), same mode, same image, so this
    # restart never triggers an image rebuild. The only thing that actually
    # changes is the `ai.sandbox.profiles` label (SANDBOX_PROFILES is
    # derived from the effective PROFILES array on every command,
    # src/index.sh, after restore_saved_config() runs) -- from empty to
    # "base,mirror" -- which is exactly the composed-config input
    # running_config_matches() (src/utils.sh) already compares (see
    # profiles_label_start_no_recreate_spec.sh's own regression coverage for
    # that label on the running-instance path).
    profile_change_instance_name="$(unique_instance_name stopped-start-profile-change)"
    profile_change_container_name="ai-sandbox-${profile_change_instance_name}"
    profile_change_state_dir="${TMPDIR:-/tmp}/${profile_change_instance_name}.state"
    profile_change_id_before_file="${profile_change_state_dir}/id-before"

    create_profile_change_instance() {
      mkdir -p "${profile_change_state_dir}"
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh instances create "${profile_change_instance_name}" --quiet \
        2> "./.ai-sandbox.${profile_change_instance_name}.create.log" || {
        cat "./.ai-sandbox.${profile_change_instance_name}.create.log" >&2
        echo "Instance '${profile_change_instance_name}' failed to be created" >&2
        return 1
      }
    }
    delete_profile_change_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${profile_change_instance_name}" delete --quiet --yes 2>/dev/null || true
      rm -rf "${profile_change_state_dir}"
    }
    BeforeAll 'create_profile_change_instance'
    AfterAll 'delete_profile_change_instance'

    profile_change_container_id() {
      docker inspect -f '{{.Id}}' "${profile_change_container_name}" 2>/dev/null
    }

    capture_profile_change_id_before() {
      profile_change_container_id > "${profile_change_id_before_file}"
    }
    BeforeAll 'capture_profile_change_id_before'

    stop_profile_change_instance() {
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${profile_change_instance_name}" stop --quiet \
        > "./.ai-sandbox.${profile_change_instance_name}.stop.log" 2>&1 || {
        cat "./.ai-sandbox.${profile_change_instance_name}.stop.log" >&2
        return 1
      }
    }
    BeforeAll 'stop_profile_change_instance'

    start_profile_change_instance_with_profile_change() {
      # No --yes and no reliance on a TTY (task doc Requirement 3): the
      # stopped path has no consent gate at all today (see this file's own
      # header comment / root-cause-investigation.md's Q1), and integration
      # specs already run under a non-TTY stdin, so this example stays valid
      # unchanged once a later phase adds a consent prompt here too --
      # confirm_stop_running() auto-confirms under a non-TTY stdin exactly
      # as it already does on the running-instance path
      # (docker_proxy_explicit_profile_override_spec.sh).
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${profile_change_instance_name}" start --profile base --profile mirror --quiet \
        > "./.ai-sandbox.${profile_change_instance_name}.start.log" 2>&1 || {
        cat "./.ai-sandbox.${profile_change_instance_name}.start.log" >&2
        return 1
      }
    }

    It 'succeeds when starting a stopped instance with a genuine --profile change'
      When call start_profile_change_instance_with_profile_change
      The status should be success
    End

    It 'recreates the container (a genuine config change is not silently kept)'
      The value "$(profile_change_container_id)" should not eq "$(cat "${profile_change_id_before_file}")"
    End
  End
End
