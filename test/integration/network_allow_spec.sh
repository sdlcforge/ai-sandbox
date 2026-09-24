# shellcheck shell=bash
# shellcheck disable=SC2016 # we want unexpanded shell expressions sent into the container
#
# Coordinated with 003-wire-profile-and-marketplace-allowlist.md: confirms
# that a profile's `network.allow` entries and `--add-marketplace` hosts
# (other than github.com/anthropic.com) are actually reachable through the
# default-deny firewall Task 002 wired up, and that hosts outside both
# allow-lists remain blocked -- i.e. this task's wiring is additive, not a
# hole in default-deny.
#
# Grammar note: `user-exec` is a forwarding verb -- once it resolves as the
# command, every later token is opaque passthrough to the inner command and
# is never matched against ai-sandbox's own flags (see src/options.sh's
# header comment and README.md's "Passthrough boundary and the
# end-of-options marker"). `--quiet` is one of the four prescan flags and
# goes before the sandbox name (`--quiet "<name>" user-exec ...`), matching
# the convention in argv_passthrough_spec.sh and declared_mounts_spec.sh.
# The `--profile`/`--add-marketplace` flags used at `instances create` time
# are not re-passed on the `user-exec` calls below: each instance is already
# created with them, and a bare `user-exec` (no config-changing flags on
# this invocation) goes through restore_saved_config() (src/utils.sh),
# which rehydrates the create-time profiles/marketplaces for compose-file
# assembly.
Describe 'network.allow / marketplace-derived firewall rules' integration
  Describe 'profile network.allow' integration
    # Inject a throwaway profile via XDG_CONFIG_HOME (same technique
    # test/unit/ai_sandbox_spec.sh's profiles_delete() coverage uses) rather
    # than adding a fixture into the shipped ./profiles/ directory -- keeps
    # this test profile out of the real profile search path for every other
    # user/invocation.
    na_test_dir="$(mktemp -d)"
    na_profile="na-integration-test"
    # Per-run-unique instance name (test/integration/support/unique-instance-
    # name.sh), not the shared default (unnamed) instance -- avoids two
    # concurrent `make test.integration` runs stepping on the same
    # container/compose-project.
    instance_name="$(unique_instance_name network-allow-profile)"

    setup_profile() {
      export XDG_CONFIG_HOME="${na_test_dir}"
      mkdir -p "${XDG_CONFIG_HOME}/ai-sandbox/profiles"
      cat > "${XDG_CONFIG_HOME}/ai-sandbox/profiles/${na_profile}.yaml" <<'EOF'
metadata:
  name: na-integration-test
  version: "1.0.0"
network:
  allow:
    - example.com
EOF
    }
    create_na_instance() {
      ./bin/ai-sandbox.sh instances create "${instance_name}" --profile base --profile mirror --profile "${na_profile}" \
        --quiet 2> "./.ai-sandbox.${instance_name}.startup.log" || {
        cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
        echo "Instance '${instance_name}' (with --profile ${na_profile}) failed to become ready" 1>&2
        return 1
      }
      return 0
    }
    delete_na_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    }
    cleanup_na_profile() {
      rm -rf "${na_test_dir}"
    }

    BeforeAll 'setup_profile'
    BeforeAll 'create_na_instance'
    AfterAll 'delete_na_instance'
    AfterAll 'cleanup_na_profile'

    It 'reaches a network.allow-listed host on port 443'
      Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://example.com"
      The output should include '200'
      The status should be success
    End

    It 'still blocks a host that is not in network.allow'
      Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://example.org"
      The status should not be success
    End
  End

  Describe '--add-marketplace host' integration
    # example.net is not a real Claude Code marketplace; that's fine here --
    # 10-plugin-setup's marketplace registration is non-fatal
    # (docker/rootfs/etc/cont-init.d/10-plugin-setup warns and continues on a
    # failed `claude plugins marketplace add`), and the task's own Validation
    # section treats reachability, not registration success, as the bar for
    # this test.
    mp_ref='https://example.net/plugin-marketplace.json'
    # Per-run-unique instance name -- see the "profile network.allow"
    # Describe block above.
    instance_name="$(unique_instance_name network-allow-marketplace)"

    create_mp_instance() {
      ./bin/ai-sandbox.sh instances create "${instance_name}" --add-marketplace "${mp_ref}" \
        --quiet 2> "./.ai-sandbox.${instance_name}.startup.log" || {
        cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
        echo "Instance '${instance_name}' (with --add-marketplace ${mp_ref}) failed to become ready" 1>&2
        return 1
      }
      return 0
    }
    delete_mp_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    }

    BeforeAll 'create_mp_instance'
    AfterAll 'delete_mp_instance'

    It 'reaches the --add-marketplace host on port 443'
      Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://example.net"
      The output should include '200'
      The status should be success
    End

    It 'still blocks a host that is neither default-allowed nor the marketplace host'
      Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://example.org"
      The status should not be success
    End
  End
End
