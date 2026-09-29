# shellcheck shell=bash
# shellcheck disable=SC2155 # short-lived locals; split decl/assign is noisy here

STATUS_JSON=${STATUS_JSON:-false}
STATUS_TEST_CHECK=${STATUS_TEST_CHECK:-false}

# Map docker container state → one of: stopped | starting | running | stopping
function _status_container_state() {
    local raw
    raw="$(docker inspect -f '{{.State.Status}}' "$(sandbox_container_name)" 2>/dev/null || true)"
    case "${raw}" in
        running) echo "running" ;;
        restarting) echo "starting" ;;
        removing) echo "stopping" ;;
        *) echo "stopped" ;;
    esac
}

# Return 0 if any file under docker/ is newer than the image's Created time.
function _image_is_stale() {
    local img="$1" created tmp newer
    created="$(docker image inspect --format='{{.Created}}' "${img}" 2>/dev/null)" || return 0
    tmp="$(mktemp)"
    if ! touch -d "${created}" "${tmp}" 2>/dev/null; then
        rm -f "${tmp}"; return 0
    fi
    newer="$(find "${PROJECT_ROOT}/docker" -type f -newer "${tmp}" -print -quit 2>/dev/null)"
    rm -f "${tmp}"
    [ -n "${newer}" ]
}

# Decode the ai.sandbox.config label (base64 -> JSON) for the current
# sandbox's container, matching the read pattern restore_saved_config() (see
# src/utils.sh) uses for the same label. `docker inspect` works on stopped
# containers too, so this works regardless of container state, not just
# running. Prints the decoded JSON on stdout; prints nothing (and returns 0)
# when the label is absent, empty, or not valid JSON -- no container, a
# label-less/pre-existing container, and a corrupt label are all treated the
# same: the Configuration section is simply omitted, not an error.
function _status_gather_config() {
    local ctr_name label_b64 config_json max_config_b64_len
    ctr_name="$(sandbox_container_name)"
    label_b64="$(docker inspect --format='{{index .Config.Labels "ai.sandbox.config"}}' "${ctr_name}" 2>/dev/null || true)"
    [ -n "${label_b64}" ] || return 0

    # Defense-in-depth size bound (followup qVbA), mirroring
    # restore_saved_config() in src/utils.sh: 16KB is generously larger than
    # any real config record could ever be. An oversized value is treated the
    # same as an absent label (nothing to display) rather than erroring.
    max_config_b64_len=16384
    [ "${#label_b64}" -le "${max_config_b64_len}" ] || return 0

    config_json="$(printf '%s' "${label_b64}" | base64 -d 2>/dev/null || true)"
    [ -n "${config_json}" ] || return 0

    # Validate it decodes to actual JSON before treating it as present, so a
    # corrupt/malformed label degrades to "no config section" rather than
    # propagating garbage to the caller.
    printf '%s' "${config_json}" | jq -e . >/dev/null 2>&1 || return 0

    printf '%s' "${config_json}"
}

