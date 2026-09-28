# shellcheck shell=bash

# Generate a docker compose override adding volume mounts for:
#   - each installed plugin whose ${HOME}/.<plugin-name> dir exists on host (dot-dir auto-mounts)
#   - each entry in ${HOME}/.config/ai-sandbox/volume-maps (see README)
#   - each profile-declared `mounts:` entry (AI_SANDBOX_MOUNTS, phase-07/001-002)
#   - each `file://` marketplace path (AI_SANDBOX_MARKETPLACES)
# and an `extra_hosts` block for each caller-supplied `--add-host` spec
# (CLI_ADD_HOST, populated by src/options.sh's `--add-host` parsing).
# Writes a valid override to $1 even when nothing additional needs mounting.
#
# The output path ($1) is set by index.sh as:
#   ${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/docker-compose.generated.yaml
# This scoping (per-instance subdirectory) was established in Phase 1 (index.sh).
# index.sh also runs `mkdir -p "$(dirname "${GENERATED_COMPOSE}")"` before calling
# this function, so the per-instance subdirectory always exists. No path logic
# needs to live here.
#
# CLI_ADD_HOST is a global array set by parse_options() (src/options.sh, always
# initialized to `()` even when no --add-host flags were given) and is visible
# here unmodified: this function runs in the same shell process/scope as
# index.sh, no subshell or export is involved. It is copied into a local
# below (nounset-safe, see that copy's own comment) rather than read
# directly, so this function also tolerates being called without
# parse_options() having run first (unit tests do this).
#
# extra_hosts merge semantics (empirically confirmed, load-bearing -- see
# phase-01 task 002): a second `-f` compose file's `extra_hosts` list APPENDS
# to the base file's list; it does not replace it. Confirmed two ways: (1)
# `docker compose -f docker-compose.yaml -f <override> config` shows both the
# base's `host.docker.internal:host-gateway` entry and the override's entries
# in the merged service; (2) starting a real container from the merged files
# and inspecting `/etc/hosts` inside it shows lines for both -- `docker
# compose ... config`'s displayed list order is not a reliable predictor of
# the actual /etc/hosts line order (observed to differ), but *presence* of
# both is consistent across both checks. This also holds when extra_hosts is
# written in mapping form (`name: ip`) instead of sequence form in either
# file: mapping form does not merge/override by key either, it still appends.
# Consequently this function emits *only* the caller-supplied entries below;
# the static `host.docker.internal:host-gateway` entry
# (docker/docker-compose.yaml) always survives unmodified from the base file
# and must not be re-emitted here.
#
# Duplicate-name caveat (historical -- now prevented at the source): a caller
# passing `--add-host host.docker.internal:<ip>` would have landed as a
# second /etc/hosts line for the same name as the base's static host-gateway
# mapping, with the effective precedence not reliably controlled by this
# override (observed /etc/hosts ordering did not match simple
# base-then-override file concatenation order) -- and, more seriously, could
# indeterminately retarget which IP the host-access capability's firewall
# rule opens, since docker/init-firewall.sh resolves that same name. This is
# now rejected outright at --add-host parse time
# (is_reserved_add_host_name(), src/utils.sh), so CLI_ADD_HOST can never
# contain an entry for this name by the time this function runs; this
# function does not re-check it.
#
# --- Four-source mount precedence and dedup (phase-07/003) -----------------
#
# docs/ai-sandbox-profiles-spec.md's "Declared mounts and mount-source
# precedence" section is the normative contract this block implements; the
# summary below exists only to orient a reader of this file.
#
# generate_volume_override() has four independent mount sources:
#   1. ${HOME}/.config/ai-sandbox/volume-maps (machine-local, user-owned)
#   2. profile-declared `mounts:` (AI_SANDBOX_MOUNTS, from profile-installer.js)
#   3. ~/.<plugin> dot-dir auto-mounts (derived from installed plugins)
#   4. `file://` marketplace auto-mounts (derived from AI_SANDBOX_MARKETPLACES)
#
# Precedence, highest to lowest, is exactly that order: volume-maps is the
# machine-local escape hatch and must always be able to override a shared
# profile's declared mount; a declared mount is explicit and outranks the two
# auto-derived sources; the dot-dir auto-mount outranks the marketplace
# auto-mount so that a `file://` marketplace living at exactly ~/.<plugin>
# resolves in favor of the read-write dot-dir mount, never silently
# downgrading to the marketplace's read-only one.
#
# This is implemented as "first claim wins": _vo_claim_mount() is called in
# the same precedence order the four blocks below appear in, and it drops
# any later call for a destination already claimed. Processing order is
# therefore also emission order (the spec: "the implementation processes
# sources in the order above and emits winners in that same order"), so this
# changes the previously-arbitrary line order of the generated override --
# nothing depends on it, since no two winners can now share a destination
# and Docker applies nested binds parent-before-child regardless of order.
#
# The dedup key is the normalized destination path (_vo_normalize_dst()),
# additionally passed through _vo_resolve_container_alias() (followup vZba)
# so that two mounts naming the same effective container path through one of
# the base image's own directory symlinks (e.g. `/var/run/myapp` and
# `/run/myapp`) collide too: duplicate separators collapsed, `.`/`..`
# resolved, trailing separator stripped except for `/`, then a fixed,
# base-image-specific alias table applied -- see _vo_resolve_container_alias()
# below for why this is a hardcoded table and not host-filesystem symlink
# resolution. A collision identical to the winner in source path and
# read-only mode is dropped silently (no information lost); a differing
# collision is dropped with a warning naming both sources so a silently
# discarded (or downgraded) mount -- the pre-existing defect this dedup rule
# fixes -- is never silent again. See "What a collision does today" in the
# spec doc for why this matters: Compose does not reject a same-destination
# collision at container create the way the Docker engine does -- it merges
# same-target `volumes:` entries before the container is created and the
# last one wins, silently (empirically confirmed against Compose v5.3.0).
#
# Bash 3.2 (this launcher's minimum target, see CLAUDE.md) has no
# associative arrays, so the "already claimed" set below is a handful of
# plain parallel arrays scanned linearly -- O(n^2) in the total mount count,
# which the spec calls out as a deliberate, bounded choice: only
# single-digit-to-low-double-digit entry counts ever reach this comparison.

