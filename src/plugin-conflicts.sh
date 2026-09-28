# shellcheck shell=bash

# Enumerate host processes as "PID COMMAND" lines (one per process).
function _enumerate_host_processes() {
    ps -axo pid=,command= 2>/dev/null || true
}

# Classify "PID COMMAND" lines read on stdin. Pure text-in/text-out so it is
# unit-testable without real processes.
#
# Args: $1 plugins dir (e.g. ~/.claude/plugins), $2 newline-separated installed
# plugin names, $3 newline-separated plugin installPaths, $4 PID to exclude,
# $5 second PID to exclude (parent).
#
# A process's *program identity* is argv[0], or -- when argv[0] is a script
# interpreter (node, bun, deno, python*, sh, bash, zsh) -- the first non-option
# argument. A shell run with -c has no script, so its identity stays the shell.
# Only the identity is matched; later argv tokens, cwd-like paths and env-like
# tokens are never considered (that is what caused H7's false positives).
#
# Emits "claude PID COMMAND" for processes whose identity basename is `claude`,
# and "worker PID COMMAND" for identities under the plugins dir or an
# installPath, or whose basename equals an installed plugin name.
function _classify_host_ai_processes() {
    PC_PLUGINS_DIR="${1:-}" PC_NAMES="${2:-}" PC_PATHS="${3:-}" \
    awk -v self="${4:-}" -v par="${5:-}" '
        function base(p,   n, a) { n = split(p, a, "/"); return a[n] }
        function under(id, dir) {
            sub("/+$", "", dir)
            return dir != "" && index(id, dir "/") == 1
        }
        BEGIN {
            pdir = ENVIRON["PC_PLUGINS_DIR"]
            nn = split(ENVIRON["PC_NAMES"], namelist, "\n")
            np = split(ENVIRON["PC_PATHS"], pathlist, "\n")
        }
        {
            line = $0
            sub(/^[ \t]+/, "", line)
            pid = line; sub(/[ \t].*$/, "", pid)
            if (pid !~ /^[0-9]+$/ || pid == self || pid == par) next
            cmd = line; sub(/^[0-9]+[ \t]*/, "", cmd)
            nt = split(cmd, t, /[ \t]+/)
            if (nt < 1 || t[1] == "") next
            id = t[1]
            b = base(id)
            if (b ~ /^(node|bun|deno|sh|bash|zsh|python[0-9.]*)$/) {
                shell = (b ~ /^(sh|bash|zsh)$/)
                found = 0; dashc = 0
                for (i = 2; i <= nt; i++) {
                    if (t[i] == "") continue
                    if (t[i] ~ /^-/) {
                        if (shell && t[i] ~ /^-[a-zA-Z]*c[a-zA-Z]*$/) { dashc = 1; break }
                        continue
                    }
                    id = t[i]; found = 1; break
                }
                if (dashc || !found) id = t[1]
                b = base(id)
            }
            if (b == "claude") { print "claude " pid " " cmd; next }
            hit = 0
            if (under(id, pdir)) hit = 1
            for (i = 1; !hit && i <= np; i++) if (under(id, pathlist[i])) hit = 1
            for (i = 1; !hit && i <= nn; i++) if (namelist[i] != "" && b == namelist[i]) hit = 1
            if (hit) print "worker " pid " " cmd
        }'
}

# Gather host-side processes that would conflict with plugins running inside the
# container. Sets _PLUGIN_CONFLICTS_CLAUDE and _PLUGIN_CONFLICTS_WORKERS
# (newline-separated "PID COMMAND" lines; either may be empty). This is the one
# shared host-AI-process matcher, used by the preflight, `detail`, and
# `kill-local-ai`. Never emits the banner/resolution text -- that's the
# caller's job.
function gather_plugin_conflicts() {
    local classified
    classified=$(_enumerate_host_processes \
        | _classify_host_ai_processes "${HOME}/.claude/plugins" \
            "$(list_installed_plugins)" "$(list_installed_plugin_paths)" \
            "$$" "${PPID}" || true)

    _PLUGIN_CONFLICTS_CLAUDE=$(printf '%s\n' "${classified}" | sed -n 's/^claude //p')
    _PLUGIN_CONFLICTS_WORKERS=$(printf '%s\n' "${classified}" | sed -n 's/^worker //p' \
        | sort -u || true)
}

# Print the sorted unique PIDs of all host claude/plugin-worker processes.
function list_host_ai_pids() {
    gather_plugin_conflicts
    printf '%s\n%s\n' "${_PLUGIN_CONFLICTS_CLAUDE}" "${_PLUGIN_CONFLICTS_WORKERS}" \
        | awk 'NF {print $1}' | sort -un
}

# Returns 0 if any conflicts are present after gather, 1 otherwise.
function has_plugin_conflicts() {
    [ -n "${_PLUGIN_CONFLICTS_CLAUDE:-}" ] || [ -n "${_PLUGIN_CONFLICTS_WORKERS:-}" ]
}

# Check for host-side processes that would conflict with plugins running inside
# the container. Exits nonzero (with PIDs + suggested `kill` commands) on conflict.
# Bypass with AI_SANDBOX_SKIP_PLUGIN_CHECK=1.
function check_host_plugin_conflicts() {
    if [ "${AI_SANDBOX_SKIP_PLUGIN_CHECK:-0}" = "1" ]; then
        qecho "Skipping host plugin-conflict check (AI_SANDBOX_SKIP_PLUGIN_CHECK=1)."
        return 0
    fi

    gather_plugin_conflicts
    local claude_pids="${_PLUGIN_CONFLICTS_CLAUDE}"
    local worker_pids="${_PLUGIN_CONFLICTS_WORKERS}"

    if ! has_plugin_conflicts; then
        return 0
    fi

    printf '\n'
    printf 'ERROR: host processes would conflict with plugins running in the VM.\n'
    printf 'Running claude or claude plugins on both host and VM can corrupt shared\n'
    printf 'SQLite state (e.g. ~/.claude-mem). The container will not be started.\n\n'
    [ -n "${claude_pids}" ] && printf 'Host claude processes:\n%s\n\n' "${claude_pids}"
    [ -n "${worker_pids}" ] && printf 'Plugin worker processes:\n%s\n\n' "${worker_pids}"

    local all_pids
    all_pids=$(printf '%s\n%s\n' "${claude_pids}" "${worker_pids}" \
        | awk 'NF {print $1}' | sort -un | tr '\n' ' ')
    if [ -n "${all_pids}" ]; then
        printf 'To resolve, stop the offending processes. For example:\n'
        printf '  kill %s\n\n' "${all_pids}"
        printf 'or\n'
        printf '  ai-sandbox kill-local-ai\n\n'
        printf 'Or bypass with AI_SANDBOX_SKIP_PLUGIN_CHECK=1 if you know the\n'
        printf 'matches are false positives (e.g. a shell with claude in its history).\n\n'
    fi
    return 1
}
