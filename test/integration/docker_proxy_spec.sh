# shellcheck shell=bash
# shellcheck disable=SC2016 # we want unexpanded shell expressions sent into the container

Describe 'Docker socket proxy (--profile docker)' integration
  # Per-run-unique instance name so two concurrent `make test.integration`
  # invocations don't collide on the shared default instance.
  instance_name="$(unique_instance_name docker-proxy)"

  # Grammar note: `user-exec`/`root-exec` are forwarding verbs -- once one
  # resolves as the command, every later token is opaque passthrough to the
  # inner command and is never matched against ai-sandbox's own flags (see
  # src/options.sh's header comment and README.md's "Passthrough boundary and
  # the end-of-options marker"). `--quiet` is one of the four prescan flags
  # and goes before the sandbox name (`--quiet "<name>" user-exec ...`),
  # matching the convention in argv_passthrough_spec.sh and
  # declared_mounts_spec.sh. `--profile docker` is not re-passed on
  # `user-exec` below: the instance is already created with it, and a bare
  # `user-exec` (no config-changing flags on this invocation) goes through
  # restore_saved_config() (src/utils.sh), which rehydrates the create-time
  # profile for compose-file assembly.
  start_with_proxy() {
    # First provisioning of instance_name must use 'instances create' -- a
    # bare '<name> start' against an as-yet-unknown name is rejected by
    # parse_options()'s Phase 3.5 verb-gating (see clean_container_spec.sh).
    ./bin/ai-sandbox.sh instances create "${instance_name}" --profile docker --quiet 2> ./.ai-sandbox.proxy.startup.log || {
      cat ./.ai-sandbox.proxy.startup.log 1>&2
      echo "Container (with --profile docker) failed to become ready" 1>&2
      return 1
    }
    return 0
  }
  stop_with_proxy() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
    # Sidecar container name is scoped per compose project
    # (${COMPOSE_PROJECT}-docker-proxy, docker/docker-compose.proxy.yaml,
    # closing followup DvGv), and COMPOSE_PROJECT is "ai-sandbox-${instance_name}"
    # (src/index.sh) for this now-named instance -- matching the pattern the
    # five sibling docker_proxy_*_spec.sh files already use for their own
    # named instances.
    docker rm -f "ai-sandbox-${instance_name}-docker-proxy" >/dev/null 2>&1 || true
  }

  BeforeAll 'start_with_proxy'
  AfterAll 'stop_with_proxy'

  Describe 'docker CLI'
    It 'is installed in the container'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'docker --version'
      The output should include 'Docker version'
      The status should be success
    End

    It 'has DOCKER_HOST pointing at the socket proxy'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'echo $DOCKER_HOST'
      The output should equal 'tcp://docker-socket-proxy:2375'
      The status should be success
    End
  End

  Describe 'proxied Docker API'
    It 'docker version reaches the host daemon through the proxy'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'docker version --format "{{.Server.Version}}"'
      The output should match pattern '[0-9]*.[0-9]*.[0-9]*'
      The status should be success
    End

    It 'pulls and runs hello-world end-to-end'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'docker pull hello-world >/dev/null && docker run --rm hello-world'
      The output should include 'Hello from Docker'
      The status should be success
    End

    It 'denies disallowed endpoints (swarm)'
      # Proxy does not whitelist SWARM endpoints, so this must fail with 403.
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'docker swarm init 2>&1 || true'
      The output should include '403'
    End
  End
End
