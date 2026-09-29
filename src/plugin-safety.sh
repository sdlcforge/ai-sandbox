# shellcheck shell=bash

# Capability-based plugin safety classifier (scan + classify only).
#
# Contract: plan/notes/preflight-design.md and plan/notes/mirror-mode-shared-state.md.
# This module makes no preflight decision, prints no refusal text and adds no
# CLI flags; it only answers "what AI extensions would be loaded, and how risky
# is each one?" for the preflight (and its tests) to consume.
#
# Public entry points:
#   classify_loaded_ai_extensions   tab-separated classifier output (see below)
#   plugin_worker_matches           host worker-process matcher for one plugin

# --- Allowlist and denylist (V1) -------------------------------------------
# Plugin entries are full <plugin>@<marketplace> keys. Matching always compares
# both parts; a bare name never matches.

PLUGIN_SAFETY_ALLOWLIST=(
    # Allowlisted by explicit user decision. Its hooks and the flow-mcp server
    # work on git-tracked plan files. Whether it keeps a cross-host database is
    # out of scope here (Flow followup beAJ covers the audit). It is allowlisted
    # on its key alone, with no marketplace source verification: the `sdlcforge`
    # marketplace is commonly recorded as a local `directory` source, which has
    # no fixed identity to verify. The entry only suppresses warnings; it never
    # adds a refusal path.
    'flow@sdlcforge'
    # A remote HTTP MCP server with no local state. Honoured only when the
    # official marketplace verifies (see _ps_official_marketplace_verified).
    'github@claude-plugins-official'
    # Hooks that write per-session state files. Honoured only when the official
    # marketplace verifies.
    'security-guidance@claude-plugins-official'
)

PLUGIN_SAFETY_DENYLIST=(
    # SQLite database in ~/.claude-mem, shared read-write across the VM
    # boundary. Matched on plugin AND marketplace: a claude-mem plugin from any
    # other marketplace is classified by its capabilities instead.
    'claude-mem@thedotmack'
)

# Standalone MCP server / hooks-block ids (mcp:<name>, hooks:<scope>). The V1
# lists hold none, so every standalone item classifies as `unknown`.
PLUGIN_SAFETY_ALLOWLIST_ITEMS=()
PLUGIN_SAFETY_DENYLIST_ITEMS=()

# The one marketplace whose allowlist entries need source verification, and the
# GitHub repo it must be recorded as in known_marketplaces.json.
PLUGIN_SAFETY_OFFICIAL_MARKETPLACE='claude-plugins-official'
PLUGIN_SAFETY_OFFICIAL_REPO='anthropics/claude-plugins-official'

# Top-level plugin.json keys known to be declarative or already tracked by a
# capability marker (hooks, mcpServers, lspServers). Taken from the Claude Code
# plugin-manifest reference. Any other top-level key adds the `other` capability
# marker, so a manifest field this list does not know classifies `unknown`
# rather than `safe`. A key whose runtime nature is unclear stays OUT of this
# list on purpose, so it fails toward `unknown`.
PLUGIN_SAFETY_MANIFEST_KNOWN_KEYS=(
    name version description author homepage repository license keywords
    commands agents skills outputStyles \$schema
    hooks mcpServers lspServers
)

# --- Small helpers ----------------------------------------------------------

# Returns 0 when <needle> equals one of the remaining arguments.
function _ps_in_list() {
    local needle="$1" item
    shift
    for item in "$@"; do
        if [ "${item}" = "${needle}" ]; then
            return 0
        fi
    done
    return 1
}

# Prints <file> when it exists and holds a JSON object; otherwise prints
# nothing. A file that exists but does not parse as a JSON object produces one
# warning line on stderr. A missing file is skipped silently. Call once per file
# so each malformed file warns exactly once.
function _ps_valid_json_file() {
    local file="$1"
    [ -f "${file}" ] || return 0
    if jq -e 'type == "object"' "${file}" >/dev/null 2>&1; then
        printf '%s\n' "${file}"
    else
        printf 'Warning: plugin-safety: could not parse %s; skipping\n' "${file}" >&2
    fi
}

# --- Scan: plugins ----------------------------------------------------------

# Enumerate loaded plugins from the three settings files (user, project, local;
# an empty argument skips that scope). Precedence is local over project over
# user: the last scope that mentions a key decides, and only keys whose winning
# value is exactly `true` are loaded. Prints "<name@marketplace>\t<scope>" where
# scope is the winning (enabling) scope. Keys are sanitised to
# [A-Za-z0-9._@-] so they cannot break the line format.
#
# Args: $1 user settings.json, $2 project settings.json, $3 local settings,
# $4 optional second local settings file (the git-root one when Claude was
# started in a subdirectory); it is read as `local` scope with lower precedence
# than $3.
function _ps_enumerate_loaded_plugins() {
    local scope file slot
    {
        for slot in user project local2 local; do
            scope="${slot%2}"
            case "${slot}" in
                user) file="${1:-}" ;;
                project) file="${2:-}" ;;
                local2) file="${4:-}" ;;
                *) file="${3:-}" ;;
            esac
            [ -n "${file}" ] || continue
            jq -r --arg s "${scope}" '
                (.enabledPlugins // {})
                | if type == "object" then to_entries[] else empty end
                | [$s, (.key | gsub("[^A-Za-z0-9._@-]"; "_")), (.value == true | tostring)]
                | @tsv' "${file}" 2>/dev/null || true
        done
    } | awk -F '\t' '
        NF == 3 { if (!($2 in val)) order[++n] = $2; val[$2] = $3; sc[$2] = $1 }
        END { for (i = 1; i <= n; i++) if (val[order[i]] == "true") print order[i] "\t" sc[order[i]] }'
}

