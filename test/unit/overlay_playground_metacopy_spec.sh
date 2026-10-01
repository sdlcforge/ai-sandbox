# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329 # mock scripts + ShellSpec DSL invoke/check functions and variables indirectly

# Unit coverage for the metacopy=on mount ladder in
# docker/rootfs/etc/cont-init.d/06-overlay-playground, modelled on
# overlay_config_metacopy_verification_spec.sh: `mount`, `findmnt`, `umount`,
# `chown` and the firewall gate are stubbed so the ladder's branches run
# deterministically without root or a real overlay. The stub-bearing-upper
# guard follows plan/notes/playground-persisted-upper-metacopy.md.
Describe 'metacopy=on ladder (docker/rootfs/etc/cont-init.d/06-overlay-playground)'
  SCRIPT="$PWD/docker/rootfs/etc/cont-init.d/06-overlay-playground"

  setup() {
    WORK_DIR="$(mktemp -d)"
    MOCK_BIN="${WORK_DIR}/mockbin"
    mkdir -p "${MOCK_BIN}"
    MOUNT_CALL_LOG="${WORK_DIR}/mount_calls.log"
    FINDMNT_CALL_LOG="${WORK_DIR}/findmnt_calls.log"
    UMOUNT_CALL_LOG="${WORK_DIR}/umount_calls.log"
    CHOWN_CALL_LOG="${WORK_DIR}/chown_calls.log"
    : > "${MOUNT_CALL_LOG}"; : > "${FINDMNT_CALL_LOG}"
    : > "${UMOUNT_CALL_LOG}"; : > "${CHOWN_CALL_LOG}"
    export MOUNT_CALL_LOG FINDMNT_CALL_LOG UMOUNT_CALL_LOG CHOWN_CALL_LOG

    export MOUNT_METACOPY_EXIT=0
    export MOUNT_PLAIN_EXIT=0
    export UMOUNT_EXIT=0
    # Topmost `FSTYPE OPTIONS` row reported AFTER the umount (the script's
    # combined --raw query is the only FSTYPE query, and it runs post-umount).
    export FINDMNT_FSTYPE_OUTPUT='virtiofs ro,relatime'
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
case "$*" in
  *FSTYPE*) printf '%s\n' "${FINDMNT_FSTYPE_OUTPUT}" ;;
  *)        printf '%s\n' "${FINDMNT_OPTIONS_OUTPUT}" ;;
esac
MOCK
    cat > "${MOCK_BIN}/umount" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${UMOUNT_CALL_LOG}"
exit "${UMOUNT_EXIT}"
MOCK
    FIND_CALL_LOG="${WORK_DIR}/find_calls.log"
    : > "${FIND_CALL_LOG}"
    export FIND_CALL_LOG
    cat > "${MOCK_BIN}/find" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${FIND_CALL_LOG}"
MOCK
    cat > "${MOCK_BIN}/chown" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${CHOWN_CALL_LOG}"