# Read the host-access resolution-failure marker (phase-01/004-host-access-
# visibility) via `docker exec`, host-side, when the container is running.
# `docker/init-firewall.sh`'s host-access `else` branch writes
# host-access-unresolved onto the shared firewall-handshake volume,
# best-effort, whenever the host-access capability is active but
# `getent ahostsv4 host.docker.internal` returned no IPv4 -- and removes it on
# its own success path -- so the marker's mere presence is an accurate
# current-lifecycle signal, not a leftover. A plain `docker exec` (not routed
# through the container's own network stack) is unaffected by the egress
# firewall that same script builds, so this read works even when host-access
# itself is the very capability that failed to resolve. Same
# AI_SANDBOX_FIREWALL_MARKER_DIR default as docker/init-firewall.sh,
# docker/init-firewall-sidecar.sh, and
# docker/rootfs/etc/cont-init.d/03-init-firewall. `-u root`: the marker
# directory is chmod 700, root-owned (init-firewall-sidecar.sh, security-005)
# -- only root-run processes can even traverse it -- but this container's own
# default exec user is the non-root ${HOST_USER} (docker/Dockerfile.base's
# final `USER`), so a plain `docker exec` would hit EACCES on the directory
# traversal alone and silently look identical to "no marker" without this
# override. Prints the marker's raw content on stdout when present; prints
# nothing (and returns 0) when the container isn't running, host-access
# wasn't active, or resolution succeeded -- all three collapse to "no warning
# to show", not an error.
# Read the ai.sandbox.mounts label (phase-07/004): the declared, composed
# mount set from the active profiles' `mounts:` fields (see
# docs/ai-sandbox-profiles-spec.md's "Container identity: the
# ai.sandbox.mounts label" section) -- the same '|'-joined `src:dst:mode`
# encoding AI_SANDBOX_MOUNTS carries. Works whether the container is running
# or merely created (label lives on the container, not a live process), same
# as _status_gather_config() above. Prints the raw label value (possibly
# empty) on stdout; the caller decides whether an empty value means "no
# section" or "no mounts declared".
#
# Retained purely as the pre-existing-container fallback for
# _render_status_human()/_render_status_json() below (followup fism): the
# label is container-identity-only (Requirement 1) and no longer drives the
# primary Mounts display, which now reads the effective/dropped state
# _status_gather_mounts_state() (below) persists instead -- the label alone
# cannot distinguish "declared but dropped" from "declared and bound".
function _status_gather_mounts() {
    local ctr_name
    ctr_name="$(sandbox_container_name)"
    docker inspect --format='{{index .Config.Labels "ai.sandbox.mounts"}}' "${ctr_name}" 2>/dev/null || true
}

# Read the per-instance mounts-state file _vo_write_mounts_state()
# (src/volume-override.sh) persists at container-create time (followup
# fism): the effective (post-precedence, post-skip) mount set actually bound
# into the container, plus every mount dropped at either the profile layer
# (bin/profile-installer.js) or the emission layer
# (generate_volume_override()), with a reason and (for a collision) the
# winner -- see docs/ai-sandbox-profiles-spec.md's "Persisted mounts state
# for `detail`" section for the full shape.
#
# Deliberately a plain file read, not a fresh generate_volume_override()
# call: this invocation's own host state (volume-maps, installed plugin
# dot-dirs, marketplace paths) can differ from what was actually bound when
# the container was created, and re-deriving it here would silently render
# the wrong thing as if it were authoritative. See
# _vo_write_mounts_state()'s own comment for the full rationale.
#
# Gated on the container actually existing (works whether running or merely
# created, same as _status_gather_mounts() above) so a leftover file from a
# deleted, same-named instance is never rendered for a container that no
# longer exists -- this per-instance cache file is not itself cleaned up on
# delete, matching this codebase's existing convention for
# ${GENERATED_COMPOSE} and its per-instance cache-dir siblings. Prints the
# raw JSON on stdout when present and well-formed; prints nothing (and
# returns 0) when there is no container, no file, an empty file, or invalid
# JSON -- all of which the caller treats as "fall back to the label, or omit
# the section entirely".
function _status_gather_mounts_state() {
    local ctr_name state_file content
    ctr_name="$(sandbox_container_name)"
    docker inspect "${ctr_name}" >/dev/null 2>&1 || return 0
    state_file="${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/mounts-state.json"
    [ -f "${state_file}" ] || return 0
    content="$(cat "${state_file}" 2>/dev/null || true)"
    [ -n "${content}" ] || return 0
    printf '%s' "${content}" | jq -e . >/dev/null 2>&1 || return 0
    printf '%s' "${content}"
}

function _status_gather_host_access() {
    local state="$1" ctr_name marker_dir
    [ "${state}" = "running" ] || return 0
    ctr_name="$(sandbox_container_name)"
    marker_dir="${AI_SANDBOX_FIREWALL_MARKER_DIR:-/var/lib/ai-sandbox-firewall}"
    docker exec -u root "${ctr_name}" cat "${marker_dir}/host-access-unresolved" 2>/dev/null || true
}