# Normalizes an absolute (or relative) destination path for the mount dedup
# key: collapses duplicate '/' separators, resolves '.'/'..' segments, and
# strips a trailing separator except for the root itself. Does NOT resolve
# symlinks itself -- the destination is a container path, and resolving it
# against the *host* filesystem would be meaningless (docs/ai-sandbox-
# profiles-spec.md, "Deduplication"; this script's own host may not even
# share the container's directory layout, e.g. macOS's unrelated
# `/var` -> `/private/var` symlink). _vo_claim_mount() below additionally
# runs this function's output through _vo_resolve_container_alias() for the
# dedup key specifically, which is a fixed table of the *container* base
# image's own directory symlinks, not host-filesystem resolution (followup
# vZba) -- see that function's own comment. Bash-3.2-safe: no associative
# arrays, no negative array indices (`unset` targets a computed non-negative
# index instead).
function _vo_normalize_dst() {
    local path="$1"
    local abs=""
    [[ "${path}" == /* ]] && abs="/"
    local -a parts=()
    local part
    local IFS='/'
    # shellcheck disable=SC2206 # deliberate '/'-delimited word split to walk path segments
    local -a raw=(${path})
    for part in "${raw[@]+"${raw[@]}"}"; do
        case "${part}" in
            ''|'.')
                ;;
            '..')
                if [ "${#parts[@]}" -gt 0 ]; then
                    unset "parts[$((${#parts[@]} - 1))]"
                fi
                ;;
            *)
                parts+=("${part}")
                ;;
        esac
    done
    local joined=""
    for part in "${parts[@]+"${parts[@]}"}"; do
        joined="${joined}/${part}"
    done
    if [ -z "${joined}" ]; then
        joined="/"
    fi
    if [ -z "${abs}" ]; then
        joined="${joined#/}"
        [ -z "${joined}" ] && joined="."
    fi
    printf '%s' "${joined}"
}

# Resolves a normalized destination path through the container base image's
# own directory symlinks, for the mount-dedup key ONLY -- the emitted `dst`
# itself is never rewritten (see _vo_claim_mount()'s emission of the
# caller's original ${dst}, unchanged, below). Mirrors bin/profile-
# installer.js's CONTAINER_DIR_SYMLINKS table and resolveContainerAliases()
# algorithm exactly, and for the same reason that function gives: Linux
# mount(2) resolves a bind-mount target through symlinks in every path
# component, so a `dst` of `/var/run/myapp` actually lands at `/run/myapp`
# inside the container, identical to a second mount source that named
# `/run/myapp` directly -- and without this, those two would collide only by
# accident of spelling, not by the effective container path they name
# (followup vZba: previously the two would both be emitted and silently
# stack rather than being deduped with a warning).
#
# Deliberately a fixed table of the *container* base image's own aliases
# (docker/Dockerfile.base: FROM ubuntu:latest, standard Debian/Ubuntu
# base-files FHS layout) -- NOT a host-filesystem realpath/readlink: this
# script runs on the host (macOS-first, see CLAUDE.md) generating a compose
# override before the container (or even its filesystem) exists, so there is
# nothing on the host to resolve against, and the host's own unrelated
# symlinks (e.g. macOS's `/var` -> `/private/var`) would produce an actively
# wrong answer, not merely a missing one, if used instead. Audited against
# the built image the same way bin/profile-installer.js's table comment
# documents: `/var/run` -> `/run` and `/var/lock` -> `/run/lock` are the only
# base-files directory symlinks whose target could plausibly collide with
# another declared mount; the image's other directory symlinks (`/bin`,
# `/sbin`, `/lib` -> `/usr/*`) are not realistic mount-destination targets.
# Table kept flat (no entry's target sits under another entry's link), same
# constraint the JS-side table documents, so a single non-chaining pass
# (this case statement) is sufficient.
#
# $1 an already-_vo_normalize_dst()-normalized destination path
function _vo_resolve_container_alias() {
    local path="$1"
    case "${path}" in
        /var/run|/var/run/*) printf '%s' "/run${path#/var/run}" ;;
        /var/lock|/var/lock/*) printf '%s' "/run/lock${path#/var/lock}" ;;
        *) printf '%s' "${path}" ;;
    esac
}

# Claims a mount destination for the four-source dedup/precedence rule
# described above. Callers MUST invoke this in precedence order (highest
# first) -- precedence is expressed purely as "the first call for a given
# destination wins" -- and generate_volume_override() does so via the four
# source blocks in the order they appear in that function.
#
# Appends to the _VO_WIN_* arrays on a successful claim. These are plain
# globals rather than `local` to generate_volume_override(), and are reset by
# it at the start of every call: bash 3.2 has no nameref support, so a
# helper function can't hand an array back to its caller any other way (same
# rationale as term_forward_args()'s TERM_FORWARD_ARGS global, src/utils.sh).
#
# $1 src (already expanded/resolved by the caller's source block)
# $2 dst (already expanded/resolved by the caller's source block)
# $3 read-only flag, exactly "true" or "false"
# $4 a human-readable label naming the source, used only in the collision
#    warning below
function _vo_claim_mount() {
    local src="$1" dst="$2" ro="$3" label="$4"
    local dst_norm
    dst_norm="$(_vo_normalize_dst "${dst}")"
    dst_norm="$(_vo_resolve_container_alias "${dst_norm}")"

    if [ "${#_VO_WIN_DST_NORM[@]}" -gt 0 ]; then
        local i
        for ((i = 0; i < ${#_VO_WIN_DST_NORM[@]}; i++)); do
            if [ "${_VO_WIN_DST_NORM[i]}" = "${dst_norm}" ]; then
                if [ "${_VO_WIN_SRC[i]}" = "${src}" ] && [ "${_VO_WIN_RO[i]}" = "${ro}" ]; then
                    : # identical to the winner -- silent drop, no information lost
                else
                    local winner_mode="" losing_mode=""
                    [ "${_VO_WIN_RO[i]}" = "true" ] && winner_mode=' read-only'
                    [ "${ro}" = "true" ] && losing_mode=' read-only'
                    echo "Warning: mount destination '${dst}' is already claimed by ${_VO_WIN_LABEL[i]} ('${_VO_WIN_SRC[i]}'${winner_mode}); dropping ${label} ('${src}'${losing_mode}) for the same destination." 1>&2
                    _vo_record_dropped_mount "${src}" "${dst}" "${ro}" "${label}" \
                        'destination-collision' "${_VO_WIN_LABEL[i]}" "${_VO_WIN_SRC[i]}"
                fi
                return 0
            fi
        done
    fi

    _VO_WIN_DST_NORM+=("${dst_norm}")
    _VO_WIN_SRC+=("${src}")
    _VO_WIN_DST+=("${dst}")
    _VO_WIN_RO+=("${ro}")
    _VO_WIN_LABEL+=("${label}")
}

# --- Emission-layer drop tracking (followup fism) --------------------------
#
# _vo_claim_mount()'s differing-collision branch and generate_volume_
# override()'s profile-mounts ${HOME}/playground skip (Source 2 only -- see
# that block's own comment for why sources 1/3/4 are not recorded here) both
# push a record onto these parallel arrays instead of only warning, so
# _vo_write_mounts_state() below can persist *why* a configured mount never
# reached the container -- the "falsely shown as mounted" defect
# plan/notes/investigation-findings.md's "fism: where mounts are dropped
# today" describes. An identical-duplicate drop (see _vo_claim_mount()'s
# `identical` branch) is NOT recorded here: the mount is in effect via its
# winner, so there's nothing to report as dropped
# (docs/ai-sandbox-profiles-spec.md's "Deduplication" section: "no
# information is lost").
#
# Reset by generate_volume_override() at the top of every call, exactly like
# _VO_WIN_* above, and for the same bash-3.2-no-nameref reason.
#
# $1 src (the entry that was dropped)
# $2 dst
# $3 read-only flag, exactly "true" or "false"
# $4 a human-readable label naming the dropped entry's own source (same
#    vocabulary _vo_claim_mount()'s $4 uses)
# $5 reason: "destination-collision" or "playground-reserved"
# $6 winner's label (only for a collision; empty otherwise)
# $7 winner's src (only for a collision; empty otherwise)
function _vo_record_dropped_mount() {
    _VO_DROP_SRC+=("$1")
    _VO_DROP_DST+=("$2")
    _VO_DROP_RO+=("$3")
    _VO_DROP_LABEL+=("$4")
    _VO_DROP_REASON+=("$5")
    _VO_DROP_WINNER_LABEL+=("${6:-}")
    _VO_DROP_WINNER_SRC+=("${7:-}")
}

# Maps one of the human-readable source labels _vo_claim_mount() callers pass
# (and _vo_record_dropped_mount() above forwards) to the short, stable token
# used in the persisted mounts-state JSON and in docs/ai-sandbox-profiles-
# spec.md's "Persisted mounts state for `detail`" section. Kept as its own
# function (string-matched against the exact label text, rather than
# refactoring the existing warning-message labels to be short tokens
# themselves) so the human-readable collision/skip warnings above are
# unaffected.
function _vo_source_token() {
    case "$1" in
        'a volume-maps entry') echo 'volume-maps' ;;
        'a profile mounts: entry') echo 'profile-mounts' ;;
        'a ~/.<plugin> dot-dir auto-mount') echo 'dot-dir' ;;
        'a file:// marketplace auto-mount') echo 'marketplace' ;;
        *) echo 'unknown' ;;
    esac
}

function generate_volume_override() {
    local out="$1"
    local user_maps="${HOME}/.config/ai-sandbox/volume-maps"
    local plugin name line src dst
    local _entry _mounts_copy _rest _mode _ro
    local _mp _host_path _mount_path _parent
    # Defensive local copy of CLI_ADD_HOST (global array set by
    # parse_options(), src/options.sh, always to at least `()`): under
    # `set -u`, unit tests that call this function directly (bypassing
    # parse_options(), e.g. test/unit/plugin_preflight_spec.sh) would
    # otherwise hit "CLI_ADD_HOST: unbound variable" the moment the array is
    # referenced. The `${CLI_ADD_HOST[@]+"${CLI_ADD_HOST[@]}"}` expansion is
    # the standard nounset-safe idiom: it yields zero elements when
    # CLI_ADD_HOST is entirely unset, and preserves the array unchanged
    # (including a genuinely empty array) otherwise -- unlike
    # `${CLI_ADD_HOST[@]:-}`, which would collapse an unset array to a single
    # empty-string element and produce a spurious `extra_hosts:` entry below.
    local -a add_host_entries=("${CLI_ADD_HOST[@]+"${CLI_ADD_HOST[@]}"}")

    # Winning entries across all four sources, in precedence/emission order.
    # See _vo_claim_mount()'s own comment above for why these are globals.
    _VO_WIN_DST_NORM=()
    _VO_WIN_SRC=()
    _VO_WIN_DST=()
    _VO_WIN_RO=()
    _VO_WIN_LABEL=()

    # Emission-layer drops (followup fism). See _vo_record_dropped_mount()'s
    # own comment above for why these are globals.
    _VO_DROP_SRC=()
    _VO_DROP_DST=()
    _VO_DROP_RO=()
    _VO_DROP_LABEL=()
    _VO_DROP_REASON=()
    _VO_DROP_WINNER_LABEL=()
    _VO_DROP_WINNER_SRC=()

    # --- Source 1 (highest precedence): ~/.config/ai-sandbox/volume-maps ---
    if [ -f "${user_maps}" ]; then
        while IFS= read -r line || [ -n "${line}" ]; do
            line="${line%%#*}"
            # shellcheck disable=SC2001 # sed is clearer than a pure-bash trim here
            line="$(printf '%s' "${line}" | sed -E 's/^[[:space:]]+//;s/[[:space:]]+$//')"
            [ -z "${line}" ] && continue
            # Expand $HOME and similar in user-owned input. Safe: file is user-local.
            line="$(eval "printf '%s' \"${line}\"")"
            if [[ "${line}" == *:* ]]; then
                src="${line%%:*}"; dst="${line#*:}"
            else
                src="${line}"; dst="${line}"
            fi
            # Skip the mount entirely when it falls inside ${HOME}/playground:
            # docker-compose.yaml already bind-mounts that whole tree read-write
            # unconditionally (and, with --static-playground, an overlay mount is
            # stacked over it at container start), so a redundant mount here would
            # either be a no-op or get silently shadowed by the overlay with no error.
            case "${dst}" in
                "${HOME}/playground"/*|"${HOME}/playground")
                    ;;
                *)
                    _vo_claim_mount "${src}" "${dst}" false "a volume-maps entry"
                    ;;
            esac
        done < "${user_maps}"
    fi

    # --- Source 2: profile-declared `mounts:` (AI_SANDBOX_MOUNTS) -----------
    # Encoding: '|'-joined "<src>:<dst>:<mode>" entries, mode literally "rw"
    # or "ro" (docs/ai-sandbox-profiles-spec.md, "Transport from the
    # installer to bash"). src/dst are already fully resolved and defaulted
    # by profile-installer.js, and are guaranteed free of ':' and '|' by its
    # character-restriction validation, so a plain split is unambiguous.
    # profile-installer.js has already deduplicated *within* this source
    # across composed profiles; the claim below dedups *across* sources.
    if [ -n "${AI_SANDBOX_MOUNTS:-}" ]; then
        _mounts_copy="${AI_SANDBOX_MOUNTS}"
        while [ -n "${_mounts_copy}" ]; do
            _entry="${_mounts_copy%%|*}"
            if [ "${_entry}" = "${_mounts_copy}" ]; then
                _mounts_copy=""
            else
                _mounts_copy="${_mounts_copy#*|}"
            fi
            [ -z "${_entry}" ] && continue
            src="${_entry%%:*}"
            _rest="${_entry#*:}"
            dst="${_rest%%:*}"
            _mode="${_rest#*:}"
            if [ "${_mode}" = "ro" ]; then
                _ro=true
            else
                _ro=false
            fi
            # Skip (and warn -- unlike the other three sources' silent skip,
            # a declared mount is something a profile author explicitly
            # asked for) when the destination falls inside ${HOME}/playground:
            # same rationale as the volume-maps skip above.
            case "${dst}" in
                "${HOME}/playground"/*|"${HOME}/playground")
                    echo "Warning: skipping declared mount '${src}:${dst}' -- the destination is under \${HOME}/playground, which docker-compose.yaml already bind-mounts read-write unconditionally (and --static-playground overlays); a redundant mount here would be a no-op at best and a silent downgrade or write-isolation bypass at worst." 1>&2
                    _vo_record_dropped_mount "${src}" "${dst}" "${_ro}" "a profile mounts: entry" \
                        'playground-reserved'
                    ;;
                *)
                    _vo_claim_mount "${src}" "${dst}" "${_ro}" "a profile mounts: entry"
                    ;;
            esac
        done
    fi

    # --- Source 3: ~/.<plugin> dot-dir auto-mounts --------------------------
    # Skip host plugin directory mounts in clean-slate mode. A dot-dir mount
    # destination (${HOME}/.<plugin>) can never fall under ${HOME}/playground
    # -- distinct top-level names -- so this source needs no playground guard.
    if [ "${AI_SANDBOX_CLEAN_SLATE:-false}" != "true" ]; then
        while IFS= read -r plugin; do
            [ -z "${plugin}" ] && continue
            name=".${plugin}"
            if [ -d "${HOME}/${name}" ]; then
                _vo_claim_mount "${HOME}/${name}" "${HOME}/${name}" false "a ~/.<plugin> dot-dir auto-mount"
            fi
        done < <(list_installed_plugins)
    fi

    # --- Source 4 (lowest precedence): `file://` marketplace auto-mounts ---
    # Add read-only bind mounts for file:// marketplace paths so they resolve
    # identically inside the container (source == target path).
    if [ -n "${AI_SANDBOX_MARKETPLACES:-}" ]; then
        local _mktplaces_copy="${AI_SANDBOX_MARKETPLACES}"
        while [ -n "${_mktplaces_copy}" ]; do
            _mp="${_mktplaces_copy%%|*}"
            if [ "${_mp}" = "${_mktplaces_copy}" ]; then
                _mktplaces_copy=""
            else
                _mktplaces_copy="${_mktplaces_copy#*|}"
            fi
            [ -z "${_mp}" ] && continue
            case "${_mp}" in
                file://*)
                    _host_path="${_mp#file://}"
                    # When the path points to a file (e.g. marketplace.json),
                    # mount a directory that covers its relative plugin sources.
                    # If the file lives inside .claude-plugin/, source paths in
                    # the manifest are relative to the project root (parent of
                    # .claude-plugin/), so mount that grandparent instead.
                    if [ -f "${_host_path}" ]; then
                        _parent="$(dirname "${_host_path}")"
                        if [ "$(basename "${_parent}")" = ".claude-plugin" ]; then
                            _mount_path="$(dirname "${_parent}")"
                        else
                            _mount_path="${_parent}"
                        fi
                    else
                        _mount_path="${_host_path}"
                    fi
                    # Skip the mount entirely when it falls inside ${HOME}/playground:
                    # docker-compose.yaml already bind-mounts that whole tree read-write
                    # unconditionally, and Docker applies nested bind mounts
                    # parent-before-child regardless of override ordering, so a redundant
                    # :ro mount here would silently downgrade an already-writable
                    # subdirectory to read-only inside the container.
                    case "${_mount_path}" in
                        "${HOME}/playground"/*|"${HOME}/playground")
                            ;;
                        *)
                            _vo_claim_mount "${_mount_path}" "${_mount_path}" true "a file:// marketplace auto-mount"
                            ;;
                    esac
                    ;;
            esac
        done
    fi

    # A surviving mount whose destination is strictly under ${HOME}/.config
    # is applied at container create but then shadowed by the copy-on-write
    # config overlay (02-overlay-config) mounted there during init, when that
    # overlay is active (mirror mode without --no-isolate-config) -- harmless
    # but ineffective, so warn rather than skip (docs/ai-sandbox-profiles-spec.md,
    # "Reserved and skipped destinations"). Read EFFECTIVE_MODE/
    # NO_ISOLATE_CONFIG in nounset-safe `${VAR:-default}` form: unit tests
    # call generate_volume_override() directly, without parse_options() ever
    # having run.
    if [ "${#_VO_WIN_DST[@]}" -gt 0 ] \
        && [ "${EFFECTIVE_MODE:-mirror}" = "mirror" ] \
        && [ "${NO_ISOLATE_CONFIG:-false}" != "true" ]; then
        local _cfg_dir="${HOME}/.config"
        local j
        for ((j = 0; j < ${#_VO_WIN_DST[@]}; j++)); do
            case "${_VO_WIN_DST[j]}" in
                "${_cfg_dir}"/*)
                    echo "Warning: mount destination '${_VO_WIN_DST[j]}' is under \${HOME}/.config; the copy-on-write config overlay shadows it at container init in mirror mode, so the bind has no effect. Pass --no-isolate-config to make it take effect." 1>&2
                    ;;
            esac
        done
    fi

    {
        printf 'services:\n'
        printf '  ai-sandbox:\n'
        if [ "${#_VO_WIN_SRC[@]}" -eq 0 ]; then
            printf '    volumes: []\n'
        else
            printf '    volumes:\n'
            # Emitted as single-quoted YAML scalars (embedded `'` doubled)
            # rather than bare/unquoted, per docs/ai-sandbox-profiles-spec.md's
            # "Emitted compose output": an unquoted path containing ` #`
            # truncates at the `#` (YAML starts a comment mid-scalar), and
            # Compose then parses the truncated src-only remainder as an
            # anonymous named volume -- a silent data-loss shape. Quoting
            # here hardens all four sources, not just the new one, since they
            # share this one emission loop.
            local k entry_plain entry_quoted
            for ((k = 0; k < ${#_VO_WIN_SRC[@]}; k++)); do
                entry_plain="${_VO_WIN_SRC[k]}:${_VO_WIN_DST[k]}"
                if [ "${_VO_WIN_RO[k]}" = "true" ]; then
                    entry_plain="${entry_plain}:ro"
                fi
                entry_quoted="${entry_plain//\'/\'\'}"
                printf "      - '%s'\n" "${entry_quoted}"
            done
        fi
        # Only the ai-sandbox service needs extra_hosts: firewall-init shares
        # ai-sandbox's network namespace (network_mode: "service:ai-sandbox",
        # docker/docker-compose.yaml) so it inherits /etc/hosts resolution.
        # Omit the key entirely when there are no caller entries -- an empty
        # `extra_hosts:` key is invalid compose YAML (docker compose config
        # rejects a sequence key with no items).
        if [ "${#add_host_entries[@]}" -gt 0 ]; then
            printf '    extra_hosts:\n'
            local h
            for h in "${add_host_entries[@]}"; do
                printf '      - %s\n' "${h}"
            done
        fi
    } > "${out}"
}

# Persists the effective + dropped mount sets THIS invocation's
# generate_volume_override() call just computed, plus the profile-layer
# drops profile-installer.js already carries in PROFILE_JSON, to a
# per-instance JSON state file `detail` reads back later
# (docs/ai-sandbox-profiles-spec.md, "Persisted mounts state for `detail`";
# followup fism).
#
# Deliberately NOT a Docker label: `ai.sandbox.mounts` must keep comparing
# only the declared, composed set (task doc Requirement 1), and any *new*
# label whose value could drift independently of the emitted `volumes:`
# list would risk a silent `docker compose up -d` recreate. A plain
# host-side file sidesteps that risk entirely -- it participates in no
# `docker compose config` comparison at all, so it cannot itself trigger a
# recreate no matter what it contains.
#
# Correctness therefore rests entirely on WHEN this is called, not on what
# it writes: callers MUST invoke this only immediately after the `up -d`
# that actually applied ${_VO_WIN_*}/${_VO_DROP_*} has *succeeded*.
# src/index.sh's create/start/enter arms and src/utils.sh's fix_ssh() do so
# right after their own `up -d` call, under `set -e`, so a failed `up -d`
# never reaches this function and never overwrites a previously-accurate
# file with data describing binds that were never actually applied. This is
# also why the write is NOT folded into generate_volume_override() itself:
# that function runs on every invocation (including `detail`, `stop`,
# `delete`), and writing here on every call would silently overwrite the
# creation-time record with a fresh recomputation against the host's
# *current* state -- exactly what the persistence mechanism exists to avoid
# (a container's actual binds do not change between `up -d`s, but the host
# state generate_volume_override() reads -- volume-maps, installed plugin
# dot-dirs, marketplace paths -- can, without forcing a recreate; see
# running_config_matches()'s own comment, src/utils.sh, on why that drift is
# intentionally outside container identity).
#
# $1 -- output path (same per-instance cache directory as
#       ${GENERATED_COMPOSE}; the caller creates the directory).
function _vo_write_mounts_state() {
    local out="$1"
    local i

    # Followup F81L: previously spawned one `jq -n` per effective entry
    # inside this loop, then a final `jq -s '.'` to assemble the array (N+1
    # jq processes for N entries). Now builds the whole array in a single jq
    # invocation, fed the parallel bash arrays (plus the per-entry source
    # tokens, precomputed here since _vo_source_token() is a bash function,
    # not a jq concern) as flat positional args via `--args`: element i's
    # fields live at offsets 0, n, 2n, 3n so the filter can zip them back
    # into per-entry objects with `range(0; $n)`.
    local effective_json='[]'
    if [ "${#_VO_WIN_SRC[@]}" -gt 0 ]; then
        local _eff_tokens=()
        for ((i = 0; i < ${#_VO_WIN_SRC[@]}; i++)); do
            _eff_tokens+=("$(_vo_source_token "${_VO_WIN_LABEL[i]}")")
        done
        effective_json="$(jq -n --argjson n "${#_VO_WIN_SRC[@]}" --args '
            ($ARGS.positional) as $a
            | [range(0; $n) as $i | {
                src: $a[$i],
                dst: $a[$n + $i],
                read_only: ($a[2*$n + $i] == "true"),
                source: $a[3*$n + $i]
              }]
            ' -- "${_VO_WIN_SRC[@]}" "${_VO_WIN_DST[@]}" "${_VO_WIN_RO[@]}" "${_eff_tokens[@]}")"
    fi

    # Emission-layer drops (_vo_record_dropped_mount() above), normalized
    # into the same {src,dst,read_only,source,profile,reason,winner} shape
    # the profile-layer drops below use -- `profile` is always null here:
    # by the time a mount reaches this layer, profile-installer.js's own
    # attribution has already been flattened out of AI_SANDBOX_MOUNTS (see
    # docs/ai-sandbox-profiles-spec.md, "Transport from the installer to
    # bash").
    # Same F81L consolidation as the effective-mounts block above: one jq
    # process instead of one per dropped entry plus a final `jq -s`. The
    # winner columns carry an empty-string sentinel per entry when that
    # entry has no winner (_vo_source_token() never itself returns an empty
    # string, so an empty winner-source-token slot is an unambiguous "no
    # winner" marker) -- the filter maps that to a JSON `null` winner,
    # matching the two-branch (`if winner_label ... else ...`) shape the
    # per-entry loop used to produce explicitly.
    local emission_dropped_json='[]'
    if [ "${#_VO_DROP_SRC[@]}" -gt 0 ]; then
        local _drop_tokens=() _drop_wtokens=()
        for ((i = 0; i < ${#_VO_DROP_SRC[@]}; i++)); do
            _drop_tokens+=("$(_vo_source_token "${_VO_DROP_LABEL[i]}")")
            if [ -n "${_VO_DROP_WINNER_LABEL[i]}" ]; then
                _drop_wtokens+=("$(_vo_source_token "${_VO_DROP_WINNER_LABEL[i]}")")
            else
                _drop_wtokens+=('')
            fi
        done
        emission_dropped_json="$(jq -n --argjson n "${#_VO_DROP_SRC[@]}" --args '
            ($ARGS.positional) as $a
            | [range(0; $n) as $i | {
                src: $a[$i],
                dst: $a[$n + $i],
                read_only: ($a[2*$n + $i] == "true"),
                source: $a[3*$n + $i],
                profile: null,
                reason: $a[4*$n + $i],
                winner: (if $a[5*$n + $i] == "" then null else
                    {source: $a[5*$n + $i], src: $a[6*$n + $i], profile: null}
                  end)
              }]
            ' -- "${_VO_DROP_SRC[@]}" "${_VO_DROP_DST[@]}" "${_VO_DROP_RO[@]}" "${_drop_tokens[@]}" \
                "${_VO_DROP_REASON[@]}" "${_drop_wtokens[@]}" "${_VO_DROP_WINNER_SRC[@]}")"
    fi

    # Profile-layer drops (bin/profile-installer.js compose()/
    # validateMounts()): cross-profile collisions and optional-missing-src
    # entries, already tagged with the declaring profile and a matching
    # reason. Normalized into the same shape the emission-layer drops above
    # use, so src/status.sh's renderers need only handle one shape. Read
    # straight from PROFILE_JSON -- nounset-safe (`${PROFILE_JSON:-}`),
    # since a unit test can call this function directly without
    # src/index.sh's profile-resolution phase having run.
    local profile_dropped_json='[]'
    if [ -n "${PROFILE_JSON:-}" ]; then
        profile_dropped_json="$(printf '%s\n' "${PROFILE_JSON}" | jq -c '
            [(.dropped_mounts // [])[] | {
                src: .src, dst: .dst, read_only: .read_only,
                source: "profile-mounts", profile: .profile, reason: .reason,
                winner: (if .winner then
                    {source: "profile-mounts", src: .winner.src, profile: .winner.profile}
                  else null end)
            }]')"
    fi

    jq -n --argjson effective "${effective_json}" \
        --argjson dropped "${emission_dropped_json}" \
        --argjson profile_dropped "${profile_dropped_json}" \
        '{effective: $effective, dropped: ($dropped + $profile_dropped)}' > "${out}"
}
