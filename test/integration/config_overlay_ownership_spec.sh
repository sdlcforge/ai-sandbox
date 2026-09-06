# shellcheck shell=bash
# shellcheck disable=SC2016 # we want to send unexpanded variables into the container so they expand in the container
Describe 'Config overlay ownership' integration
  # Dedicated, per-run-unique named instance -- not the shared default
  # instance container_spec.sh uses. Two structural reasons this spec cannot
  # live in container_spec.sh instead (see this task's task doc, "Why a new
  # spec file rather than container_spec.sh"): (1) container_spec.sh's shared
  # instance boots from a top-level BeforeAll, so any nested Describe's own
  # BeforeAll -- where a host fixture would have to be created -- necessarily
  # runs *after* boot, landing in the after-boot residual case rather than
  # the boot-pass case this file must assert; (2) that file's sandbox-volumes
  # Describe carries a documented "runs first on purpose" ordering
  # requirement (the untouched-upper status check) that a fixture-dirtying
  # Describe would put at risk. static_playground_spec.sh is the structural
  # model followed here: a dedicated instance with its own create/delete
  # lifecycle, host probe cleanup before and after, and a bounded readiness
  # poll -- generalized from "topmost mount is overlay" to "the fixture
  # stats as the host uid", since the ownership pass finishes strictly after
  # the mount itself lands.
  instance_name="$(unique_instance_name overlay-ownership)"

  # Real host identity this run's fixtures are chowned to -- computed once,
  # host-side, for comparison against what the container reports.
  host_uid="$(id -u)"
  host_gid="$(id -g)"

  # --- Host fixtures, created before the instance boots ---------------------
  #
  # A disposable probe subdirectory of $HOME/.config that this spec fully
  # owns. Under `make test.integration`, $HOME is the staged home built by
  # stage-home.sh, which deliberately does not pre-create .config -- Docker
  # auto-creates it empty at compose-up time -- so creating this directory is
  # what puts any content in the overlay's lower layer at all, making these
  # fixtures the clean, collision-free case rather than a probe against a
  # live user config tree. Run standalone (a bare `shellspec` invocation, not
  # `make test.integration`), $HOME is the real host $HOME and this
  # directory is a probe subtree under the real ~/.config, cleaned up before
  # and after exactly like static_playground_spec.sh's write probe.
  probe_dir_name="ai-sandbox-overlay-ownership-probe"
  host_probe_dir="$HOME/.config/${probe_dir_name}"
  probe_600_file="probe600.txt"
  probe_600_content="overlay-ownership-probe-600"
  probe_700_dir="probedir700"
  probe_700_file="inside.txt"
  probe_700_content="overlay-ownership-probe-dir-file"
  probe_symlink="probe600-link"
  after_boot_probe_file="after-boot-probe.txt"
  after_boot_probe_content="overlay-ownership-after-boot-probe"

  cleanup_host_probe() { rm -rf "${host_probe_dir}" 2>/dev/null || true; }

  create_host_fixtures() {
    mkdir -p "${host_probe_dir}"

    printf '%s\n' "${probe_600_content}" >"${host_probe_dir}/${probe_600_file}"
    chmod 0600 "${host_probe_dir}/${probe_600_file}"

    mkdir -p "${host_probe_dir}/${probe_700_dir}"
    printf '%s\n' "${probe_700_content}" >"${host_probe_dir}/${probe_700_dir}/${probe_700_file}"
    chmod 0700 "${host_probe_dir}/${probe_700_dir}"

    # Relative target, resolved inside probe_dir -- asserts chown -Rh left
    # the link itself (and its target) alone rather than dereferencing it.
    ln -s "${probe_600_file}" "${host_probe_dir}/${probe_symlink}"
  }

  # Disposable probe for the write-isolation assertion -- kept separate from
  # host_probe_dir so a container-side write never lands among the
  # ownership fixtures above.
  write_probe_dir_name="ai-sandbox-overlay-ownership-write-probe"
  write_probe_file="marker"
  host_write_probe_path="$HOME/.config/${write_probe_dir_name}"

  cleanup_host_write_probe() { rm -rf "${host_write_probe_path}" 2>/dev/null || true; }

  # --- Instance lifecycle -----------------------------------------------------
  create_instance() {
    ./bin/ai-sandbox.sh instances create "${instance_name}" --quiet \
      2>"./.ai-sandbox.${instance_name}.log" || {
      cat "./.ai-sandbox.${instance_name}.log" >&2
      echo "Named instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
  }
  user_exec() {
    ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec "$@"
  }
  root_exec() {
    ./bin/ai-sandbox.sh --quiet "${instance_name}" root-exec "$@"
  }

  # `docker compose up -d` (invoked by `instances create`) can return before
  # 02-overlay-config's cont-init stage has finished mounting *and* chowning
  # -- findmnt would report `overlay` as soon as the mount lands, which is
  # strictly before the chown pass completes. Poll instead on the actual
  # ownership outcome (bounded, 15 attempts / 1s sleep, matching
  # static_playground_spec.sh's wait_for_playground_overlay() /
  # flow_tools_provision_spec.sh's wait_for_marker_lines()) so every
  # ownership assertion below is never racing boot. `stat` needs no read
  # permission on the target itself (only search permission on its parent
  # directories), so this is safe to poll even while the file is still
  # root-owned pre-chown. `</dev/null`: this is a bare user_exec call made
  # outside a `When`, and ShellSpec's executor reads test code from a pipe on
  # stdin that `docker compose exec` would otherwise inherit and consume.
  wait_for_config_overlay_ownership() {
    local _attempt _seen_uid
    for _attempt in $(seq 1 15); do
      _seen_uid="$(user_exec zsh -c "stat -c '%u' \"\$HOME/.config/${probe_dir_name}/${probe_600_file}\"" 2>/dev/null </dev/null)"
      [ "${_seen_uid}" = "${host_uid}" ] && return 0
      sleep 1
    done
    echo "wait_for_config_overlay_ownership: the 0600 fixture never stat'ed as host uid ${host_uid} (last saw '${_seen_uid}')" >&2
    return 1
  }

  BeforeAll 'cleanup_host_probe'
  BeforeAll 'create_host_fixtures'
  BeforeAll 'create_instance'
  BeforeAll 'wait_for_config_overlay_ownership'
  BeforeAll 'cleanup_host_write_probe'
  AfterAll 'cleanup_host_write_probe'
  AfterAll 'delete_instance'
  AfterAll 'cleanup_host_probe'

  Describe 'behavioral: the mirrored host user can read the 0600/0700 fixtures'
    It 'stats the 0600 fixture with the host uid and gid'
      When call user_exec zsh -c "stat -c '%u:%g' \"\$HOME/.config/${probe_dir_name}/${probe_600_file}\""
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'reads back the 0600 fixture content correctly'
      # This is the assertion that would have caught the original defect,
      # and must not be dropped in favor of a stat check alone.
      When call user_exec zsh -c "cat \"\$HOME/.config/${probe_dir_name}/${probe_600_file}\""
      The output should eq "${probe_600_content}"
    End

    It 'traverses the 0700 directory and reads its contained file'
      When call user_exec zsh -c "cat \"\$HOME/.config/${probe_dir_name}/${probe_700_dir}/${probe_700_file}\""
      The output should eq "${probe_700_content}"
    End

    It 'leaves the symlink un-dereferenced, still pointing at its original target'
      When call user_exec zsh -c "test -L \"\$HOME/.config/${probe_dir_name}/${probe_symlink}\" && readlink \"\$HOME/.config/${probe_dir_name}/${probe_symlink}\""
      The status should be success
      The output should eq "${probe_600_file}"
    End
  End

  Describe 'mechanism guards: metacopy=on and a metadata-only upper'
    # These exist solely so a silent loss of metacopy=on fails loudly
    # instead of passing the ownership checks above while regressing
    # read-through and RAM (see task 001's Requirements). Must run before
    # anything below writes container-side content into the overlay upper,
    # so the block-allocation check is meaningful.
    It 'mounts ~/.config with metacopy=on'
      When call user_exec zsh -c 'findmnt -n -o OPTIONS --target "$HOME/.config"'
      The output should include 'metacopy=on'
    End

    It 'keeps the overlay upper free of copied-up file data (allocated-block count)'
      # Root exec path: /run/ai-sandbox/config-overlay/upper is root-owned.
      # The allocated-block count is the load-bearing check (du rounds).
      When call root_exec zsh -c "find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '\$1>0' | wc -l"
      The output should eq '0'
    End

    It 'reports a zero-byte overlay upper (du, secondary to the block-count check)'
      When call root_exec zsh -c 'du -sk /run/ai-sandbox/config-overlay/upper | cut -f1'
      The output should eq '0'
    End
  End

  Describe 'preserved properties: read-through and write isolation'
    It 'sees a host in-place edit to the 0600 fixture (read-through survives)'
      # In-place edit (printf > file), never write-temp-then-mv: a host-side
      # atomic rename-replace makes the file vanish inside the container
      # (documented pre-existing non-regression, task 004) for a reason
      # unrelated to this phase.
      printf 'edited-in-place\n' >"${host_probe_dir}/${probe_600_file}"
      When call user_exec zsh -c "cat \"\$HOME/.config/${probe_dir_name}/${probe_600_file}\""
      The output should eq 'edited-in-place'
    End

    It 'lets the container write under ~/.config'
      When call user_exec zsh -c "mkdir -p \$HOME/.config/${write_probe_dir_name} && echo container-only > \$HOME/.config/${write_probe_dir_name}/${write_probe_file} && cat \$HOME/.config/${write_probe_dir_name}/${write_probe_file}"
      The output should eq 'container-only'
    End

    It 'keeps that write out of the host ~/.config (core write-isolation assertion)'
      # Depends on the previous example having run -- ShellSpec runs
      # examples in source order within a Describe (same convention as
      # container_spec.sh's Config isolation block).
      When call test -e "${host_write_probe_path}/${write_probe_file}"
      The status should be failure

      # Remove the container-side marker now that isolation is confirmed, so
      # it doesn't stay behind as a genuine block-allocated file in the
      # overlay upper and contaminate the "upper is free of copied-up file
      # data" checks the reown group re-runs below. Bare user_exec call
      # outside a When -- needs </dev/null for the same reason as the
      # readiness poll above.
      user_exec zsh -c "rm -rf \"\$HOME/.config/${write_probe_dir_name}\"" </dev/null
    End
  End

  Describe 'reown: on-demand re-run covers a host file created after boot'
    # Covers task 002's verb. Needs a fixture created *after* boot, which
    # fits this file's lifecycle naturally (container_spec.sh's shared
    # instance boots too early for this either).
    It 'pins the residual limitation: a post-boot host file stats as a non-host uid'
      printf '%s\n' "${after_boot_probe_content}" >"${host_probe_dir}/${after_boot_probe_file}"
      chmod 0600 "${host_probe_dir}/${after_boot_probe_file}"
      When call user_exec zsh -c "stat -c '%u' \"\$HOME/.config/${probe_dir_name}/${after_boot_probe_file}\""
      The output should not eq "${host_uid}"
    End

    It 'pins the residual limitation: that file is unreadable from user-exec'
      When call user_exec zsh -c "cat \"\$HOME/.config/${probe_dir_name}/${after_boot_probe_file}\""
      The status should be failure
      The stderr should include 'Permission denied'
    End

    It 'lists reown in --help'
      When call user_exec sandbox-volumes --help
      The output should include 'reown'
    End

    It 'reown fixes the post-boot file: stats as the host uid/gid afterward'
      user_exec sandbox-volumes reown </dev/null
      When call user_exec zsh -c "stat -c '%u:%g' \"\$HOME/.config/${probe_dir_name}/${after_boot_probe_file}\""
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'reown fixes the post-boot file: content reads back correctly afterward'
      When call user_exec zsh -c "cat \"\$HOME/.config/${probe_dir_name}/${after_boot_probe_file}\""
      The output should eq "${after_boot_probe_content}"
    End

    It 'keeps the overlay upper free of copied-up file data after the reown re-run'
      When call root_exec zsh -c "find /run/ai-sandbox/config-overlay/upper -type f -printf '%b\n' | awk '\$1>0' | wc -l"
      The output should eq '0'
    End
  End
End