# Emit tab-separated rows describing each built ai-sandbox image:
#   tag<TAB>created<TAB>chromium<TAB>docker<TAB>stale
# Empty output means no built images.
function _status_gather_images() {
    local tag id created chromium docker_en stale
    while IFS=$'\t' read -r tag id created; do
        [ -z "${tag}" ] && continue
        chromium="$(docker inspect --format='{{index .Config.Labels "ai.sandbox.chromium-enabled"}}' "${id}" 2>/dev/null || echo '')"
        docker_en="$(docker inspect --format='{{index .Config.Labels "ai.sandbox.docker-enabled"}}' "${id}" 2>/dev/null || echo '')"
        if _image_is_stale "${id}"; then stale=true; else stale=false; fi
        printf '%s\t%s\t%s\t%s\t%s\n' \
            "${tag}" "${created}" "${chromium:-unknown}" "${docker_en:-unknown}" "${stale}"
    # 'ai-sandbox' here is the image name prefix, not the container name.
    # All sandbox images are tagged ai-sandbox:<variant>, so this query is
    # intentionally left as the literal prefix rather than using sandbox_container_name().
    done < <(docker images ai-sandbox --format '{{.Repository}}:{{.Tag}}	{{.ID}}	{{.CreatedAt}}' 2>/dev/null)
}

# Render the decoded ai.sandbox.config JSON as a "Configuration:" section,
# preferring YAML (via the Python kislyuk/yq wrapper's `yq -y .` -- NOT
# mikefarah/yq's `yq eval` syntax, an incompatible tool sharing the same
# binary name) for readability, and falling back to pretty-printed JSON via
# `jq .` with no error when yq is absent or the wrong variant. Mirrors
# src/xquartz.sh's pattern of degrading gracefully when an optional host tool
# is unavailable. $1 -- decoded config JSON; caller only invokes this when
# non-empty, so no section is emitted (not even a placeholder) when the label
# is absent.
function _render_config_section() {
    local config_json="$1" rendered

    echo
    echo "Configuration:"
    if command -v yq >/dev/null 2>&1 \
        && rendered="$(printf '%s' "${config_json}" | yq -y . 2>/dev/null)" \
        && [ -n "${rendered}" ]; then
        : # rendered as YAML above
    else
        rendered="$(printf '%s' "${config_json}" | jq .)"
    fi
    while IFS= read -r line; do
        echo "  ${line}"
    done <<< "${rendered}"
}

