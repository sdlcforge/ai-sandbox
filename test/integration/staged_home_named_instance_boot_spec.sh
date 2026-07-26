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
#
# Phase-01 task 006 (correctness-001 fix): this spec previously passed
# `--clean` to `instances create`. `--clean` unconditionally forces
# `EFFECTIVE_MODE=static` (src/index.sh) regardless of any `--mode` flag --
# see test/integration/clean_container_spec.sh's own precedent -- so the
# spec never actually booted in mirror mode and never mounted `~/.claude`,
# even though its own `It` blocks (boot-completion / stays-running only)
# passed regardless. `--clean` is not needed here: this is a freshly-named,
# per-run instance that `AfterAll` always deletes, so there is no stale
# credential state to guard against. This version also adds a positive
# mount assertion (below) that distinguishes an actual mirror-mode bind
# mount from a fresh, empty, container-local `~/.claude`.
Describe 'Staged-HOME named-instance boot (phase-01 task 004/006 validation)' integration
  instance_name='staged-home-smoke'
  container_name="ai-sandbox-${instance_name}"

  # Positive mount assertion (task 006, review finding correctness-001): a
  # marker file written into the staged-HOME fixture's `.claude/` directory
  # -- on the host, before the container boots -- that must be visible
  # inside the container at the mirror-mount path
  # (docker/docker-compose.mirror-claude.yaml binds
  # `${HOST_HOME}/.claude:${HOST_HOME}/.claude`) if and only if the mirror
  # mount actually applied. A static-mode boot would instead see a fresh,
  # empty, container-local `~/.claude` created by cont-init.d, which would
  # not contain this file. The content is process-PID-suffixed so a stale
  # marker left behind by an interrupted prior run can't be mistaken for
  # this run's own write.
  mirror_marker_content="staged-home-mirror-mount-check-$$"

  stage_mirror_marker() {
    # Defensive: normally already created by
    # test/integration/support/stage-home.sh, which every caller of this
    # spec is expected to have pointed $HOME at (see header comment above).
    mkdir -p "${HOME}/.claude"
    printf '%s' "${mirror_marker_content}" >"${HOME}/.claude/mirror-mount-marker"
  }

  create_instance() {
    # No --clean and no --mode: mirror mode (the default) is required so
    # this spec actually exercises the ~/.claude mirror-mount path the whole
    # phase is about.
    ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet \
      2> ./.ai-sandbox.staged-home-smoke.log || {
      cat ./.ai-sandbox.staged-home-smoke.log >&2
      echo "Named instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }

  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet --yes 2>/dev/null || true
  }

  BeforeAll 'stage_mirror_marker'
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

  # `~` (not `$HOME`) matches clean_container_spec.sh's own precedent for
  # asserting paths inside a `user-exec` shell: it resolves via the
  # container user's passwd entry (created with `-d "$HOST_HOME"`, see
  # docker/create-user.sh), independent of whether `docker compose exec`
  # itself propagates a HOME env var into the exec'd process.
  mirror_marker_visible() {
    ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
      sh -c 'cat ~/.claude/mirror-mount-marker' 2>/dev/null
  }

  It 'reaches a fully-booted, running state (mirror mode, staged HOME, named instance)'
    When call wait_for_full_boot "${container_name}" 45
    The status should be success
  End

  It 'stays running afterward (no post-boot crash/halt)'
    When call container_running "${container_name}"
    The status should be success
  End

  It 'mounts the staged-HOME .claude directory via the mirror-mode host bind mount (not a fresh, empty, container-local directory)'
    When call mirror_marker_visible
    The status should be success
    The output should eq "${mirror_marker_content}"
  End
End
