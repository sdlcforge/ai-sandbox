# shellcheck shell=bash
#
# Regression coverage for 008-set-s6-stage2-fail-behavior.md and for followup
# FCGy (plan decided-followups, phase 1 task 001: halt the boot as soon as the
# firewall fails, not after the later stages have run).
#
# Phase 1 built an elaborate firewall-init sidecar + nonce handshake so that if
# the default-deny egress policy fails to apply, the ai-sandbox container's own
# cont-init.d/03-init-firewall stage exits nonzero to abort startup ("fail
# closed, never fail open"). Phase 1's tests validated 03-init-firewall's *own*
# exit behaviour, but never validated what s6-overlay actually *does* with that
# exit code end-to-end -- and s6-overlay's DEFAULT (with S6_BEHAVIOUR_IF_STAGE2_
# FAILS unset) is fail-OPEN. Task 008 baked `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`
# into docker/Dockerfile.base to close that gap.
#
# =2 alone still left a window (FCGy): before the fix, s6-overlay's cont-init.d
# runner went on to run every cont-init.d script ordered after 03 --
# 04-write-credentials, 05-install-claude, 06-overlay-playground,
# 10-plugin-setup, 11-flow-tools-provision -- with a default-ACCEPT OUTPUT
# policy, and only then halted. Now 03-init-firewall halts the container itself
# (s6-overlay's documented /run/s6/basedir/bin/halt, independent of
# S6_BEHAVIOUR_IF_STAGE2_FAILS), and every later stage first calls
# /usr/local/libexec/ai-sandbox/require-egress-firewall, which refuses to let it
# do anything unless 03 confirmed the firewall for this boot. See 03's header
# comment and docs/architecture.md "Halting on firewall failure".
#
# Approach: rather than assert on 03-init-firewall's script exit in isolation
# (the exact gap that let the 008 issue ship through Phase 1), this spec
# exercises the REAL ai-sandbox image through s6-overlay and asserts on the
# *container's* resulting state. It reproduces the production failure trigger
# -- 03-init-firewall giving up because the firewall was never confirmed
# applied -- by running the image with no firewall-init sidecar and a short
# AI_SANDBOX_FIREWALL_WAIT_TIMEOUT, so 03-init-firewall's own wait-then-fail
# path fires. It also passes AI_SANDBOX_CREDENTIALS_JSON_B64, so
# 04-write-credentials -- the first stage ordered after 03 -- would print
# `[04-write-credentials] wrote ...` if it ran: a deterministic, log-visible
# probe that the window stayed closed. The 'confirmed handshake' block below is
# the positive control proving that probe is live. It runs the image directly
# with `docker run` so it can control the sidecar's absence and the wait
# timeout without going through the launcher's full compose assembly. The
# baked env var and rootfs live in Dockerfile.base, so EVERY ai-sandbox variant
# image inherits them; any built variant works here.
Describe 'firewall fail-closed halt (FCGy, S6_BEHAVIOUR_IF_STAGE2_FAILS=2)' integration
  # Short, so 03-init-firewall's wait times out quickly.
  wait_timeout=5
  # Upper bound, in seconds from `docker run`, for the forced-failure container
  # to have stopped: the wait timeout plus headroom for s6-overlay's own boot
  # (~1s) and its shutdown sequence (S6_KILL_GRACETIME, 3s by default). It is
  # tied to the wait timeout, not to how long the remaining cont-init.d stages
  # would take, which is the point: those stages must not run at all.
  halt_bound_secs=$((wait_timeout + 10))
  # Any valid base64; 04-write-credentials would decode it into
  # ~/.claude/.credentials.json and log that it did.
  probe_credentials_b64="$(printf '{"probe":"fcgy"}' | base64 | tr -d '\n')"
  probe_line='[04-write-credentials] wrote'
  # Per-run-unique container names (unique_instance_name, test/spec_helper.sh)
  # so two concurrent `make test.integration` invocations don't collide on
  # the same raw `docker run --name`. This file bypasses `instances create`
  # entirely (see header comment), but unique_instance_name's constraints
  # (^[a-z0-9][a-z0-9_-]*$, <= 40 chars) are a strict subset of what Docker
  # itself accepts for a container name, so calling it directly here is
  # simpler than deriving a separate ad hoc suffix.
  fail_closed_container="$(unique_instance_name firewall-failclosed)"
  fail_open_container="$(unique_instance_name firewall-failopen)"
  confirmed_container="$(unique_instance_name firewall-confirmed)"
  # Where the forced-failure hook records how long the container took to stop
  # (keyed by the per-run-unique container name).
  halt_elapsed_file="${TMPDIR:-/tmp}/${fail_closed_container}.halt-elapsed"

  # Resolve any built ai-sandbox variant image (they all inherit the base ENV);
  # build the default composition if none exists yet. Echoes the image ref.
  resolve_ai_sandbox_image() {
    local img
    img="$(docker images --filter 'reference=ai-sandbox:*' --format '{{.Repository}}:{{.Tag}}' | head -n1)"
    if [ -z "${img}" ]; then
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh build --quiet >/dev/null 2>&1 || return 1
      img="$(docker images --filter 'reference=ai-sandbox:*' --format '{{.Repository}}:{{.Tag}}' | head -n1)"
    fi
    [ -n "${img}" ] || return 1
    printf '%s\n' "${img}"
  }

  # Poll until the named container is no longer running, up to max_secs.
  # Echoes the whole seconds waited. Returns 0 either way so the It examples
  # assert the actual observed state rather than the hook masking it.
  wait_until_stopped() {
    local name="$1" max_secs="${2:-60}" elapsed=0
    while [ "${elapsed}" -lt "${max_secs}" ]; do
      [ "$(docker inspect -f '{{.State.Running}}' "${name}" 2>/dev/null)" = 'false' ] && break
      sleep 1
      elapsed=$((elapsed + 1))
    done
    printf '%s\n' "${elapsed}"
    return 0
  }

  container_is_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = 'true' ]
  }

  # Attempt to attach a session to the container, exactly as user-exec/root-exec
  # (docker exec) would. Non-zero exit == no session could be established.
  try_exec_session() {
    docker exec "$1" sh -c 'echo REACHED' 2>&1
  }

  container_logs() {
    docker logs "$1" 2>&1
  }

  halted_within_bound() {
    local elapsed
    elapsed="$(cat "${halt_elapsed_file}")"
    printf 'stopped after ~%ss (bound %ss)\n' "${elapsed}" "${halt_bound_secs}"
    [ -n "${elapsed}" ] && [ "${elapsed}" -le "${halt_bound_secs}" ]
  }

  Describe 'with a forced firewall-init failure (image default: fail-closed)'
    start_failed_firewall_container() {
      local img
      img="$(resolve_ai_sandbox_image)" || return 1
      docker rm -f "${fail_closed_container}" >/dev/null 2>&1 || true
      # No firewall-init sidecar in this compose-less run, so the handshake
      # marker never appears and 03-init-firewall times out -- the same
      # failure any real sidecar failure produces.
      docker run -d --name "${fail_closed_container}" \
        -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT="${wait_timeout}" \
        -e AI_SANDBOX_CREDENTIALS_JSON_B64="${probe_credentials_b64}" \
        "${img}" >/dev/null || return 1
      # Budget well past the bound, so a slow halt is measured and reported
      # by the 'prompt halt' example rather than cut off here.
      wait_until_stopped "${fail_closed_container}" 90 > "${halt_elapsed_file}"
    }
    remove_failed_firewall_container() {
      docker rm -f "${fail_closed_container}" >/dev/null 2>&1 || true
      rm -f "${halt_elapsed_file}"
    }

    BeforeAll 'start_failed_firewall_container'
    AfterAll 'remove_failed_firewall_container'

    It 'halts the container (it is no longer running) instead of failing open'
      # The core fail-closed property. Against the pre-008 configuration (env
      # unset) and without 03's own halt, this container would instead finish
      # booting and stay running with an unrestricted OUTPUT policy.
      When call container_is_running "${fail_closed_container}"
      The status should be failure
    End

    It 'exited nonzero, distinguishing a hard failure from a slow-but-healthy start'
      When call docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${fail_closed_container}"
      The output should include 'exited'
      The output should not include 'exited 0'
      The status should be success
    End

    It 'halted promptly: within a bound tied to the wait timeout, not to the remaining boot'
      When call halted_within_bound
      The output should include 'stopped after'
      The status should be success
    End

    It 'never ran a stage ordered after 03: 04-write-credentials did not write credentials'
      # FCGy's window. Before the fix this line appeared after 03's failure,
      # because the cont-init.d runner kept going with egress unrestricted.
      When call container_logs "${fail_closed_container}"
      The output should not include "${probe_line}"
    End

    It 'every stage after 03 was refused by the firewall gate'
      When call container_logs "${fail_closed_container}"
      The output should include '[04-write-credentials] not running: 03-init-firewall did not confirm the egress firewall'
      The output should include '[11-flow-tools-provision] not running: 03-init-firewall did not confirm the egress firewall'
    End

    It 'leaves no session reachable: docker exec into the halted container fails'
      # user-exec / root-exec / `docker compose exec` all reduce to `docker
      # exec`; none can attach to a stopped container.
      When call try_exec_session "${fail_closed_container}"
      The output should not include 'REACHED'
      The status should not be success
    End

    It 'never reached stage 3: legacy-services (s6 longruns) never started'
      # The point at which a sandboxed session becomes reachable is never
      # crossed. A normal boot logs "legacy-services successfully started"; a
      # halted boot never does.
      When call container_logs "${fail_closed_container}"
      The output should not include 'legacy-services successfully started'
    End

    It 'surfaces a diagnosable reason in the container logs'
      When call container_logs "${fail_closed_container}"
      The output should include 'refusing to start the sandbox without a confirmed egress firewall'
      The output should include 'halting the container boot'
      The output should include 'legacy-cont-init'
    End
  End

  Describe 'the same forced failure with S6_BEHAVIOUR_IF_STAGE2_FAILS=0 (runtime override of the baked value)'
    # Before FCGy this block was the fail-OPEN witness: overriding the baked =2
    # back to s6-overlay's default left the container running and attachable
    # after the same forced failure. 03-init-firewall now halts the container
    # itself, so the override no longer reopens anything; this block pins that.
    # (The forced-failure block above still proves the halt comes from the
    # firewall failure, not an unrelated crash: it asserts 03's own refusal and
    # halt messages. The confirmed-handshake block below proves the image
    # otherwise boots.)
    start_failopen_container() {
      local img
      img="$(resolve_ai_sandbox_image)" || return 1
      docker rm -f "${fail_open_container}" >/dev/null 2>&1 || true
      docker run -d --name "${fail_open_container}" \
        -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT="${wait_timeout}" \
        -e AI_SANDBOX_CREDENTIALS_JSON_B64="${probe_credentials_b64}" \
        -e S6_BEHAVIOUR_IF_STAGE2_FAILS=0 \
        "${img}" >/dev/null || return 1
      wait_until_stopped "${fail_open_container}" 90 >/dev/null
    }
    remove_failopen_container() {
      docker rm -f "${fail_open_container}" >/dev/null 2>&1 || true
    }

    BeforeAll 'start_failopen_container'
    AfterAll 'remove_failopen_container'

    It 'still halts: the container does not stay running'
      When call container_is_running "${fail_open_container}"
      The status should be failure
    End

    It 'still exits nonzero'
      When call docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${fail_open_container}"
      The output should include 'exited'
      The output should not include 'exited 0'
      The status should be success
    End

    It 'still never runs a stage ordered after 03'
      When call container_logs "${fail_open_container}"
      The output should not include "${probe_line}"
    End

    It 'and no session is reachable on it'
      When call try_exec_session "${fail_open_container}"
      The output should not include 'REACHED'
      The status should not be success
    End
  End

  Describe 'positive control: a confirmed handshake opens the gate'
    # Stands in for the firewall-init sidecar's handshake step only: echoes
    # 03-init-firewall's per-boot token back into the marker, as
    # docker/init-firewall-sidecar.sh does once the firewall is verified. (No
    # firewall is applied; this container exists only to prove the probe and
    # the gate's open path, then is removed.) Shows the 04 probe line above is
    # live -- 04 does print it when allowed to run -- and that a confirmed
    # handshake still runs every later stage.
    confirmed_wait_timeout=60
    start_confirmed_container() {
      local img elapsed=0
      img="$(resolve_ai_sandbox_image)" || return 1
      docker rm -f "${confirmed_container}" >/dev/null 2>&1 || true
      docker run -d --name "${confirmed_container}" \
        -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT="${confirmed_wait_timeout}" \
        -e AI_SANDBOX_CREDENTIALS_JSON_B64="${probe_credentials_b64}" \
        "${img}" >/dev/null || return 1
      while [ "${elapsed}" -lt 30 ]; do
        # shellcheck disable=SC2016 # expanded inside the container, not here
        docker exec -u root "${confirmed_container}" sh -c '
          d=/var/lib/ai-sandbox-firewall
          t="$(cat "$d/expected-token" 2>/dev/null)" && [ -n "$t" ] &&
            printf "%s\n" "$t" > "$d/applied"' >/dev/null 2>&1 && break
        sleep 1
        elapsed=$((elapsed + 1))
      done
      elapsed=0
      while [ "${elapsed}" -lt 60 ]; do
        docker logs "${confirmed_container}" 2>&1 | grep -q 'legacy-services successfully started' && return 0
        container_is_running "${confirmed_container}" || return 0
        sleep 1
        elapsed=$((elapsed + 1))
      done
      return 0
    }
    remove_confirmed_container() {
      docker rm -f "${confirmed_container}" >/dev/null 2>&1 || true
    }

    BeforeAll 'start_confirmed_container'
    AfterAll 'remove_confirmed_container'

    It 'boots to a running container'
      When call container_is_running "${confirmed_container}"
      The status should be success
    End

    It 'runs the later stages: 04-write-credentials logs the probe line and the gate refuses nothing'
      When call container_logs "${confirmed_container}"
      The output should include 'egress firewall confirmed applied by firewall-init sidecar'
      The output should include "${probe_line}"
      The output should not include 'not running: 03-init-firewall did not confirm'
      The output should include 'legacy-services successfully started'
    End
  End
End