function _render_status_human() {
    local state="$1" images="$2" conflicts_claude="$3" conflicts_workers="$4" config_json="$5" host_access_marker="$6" mounts_label="$7" mounts_state_json="$8"

    echo "Container: ${state}"
    echo

    if [ -z "${images}" ]; then
        echo "Images: none"
    else
        echo "Images:"
        local tag created chromium docker_en stale fresh
        while IFS=$'\t' read -r tag created chromium docker_en stale; do
            [ "${stale}" = "true" ] && fresh="stale" || fresh="up-to-date"
            echo "  ${tag}"
            echo "    built:    ${created}"
            echo "    chromium: ${chromium}"
            echo "    docker:   ${docker_en}"
            echo "    status:   ${fresh}"
        done <<< "${images}"
    fi

    if [ "${state}" = "stopped" ]; then
        echo
        if [ -z "${conflicts_claude}" ] && [ -z "${conflicts_workers}" ]; then
            echo "Runnable: yes"
        else
            echo "Runnable: no — blocking host processes:"
            [ -n "${conflicts_claude}" ] && {
                echo "  claude processes:"
                while IFS= read -r line; do
                    [ -n "${line}" ] && echo "    ${line}"
                done <<< "${conflicts_claude}"
            }
            [ -n "${conflicts_workers}" ] && {
                echo "  plugin worker processes:"
                while IFS= read -r line; do
                    [ -n "${line}" ] && echo "    ${line}"
                done <<< "${conflicts_workers}"
            }
        fi
    fi

    # Omit the Warnings section entirely (not an error, no placeholder) when
    # there is no marker -- covers "not running", "host-access inactive", and
    # "resolved fine" alike (see _status_gather_host_access()).
    if [ -n "${host_access_marker}" ]; then
        echo
        echo "Warnings:"
        echo "  host-access: host.docker.internal did not resolve to an IPv4 address; no host ports allow-listed"
    fi

    # Omit the Configuration section entirely (not an error, no placeholder)
    # when the label is absent -- expected for any container with no
    # ai.sandbox.config label. Uses an if/fi (not `[ ... ] && ...`) so the
    # function's own exit status stays 0 when the label is absent, rather
    # than leaking the false test result as this function's (and do_status's)
    # return code.
    if [ -n "${config_json}" ]; then
        _render_config_section "${config_json}"
    fi

    # Mounts / Dropped mounts (followup fism). Three cases:
    #   1. mounts_state_json present -- the normal, post-this-feature case:
    #      render the real effective (post-precedence, post-skip) set as
    #      "Mounts:", and every dropped entry (either layer) as a separate
    #      "Dropped mounts:" section, omitting each independently when
    #      empty -- a configured mount is never silently hidden from the
    #      operator in either direction (task doc Purpose and scope).
    #   2. mounts_state_json absent but mounts_label present -- a container
    #      created before this feature existed (no mounts-state.json was
    #      ever written for it): fall back to the pre-existing declared-set
    #      listing, with a one-line note that the effective/dropped
    #      breakdown is unavailable, rather than erroring or fabricating it.
    #   3. Neither present -- no container, or no mounts of any kind:
    #      nothing is printed, exactly as before this feature.
    if [ -n "${mounts_state_json}" ]; then
        # Rows extracted once per section (followup F81L: was four jq spawns
        # over the same in-memory JSON -- two `... | length` gating calls
        # plus these two `-r` row-extraction calls -- now two). The gating
        # booleans below are derived from whether the already-extracted TSV
        # is non-empty, rather than a separate `jq '... | length'` spawn.
        local _eff_rows _drop_rows
        _eff_rows="$(printf '%s' "${mounts_state_json}" \
            | jq -r '.effective[] | [.src, .dst, (.read_only | tostring), .source] | @tsv')"
        _drop_rows="$(printf '%s' "${mounts_state_json}" \
            | jq -r '.dropped[] | [.src, .dst, (.read_only | tostring), .source, .reason, (.winner.source // ""), (.winner.src // "")] | @tsv')"

        if [ -n "${_eff_rows}" ]; then
            echo
            echo "Mounts:"
            local _m_src _m_dst _m_ro _m_source _m_mode
            while IFS=$'\t' read -r _m_src _m_dst _m_ro _m_source; do
                [ -z "${_m_src}" ] && continue
                [ "${_m_ro}" = "true" ] && _m_mode=ro || _m_mode=rw
                echo "  ${_m_src} -> ${_m_dst} (${_m_mode}) [${_m_source}]"
            done <<< "${_eff_rows}"
        fi

        if [ -n "${_drop_rows}" ]; then
            echo
            echo "Dropped mounts:"
            local _d_src _d_dst _d_ro _d_source _d_reason _d_wsource _d_wsrc _d_mode _d_line
            while IFS=$'\t' read -r _d_src _d_dst _d_ro _d_source _d_reason _d_wsource _d_wsrc; do
                [ -z "${_d_src}" ] && continue
                [ "${_d_ro}" = "true" ] && _d_mode=ro || _d_mode=rw
                _d_line="  ${_d_src} -> ${_d_dst} (${_d_mode}) [${_d_source}]: ${_d_reason}"
                if [ -n "${_d_wsrc}" ]; then
                    _d_line="${_d_line} (kept ${_d_wsource} '${_d_wsrc}')"
                fi
                echo "${_d_line}"
            done <<< "${_drop_rows}"
        fi
    elif [ -n "${mounts_label}" ]; then
        echo
        echo "Mounts:"
        echo "  (effective and dropped mount details are unavailable for this container -- it predates this feature; showing the declared mount set)"
        local _mounts_entries _mounts_entry _m_src _m_dst _m_mode
        IFS='|' read -ra _mounts_entries <<< "${mounts_label}"
        for _mounts_entry in "${_mounts_entries[@]}"; do
            [ -z "${_mounts_entry}" ] && continue
            IFS=':' read -r _m_src _m_dst _m_mode <<< "${_mounts_entry}"
            echo "  ${_m_src} -> ${_m_dst} (${_m_mode})"
        done
    fi
}

