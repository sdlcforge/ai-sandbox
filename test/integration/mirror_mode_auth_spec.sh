# shellcheck shell=bash
# shellcheck disable=SC2016 # we want unexpanded shell expressions sent into the container
#
# Phase-08 task 004: proves, against a real container, that a mirror-mode
# instance supplied with a caller-provided credential actually authenticates
# -- and that an instance with no credential still boots exactly as it does
# today. This is the phase's acceptance evidence; tasks 001-003 (token
# intake/transport, compose wiring, lifecycle/teardown) are the placement
# this file exercises, not re-tests.
#
# Two layers, so the suite DEGRADES rather than FAILS on a machine with no
# real Anthropic token available -- the normal state of a dev/CI host:
#
#   Layer one (Requirement 1, always runs): a fake, obviously-test-only
#   token (`sk-ant-oat01-TESTONLY-<random>`) proves the whole chain --
#   intake (AI_SANDBOX_CLAUDE_TOKEN_FILE), artifact materialization
#   (src/claude-credentials.sh), placement (the nested single-file bind,
#   docker-compose.claude-credentials.yaml), and Claude Code's own
#   credential resolution -- by pointing ANTHROPIC_BASE_URL at a local HTTP
#   sink INSIDE the container (test/integration/support/mirror-mode-auth-
#   sink.py) and asserting the sink observed
#   `authorization: Bearer sk-ant-oat01-TESTONLY-...`. This is the exact
#   technique plan/notes/claude-code-credential-resolution.md used for its
#   own container evidence. No real Anthropic account is touched.
#
#   Layer two (Requirement 2, opt-in): gated on
#   AI_SANDBOX_TEST_CLAUDE_TOKEN holding a real `claude setup-token` value.
#   Absent (the common case): the one example that needs it SKIPS with a
#   message naming the variable -- never fails, never silently passes.
#   Present: starts a mirror-mode instance with that token and asserts
#   `claude -p '...'` returns a real completion, against the real Anthropic
#   API.
#
#   Layer three (Requirement 3, always runs): the regression guard for
#   every existing ai-sandbox user -- a mirror-mode instance started with NO
#   credential input still boots, emits no warning/error, and leaves no new
#   host state under ~/.claude (in particular no Docker-created, stray
#   0644 .credentials.json -- the exact hazard
#   plan/notes/claude-code-credential-resolution.md documents Docker
#   creating when a nested bind's target does not already exist).
#
# --- Adaptation of the phase's stated acceptance bar ------------------------
#
# plan/phases/mirror-mode-credentials.md states the bar as
# `claude --agent flow-manager -p '...'`, which additionally requires the
# `flow` plugin, its marketplace, and its agents to be installed and
# resolvable -- a flow-side composition this repository's own suite has no
# business depending on. Both layers here use a plain `claude -p '<prompt>'`
# instead: it exercises exactly what this phase built (credential intake,
# placement, and Claude Code's own resolution reaching an authenticated
# state), without coupling this suite to a different repository's plugin
# ecosystem. Recorded here and in the task report per the task doc's
# instruction to note the adaptation.
#
# --- Why the sink and the onboarding-seed step run as root, not HOST_USER --
#
# `docker exec` with no `-u` runs as the image's own default user, which
# (docker/Dockerfile.base's final `USER root` before `ENTRYPOINT ["/init"]`,
# so s6-overlay's PID 1 runs as root -- see that file's own comment) is
# root, not the mirrored host user. The sink (a detached background
# process) and the one-shot .claude.json onboarding-bypass edit both use
# that default (no `-u`) deliberately: root can always write regardless of
# a file's existing ownership, sidestepping the fact that
# docker/Dockerfile.base's `COPY --from=tool-cache .claude.json ...` (no
# `--chown`) lands the baked-in file owned by root:root. The actual
# `claude -p` invocation under test, by contrast, always goes through
# `./bin/ai-sandbox.sh ... user-exec`, which execs as the mirrored host
# user (src/utils.sh forward_exec()) -- the realistic caller identity this
# phase is designed for.
#
# --- Egress-firewall / loopback interaction (Requirement 1) ----------------
#
# docker/init-firewall.sh unconditionally ACCEPTs all outbound loopback
# traffic (`iptables -A OUTPUT -o lo -j ACCEPT`, applied before any
# allow-listed destination rule), so the sink's 127.0.0.1-only listener is
# never subject to the egress allow-list at all. The dedicated
# "loopback reachability" example below is the empirical confirmation of
# that code-inspection finding, not a redundant re-check -- if the firewall
# ever did interfere with loopback, that example (not the header-content
# assertion, which would simply never receive a request) is what would
# catch and name it.
#
# --- Fixture-only onboarding bypass, not a product-behavior change ---------
#
# seed_onboarding_bypass() below writes exactly the
# `{hasCompletedOnboarding:true, autoUpdates:false,
# bypassPermissionsModeAccepted:false}` shape Claude Code's OWN internal
# eval harness uses for a from-scratch config directory (confirmed by
# reading the shipped 2.1.261 bundle's `ra()` eval-harness setup function)
# -- test-fixture seeding, not a change to any file this project ships. It
# is best-effort: Claude Code's own `-p`/print-mode help text states the
# workspace TRUST dialog is unconditionally skipped in non-interactive mode,
# so this step is insurance against the separate onboarding-banner path
# the task doc calls out, not a hard dependency of the sink assertion
# itself.
#
# --- Naming and cleanup -----------------------------------------------------
#
# Every instance below uses unique_instance_name() (test/integration/
# support/unique-instance-name.sh) so two concurrent `make test.integration`
# runs never collide, and every layer's AfterAll deletes its own instance
# unconditionally (including on a failed setup) -- see delete_* below. The
# closing "test hygiene" Describe greps `docker ps -a` / `docker volume ls`
# for this shellspec process's own PID suffix (the `-$$-` unique_instance_
# name() embeds in every name it mints) so a leftover container or volume
# from THIS file specifically fails loudly rather than passing unnoticed.
Describe 'Mirror-mode Claude credential integration coverage (phase-08 task 004)' integration
  Include "$PWD/test/spec_helper.sh"

  # Mirrors container_boot_spec.sh / staged_home_named_instance_boot_spec.sh's
  # bounded-poll style exactly -- waits for the legacy-services completion
  # marker (or container death, whichever first) rather than a fixed sleep.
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

  # See this file's header ("Fixture-only onboarding bypass") for why this
  # runs and why it is best-effort (`|| true`): it is insurance, not a hard
  # dependency of any assertion below.
  seed_onboarding_bypass() {
    local name="$1"
    docker exec "${name}" python3 -c '
import json, os
p = os.path.expanduser("~/.claude.json")
try:
    with open(p) as f:
        data = json.load(f)
except Exception:
    data = {}
data["hasCompletedOnboarding"] = True
data.setdefault("autoUpdates", False)
data.setdefault("bypassPermissionsModeAccepted", False)
with open(p, "w") as f:
    json.dump(data, f)
' >/dev/null 2>&1 || true
  }

  Describe 'layer one: a fake credential reaches the wire (Requirement 1, no real account)'
    instance_name="$(unique_instance_name mirror-auth)"
    container_name="ai-sandbox-${instance_name}"
    token_file="${TMPDIR:-/tmp}/ai-sandbox-mirror-auth-token.$$"
    sink_src="${PWD}/test/integration/support/mirror-mode-auth-sink.py"
    sink_container_script='/tmp/ai-sandbox-mirror-auth-sink.py'
    sink_container_log='/tmp/ai-sandbox-mirror-auth-sink.log'
    sink_port=18946
    mount_point="${HOME}/.claude/.credentials.json"

    create_with_credential() {
      # Clearly-fake, obviously-test-only token (Requirement 4): TESTONLY
      # stays in the literal so no reader of CI logs could mistake this for
      # a real credential, and the random suffix keeps it unique per run.
      # `umask 077` around the write, not a create-then-chmod -- see layer
      # two's create_with_real_credential() below. This token is synthetic and
      # worth nothing, but the two helpers should not model two different
      # habits for the same file.
      ( umask 077
        printf 'sk-ant-oat01-TESTONLY-%s\n' \
          "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')" > "${token_file}" )

      # Subshell: unset/export below must not leak into this shellspec
      # process's own environment (or any sibling Describe block's), only
      # into the one `instances create` invocation. Requirement 1: the
      # environment must not be able to cheat the result, so
      # ANTHROPIC_API_KEY / ANTHROPIC_AUTH_TOKEN / CLAUDE_CODE_OAUTH_TOKEN
      # are unset here (transport is A2, the nested file bind -- see task
      # 001's Status -- so CLAUDE_CODE_OAUTH_TOKEN must stay unset too).
      # shellcheck disable=SC2030,SC2031 # the subshell IS the isolation --
      # these exports/unsets are deliberately scoped to this one `instances
      # create` call and are not meant to be visible outside it.
      ( unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${token_file}"
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
        ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet
      ) 2> "./.ai-sandbox.${instance_name}.startup.log" || {
        cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
        echo "Instance '${instance_name}' (with a fake Claude credential) failed to become ready" 1>&2
        return 1
      }
      return 0
    }

    wait_for_sink_ready() {
      local name="$1" port="$2" max_secs="${3:-15}" elapsed=0
      while [ "${elapsed}" -lt "${max_secs}" ]; do
        if docker exec "${name}" python3 -c \
          "import socket; socket.create_connection(('127.0.0.1', ${port}), timeout=1).close()" \
          >/dev/null 2>&1; then
          return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
      done
      return 1
    }

    run_layer_one() {
      wait_for_full_boot "${container_name}" 45 || {
        echo "Instance '${instance_name}' never reached a fully-booted state" 1>&2
        return 1
      }

      seed_onboarding_bypass "${container_name}"

      docker cp "${sink_src}" "${container_name}:${sink_container_script}" || {
        echo "Failed to copy the auth sink into '${container_name}'" 1>&2
        return 1
      }
      # -d (detach): the sink must keep serving for the whole example set,
      # well past this BeforeAll returning. Runs as root (see header) --
      # container_name's exec default, no -u needed.
      docker exec -d "${container_name}" python3 "${sink_container_script}" \
        --port "${sink_port}" --log "${sink_container_log}" --status 401 || {
        echo "Failed to start the auth sink inside '${container_name}'" 1>&2
        return 1
      }
      wait_for_sink_ready "${container_name}" "${sink_port}" 15 || {
        echo "Auth sink inside '${container_name}' never became reachable on 127.0.0.1:${sink_port} (possible egress-firewall interference with loopback traffic -- see this spec's header)" 1>&2
        return 1
      }

      # claude's own exit status is deliberately IGNORED here: a fake token
      # is expected to be rejected by the sink's 401, and the file-route
      # 401 path (no refreshToken to attempt a refresh with) may exit
      # non-zero immediately. What this task's Requirement 1 asks for is
      # that the sink observed the bearer header BEFORE that rejection --
      # a separate, explicit assertion below reads the sink's own log for
      # that, independent of claude's exit code or stdout.
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c \
        "timeout 30 env ANTHROPIC_BASE_URL=http://127.0.0.1:${sink_port} claude -p 'reply with the single word OK'" \
        >/dev/null 2>&1 || true
      return 0
    }

    delete_instance() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
      rm -f "${token_file}"
    }

    BeforeAll 'create_with_credential'
    BeforeAll 'run_layer_one'
    AfterAll 'delete_instance'

    fetch_sink_log() {
      docker exec "${container_name}" cat "${sink_container_log}" 2>/dev/null
    }

    env_cannot_cheat_the_result() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c \
        'echo "[${ANTHROPIC_API_KEY:-}][${ANTHROPIC_AUTH_TOKEN:-}][${CLAUDE_CODE_OAUTH_TOKEN:-}]"'
    }

    mount_point_mode() {
      stat -f '%OLp' "${mount_point}" 2>/dev/null
    }

    It 'reaches a fully-booted, running state with the fake credential mounted'
      When call container_running "${container_name}"
      The status should be success
    End

    It 'carries no ANTHROPIC_API_KEY / ANTHROPIC_AUTH_TOKEN / CLAUDE_CODE_OAUTH_TOKEN in the container (the environment cannot cheat the result)'
      When call env_cannot_cheat_the_result
      The output should include '[][][]'
    End

    It 'confirms loopback reachability to the local sink is not blocked by the egress firewall'
      When call wait_for_sink_ready "${container_name}" "${sink_port}" 1
      The status should be success
    End

    It 'has the local sink observe the fake bearer token end to end (intake -> artifact materialization -> placement -> Claude Code'"'"'s own resolution)'
      expected_bearer="Bearer $(tr -d '[:space:]' < "${token_file}")"
      When call fetch_sink_log
      The output should include "${expected_bearer}"
    End

    It 'pre-creates the shared credential mount point at 0600, never a Docker-fallback 0644'
      When call mount_point_mode
      The output should eq '600'
    End
  End

  Describe 'layer two: a real completion, opt-in (Requirement 2)'
    instance_name="$(unique_instance_name mirror-auth-real)"
    container_name="ai-sandbox-${instance_name}"
    token_file="${TMPDIR:-/tmp}/ai-sandbox-mirror-auth-real-token.$$"
    claude_out="${TMPDIR:-/tmp}/ai-sandbox-mirror-auth-real-claude-out.$$"
    real_completion_marker='MIRROR_AUTH_OK'

    create_with_real_credential() {
      : > "${claude_out}"
      # Gate the WHOLE setup on the opt-in variable, not just the assertion
      # below -- with no real token there is nothing this Describe should
      # spend a container boot on. The one example below still names the
      # variable via `Skip if` regardless of whether setup ran.
      if [ -z "${AI_SANDBOX_TEST_CLAUDE_TOKEN:-}" ]; then
        return 0
      fi

      # The real token lives only in this env var and this file -- never in
      # argv (printf is a shell builtin here, not a forked process, so it
      # never appears in `ps`) and never logged.
      #
      # `umask 077` around the write rather than a create-then-chmod: this
      # file lands in a SHARED temp directory and holds a real credential, so
      # it must never exist world-readable at the ambient umask default, not
      # even for the instant between the redirection and a `chmod`.
      ( umask 077; printf '%s\n' "${AI_SANDBOX_TEST_CLAUDE_TOKEN}" > "${token_file}" )

      # shellcheck disable=SC2030,SC2031 # the subshell IS the isolation --
      # see layer one's identical pattern above for the full rationale.
      ( unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${token_file}"
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
        ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet
      ) 2> "./.ai-sandbox.${instance_name}.startup.log" || {
        cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
        echo "Instance '${instance_name}' (with a real Claude credential) failed to become ready" 1>&2
        return 1
      }

      wait_for_full_boot "${container_name}" 45 || {
        echo "Instance '${instance_name}' never reached a fully-booted state" 1>&2
        return 1
      }

      seed_onboarding_bypass "${container_name}"

      # Adapted acceptance bar -- see this file's header. A plain `claude -p`
      # against the REAL Anthropic API (no ANTHROPIC_BASE_URL override here,
      # unlike layer one).
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c \
        "timeout 60 claude -p 'Reply with exactly one word and nothing else: ${real_completion_marker}'" \
        > "${claude_out}" 2>&1
      return 0
    }

    delete_with_real_credential() {
      if [ -n "${AI_SANDBOX_TEST_CLAUDE_TOKEN:-}" ]; then
        ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
      fi
      rm -f "${token_file}" "${claude_out}"
    }

    BeforeAll 'create_with_real_credential'
    AfterAll 'delete_with_real_credential'

    fetch_real_claude_output() {
      cat "${claude_out}" 2>/dev/null
    }

    It 'returns a real completion rather than "Not logged in" / "Please run /login" / a 401'
      Skip if 'no real Claude token available -- set AI_SANDBOX_TEST_CLAUDE_TOKEN=<claude setup-token value> to exercise layer two' [ -z "${AI_SANDBOX_TEST_CLAUDE_TOKEN:-}" ]
      When call fetch_real_claude_output
      The output should include "${real_completion_marker}"
      The output should not include 'Not logged in'
      The output should not include 'Please run /login'
    End
  End

  Describe 'layer three: the no-credential path is unchanged (Requirement 3, regression guard)'
    instance_name="$(unique_instance_name mirror-noauth)"
    container_name="ai-sandbox-${instance_name}"
    mount_point="${HOME}/.claude/.credentials.json"
    pre_state_file="${TMPDIR:-/tmp}/ai-sandbox-mirror-noauth-prestate.$$"

    mount_point_state() {
      if [ -e "${mount_point}" ]; then
        printf 'exists:%s\n' "$(stat -f '%OLp' "${mount_point}" 2>/dev/null || echo '?')"
      else
        printf 'absent\n'
      fi
    }

    record_pre_state() {
      mount_point_state > "${pre_state_file}"
    }

    create_without_credential() {
      # No AI_SANDBOX_CLAUDE_TOKEN_FILE at all -- the overwhelmingly common
      # case for every existing ai-sandbox user. Explicitly unset (not just
      # left alone) in case a caller's own environment happens to export
      # one of these, so this example genuinely exercises the "no input"
      # path rather than accidentally inheriting a stray value.
      # shellcheck disable=SC2030,SC2031 # the subshell IS the isolation --
      # see layer one's identical pattern above for the full rationale.
      ( unset AI_SANDBOX_CLAUDE_TOKEN_FILE AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
        ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet
      ) 2> "./.ai-sandbox.${instance_name}.startup.log" || {
        cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
        echo "Instance '${instance_name}' (no credential input) failed to become ready" 1>&2
        return 1
      }
      wait_for_full_boot "${container_name}" 45 || {
        echo "Instance '${instance_name}' never reached a fully-booted state" 1>&2
        return 1
      }
      return 0
    }

    delete_without_credential() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
      rm -f "${pre_state_file}"
    }

    BeforeAll 'record_pre_state'
    BeforeAll 'create_without_credential'
    AfterAll 'delete_without_credential'

    post_state_matches_pre_state() {
      local pre post
      pre="$(cat "${pre_state_file}" 2>/dev/null)"
      post="$(mount_point_state)"
      [ "${pre}" = "${post}" ]
    }

    mount_point_is_never_a_stray_0644_file() {
      if [ ! -e "${mount_point}" ]; then
        return 0
      fi
      [ "$(stat -f '%OLp' "${mount_point}" 2>/dev/null)" != '644' ]
    }

    startup_log_has_no_warning_or_error() {
      cat "./.ai-sandbox.${instance_name}.startup.log" 2>/dev/null
    }

    It 'boots successfully with no credential input (today'"'"'s default, unchanged)'
      When call container_running "${container_name}"
      The status should be success
    End

    It 'emits no warning or error to stderr on the no-credential path'
      When call startup_log_has_no_warning_or_error
      The output should not include 'Error'
      The output should not include 'warn:'
    End

    It 'produces no new host state under ~/.claude (task 001-003 credential wiring is a no-op with no token)'
      When call post_state_matches_pre_state
      The status should be success
    End

    It 'never leaves a Docker-fallback 0644 stray file at the shared credential mount point'
      When call mount_point_is_never_a_stray_0644_file
      The status should be success
    End
  End

  # Runs last (ShellSpec evaluates Describe blocks in file order, and this
  # project's .shellspec sets no --jobs, so execution here is sequential,
  # not parallel) -- by the time these examples run, every Describe block
  # above has already run its own AfterAll teardown. unique_instance_name()
  # embeds this shellspec process's own PID ($$) as "-$$-" in every name it
  # mints (see that file's own doc comment), so grepping for that substring
  # scopes these checks to exactly the containers/volumes THIS file created,
  # independent of any other concurrent `make test.integration` run (a
  # different process, a different PID) or any pre-existing unrelated
  # instance.
  Describe 'test hygiene: this file leaves no container or volume behind'
    no_leftover_containers() {
      ! docker ps -a --filter 'label=ai.sandbox.managed=true' --format '{{.Names}}' \
        | grep -q -- "-$$-"
    }

    no_leftover_volumes() {
      ! docker volume ls --format '{{.Name}}' | grep -q -- "-$$-"
    }

    It 'has stopped and removed every container this file created'
      When call no_leftover_containers
      The status should be success
    End

    It 'has removed every per-instance volume this file created'
      When call no_leftover_volumes
      The status should be success
    End
  End
End
