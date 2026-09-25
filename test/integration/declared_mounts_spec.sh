# shellcheck shell=bash
# shellcheck disable=SC2016 # we want unexpanded shell expressions sent into the container
#
# Coordinated with phase-07 tasks 001-004: confirms a profile's declared
# `mounts:` entries (docs/ai-sandbox-profiles-spec.md's "mounts (list of
# objects)") actually reach a running container as real bind mounts, with the
# declared read-write/read-only mode enforced by the kernel -- the property
# that distinguishes this mechanism from the pre-existing `file://`
# marketplace auto-mount (always `:ro`, task 001's Purpose and scope) and is
# the concrete reason an in-checkout write like 11-flow-tools-provision's
# provision-flow-tools.sh build step works when the mount comes from
# `mounts:` instead of that auto-mount.
#
# Modeled on add_host_spec.sh / network_allow_spec.sh: a throwaway profile
# injected via XDG_CONFIG_HOME (same technique network_allow_spec.sh uses for
# its `network.allow` profile) rather than a fixture under the shipped
# ./profiles/ directory, composed with `base`/`mirror` explicitly -- an
# explicit --profile list *replaces*, rather than extends, the [base, mirror]
# default (bin/profile-installer.js's default-profile resolution), so the
# explicit list is required to keep the base toolchain/mirror-mode behavior
# other specs get for free from an unflagged `instances create`. Run against
# the staged-HOME harness (test/integration/support/stage-home.sh, via `make
# test.integration`'s `HOME="$(STAGED_HOME)"`), not the real host HOME, per
# every other integration spec's convention.
#
# Both the read-write and the read-only declared mount are exercised against
# the SAME instance/profile (task doc Requirement: both cases must be
# exercised and must assert the opposite outcome) -- cheaper than two
# separate container boots and no less conclusive, since the two mounts are
# independent destinations that cannot interact.
#
# Flag placement follows README.md's documented `ai-sandbox start --profile
# base --profile docker` form (command word first, then flags) -- matching
# network_allow_spec.sh's own precedent and stated rationale for avoiding the
# flags-before-command-word form's pre-existing parse bug.
Describe 'profile mounts:' integration
  # Explicitly Include the naming helper rather than relying on
  # test/spec_helper.sh's own source line -- see add_host_spec.sh's identical
  # Include for the full explanation of why that reliance is not safe to
  # assume here.
  Include "$PWD/test/integration/support/unique-instance-name.sh"

  # Host-side fixture directories for the two declared mounts. Deliberately
  # under mktemp/$TMPDIR, not a fixture checked into the repo: the mounted
  # content itself is throwaway and per-run, and TMPDIR-rooted paths are
  # already proven mountable into this project's containers by
  # test/integration/support/stage-home.sh's own staged-HOME fixture (also
  # TMPDIR-rooted, also bind-mounted for mirror mode).
  mounts_fixture_dir="$(mktemp -d)"
  rw_host_dir="${mounts_fixture_dir}/rw"
  ro_host_dir="${mounts_fixture_dir}/ro"
  mounts_config_dir="$(mktemp -d)"

  rw_dst='/opt/mounts-test-rw'
  ro_dst='/opt/mounts-test-ro'
  # Followup fism: two more declared entries, exercising the "dropped, not
  # silently hidden" fix under `detail`/`detail --json`. Both are dropped at
  # a different layer than the other (task doc Requirement 2):
  #   - collision_dst is claimed twice by THIS SAME profile's own `mounts:`
  #     list (compose()'s destination-keyed dedup applies within a single
  #     profile's list exactly as it does across composed profiles -- no
  #     second profile is needed to exercise it), so the second entry is
  #     dropped at the profile layer (bin/profile-installer.js) with reason
  #     destination-collision, before AI_SANDBOX_MOUNTS is even built.
  #   - optional_missing_dst declares `optional: true` against a src that
  #     never exists, so it is dropped at the profile layer with reason
  #     optional-src-missing (also before AI_SANDBOX_MOUNTS is built).
  collision_dst='/opt/mounts-test-collision'
  optional_missing_dst='/opt/mounts-test-optional-missing'
  # Followup IL38: a declared mount whose destination is nested two path
  # segments below ${HOME} (as opposed to rw_dst/ro_dst above, which sit
  # under /opt and never touch $HOME at all). Docker auto-creates
  # ${HOME}/.local and ${HOME}/.local/share as root:root while materializing
  # this mount's destination, since the container's own init has not yet run
  # as the host user when Docker's mount setup creates them; this is exactly
  # the "$HOME/.local/state/... : Permission denied" failure mode the
  # followup describes. $HOME here (not $HOST_HOME) is deliberate: this spec
  # process itself runs under the same staged/real HOME the container
  # mirrors (config_overlay_ownership_spec.sh's host_probe_dir does the
  # same).
  nested_host_dir="${mounts_fixture_dir}/nested"
  nested_dst="${HOME}/.local/share/mount-parent-ownership-test"
  nested_seed_content="declared-nested-mount-seed-$$"
  host_uid="$(id -u)"
  mounts_profile='mounts-integration-test'
  # Content seeded on the host side of the read-only mount before the
  # container boots, PID-suffixed like staged_home_named_instance_boot_spec.sh's
  # own marker so a stale leftover from an interrupted prior run can't be
  # mistaken for this run's content. Gives the "present at the expected path"
  # assertion below something host-authored to read back -- distinguishing a
  # genuine bind mount from a fresh, empty, container-local directory a
  # missing/broken mount would otherwise leave behind.
  ro_seed_content="declared-ro-mount-seed-$$"
  rw_write_content="declared-rw-mount-write-$$"

  # Per-run-unique instance name (test/integration/support/unique-instance-
  # name.sh) -- avoids two concurrent `make test.integration` runs stepping
  # on the same container/compose-project.
  instance_name="$(unique_instance_name declared-mounts)"

  collision_winner_host_dir="${mounts_fixture_dir}/collision-winner"
  collision_loser_host_dir="${mounts_fixture_dir}/collision-loser"

  setup_mounts_fixtures() {
    mkdir -p "${rw_host_dir}" "${ro_host_dir}" "${collision_winner_host_dir}" "${collision_loser_host_dir}" "${nested_host_dir}"
    printf '%s' "${ro_seed_content}" >"${ro_host_dir}/seed.txt"
    printf '%s' "${nested_seed_content}" >"${nested_host_dir}/seed.txt"
  }

  setup_mounts_profile() {
    export XDG_CONFIG_HOME="${mounts_config_dir}"
    mkdir -p "${XDG_CONFIG_HOME}/ai-sandbox/profiles"
    cat >"${XDG_CONFIG_HOME}/ai-sandbox/profiles/${mounts_profile}.yaml" <<EOF
metadata:
  name: ${mounts_profile}
  version: "1.0.0"
mounts:
  - src: ${rw_host_dir}
    dst: ${rw_dst}
  - src: ${ro_host_dir}
    dst: ${ro_dst}
    read_only: true
  - src: ${collision_winner_host_dir}
    dst: ${collision_dst}
  - src: ${collision_loser_host_dir}
    dst: ${collision_dst}
    read_only: true
  - src: ${mounts_fixture_dir}/does-not-exist-optional
    dst: ${optional_missing_dst}
    optional: true
  - src: ${nested_host_dir}
    dst: ${nested_dst}
EOF
  }

  create_mounts_instance() {
    ./bin/ai-sandbox.sh instances create "${instance_name}" --profile base --profile mirror --profile "${mounts_profile}" \
      --quiet 2>"./.ai-sandbox.${instance_name}.startup.log" || {
      cat "./.ai-sandbox.${instance_name}.startup.log" 1>&2
      echo "Instance '${instance_name}' (with --profile ${mounts_profile}) failed to become ready" 1>&2
      return 1
    }
    return 0
  }
  delete_mounts_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet 2>/dev/null || true
  }
  cleanup_mounts_fixtures() {
    rm -rf "${mounts_config_dir}" "${mounts_fixture_dir}"
  }

  BeforeAll 'setup_mounts_fixtures'
  BeforeAll 'setup_mounts_profile'
  BeforeAll 'create_mounts_instance'
  AfterAll 'delete_mounts_instance'
  AfterAll 'cleanup_mounts_fixtures'

  # Every invocation below against ${instance_name} re-runs profile
  # resolution (src/index.sh's compose-file-assembly phase runs on every
  # command, not just `create`), so bin/profile-installer.js's
  # collision/optional-missing warnings from the fixture profile above
  # (collision_dst, optional_missing_dst) are re-emitted on stderr every
  # time -- expected, not a regression -- hence the `The stderr should
  # include ...` assertion on each example below (mirrors the read-only
  # mode example's own existing rationale: asserted rather than left
  # unasserted, which ShellSpec would only WARN about).
  It 'has the read-write declared mount present at its expected destination'
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec test -d "${rw_dst}"
    The status should be success
    The stderr should include 'optional, skipping'
  End

  It 'has the read-only declared mount present at its expected destination, with host-seeded content visible'
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec cat "${ro_dst}/seed.txt"
    The status should be success
    The output should eq "${ro_seed_content}"
    The stderr should include 'optional, skipping'
  End

  # Sequential-dependency note: like flow_tools_provision_spec.sh's
  # incrementing-marker-line checks, the second example below depends on the
  # first having already run (ShellSpec's default execution order is
  # file-declaration order, and this project sets no random-order option) --
  # it reads back, from the host side, what the first example wrote from
  # inside the container.
  Describe 'read-write mode (mode omitted, defaults to read-write per docs/ai-sandbox-profiles-spec.md)'
    write_from_container() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        sh -c "printf '%s' '${rw_write_content}' > ${rw_dst}/container-write.txt"
    }

    It 'accepts a write from inside the container'
      When call write_from_container
      The status should be success
      The stderr should include 'optional, skipping'
    End

    It 'makes the container-written file visible on the host side of the bind mount (genuine shared bind, not a container-local write)'
      When call cat "${rw_host_dir}/container-write.txt"
      The status should be success
      The output should eq "${rw_write_content}"
    End
  End

  Describe 'read-only mode (read_only: true)'
    It 'rejects a write attempt from inside the container'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        sh -c "printf 'should-not-be-written' > ${ro_dst}/should-fail.txt"
      The status should not be success
      # Asserted (rather than left unasserted, which ShellSpec would only WARN
      # about) so this expected-failure path documents *some* diagnostic on
      # stderr without pinning the exact wording -- the container's /bin/sh
      # provider (and therefore its exact "Read-only file system" phrasing)
      # is an implementation detail this spec shouldn't couple to.
      The stderr should not be blank
    End

    It 'leaves the read-only mount unaffected by the failed write attempt (host-side file was never created)'
      When call test -e "${ro_host_dir}/should-fail.txt"
      The status should not be success
    End
  End

  # Followup IL38: a declared mount landing under $HOME (nested_dst above)
  # must not leave Docker's auto-created intermediate parent directories
  # (${HOME}/.local, ${HOME}/.local/share) root-owned -- the concrete
  # failure mode is that the invoking uid can't create any sibling path
  # under them (e.g. `mkdir -p ${HOME}/.local/state/...`).
  Describe 'a declared mount nested under $HOME (followup IL38)'
    It 'chowns the intermediate parent directory two segments below $HOME to the host user'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'stat -c "%u" "$HOME/.local"'
      The status should be success
      The output should eq "${host_uid}"
      The stderr should include 'optional, skipping'
    End

    It 'chowns the intermediate parent directory one segment below $HOME to the host user'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'stat -c "%u" "$HOME/.local/share"'
      The status should be success
      The output should eq "${host_uid}"
      The stderr should include 'optional, skipping'
    End

    It 'lets the host user create a sibling path under the now-fixed parent (the concrete failure mode this followup fixes)'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'mkdir -p "$HOME/.local/state/mount-parent-ownership-test"'
      The status should be success
      The stderr should include 'optional, skipping'
    End

    It 'leaves the mount destination itself untouched: still reflects the host-seeded content via the bind mount'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec cat "${nested_dst}/seed.txt"
      The status should be success
      The output should eq "${nested_seed_content}"
      The stderr should include 'optional, skipping'
    End

    It 'stays correct (idempotent, no regression) after an on-demand `sandbox-volumes reown`'
      # Unlike every other bare pre-command in this file, this invocation's
      # own stderr is deliberately silenced (2>/dev/null): it re-triggers the
      # same profile-resolution warnings every invocation against this
      # instance does (see this file's own "Every invocation below..."
      # comment), but since it runs outside a `When` block ShellSpec has no
      # assertion to attribute that stderr to, and flags it as unexpected --
      # see the immediately following `When call`, which DOES capture and
      # assert its own copy of the same warnings, for that.
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec sandbox-volumes reown </dev/null 2>/dev/null
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'stat -c "%u" "$HOME/.local" "$HOME/.local/share"'
      The status should be success
      The output should eq "$(printf '%s\n%s' "${host_uid}" "${host_uid}")"
      The stderr should include 'optional, skipping'
    End
  End

  # Followup fism: `detail`/`detail --json` must show the real, effective
  # mount set (post-precedence, post-skip) as the primary listing, and list
  # every dropped mount separately with its reason -- never silently hiding
  # a configured mount in either direction (task doc Purpose and scope).
  # Both dropped entries here (collision_dst, optional_missing_dst) are
  # dropped at the profile layer, before AI_SANDBOX_MOUNTS is even built
  # (setup_mounts_profile()'s own comment above), so this also exercises
  # that layer's carry-out to bash end to end, not just the emission layer.
  Describe 'detail / detail --json report the effective and dropped mount sets (followup fism)'
    detail_json() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" detail --json
    }
    effective_collision_count() {
      detail_json | jq -r --arg dst "${collision_dst}" '[.mounts[] | select(.dst == $dst)] | length'
    }
    effective_collision_src() {
      detail_json | jq -r --arg dst "${collision_dst}" '.mounts[] | select(.dst == $dst) | .src'
    }
    effective_collision_loser_count() {
      detail_json | jq -r --arg dst "${collision_dst}" --arg src "${collision_loser_host_dir}" \
        '[.mounts[] | select(.dst == $dst and .src == $src)] | length'
    }
    dropped_collision_count() {
      detail_json | jq -r --arg dst "${collision_dst}" \
        '[.dropped_mounts[] | select(.dst == $dst and .reason == "destination-collision")] | length'
    }
    dropped_collision_winner_src() {
      detail_json | jq -r --arg dst "${collision_dst}" \
        '.dropped_mounts[] | select(.dst == $dst) | .winner.src'
    }
    effective_optional_missing_count() {
      detail_json | jq -r --arg dst "${optional_missing_dst}" '[.mounts[] | select(.dst == $dst)] | length'
    }
    dropped_optional_missing_count() {
      detail_json | jq -r --arg dst "${optional_missing_dst}" \
        '[.dropped_mounts[] | select(.dst == $dst and .reason == "optional-src-missing")] | length'
    }

    # Each example below asserts stderr too -- see the earlier "Every
    # invocation below..." comment for why these fixture-driven warnings are
    # expected on every call against ${instance_name}, not a regression.

    It 'lists the collision winner under the effective "mounts" set'
      When call effective_collision_count
      The status should be success
      The output should eq '1'
      The stderr should include 'optional, skipping'
    End

    It 'reports the winner as the collision destination'"'"'s effective src'
      When call effective_collision_src
      The status should be success
      The output should eq "${collision_winner_host_dir}"
      The stderr should include 'optional, skipping'
    End

    It 'does not list the collision loser under the effective "mounts" set'
      When call effective_collision_loser_count
      The status should be success
      The output should eq '0'
      The stderr should include 'optional, skipping'
    End

    It 'lists the collision loser under "dropped_mounts" with reason destination-collision'
      When call dropped_collision_count
      The status should be success
      The output should eq '1'
      The stderr should include 'optional, skipping'
    End

    It 'names the winner for the dropped collision entry'
      When call dropped_collision_winner_src
      The status should be success
      The output should eq "${collision_winner_host_dir}"
      The stderr should include 'optional, skipping'
    End

    It 'does not list the optional missing-src mount under the effective "mounts" set'
      When call effective_optional_missing_count
      The status should be success
      The output should eq '0'
      The stderr should include 'optional, skipping'
    End

    It 'lists the optional missing-src mount under "dropped_mounts" with reason optional-src-missing'
      When call dropped_optional_missing_count
      The status should be success
      The output should eq '1'
      The stderr should include 'optional, skipping'
    End

    It 'renders both the effective and dropped sets in the human "detail" output'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" detail
      The status should be success
      The output should include 'Mounts:'
      The output should include "${collision_winner_host_dir} -> ${collision_dst}"
      The output should include 'Dropped mounts:'
      The output should include 'destination-collision'
      The output should include 'optional-src-missing'
      The stderr should include 'optional, skipping'
    End
  End
End