function _render_status_json() {
    local state="$1" images="$2" conflicts_claude="$3" conflicts_workers="$4" config_json="$5" host_access_marker="$6" mounts_label="$7" mounts_state_json="$8"

    local images_json='[]'
    if [ -n "${images}" ]; then
        images_json=$(while IFS=$'\t' read -r tag created chromium docker_en stale; do
            [ -z "${tag}" ] && continue
            jq -n \
                --arg tag "${tag}" \
                --arg built "${created}" \
                --arg chromium "${chromium}" \
                --arg docker "${docker_en}" \
                --argjson stale "${stale}" \
                '{tag:$tag, built:$built, chromium:$chromium, docker:$docker, stale:$stale}'
        done <<< "${images}" | jq -s '.')
    fi

    local blockers_json='[]'
    local combined
    combined="$(printf '%s\n%s\n' "${conflicts_claude}" "${conflicts_workers}" | grep -v '^$' || true)"
    if [ -n "${combined}" ]; then
        blockers_json=$(while IFS= read -r line; do
            [ -z "${line}" ] && continue
            local pid="${line%% *}" cmd="${line#* }"
            jq -n --argjson pid "${pid}" --arg cmd "${cmd}" '{pid:$pid, cmd:$cmd}'
        done <<< "${combined}" | jq -s '.')
    fi

    local runnable='null'
    if [ "${state}" = "stopped" ]; then
        [ -z "${combined}" ] && runnable=true || runnable=false
    fi

    # config_json is already-decoded JSON (no yq needed since the target
    # format is JSON); null when the ai.sandbox.config label is absent.
    local config_arg='null'
    [ -n "${config_json}" ] && config_arg="${config_json}"

    # {resolved:true} when there is no host-access-unresolved marker to
    # report -- covers "not running", "host-access inactive", and "resolved
    # fine" alike, none of which are distinguishable from this field alone
    # and none of which need to be: there's simply nothing to flag, so
    # `resolved` reads unambiguously true for an automated consumer rather
    # than requiring it to special-case a null/absent field the way `config`
    # above does. {resolved:false, reason:...} only when
    # docker/init-firewall.sh's host-access fail-soft path actually wrote the
    # marker (see _status_gather_host_access()).
    local host_access_arg
    if [ -n "${host_access_marker}" ]; then
        host_access_arg=$(jq -n --arg reason "${host_access_marker}" '{resolved:false, reason:$reason}')
    else
        host_access_arg='{"resolved":true}'
    fi

    # mounts_json / dropped_mounts_json (followup fism): the *effective*
    # array (post-precedence, post-skip, each entry annotated with `source`)
    # and every dropped mount (either layer), both read straight from
    # mounts_state_json -- `_status_gather_mounts_state()`'s own JSON shape
    # already matches this key's documented shape 1:1
    # (docs/architecture.md, "Status as both human and machine interface").
    # Both keys are always present, `[]` when empty, so an existing consumer
    # reading `mounts[].src/dst/read_only` keeps working unchanged.
    #
    # Falls back to the pre-existing label-derived {src, dst, read_only}
    # shape (with `source` explicitly `null`, since the label carries no
    # per-entry origin) only for a container that predates this feature --
    # `dropped_mounts` is `[]` in that case, since nothing about what was
    # dropped is recoverable for such a container.
    local mounts_json='[]'
    local dropped_mounts_json='[]'
    if [ -n "${mounts_state_json}" ]; then
        mounts_json="$(printf '%s' "${mounts_state_json}" | jq -c '.effective')"
        dropped_mounts_json="$(printf '%s' "${mounts_state_json}" | jq -c '.dropped')"
    elif [ -n "${mounts_label}" ]; then
        local _mounts_entries _entry _src _dst _mode
        IFS='|' read -ra _mounts_entries <<< "${mounts_label}"
        mounts_json=$(for _entry in "${_mounts_entries[@]}"; do
            [ -z "${_entry}" ] && continue
            IFS=':' read -r _src _dst _mode <<< "${_entry}"
            local _read_only=false
            [ "${_mode}" = "ro" ] && _read_only=true
            jq -n --arg src "${_src}" --arg dst "${_dst}" --argjson read_only "${_read_only}" \
                '{src:$src, dst:$dst, read_only:$read_only, source:null}'
        done | jq -s '.')
    fi

    jq -n \
        --arg state "${state}" \
        --argjson images "${images_json}" \
        --argjson runnable "${runnable}" \
        --argjson blockers "${blockers_json}" \
        --argjson config "${config_arg}" \
        --argjson host_access "${host_access_arg}" \
        --argjson mounts "${mounts_json}" \
        --argjson dropped_mounts "${dropped_mounts_json}" \
        '{container:{state:$state}, images:$images, runnable:$runnable, blockers:$blockers, config:$config, host_access:$host_access, mounts:$mounts, dropped_mounts:$dropped_mounts}'
}

