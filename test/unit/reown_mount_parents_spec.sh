# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329 # mock scripts + ShellSpec DSL invoke/check functions and variables indirectly

# Unit coverage for docker/rootfs/usr/local/libexec/ai-sandbox/
# reown-mount-parents.sh -- the shared walk that chowns root-owned
# intermediate parent directories Docker auto-creates for a bind mount
# landing under $HOME (followup IL38: a profile `mounts:` entry, a
# volume-maps entry, or a file:// marketplace mount landing two or more path
# segments below $HOME leaves the intervening directories root-owned, since
# the container's own init has not yet run as the invoking user when Docker
# materializes them).
#
# Sourced by both docker/rootfs/etc/cont-init.d/00-reown-mount-parents (root,
# at boot) and docker/rootfs/usr/local/bin/sandbox-volumes's `reown` verb
# (host user, via sudo) -- this file exercises the shared function directly
# rather than either caller, since the walk logic is identical in both and
# the callers differ only in home/owner/sudo wiring.
#
# `findmnt`, `stat`, `chown`, and `sudo` are stubbed on PATH -- same
# PATH-stub-on-mockbin convention as overlay_config_metacopy_verification_
# spec.sh (itself modeled on ai_sandbox_spec.sh's DISPATCH_MOCK_BIN docker
# stub) -- so the walk can be driven deterministically against a fake mount
# table and fake ownership, without root or a real kernel mount. This is the
# real production code (sourced from its actual repo path), not a
# reimplementation.
Describe 'reown mount parents (docker/rootfs/usr/local/libexec/ai-sandbox/reown-mount-parents.sh)'
  LIB="$PWD/docker/rootfs/usr/local/libexec/ai-sandbox/reown-mount-parents.sh"

  setup() {
    WORK_DIR="$(mktemp -d)"
    MOCK_BIN="${WORK_DIR}/mockbin"
    mkdir -p "${MOCK_BIN}"

    FINDMNT_TARGETS="${WORK_DIR}/findmnt_targets.txt"
    STAT_UID_MAP="${WORK_DIR}/stat_uid_map.txt"
    CHOWN_CALL_LOG="${WORK_DIR}/chown_calls.log"
    SUDO_CALL_LOG="${WORK_DIR}/sudo_calls.log"
    : > "${FINDMNT_TARGETS}"
    : > "${STAT_UID_MAP}"
    : > "${CHOWN_CALL_LOG}"
    : > "${SUDO_CALL_LOG}"
    export FINDMNT_TARGETS STAT_UID_MAP CHOWN_CALL_LOG SUDO_CALL_LOG

    cat > "${MOCK_BIN}/findmnt" <<'MOCK'
#!/bin/bash
cat "${FINDMNT_TARGETS}"
MOCK

    # stat -c '%u' <path>: looks the path up in STAT_UID_MAP ("<path> <uid>"
    # lines, populated by mark_root_owned/mark_owned_by below); a path with
    # no entry reports uid 1000 (i.e. "not root" -- every real ancestor a
    # test doesn't deliberately mark root-owned).
    cat > "${MOCK_BIN}/stat" <<'MOCK'
#!/bin/bash
path="${*: -1}"
uid="$(awk -v p="$path" '$1 == p { print $2 }' "${STAT_UID_MAP}")"
printf '%s\n' "${uid:-1000}"
MOCK

    cat > "${MOCK_BIN}/chown" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${CHOWN_CALL_LOG}"
MOCK

    cat > "${MOCK_BIN}/sudo" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${SUDO_CALL_LOG}"
"$@"
MOCK

    chmod +x "${MOCK_BIN}"/*
    export PATH="${MOCK_BIN}:${PATH}"

    # shellcheck disable=SC1090 # dynamic path (LIB, computed above from $PWD)
    source "${LIB}"
  }
  cleanup() { rm -rf "${WORK_DIR}"; }
  Before 'setup'
  After 'cleanup'

  set_findmnt_targets() { printf '%s\n' "$@" > "${FINDMNT_TARGETS}"; }
  mark_root_owned() { printf '%s 0\n' "$1" >> "${STAT_UID_MAP}"; }
  mark_owned_by() { printf '%s %s\n' "$1" "$2" >> "${STAT_UID_MAP}"; }

  It 'chowns every root-owned intermediate parent, never the mount destination itself'
    set_findmnt_targets '/home/testuser/.local/share/my-plugin-marketplace'
    mark_root_owned '/home/testuser/.local/share'
    mark_root_owned '/home/testuser/.local'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    The contents of file "${CHOWN_CALL_LOG}" should include 'testuser:testuser /home/testuser/.local/share'
    The contents of file "${CHOWN_CALL_LOG}" should include 'testuser:testuser /home/testuser/.local'
    The contents of file "${CHOWN_CALL_LOG}" should not include '/home/testuser/.local/share/my-plugin-marketplace'
    chown_call_count="$(grep -c '' "${CHOWN_CALL_LOG}" || true)"
    The variable chown_call_count should eq 2
  End

  It 'stops climbing once an ancestor is no longer root-owned'
    set_findmnt_targets '/home/testuser/.local/share/deep/nested/dst'
    mark_root_owned '/home/testuser/.local/share/deep/nested'
    mark_owned_by '/home/testuser/.local/share/deep' '1000'
    # These are never reached because the walk stops one level below them --
    # marking them root-owned too would make a stray extra chown call (a bug
    # in the walk's stop condition) indistinguishable from correct behavior.
    mark_root_owned '/home/testuser/.local/share'
    mark_root_owned '/home/testuser/.local'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    chown_call_count="$(grep -c '' "${CHOWN_CALL_LOG}" || true)"
    The variable chown_call_count should eq 1
    The contents of file "${CHOWN_CALL_LOG}" should eq 'testuser:testuser /home/testuser/.local/share/deep/nested'
  End

  It 'does nothing for a mount landing exactly one segment below home (e.g. ~/.config)'
    set_findmnt_targets '/home/testuser/.config'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    The contents of file "${CHOWN_CALL_LOG}" should eq ''
  End

  It 'ignores a mount that does not land under $HOME at all'
    set_findmnt_targets '/opt/mounts-test-rw'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    The contents of file "${CHOWN_CALL_LOG}" should eq ''
  End

  It 'routes the chown through sudo when told to (third arg "true")'
    set_findmnt_targets '/home/testuser/.local/share/plugin'
    mark_root_owned '/home/testuser/.local/share'
    mark_root_owned '/home/testuser/.local'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser' 'true'
    The status should be success
    sudo_call_count="$(grep -c '' "${SUDO_CALL_LOG}" || true)"
    The variable sudo_call_count should eq 2
    The contents of file "${SUDO_CALL_LOG}" should include 'chown testuser:testuser /home/testuser/.local/share'
  End

  It 'chowns directly, with no sudo, when the sudo flag is absent (the cont-init/root caller)'
    set_findmnt_targets '/home/testuser/.local/share/plugin'
    mark_root_owned '/home/testuser/.local/share'
    mark_root_owned '/home/testuser/.local'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    The contents of file "${SUDO_CALL_LOG}" should eq ''
  End

  It 'processes every mount under home independently'
    set_findmnt_targets '/home/testuser/.local/share/a' '/home/testuser/.local/share/b'
    mark_root_owned '/home/testuser/.local/share'
    mark_root_owned '/home/testuser/.local'
    When call ai_sandbox_reown_mount_parents '/home/testuser' 'testuser'
    The status should be success
    # Each mount's own walk re-chowns the shared ancestors independently --
    # harmless idempotence (chown is not conditional on "already fixed this
    # boot"), not deduped across mounts, so 4 calls (2 ancestors x 2 mounts).
    chown_call_count="$(grep -c '' "${CHOWN_CALL_LOG}" || true)"
    The variable chown_call_count should eq 4
  End
End
