# shellcheck shell=bash
# shellcheck disable=SC2034 # ShellSpec's "The variable X should ..." reads locals via framework assertions, not direct references
#
# This file intentionally does NOT adopt
# test/integration/support/unique-instance-name.sh's per-run-unique naming
# convention used elsewhere in this suite: its whole purpose is to exercise
# the anonymous/default (unparameterized SANDBOX_NAME) sandbox instance's own
# lifecycle and naming behavior -- in particular the literal container name
# "ai-sandbox-" (sandbox_container_name(), src/utils.sh, with an empty
# SANDBOX_NAME) asserted below in 'cleanup_stale_container()' and 'stop'.
# Renaming this file's instance would defeat what it exists to test. Because
# that makes the anonymous instance a genuine singleton shared with
# container_boot_spec.sh (same rationale, same tension), the BeforeAll/
# AfterAll hooks below wrap this file's whole anonymous-instance exercise in
# test/spec_helper.sh's acquire_anonymous_instance_lock()/
# release_anonymous_instance_lock() mutex, so two concurrent
# `make test.integration` runs serialize (bounded wait) on this file rather
# than colliding on the same container/compose project.

Describe 'Docker lifecycle' integration
  Include "$PWD/bin/ai-sandbox.sh"
  # test/spec_helper.sh isn't auto-required by .shellspec (no `--require
  # spec_helper` there), so acquire_anonymous_instance_lock()/
  # release_anonymous_instance_lock() (referenced by the BeforeAll/AfterAll
  # hooks below) need this explicit Include to be defined in this file's
  # scope -- same technique this file already uses one line up for
  # bin/ai-sandbox.sh.
  Include "$PWD/test/spec_helper.sh"
  # Ensure clean state before and after the suite
  cleanup_containers() {
    ./bin/ai-sandbox.sh clean 2> /dev/null # shellspec thinks it's an error if there is stderr output
  }
  # acquire_anonymous_instance_lock()/release_anonymous_instance_lock() (see
  # test/spec_helper.sh) hold the anonymous-instance lock for this file's
  # full BeforeAll..AfterAll span -- covering the 'cleanup_stale_container()',
  # 'start from clean state', 'idempotent start', and 'stop' Describe blocks
  # below, not just individual examples -- so the file's existing internal
  # ordering assumption ('start from clean state' depending on
  # 'cleanup_stale_container()'s prior cleanup) still holds unchanged.
  BeforeAll 'acquire_anonymous_instance_lock'
  BeforeAll 'cleanup_containers'
  # ShellSpec runs same-type hooks in reverse declaration order, so
  # release_anonymous_instance_lock (declared first) actually executes AFTER
  # cleanup_containers (declared second) -- this ordering is intentional and
  # load-bearing: cleanup must fully complete before the anonymous-instance
  # lock is released, or a second concurrent `make test.integration` run could
  # acquire the lock and start mutating this container while cleanup is still
  # in flight.
  AfterAll 'release_anonymous_instance_lock'
  AfterAll 'cleanup_containers'

  Describe 'cleanup_stale_container()'
    # The anonymous/default instance's container is named "ai-sandbox-" (a
    # trailing hyphen, from container_name: ai-sandbox-${SANDBOX_NAME} with an
    # empty SANDBOX_NAME) under the current per-instance naming scheme -- see
    # src/utils.sh's sandbox_container_name(). A bare "ai-sandbox" (no
    # trailing hyphen) predates that scheme and is never matched by
    # cleanup_stale_container()/`clean`.
    create_stale_container() {
      docker create --name "ai-sandbox-" ubuntu:latest >/dev/null 2>&1 || true
    }
    Before 'create_stale_container'

    container_gone() {
      ! docker inspect "ai-sandbox-" >/dev/null 2>&1
    }

    It 'removes a stale (created but not started) container'
      # `clean` doesn't print a per-container confirmation message today, so
      # assert the observable side effect (the stale container is actually
      # gone) rather than matching on output text.
      ./bin/ai-sandbox.sh clean >/dev/null 2>&1
      clean_status=$?
      When call container_gone
      The status should be success
      The variable clean_status should eq 0
    End
  End

  Describe 'start from clean state'
    Before 'cleanup_containers'

    start_fresh() {
      # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: `start`'s host-plugin-conflict
      # preflight (src/plugin-conflicts.sh) would otherwise fail this test on
      # any host with a live claude/plugin-worker process -- an environmental
      # precondition unrelated to what this test verifies, same rationale as
      # container_boot_spec.sh's/docker_proxy_start_drift_spec.sh's identical
      # bypass. Pre-existing gap in this file (flagged but left unfixed by
      # phase-03/004, see that task's report) -- closed here so the full
      # suite can complete live without an external, whole-run bypass.
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh start >/dev/null 2>&1
    }
    Before 'start_fresh'

    It 'container is running'
      When call ./bin/ai-sandbox.sh --quiet detail
      The output should include 'running'
    End
  End

  Describe 'idempotent start'
    ensure_running() {
      # AI_SANDBOX_SKIP_PLUGIN_CHECK=1: same rationale as start_fresh() above.
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh start --quiet 2>&1
    }
    Before 'ensure_running'

    It 'succeeds when container is already running'
      When call ensure_running
      The output should include 'Running'
      The status should be success
    End

    It 'container is still running after second start'
      When call ./bin/ai-sandbox.sh --quiet detail
      The output should include 'running'
    End
  End

  Describe 'stop'
    It 'removes the container with compose down'
      When call ./bin/ai-sandbox.sh --quiet --yes stop
      # docker compose's own progress output names the container per
      # container_name: ai-sandbox-${SANDBOX_NAME} (trailing hyphen for the
      # empty/anonymous SANDBOX_NAME here) -- see src/utils.sh's
      # sandbox_container_name().
      The stderr should include "Container ai-sandbox- Stopped"
      The status should be success
    End

    It 'container is gone after down'
      When call ./bin/ai-sandbox.sh --quiet detail
      The output should include 'Container: stopped'
    End
  End
End
