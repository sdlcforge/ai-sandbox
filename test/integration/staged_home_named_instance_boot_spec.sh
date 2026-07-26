# shellcheck shell=bash
#
# Phase-01 task 004 small-scale validation smoke check: confirms the full
# staged-HOME mechanism (task 001's home-aware image tagging, task 002's
# staged-HOME fixture, task 003's mount-aware `--test-check`) works
# end-to-end for a real container boot, in `mirror` mode (the default --
# not `--mode static`, which would not mount `~/.claude` and so would not
# meaningfully exercise the concurrency-invariant mechanism this whole plan
# is about), against a **named, non-default** sandbox instance so it cannot
# collide with the shared default `ai-sandbox-` instance any other
# live/default-instance usage may depend on.
#
# Deliberately not reusing container_boot_spec.sh as-is: that spec targets
# the shared default instance (`container_name='ai-sandbox-'`) via a bare
# `start`, which is exactly the collision this spec must avoid. Also not
# reusing named_instance_enter_spec.sh as-is: that spec passes
# `--mode static`, which skips the `~/.claude` mirror mount this validation
# needs to exercise. This spec combines the boot-completion polling idea
# from container_boot_spec.sh with the named-instance provisioning idea
# from named_instance_enter_spec.sh / clean_container_spec.sh, in mirror
# mode, run against the staged HOME (test/integration/support/stage-home.sh)
# instead of the real host $HOME -- see
# plan/phase-01-test-isolation-foundation/004-validate-staged-home-test-run.md.
Describe 'Staged-HOME named-instance boot (phase-01 task 004 validation)' integration
  instance_name='staged-home-smoke'
  container_name="ai-sandbox-${instance_name}"

  create_instance() {
    # No --mode static: mirror mode (the default) is required so this spec
    # actually exercises the ~/.claude mirror-mount path the whole phase is
    # about. --clean avoids reusing any stale credential state from a prior
    # run under this same name.
    ./bin/ai-sandbox.sh instances create "${instance_name}" --clean --quiet \
      2> ./.ai-sandbox.staged-home-smoke.log || {
      cat ./.ai-sandbox.staged-home-smoke.log >&2
      echo "Named instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }

  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet --yes 2>/dev/null || true
  }

  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  # Mirrors container_boot_spec.sh's bounded-poll style.
  wait_for_full_boot() {
    local name="$1" max_secs="${2:-45}" elapsed=0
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

  It 'reaches a fully-booted, running state (mirror mode, staged HOME, named instance)'
    When call wait_for_full_boot "${container_name}" 45
    The status should be success
  End

  It 'stays running afterward (no post-boot crash/halt)'
    When call container_running "${container_name}"
    The status should be success
  End
End
