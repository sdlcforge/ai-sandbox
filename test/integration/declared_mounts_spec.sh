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

  setup_mounts_fixtures() {
    mkdir -p "${rw_host_dir}" "${ro_host_dir}"
    printf '%s' "${ro_seed_content}" >"${ro_host_dir}/seed.txt"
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

  It 'has the read-write declared mount present at its expected destination'
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec test -d "${rw_dst}"
    The status should be success
  End

  It 'has the read-only declared mount present at its expected destination, with host-seeded content visible'
    When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec cat "${ro_dst}/seed.txt"
    The status should be success
    The output should eq "${ro_seed_content}"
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
End
