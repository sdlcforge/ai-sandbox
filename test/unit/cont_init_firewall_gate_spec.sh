# shellcheck shell=bash
# shellcheck disable=SC2034,SC2317,SC2329 # ShellSpec DSL invokes functions and reads variables indirectly

# Enforcement for the fail-closed firewall gate (FCGy). When
# docker/rootfs/etc/cont-init.d/03-init-firewall fails to confirm the egress
# firewall, it halts the container, but s6-overlay's cont-init.d runner still
# steps through every later cont-init.d script before the halt can take
# effect. What keeps those scripts from doing anything (with a default-ACCEPT
# OUTPUT policy) is that each one calls
# /usr/local/libexec/ai-sandbox/require-egress-firewall as its first command.
#
# A per-script gate is only fail-closed by construction if nobody can add a
# stage without it, so this spec fails when any cont-init.d script ordered
# after 03-init-firewall does not start with the gate. "Ordered after" uses the
# byte-order sort s6-overlay's runner applies (s6-sort), i.e. LC_ALL=C.
# test/integration/firewall_fail_closed_spec.sh covers the runtime behavior.
Describe 'cont-init.d firewall gate (FCGy)'
  CONT_INIT_DIR="$PWD/docker/rootfs/etc/cont-init.d"
  GATE="$PWD/docker/rootfs/usr/local/libexec/ai-sandbox/require-egress-firewall"
  GATE_IN_IMAGE='/usr/local/libexec/ai-sandbox/require-egress-firewall'
  FIREWALL_STAGE='03-init-firewall'

  # Every file the image will ship in /etc/cont-init.d, in s6-overlay's run
  # order. CLAUDE.md is excluded because docker/.dockerignore keeps stray
  # claude-mem stubs out of the build context, so they never reach the image.
  cont_init_stages() {
    local f
    for f in "${CONT_INIT_DIR}"/*; do
      [ -f "${f}" ] || continue
      [ "$(basename "${f}")" = 'CLAUDE.md' ] && continue
      basename "${f}"
    done | LC_ALL=C sort
  }

  # Stages ordered after the firewall stage.
  stages_after_firewall() {
    cont_init_stages | awk -v fw="${FIREWALL_STAGE}" 'found { print } $0 == fw { found = 1 }'
  }

  # First line of a script that is not the shebang, blank, a comment, or a
  # `set -<opts>` line.
  first_command() {
    awk 'NR == 1 && /^#!/ { next }
         /^[[:space:]]*$/ { next }
         /^[[:space:]]*#/ { next }
         /^set -[[:alpha:]]+$/ { next }
         { print; exit }' "$1"
  }

  # Prints one line per stage whose first command is not the gate.
  ungated_stages() {
    local stage expected actual
    while IFS= read -r stage; do
      expected="${GATE_IN_IMAGE} ${stage} || exit 1"
      actual="$(first_command "${CONT_INIT_DIR}/${stage}")"
      if [ "${actual}" != "${expected}" ]; then
        printf '%s: first command is %q, expected %q\n' "${stage}" "${actual}" "${expected}"
      fi
    done < <(stages_after_firewall)
  }

  # Discrimination fixture: a copy of the real directory plus one new stage
  # that omits the gate; ungated_stages must report it.
  flag_ungated_fixture() {
    local tmp
    tmp="$(mktemp -d)"
    cp "${CONT_INIT_DIR}"/* "${tmp}/"
    printf '#!/command/with-contenv sh\nset -u\necho doing network work\n' > "${tmp}/07-new-stage"
    CONT_INIT_DIR="${tmp}" ungated_stages
    rm -rf "${tmp}"
  }

  confirmed_path_in() {
    sed -n 's/^[[:space:]]*CONFIRMED=\(.*\)$/\1/p' "$1" | head -n1
  }

  It 'finds the firewall stage in cont-init.d'
    When call cont_init_stages
    The output should include "${FIREWALL_STAGE}"
  End

  It 'finds at least one stage after the firewall stage (the spec is not vacuous)'
    When call stages_after_firewall
    The output should include '04-write-credentials'
    The output should include '11-flow-tools-provision'
  End

  It 'requires every stage after 03-init-firewall to call the gate as its first command'
    When call ungated_stages
    The output should equal ''
  End

  It 'flags a new stage that omits the gate'
    When call flag_ungated_fixture
    The output should include '07-new-stage: first command is'
  End

  It 'uses the same confirmation path in 03-init-firewall and the gate'
    When call confirmed_path_in "${CONT_INIT_DIR}/${FIREWALL_STAGE}"
    The output should equal "$(confirmed_path_in "${GATE}")"
    The output should equal '/run/ai-sandbox/egress-firewall-confirmed'
  End

  It 'the gate is executable in the source tree'
    The path "${GATE}" should be executable
  End

  It 'the gate refuses, naming the stage, when the confirmation file is absent'
    # The hard-coded path is under /run/ai-sandbox, which does not exist on a
    # test host, so this exercises the refusal branch deterministically.
    Skip if 'the confirmation file exists on this host' [ -e /run/ai-sandbox/egress-firewall-confirmed ]
    When run command sh "${GATE}" 04-write-credentials
    The status should equal 1
    The stderr should include '[04-write-credentials] not running: 03-init-firewall did not confirm the egress firewall'
  End
End
