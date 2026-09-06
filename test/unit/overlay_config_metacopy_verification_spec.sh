# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329 # mock scripts + ShellSpec DSL invoke/check functions and variables indirectly

# Unit coverage for docker/rootfs/etc/cont-init.d/02-overlay-config's
# metacopy=on verification step -- the fix for a security-review finding:
# `mount -t overlay ... -o metacopy=on` exiting zero only proves the option
# string was accepted, not that metacopy=on actually took effect on the
# resulting mount. sandbox-volumes' _overlay_is_metacopy() already
# establishes the fix pattern for this codebase (parse `findmnt -o OPTIONS`
# for the `metacopy=on` token); this file pins the same pattern's use inside
# 02-overlay-config.
#
# The real script only ever runs at container boot as root against a live
# kernel overlay mount, which test/integration/config_overlay_ownership_spec.sh
# already exercises end to end against a real kernel (and confirms this fix
# makes no behavior change there). What that live-container test cannot
# reach without lying to the kernel is the one case this fix exists for: the
# initial metacopy=on mount attempt reporting success while the resulting
# mount doesn't actually carry metacopy=on. `mount`, `findmnt`, `umount`, and
# `chown` are stubbed on PATH here to simulate that deterministically,
# without root or a real overlay filesystem -- same PATH-stub-on-mockbin
# convention as ai_sandbox_spec.sh's DISPATCH_MOCK_BIN docker stub. Invoked
# via `When run command bash "$SCRIPT"` rather than `When run script` or
# `When call`: the target's own shebang (`#!/command/with-contenv bash`)
# doesn't resolve outside the container, and ShellSpec's shebang-argument
# parsing (meant for `#!/usr/bin/env bash [args]`) misreads this script's
# non-env, two-word shebang and mis-invokes it; `run command bash "$SCRIPT"`
# sidesteps both by explicitly naming the interpreter as a real external
# command in a genuine subprocess (needed anyway, since the script calls
# `exit` unconditionally on every path -- `run source`'s same-process
# execution would take the whole spec run down with it).
Describe 'metacopy=on verification (docker/rootfs/etc/cont-init.d/02-overlay-config)'
  SCRIPT="$PWD/docker/rootfs/etc/cont-init.d/02-overlay-config"

  setup() {
    WORK_DIR="$(mktemp -d)"
    MOCK_BIN="${WORK_DIR}/mockbin"
    mkdir -p "${MOCK_BIN}"

    MOUNT_CALL_LOG="${WORK_DIR}/mount_calls.log"
    FINDMNT_CALL_LOG="${WORK_DIR}/findmnt_calls.log"
    UMOUNT_CALL_LOG="${WORK_DIR}/umount_calls.log"
    CHOWN_CALL_LOG="${WORK_DIR}/chown_calls.log"
    : > "${MOUNT_CALL_LOG}"
    : > "${FINDMNT_CALL_LOG}"
    : > "${UMOUNT_CALL_LOG}"
    : > "${CHOWN_CALL_LOG}"
    export MOUNT_CALL_LOG FINDMNT_CALL_LOG UMOUNT_CALL_LOG CHOWN_CALL_LOG

    # Defaults simulate the correctly-functioning-kernel case (both mount
    # attempts succeed if invoked, findmnt confirms metacopy=on): most
    # examples only need to override one of these to reach a different
    # branch.
    export MOUNT_METACOPY_EXIT=0
    export MOUNT_PLAIN_EXIT=0
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime,lowerdir=/lower,upperdir=/upper,workdir=/work,metacopy=on,redirect_dir=on'

    cat > "${MOCK_BIN}/mount" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${MOUNT_CALL_LOG}"
case "$*" in
  *metacopy=on*) exit "${MOUNT_METACOPY_EXIT}" ;;
  *)             exit "${MOUNT_PLAIN_EXIT}" ;;
esac
MOCK
    cat > "${MOCK_BIN}/findmnt" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${FINDMNT_CALL_LOG}"
printf '%s\n' "${FINDMNT_OPTIONS_OUTPUT}"
MOCK
    cat > "${MOCK_BIN}/umount" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${UMOUNT_CALL_LOG}"
