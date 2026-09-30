# shellcheck shell=bash
# shellcheck disable=SC2016 # we want to send unexpanded variables into the container so they expand in the container
Describe 'Static playground overlay ownership (sandbox-volumes reown)' integration
  # Dedicated, per-run-unique --static-playground instance, modelled on
  # config_overlay_ownership_spec.sh (ownership fixtures + mechanism guards)
  # and static_playground_spec.sh (create/delete lifecycle, host probe cleanup
  # before and after). The behavioural goal under test: a 0600 host file under
  # ~/playground is unreadable in-container (the overlay presents every lower
  # file as uid=0) until `sandbox-volumes reown <path>` gives that subtree the
  # host user's ownership -- cheaply (metadata-only copy-up, no boot-time
  # walk) and safely (symlinks not followed, vanished-origin stubs tolerated).
  #
  # Examples run in source order within this file and share one instance and
  # one probe subtree; several depend on the state the previous group left.
  instance_name="$(unique_instance_name pg-ownership)"
  compose_project="ai-sandbox-${instance_name}"
  overlay_volume="${compose_project}_playground-overlay"

  host_uid="$(id -u)"
  host_gid="$(id -g)"

  # --- Host fixtures ----------------------------------------------------------
  #
  # Every fixture lives under one probe subtree (plus one sibling "outside"
  # dir) that this spec fully owns directly under $HOME/playground -- never
  # under an existing repo. Under `make test.integration` $HOME is the staged
  # home; run standalone it is the real $HOME, so the subtree is cleaned up
  # before and after exactly like static_playground_spec.sh's write probe.
  # Every fixture name embeds the per-run-unique ${instance_name}, so two
  # concurrent runs never collide on (or delete) each other's fixtures.
  #
  # Interrupted runs: no INT/TERM trap is installed (see the header of
  # support/unique-instance-name.sh for why traps are avoided in spec context),
  # so an interrupted run can leak the compose project, the playground-overlay
  # volume and the host fixture dirs. Manual cleanup:
  #   ./bin/ai-sandbox.sh <instance> delete
  #   rm -rf ~/playground/ai-sandbox-pg-ownership-*
  probe_name="ai-sandbox-${instance_name}-probe"
  outside_name="ai-sandbox-${instance_name}-outside"
  host_probe_dir="$HOME/playground/${probe_name}"
  host_outside_dir="$HOME/playground/${outside_name}"
  write_probe_name="ai-sandbox-${instance_name}-write-probe"
  host_write_probe_dir="$HOME/playground/${write_probe_name}"
  # Overlay upper inside the container (root-owned; read via root-exec).
  upper_dir="/var/lib/ai-sandbox-overlay/playground/upper"

  f600="probe600.txt"
  f600_content="pg-ownership-probe-600"
  # A second 0600 fixture the container never reads before the read-through
  # example edits it on the host (see that example); the edit has the same length.
  frt="readthrough600.txt"
  frt_content="pg-ownership-rt-orig-1"
  frt_edited="pg-ownership-rt-edit-2"
  d700="probedir700"
  f700="inside.txt"
  f700_content="pg-ownership-probe-dir-file"
  link_name="probe-link"
  outside_file="target600.txt"
  # Post-boot fixture names. Each directory is created together with its files
  # in a single step, AFTER the container booted and only just before the
  # first reown that lists it. That ordering is deliberate: overlayfs caches a
  # merged directory's listing the first time it is read and never notices a
  # later change in the lower (host) layer, so a file added on the host to a
  # directory the container has already listed is reachable by name but
  # invisible to `find` -- and therefore to a walk -- until the cache drops.
  owner_only_dir="owner-only"
  tolerance_dir="tolerance"
  nopath_file="nopath600.txt"

  cleanup_host_fixtures() {
    rm -rf "${host_probe_dir}" "${host_outside_dir}" "${host_write_probe_dir}" 2>/dev/null || true
  }

  create_host_fixtures() {
    mkdir -p "${host_probe_dir}" "${host_outside_dir}"

    printf '%s\n' "${f600_content}" >"${host_probe_dir}/${f600}"
    chmod 0600 "${host_probe_dir}/${f600}"
    printf '%s\n' "${frt_content}" >"${host_probe_dir}/${frt}"
    chmod 0600 "${host_probe_dir}/${frt}"

    mkdir -p "${host_probe_dir}/${d700}"
    printf '%s\n' "${f700_content}" >"${host_probe_dir}/${d700}/${f700}"
    chmod 0700 "${host_probe_dir}/${d700}"

    # The symlink points OUTSIDE the reown target. If reown dereferenced it,
    # the outside file would be chowned; the assertion is that it is not.
    printf 'outside\n' >"${host_outside_dir}/${outside_file}"
    chmod 0600 "${host_outside_dir}/${outside_file}"
    ln -s "../${outside_name}/${outside_file}" "${host_probe_dir}/${link_name}"
  }

  # --- Instance lifecycle -----------------------------------------------------
  create_instance() {
    ./bin/ai-sandbox.sh instances create "${instance_name}" --static-playground --clean --quiet \
      2>"./.ai-sandbox.${instance_name}.log" || {
      cat "./.ai-sandbox.${instance_name}.log" >&2
      echo "Named instance '${instance_name}' failed to be created" >&2
      return 1
    }
  }
  # `delete` also removes the playground-overlay named volume (see
  # static_playground_spec.sh); idempotent so the AfterAll is a no-op on a run
  # that already deleted the instance.
  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
  }
  user_exec() {
    ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec "$@"
  }
  root_exec() {
    ./bin/ai-sandbox.sh --quiet "${instance_name}" root-exec "$@"
  }

  # `instances create` blocks on wait_for_container_ready() until the whole
  # cont-init.d chain (including 06-overlay-playground) has finished, but the
  # bounded poll (15 x 1s, static_playground_spec.sh's convention) is kept as
  # the guard that the overlay is the topmost mount before anything asserts
  # on it -- otherwise a fast boot could show the `:ro` base bind and let the
  # write-isolation example pass vacuously.
  wait_for_playground_overlay() {
    local _attempt _fstype
    for _attempt in $(seq 1 15); do
      _fstype="$(user_exec zsh -c 'findmnt -n -o FSTYPE "$HOME/playground" | tail -n1' 2>/dev/null </dev/null)"
      [ "${_fstype}" = 'overlay' ] && return 0
      sleep 1
    done
    echo "wait_for_playground_overlay: overlay never became the topmost mount at ~/playground (last saw '${_fstype}')" >&2
    return 1
  }

  # stat helper: "uid:gid" of a path relative to ~/playground (no dereference).
  stat_pg() {
    user_exec zsh -c "stat -c '%u:%g' \"\$HOME/playground/$1\""
  }
  # "Was this path chowned?" is asserted through the overlay upper, not through
  # `stat` uid: the uid a not-yet-chowned lower file presents is whichever the
  # virtiofs attribute cache last saw (0, or the host uid when a user process
  # revalidated it), so it is not a stable negative signal. A chown through
  # metacopy=on leaves a stub in the upper; an untouched path has no upper entry.
  # Relative to ~/playground; use with `When call in_upper ...` + status.
  in_upper() {
    root_exec test -e "${upper_dir}/$1"
  }

  # Bare (outside a `When`) exec calls need </dev/null: ShellSpec's executor
  # reads test code from a pipe on stdin that `docker compose exec` would
  # otherwise inherit and consume.
  reown_pg() {
    user_exec zsh -c "sandbox-volumes reown $1 \"\$HOME/playground/$2\"" </dev/null
  }

  # Poll (30 x 1s) until probe file $1 reads back $2; echo what was last read.
  # The bound is 30s because container-read content has been observed stale for
  # more than 15s (docs/architecture.md, "Known limitations specific to a
  # host-live tree"); the extra time is spent only on a slow or failing run.
  wait_for_file_content() {
    local _attempt _got=''
    for _attempt in $(seq 1 30); do
      _got="$(user_exec zsh -c "cat \"\$HOME/playground/${probe_name}/$1\"" 2>/dev/null </dev/null)"
      [ "${_got}" = "$2" ] && break
      sleep 1
    done
    printf '%s\n' "${_got}"
  }

  stop_instance() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" stop --quiet \
      >"./.ai-sandbox.${instance_name}.stop.log" 2>&1 || {
      cat "./.ai-sandbox.${instance_name}.stop.log" >&2
      return 1
    }
  }
  start_instance() {
    AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh "${instance_name}" start --quiet \
      >"./.ai-sandbox.${instance_name}.start.log" 2>&1 || {
      cat "./.ai-sandbox.${instance_name}.start.log" >&2
      return 1
    }
  }

  # Verified on ShellSpec 0.28.1 with a throwaway spec (BeforeAll returning 1,
  # AfterAll touching a file): AfterAll DOES still run after a failed BeforeAll
  # (the examples are reported as errors, the hook still fires). So the
  # AfterAlls below are the teardown for a failed setup too; no per-path
  # cleanup is needed in create_instance / wait_for_playground_overlay.
  BeforeAll 'cleanup_host_fixtures'
  BeforeAll 'create_host_fixtures'
  BeforeAll 'create_instance'
  BeforeAll 'wait_for_playground_overlay'
  AfterAll 'delete_instance'
  AfterAll 'cleanup_host_fixtures'

  Describe 'mechanism guards: metacopy=on and no boot-time walk'
    It 'mounts ~/playground as an overlay with metacopy=on'
      When call user_exec zsh -c 'findmnt -n -o FSTYPE,OPTIONS --target "$HOME/playground" | tail -n1'
      The output should start with 'overlay'
      The output should include 'metacopy=on'
    End

    It 'did not chown the tree at boot: no upper entry exists for the 0600 fixture'
      When call in_upper "${probe_name}/${f600}"
      The status should be failure
    End
  End

  Describe 'reown <probe dir> makes the fixtures owner-correct'
    It 'exits 0 and prints the stable summary line'
      When call user_exec zsh -c "sandbox-volumes reown \"\$HOME/playground/${probe_name}\""
      The status should be success
      The output should include "sandbox-volumes: reown playground ("
      The output should include "${probe_name}) -> owner "
      The output should include ' skipped (vanished origin), '
      The output should include '0 other error(s)'
    End

    It 'stats the 0600 file as the host uid and gid'
      When call stat_pg "${probe_name}/${f600}"
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'reads back the 0600 file (the assertion that catches the original defect)'
      When call user_exec zsh -c "cat \"\$HOME/playground/${probe_name}/${f600}\""
      The output should eq "${f600_content}"
    End

    It 'stats the 0700 directory as the host uid and gid'
      When call stat_pg "${probe_name}/${d700}"
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'traverses the 0700 directory and reads its file'
      When call user_exec zsh -c "cat \"\$HOME/playground/${probe_name}/${d700}/${f700}\""
      The output should eq "${f700_content}"
    End

    It 'stats the symlink itself as the host uid and gid'
      When call stat_pg "${probe_name}/${link_name}"
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'did not dereference the symlink: its outside target was never chowned (no upper entry)'
      When call in_upper "${outside_name}/${outside_file}"
      The status should be failure
    End

    It 'left the symlink pointing at its original target'
      When call user_exec zsh -c "readlink \"\$HOME/playground/${probe_name}/${link_name}\""
      The output should eq "../${outside_name}/${outside_file}"
    End
  End

  Describe 'zero-copy-up: metadata-only copy-up, read-through and write isolation preserved'
    # Must run before anything below writes container-side content into the
    # upper, so the allocated-block count is meaningful.
    It 'has no upper file with allocated blocks after the reown'
      When call root_exec zsh -c "find ${upper_dir} -type f -printf '%b\n' | awk '\$1>0' | wc -l"
      The output should eq '0'
    End

    It 'still sees a host in-place edit of a reowned 0600 file (read-through)'
      # In-place, same-length edit (printf >), never write-temp-then-mv: an
      # atomic rename-replace on the host makes the file vanish in the
      # container, and a length change meets the stale cached size; both are
      # documented pre-existing caveats unrelated to ownership. The file is one
      # the container has stat'ed (by reown) but never read: a file it already
      # read can keep serving cached content for many seconds (virtiofs
      # keep_cache). Poll for the remaining cache latency, bounded at 30 x 1s
      # (wait_for_file_content). Residual flake risk is accepted: stale content
      # has been seen for >15s and could in principle outlast even 30s, in which
      # case this example fails rather than hangs.
      printf '%s\n' "${frt_edited}" >"${host_probe_dir}/${frt}"
      When call wait_for_file_content "${frt}" "${frt_edited}"
      The output should eq "${frt_edited}"
    End

    Describe 'container write stays container-side'
      # Remove the container-side marker so it does not sit in the upper as a
      # block-allocated file for the later upper checks. Deliberately an
      # AfterAll of this nested group (not a per-example After): it must run
      # only once BOTH examples -- including the host-side `test -e` -- are
      # done, otherwise a broken overlay that leaked the write to the host
      # would be cleaned up before the check and the check would pass vacuously.
      # Tolerates absence; </dev/null per the bare-exec note above.
      remove_container_write_probe() {
        user_exec zsh -c "rm -rf \"\$HOME/playground/${write_probe_name}\"" </dev/null || true
      }
      AfterAll 'remove_container_write_probe'

      It 'lets the container write under ~/playground'
        When call user_exec zsh -c "mkdir -p \$HOME/playground/${write_probe_name} && echo container-only > \$HOME/playground/${write_probe_name}/marker && cat \$HOME/playground/${write_probe_name}/marker"
        The output should eq 'container-only'
      End

      It 'keeps that write out of the host ~/playground (write isolation)'
        When call test -e "${host_write_probe_dir}/marker"
        The status should be failure
      End
    End
  End

  Describe 'reown --owner-only chowns only entries unreadable to group/other'
    It 'exits 0 and marks the summary line [owner-only]'
      mkdir -p "${host_probe_dir}/${owner_only_dir}"
      printf 'oo600\n' >"${host_probe_dir}/${owner_only_dir}/oo600.txt"
      chmod 0600 "${host_probe_dir}/${owner_only_dir}/oo600.txt"
      printf 'oo644\n' >"${host_probe_dir}/${owner_only_dir}/oo644.txt"
      chmod 0644 "${host_probe_dir}/${owner_only_dir}/oo644.txt"
      When call user_exec zsh -c "sandbox-volumes reown --owner-only \"\$HOME/playground/${probe_name}/${owner_only_dir}\""
      The status should be success
      The output should include '[owner-only]: '
    End

    It 'chowned the 0600 fixture'
      When call stat_pg "${probe_name}/${owner_only_dir}/oo600.txt"
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'left the 0644 fixture alone (no upper entry)'
      When call in_upper "${probe_name}/${owner_only_dir}/oo644.txt"
      The status should be failure
    End
  End

  Describe 'no-path reown skips the playground'
    It 'creates a post-boot 0600 host file that has no upper entry yet'
      printf 'nopath\n' >"${host_probe_dir}/${nopath_file}"
      chmod 0600 "${host_probe_dir}/${nopath_file}"
      When call in_upper "${probe_name}/${nopath_file}"
      The status should be failure
    End

    It 'exits 0 and says it skipped playground'
      When call user_exec sandbox-volumes reown
      The status should be success
      The stderr should include "skipping 'playground'"
      The output should not include 'reown playground'
    End

    It 'did not walk the playground: the post-boot file still has no upper entry'
      When call in_upper "${probe_name}/${nopath_file}"
      The status should be failure
    End
  End

  Describe 'tolerance: a vanished-origin stub does not fail the run'
    It 'stubs a/t1..t3 by reowning the subtree before any origin is deleted'
      mkdir -p "${host_probe_dir}/${tolerance_dir}/a"
      for n in 1 2 3; do
        printf 't%s\n' "${n}" >"${host_probe_dir}/${tolerance_dir}/a/t${n}.txt"
      done
      When call reown_pg '' "${probe_name}/${tolerance_dir}/a"
      The status should be success
      The output should include 'sandbox-volumes: reown playground ('
    End

    # Pre-check for the cold-remount example below: its `skipped >= 1`
    # assertion is only sound if a/t2.txt really was an upper stub before its
    # host origin is deleted in the next example.
    It 'has an upper stub for a/t2.txt before its host origin is deleted'
      When call in_upper "${probe_name}/${tolerance_dir}/a/t2.txt"
      The status should be success
    End

    It 'survives reowning a subtree after one of its stubbed host files was deleted'
      rm -f "${host_probe_dir}/${tolerance_dir}/a/t2.txt"
      # A sibling directory created only now, so the one walk below covers both
      # the failing entry and entries still needing a chown: continuing past
      # the failure is what makes the latter observable.
      mkdir -p "${host_probe_dir}/${tolerance_dir}/b"
      for n in 1 2 3; do
        printf 'c%s\n' "${n}" >"${host_probe_dir}/${tolerance_dir}/b/c${n}.txt"
        chmod 0600 "${host_probe_dir}/${tolerance_dir}/b/c${n}.txt"
      done
      When call user_exec zsh -c "sandbox-volumes reown \"\$HOME/playground/${probe_name}/${tolerance_dir}\""
      The status should be success
      # Whether the stale stub yields ESTALE/EIO (counted as skipped) or is
      # still cached and succeeds depends on kernel/virtiofs cache state, so
      # only the summary shape is asserted here, not the skipped count (the
      # cold remount in the persisted-upper group below pins that).
      The output should match pattern '*: * skipped (vanished origin), 0 other error(s)'
      # No per-entry error flood: the errno text never reaches stderr.
      The stderr should not include 'Stale file handle'
      The stderr should not include 'Input/output error'
    End

    It 'continued past the failing entry: entries created afterwards are owned by the host uid'
      When call stat_pg "${probe_name}/${tolerance_dir}/b/c3.txt"
      The output should eq "${host_uid}:${host_gid}"
    End
  End

  Describe 'persisted upper: stop then start keeps the reowned fixtures working'
    BeforeAll 'stop_instance'
    BeforeAll 'start_instance'
    BeforeAll 'wait_for_playground_overlay'

    It 'remounts ~/playground with metacopy=on'
      When call user_exec zsh -c 'findmnt -n -o OPTIONS --target "$HOME/playground" | tail -n1'
      The output should include 'metacopy=on'
    End

    It 'still reads the previously reowned 0600 fixture'
      When call user_exec zsh -c "cat \"\$HOME/playground/${probe_name}/${f600}\""
      The output should eq "${f600_content}"
    End

    It 'still reads the previously reowned read-through fixture with its edited content'
      When call user_exec zsh -c "cat \"\$HOME/playground/${probe_name}/${frt}\""
      The output should eq "${frt_edited}"
    End

    It 'still stats the previously reowned 0600 fixture as the host uid'
      When call stat_pg "${probe_name}/${f600}"
      The output should eq "${host_uid}:${host_gid}"
    End

    It 'counts the deleted stub as a skipped vanished origin against the cold remounted overlay'
      # Sound only because the tolerance group's pre-check example ('has an
      # upper stub for a/t2.txt ...') proved a/t2.txt was an upper stub before
      # its host origin was deleted.
      # After a remount nothing is cached, so the stub whose origin was deleted
      # on the host fails its lookup with the real ESTALE/EIO wording (measured:
      # "Input/output error"); it must be counted as skipped, not reported.
      When call user_exec zsh -c "sandbox-volumes reown \"\$HOME/playground/${probe_name}/${tolerance_dir}\""
      The status should be success
      The output should match pattern '*: [1-9]* skipped (vanished origin), 0 other error(s)'
      The stderr should not include 'Input/output error'
    End
  End

  Describe 'teardown removes the overlay volume and the host probes'
    # Output is discarded so ShellSpec does not flag unasserted stdout/stderr.
    delete_instance_checked() {
      ./bin/ai-sandbox.sh "${instance_name}" delete --quiet >/dev/null 2>&1 </dev/null
    }

    It 'deletes the instance successfully'
      When call delete_instance_checked
      The status should be success
    End

    It 'removes the compose-scoped playground-overlay volume on delete'
      When call docker volume inspect "${overlay_volume}"
      The status should be failure
      The output should eq '[]'
      The stderr should include 'no such volume'
    End

    It 'leaves no probe files on the host once cleaned up'
      cleanup_host_fixtures
      When call ls "${host_probe_dir}" "${host_outside_dir}" "${host_write_probe_dir}"
      The status should be failure
      The stderr should include 'No such file or directory'
    End
  End
End
