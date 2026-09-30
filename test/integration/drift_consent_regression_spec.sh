# shellcheck shell=bash
#
# Real-Docker integration coverage for
# plan/phase-03-compose-hash-drift-detection/003-drift-regression-integration-specs.md:
# proves that every confirmed host-state drift input from
# plan/notes/root-cause-investigation.md's Q2/Q3 tables now goes through
# start_consent_gate() (src/utils.sh) instead of silently recreating the
# container, for both a stopped and a running instance, and locks in the
# SSH-dead-stopped-instance prompt/abort phase-02's own regression spec
# (ssh_socket_pinning_spec.sh) deliberately left uncovered because "no
# consent gate exists yet" at the time it was written. It adds test files
# only.
#
# --- Requirement 1: the pty harness, and why this file only ever types 'n' ---
#
# Integration specs normally run with a non-TTY stdin, which auto-confirms
# every prompt (confirm_stop_running(), src/utils.sh) -- so observing the
# consent gate at all requires a real pty. This file uses the research's own
# harness, `printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh <name>
# <verb>` (plan/notes/root-cause-investigation.md's "Environment" section),
# wrapped in the dc_pty_decline()/dc_pty_decline_enter() helpers below so
# every example uses the same one (Requirement 1's own ask).
#
# Before writing the full matrix, this harness was verified directly against
# a real Docker daemon (not itself a persisted example here -- the same way
# phase-03/002's own manual pty check, recorded in that task's Status
# section, was never turned into a spec): a declined running-instance drift
# showed the exact prompt text and 'Aborted.', exited 1, and left `.Id`
# untouched; a declined stopped-instance drift showed the stopped prompt
# text, 'Not recreating.', the not-applied Notice, exited 0, and left the
# container running; a confirmed drift (see below) recreated the container.
# It was reliable every time. Only the DECLINE side of this file's examples
# ever uses the pty -- see the next paragraph for why the CONFIRM side
# deliberately does not.
#
# phase-03/002's own Status section documents a harness caveat: input typed
# before the prompt can be consumed by the `docker compose build` that
# ensure_image() now runs before the gate on any invocation whose image is
# (or looks, via the pre-existing is_build_stale() mtime staleness defect,
# hioY) stale -- a pre-typed 'y' can therefore be silently read as a decline.
# That failure mode cannot affect this file's own assertions: every
# "declined" example only ever asserts on what a decline produces, and an
# empty/EOF-consumed answer defaults to exactly the same decline branch as a
# real 'n' -- so the pty harness is reliable for decline regardless of
# whether a rebuild eats the byte first. The "confirmed" side of every
# example below therefore deliberately does NOT type 'y' through a pty at
# all; it uses a plain non-TTY invocation, which confirm_stop_running()
# auto-confirms unconditionally (Requirement 2's own "y, or the default
# non-TTY run" wording allows exactly this) -- sidestepping the timing
# hazard entirely rather than fighting it.
#
# `enter` needed one more adjustment, also confirmed against a real Docker
# daemon while writing this file: a bare `printf 'n\n'` through the pty
# leaves the entered interactive zsh sitting at a fresh prompt indefinitely
# (closing the pipe's write end does not make Docker's pty deliver an EOF
# the shell notices) -- so dc_pty_decline_enter() queues a second line,
# `exit`, forcing the shell to terminate right after the stray 'n' is
# rejected. This is the "command-mode or immediately-exiting shell" the task
# doc's Requirement 4 asks for; the queued 'n' still reaches zsh as `command
# not found: n` (plan/notes/ssh-bind-source-liveness.md's Q5 records the same
# evidence), which is what proves no prompt was shown.
#
# --- Requirement 6: instance grouping ---
#
# Five real Docker instances, not eight, cover the whole matrix:
#   - "ra" (running): ANTHROPIC_API_KEY, the plugin dot-dir auto-mount, and
#     a volume-maps edit, applied cumulatively (never reverted mid-run --
#     only in the final AfterAll, after the instance itself is already
#     deleted, exactly mirroring this task doc's own Requirement 5 wording,
#     "restore it in an After/AfterAll hook ... delete every instance in
#     AfterAll") -- then the running no-change start/enter baseline reuses
#     the same, by-then-settled instance.
#   - "sa" (stopped): the same three inputs, cumulatively, with an explicit
#     `stop` at the top of every input's own setup (idempotent -- see
#     dc_ensure_stopped()'s own comment) undoing whatever the previous
#     input's decline/confirm branch left the container as -- then the
#     stopped no-change start baseline reuses the settled instance.
#   - "rn"/"sn": the profile `network.allow` input needs its own profile
#     present from `create` (the task doc's own wording), so it cannot share
#     ra/sa's plain-default instances; one running, one stopped.
#   - "sd": the SSH-dead-stopped scenario (Requirement 3), which needs its
#     own private ssh-agent pair.
#
# Every host-state mutation (the plugin dot-dir + its installed_plugins.json
# entry, the volume-maps file, the network.allow profile file) is isolated to
# files this spec itself creates/backs up, and restored in that instance
# group's own AfterAll, per Requirement 5 -- so no other spec sharing the
# staged HOME fixture (test/integration/support/stage-home.sh) is affected.
#
# Naming: every per-instance-group variable and function below carries that
# group's own prefix (ra_/sa_/rn_/sn_/sd_), plus dc_ for the handful of
# helpers genuinely shared across every group -- mirroring
# ssh_socket_pinning_spec.sh's own header-comment rationale: bash has no
# per-Describe scoping, so a same-named top-level assignment or function
# definition in two different groups would silently clobber each other
# during ShellSpec's up-front, whole-file tree-evaluation pass, well before
# any example actually runs.
#
# Conventions mirrored from elsewhere in this suite:
#   - unique_instance_name() (test/spec_helper.sh) for per-run-unique naming.
#   - stderr+stdout redirected to a per-invocation log file, checked on
#     failure only, and asserted from directly in the passing case:
#     docker_proxy_explicit_profile_override_spec.sh.
#   - A `${TMPDIR:-/tmp}/<instance>.state` scratch directory, and passing
#     values (a socket path, a container ID captured mid-run) between
#     ShellSpec hooks via small state FILES rather than plain bash
#     variables: firewall_fail_closed_launcher_spec.sh's state_dir,
#     ssh_socket_pinning_spec.sh's sock-a/sock-b files. This isn't just
#     stylistic -- BeforeAll/It/After/AfterAll hooks are not guaranteed to
#     share the exact same shell state a plain variable assignment would
#     need, and every existing multi-hook spec in this suite already uses
#     files for this reason.
#   - Private ssh-agents under a forwarding-capable `/Users/...` directory,
#     never the invoking user's own agent, with a throwaway ed25519 key and
#     `timeout`-wrapped in-container `ssh-add -l`: ssh_socket_pinning_spec.sh
#     (itself following plan/notes/ssh-bind-source-liveness.md's own
#     "Socket location" finding) -- reused directly for the "sd" group,
#     Requirement 3's own instruction.
#   - A throwaway profile injected via XDG_CONFIG_HOME rather than the
#     shipped ./profiles/ directory: network_allow_spec.sh,
#     declared_mounts_spec.sh.
#   - `delete --quiet --yes` in AfterAll (Requirement 5).
#
# Firewall re-apply coverage (followup Ssa5): each running-instance confirmed
# block also checks that the firewall-init sidecar re-applied the rules into
# the recreated container (fresh `applied` marker, default-deny egress, and --
# for the rn group -- the drifted network.allow entry reachable).
#
# Measured runtime (Requirement 6): reported in this task's own Status
# section, not duplicated here.