MOCK
    chmod +x "${MOCK_BIN}/mount" "${MOCK_BIN}/findmnt" "${MOCK_BIN}/umount" "${MOCK_BIN}/chown" "${MOCK_BIN}/find"

    # The gate binary only exists in the image; the script's absolute path to
    # it cannot be stubbed on PATH, so run a copy with the gate line neutralised
    # (the gate itself is covered by cont_init_firewall_gate_spec.sh).
    SCRIPT_COPY="${WORK_DIR}/06-overlay-playground"
    sed 's#^/usr/local/libexec/ai-sandbox/require-egress-firewall .*#true#' "${SCRIPT}" > "${SCRIPT_COPY}"
    export PATH="${MOCK_BIN}:${PATH}"

    export AI_SANDBOX_STATIC_PLAYGROUND=1
    export HOST_USER="metacopytestuser"
    export HOST_HOME="${WORK_DIR}/host_home"
    export AI_SANDBOX_HOST_PLAYGROUND_DIR="${WORK_DIR}/host_pg"
    mkdir -p "${AI_SANDBOX_HOST_PLAYGROUND_DIR}"
    export AI_SANDBOX_PLAYGROUND_OVERLAY_DIR="${WORK_DIR}/overlay_root"
    export AI_SANDBOX_PLAYGROUND_RW_DIR="${WORK_DIR}/rw/playground"
    mkdir -p "${WORK_DIR}/rw"
    MARKER="${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}/.metacopy-used"
  }
  cleanup() {
    rm -rf "${WORK_DIR}"
  }
  Before 'setup'
  After 'cleanup'

  It 'mounts once with metacopy=on, verifies it, records the marker and never chowns'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should not include 'warn: overlay mount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The contents of file "${MOUNT_CALL_LOG}" should include 'metacopy=on'
    The contents of file "${FINDMNT_CALL_LOG}" should include '--target'
    # Every chown targets only expected non-walk paths: the host-user chown
    # (UPPER/TARGET) and the root:root chown of RW_PARENT.
    chown_unexpected_count="$(grep -vcE "^${HOST_USER}:${HOST_USER} ${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}/upper ${HOST_HOME}/playground\$|^root:root ${WORK_DIR}/rw\$" "${CHOWN_CALL_LOG}" || true)"
    The variable chown_unexpected_count should eq 0
    chown_recursive_count="$(grep -cE '(^| )-[a-zA-Z]*R' "${CHOWN_CALL_LOG}" || true)"
    The variable chown_recursive_count should eq 0
    find_call_count="$(grep -c '' "${FIND_CALL_LOG}" || true)"
    The variable find_call_count should eq 0
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
    The path "${MARKER}" should be file
  End

  It 'falls back to a plain mount when metacopy=on is accepted but findmnt does not confirm it'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime,lowerdir=/lower,upperdir=/upper,workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should include 'findmnt does not report it in effect'
    The stderr should include 'without metacopy=on'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 2
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 1
    The path "${MARKER}" should not be exist
  End

  It 'falls back to a plain mount when the metacopy=on mount is rejected'
    export MOUNT_METACOPY_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should include 'without metacopy=on'
    findmnt_call_count="$(grep -c '' "${FINDMNT_CALL_LOG}" || true)"
    The variable findmnt_call_count should eq 0
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
    The path "${MARKER}" should not be exist
  End

  It 'warns and exits 0 when both mount attempts fail'
    export MOUNT_METACOPY_EXIT=1
    export MOUNT_PLAIN_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'overlay mount failed at'
  End

  It 'refuses a plain mount over a stub-bearing upper (marker present) and leaves the ro view'
    mkdir -p "${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"
    : > "${MARKER}"
    export MOUNT_METACOPY_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'not mounting it plain'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
    The path "${MARKER}" should be file
  End

  It 'also refuses the plain retry when the marker is present and metacopy is accepted but not in effect'
    mkdir -p "${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"
    : > "${MARKER}"
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The stderr should include 'not mounting it plain'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 1
    The path "${MARKER}" should be file
  End

  It 'never unmounts when the metacopy=on mount is rejected with the marker present'
    mkdir -p "${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"
    : > "${MARKER}"
    export MOUNT_METACOPY_EXIT=1
    export MOUNT_PLAIN_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The stderr should include 'not mounting it plain'
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
  End

  It 'never unmounts when both mounts fail with no marker present'
    export MOUNT_METACOPY_EXIT=1
    export MOUNT_PLAIN_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The stderr should include 'overlay mount failed at'
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
  End

  It 'reads only the topmost row of two stacked findmnt rows (virtiofs base bind, then the overlay)'
    export FINDMNT_OPTIONS_OUTPUT=$'ro,nosuid,nodev,relatime\nrw,relatime,lowerdir=/lower,upperdir=/upper,workdir=/work,metacopy=on'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should not include 'warn: overlay mount'
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
  End

  It 'does not take a two-row listing whose topmost overlay lacks metacopy as confirmed'
    export FINDMNT_OPTIONS_OUTPUT=$'ro,nosuid,nodev,relatime\nrw,relatime,lowerdir=/lower,upperdir=/upper,workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The output should include 'playground overlay mounted'
    The stderr should include 'findmnt does not report it in effect'
    The stderr should include 'without metacopy=on'
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 1
  End

  It 'blocks the plain retry when the unmount fails and the overlay is still the topmost of two stacked rows'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT=$'virtiofs ro,relatime\noverlay rw,relatime,lowerdir=/lower,upperdir='"${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"'/upper,workdir=/work'
    export UMOUNT_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
  End

  It 'blocks the plain retry and keeps the marker when the unmount fails'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay rw,relatime,lowerdir=/lower,upperdir='"${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"'/upper,workdir=/work'
    export UMOUNT_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 1
    The path "${MARKER}" should be file
  End

  It 'plain-retries after a successful unmount when the topmost row is an overlay without our upperdir (overlayfs-backed base bind)'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay ro,relatime,lowerdir=/host,upperdir=/other/upper,workdir=/other/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should include 'without metacopy=on'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 2
    The path "${MARKER}" should not be exist
  End

  It 'blocks the plain retry and keeps the marker when findmnt prints nothing after a successful unmount'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT=''
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The path "${MARKER}" should be file
  End

  It 'blocks the plain retry when the topmost row after a successful unmount is still our overlay'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay rw,relatime,lowerdir=/lower,upperdir='"${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"'/upper,workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The path "${MARKER}" should be file
  End

  It 'recognises our overlay when findmnt --raw renders the upperdir with \\xNN escapes'
    export AI_SANDBOX_PLAYGROUND_OVERLAY_DIR="${WORK_DIR}/overlay root"
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay rw,relatime,lowerdir=/lower,upperdir='"${WORK_DIR}"'/overlay\x20root/upper,workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
  End

  It 'recognises our overlay when findmnt reports the readlink -f form of a symlinked upper'
    mkdir -p "${WORK_DIR}/real_overlay/upper"
    ln -s "${WORK_DIR}/real_overlay" "${WORK_DIR}/link_overlay"
    export AI_SANDBOX_PLAYGROUND_OVERLAY_DIR="${WORK_DIR}/link_overlay"
    real_upper="$(readlink -f "${WORK_DIR}/real_overlay/upper")"
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay rw,relatime,lowerdir=/lower,upperdir='"${real_upper}"',workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
  End

  It 'includes the post-umount findmnt row in the could-not-unmount warning'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export FINDMNT_FSTYPE_OUTPUT='overlay rw,relatime,lowerdir=/lower,upperdir='"${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"'/upper,workdir=/work'
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include "findmnt row after umount: 'overlay rw,relatime,lowerdir=/lower,upperdir=${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}/upper"
  End

  It 'blocks the plain retry when umount fails even though findmnt shows a non-overlay row'
    export FINDMNT_OPTIONS_OUTPUT='rw,relatime'
    export UMOUNT_EXIT=1
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should not include 'playground overlay mounted'
    The stderr should include 'could not unmount'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The path "${MARKER}" should be file
  End

  It 'does not attempt metacopy=on when the marker cannot be written'
    mkdir -p "${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}"
    # Dangling symlink: the write fails and -e reports absent, even as root.
    ln -s "${WORK_DIR}/nonexistent-dir/marker" "${MARKER}"
    When run command bash "${SCRIPT_COPY}"
    The status should be success
    The output should include 'playground overlay mounted'
    The stderr should include 'could not write'
    The stderr should include 'without metacopy=on'
    mount_call_count="$(grep -c '' "${MOUNT_CALL_LOG}" || true)"
    The variable mount_call_count should eq 1
    The contents of file "${MOUNT_CALL_LOG}" should not include 'metacopy=on'
    umount_call_count="$(grep -c '' "${UMOUNT_CALL_LOG}" || true)"
    The variable umount_call_count should eq 0
  End
End
