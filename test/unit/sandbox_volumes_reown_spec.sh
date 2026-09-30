# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329 # mock scripts + ShellSpec DSL invoke/check functions and variables indirectly

# Unit coverage for the `reown` verb of docker/rootfs/usr/local/bin/
# sandbox-volumes: the tolerant find/chown -h walk engine, its stderr
# classification and one-line summary, the --owner-only flag, the playground
# skip in the no-path form, the volume-root cost warning, and the metacopy
# gate's refusal message.
#
# The real script is run as a subprocess (its own `set -euo pipefail` and
# `exit` paths are part of what is under test). `sudo`, `find` and `findmnt`
# are stubbed on PATH, and AI_SANDBOX_LIBEXEC_DIR / SANDBOX_VOLUMES_REGISTRY
# point the script at the repo-checkout library and a fake registry, so no
# root, real overlay mount, or real chown is involved. The stub `find` records
# its argv and replays a canned stderr / exit status, which is what a live
# tree with vanished-origin stubs produces (find exits 1 but keeps walking).
Describe 'sandbox-volumes reown (docker/rootfs/usr/local/bin/sandbox-volumes)'
  SCRIPT="$PWD/docker/rootfs/usr/local/bin/sandbox-volumes"
  LIBEXEC="$PWD/docker/rootfs/usr/local/libexec/ai-sandbox"

  setup() {
    WORK_DIR="$(mktemp -d)"
    MOCK_BIN="${WORK_DIR}/mockbin"
    mkdir -p "${MOCK_BIN}" "${WORK_DIR}/home"

    FIND_CALL_LOG="${WORK_DIR}/find_calls.log"
    SUDO_CALL_LOG="${WORK_DIR}/sudo_calls.log"
    FIND_STDERR="${WORK_DIR}/find_stderr.txt"
    : > "${FIND_CALL_LOG}"
    : > "${SUDO_CALL_LOG}"
    : > "${FIND_STDERR}"
    FIND_RC=0
    NONMETACOPY_CP=""
    SUDO_N_LOG="${WORK_DIR}/sudo_n_calls.log"
    : > "${SUDO_N_LOG}"
    SUDO_USABLE=true
    STACKED_BASE=""
    export STACKED_BASE FIND_CALL_LOG SUDO_CALL_LOG SUDO_N_LOG SUDO_USABLE FIND_STDERR FIND_RC NONMETACOPY_CP

    # Fake registry: name, container path, host RO, host src, host RW.
    SANDBOX_VOLUMES_REGISTRY="${WORK_DIR}/overlay-volumes.conf"
    printf 'config\t/fake/home/.config\t/ro/config\t/src/config\t/rw/config\n' > "${SANDBOX_VOLUMES_REGISTRY}"
    printf 'playground\t/fake/home/playground\t/ro/pg\t/src/pg\t/rw/pg\n' >> "${SANDBOX_VOLUMES_REGISTRY}"
    export SANDBOX_VOLUMES_REGISTRY
    export AI_SANDBOX_LIBEXEC_DIR="${LIBEXEC}"
    export HOST_USER=hostuser
    export HOME="${WORK_DIR}/home"

    # --target query (the metacopy gate) answers per-path; the bare TARGET
    # listing the mount-parent pass uses answers with no mounts at all.
    cat > "${MOCK_BIN}/findmnt" <<'MOCK'
#!/bin/bash
target=""
prev=""
for a in "$@"; do
  [ "$prev" = "--target" ] && target="$a"
  prev="$a"
done
[ -n "$target" ] || exit 0
# STACKED_BASE=1: a real playground has the compose ':ro' virtiofs base bind
# stacked under the overlay at the same mount point; --target lists both rows.
[ "${STACKED_BASE:-}" = "1" ] && echo "virtiofs ro,nosuid,nodev,relatime"
if [ -n "${NONMETACOPY_CP}" ] && [ "$target" = "${NONMETACOPY_CP}" ]; then
  echo "overlay rw,relatime,lowerdir=/x"
else
  echo "overlay rw,relatime,lowerdir=/x,metacopy=on"
fi
MOCK

    # Records argv (one call per line) and replays the canned stderr/status.
    cat > "${MOCK_BIN}/find" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "${FIND_CALL_LOG}"
cat "${FIND_STDERR}" >&2
exit "${FIND_RC}"
MOCK

    cat > "${MOCK_BIN}/sudo" <<'MOCK'
#!/bin/bash
# The non-interactive usability probe (sudo -n ...) is logged separately so
# SUDO_CALL_LOG holds only the escalated commands; SUDO_USABLE=false makes
# the probe fail like a host without passwordless sudo.
if [ "$1" = "-n" ]; then
  printf '%s\n' "$*" >> "${SUDO_N_LOG}"
  [ "${SUDO_USABLE}" = "true" ] || exit 1
  shift
  "$@"
  exit $?
fi
printf '%s\n' "$*" >> "${SUDO_CALL_LOG}"
"$@"
MOCK

    chmod +x "${MOCK_BIN}"/*
    export PATH="${MOCK_BIN}:${PATH}"
  }
  cleanup() { rm -rf "${WORK_DIR}"; }
  Before 'setup'
  After 'cleanup'

  # A canned mix: 3 vanished-origin lines (kernel, uutils and find wordings),
  # 2 unrelated ones.
  mixed_stderr() {
    cat > "${FIND_STDERR}" <<'EOF'
chown: cannot access '/fake/home/playground/r/a': Input/output error
chown: cannot access '/fake/home/playground/r/b': Stale file handle
find: '/fake/home/playground/r/c': Input/output error (os error 5)
chown: changing ownership of '/fake/home/playground/r/d': Operation not permitted
chown: cannot access '/fake/home/playground/r/e': No such file or directory
EOF
  }

  Describe 'walk engine and summary'
    It 'classifies mixed stderr into one summary line, sampling only the other errors'
      mixed_stderr
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '-> owner hostuser: 3 skipped (vanished origin), 2 other error(s)'
      The stderr should include "Operation not permitted"
      The stderr should include "No such file or directory"
      The stderr should not include 'Input/output error'
      The stderr should not include 'Stale file handle'
    End

    It 'exits 0 when find itself exits non-zero on tolerated errors'
      mixed_stderr
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include 'reown playground (/fake/home/playground/r)'
      The stderr should be present
    End

    It 'reports zero skipped and zero other errors for a clean walk'
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 skipped (vanished origin), 0 other error(s)'
      The stderr should eq ''
    End

    It 'never prints one line per tolerated failure'
      : > "${FIND_STDERR}"
      for i in $(seq 1 500); do
        echo "chown: cannot access '/fake/home/playground/r/f$i': Stale file handle" >> "${FIND_STDERR}"
      done
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '500 skipped (vanished origin), 0 other error(s)'
      The stderr should eq ''
    End

    It 'caps the sample of other errors and states how many were elided'
      : > "${FIND_STDERR}"
      for i in $(seq 1 12); do
        echo "chown: changing ownership of '/fake/home/playground/r/f$i': Operation not permitted" >> "${FIND_STDERR}"
      done
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 skipped (vanished origin), 12 other error(s)'
      The stderr should include '... and 7 more'
      The stderr should include "r/f5'"
      The stderr should not include "r/f6'"
    End

    It 'strips control characters from echoed entry names'
      printf "chown: cannot access '/fake/\033[31mred': Operation not permitted\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '1 other error(s)'
      The stderr should include "[31mred"
      The stderr should not include "$(printf '\033')"
    End

    It 'does not treat an errno string inside a filename as a vanished-origin skip'
      printf "chown: changing ownership of 'Input/output error/x': Permission denied\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 skipped (vanished origin), 1 other error(s)'
      The stderr should include "Input/output error/x"
    End

    It 'counts a real failure hidden behind an embedded newline as an other error'
      printf "chown: cannot access '/fake/x\nsandbox-volumes: forged': Stale file handle\nchown: changing ownership of '/fake/y': Permission denied\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include ': 0 skipped (vanished origin), 3 other error(s)'
      The stderr should include "Permission denied"
      The stderr should not include "$(printf '\nsandbox-volumes: forged')"
    End

    It 'counts an unprefixed line ending in a vanished-origin errno text as an other error'
      printf "some random text: Stale file handle\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include ': 0 skipped (vanished origin), 1 other error(s)'
      The stderr should include 'some random text'
    End

    It 'never lets an echoed sample line start with the tool prefix'
      printf "sandbox-volumes: forged: Permission denied\n" > "${FIND_STDERR}"
      FIND_RC=1
      forged_line_count() {
        bash "${SCRIPT}" reown /fake/home/playground/r 2>&1 >/dev/null | grep -c '^sandbox-volumes: forged' || true
      }
      When call forged_line_count
      The output should eq '0'
    End

    It 'reduces C0, DEL, raw high bytes and UTF-8 C1 sequences to printable ASCII'
      printf "chown: cannot access '/fake/\302\233a\233b\033c\177d': Operation not permitted\n" > "${FIND_STDERR}"
      FIND_RC=1
      run_and_check() {
        bash "${SCRIPT}" reown /fake/home/playground/r 2>&1 >/dev/null | LC_ALL=C grep -c '[^[:print:]]' || true
      }
      When call run_and_check
      The output should eq '0'
    End

    It 'counts and samples invalid UTF-8 lines without a Binary file message'
      printf "chown: cannot access '/fake/\377\376\200': Operation not permitted\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 skipped (vanished origin), 1 other error(s)'
      The stderr should include 'Operation not permitted'
      The stderr should not include 'Binary file'
    End

    It 'cuts a long sample line to 300 characters'
      long="$(printf 'a%.0s' $(seq 1 400))"
      printf "%s: Operation not permitted\n" "${long}" > "${FIND_STDERR}"
      FIND_RC=1
      # The printed sample line is the two-space prefix plus exactly 300
      # characters, so the tail (and the errno text) is cut off.
      sample_len() {
        bash "${SCRIPT}" reown /fake/home/playground/r 2>&1 >/dev/null | head -n1 | awk '{ print length($0) }'
      }
      When call sample_len
      The output should eq '302'
    End

    It 'uses a single PLAYGROUND_VOLUME constant instead of quoted playground literals'
      # Exactly one definition, and no quoted "playground" literal in any
      # other non-comment line (a hard-coded comparison or case arm); comments
      # and message text may mention the name unquoted-in-code freely.
      literal_counts() {
        local defs uses
        defs="$(grep -c '^PLAYGROUND_VOLUME="playground"$' "${SCRIPT}" || true)"
        uses="$(grep -v '^[[:space:]]*#' "${SCRIPT}" | grep -v '^PLAYGROUND_VOLUME=' | grep -c '"playground"' || true)"
        echo "${defs} ${uses}"
      }
      When call literal_counts
      The output should eq '1 0'
    End

    It 'streams find stderr through a reducer instead of a temp file'
      walk_body() { sed -n '/^_reown_walk() {/,/^}/p' "${SCRIPT}"; }
      When call walk_body
      The output should include 'LC_ALL=C awk'
      The output should not include 'mktemp'
    End

    It 'warns when the walk fails without any diagnostics'
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 other error(s)'
      The stderr should include 'exited 1 without diagnostics'
    End

    It 'walks with find -xdev and chown -h through sudo, never chown -R nor following symlinks'
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should be present
      The contents of file "${SUDO_CALL_LOG}" should start with 'find /fake/home/playground/r -xdev -exec chown -h hostuser:hostuser {} +'
      The contents of file "${SUDO_CALL_LOG}" should not include 'chown -Rh'
      The contents of file "${FIND_CALL_LOG}" should not include ' -L'
      The contents of file "${FIND_CALL_LOG}" should not include ' -H'
      The contents of file "${FIND_CALL_LOG}" should not include ' -follow'
      The contents of file "${FIND_CALL_LOG}" should not include '/077'
    End
  End

  Describe '--owner-only'
    It 'adds the perm predicate so only group/other-inaccessible entries are chowned'
      When run command bash "${SCRIPT}" reown --owner-only /fake/home/playground/r
      The status should be success
      The output should include '[owner-only]'
      The contents of file "${FIND_CALL_LOG}" should include '-xdev ! -perm /077 -exec chown -h hostuser:hostuser {} +'
    End

    It 'applies to the no-path form as well'
      When run command bash "${SCRIPT}" reown --owner-only
      The status should be success
      The output should include 'reown config'
      The stderr should include "skipping 'playground'"
      The contents of file "${FIND_CALL_LOG}" should include '! -perm /077'
    End

    It 'rejects an unknown flag'
      When run command bash "${SCRIPT}" reown --bogus /fake/home/playground/r
      The status should be failure
      The stderr should include 'unknown flag: --bogus'
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End

    It 'documents --owner-only and the playground skip in --help'
      When run command bash "${SCRIPT}" --help
      The status should be success
      The output should include 'reown [--owner-only] [<path>]'
      The output should include "'playground' volume is always"
      The output should include 'skipped in this form'
    End

    It 'documents the exit contract, the summary format and the --owner-only exclusions in --help'
      When run command bash "${SCRIPT}" --help
      The status should be success
      The output should include 'Exit status: 0 when the walk ran'
      The output should include 'passwordless sudo being unusable'
      The output should include 'sandbox-volumes: reown <name> (<path>) -> owner <u>[ [owner-only]]: N skipped (vanished origin), M other error(s)'
      The output should include 'is a stable, greppable format'
      The output should include 'It never chowns symlinks (their mode is'
      The output should include 'any group/other bit'
      The output should include 'Roughly 2x faster on a large'
    End

    It 'accepts --owner-only given twice'
      When run command bash "${SCRIPT}" reown --owner-only --owner-only /fake/home/playground/r
      The status should be success
      The output should include '[owner-only]'
      The contents of file "${FIND_CALL_LOG}" should include '-xdev ! -perm /077 -exec chown -h hostuser:hostuser {} +'
    End

    It 'treats --owner-only after -- as a path, resolved and rejected as outside every volume'
      When run command bash "${SCRIPT}" reown -- --owner-only
      The status should be failure
      The stderr should include "path '--owner-only' is not under any registered overlay volume"
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End
  End

  Describe 'no-path form'
    It 'reowns config but skips playground with a message naming the scoped form'
      When run command bash "${SCRIPT}" reown
      The status should be success
      The output should include 'reown config (/fake/home/.config) -> owner hostuser'
      The stderr should include "sandbox-volumes: reown: skipping 'playground' (unscoped walk is very slow); pass a path, e.g. reown ~/playground/<repo>"
      The contents of file "${FIND_CALL_LOG}" should include '/fake/home/.config -xdev'
      The contents of file "${FIND_CALL_LOG}" should not include 'playground'
    End

    It 'skips playground even when its overlay would pass the metacopy gate'
      When run command bash "${SCRIPT}" reown
      The status should be success
      The output should be present
      The stderr should include "skipping 'playground'"
      call_count="$(grep -c '' "${FIND_CALL_LOG}" || true)"
      The variable call_count should eq 1
    End

    It 'adds the recreate hint to the playground skip when its overlay is not metacopy'
      NONMETACOPY_CP=/fake/home/playground
      When run command bash "${SCRIPT}" reown
      The status should be success
      The output should be present
      The stderr should include "skipping 'playground' (unscoped walk is very slow); pass a path, e.g. reown ~/playground/<repo>; recreate the container so the playground overlay is mounted metacopy=on"
    End

    It 'prints the plain playground skip message when its overlay is metacopy'
      When run command bash "${SCRIPT}" reown
      The status should be success
      The output should be present
      The stderr should include "skipping 'playground'"
      The stderr should not include 'recreate the container'
    End

    It 'still skips a non-metacopy config volume rather than failing'
      NONMETACOPY_CP=/fake/home/.config
      When run command bash "${SCRIPT}" reown
      The status should be success
      The stderr should include "skipping 'config' (/fake/home/.config not mounted metacopy=on)"
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End
  End

  Describe 'sudo precondition'
    It 'fails the scoped form when sudo is unusable, without invoking find'
      SUDO_USABLE=false
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be failure
      The stderr should include 'passwordless sudo is not usable'
      The contents of file "${FIND_CALL_LOG}" should eq ''
      The contents of file "${SUDO_CALL_LOG}" should eq ''
    End

    It 'fails the no-path form before the mount-parent pass or any walk when sudo is unusable'
      SUDO_USABLE=false
      When run command bash "${SCRIPT}" reown
      The status should be failure
      The stderr should include 'passwordless sudo is not usable'
      The contents of file "${FIND_CALL_LOG}" should eq ''
      The contents of file "${SUDO_CALL_LOG}" should eq ''
    End

    It 'reports a bad path, not the sudo error, when both are wrong'
      SUDO_USABLE=false
      When run command bash "${SCRIPT}" reown /fake/elsewhere
      The status should be failure
      The stderr should include 'is not under any registered overlay volume'
      The stderr should not include 'passwordless sudo'
    End

    It 'reports the metacopy refusal, not the sudo error, when both are wrong'
      SUDO_USABLE=false
      NONMETACOPY_CP=/fake/home/.config
      When run command bash "${SCRIPT}" reown /fake/home/.config/gh
      The status should be failure
      The stderr should include 'is not mounted metacopy=on; refusing to chown'
      The stderr should not include 'passwordless sudo'
    End

    It 'still exits 0 when find reports only other errors and sudo is usable'
      printf "chown: changing ownership of '/fake/x': Operation not permitted\n" > "${FIND_STDERR}"
      FIND_RC=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/r
      The status should be success
      The output should include '0 skipped (vanished origin), 1 other error(s)'
      The stderr should include 'Operation not permitted'
    End
  End

  Describe 'volume-root warning and metacopy gate'
    It 'warns on cost, but proceeds, when the path is the playground volume root'
      When run command bash "${SCRIPT}" reown /fake/home/playground
      The status should be success
      The output should include 'reown playground (/fake/home/playground)'
      The stderr should include "reowning the whole 'playground' volume root"
      The contents of file "${FIND_CALL_LOG}" should include '/fake/home/playground -xdev'
    End

    It 'prints no raw ESC byte in the summary line for a path containing one'
      esc_count() {
        bash "${SCRIPT}" reown "$(printf '/fake/home/playground/a\033[31mb')" 2>/dev/null | LC_ALL=C grep -c "$(printf '\033')" || true
      }
      When call esc_count
      The output should eq '0'
    End

    It 'does not warn for a subpath of the playground'
      When run command bash "${SCRIPT}" reown /fake/home/playground/repo
      The status should be success
      The output should be present
      The stderr should eq ''
    End

    It 'does not warn for the config volume root'
      When run command bash "${SCRIPT}" reown /fake/home/.config
      The status should be success
      The output should be present
      The stderr should eq ''
    End

    It 'refuses a non-metacopy playground with a recreate-the-container hint'
      NONMETACOPY_CP=/fake/home/playground
      When run command bash "${SCRIPT}" reown /fake/home/playground/repo
      The status should be failure
      The stderr should include "volume 'playground' (/fake/home/playground) is not mounted metacopy=on; refusing to chown"
      The stderr should include 'recreate the container so the playground overlay is mounted metacopy=on'
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End

    It 'qualifies a metacopy overlay stacked on a virtiofs base bind (two findmnt rows)'
      STACKED_BASE=1
      When run command bash "${SCRIPT}" reown /fake/home/playground/repo
      The status should be success
      The output should include 'sandbox-volumes: reown playground (/fake/home/playground/repo)'
      The contents of file "${FIND_CALL_LOG}" should not eq ''
    End

    It 'still refuses when the topmost of two stacked rows is an overlay without metacopy'
      STACKED_BASE=1
      NONMETACOPY_CP=/fake/home/playground
      When run command bash "${SCRIPT}" reown /fake/home/playground/repo
      The status should be failure
      The stderr should include "volume 'playground' (/fake/home/playground) is not mounted metacopy=on; refusing to chown"
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End

    It 'refuses a non-metacopy config volume without the playground hint'
      NONMETACOPY_CP=/fake/home/.config
      When run command bash "${SCRIPT}" reown /fake/home/.config/gh
      The status should be failure
      The stderr should include "volume 'config' (/fake/home/.config) is not mounted metacopy=on; refusing to chown"
      The stderr should not include 'recreate the container'
    End

    It 'still hard-fails on a path outside every registered volume'
      When run command bash "${SCRIPT}" reown /fake/elsewhere
      The status should be failure
      The stderr should include 'is not under any registered overlay volume'
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End

    It 'handles a path containing spaces as one argument'
      When run command bash "${SCRIPT}" reown "/fake/home/playground/my repo/sub dir"
      The status should be success
      The output should include 'reown playground (/fake/home/playground/my repo/sub dir)'
      The contents of file "${FIND_CALL_LOG}" should include '/fake/home/playground/my repo/sub dir -xdev'
    End

    It 'treats a dash-leading argument after -- as a path, not a flag'
      When run command bash "${SCRIPT}" reown -- -weird
      The status should be failure
      The stderr should include "path '-weird' is not under any registered overlay volume"
      The contents of file "${FIND_CALL_LOG}" should eq ''
    End

    It 'rejects more than one path'
      When run command bash "${SCRIPT}" reown /fake/home/playground/a /fake/home/playground/b
      The status should be failure
      The stderr should include 'at most one <path>'
    End
  End
End