MOCK
    cat > "${MOCK_BIN}/chown" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${CHOWN_CALL_LOG}"
MOCK
    chmod +x "${MOCK_BIN}/mount" "${MOCK_BIN}/findmnt" "${MOCK_BIN}/umount" "${MOCK_BIN}/chown"
    export PATH="${MOCK_BIN}:${PATH}"

    # AI_SANDBOX_HOST_CONFIG_DIR must exist or the script exits before
    # reaching any mount logic; HOST_HOME/.config and the overlay upper/work
    # dirs are created by the script itself via mkdir -p.
    # AI_SANDBOX_CONFIG_RW_DIR is redirected under WORK_DIR too, so the
    # RW-bind-parent hardening step below the metacopy branch (real chmod/
    # chown, otherwise against /var/lib/ai-sandbox-rw) stays inside the
    # sandbox. The registry write further down targets the hardcoded
    # /etc/ai-sandbox path unconditionally; it fails harmlessly (permission
    # denied, non-root) after the metacopy logic under test has already run,
    # so it's left alone rather than stubbed too.
    export AI_SANDBOX_ISOLATE_CONFIG=1
    export HOST_USER="metacopytestuser"
    export HOST_HOME="${WORK_DIR}/host_home"
    export AI_SANDBOX_HOST_CONFIG_DIR="${WORK_DIR}/host_cfg"
    mkdir -p "${AI_SANDBOX_HOST_CONFIG_DIR}"
    export AI_SANDBOX_CONFIG_OVERLAY_DIR="${WORK_DIR}/overlay_root"
    export AI_SANDBOX_CONFIG_RW_DIR="${WORK_DIR}/rw/config"
    mkdir -p "${WORK_DIR}/rw"
  }
  cleanup() {
    rm -rf "${WORK_DIR}"
  }
  Before 'setup'
  After 'cleanup'

  It 'chowns and reports metacopy=on when findmnt confirms it (correctly-functioning kernel: no behavior change)'
    When run command bash "${SCRIPT}"
    The status should be success
    The output should include 'config overlay mounted'
    The output should include 'config overlay ownership set to metacopytestuser (metacopy=on)'
    The stderr should not include 'findmnt does not report it in effect'
    # `|| true`: grep -c exits 1 on zero matches (an empty call log), which
    # would otherwise abort the example under ShellSpec's errexit.
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The contents of file "${CHOWN_CALL_LOG}" should include '-Rh'
  End

  It 'refuses to chown when the mount reports success but findmnt does not confirm metacopy=on (the hardening fix)'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime,lowerdir=/lower,upperdir=/upper,workdir=/work'
    When run command bash "${SCRIPT}"
    The status should be success
    The output should include 'config overlay mounted'
    The output should not include 'ownership set to'
    The stderr should include 'findmnt does not report it in effect'
    The stderr should include 'skipping the ownership pass'
    # `|| true`: grep -c exits 1 on zero matches (an empty call log), which
    # would otherwise abort the example under ShellSpec's errexit.
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 2
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 1
    The contents of file "${CHOWN_CALL_LOG}" should not include '-Rh'
  End

  It 'falls back without chowning when the metacopy=on mount attempt itself fails outright (pre-existing behavior preserved)'
    export MOUNT_METACOPY_EXIT=1
    When run command bash "${SCRIPT}"
    The status should be success
    The output should include 'config overlay mounted'
    The output should not include 'ownership set to'
    findmnt_call_count="$(grep -c '' "${FINDMNT_CALL_LOG}" || true)"
    The variable findmnt_call_count should eq 0
    The stderr should include 'skipping the ownership pass'
    The contents of file "${CHOWN_CALL_LOG}" should not include '-Rh'
  End

  It 'exits 0 without mounting or chowning when both mount attempts fail (pre-existing behavior preserved)'
    export MOUNT_METACOPY_EXIT=1
    export MOUNT_PLAIN_EXIT=1
    When run command bash "${SCRIPT}"
    The status should be success
    The output should not include 'config overlay mounted'
    The stderr should include 'overlay mount failed at'
    The contents of file "${CHOWN_CALL_LOG}" should not include '-Rh'
  End
End
