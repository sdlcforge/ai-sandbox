# shellcheck shell=bash
#
# Regression coverage for plan/phase-01-fail-closed-boot-ordering/
# 003-close-raw-exec-boot-window.md: the ai-sandbox network namespace's egress
# firewall must never be OPEN once the firewall-init sidecar has started --
# not while the sidecar waits for 03-init-firewall's boot token (W2), not
# while init-firewall.sh builds the allow-list (W3), and not when a routine
# idempotent `start`/`enter` re-runs the sidecar against a live instance (W4:
# `docker compose up -d` restarts the one-shot sidecar every time). A raw
# `docker exec` into ai-sandbox never goes through the launcher, so the only
# protection against it is the state of the chain itself.
#
# Two groups:
#   1. Hold point (W2). The sidecar is pinned in its token wait -- it gets a
#      marker directory that never receives a token -- and a raw `docker exec`
#      curl must fail while DNS still resolves. Before the fix the namespace
#      was completely open here (the curl succeeded).
#   2. Every intermediate state (W3 first boot, W4 re-run). The sidecar runs
#      with a PATH-prepended shim (test/integration/support/
#      firewall-state-shim.sh) in front of iptables/ip6tables/*-restore that
#      snapshots both filter tables after every call. Every snapshot taken
#      after the family's first change must be closed: OUTPUT reaches an
#      unconditional DROP (or has policy DROP), and every rule on the way
#      (and in any chain it jumps to) is one the final or previous full
#      ruleset also has. Before the fix, the state right after
#      `iptables -F` was open on both runs.
#
# Why raw `docker run` instead of `instances create`: the spec needs control
# the launcher doesn't offer (no sidecar, a sidecar that never gets its token,
# an instrumented sidecar) -- the same reasoning and the same
# resolve_ai_sandbox_image() pattern as firewall_fail_closed_spec.sh. The
# namespace owner is started the way compose starts ai-sandbox (user-defined
# network, `--dns 8.8.8.8 --dns 8.8.4.4`, host.docker.internal), so DNS takes
# the same embedded-resolver path it does in production.
#
# The sidecar runs the WORKING TREE's docker/init-firewall.sh and
# docker/init-firewall-sidecar.sh, bind-mounted over the image's copies, so
# the spec tests the code under review even if the resolved image predates
# it (resolve_ai_sandbox_image takes whatever ai-sandbox:* image exists).
# Normal, uninstrumented boots are covered by container_spec.sh and the other
# firewall specs, which go through the launcher and the rebuilt image.
Describe 'firewall boot window: the egress firewall is never open once the sidecar starts' integration
  work_dir="${TMPDIR:-/tmp}/$(unique_instance_name fw-boot-window)"
  net_name="$(unique_instance_name fw-boot-window-net)"
  hold_container="$(unique_instance_name fw-boot-hold)"
  hold_sidecar="$(unique_instance_name fw-boot-hold-sidecar)"
  states_container="$(unique_instance_name fw-boot-states)"
  # Any address works: the docker capability's rule only needs DOCKER_HOST's
  # host part to resolve, which --add-host makes deterministic.
  fake_proxy_ip='192.0.2.10'
  # Resolvable, multi-address host used both as the blocked probe target and
  # as an --allow-egress hostname (its rules prove DNS worked under the
  # baseline).
  probe_host='example.com'

  resolve_ai_sandbox_image() {
    local img
    img="$(docker images --filter 'reference=ai-sandbox:*' --format '{{.Repository}}:{{.Tag}}' | head -n1)"
    if [ -z "${img}" ]; then
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1 ./bin/ai-sandbox.sh build --quiet >/dev/null 2>&1 || return 1
      img="$(docker images --filter 'reference=ai-sandbox:*' --format '{{.Repository}}:{{.Tag}}' | head -n1)"
    fi
    [ -n "${img}" ] || return 1
    printf '%s\n' "${img}"
  }

  image() { cat "${work_dir}/image"; }

  # Shared setup: resolve the image, create the network, and stage the
  # working tree's firewall scripts (made executable -- the repo does not
  # track init-firewall.sh as executable; the Dockerfile chmods it) plus the
  # state shim under the names it intercepts.
  prepare() {
    mkdir -p "${work_dir}/scripts" "${work_dir}/shim" || return 1
    resolve_ai_sandbox_image > "${work_dir}/image" || return 1
    docker network create "${net_name}" >/dev/null || return 1
    cp docker/init-firewall.sh docker/init-firewall-sidecar.sh "${work_dir}/scripts/" || return 1
    chmod 755 "${work_dir}/scripts/"*.sh || return 1
    local name
    for name in iptables ip6tables iptables-restore ip6tables-restore; do
      cp test/integration/support/firewall-state-shim.sh "${work_dir}/shim/${name}" || return 1
      chmod 755 "${work_dir}/shim/${name}" || return 1
    done
  }
  cleanup() {
    docker rm -f "${hold_sidecar}" "${hold_container}" "${states_container}" >/dev/null 2>&1 || true
    docker network rm "${net_name}" >/dev/null 2>&1 || true
    rm -rf "${work_dir}"
  }

  # The ai-sandbox image as the namespace owner, with no sidecar of its own.
  # Its 03-init-firewall waits (long timeout) for a marker that never comes,
  # so it stays up and `docker exec`-able for the whole spec -- exactly the
  # boot-time state a raw `docker exec` would race.
  start_namespace_owner() {
    docker rm -f "$1" >/dev/null 2>&1 || true
    docker run -d --name "$1" --network "${net_name}" \
      --dns 8.8.8.8 --dns 8.8.4.4 \
      --add-host host.docker.internal:host-gateway \
      --add-host "docker-socket-proxy:${fake_proxy_ip}" \
      -e AI_SANDBOX_FIREWALL_WAIT_TIMEOUT=900 \
      "$(image)" >/dev/null
  }

  # Dump one family's filter table from the namespace (the ai-sandbox
  # container itself holds no CAP_NET_ADMIN, so inspect from a throwaway
  # container that joins its namespace -- allow_egress_spec.sh's technique).
  # Header/footer comment lines carry timestamps and are dropped.
  dump_filter() { # $1 container, $2 iptables-save|ip6tables-save
    docker run --rm --network "container:$1" --cap-add NET_ADMIN --user root \
      --entrypoint "$2" "$(image)" -t filter 2>/dev/null | grep -v '^#'
  }

  # `docker run` arguments (one per line) for a sidecar joined to $1's
  # namespace. $2: host marker dir. $3: host state-log dir, or empty for an
  # uninstrumented run. The env is a representative compose invocation that
  # exercises every rule family, including both sub-chains.
  sidecar_args() { # $1 container, $2 marker dir, $3 log dir
    printf '%s\n' --network "container:$1" --cap-add NET_ADMIN --user root \
      -v "${work_dir}/scripts/init-firewall.sh:/usr/local/bin/init-firewall.sh:ro" \
      -v "${work_dir}/scripts/init-firewall-sidecar.sh:/usr/local/bin/init-firewall-sidecar.sh:ro" \
      -v "$2:/var/lib/ai-sandbox-firewall" \
      -e AI_SANDBOX_FIREWALL_MARKER_DIR=/var/lib/ai-sandbox-firewall \
      -e 'AI_SANDBOX_CAPABILITIES=web-search host-access lan-access' \
      -e 'AI_SANDBOX_HOST_LISTEN_PORTS=8080 5432' \
      -e 'AI_SANDBOX_LAN_CIDR=192.168.1.0/24' \
      -e "AI_SANDBOX_ALLOW_EGRESS=${probe_host}:443|1.1.1.1:443|192.0.2.0/24:8443" \
      -e 'AI_SANDBOX_NETWORK_ALLOW=example.org|10.20.0.0/16' \
      -e 'AI_SANDBOX_MARKETPLACES=https://example.net/marketplace|file:///opt/local-marketplace' \
      -e 'DOCKER_HOST=tcp://docker-socket-proxy:2375'
    if [ -n "$3" ]; then
      printf '%s\n' -v "${work_dir}/shim:/opt/fw-state-shim:ro" -v "$3:/fw-state-log" \
        -e FW_STATE_LOG_DIR=/fw-state-log \
        -e PATH=/opt/fw-state-shim:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    fi
  }

  # Reachable OUTPUT rules of one `*-save` snapshot: OUTPUT's own `-A` lines
  # plus the `-A` lines of every user chain OUTPUT jumps to.
  reachable_rules() { # $1 snapshot file
    local line target
    while IFS= read -r line; do
      printf '%s\n' "${line}"
      case "${line}" in
        *' -j '*)
          target="${line##* -j }"
          target="${target%% *}"
          case "${target}" in
            ACCEPT|DROP|RETURN|REJECT|LOG) ;;
            *) grep -- "^-A ${target} " "$1" ;;
          esac
          ;;
      esac
    done < <(grep '^-A OUTPUT ' "$1")
  }

  # Succeeds when snapshot $1 is closed with respect to allowed-rule file $2;
  # otherwise prints why.
  snapshot_is_closed() { # $1 snapshot, $2 allowed rules
    local policy line target sub
    policy="$(sed -n 's/^:OUTPUT \([A-Z]*\) .*/\1/p' "$1")"
    if [ -z "${policy}" ]; then
      echo "no filter OUTPUT chain at all (kernel default: accept everything)"
      return 1
    fi
    while IFS= read -r line; do
      case "${line}" in
        '-A OUTPUT -j DROP') return 0 ;;
        *' -j LOG '*|*' -j LOG') continue ;;  # non-terminating
      esac
      if ! grep -Fxq -- "${line}" "$2"; then
        echo "OUTPUT rule outside the baseline/allow-list before the catch-all: ${line}"
        return 1
      fi
      target="${line##* -j }"
      target="${target%% *}"
      case "${target}" in
        ACCEPT|DROP|RETURN|REJECT) ;;
        *)
          while IFS= read -r sub; do
            if ! grep -Fxq -- "${sub}" "$2"; then
              echo "rule in jumped-to chain ${target} outside the allow-list: ${sub}"
              return 1
            fi
          done < <(grep -- "^-A ${target} " "$1")
          ;;
      esac
    done < <(grep '^-A OUTPUT ' "$1")
    [ "${policy}" = 'DROP' ] && return 0
    echo "OUTPUT has no unconditional DROP and its policy is ${policy}"
    return 1
  }

  # Check every snapshot of one family ($2: v4|v6) in state-log dir $1. On a
  # first boot, leading snapshots still identical to the (open) pre-run state
  # ($3) are skipped: until the sidecar first changes that family, the
  # namespace is in the state it started in -- the unavoidable W1 residual,
  # measured separately. Allowed rules: the reachable rules of the pre-run state and
  # of the final state -- the baseline is required to be a subset of the
  # latter, and a re-run may legitimately serve either full ruleset. Fails if
  # nothing was recorded, so a broken shim can't pass vacuously.
  all_states_closed() { # $1 log dir, $2 v4|v6, $3 pre-run snapshot
    local allowed snap final changed=0 count=0 bad=0 why
    final="$(find "$1" -name "[0-9]*.$2" | sort | tail -n1)"
    [ -n "${final}" ] || { echo "no snapshots recorded in $1"; return 1; }
    allowed="$1/allowed.$2"
    { reachable_rules "$3"; reachable_rules "${final}"; } | sort -u > "${allowed}"
    # A closed pre-run state (a re-run) means there is no W1 prefix to skip.
    snapshot_is_closed "$3" "${allowed}" >/dev/null && changed=1
    for snap in $(find "$1" -name "[0-9]*.$2" | sort); do
      grep -v '^#' "${snap}" > "${snap}.clean"
      if [ "${changed}" -eq 0 ] && cmp -s "${snap}.clean" "$3"; then
        continue
      fi
      changed=1
      count=$((count + 1))
      if ! why="$(snapshot_is_closed "${snap}.clean" "${allowed}")"; then
        echo "OPEN after '$(cat "${snap%.*}.cmd")': ${why}"
        bad=1
      fi
    done
    [ "${count}" -gt 0 ] || { echo "no $2 state change recorded"; return 1; }
    [ "${bad}" -eq 0 ] && echo "all ${count} recorded $2 states closed"
    return "${bad}"
  }

  # True if any recorded v4 state after the first change is baseline-only,
  # i.e. lacks the full ruleset's catch-all -- a live session would have lost
  # its allow-list (Requirement 3).
  every_state_keeps_full_ruleset() { # $1 log dir
    local snap
    for snap in $(find "$1" -name "[0-9]*.v4" | sort); do
      if ! grep -qF -- '--log-prefix "ai-sandbox-egress-DROP: "' "${snap}"; then
        echo "state after '$(cat "${snap%.*}.cmd")' does not carry the full ruleset"
        return 1
      fi
    done
    echo "every recorded state carries the full ruleset"
  }

  Describe 'W2 hold point: sidecar pinned in its token wait'
    start_held_sidecar() {
      prepare || return 1
      start_namespace_owner "${hold_container}" || return 1
      mkdir -p "${work_dir}/hold-marker" || return 1
      # No token is ever written into this marker dir, so the sidecar sits in
      # its token wait for up to AI_SANDBOX_FIREWALL_TOKEN_WAIT_TIMEOUT.
      local args=()
      while IFS= read -r a; do args+=("${a}"); done < <(sidecar_args "${hold_container}" "${work_dir}/hold-marker" '')
      docker run -d --name "${hold_sidecar}" "${args[@]}" \
        -e AI_SANDBOX_FIREWALL_TOKEN_WAIT_TIMEOUT=300 \
        --entrypoint /usr/local/bin/init-firewall-sidecar.sh "$(image)" >/dev/null || return 1
      # Wait (bounded) for the sidecar to close the namespace. Returns 0 even
      # on timeout so the examples assert the state actually observed.
      local tries=0
      while [ "${tries}" -lt 40 ]; do
        tries=$((tries + 1))
        dump_filter "${hold_container}" iptables-save | grep -qx -- '-A OUTPUT -j DROP' && return 0
        sleep 0.5
      done
      return 0
    }
    BeforeAll 'start_held_sidecar'
    AfterAll 'cleanup'

    It 'has the sidecar still waiting (the hold point is real)'
      When call docker inspect -f '{{.State.Running}}' "${hold_sidecar}"
      The output should eq 'true'
    End

    It 'blocks egress from a raw docker exec while the sidecar waits'
      When call docker exec "${hold_container}" curl -sS --max-time 5 -o /dev/null "https://${probe_host}"
      The status should be failure
      The stderr should be present
    End

    It 'still resolves DNS through the embedded resolver under the baseline'
      When call docker exec "${hold_container}" getent ahostsv4 "${probe_host}"
      The status should be success
      The output should include 'STREAM'
    End

    It 'does not let the baseline pass for the full ruleset (no completion marker, no final LOG prefix)'
      baseline_is_not_full() {
        [ ! -e "${work_dir}/hold-marker/applied" ] || return 1
        dump_filter "${hold_container}" iptables-save | grep -q 'ai-sandbox-egress-DROP' && return 1
        dump_filter "${hold_container}" ip6tables-save | grep -q 'ai-sandbox-egress-ipv6-DROP' && return 1
        return 0
      }
      When call baseline_is_not_full
      The status should be success
    End
  End

  Describe 'every intermediate state is closed (W3 first boot, W4 re-run)'
    run_instrumented_sidecar() { # $1 run label
      local log="${work_dir}/$1-log" marker="${work_dir}/$1-marker" args=()
      mkdir -p "${log}" "${marker}" || return 1
      echo "token-$1" > "${marker}/expected-token"
      dump_filter "${states_container}" iptables-save > "${work_dir}/$1-pre.v4"
      dump_filter "${states_container}" ip6tables-save > "${work_dir}/$1-pre.v6"
      while IFS= read -r a; do args+=("${a}"); done < <(sidecar_args "${states_container}" "${marker}" "${log}")
      docker run --rm "${args[@]}" --entrypoint /usr/local/bin/init-firewall-sidecar.sh "$(image)" \
        > "${work_dir}/$1-sidecar.out" 2>&1
      echo "$?" > "${work_dir}/$1-sidecar.rc"
    }
    run_both() {
      prepare || return 1
      start_namespace_owner "${states_container}" || return 1
      run_instrumented_sidecar first-boot
      run_instrumented_sidecar rerun
    }
    BeforeAll 'run_both'
    AfterAll 'cleanup'

    It 'first boot: the sidecar succeeds and writes its marker'
      When call cat "${work_dir}/first-boot-sidecar.rc" "${work_dir}/first-boot-marker/applied"
      The line 1 of output should eq '0'
      The line 2 of output should eq 'token-first-boot'
      The status should be success
    End

    It 'first boot: every IPv4 state after the first change is closed'
      When call all_states_closed "${work_dir}/first-boot-log" v4 "${work_dir}/first-boot-pre.v4"
      The status should be success
      The output should include 'states closed'
    End

    It 'first boot: every IPv6 state after the first change is closed'
      When call all_states_closed "${work_dir}/first-boot-log" v6 "${work_dir}/first-boot-pre.v6"
      The status should be success
      The output should include 'states closed'
    End

    # The --allow-egress hostname's resolved address(es) landed as ACCEPT
    # rules in the final state of run $1 -- proof the lookups worked while
    # the namespace was closed (under the baseline on a first boot, under the
    # previous full ruleset on a re-run). Compared against the namespace's own
    # answer, as allow_egress_spec.sh does, so round-robin DNS can't flake it.
    hostname_rule_landed() { # $1 run label
      local final ip
      final="$(find "${work_dir}/$1-log" -name '[0-9]*.v4' | sort | tail -n1)"
      [ -n "${final}" ] || return 1
      while IFS= read -r ip; do
        [ -n "${ip}" ] || continue
        grep -q -- "^-A OUTPUT -d ${ip}/32 .*--dport 443 .*-j ACCEPT" "${final}" && return 0
      done < <(docker exec "${states_container}" getent ahostsv4 "${probe_host}" | awk '{print $1}' | sort -u)
      return 1
    }

    It 'first boot: hostname rules resolved under the baseline (DNS bootstrap works)'
      When call hostname_rule_landed first-boot
      The status should be success
    End

    It 're-run (W4): the sidecar succeeds and writes its marker'
      When call cat "${work_dir}/rerun-sidecar.rc" "${work_dir}/rerun-marker/applied"
      The line 1 of output should eq '0'
      The line 2 of output should eq 'token-rerun'
      The status should be success
    End

    It 're-run (W4): every IPv4 state is closed'
      When call all_states_closed "${work_dir}/rerun-log" v4 "${work_dir}/rerun-pre.v4"
      The status should be success
      The output should include 'states closed'
    End

    It 're-run (W4): every IPv6 state is closed'
      When call all_states_closed "${work_dir}/rerun-log" v6 "${work_dir}/rerun-pre.v6"
      The status should be success
      The output should include 'states closed'
    End

    It 're-run (W4): hostname rules resolved again during the re-run'
      When call hostname_rule_landed rerun
      The status should be success
    End

    It 're-run (W4): never drops a live session back to baseline-only'
      When call every_state_keeps_full_ruleset "${work_dir}/rerun-log"
      The status should be success
      The output should include 'every recorded state carries the full ruleset'
    End
  End
End
