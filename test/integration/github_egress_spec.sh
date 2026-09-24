# shellcheck shell=bash
# shellcheck disable=SC2016 # we want unexpanded shell expressions sent into the container
#
# Live coverage for the second half of the vqQr/BC7Q fix (task
# phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md):
# a default instance's egress must actually reach github.com's Azure-fronted
# endpoints, not just the single 140.82.112.0/20 floor CIDR, and every host
# outside the allow-list must still be blocked. See
# plan/notes/github-egress-design.md for the full design and
# test/unit/github_ranges_resolver_spec.sh / test/unit/
# init_firewall_github_ranges_spec.sh for the host-side/sidecar-side unit
# coverage this integration spec complements.
#
# resolve_active_github_list() below reproduces exactly what a real
# `instances create` invocation does host-side (source the rolled-up CLI
# with __SOURCED__ set -- the same convention test/unit/ai_sandbox_spec.sh
# uses -- so no CLI dispatch runs, then call resolve_github_cidrs()
# directly) so the "Azure-fronted /32" probe below always targets an IP that
# is actually a member of whichever source (fresh cache, live fetch, stale
# cache, or the vendored snapshot) this run's resolution happened to land
# on, rather than a value hardcoded here that could silently drift out of
# sync with the real resolver.
Describe 'GitHub egress via published meta ranges (AI_SANDBOX_GITHUB_CIDRS)' integration
  instance_name="$(unique_instance_name github-egress)"

  resolve_active_github_list() {
    (
      __SOURCED__=1
      # shellcheck disable=SC1091 # path is the just-built rollup, checked by the same `make lint` invocation
      source "$PWD/bin/ai-sandbox.sh"
      export PROJECT_ROOT="$PWD"
      resolve_github_cidrs
    )
  }

  setup_azure_ip() {
    active_list="$(resolve_active_github_list)"
    # Any /32 outside the 140.82.112.0/20 floor is an incidental,
    # Azure-fronted GitHub endpoint (see plan/notes/github-egress-design.md's
    # evidence) -- the floor's own /20 is deliberately excluded here so this
    # probe exercises the new range-list wiring, not the pre-existing floor
    # rule that was already in place before this task.
    AZURE_CIDR="$(printf '%s' "${active_list}" | tr '|' '\n' \
      | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/32$' | grep -v '^140\.82\.' | head -n1)"
    AZURE_IP="${AZURE_CIDR%/32}"
  }

  create_instance() {
    ./bin/ai-sandbox.sh instances create "${instance_name}" --mode static \
      --quiet 2> "./.ai-sandbox.${instance_name}.startup.log" || {
      cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
      echo "Instance '${instance_name}' failed to become ready" 1>&2
      return 1
    }
    return 0
  }
  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
  }

  BeforeAll 'setup_azure_ip'
  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  It 'reaches github.com via an Azure-fronted /32 from the active range list, regardless of which IP DNS would return'
    Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
    Skip if 'no Azure-fronted /32 present in the active GitHub range list' [ -z "${AZURE_IP:-}" ]
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
      zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' --resolve github.com:443:${AZURE_IP} https://github.com"
    The status should be success
    The output should not eq ''
  End

  It 'reaches github.com on ten sequential plain curl attempts'
    Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
      zsh -c 'for i in $(seq 1 10); do curl -sS --max-time 5 -o /dev/null -w "%{http_code}\n" https://github.com || exit 1; done'
    The status should be success
    The lines of output should equal 10
  End

  It 'still blocks a host outside every allow-list'
    Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
      zsh -c "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://example.org"
    The status should not be success
    The output should eq '000'
    The error should include 'curl:'
  End
End