# Resolve one profile-declared plugin entry to a key. An entry that already
# has an @marketplace suffix is used as is. A bare name resolves to the first
# installed key with that name. When none is installed, a bare name equal to
# the name part of a PLUGIN_SAFETY_DENYLIST entry resolves to that denylist key
# (so it classifies `denied`); any other bare name stays bare (and so can never
# match an allow entry, which needs the marketplace).
#
# Args: $1 installed_plugins.json ("" if unavailable), $2 entry.
function _ps_resolve_profile_key() {
    local installed="$1" entry="$2" found=""
    case "${entry}" in
        *@*) printf '%s\n' "${entry}"; return 0 ;;
    esac
    if [ -n "${installed}" ]; then
        found=$(jq -r --arg n "${entry}" '
            (.plugins // {}) | keys[] | select(sub("@[^@]+$"; "") == $n)' \
            "${installed}" 2>/dev/null | sed -n '1p' || true)
    fi
    if [ -z "${found}" ]; then
        local denied
        for denied in ${PLUGIN_SAFETY_DENYLIST[@]+"${PLUGIN_SAFETY_DENYLIST[@]}"}; do
            if [ "${denied%@*}" = "${entry}" ]; then
                found="${denied}"
                break
            fi
        done
    fi
    printf '%s\n' "${found:-${entry}}"
}

# Enumerate profile-declared plugins (AI_SANDBOX_PLUGINS, "|"-joined) as
# "<key>\tprofile" lines. Entries are sanitised like settings keys.
#
# Args: $1 installed_plugins.json ("" if unavailable).
function _ps_enumerate_profile_plugins() {
    local installed="${1:-}" entry
    [ -n "${AI_SANDBOX_PLUGINS:-}" ] || return 0
    while IFS= read -r entry; do
        entry=$(printf '%s' "${entry}" | tr -c 'A-Za-z0-9._@-' '_')
        [ -n "${entry}" ] || continue
        printf '%s\tprofile\n' "$(_ps_resolve_profile_key "${installed}" "${entry}")"
    done < <(printf '%s\n' "${AI_SANDBOX_PLUGINS}" | tr '|,' '\n')
}