# Main entry point for `ai-sandbox detail` (the CLI-facing command word; this
# file/function name is unchanged from when the word was called `status`).
function do_status() {
    local state images config_json host_access_marker mounts_label mounts_state_json
    state="$(_status_container_state)"
    images="$(_status_gather_images)"
    config_json="$(_status_gather_config)"
    host_access_marker="$(_status_gather_host_access "${state}")"
    mounts_label="$(_status_gather_mounts)"
    mounts_state_json="$(_status_gather_mounts_state)"

    # Populate _PLUGIN_CONFLICTS_* unless explicitly skipped.
    # --test-check evaluates the preflight refusal condition itself (which
    # gathers on demand), so it skips this display-oriented gather.
    if [ "${AI_SANDBOX_SKIP_PLUGIN_CHECK:-0}" = "1" ] || [ "${STATUS_TEST_CHECK}" = "true" ]; then
        _PLUGIN_CONFLICTS_CLAUDE=""
        _PLUGIN_CONFLICTS_WORKERS=""
    else
        gather_plugin_conflicts
    fi
    local c_claude="${_PLUGIN_CONFLICTS_CLAUDE:-}"
    local c_workers="${_PLUGIN_CONFLICTS_WORKERS:-}"

    if [ "${STATUS_TEST_CHECK}" = "true" ]; then
        # Whole-preflight bypass, same as check_plugin_safety.
        if [ "${AI_SANDBOX_SKIP_PLUGIN_CHECK:-0}" = "1" ]; then
            return 0
        fi
        # Mount-aware skip (phase-01/003): when this invocation's effective
        # $HOME is demonstrably not the live session's real home (see
        # home_differs_from_canonical_system_home() in src/utils.sh) *and*
        # EFFECTIVE_MODE resolves to mirror -- the only mode that ever mounts
        # host identity state -- there is no possible collision with the
        # live session's real ~/.claude/~/.claude-mem, so the host-process
        # check is skipped and this returns success unconditionally. Gated
        # on mirror for symmetry with check_plugin_safety()'s own
        # call site (src/index.sh), which only ever gates start/enter/up in
        # mirror mode -- static mode mounts nothing host-identity-related
        # regardless of $HOME, but that's a separate non-hazard, not a
        # reason to widen this skip beyond mirror. A bare `detail
        # --test-check` with no HOME override (EFFECTIVE_MODE default is
        # already mirror -- see src/index.sh) or genuine real-mirror-mode
        # usage falls through to the existing, unconditional check below,
        # unchanged.
        if [ "${EFFECTIVE_MODE:-mirror}" = "mirror" ] && home_differs_from_canonical_system_home; then
            return 0
        fi
        # Same refusal condition as the preflight (denied item + live writer).
        plugin_safety_would_refuse && return 1 || return 0
    fi

    if [ "${STATUS_JSON}" = "true" ]; then
        _render_status_json "${state}" "${images}" "${c_claude}" "${c_workers}" "${config_json}" "${host_access_marker}" "${mounts_label}" "${mounts_state_json}"
    else
        echo "Sandbox: ${SANDBOX_NAME}"
        _render_status_human "${state}" "${images}" "${c_claude}" "${c_workers}" "${config_json}" "${host_access_marker}" "${mounts_label}" "${mounts_state_json}"
    fi
}
