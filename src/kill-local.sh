# shellcheck shell=bash

# Kill host-side claude and claude-plugin processes that would conflict with
# plugins running inside the container.
#
# Safety contract (audit finding H7): the targets are listed first, and are
# only signalled after confirmation (interactive prompt, or -y/--yes). Without
# a TTY and without -y the command refuses (exit AI_SANDBOX_EXIT_PRECONDITION).
# --dry-run lists the targets and exits 0 without signalling anything. Only the
# PIDs confirmed up front are ever signalled: every attempt re-derives the
# current targets and signals confirmed ∩ current, never a process that
# appeared or exited after confirmation.
#
# All progress output goes to stderr via printf so it shows under the default
# QUIET=1. Retries up to 4 times, waiting 1s more on each attempt; returns
# nonzero with a survivor warning if confirmed processes are still running
# after the final attempt.

# Print "PID COMMAND" lines (sorted by PID, unique) for every host process the
# shared matcher classifies as claude or a plugin worker. Separate function so
# tests can stub the enumeration.
function _kill_local_targets() {
    gather_plugin_conflicts
    printf '%s\n%s\n' "${_PLUGIN_CONFLICTS_CLAUDE}" "${_PLUGIN_CONFLICTS_WORKERS}" \
        | awk 'NF && !seen[$1]++' | sort -n
}

# Returns 0 when stdin is a terminal. Separate function so tests can stub it.
function _kill_local_stdin_is_tty() {
    [ -t 0 ]
}

# Print "PID COMMAND" lines read on stdin, truncating each command line to the
# terminal width ($COLUMNS when numeric and sane, else 120) with an ellipsis.
function _kill_local_print_list() {
    local width="${COLUMNS:-120}"
    case "${width}" in
        ''|*[!0-9]*) width=120 ;;
    esac
    [ "${width}" -ge 40 ] || width=120
    local line pid cmd
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        pid="${line%% *}"
        cmd="${line#* }"
        if [ "${#cmd}" -gt "${width}" ]; then
            cmd="${cmd:0:$(( width - 3 ))}..."
        fi
        printf '  %s  %s\n' "${pid}" "${cmd}" >&2
    done
}

function kill_local_ai() {
    local dry_run=false arg
    for arg in "$@"; do
        case "${arg}" in
            --dry-run) dry_run=true ;;
            *)
                echo "Error: unknown argument '${arg}' for kill-local-ai (usage: ai-sandbox kill-local-ai [--dry-run] [-y])" >&2
                return "${AI_SANDBOX_EXIT_USAGE}"
                ;;
        esac
    done

    local targets
    targets=$(_kill_local_targets)
    if [ -z "${targets}" ]; then
        printf 'No host claude or plugin processes running.\n' >&2
        return 0
    fi

    # The confirmed set: PIDs only, fixed here and never re-derived.
    local confirmed count
    confirmed=$(printf '%s\n' "${targets}" | awk '{print $1}')
    count=$(printf '%s\n' "${confirmed}" | wc -l | tr -d ' ')

    printf 'The following host processes will be killed:\n' >&2
    printf '%s\n' "${targets}" | _kill_local_print_list

    if [ "${dry_run}" = "true" ]; then
        return 0
    fi

    if [ "${AUTO_YES:-false}" != "true" ]; then
        if ! _kill_local_stdin_is_tty; then
            printf 'Refusing to kill %s processes without confirmation (stdin is not a terminal).\n' "${count}" >&2
            printf 'Re-run with -y to kill them, or --dry-run to only list them.\n' >&2
            return "${AI_SANDBOX_EXIT_PRECONDITION}"
        fi
        local answer
        printf 'Kill these %s processes? [y/N] ' "${count}" >&2
        read -r answer || answer=""
        case "${answer}" in
            y|Y|yes|YES|Yes) ;;
            *)
                printf 'Aborted.\n' >&2
                return "${AI_SANDBOX_EXIT_FAILURE}"
                ;;
        esac
    fi

    local alive attempt current
    for attempt in 1 2 3 4; do
        # Re-derive at the top of EVERY attempt (including the first): signal
        # only confirmed PIDs the matcher still sees. PIDs outside the confirmed
        # set are ignored, and a confirmed PID that exited (its number possibly
        # reused by an unrelated process) is never signalled.
        current=$(_kill_local_targets | awk '{print $1}')
        alive=$(printf '%s\n' "${confirmed}" | grep -Fxf <(printf '%s\n' "${current}") || true)
        if [ -z "${alive}" ]; then
            printf 'Stopped %s processes.\n' "${count}" >&2
            return 0
        fi
        printf 'Attempt %s/4: killing host AI processes (%s)...\n' "${attempt}" "${alive//$'\n'/ }" >&2
        # shellcheck disable=SC2086 # intentional word splitting across PIDs
        kill ${alive} 2>/dev/null || true
        sleep "${attempt}"
    done

    # Final survivor check after the last kill attempt.
    current=$(_kill_local_targets | awk '{print $1}')
    alive=$(printf '%s\n' "${confirmed}" | grep -Fxf <(printf '%s\n' "${current}") || true)
    if [ -z "${alive}" ]; then
        printf 'Stopped %s processes.\n' "${count}" >&2
        return 0
    fi

    printf 'WARNING: failed to stop host AI processes after 4 attempts.\n' >&2
    printf 'Still running:\n' >&2
    # shellcheck disable=SC2086 # intentional word splitting across PIDs
    ps -o pid=,command= -p ${alive} 2>/dev/null >&2 \
        || printf '%s\n' "${alive}" >&2
    return "${AI_SANDBOX_EXIT_FAILURE}"
}