# Print the recorded installPath for <key> (first install), or nothing.
#
# Args: $1 installed_plugins.json ("" if unavailable), $2 key.
function _ps_install_path() {
    local installed="$1" key="$2"
    [ -n "${installed}" ] || return 0
    jq -r --arg k "${key}" '
        (.plugins[$k] // [])
        | if type == "array" then (map(objects | .installPath | strings) | .[0] // empty) else empty end' \
        "${installed}" 2>/dev/null || true
}

# Print the runtime capabilities of the plugin rooted at <dir> as a comma list
# in the order hooks,mcp,lsp,bin,other, or "-" when the plugin is
# declarative-only, or "unreadable" when <dir> is not an accessible directory.
# `other` marks a plugin.json with a top-level key outside
# PLUGIN_SAFETY_MANIFEST_KNOWN_KEYS. Declarative parts (skills/, commands/,
# agents/, output-styles/) never add a capability. A malformed plugin.json warns
# once and contributes no markers.
function _ps_detect_capabilities() {
    local dir="$1" manifest flags caps=""
    local m_hooks=false m_mcp=false m_lsp=false m_other=false
    if [ ! -d "${dir}" ] || [ ! -r "${dir}" ] || [ ! -x "${dir}" ]; then
        printf 'unreadable\n'
        return 0
    fi
    manifest="${dir}/.claude-plugin/plugin.json"
    if [ -f "${manifest}" ]; then
        if flags=$(jq -r --arg known "${PLUGIN_SAFETY_MANIFEST_KNOWN_KEYS[*]}" 'if type == "object"
                then [has("hooks"), has("mcpServers"), has("lspServers"),
                      ((keys - ($known | split(" "))) | length > 0)] | map(tostring) | join(" ")
                else error("not an object") end' "${manifest}" 2>/dev/null); then
            read -r m_hooks m_mcp m_lsp m_other <<< "${flags}"
        else
            printf 'Warning: plugin-safety: could not parse %s; skipping\n' "${manifest}" >&2
        fi
    fi
    if [ "${m_hooks}" = true ] || [ -f "${dir}/hooks/hooks.json" ]; then
        caps="hooks"
    fi
    if [ "${m_mcp}" = true ] || [ -f "${dir}/.mcp.json" ]; then
        caps="${caps:+${caps},}mcp"
    fi
    if [ "${m_lsp}" = true ] || [ -f "${dir}/.lsp.json" ]; then
        caps="${caps:+${caps},}lsp"
    fi
    if [ -d "${dir}/bin" ]; then
        caps="${caps:+${caps},}bin"
    fi
    if [ "${m_other}" = true ]; then
        caps="${caps:+${caps},}other"
    fi
    printf '%s\n' "${caps:--}"
}

# True when the official marketplace is recorded in known_marketplaces.json as
# the GitHub repo anthropics/claude-plugins-official.
#
# Args: $1 known_marketplaces.json ("" if unavailable).
function _ps_official_marketplace_verified() {
    local known="${1:-}"
    [ -n "${known}" ] || return 1
    jq -e --arg m "${PLUGIN_SAFETY_OFFICIAL_MARKETPLACE}" --arg r "${PLUGIN_SAFETY_OFFICIAL_REPO}" '
        .[$m].source | (.source == "github" and .repo == $r)' \
        "${known}" >/dev/null 2>&1
}

# Denylist test on the full key (plugin and marketplace together).
function _ps_is_denied_plugin() {
    _ps_in_list "$1" ${PLUGIN_SAFETY_DENYLIST[@]+"${PLUGIN_SAFETY_DENYLIST[@]}"}
}

# True when <ipath> has the shape Claude Code gives an install of <key>:
# */plugins/cache/<marketplace>/<name>/<one-segment> (a trailing slash is
# tolerated). The shape is checked rather than a prefix under $HOME/.claude,
# because real installs can live under other config roots (e.g. a Flow
# shadow-config directory).
#
# The followup's literal "installPath under the marketplace installLocation"
# check cannot work: installLocation is .../plugins/marketplaces/<mkt>, while
# installPath is under .../plugins/cache/, so the two never nest.
#
# Args: $1 key, $2 installPath.
function _ps_install_path_shape_ok() {
    local key="$1" ipath="$2" name mkt seg
    name="${key%@*}"
    mkt="${key##*@}"
    while [ "${ipath}" != "${ipath%/}" ]; do
        ipath="${ipath%/}"
    done
    case "${ipath}" in
        */plugins/cache/"${mkt}"/"${name}"/*) ;;
        *) return 1 ;;
    esac
    seg="${ipath##*/plugins/cache/"${mkt}"/"${name}"/}"
    case "${seg}" in
        '' | . | .. | */*) return 1 ;;
    esac
    return 0
}

# Allowlist test on the full key. Entries under the official marketplace apply
# only when that marketplace verifies. An entry is honoured only when the
# plugin's recorded installPath has the plugin's own cache shape (see
# _ps_install_path_shape_ok) or there is no installPath at all; a mismatch drops
# the entry to capability classification.
#
# Args: $1 key, $2 known_marketplaces.json ("" if unavailable), $3 installPath
# ("" when not installed).
function _ps_is_allowed_plugin() {
    local key="$1" known="${2:-}" ipath="${3:-}"
    _ps_in_list "${key}" ${PLUGIN_SAFETY_ALLOWLIST[@]+"${PLUGIN_SAFETY_ALLOWLIST[@]}"} || return 1
    if [ -n "${ipath}" ]; then
        _ps_install_path_shape_ok "${key}" "${ipath}" || return 1
    fi
    if [ "${key##*@}" = "${PLUGIN_SAFETY_OFFICIAL_MARKETPLACE}" ]; then
        _ps_official_marketplace_verified "${known}" || return 1
    fi
    return 0
}

# Print the class (denied|allowed|safe|unknown) for a plugin key given its
# capabilities string. First matching rule wins: denied, allowed, safe (no
# runtime capabilities), unknown.
#
# Args: $1 key, $2 capabilities, $3 known_marketplaces.json ("" if unavailable),
# $4 installPath ("" when not installed).
function _ps_apply_lists() {
    local key="$1" caps="$2" known="${3:-}" ipath="${4:-}"
    if _ps_is_denied_plugin "${key}"; then
        printf 'denied\n'
    elif _ps_is_allowed_plugin "${key}" "${known}" "${ipath}"; then
        printf 'allowed\n'
    elif [ "${caps}" = "-" ]; then
        printf 'safe\n'
    else
        printf 'unknown\n'
    fi
}

# --- Shared-state paths -----------------------------------------------------

# List the shared-state paths that exist for a plugin (comma list, or "-"):
#   ~/.claude/plugins/data/<name>-<marketplace>/   (needs a marketplace)
#   ~/.<name>/
#   ~/.config/<name>/                              (only with NO_ISOLATE_CONFIG=true)
# The ~/.<name> path derives from the plugin name alone, so it does not depend
# on the marketplace.
#
# Args: $1 name, $2 marketplace ("" if unknown).
function _ps_shared_paths() {
    local name="$1" marketplace="${2:-}" out="" p
    if [ -n "${marketplace}" ]; then
        p="${HOME}/.claude/plugins/data/${name}-${marketplace}"
        if [ -d "${p}" ]; then
            out="${p}"
        fi
    fi
    p="${HOME}/.${name}"
    if [ -d "${p}" ]; then
        out="${out:+${out},}${p}"
    fi
    if [ "${NO_ISOLATE_CONFIG:-}" = "true" ]; then
        p="${HOME}/.config/${name}"
        if [ -d "${p}" ]; then
            out="${out:+${out},}${p}"
        fi
    fi
    printf '%s\n' "${out:--}"
}

# --- Scan: standalone MCP servers and hooks blocks --------------------------

# Enumerate standalone MCP servers as "<name>\t<scope>" lines, deduplicated
# with local over project over user precedence. Server names are sanitised to
# [A-Za-z0-9._-].
#
# Args: $1 ~/.claude.json, $2 project .mcp.json ("" skips a source), $3 an
# optional second project .mcp.json, $4 an optional second project path for the
# ~/.claude.json `projects[<path>]` lookup (both used for the git root).
function _ps_enumerate_mcp_servers() {
    local claude_json="${1:-}" project_mcp="${2:-}" project_mcp2="${3:-}" root="${4:-}"
    {
        if [ -n "${project_mcp2}" ]; then
            jq -r '(.mcpServers // {}) | if type == "object" then keys[] else empty end
                | ["project", gsub("[^A-Za-z0-9._-]"; "_")] | @tsv' "${project_mcp2}" 2>/dev/null || true
        fi
        if [ -n "${claude_json}" ] && [ -n "${root}" ]; then
            jq -r --arg p "${root}" '(.projects[$p].mcpServers // {})
                | if type == "object" then keys[] else empty end
                | ["local", gsub("[^A-Za-z0-9._-]"; "_")] | @tsv' "${claude_json}" 2>/dev/null || true
        fi
        if [ -n "${claude_json}" ]; then
            jq -r '(.mcpServers // {}) | if type == "object" then keys[] else empty end
                | ["user", gsub("[^A-Za-z0-9._-]"; "_")] | @tsv' "${claude_json}" 2>/dev/null || true
        fi
        if [ -n "${project_mcp}" ]; then
            jq -r '(.mcpServers // {}) | if type == "object" then keys[] else empty end
                | ["project", gsub("[^A-Za-z0-9._-]"; "_")] | @tsv' "${project_mcp}" 2>/dev/null || true
        fi
        if [ -n "${claude_json}" ]; then
            jq -r --arg p "${PWD}" '(.projects[$p].mcpServers // {})
                | if type == "object" then keys[] else empty end
                | ["local", gsub("[^A-Za-z0-9._-]"; "_")] | @tsv' "${claude_json}" 2>/dev/null || true
        fi
    } | awk -F '\t' 'NF == 2 { s[$2] = $1 } END { for (k in s) print k "\t" s[k] }'
}

# Enumerate non-empty `hooks` objects as "hooks:<scope>\t<scope>" lines.
#
# Args: $1 user settings.json, $2 project settings.json, $3 local settings.json,
# $4 optional second local settings.json (git root); "" skips a file.
function _ps_enumerate_hooks_blocks() {
    local slot scope file
    for slot in user project local local2; do
        scope="${slot%2}"
        case "${slot}" in
            user) file="${1:-}" ;;
            project) file="${2:-}" ;;
            local) file="${3:-}" ;;
            *) file="${4:-}" ;;
        esac
        [ -n "${file}" ] || continue
        if jq -e '(.hooks | type == "object" and length > 0)' "${file}" >/dev/null 2>&1; then
            printf 'hooks:%s\t%s\n' "${scope}" "${scope}"
        fi
    done | awk '!seen[$0]++'
}

# --- Row builders -----------------------------------------------------------

# Print one classifier line for a plugin.
#
# Args: $1 key, $2 source label, $3 installed_plugins.json, $4 known_marketplaces.json
# (either may be "" when unavailable).
function _ps_plugin_row() {
    local key="$1" scope="$2" installed="${3:-}" known="${4:-}"
    local name="${key%@*}" marketplace="" ipath="" caps class
    case "${key}" in
        *@*) marketplace="${key##*@}" ;;
    esac
    local id="${name//[^A-Za-z0-9._-]/_}"
    ipath=$(_ps_install_path "${installed}" "${key}")
    if [ -z "${ipath}" ]; then
        if [ "${scope}" = "profile" ]; then
            caps="not-installed"
        else
            caps="unreadable"
        fi
    else
        caps=$(_ps_detect_capabilities "${ipath}")
    fi
    class=$(_ps_apply_lists "${key}" "${caps}" "${known}" "${ipath}")
    # A rule-decided class with no readable install reports no capabilities
    # rather than a misleading marker; only `unknown` keeps the marker.
    case "${class}:${caps}" in
        denied:unreadable | denied:not-installed | allowed:unreadable | allowed:not-installed)
            caps="-" ;;
    esac
    # The sixth column is the full key, restricted to the key alphabet so it can
    # never carry whitespace or a control character into the acknowledgement
    # store. classify_loaded_ai_extensions drops it unless asked for it.
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${id}" "${class}" "${caps}" \
        "$(_ps_shared_paths "${id}" "${marketplace}")" "${scope}" "${key//[^A-Za-z0-9._@-]/_}"
}

# Print one classifier line for a standalone MCP server or hooks block. Never
# `safe`; `unknown` unless the id is on an item list.
#
# Args: $1 id (mcp:<name> | hooks:<scope>), $2 capability (mcp|hooks), $3 scope.
function _ps_standalone_row() {
    local id="$1" cap="$2" scope="$3" class=unknown
    if _ps_in_list "${id}" ${PLUGIN_SAFETY_DENYLIST_ITEMS[@]+"${PLUGIN_SAFETY_DENYLIST_ITEMS[@]}"}; then
        class=denied
    elif _ps_in_list "${id}" ${PLUGIN_SAFETY_ALLOWLIST_ITEMS[@]+"${PLUGIN_SAFETY_ALLOWLIST_ITEMS[@]}"}; then
        class=allowed
    fi
    printf '%s\t%s\t%s\t-\t%s\t%s\n' "${id}" "${class}" "${cap}" "${scope}" "${id}"
}

# --- Project directory resolution -------------------------------------------

# Print the git repository root of $PWD when Claude Code was (or would be)
# started in a subdirectory of it, i.e. when it differs from $PWD; otherwise
# print nothing (outside a repository, at the root, or git unavailable).
#
# Finding (Claude Code docs, settings "Where Claude Code keeps the local file in
# a git repository", https://code.claude.com/docs/en/settings, and the
# permissions "Project allow rules and workspace trust" section): launched from
# a subdirectory, Claude Code reads .claude/settings.json from the launch
# directory ($PWD) only, but reads .claude/settings.local.json from the
# repository root (v2.1.211+; a file an earlier version left in the launch
# directory is still read too) and keys workspace trust on the repository root.
# The docs do not say where .mcp.json or the ~/.claude.json projects[<path>] key
# resolve from when launched in a subdirectory, so the scan reads both $PWD and
# the root for those (a superset: fail toward scanning more, not less).
function _ps_project_root() {
    local root physical
    root=$(git -C "${PWD}" rev-parse --show-toplevel 2>/dev/null) || return 0
    [ -n "${root}" ] || return 0
    physical=$(pwd -P 2>/dev/null || true)
    if [ "${root}" = "${PWD}" ] || [ "${root}" = "${physical}" ]; then
        return 0
    fi
    printf '%s\n' "${root}"
}

# --- Public: classifier -----------------------------------------------------

# Classify every loaded AI extension. Reads HOME, PWD, XDG_CONFIG_HOME (not
# used: shared config is the fixed ~/.config bind), NO_ISOLATE_CONFIG and
# AI_SANDBOX_PLUGINS.
#
# Args: $1 optional `--with-key` to append a sixth <key> column.
#
# Writes one line per item to stdout, sorted by id:
#   <id>\t<class>\t<capabilities or ->\t<shared paths or ->\t<source label>
# With `--with-key` each line gains a sixth column, <key>: the full
# name@marketplace of a plugin (the bare key when it has no marketplace), or the
# id of a standalone mcp:/hooks: item. Without it the output has exactly the
# five columns above.
# capabilities is a comma list of hooks,mcp,lsp,bin,other (other: a plugin.json
# top-level key outside the known manifest keys), or - / unreadable /
# not-installed.
# class is safe|allowed|denied|unknown; source label is user|project|local|profile.
# Returns 0 even when nothing is loaded. Malformed JSON files warn once on
# stderr and are skipped. Project files come from $PWD; when $PWD is a
# subdirectory of a git repository the repository root's settings.local.json,
# .mcp.json and projects[<root>] entry are scanned as well (see
# _ps_project_root).
function classify_loaded_ai_extensions() {
    local with_key=false
    [ "${1:-}" != "--with-key" ] || with_key=true
    local u_settings p_settings l_settings claude_json project_mcp installed known
    local root rl_settings="" root_mcp=""
    root=$(_ps_project_root)
    if [ -n "${root}" ]; then
        rl_settings=$(_ps_valid_json_file "${root}/.claude/settings.local.json")
        root_mcp=$(_ps_valid_json_file "${root}/.mcp.json")
    fi
    u_settings=$(_ps_valid_json_file "${HOME}/.claude/settings.json")
    p_settings=$(_ps_valid_json_file "${PWD}/.claude/settings.json")
    l_settings=$(_ps_valid_json_file "${PWD}/.claude/settings.local.json")
    claude_json=$(_ps_valid_json_file "${HOME}/.claude.json")
    project_mcp=$(_ps_valid_json_file "${PWD}/.mcp.json")
    installed=$(_ps_valid_json_file "${HOME}/.claude/plugins/installed_plugins.json")
    known=$(_ps_valid_json_file "${HOME}/.claude/plugins/known_marketplaces.json")

    local plugins profile_plugins mcp hooks rows="" key scope name
    plugins=$(_ps_enumerate_loaded_plugins "${u_settings}" "${p_settings}" "${l_settings}" "${rl_settings}")
    profile_plugins=$(_ps_enumerate_profile_plugins "${installed}")
    mcp=$(_ps_enumerate_mcp_servers "${claude_json}" "${project_mcp}" "${root_mcp}" "${root}")
    hooks=$(_ps_enumerate_hooks_blocks "${u_settings}" "${p_settings}" "${l_settings}" "${rl_settings}")

    while IFS=$'\t' read -r key scope; do
        [ -n "${key}" ] || continue
        rows="${rows}$(_ps_plugin_row "${key}" "${scope}" "${installed}" "${known}")"$'\n'
    done <<< "${plugins}"

    # Profile-declared plugins that settings already load are not scanned twice.
    while IFS=$'\t' read -r key scope; do
        [ -n "${key}" ] || continue
        if printf '%s\n' "${plugins}" | cut -f1 | grep -qxF -- "${key}"; then
            continue
        fi
        rows="${rows}$(_ps_plugin_row "${key}" "${scope}" "${installed}" "${known}")"$'\n'
    done <<< "${profile_plugins}"

    while IFS=$'\t' read -r name scope; do
        [ -n "${name}" ] || continue
        rows="${rows}$(_ps_standalone_row "mcp:${name}" mcp "${scope}")"$'\n'
    done <<< "${mcp}"

    while IFS=$'\t' read -r name scope; do
        [ -n "${name}" ] || continue
        rows="${rows}$(_ps_standalone_row "${name}" hooks "${scope}")"$'\n'
    done <<< "${hooks}"

    [ -n "${rows}" ] || return 0
    if [ "${with_key}" = true ]; then
        printf '%s' "${rows}" | sed '/^$/d' | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k5,5
    else
        printf '%s' "${rows}" | sed '/^$/d' | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k5,5 | cut -f1-5
    fi
}

# --- Public: worker-process matcher ----------------------------------------

# Print the marketplace-checkout directory of plugin <name> in <marketplace>
# (~/.claude/plugins/marketplaces/<marketplace>/<source>), when it exists.
# <source> is the plugin's `source` in the marketplace's
# .claude-plugin/marketplace.json, and counts only when it is a relative string
# path on the entry whose `name` equals <name>; a leading `./` is normalised and
# any source containing `..` is rejected. When the file is missing or
# unparseable, or has no such source, falls back to the marketplace root. Prints
# nothing when the chosen directory does not exist.
#
# Args: $1 plugin name, $2 marketplace name (both pre-validated by the caller).
function _ps_marketplace_checkout() {
    local name="$1" mkt="$2" root src="" dir
    root="${HOME}/.claude/plugins/marketplaces/${mkt}"
    if [ -f "${root}/.claude-plugin/marketplace.json" ]; then
        src=$(jq -r --arg n "${name}" '
            (.plugins // []) | if type == "array" then .[] else empty end
            | select(type == "object" and .name == $n)
            | .source | select(type == "string")' \
            "${root}/.claude-plugin/marketplace.json" 2>/dev/null | head -n 1 || true)
    fi
    while [ "${src#./}" != "${src}" ]; do src="${src#./}"; done
    case "${src}" in
        /*|*..*) src="" ;;
    esac
    src="${src%/}"
    [ "${src}" != "." ] || src=""
    dir="${root}${src:+/${src}}"
    [ -d "${dir}" ] && printf '%s\n' "${dir}"
    return 0
}

# Filter host "PID COMMAND" lines (stdin) down to the plugin worker processes
# that belong to one plugin, printing each surviving "PID COMMAND" line. Task
# 003 uses it to decide whether a live `worker` belongs to a denied plugin.
#
# Reuses _classify_host_ai_processes' strict program-identity rules unchanged:
# a worker matches when its identity lies under <installPath> or under the
# plugin cache directory (~/.claude/plugins/cache/<marketplace>/<name>), or its
# identity basename equals <name>. When <marketplace> is given, the plugin's
# marketplace checkout (see _ps_marketplace_checkout) and data directory
# (~/.claude/plugins/data/<name>-<marketplace>) are roots too. No substring or
# any-token matching. No PIDs are excluded (the caller owns that).
#
# Residual gap (accepted): an orphaned child process with an unrelated identity
# (e.g. claude-mem's uvx/python chroma-mcp child) cannot be attributed to its
# plugin without any-token matching, so it is not matched.
#
# Args: $1 plugin name, $2 installPath ("" when unknown), $3 marketplace
# (optional; omitted = the two-argument behaviour).
function plugin_worker_matches() {
    local name="${1:-}" ipath="${2:-}" mkt="${3:-}" paths="" d
    [ -n "${name}" ] || return 0
    paths="${ipath}"
    # Deliberately not scoped to a marketplace: a denied plugin's hazardous state
    # includes the name-derived ~/.<name> directory, so a same-named plugin's
    # worker from any marketplace is also a live writer.
    for d in "${HOME}/.claude/plugins/cache/"*"/${name}"; do
        [ -d "${d}" ] || continue
        paths="${paths:+${paths}$'\n'}${d}"
    done
    if [[ -n "${mkt}" && "${mkt}" =~ ^[A-Za-z0-9._-]+$ && "${mkt}" != *..* \
        && "${name}" =~ ^[A-Za-z0-9._-]+$ && "${name}" != *..* ]]; then
        d=$(_ps_marketplace_checkout "${name}" "${mkt}")
        [ -z "${d}" ] || paths="${paths:+${paths}$'\n'}${d}"
        d="${HOME}/.claude/plugins/data/${name}-${mkt}"
        [ ! -d "${d}" ] || paths="${paths:+${paths}$'\n'}${d}"
    fi
    _classify_host_ai_processes "" "${name}" "${paths}" "" "" \
        | sed -n 's/^worker //p'
}

# --- Acknowledgement store --------------------------------------------------
# Persisted per-item acknowledgements for `--allow-plugin <id>`; the file lives
# next to `volume-maps`. `#` comments and blank lines are ignored. Two line
# formats exist:
#   legacy  a single id token: `<id>`. Matches an item by id alone. Older
#           versions wrote only these, and they keep matching.
#   bound   `<id> <key> <caps>`: three whitespace-separated fields. <key> is the
#           full name@marketplace (or the id of a standalone item) and <caps> is
#           the classifier capability field. Matches an item only when id, key
#           and caps all equal the item's current values, so the warning returns
#           after a capability or marketplace change. Written by
#           `--allow-plugin` for an item that is currently loaded.
# Lines with any other field count are ignored. An acknowledgement only
# suppresses the warning for an `unknown` item; it never lifts a denial or a
# refusal.
#
# No lock guards the store. Each record is one short line appended with `>>`
# (O_APPEND) and far below PIPE_BUF, so concurrent appenders cannot interleave
# their lines, and a duplicate line is harmless (matching is by membership).

# Returns 0 when <id> is a valid acknowledgement id: `<name>`, `mcp:<name>` or
# `hooks:<scope>` with scope one of user, project, local.
function is_valid_plugin_ack_id() {
    local id="${1:-}"
    case "${id}" in
        hooks:user|hooks:project|hooks:local) return 0 ;;
        hooks:*) return 1 ;;
    esac
    [[ "${id}" =~ ^(mcp:)?[A-Za-z0-9._-]+$ ]]
}

# Echo the acknowledgement store path. XDG_CONFIG_HOME counts only when it is an
# absolute path; a relative or empty value falls back to $HOME/.config, per the
# XDG base-directory spec.
function plugin_ack_store_path() {
    local base="${HOME}/.config"
    case "${XDG_CONFIG_HOME:-}" in
        /*) base="${XDG_CONFIG_HOME}" ;;
    esac
    printf '%s\n' "${base}/ai-sandbox/allowed-plugins"
}

# Print the store's entries, one per line, skipping `#` comments, blank lines and
# lines with a field count other than 1 or 3. Whitespace is normalised: a legacy
# entry prints as `<id>`, a bound entry as `<id> <key> <caps>`. Succeeds with no
# output when the store file is missing.
function list_acknowledged_plugins() {
    local file line f1 f2 f3 extra
    file="$(plugin_ack_store_path)"
    [ -f "${file}" ] || return 0
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        # shellcheck disable=SC2034 # extra only absorbs surplus fields
        read -r f1 f2 f3 extra <<< "${line}"
        case "${f1}" in
            ''|'#'*) continue ;;
        esac
        if [ -z "${f2}" ]; then
            printf '%s\n' "${f1}"
        elif [ -n "${f3}" ] && [ -z "${extra}" ]; then
            printf '%s %s %s\n' "${f1}" "${f2}" "${f3}"
        fi
    done < "${file}"
}

# Append <line> to the store, creating the directory if needed. Every command's
# status is checked explicitly because the caller may run under `|| exit`, where
# `set -e` is inactive. A store whose last line lacks a trailing newline gets one
# first, so the new line cannot fuse with it. Returns 1 when the directory or the
# append fails.
#
# Args: $1 store file, $2 line.
function _ps_append_ack_line() {
    local file="$1" line="$2" lead=""
    mkdir -p "$(dirname "${file}")" 2>/dev/null || return 1
    if [ -s "${file}" ] && [ -n "$(tail -c1 "${file}" 2>/dev/null)" ]; then
        lead=$'\n'
    fi
    { printf '%s%s\n' "${lead}" "${line}" >> "${file}"; } 2>/dev/null || return 1
}

# Append each <id> not already in the store as a legacy (bare id) line, creating
# the directory if needed. Prints "Recorded acknowledgement for '<id>' in
# <file>." to stderr only after the write succeeded; on a write failure prints one
# warning naming the store path instead. Ids are validated (invalid ones are
# skipped with a warning) so the store never receives text that could break its
# line format. Always returns 0. check_plugin_safety uses
# record_bound_plugin_acknowledgements instead.
#
# Args: $@ ids.
function record_plugin_acknowledgements() {
    local file id known
    file="$(plugin_ack_store_path)"
    known="$(list_acknowledged_plugins)"
    for id in "$@"; do
        if ! is_valid_plugin_ack_id "${id}"; then
            printf "Warning: plugin-safety: not recording invalid acknowledgement id '%s'\n" "${id}" >&2
            continue
        fi
        if printf '%s\n' "${known}" | grep -qxF -- "${id}"; then
            continue
        fi
        if ! _ps_append_ack_line "${file}" "${id}"; then
            printf "Warning: plugin-safety: could not write the acknowledgement store %s; acknowledgement for '%s' not recorded\n" "${file}" "${id}" >&2
            continue
        fi
        known="${known:+${known}$'\n'}${id}"
        printf "Recorded acknowledgement for '%s' in %s.\n" "${id}" "${file}" >&2
    done
    return 0
}

# Record a bound line (`<id> <key> <caps>`) for each <id>, built from the
# matching row(s) in <rows> (classifier output with the key column; a row without
# it takes key = id). An id with several rows (the same name from two
# marketplaces, or two scopes) records one line per distinct row. A line already
# in the store is not appended again. An id with no current row records nothing
# and prints a warning. Output and failure handling match
# record_plugin_acknowledgements. Always returns 0.
#
# Args: $1 classifier rows, $2.. ids.
function record_bound_plugin_acknowledgements() {
    local rows="$1" file id known rid rclass rcaps rpaths rscope rkey line found
    shift
    file="$(plugin_ack_store_path)"
    known="$(list_acknowledged_plugins)"
    for id in "$@"; do
        if ! is_valid_plugin_ack_id "${id}"; then
            printf "Warning: plugin-safety: not recording invalid acknowledgement id '%s'\n" "${id}" >&2
            continue
        fi
        found=false
        # shellcheck disable=SC2034 # rclass, rpaths, rscope only position the fields
        while IFS=$'\t' read -r rid rclass rcaps rpaths rscope rkey; do
            [ "${rid}" = "${id}" ] || continue
            found=true
            rkey="${rkey:-${rid}}"
            # Boundary check: refuse a value that could break the line format.
            if [[ ! "${rkey}" =~ ^[A-Za-z0-9._@:-]+$ || ! "${rcaps}" =~ ^[A-Za-z0-9._,-]+$ ]]; then
                printf "Warning: plugin-safety: not recording acknowledgement for '%s': its key or capabilities are not in the expected form\n" "${id}" >&2
                continue
            fi
            line="${id} ${rkey} ${rcaps}"
            if printf '%s\n' "${known}" | grep -qxF -- "${line}"; then
                continue
            fi
            if ! _ps_append_ack_line "${file}" "${line}"; then
                printf "Warning: plugin-safety: could not write the acknowledgement store %s; acknowledgement for '%s' not recorded\n" "${file}" "${id}" >&2
                continue
            fi
            known="${known:+${known}$'\n'}${line}"
            printf "Recorded acknowledgement for '%s' in %s.\n" "${id}" "${file}" >&2
        done <<< "${rows}"
        if [ "${found}" = false ]; then
            printf "Warning: plugin-safety: '%s' is not currently loaded; acknowledgement not recorded\n" "${id}" >&2
        fi
    done
    return 0
}

# --- Preflight decision -----------------------------------------------------
# The decision matrix from plan/notes/preflight-design.md. check_plugin_safety
# (preflight) and plugin_safety_would_refuse (`detail --test-check`) share one
# refusal condition, _ps_refusal_condition, so they cannot drift apart.

# Add the plugin worker lines that belong to denied plugin <id> to
# _PS_LIVE_WRITERS. Worker lines come from gather_plugin_conflicts (already
# filtered for self/parent) and are narrowed with plugin_worker_matches, which
# does not exclude PIDs itself, so this function drops the current shell and its
# parent as well.
#
# Args: $1 denied item id (a standalone mcp:/hooks: id has no worker to match).
function _ps_collect_denied_workers() {
    local id="$1" key name="" installed="" ipath="" matched
    for key in ${PLUGIN_SAFETY_DENYLIST[@]+"${PLUGIN_SAFETY_DENYLIST[@]}"}; do
        if [ "${key%@*}" = "${id}" ]; then
            name="${id}"
            installed="${HOME}/.claude/plugins/installed_plugins.json"
            [ -f "${installed}" ] || installed=""
            ipath=$(_ps_install_path "${installed}" "${key}")
            break
        fi
    done
    [ -n "${name}" ] || return 0
    matched=$(printf '%s\n' "${_PLUGIN_CONFLICTS_WORKERS:-}" | plugin_worker_matches "${name}" "${ipath}" "${key##*@}" \
        | awk -v self="$$" -v par="${PPID}" 'NF && $1 != self && $1 != par')
    if [ -n "${matched}" ]; then
        _PS_LIVE_WRITERS="${_PS_LIVE_WRITERS:+${_PS_LIVE_WRITERS}$'\n'}${matched}"
    fi
}

# The single refusal condition: some item is `denied` AND a live host writer
# exists (any host `claude`, or a worker of a denied plugin). Sets
# _PS_DENIED_IDS (newline list) and _PS_LIVE_WRITERS ("PID COMMAND" lines) and
# returns 0 when the preflight would refuse. Runs gather_plugin_conflicts only
# when a denied item exists.
#
# Args: $1 classifier rows.
function _ps_refusal_condition() {
    local rows="$1" id class rest
    _PS_DENIED_IDS=""
    _PS_LIVE_WRITERS=""
    while IFS=$'\t' read -r id class rest; do
        if [ "${class}" = "denied" ]; then
            _PS_DENIED_IDS="${_PS_DENIED_IDS:+${_PS_DENIED_IDS}$'\n'}${id}"
        fi
    done <<< "${rows}"
    [ -n "${_PS_DENIED_IDS}" ] || return 1

    gather_plugin_conflicts
    # Any host `claude` other than $$/$PPID is a live writer. That includes a
    # `claude` ancestor that invoked ai-sandbox (e.g. Flow sandbox mode): such a
    # session drives writes to the denied plugin's shared state through its hooks
    # and worker.
    local claude
    claude=$(printf '%s\n' "${_PLUGIN_CONFLICTS_CLAUDE:-}" \
        | awk -v self="$$" -v par="${PPID}" 'NF && $1 != self && $1 != par')
    _PS_LIVE_WRITERS="${claude}"
    while IFS= read -r id; do
        _ps_collect_denied_workers "${id}"
    done <<< "${_PS_DENIED_IDS}"
    [ -n "${_PS_LIVE_WRITERS}" ]
}

# Silent evaluation of the refusal condition for `detail --test-check`. Returns
# 0 when the preflight would refuse, 1 otherwise. Prints nothing.
function plugin_safety_would_refuse() {
    local rows
    rows=$(classify_loaded_ai_extensions 2>/dev/null || true)
    _ps_refusal_condition "${rows}" >/dev/null 2>&1
}

# Print one flagged-item line to stderr.
# Args: $1 id, $2 class, $3 capabilities, $4 shared paths.
function _ps_print_item() {
    local id="$1" class="$2" caps="$3" paths="$4"
    if [ "${paths}" = "-" ]; then
        paths='none derivable (any state it writes under ~/.claude or ~/.<name> is shared)'
    else
        paths="${paths//,/, }"
    fi
    printf '  - %s (%s): capabilities: %s; shared paths: %s\n' "${id}" "${class}" "${caps}" "${paths}" >&2
}

# The plugin safety preflight. Returns 1 only to refuse; everything else
# returns 0. Warning and refusal text goes to stderr (not suppressed by -q);
# nothing goes to stdout.
function check_plugin_safety() {
    # ${arr[@]+...} keeps an unset CLI_ALLOW_PLUGIN safe under `set -u`.
    local -a cli_ack=(${CLI_ALLOW_PLUGIN[@]+"${CLI_ALLOW_PLUGIN[@]}"})

    if [ "${AI_SANDBOX_SKIP_PLUGIN_CHECK:-0}" = "1" ]; then
        qecho "Skipping host plugin-conflict check (AI_SANDBOX_SKIP_PLUGIN_CHECK=1)."
        [ "${#cli_ack[@]}" -eq 0 ] || notice "Note: --allow-plugin acknowledgement not recorded: the plugin safety check was skipped (AI_SANDBOX_SKIP_PLUGIN_CHECK=1)."
        return 0
    fi

    # Mount-aware skip (mirrors do_status --test-check): under a staged $HOME
    # the container mounts the staged ~/.claude, which cannot collide with the
    # host's real one.
    if [ "${EFFECTIVE_MODE:-mirror}" = "mirror" ] && home_differs_from_canonical_system_home plugin-preflight; then
        qecho "Skipping host plugin-conflict check (\$HOME differs from the canonical system home; staged home cannot collide)."
        [ "${#cli_ack[@]}" -eq 0 ] || notice "Note: --allow-plugin acknowledgement not recorded: the plugin safety check was skipped (\$HOME differs from the canonical system home)."
        return 0
    fi

    local rows id class caps paths scan_err scan_incomplete=false
    scan_err=$(mktemp) || return 0
    rows=$(classify_loaded_ai_extensions --with-key 2>"${scan_err}" || true)
    # Re-emit the classifier's warnings unchanged; a settings-scope parse warning
    # means plugins enabled there were not scanned (warning only, never a refusal).
    if [ -s "${scan_err}" ]; then
        cat "${scan_err}" >&2
        if grep -Eq '^Warning: plugin-safety: could not parse .*/settings(\.local)?\.json; skipping$' "${scan_err}"; then
            scan_incomplete=true
        fi
    fi
    rm -f "${scan_err}"
    if [ "${scan_incomplete}" = true ]; then
        printf 'Warning: plugin-safety: the plugin scan was incomplete: a settings file could not be parsed or read, so plugins enabled there (including denylisted ones) were not checked.\n' >&2
    fi

    # Ids passed on this command line suppress their warning for this run even
    # if the store write fails; the store then binds them to the current row.
    local acked=""
    if [ "${#cli_ack[@]}" -gt 0 ]; then
        record_bound_plugin_acknowledgements "${rows}" "${cli_ack[@]}"
        acked="$(printf '%s\n' "${cli_ack[@]}")"
    fi
    acked="$(list_acknowledged_plugins)${acked:+$'\n'}${acked}"

    local safe_list="" flagged="" has_denied=false refuse=false
    local key
    while IFS=$'\t' read -r id class caps paths _ key; do
        [ -n "${id}" ] || continue
        key="${key:-${id}}"
        case "${class}" in
            safe | allowed) safe_list="${safe_list:+${safe_list}, }${id}" ;;
            denied)
                has_denied=true
                flagged="${flagged}${id}"$'\t'"${class}"$'\t'"${caps}"$'\t'"${paths}"$'\n'
                ;;
            unknown)
                # Suppressed by a legacy line (id alone) or a bound line that
                # equals this row's id, key and capabilities exactly.
                if ! printf '%s\n' "${acked}" | grep -qxF -e "${id}" -e "${id} ${key} ${caps}"; then
                    flagged="${flagged}${id}"$'\t'"${class}"$'\t'"${caps}"$'\t'"${paths}"$'\n'
                fi
                ;;
        esac
    done <<< "${rows}"

    if [ "${has_denied}" = true ] && _ps_refusal_condition "${rows}"; then
        refuse=true
    fi

    if [ "${refuse}" = true ]; then
        printf '\n' >&2
        printf 'ERROR: a denylisted plugin is loaded and a host process is a live writer. The container will not be started.\n' >&2
        printf 'Denied items:\n' >&2
        while IFS=$'\t' read -r id class caps paths; do
            [ "${class}" = "denied" ] || continue
            _ps_print_item "${id}" "${class}" "${caps}" "${paths}"
        done <<< "${flagged}"
        printf 'Live host writers (PID COMMAND):\n' >&2
        printf '%s\n' "${_PS_LIVE_WRITERS}" | sed 's/^/  /' >&2
        printf 'A plugin that keeps a database or other lock-dependent state under a path shared with the host can corrupt it when the host and the sandbox both write to it.\n' >&2
        printf 'To resolve, stop the host writers with: ai-sandbox kill-local-ai\n' >&2
        printf 'Acknowledging a denied item does not lift this refusal; only AI_SANDBOX_SKIP_PLUGIN_CHECK=1 bypasses it.\n\n' >&2
        return 1
    fi

    if [ -n "${flagged}" ]; then
        printf '\n' >&2
        printf 'Warning: loaded AI extensions may share state with the host.\n' >&2
        printf 'Safe and allowed: %s\n' "${safe_list:-(none)}" >&2
        printf 'Flagged items:\n' >&2
        while IFS=$'\t' read -r id class caps paths; do
            [ -n "${id}" ] || continue
            _ps_print_item "${id}" "${class}" "${caps}" "${paths}"
        done <<< "${flagged}"
        if [ "${has_denied}" = true ]; then
            printf 'Starting host claude while the sandbox runs will corrupt the denied items'"'"' shared state.\n' >&2
        fi
        printf 'A plugin that keeps a database or other lock-dependent state under a path shared with the host can corrupt it when the host and the sandbox both write to it.\n' >&2
        printf 'Acknowledge with --allow-plugin <id> (recorded in %s), or use --clean / static mode to avoid sharing host state.\n\n' \
            "$(plugin_ack_store_path)" >&2
    elif [ -n "${safe_list}" ]; then
        qecho "Plugin safety: safe and allowed items: ${safe_list}"
    fi
    return 0
}