export AI_SANDBOX_SKIP_PLUGIN_CHECK=1

Describe 'Host-state drift now goes through the consent gate (phase-03/003 regression)' integration
  # --- Shared helpers (Requirement 1) --------------------------------------

  dc_container_id() {
    docker inspect -f '{{.Id}}' "$1" 2>/dev/null
  }
  dc_container_status() {
    docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null
  }
  # dc_firewall_marker_is_current CONTAINER -- 0 only when the firewall-init
  # sidecar's `applied` marker exists in CONTAINER as a regular (non-symlink)
  # file and its mtime is at or after CONTAINER's current .State.StartedAt;
  # 1 otherwise (including an empty/unreadable StartedAt). Mirrors
  # _boot_complete_marker_is_current() (src/utils.sh), reimplemented here
  # because integration specs do not source bin/ai-sandbox.sh. Root exec: the
  # marker directory is root-owned mode 700.
  dc_firewall_marker_is_current() {
    local container="$1" started_at
    started_at="$(docker inspect -f '{{.State.StartedAt}}' "${container}" 2>/dev/null)"
    [ -n "${started_at}" ] || return 1
    # shellcheck disable=SC2016 # $1/$2 are expanded by the container's sh, not here
    docker exec -u root "${container}" sh -c \
      'test -f "$1" && [ ! -L "$1" ] && marker_epoch=$(stat -c %Y "$1" 2>/dev/null) && started_epoch=$(date -d "$2" +%s 2>/dev/null) && [ "${marker_epoch}" -ge "${started_epoch}" ]' \
      sh /var/lib/ai-sandbox-firewall/applied "${started_at}" >/dev/null 2>&1
  }
  # dc_egress_probe CONTAINER URL -- prints curl's HTTP status code; the exit
  # status is curl's own (non-zero when the connection is blocked).
  dc_egress_probe() {
    docker exec "$1" curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "$2"
  }
  dc_ssh_label() {
    docker inspect -f '{{index .Config.Labels "ai.sandbox.ssh-auth-sock-host"}}' "$1" 2>/dev/null
  }

  # dc_pty_decline INSTANCE VERB LOGFILE -- the shared pty harness
  # (Requirement 1). `script`'s own exit status is the wrapped process's exit
  # status on macOS/BSD (confirmed directly against a real Docker daemon
  # while writing this file, per this file's header comment) -- callers
  # capture "$?" straight off this call.
  dc_pty_decline() {
    local instance="$1" verb="$2" logfile="$3"
    printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh "${instance}" "${verb}" > "${logfile}" 2>&1
  }

  # dc_pty_decline_enter INSTANCE LOGFILE -- same harness, `enter`-specific:
  # see this file's header comment for why a bare queued 'n' alone leaves the
  # entered shell hanging, and why a queued 'exit' fixes that.
  dc_pty_decline_enter() {
    local instance="$1" logfile="$2"
    printf 'n\nexit\n' | script -q /dev/null ./bin/ai-sandbox.sh "${instance}" enter > "${logfile}" 2>&1
  }

  # dc_ensure_stopped INSTANCE -- idempotent: `stop` against an
  # already-stopped container is a safe no-op (src/index.sh's `stop` arm only
  # prompts via confirm_stop_running() when is_container_running() is true,
  # then unconditionally runs `docker compose ... stop`, which no-ops when
  # nothing is running). Used at the top of every cumulative input's own
  # setup on the "sa"/"sn" (stopped) groups below to undo whatever the
  # previous input's decline (keep-mode start) or confirm (recreate) branch
  # left the container as.
  dc_ensure_stopped() {
    ./bin/ai-sandbox.sh "$1" stop --quiet --yes > /dev/null 2>&1
  }

  Describe 'ANTHROPIC_API_KEY, plugin dot-dir auto-mount, and volume-maps drift against a RUNNING instance'
    ra_instance_name="$(unique_instance_name drift-ra)" || exit 1
    ra_container_name="ai-sandbox-${ra_instance_name}"
    ra_state_dir="${TMPDIR:-/tmp}/${ra_instance_name}.state"
    ra_plugin_name="driftplugra"
    ra_plugin_dir="${HOME}/.${ra_plugin_name}"
    ra_manifest="${HOME}/.claude/plugins/installed_plugins.json"
    ra_manifest_backup="${ra_state_dir}/installed_plugins.json.orig"
    ra_manifest_existed_file="${ra_state_dir}/manifest-existed"
    ra_volmaps_file="${HOME}/.config/ai-sandbox/volume-maps"
    ra_volmaps_backup="${ra_state_dir}/volume-maps.orig"
    ra_volmaps_existed_file="${ra_state_dir}/volmaps-existed"
    ra_volmap_dir_file="${ra_state_dir}/volmap-dir"

    ra_create_instance() {
      mkdir -p "${ra_state_dir}"
      ./bin/ai-sandbox.sh instances create "${ra_instance_name}" --quiet \
        2> "./.ai-sandbox.${ra_instance_name}.create.log" || {
        cat "./.ai-sandbox.${ra_instance_name}.create.log" >&2
        echo "Instance '${ra_instance_name}' failed to be created" >&2
        return 1
      }
    }
    BeforeAll 'ra_create_instance'

    ra_delete_and_restore() {
      ./bin/ai-sandbox.sh "${ra_instance_name}" delete --quiet --yes 2>/dev/null || true
      # Restore host-state mutations (Requirement 5) only now, after the
      # instance itself is already gone -- see this file's header comment
      # for why restoring mid-run would introduce an unrelated extra drift
      # for whichever input runs next.
      rm -rf "${ra_plugin_dir}"
      if [ "$(cat "${ra_manifest_existed_file}" 2>/dev/null)" = "true" ]; then
        mv "${ra_manifest_backup}" "${ra_manifest}"
      else
        rm -f "${ra_manifest}"
      fi
      if [ "$(cat "${ra_volmaps_existed_file}" 2>/dev/null)" = "true" ]; then
        mv "${ra_volmaps_backup}" "${ra_volmaps_file}"
      else
        rm -f "${ra_volmaps_file}"
      fi
      local volmap_dir
      volmap_dir="$(cat "${ra_volmap_dir_file}" 2>/dev/null)"
      [ -n "${volmap_dir}" ] && rm -rf "${volmap_dir}"
      unset ANTHROPIC_API_KEY
      rm -rf "${ra_state_dir}"
    }
    AfterAll 'ra_delete_and_restore'

    Describe 'ANTHROPIC_API_KEY set to a dummy value where it was unset at create time'
      ra_akey_id_before_file="${ra_state_dir}/akey-id-before"
      ra_akey_decline_log="./.ai-sandbox.${ra_instance_name}.akey-decline.log"
      ra_akey_decline_exit_file="${ra_state_dir}/akey-decline.exit"
      ra_akey_confirm_log="./.ai-sandbox.${ra_instance_name}.akey-confirm.log"

      ra_akey_setup() {
        export ANTHROPIC_API_KEY=not-a-real-key
        dc_container_id "${ra_container_name}" > "${ra_akey_id_before_file}"
      }
      BeforeAll 'ra_akey_setup'

      Describe 'declined'
        ra_akey_decline() {
          local rc=0
          dc_pty_decline "${ra_instance_name}" start "${ra_akey_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${ra_akey_decline_exit_file}"
        }
        BeforeAll 'ra_akey_decline'

        It 'shows the consent prompt'
          The contents of file "${ra_akey_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${ra_container_name}")" should eq "$(cat "${ra_akey_id_before_file}")"
        End

        It 'exits 1'
          The contents of file "${ra_akey_decline_exit_file}" should eq '1'
        End

        It "prints 'Aborted.'"
          The contents of file "${ra_akey_decline_log}" should include 'Aborted.'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        ra_akey_confirm() {
          ./bin/ai-sandbox.sh "${ra_instance_name}" start --quiet \
            > "${ra_akey_confirm_log}" 2>&1 || {
            cat "${ra_akey_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'ra_akey_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${ra_container_name}")" should not eq "$(cat "${ra_akey_id_before_file}")"
        End

        It 're-applied the firewall for the recreated container (fresh sidecar marker)'
          When call dc_firewall_marker_is_current "${ra_container_name}"
          The status should be success
        End

        It 'firewall enforces default-deny egress after the recreate'
          Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
          When call dc_egress_probe "${ra_container_name}" https://example.org
          The status should not be success
          # curl's blocked-connection diagnostics (http_code 000 on stdout, the
          # timeout message on stderr); asserted loosely so ShellSpec does not
          # warn about unchecked output.
          The output should eq '000'
          The stderr should be present
        End
      End
    End

    Describe 'a plugin dot-dir auto-mount (installed_plugins.json entry plus a matching ~/.<plugin>/ dir)'
      ra_plugin_id_before_file="${ra_state_dir}/plugin-id-before"
      ra_plugin_decline_log="./.ai-sandbox.${ra_instance_name}.plugin-decline.log"
      ra_plugin_decline_exit_file="${ra_state_dir}/plugin-decline.exit"
      ra_plugin_confirm_log="./.ai-sandbox.${ra_instance_name}.plugin-confirm.log"

      ra_plugin_setup() {
        dc_container_id "${ra_container_name}" > "${ra_plugin_id_before_file}"
        mkdir -p "$(dirname "${ra_manifest}")"
        if [ -f "${ra_manifest}" ]; then
          cp "${ra_manifest}" "${ra_manifest_backup}"
          echo true > "${ra_manifest_existed_file}"
        else
          echo false > "${ra_manifest_existed_file}"
        fi
        local tmp
        tmp="$(mktemp)"
        if [ -f "${ra_manifest}" ]; then
          jq --arg k "${ra_plugin_name}@drift-mkt" \
            '.plugins = ((.plugins // {}) + {($k): {}})' \
            "${ra_manifest}" > "${tmp}"
        else
          printf '{"plugins":{"%s@drift-mkt":{}}}\n' "${ra_plugin_name}" > "${tmp}"
        fi
        mv "${tmp}" "${ra_manifest}"
        mkdir -p "${ra_plugin_dir}"
      }
      BeforeAll 'ra_plugin_setup'

      Describe 'declined'
        ra_plugin_decline() {
          local rc=0
          dc_pty_decline "${ra_instance_name}" start "${ra_plugin_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${ra_plugin_decline_exit_file}"
        }
        BeforeAll 'ra_plugin_decline'

        It 'shows the consent prompt'
          The contents of file "${ra_plugin_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${ra_container_name}")" should eq "$(cat "${ra_plugin_id_before_file}")"
        End

        It 'exits 1'
          The contents of file "${ra_plugin_decline_exit_file}" should eq '1'
        End

        It "prints 'Aborted.'"
          The contents of file "${ra_plugin_decline_log}" should include 'Aborted.'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        ra_plugin_confirm() {
          ./bin/ai-sandbox.sh "${ra_instance_name}" start --quiet \
            > "${ra_plugin_confirm_log}" 2>&1 || {
            cat "${ra_plugin_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'ra_plugin_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${ra_container_name}")" should not eq "$(cat "${ra_plugin_id_before_file}")"
        End

        It 're-applied the firewall for the recreated container (fresh sidecar marker)'
          When call dc_firewall_marker_is_current "${ra_container_name}"
          The status should be success
        End

        It 'firewall enforces default-deny egress after the recreate'
          Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
          When call dc_egress_probe "${ra_container_name}" https://example.org
          The status should not be success
          # curl's blocked-connection diagnostics (http_code 000 on stdout, the
          # timeout message on stderr); asserted loosely so ShellSpec does not
          # warn about unchecked output.
          The output should eq '000'
          The stderr should be present
        End
      End
    End

    Describe 'a ~/.config/ai-sandbox/volume-maps edit'
      ra_vm_id_before_file="${ra_state_dir}/vm-id-before"
      ra_vm_decline_log="./.ai-sandbox.${ra_instance_name}.vm-decline.log"
      ra_vm_decline_exit_file="${ra_state_dir}/vm-decline.exit"
      ra_vm_confirm_log="./.ai-sandbox.${ra_instance_name}.vm-confirm.log"

      ra_vm_setup() {
        dc_container_id "${ra_container_name}" > "${ra_vm_id_before_file}"
        mkdir -p "$(dirname "${ra_volmaps_file}")"
        if [ -f "${ra_volmaps_file}" ]; then
          cp "${ra_volmaps_file}" "${ra_volmaps_backup}"
          echo true > "${ra_volmaps_existed_file}"
        else
          echo false > "${ra_volmaps_existed_file}"
        fi
        local dir
        dir="$(mktemp -d)"
        printf '%s\n' "${dir}" > "${ra_volmap_dir_file}"
        printf '%s\n' "${dir}" >> "${ra_volmaps_file}"
      }
      BeforeAll 'ra_vm_setup'

      Describe 'declined'
        ra_vm_decline() {
          local rc=0
          dc_pty_decline "${ra_instance_name}" start "${ra_vm_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${ra_vm_decline_exit_file}"
        }
        BeforeAll 'ra_vm_decline'

        It 'shows the consent prompt'
          The contents of file "${ra_vm_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${ra_container_name}")" should eq "$(cat "${ra_vm_id_before_file}")"
        End

        It 'exits 1'
          The contents of file "${ra_vm_decline_exit_file}" should eq '1'
        End

        It "prints 'Aborted.'"
          The contents of file "${ra_vm_decline_log}" should include 'Aborted.'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        ra_vm_confirm() {
          ./bin/ai-sandbox.sh "${ra_instance_name}" start --quiet \
            > "${ra_vm_confirm_log}" 2>&1 || {
            cat "${ra_vm_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'ra_vm_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${ra_container_name}")" should not eq "$(cat "${ra_vm_id_before_file}")"
        End

        It 're-applied the firewall for the recreated container (fresh sidecar marker)'
          When call dc_firewall_marker_is_current "${ra_container_name}"
          The status should be success
        End

        It 'firewall enforces default-deny egress after the recreate'
          Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
          When call dc_egress_probe "${ra_container_name}" https://example.org
          The status should not be success
          # curl's blocked-connection diagnostics (http_code 000 on stdout, the
          # timeout message on stderr); asserted loosely so ShellSpec does not
          # warn about unchecked output.
          The output should eq '000'
          The stderr should be present
        End
      End
    End

    # Requirement 4: no-change baseline, running instance. By this point the
    # instance's own persisted config already matches every input applied
    # above (the last confirm settled it), and none of those inputs have
    # been reverted yet (that only happens in ra_delete_and_restore's
    # AfterAll, above) -- so a bare start/enter here is genuinely a no-op.
    Describe 'no-change baseline: a bare start under the pty harness shows no prompt'
      ra_nc_start_log="./.ai-sandbox.${ra_instance_name}.nochange-start.log"
      ra_nc_start_id_before_file="${ra_state_dir}/nc-start-id-before"

      ra_nc_start() {
        dc_container_id "${ra_container_name}" > "${ra_nc_start_id_before_file}"
        # The exit code is not itself an assertion here (the Its below check
        # log contents and the container ID); `|| true` keeps this hook from
        # failing were a no-drift start ever to exit non-zero for an
        # unrelated, benign reason.
        dc_pty_decline "${ra_instance_name}" start "${ra_nc_start_log}" || true
      }
      BeforeAll 'ra_nc_start'

      It 'shows no consent prompt'
        The contents of file "${ra_nc_start_log}" should not include 'About to'
      End

      It 'leaves the container ID unchanged'
        The value "$(dc_container_id "${ra_container_name}")" should eq "$(cat "${ra_nc_start_id_before_file}")"
      End
    End

    Describe 'no-change baseline: a bare enter under the pty harness shows no prompt'
      ra_nc_enter_log="./.ai-sandbox.${ra_instance_name}.nochange-enter.log"
      ra_nc_enter_id_before_file="${ra_state_dir}/nc-enter-id-before"

      ra_nc_enter() {
        dc_container_id "${ra_container_name}" > "${ra_nc_enter_id_before_file}"
        # The stray "n" is deliberately rejected by the shell as an
        # unrecognized command (that IS the evidence this example checks
        # for), so the entered shell's own exit status is expected to be
        # non-zero (127, "command not found") here -- `|| true` keeps that
        # expected non-zero status from failing this BeforeAll hook itself.
        dc_pty_decline_enter "${ra_instance_name}" "${ra_nc_enter_log}" || true
      }
      BeforeAll 'ra_nc_enter'

      It 'shows no consent prompt'
        The contents of file "${ra_nc_enter_log}" should not include 'About to'
      End

      It 'lets the queued "n" reach the shell as an unrecognized command (evidence no prompt consumed it)'
        The contents of file "${ra_nc_enter_log}" should include 'command not found'
      End

      It 'leaves the container ID unchanged'
        The value "$(dc_container_id "${ra_container_name}")" should eq "$(cat "${ra_nc_enter_id_before_file}")"
      End
    End
  End

  Describe 'ANTHROPIC_API_KEY, plugin dot-dir auto-mount, and volume-maps drift against a STOPPED instance'
    sa_instance_name="$(unique_instance_name drift-sa)" || exit 1
    sa_container_name="ai-sandbox-${sa_instance_name}"
    sa_state_dir="${TMPDIR:-/tmp}/${sa_instance_name}.state"
    sa_plugin_name="driftplugsa"
    sa_plugin_dir="${HOME}/.${sa_plugin_name}"
    sa_manifest="${HOME}/.claude/plugins/installed_plugins.json"
    sa_manifest_backup="${sa_state_dir}/installed_plugins.json.orig"
    sa_manifest_existed_file="${sa_state_dir}/manifest-existed"
    sa_volmaps_file="${HOME}/.config/ai-sandbox/volume-maps"
    sa_volmaps_backup="${sa_state_dir}/volume-maps.orig"
    sa_volmaps_existed_file="${sa_state_dir}/volmaps-existed"
    sa_volmap_dir_file="${sa_state_dir}/volmap-dir"

    sa_create_and_stop_instance() {
      mkdir -p "${sa_state_dir}"
      ./bin/ai-sandbox.sh instances create "${sa_instance_name}" --quiet \
        2> "./.ai-sandbox.${sa_instance_name}.create.log" || {
        cat "./.ai-sandbox.${sa_instance_name}.create.log" >&2
        echo "Instance '${sa_instance_name}' failed to be created" >&2
        return 1
      }
      dc_ensure_stopped "${sa_instance_name}"
    }
    BeforeAll 'sa_create_and_stop_instance'

    sa_delete_and_restore() {
      ./bin/ai-sandbox.sh "${sa_instance_name}" delete --quiet --yes 2>/dev/null || true
      # See ra_delete_and_restore()'s identical comment above: restoring only
      # now (after delete) avoids introducing an unrelated extra drift for
      # whichever input would otherwise run next.
      rm -rf "${sa_plugin_dir}"
      if [ "$(cat "${sa_manifest_existed_file}" 2>/dev/null)" = "true" ]; then
        mv "${sa_manifest_backup}" "${sa_manifest}"
      else
        rm -f "${sa_manifest}"
      fi
      if [ "$(cat "${sa_volmaps_existed_file}" 2>/dev/null)" = "true" ]; then
        mv "${sa_volmaps_backup}" "${sa_volmaps_file}"
      else
        rm -f "${sa_volmaps_file}"
      fi
      local volmap_dir
      volmap_dir="$(cat "${sa_volmap_dir_file}" 2>/dev/null)"
      [ -n "${volmap_dir}" ] && rm -rf "${volmap_dir}"
      unset ANTHROPIC_API_KEY
      rm -rf "${sa_state_dir}"
    }
    AfterAll 'sa_delete_and_restore'

    Describe 'ANTHROPIC_API_KEY set to a dummy value where it was unset at create time'
      sa_akey_id_before_file="${sa_state_dir}/akey-id-before"
      sa_akey_decline_log="./.ai-sandbox.${sa_instance_name}.akey-decline.log"
      sa_akey_decline_exit_file="${sa_state_dir}/akey-decline.exit"
      sa_akey_confirm_log="./.ai-sandbox.${sa_instance_name}.akey-confirm.log"

      sa_akey_setup() {
        dc_ensure_stopped "${sa_instance_name}"
        export ANTHROPIC_API_KEY=not-a-real-key
        dc_container_id "${sa_container_name}" > "${sa_akey_id_before_file}"
      }
      BeforeAll 'sa_akey_setup'

      Describe 'declined'
        sa_akey_decline() {
          local rc=0
          dc_pty_decline "${sa_instance_name}" start "${sa_akey_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${sa_akey_decline_exit_file}"
        }
        BeforeAll 'sa_akey_decline'

        It 'shows the consent prompt'
          The contents of file "${sa_akey_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${sa_container_name}")" should eq "$(cat "${sa_akey_id_before_file}")"
        End

        It 'exits 0'
          The contents of file "${sa_akey_decline_exit_file}" should eq '0'
        End

        It 'leaves the container running'
          The value "$(dc_container_status "${sa_container_name}")" should eq 'running'
        End

        It 'prints the not-applied notice'
          The contents of file "${sa_akey_decline_log}" should include 'configuration changes were NOT applied'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        sa_akey_confirm() {
          # The declined branch above already left the container running
          # (keep-mode start) -- re-stop so this sub-example genuinely
          # exercises the STOPPED consent-gate path, not the running one.
          dc_ensure_stopped "${sa_instance_name}"
          ./bin/ai-sandbox.sh "${sa_instance_name}" start --quiet \
            > "${sa_akey_confirm_log}" 2>&1 || {
            cat "${sa_akey_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'sa_akey_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${sa_container_name}")" should not eq "$(cat "${sa_akey_id_before_file}")"
        End
      End
    End

    Describe 'a plugin dot-dir auto-mount (installed_plugins.json entry plus a matching ~/.<plugin>/ dir)'
      sa_plugin_id_before_file="${sa_state_dir}/plugin-id-before"
      sa_plugin_decline_log="./.ai-sandbox.${sa_instance_name}.plugin-decline.log"
      sa_plugin_decline_exit_file="${sa_state_dir}/plugin-decline.exit"
      sa_plugin_confirm_log="./.ai-sandbox.${sa_instance_name}.plugin-confirm.log"

      sa_plugin_setup() {
        dc_ensure_stopped "${sa_instance_name}"
        dc_container_id "${sa_container_name}" > "${sa_plugin_id_before_file}"
        mkdir -p "$(dirname "${sa_manifest}")"
        if [ -f "${sa_manifest}" ]; then
          cp "${sa_manifest}" "${sa_manifest_backup}"
          echo true > "${sa_manifest_existed_file}"
        else
          echo false > "${sa_manifest_existed_file}"
        fi
        local tmp
        tmp="$(mktemp)"
        if [ -f "${sa_manifest}" ]; then
          jq --arg k "${sa_plugin_name}@drift-mkt" \
            '.plugins = ((.plugins // {}) + {($k): {}})' \
            "${sa_manifest}" > "${tmp}"
        else
          printf '{"plugins":{"%s@drift-mkt":{}}}\n' "${sa_plugin_name}" > "${tmp}"
        fi
        mv "${tmp}" "${sa_manifest}"
        mkdir -p "${sa_plugin_dir}"
      }
      BeforeAll 'sa_plugin_setup'

      Describe 'declined'
        sa_plugin_decline() {
          local rc=0
          dc_pty_decline "${sa_instance_name}" start "${sa_plugin_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${sa_plugin_decline_exit_file}"
        }
        BeforeAll 'sa_plugin_decline'

        It 'shows the consent prompt'
          The contents of file "${sa_plugin_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${sa_container_name}")" should eq "$(cat "${sa_plugin_id_before_file}")"
        End

        It 'exits 0'
          The contents of file "${sa_plugin_decline_exit_file}" should eq '0'
        End

        It 'leaves the container running'
          The value "$(dc_container_status "${sa_container_name}")" should eq 'running'
        End

        It 'prints the not-applied notice'
          The contents of file "${sa_plugin_decline_log}" should include 'configuration changes were NOT applied'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        sa_plugin_confirm() {
          dc_ensure_stopped "${sa_instance_name}"
          ./bin/ai-sandbox.sh "${sa_instance_name}" start --quiet \
            > "${sa_plugin_confirm_log}" 2>&1 || {
            cat "${sa_plugin_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'sa_plugin_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${sa_container_name}")" should not eq "$(cat "${sa_plugin_id_before_file}")"
        End
      End
    End

    Describe 'a ~/.config/ai-sandbox/volume-maps edit'
      sa_vm_id_before_file="${sa_state_dir}/vm-id-before"
      sa_vm_decline_log="./.ai-sandbox.${sa_instance_name}.vm-decline.log"
      sa_vm_decline_exit_file="${sa_state_dir}/vm-decline.exit"
      sa_vm_confirm_log="./.ai-sandbox.${sa_instance_name}.vm-confirm.log"

      sa_vm_setup() {
        dc_ensure_stopped "${sa_instance_name}"
        dc_container_id "${sa_container_name}" > "${sa_vm_id_before_file}"
        mkdir -p "$(dirname "${sa_volmaps_file}")"
        if [ -f "${sa_volmaps_file}" ]; then
          cp "${sa_volmaps_file}" "${sa_volmaps_backup}"
          echo true > "${sa_volmaps_existed_file}"
        else
          echo false > "${sa_volmaps_existed_file}"
        fi
        local dir
        dir="$(mktemp -d)"
        printf '%s\n' "${dir}" > "${sa_volmap_dir_file}"
        printf '%s\n' "${dir}" >> "${sa_volmaps_file}"
      }
      BeforeAll 'sa_vm_setup'

      Describe 'declined'
        sa_vm_decline() {
          local rc=0
          dc_pty_decline "${sa_instance_name}" start "${sa_vm_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${sa_vm_decline_exit_file}"
        }
        BeforeAll 'sa_vm_decline'

        It 'shows the consent prompt'
          The contents of file "${sa_vm_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${sa_container_name}")" should eq "$(cat "${sa_vm_id_before_file}")"
        End

        It 'exits 0'
          The contents of file "${sa_vm_decline_exit_file}" should eq '0'
        End

        It 'leaves the container running'
          The value "$(dc_container_status "${sa_container_name}")" should eq 'running'
        End

        It 'prints the not-applied notice'
          The contents of file "${sa_vm_decline_log}" should include 'configuration changes were NOT applied'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        sa_vm_confirm() {
          dc_ensure_stopped "${sa_instance_name}"
          ./bin/ai-sandbox.sh "${sa_instance_name}" start --quiet \
            > "${sa_vm_confirm_log}" 2>&1 || {
            cat "${sa_vm_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'sa_vm_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${sa_container_name}")" should not eq "$(cat "${sa_vm_id_before_file}")"
        End
      End
    End

    # Requirement 4: no-change baseline, stopped instance.
    Describe 'no-change baseline: a bare start under the pty harness shows no prompt'
      sa_nc_start_log="./.ai-sandbox.${sa_instance_name}.nochange-start.log"
      sa_nc_start_id_before_file="${sa_state_dir}/nc-start-id-before"

      sa_nc_start() {
        dc_ensure_stopped "${sa_instance_name}"
        dc_container_id "${sa_container_name}" > "${sa_nc_start_id_before_file}"
        # See ra_nc_start()'s identical comment above: the exit code is not
        # itself an assertion here.
        dc_pty_decline "${sa_instance_name}" start "${sa_nc_start_log}" || true
      }
      BeforeAll 'sa_nc_start'

      It 'shows no consent prompt'
        The contents of file "${sa_nc_start_log}" should not include 'About to'
      End

      It 'leaves the container ID unchanged'
        The value "$(dc_container_id "${sa_container_name}")" should eq "$(cat "${sa_nc_start_id_before_file}")"
      End
    End
  End

  Describe 'a profile network.allow edit (Requirement 2, input 4)'
    dc_na_config_dir="$(mktemp -d)" || exit 1
    dc_na_profile="drift-na-test"
    dc_na_profile_file="${dc_na_config_dir}/ai-sandbox/profiles/${dc_na_profile}.yaml"

    # dc_na_write_profile_v1/v2 rewrite the WHOLE profile file rather than
    # appending, so each instance's own setup can deterministically reset to
    # "no network.allow yet" regardless of what the other instance's own
    # edit already did to this same shared file (the "rn" and "sn" Describes
    # below run sequentially in file-declaration order, per ShellSpec's
    # default non-parallel execution, but resetting explicitly rather than
    # relying on that ordering keeps each instance's own setup
    # self-contained).
    dc_na_write_profile_v1() {
      mkdir -p "$(dirname "${dc_na_profile_file}")"
      cat > "${dc_na_profile_file}" <<PROFILE_V1
metadata:
  name: ${dc_na_profile}
  version: "1.0.0"
PROFILE_V1
    }
    dc_na_write_profile_v2() {
      cat > "${dc_na_profile_file}" <<PROFILE_V2
metadata:
  name: ${dc_na_profile}
  version: "1.0.0"
network:
  allow:
    - example.com
PROFILE_V2
    }

    dc_na_setup_shared() {
      export XDG_CONFIG_HOME="${dc_na_config_dir}"
      dc_na_write_profile_v1
    }
    BeforeAll 'dc_na_setup_shared'

    dc_na_cleanup_shared() {
      unset XDG_CONFIG_HOME
      rm -rf "${dc_na_config_dir}"
    }
    AfterAll 'dc_na_cleanup_shared'

    Describe 'against a RUNNING instance'
      rn_instance_name="$(unique_instance_name drift-na-run)" || exit 1
      rn_container_name="ai-sandbox-${rn_instance_name}"
      rn_state_dir="${TMPDIR:-/tmp}/${rn_instance_name}.state"
      rn_id_before_file="${rn_state_dir}/id-before"
      rn_decline_log="./.ai-sandbox.${rn_instance_name}.decline.log"
      rn_decline_exit_file="${rn_state_dir}/decline.exit"
      rn_confirm_log="./.ai-sandbox.${rn_instance_name}.confirm.log"

      rn_create_instance() {
        mkdir -p "${rn_state_dir}"
        ./bin/ai-sandbox.sh instances create "${rn_instance_name}" \
          --profile base --profile mirror --profile "${dc_na_profile}" --quiet \
          2> "./.ai-sandbox.${rn_instance_name}.create.log" || {
          cat "./.ai-sandbox.${rn_instance_name}.create.log" >&2
          echo "Instance '${rn_instance_name}' (with --profile ${dc_na_profile}) failed to be created" >&2
          return 1
        }
      }
      BeforeAll 'rn_create_instance'

      rn_delete_instance() {
        ./bin/ai-sandbox.sh "${rn_instance_name}" delete --quiet --yes 2>/dev/null || true
        rm -rf "${rn_state_dir}"
      }
      AfterAll 'rn_delete_instance'

      rn_apply_drift() {
        dc_container_id "${rn_container_name}" > "${rn_id_before_file}"
        dc_na_write_profile_v2
      }
      BeforeAll 'rn_apply_drift'

      Describe 'declined'
        rn_decline() {
          local rc=0
          dc_pty_decline "${rn_instance_name}" start "${rn_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${rn_decline_exit_file}"
        }
        BeforeAll 'rn_decline'

        It 'shows the consent prompt'
          The contents of file "${rn_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${rn_container_name}")" should eq "$(cat "${rn_id_before_file}")"
        End

        It 'exits 1'
          The contents of file "${rn_decline_exit_file}" should eq '1'
        End

        It "prints 'Aborted.'"
          The contents of file "${rn_decline_log}" should include 'Aborted.'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        rn_confirm() {
          ./bin/ai-sandbox.sh "${rn_instance_name}" start --quiet \
            > "${rn_confirm_log}" 2>&1 || {
            cat "${rn_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'rn_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${rn_container_name}")" should not eq "$(cat "${rn_id_before_file}")"
        End

        It 're-applied the firewall for the recreated container (fresh sidecar marker)'
          When call dc_firewall_marker_is_current "${rn_container_name}"
          The status should be success
        End

        It 'firewall enforces default-deny egress after the recreate'
          Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
          When call dc_egress_probe "${rn_container_name}" https://example.org
          The status should not be success
          # curl's blocked-connection diagnostics (http_code 000 on stdout, the
          # timeout message on stderr); asserted loosely so ShellSpec does not
          # warn about unchecked output.
          The output should eq '000'
          The stderr should be present
        End

        It 'firewall allows the drifted network.allow entry (example.com now reachable)'
          Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
          When call dc_egress_probe "${rn_container_name}" https://example.com
          The output should include '200'
          The status should be success
        End
      End
    End

    Describe 'against a STOPPED instance'
      sn_instance_name="$(unique_instance_name drift-na-stop)" || exit 1
      sn_container_name="ai-sandbox-${sn_instance_name}"
      sn_state_dir="${TMPDIR:-/tmp}/${sn_instance_name}.state"
      sn_id_before_file="${sn_state_dir}/id-before"
      sn_decline_log="./.ai-sandbox.${sn_instance_name}.decline.log"
      sn_decline_exit_file="${sn_state_dir}/decline.exit"
      sn_confirm_log="./.ai-sandbox.${sn_instance_name}.confirm.log"

      sn_create_and_stop_instance() {
        mkdir -p "${sn_state_dir}"
        # Reset to "no network.allow yet" regardless of what the "rn" group
        # above already did to this shared profile file -- see this
        # Describe's own header comment.
        dc_na_write_profile_v1
        ./bin/ai-sandbox.sh instances create "${sn_instance_name}" \
          --profile base --profile mirror --profile "${dc_na_profile}" --quiet \
          2> "./.ai-sandbox.${sn_instance_name}.create.log" || {
          cat "./.ai-sandbox.${sn_instance_name}.create.log" >&2
          echo "Instance '${sn_instance_name}' (with --profile ${dc_na_profile}) failed to be created" >&2
          return 1
        }
        dc_ensure_stopped "${sn_instance_name}"
      }
      BeforeAll 'sn_create_and_stop_instance'

      sn_delete_instance() {
        ./bin/ai-sandbox.sh "${sn_instance_name}" delete --quiet --yes 2>/dev/null || true
        rm -rf "${sn_state_dir}"
      }
      AfterAll 'sn_delete_instance'

      sn_apply_drift() {
        dc_ensure_stopped "${sn_instance_name}"
        dc_container_id "${sn_container_name}" > "${sn_id_before_file}"
        dc_na_write_profile_v2
      }
      BeforeAll 'sn_apply_drift'

      Describe 'declined'
        sn_decline() {
          local rc=0
          dc_pty_decline "${sn_instance_name}" start "${sn_decline_log}" || rc=$?
          printf '%s\n' "${rc}" > "${sn_decline_exit_file}"
        }
        BeforeAll 'sn_decline'

        It 'shows the consent prompt'
          The contents of file "${sn_decline_log}" should include 'About to'
        End

        It 'leaves the container ID unchanged'
          The value "$(dc_container_id "${sn_container_name}")" should eq "$(cat "${sn_id_before_file}")"
        End

        It 'exits 0'
          The contents of file "${sn_decline_exit_file}" should eq '0'
        End

        It 'leaves the container running'
          The value "$(dc_container_status "${sn_container_name}")" should eq 'running'
        End

        It 'prints the not-applied notice'
          The contents of file "${sn_decline_log}" should include 'configuration changes were NOT applied'
        End
      End

      Describe 'confirmed (default non-TTY auto-confirm)'
        sn_confirm() {
          # The declined branch above already left the container running
          # (keep-mode start) -- re-stop so this sub-example genuinely
          # exercises the STOPPED consent-gate path, not the running one.
          dc_ensure_stopped "${sn_instance_name}"
          ./bin/ai-sandbox.sh "${sn_instance_name}" start --quiet \
            > "${sn_confirm_log}" 2>&1 || {
            cat "${sn_confirm_log}" >&2
            return 1
          }
        }
        BeforeAll 'sn_confirm'

        It 'recreates the container (drift applied)'
          The value "$(dc_container_id "${sn_container_name}")" should not eq "$(cat "${sn_id_before_file}")"
        End
      End
    End
  End

  # Requirement 3: a stopped instance whose RECORDED SSH socket has died now
  # goes through the consent gate too, instead of the old (pre-phase-03)
  # silent recreate-with-the-live-socket path ssh_socket_pinning_spec.sh's
  # own header comment explicitly deferred to "phase 3's job". Mirrors that
  # spec's "sd" (stopped, recorded-dead) instance shape and cleanup rules
  # (Requirement 3's own instruction), adding the now-existing decline branch
  # ahead of the confirm branch that spec already covers.
  Describe 'SSH-dead stopped instance: recreate consent (Requirement 3)'
    sd_sock_dir="$(mktemp -d "/Users/$(id -un)/.ai-sandbox-drift-sock.XXXXXX")" || exit 1
    sd_throwaway_key="${sd_sock_dir}/throwaway_key"
    sd_agent_pids_file="${sd_sock_dir}/agent-pids"
    sd_instance_name="$(unique_instance_name drift-sshdead)" || exit 1
    sd_container_name="ai-sandbox-${sd_instance_name}"
    sd_state_dir="${TMPDIR:-/tmp}/${sd_instance_name}.state"

    sd_setup_fixtures() {
      mkdir -p "${sd_state_dir}"
      ssh-keygen -t ed25519 -f "${sd_throwaway_key}" -N '' -C ai-sandbox-drift-test-key -q || return 1
      : > "${sd_agent_pids_file}"
    }
    BeforeAll 'sd_setup_fixtures'

    # sd_spawn_agent LABEL -- starts a private ssh-agent bound to
    # sd_sock_dir/LABEL.sock, adds the shared throwaway key, records its pid
    # (for final cleanup and for sd_kill_agent to target it later), and
    # echoes the socket path. Mirrors ssh_socket_pinning_spec.sh's
    # spawn_test_agent(), scoped to this Describe via the sd_ prefix.
    sd_spawn_agent() {
      local label="$1" sockpath out pid
      sockpath="${sd_sock_dir}/${label}.sock"
      out="$(ssh-agent -a "${sockpath}")" || return 1
      pid="$(printf '%s\n' "${out}" | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')"
      [ -n "${pid}" ] || return 1
      printf '%s\n' "${pid}" >> "${sd_agent_pids_file}"
      printf '%s\n' "${pid}" > "${sd_sock_dir}/${label}.pid"
      SSH_AUTH_SOCK="${sockpath}" ssh-add "${sd_throwaway_key}" >/dev/null 2>&1 || return 1
      printf '%s\n' "${sockpath}"
    }

    # sd_kill_agent LABEL -- SIGTERMs the agent and waits (bounded, 10s) for
    # its socket file to actually disappear, so the "recorded socket is dead"
    # precondition is genuinely true by the time the next command runs.
    sd_kill_agent() {
      local label="$1" pid waited=0
      pid="$(cat "${sd_sock_dir}/${label}.pid" 2>/dev/null)"
      [ -n "${pid}" ] && kill -TERM "${pid}" 2>/dev/null
      while [ -S "${sd_sock_dir}/${label}.sock" ] && [ "${waited}" -lt 10 ]; do
        sleep 1
        waited=$((waited + 1))
      done
    }

    sd_setup_stopped_dead_instance() {
      local sock_a
      sock_a="$(sd_spawn_agent "${sd_instance_name}-a")" || return 1
      printf '%s\n' "${sock_a}" > "${sd_state_dir}/sock-a"
      SSH_AUTH_SOCK="${sock_a}" ./bin/ai-sandbox.sh instances create "${sd_instance_name}" --quiet \
        2> "./.ai-sandbox.${sd_instance_name}.create.log" || {
        cat "./.ai-sandbox.${sd_instance_name}.create.log" >&2
        echo "Instance '${sd_instance_name}' failed to be created" >&2
        return 1
      }
      ./bin/ai-sandbox.sh "${sd_instance_name}" stop --quiet --yes \
        > "./.ai-sandbox.${sd_instance_name}.stop.log" 2>&1 || {
        cat "./.ai-sandbox.${sd_instance_name}.stop.log" >&2
        return 1
      }
      sd_kill_agent "${sd_instance_name}-a"
      local sock_b
      sock_b="$(sd_spawn_agent "${sd_instance_name}-b")" || return 1
      printf '%s\n' "${sock_b}" > "${sd_state_dir}/sock-b"
    }
    BeforeAll 'sd_setup_stopped_dead_instance'

    sd_delete_and_cleanup() {
      ./bin/ai-sandbox.sh "${sd_instance_name}" delete --quiet --yes 2>/dev/null || true
      local pid
      while IFS= read -r pid; do
        [ -n "${pid}" ] && kill -TERM "${pid}" 2>/dev/null
      done < "${sd_agent_pids_file}"
      rm -rf "${sd_sock_dir}" "${sd_state_dir}"
    }
    AfterAll 'sd_delete_and_cleanup'

    Describe 'declined'
      sd_decline_log="./.ai-sandbox.${sd_instance_name}.decline.log"
      sd_decline_exit_file="${sd_state_dir}/decline.exit"
      sd_decline_id_before_file="${sd_state_dir}/decline-id-before"

      sd_run_decline() {
        dc_container_id "${sd_container_name}" > "${sd_decline_id_before_file}"
        local rc=0 sock_b
        sock_b="$(cat "${sd_state_dir}/sock-b")"
        SSH_AUTH_SOCK="${sock_b}" dc_pty_decline "${sd_instance_name}" start "${sd_decline_log}" || rc=$?
        printf '%s\n' "${rc}" > "${sd_decline_exit_file}"
      }
      BeforeAll 'sd_run_decline'

      It 'exits 1'
        The contents of file "${sd_decline_exit_file}" should eq '1'
      End

      It 'names fix-ssh'
        The contents of file "${sd_decline_log}" should include 'fix-ssh'
      End

      It 'leaves the container ID unchanged'
        The value "$(dc_container_id "${sd_container_name}")" should eq "$(cat "${sd_decline_id_before_file}")"
      End

      It 'leaves the container exited'
        The value "$(dc_container_status "${sd_container_name}")" should eq 'exited'
      End
    End

    Describe 'confirmed (default non-TTY auto-confirm)'
      sd_confirm_log="./.ai-sandbox.${sd_instance_name}.confirm.log"
      sd_confirm_id_before_file="${sd_state_dir}/confirm-id-before"

      sd_run_confirm() {
        dc_container_id "${sd_container_name}" > "${sd_confirm_id_before_file}"
        local sock_b
        sock_b="$(cat "${sd_state_dir}/sock-b")"
        SSH_AUTH_SOCK="${sock_b}" ./bin/ai-sandbox.sh "${sd_instance_name}" start --quiet \
          > "${sd_confirm_log}" 2>&1 || {
          cat "${sd_confirm_log}" >&2
          return 1
        }
      }
      BeforeAll 'sd_run_confirm'

      It 'recreates the container'
        The value "$(dc_container_id "${sd_container_name}")" should not eq "$(cat "${sd_confirm_id_before_file}")"
      End

      It 'records the live agent B socket as the new ai.sandbox.ssh-auth-sock-host label'
        The value "$(dc_ssh_label "${sd_container_name}")" should eq "$(cat "${sd_state_dir}/sock-b")"
      End
    End
  End
End
