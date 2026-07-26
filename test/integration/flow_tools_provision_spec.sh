# shellcheck shell=bash
#
# Integration coverage for docker/rootfs/etc/cont-init.d/11-flow-tools-provision
# (task 001): when a `flow@<marketplace>` plugin is enabled for an instance,
# this cont-init stage locates that marketplace's installLocation and runs
# its bundled scripts/provision-flow-tools.sh. Uses a network-free test
# double (test/fixtures/plugins/fake-flow-marketplace/scripts/provision-flow-tools.sh)
# that appends a "ran ..." line to /tmp/flow-tools-provision-marker on every
# invocation, so both "did it run" and "did it run again on restart without
# erroring" are observable without depending on the real sdlcforge/flow repo.
Describe 'Flow tools provisioning (11-flow-tools-provision)' integration
  marker_path='/tmp/flow-tools-provision-marker'

  # Poll (bounded, 15 attempts / 1s sleep -- same shape as
  # plugin_install_spec.sh's plugin_list(), since `docker compose up -d` can
  # return before cont-init.d, including this stage (which runs after
  # 10-plugin-setup, whose own marketplace/plugin registration this stage
  # depends on), finishes) until the marker file inside instance $1 has at
  # least $2 "ran ..." lines. Echoes the last-seen marker content either way
  # so a failure's output is useful for debugging.
  wait_for_marker_lines() {
    local _instance="$1" _min_lines="$2" _attempt _output _lines
    for _attempt in $(seq 1 15); do
      _output="$(./bin/ai-sandbox.sh --quiet "${_instance}" user-exec cat "${marker_path}" 2>/dev/null || true)"
      _lines="$(printf '%s\n' "${_output}" | grep -cF 'ran ' || true)"
      if [ "${_lines}" -ge "${_min_lines}" ]; then
        printf '%s\n' "${_output}"
        return 0
      fi
      sleep 1
    done
    printf '%s\n' "${_output}"
    return 1
  }

  Describe 'plugin enabled via --enable-plugin flow'
    # Per-run-unique instance name (unique_instance_name, test/spec_helper.sh)
    # so this instance can't collide with "plugin-install"/other named
    # instances other specs create, or with a concurrent invocation of this
    # same spec file.
    instance_name="$(unique_instance_name flow-tools)"

    create_flowtoolstest_instance() {
      ./bin/ai-sandbox.sh instances create "${instance_name}" --clean --quiet \
        --add-marketplace "file://${PWD}/test/fixtures/plugins/fake-flow-marketplace" \
        --enable-plugin flow \
        2> "./.ai-sandbox.${instance_name}.log" || {
        cat "./.ai-sandbox.${instance_name}.log" >&2
        echo "Named instance '${instance_name}' failed to be created" >&2
        return 1
      }
    }
    delete_flowtoolstest_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    }

    BeforeAll 'create_flowtoolstest_instance'
    AfterAll 'delete_flowtoolstest_instance'

    It 'writes the marker file with a "ran ..." line on first boot'
      When call wait_for_marker_lines "${instance_name}" 1
      The status should be success
      The output should include 'ran '
    End

    Describe 'idempotent re-run (stop + start re-triggers cont-init.d on the same container)'
      # `stop` followed by `start` restarts the same container (not a
      # recreate): s6-overlay re-runs the full cont-init.d sequence, including
      # this stage, on every container start, while /tmp -- and therefore the
      # marker file written by the previous boot -- persists across the
      # restart since the underlying container filesystem is untouched by
      # `docker compose stop`. Bare setup statements (not the invocation under
      # test), matching static_playground_spec.sh's "removes the
      # compose-scoped playground-overlay volume" convention: `stop`/`start`
      # are one-shot dispatches, not interactive/exec commands that inherit
      # ShellSpec's stdin pipe, so no `</dev/null` guard is needed.
      restart_instance() {
        ./bin/ai-sandbox.sh "${instance_name}" stop --quiet 2>/dev/null
        ./bin/ai-sandbox.sh "${instance_name}" start --quiet 2>/dev/null
      }

      It 'appends a second "ran ..." line rather than erroring on restart'
        restart_instance
        When call wait_for_marker_lines "${instance_name}" 2
        The status should be success
      End
    End
  End

  Describe 'no flow@<marketplace> plugin enabled (absent case)'
    # `--mode static` isolates this instance from any host-mirrored
    # ~/.claude state -- required so a `mirror`-mode dev host that already
    # has a real `flow@sdlcforge` enabled independently of this fixture can't
    # make this "absent" assertion spuriously fail. Matches
    # static_playground_spec.sh / named_instance_enter_spec.sh's `--mode
    # static` usage.
    instance_name="$(unique_instance_name flow-tools-absent)"

    create_flowtoolsabsent_instance() {
      ./bin/ai-sandbox.sh instances create "${instance_name}" --mode static --clean --quiet \
        2> "./.ai-sandbox.${instance_name}.log" || {
        cat "./.ai-sandbox.${instance_name}.log" >&2
        echo "Named instance '${instance_name}' failed to be created" >&2
        return 1
      }
    }
    delete_flowtoolsabsent_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    }

    BeforeAll 'create_flowtoolsabsent_instance'
    AfterAll 'delete_flowtoolsabsent_instance'

    It 'never creates the marker file'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec test -e "${marker_path}"
      The status should be failure
    End
  End

  Describe 'provisioning script failure is non-fatal to container boot (plan/overview.md finding 5, S6_BEHAVIOUR_IF_STAGE2_FAILS=2)'
    # This is the highest-value assertion in this spec: 11-flow-tools-provision
    # itself always `exit 0`s regardless of provision-flow-tools.sh's own exit
    # code, specifically so a broken/failing marketplace script can never take
    # down the whole container boot the way any other cont-init.d stage
    # returning nonzero would (S6_BEHAVIOUR_IF_STAGE2_FAILS=2 makes ANY stage
    # failure fatal). Uses a second fixture marketplace
    # (fake-flow-marketplace-failing) whose scripts/provision-flow-tools.sh
    # unconditionally exits 1.
    instance_name="$(unique_instance_name flow-tools-fail)"
    container_name="ai-sandbox-${instance_name}"

    create_flowtoolsfail_instance() {
      ./bin/ai-sandbox.sh instances create "${instance_name}" --clean --quiet \
        --add-marketplace "file://${PWD}/test/fixtures/plugins/fake-flow-marketplace-failing" \
        --enable-plugin flow \
        2> "./.ai-sandbox.${instance_name}.log" || {
        cat "./.ai-sandbox.${instance_name}.log" >&2
        echo "Named instance '${instance_name}' failed to be created" >&2
        return 1
      }
    }
    delete_flowtoolsfail_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    }

    BeforeAll 'create_flowtoolsfail_instance'
    AfterAll 'delete_flowtoolsfail_instance'

    # Poll (bounded) for the container's own boot log to report the
    # legacy-cont-init stage's terminal success marker, or for the container
    # to stop running (whichever comes first) -- same style as
    # container_boot_spec.sh's wait_for_full_boot(), reused here scoped to
    # this instance's own container name so a stage failure that (regression)
    # halted the whole boot is distinguishable from one that didn't.
    wait_for_full_boot() {
      local _max_secs="${1:-45}" _elapsed=0
      while [ "${_elapsed}" -lt "${_max_secs}" ]; do
        if docker logs "${container_name}" 2>&1 | grep -q 'legacy-services successfully started'; then
          return 0
        fi
        if [ "$(docker inspect -f '{{.State.Running}}' "${container_name}" 2>/dev/null)" != 'true' ]; then
          return 1
        fi
        sleep 1
        _elapsed=$((_elapsed + 1))
      done
      return 1
    }

    It 'still completes the full cont-init boot sequence despite the provisioning script failing'
      When call wait_for_full_boot 45
      The status should be success
    End

    It 'still lets an ordinary user-exec command succeed afterward'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec echo ok
      The output should eq 'ok'
      The status should be success
    End
  End
End
