# shellcheck shell=bash
# shellcheck disable=SC2086 # we want word splitting for 'COMPOSE_FILES'
# shellcheck disable=SC2034 # AI_SANDBOX_EXIT_* constants are the documented contract; some are reserved or consumed only by other sourced modules

# Reset (never inherit) rather than default to 1: a caller-exported QUIET
# (e.g. QUIET=0 or QUIET=yes in the invoking shell) must not leak into
# ai-sandbox's own verbosity decision. Still exported so it is visible to
# every sourced module and to `set -u` reads before parse_options runs.
# parse_options() Phase 5 (src/options.sh) is what actually decides the
# default (QUIET=0 for `detail`, QUIET=1 otherwise) once it sees this empty.
export QUIET=
# 1 only when an explicit -q/--quiet was the last of -q/-v parsed; tells
# "quiet by request" (silences notice()) apart from "quiet by default".
# Reset at source time for the same no-leak reason as QUIET.
export QUIET_REQUESTED=

# Documented exit-code contract (see "Exit codes:" in src/help.sh). Plain
# assignments, not `readonly`: unit specs re-Include the rollup, and a
# readonly re-assignment would abort the second Include.
#   1 FAILURE      general runtime failure (the default)
#   2 USAGE        command-line usage error (bad/misplaced flag, bad value or
#                  name, unknown sub-verb, unknown name, removed flag)
#   3 PRECONDITION ai-sandbox refused to proceed: a host precondition is unmet
#                  (plugin conflict, Docker daemon unavailable)
#   4 NOT_RUNNING  RESERVED for "the instance is not running"; not emitted yet
#   5 NOT_READY    the container failed to finish initializing (readiness
#                  timeout, or it stopped/halted during the wait)
AI_SANDBOX_EXIT_FAILURE=1
AI_SANDBOX_EXIT_USAGE=2
AI_SANDBOX_EXIT_PRECONDITION=3
AI_SANDBOX_EXIT_NOT_RUNNING=4
AI_SANDBOX_EXIT_NOT_READY=5

# Treats empty, unset, or non-numeric QUIET as quiet (fail-safe default),
# and works under `set -u` since ${QUIET:-1} always yields a value.
#
# Writes to stderr, not stdout (followup DfUj): informational qecho() output
# must never be able to pollute a caller's command-substitution capture of a
# function's stdout return value. resolve_github_cidrs() (src/github-ranges.sh)
# is exactly that case -- its only call site captures its own stdout via
# `AI_SANDBOX_GITHUB_CIDRS="$(resolve_github_cidrs)"` (src/index.sh), so any
# qecho() warning it emits while QUIET=0 would otherwise leak into the
# captured CIDR list. Every other qecho() call site is unaffected: stderr is
# still visible on an interactive terminal, which is all "informational
# output" ever required.
function qecho() {
    if [ "${QUIET:-1}" = "0" ]; then echo "$@" >&2; fi
}

# Notice level: shown by default and under -v, suppressed only by an explicit
# -q/--quiet (QUIET_REQUESTED=1). For things a user must not be left in the
# dark about (e.g. a multi-minute first image build). Always stderr.
function notice() {
    if [ "${QUIET_REQUESTED:-}" != "1" ]; then echo "$@" >&2; fi
}

# Resolve the directory of a script file, following symlinks to the real location.
# Takes the script path (typically $BASH_SOURCE[0]) and outputs the directory
# containing the real script (not a symlink).
function resolve_script_dir() {
    local source="${1:-.}"
    while [ -L "$source" ]; do
        local dir
        dir="$(cd -P "$(dirname "$source")" && pwd)"
        source="$(readlink "$source")"
        [[ $source != /* ]] && source="$dir/$source"
    done
    cd -P "$(dirname "$source")" && pwd
}

# Get the ai-sandbox version from package.json.
# Returns the version string (e.g., "1.0.0-alpha.0") or exits with status 1 on error.
function get_version() {
    local script_dir
    script_dir="$(resolve_script_dir "${BASH_SOURCE[0]}")"
    local pkg_json="${script_dir}/../package.json"

    if [ ! -f "$pkg_json" ]; then
        echo "Error: package.json not found at $pkg_json" 1>&2
        return 1
    fi

    local version
    version="$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$pkg_json" | head -n 1)"

    if [ -z "$version" ]; then
        echo "Error: version field not found in package.json" 1>&2
        return 1
    fi

    printf '%s\n' "$version"
}

# Returns the container name for the current SANDBOX_NAME.
# All docker inspect / docker rm -f calls that target the running container
# must use this helper rather than the literal string 'ai-sandbox'.
function sandbox_container_name() {
    printf 'ai-sandbox-%s\n' "${SANDBOX_NAME}"
}

# Return 0 if a sandbox instance container (running or stopped) already exists
# for name $1, 1 if the docker query succeeded but found no such container,
# 2 if the docker query itself failed (e.g. daemon not running/reachable).
# Factored out of src/create.sh's do_create(), which had this query inlined,
# so both the create-collision check and resolve_name_kind()
# (phase-02-profiles-resource task 002) can reuse it.
#
# The 1-vs-2 distinction matters: callers that only care about "does an
# instance definitely exist" can keep treating this as boolean (both 1 and 2
# are falsy in an `if instance_exists ...` test), but resolve_name_kind()
# needs to tell "definitely no such container" apart from "couldn't ask
# docker" so it doesn't misclassify a Docker-unreachable name as "unknown"
# (see Bug 1 in the phase-02-profiles-resource follow-up review). Unlike the
# prior `2>/dev/null || true` form, a failed `docker ps` now propagates its
# real exit status via `||` rather than being swallowed.
function instance_exists() {
    local name="${1:-}"
    local existing
    existing="$(docker ps -a \
        --filter "name=^ai-sandbox-${name}$" \
        --format '{{.Names}}' 2>/dev/null)" || return 2
    [ -n "${existing}" ]
}

# require_tools <tool>...
# Host-tool preflight: for the FIRST tool that `command -v` cannot find, print
# one actionable error on stderr (the tool, which part of ai-sandbox needs it,
# an install hint) and exit AI_SANDBOX_EXIT_PRECONDITION. Prints nothing on
# success, even under -v. Call it before the command emits any output so a
# missing tool never leaves partial output ahead of the error. Covers the CLI
# only -- check_docker() (below) is what covers a stopped daemon.
function require_tools() {
    local tool needs hint
    for tool in "$@"; do
        if command -v "${tool}" > /dev/null 2>&1; then
            continue
        fi
        case "${tool}" in
            docker)
                needs="runs sandboxes as Docker containers"
                hint="install Docker Desktop (https://www.docker.com/products/docker-desktop/)"
                ;;
            jq)
                needs="uses jq to read plugin manifests and build the persisted sandbox config"
                hint="install it with: brew install jq"
                ;;
            node)
                needs="uses Node.js to resolve profiles"
                hint="install Node.js (https://nodejs.org/, or: brew install node)"
                ;;
            *)
                needs="requires it"
                hint="install it and make sure it is on your PATH"
                ;;
        esac
        printf 'Error: required tool %s was not found on PATH. ai-sandbox %s; %s.\n' \
            "'${tool}'" "${needs}" "${hint}" >&2
        exit "${AI_SANDBOX_EXIT_PRECONDITION}"
    done
}

# require_compose_v2
# Docker Compose v2 (the `docker compose` plugin) preflight; run only for
# commands that invoke `docker compose`. Assumes `docker` itself is present
# (require_tools docker runs first). Same exit/stderr contract as require_tools.
function require_compose_v2() {
    if docker compose version > /dev/null 2>&1; then
        return 0
    fi
    printf '%s\n' "Error: Docker Compose v2 (the 'docker compose' plugin) is not available. ai-sandbox drives its containers with 'docker compose'; update Docker Desktop, or install the Compose v2 plugin (https://docs.docker.com/compose/install/)." >&2
    exit "${AI_SANDBOX_EXIT_PRECONDITION}"
}

function check_docker() {
    qecho -n "Checking docker is running... "
    if ! docker info > /dev/null 2>&1; then
        if [ "${1:-}" != "" ]; then
            qecho "$1"
        else
            qecho "NOT running."
        fi
        return 1
    fi
    qecho "confirmed."
    return 0
}

function download_tool() {
    local url=$1
    local file=$2
    if [ ! -f "${TOOL_CACHE_DIR}/${file}" ]; then
        qecho "Downloading ${file}..."
        if [ "${QUIET:-1}" = "0" ]; then
            curl -f -SL "${url}" -o "${TOOL_CACHE_DIR}"/"${file}"
        else
            curl --progress-bar -f -SL "${url}" -o "${TOOL_CACHE_DIR}"/"${file}"
        fi
    else
        qecho "${file} already exists, skipping download"
    fi
}

# Emits the docker-compose-exec flag(s) needed to forward the caller's real
# TERM into the container, so every exec-shaped verb (user-exec, root-exec,
# enter, attach) shows the caller's actual terminal capabilities instead of
# Docker's default (`TERM=xterm`, 8-colour). Degrades silently -- never
# errors -- when the caller has no TERM set: TERM_FORWARD_ARGS is left empty
# and the container falls back to today's default.
#
# Sets the global TERM_FORWARD_ARGS array rather than returning a value:
# bash 3.2 (macOS system bash, the minimum this codebase targets -- see the
# "${ARGS[@]+"${ARGS[@]}"}" idiom throughout this codebase) has no nameref
# support, so a function can't hand back an array any other way. Callers
# splice it with that same "${TERM_FORWARD_ARGS[@]+"${TERM_FORWARD_ARGS[@]}"}"
# idiom to stay `set -u`-safe when it's empty.
function term_forward_args() {
    TERM_FORWARD_ARGS=()
    if [ -n "${TERM:-}" ]; then
        TERM_FORWARD_ARGS=(-e "TERM=${TERM}")
    fi
}

# --- Host-side exec signal forwarding ---------------------------------------
#
# `docker exec` has no `--sig-proxy`, so a signal delivered to the host-side
# `ai-sandbox` process never reaches the process running inside the container:
# SIGINT was silently swallowed and SIGTERM killed the wrapper while orphaning
# the in-container process. forward_exec() below is the host half of the fix --
# it runs the caller's command through /usr/local/bin/sandbox-exec-shim
# (docker/rootfs/...), which records the in-container pid, then traps
# INT/TERM/HUP/QUIT and delivers each one into the container over a separate
# `docker compose exec -u root` round trip.
#
# Every mechanic here (the backgrounded-stdin idiom, the re-wait loop, the
# unconditional-forwarding rule, process-group delivery, the stale-container
# fallback) was settled empirically in
# plan/notes/exec-signal-forwarding-design.md; see docs/architecture.md's
# "Host-side exec signal forwarding" section for the contract summary.

AI_SANDBOX_EXEC_SHIM='/usr/local/bin/sandbox-exec-shim'
AI_SANDBOX_EXEC_PID_DIR='/run/ai-sandbox/exec-pids'
AI_SANDBOX_EXEC_SHIM_LABEL='ai.sandbox.exec-shim'
# The label's value is the shim's *protocol* version, not a boolean: an image
# built before the hardening below carries "1" and writes a bare pid, which
# the verifying helper here would (correctly) refuse on every signal. Treating
# such a container as un-shimmed routes it through the existing, documented
# pre-shim degradation -- today's direct exec plus a rebuild warning --
# instead of turning every forwarded Ctrl-C into a tampering warning.
AI_SANDBOX_EXEC_SHIM_LABEL_VALUE='2'
# 100 iterations x `sleep 0.02` ~= 2s. Bounds the in-container wait for a pid
# file that has not been written yet (a signal can arrive before the shim gets
# scheduled); measured worst case in practice is ~1 iteration.
AI_SANDBOX_EXEC_SIGNAL_RETRIES=100

# In-container signal delivery, in ONE `docker compose exec` round trip:
# bounded wait for the shim's pid file, verify the record still identifies the
# process this invocation launched, then deliver <sig> to its process GROUP,
# falling back to the bare pid. Group delivery is the point -- the forwarded
# command routinely forks (`zsh -c '...; sleep ...'`), and signalling only the
# recorded shell leaves its children running, reparented to pid 1, which is
# the orphan this whole mechanism exists to eliminate.
#
# The retry loop runs in-container rather than host-side because the pid file
# lives in the container: a host-side poll would cost a ~72ms round trip per
# iteration, this one polls at 20ms granularity for the price of one.
#
# This runs as root for every session (user-exec included), against a file in
# a world-writable (1777) directory, so it treats that file as untrusted input
# and verifies four things before it signals anything:
#
#   1. The path is a plain regular file. A symlink planted there would
#      otherwise turn this into a root-privileged read of an arbitrary file.
#   2. The record is `<pid> <start-time>`, both numeric, with pid > 1.
#      `kill -<sig> -1` means "every process I can signal", so a forged pid of
#      1 would escalate a single forwarded Ctrl-C into a container-wide kill.
#   3. /proc/<pid>'s start time still equals the recorded one -- i.e. this is
#      the same process *instance* the shim recorded, not a recycled pid and
#      not a plausible-looking number someone wrote over the record.
#   4. The process is owned by the same uid as the pid file itself. Delivery
#      is deliberately always `-u root` (the settled phase contract), so this
#      is what re-imposes the privilege bound that user would otherwise have:
#      a zane-owned pid file can only ever get a zane-owned process group
#      signalled, which zane could have done directly anyway.
#
# Exit: 0 delivered / 3 pid file failed verification / 4 nothing alive to
# signal / 5 pid file never appeared within the bound / 6 the pid-file path is
# not a regular file.
# shellcheck disable=SC2016 # this body is expanded by the in-container /bin/sh, not here
AI_SANDBOX_EXEC_SIGNAL_HELPER='f=$1; sig=$2; lim=$3; i=0
while [ "$i" -lt "$lim" ]; do
  if [ -L "$f" ]; then exit 6; fi
  if [ -e "$f" ] && [ ! -f "$f" ]; then exit 6; fi
  if [ -s "$f" ]; then
    read -r p t < "$f" || exit 3
    case "$p" in "" | *[!0-9]*) exit 3 ;; esac
    case "$t" in "" | *[!0-9]*) exit 3 ;; esac
    [ "$p" -gt 1 ] || exit 3
    read -r s 2>/dev/null < "/proc/$p/stat" || exit 4
    o=$(stat -c %u "$f" 2>/dev/null) || exit 3
    u=""
    while read -r k v _; do
      if [ "$k" = "Uid:" ]; then u=$v; break; fi
    done 2>/dev/null < "/proc/$p/status"
    [ -n "$u" ] || exit 4
    [ "$u" = "$o" ] || exit 3
    r=${s##*") "}
    [ "$r" != "$s" ] || exit 3
    set -- $r
    [ "$#" -ge 20 ] || exit 3
    [ "${20}" = "$t" ] || exit 3
    kill -"$sig" "-$p" 2>/dev/null || kill -"$sig" "$p" 2>/dev/null || exit 4
    exit 0
  fi
  sleep 0.02
  i=$((i + 1))
done
exit 5'

# Does the pid file exist, as a plain regular file? Backs the 126/127
# backstop in forward_exec(), which must not `test -e` the path directly: run
# as root, that follows a planted symlink, and the answer decides whether the
# command gets RE-RUN.
#
# Exit: 0 regular file present (the shim ran; a 126/127 is the command's own)
# / 1 nothing there (the shim never ran) / 2 present but not a regular file.
# shellcheck disable=SC2016 # this body is expanded by the in-container /bin/sh, not here
AI_SANDBOX_EXEC_PID_FILE_PROBE='f=$1
if [ -L "$f" ]; then exit 2; fi
if [ ! -e "$f" ]; then exit 1; fi
if [ ! -f "$f" ]; then exit 2; fi
exit 0'

# Per-invocation forwarding state. Globals rather than locals because the
# trap handlers installed by forward_exec() run outside its call frame.
_exec_pid_file=''
_exec_child=''
_exec_sig_fired=0
_exec_pending_sig=''
_exec_channel_used=0

# Per-invocation pid-file path. Uniqueness is what keeps concurrent
# user-execs independent (signalling one must not touch another). The charset
# is restricted to [A-Za-z0-9._-] -- all three components are digits -- so the
# path stays a single, space-free, quoting-safe argv word for both the shim's
# prune loop and the in-container signal helper.
function new_exec_pid_file() {
    printf '%s/%s-%s-%s\n' "${AI_SANDBOX_EXEC_PID_DIR}" "$$" "$(date +%s)" "${RANDOM}"
}

# Whether /usr/local/bin/sandbox-exec-shim can be relied on for this
# container: 0 the image carries the current shim protocol version, 1 the
# container exists but its image predates that version (no shim at all, or an
# older one whose pid-file records this version's helper cannot verify), 2 the
# inspect itself failed. One `docker inspect` (~15ms) against the container,
# rather than a `docker compose exec ... test -x` pre-probe (~70ms) on every
# user-exec/root-exec. Containers inherit their image's labels, so this
# reports the image the container is actually running -- not the image a
# rebuild would produce.
#
# The 1-vs-2 split matters for what the caller says out loud: 2 is almost
# always "no such container", where a rebuild-the-image warning would only
# talk over the real error the exec is about to report.
function exec_shim_label_state() {
    local label
    label="$(docker inspect -f "{{index .Config.Labels \"${AI_SANDBOX_EXEC_SHIM_LABEL}\"}}" \
        "$(sandbox_container_name)" 2>/dev/null)" || return 2
    [ "${label}" = "${AI_SANDBOX_EXEC_SHIM_LABEL_VALUE}" ]
}

function warn_no_exec_shim() {
    echo "warn: this instance is running an image built before the exec signal shim (or before its current, hardened version)." >&2
    echo "      Signals sent to ai-sandbox will not reach the in-container process." >&2
    echo "      Run 'ai-sandbox ${SANDBOX_NAME} build' and restart the instance to restore forwarding." >&2
}

# The two ways the pid-file rendezvous can come back compromised rather than
# merely late. Both are warned about (unlike a plain "nothing alive to signal"
# outcome, which is a legitimate already-exited result): the whole point of
# the verification is lost if a delivery it correctly refused looks exactly
# like a delivery that succeeded.
function warn_exec_pid_file_unverified() {
    local sig="$1"
    echo "warn: ${sig} was not delivered: the in-container pid file failed verification." >&2
    echo "      Its contents do not identify the process this invocation launched, which can indicate tampering by another process in the container." >&2
}

function warn_exec_pid_file_not_regular() {
    echo "warn: $1: the exec pid-file path is not a regular file, so it was not followed." >&2
    echo "      Another process in the container may have placed a symlink at ${_exec_pid_file}." >&2
}

# Today's direct `docker compose exec` -- no shim, no traps, no backgrounding.
# Used for a container running a pre-shim image, where forwarding is
# impossible and installing traps would be actively worse than doing nothing:
# a trap that cannot deliver would swallow the SIGTERM that currently kills
# the wrapper, turning a clean abort into a hang.
function exec_direct() {
    local user="$1"
    shift
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -u "${user}" \
        "${TERM_FORWARD_ARGS[@]+"${TERM_FORWARD_ARGS[@]}"}" ai-sandbox "$@"
}

# Trap handler for every forwarded signal. Deliberately unconditional: it
# never checks whether the compose client still looks alive before forwarding.
# An earlier draft did, and a process-group signal that killed the client
# before the handler ran made the guard suppress delivery and orphan the
# in-container process -- reproducing the exact defect this fixes. The risk it
# trades against (signalling a container pid recycled in the microseconds
# after the command finished) is not reachable in practice: in-container pids
# increment monotonically from a pool of millions.
#
# There is also no TTY gate. Forwarding SIGINT unconditionally cannot
# double-deliver, because the docker CLI puts the host terminal in raw mode
# (-isig) for the exec's duration: a typed Ctrl-C is passed through as a byte
# to the container's own line discipline and never becomes a host-side SIGINT
# at all. The trap therefore only ever fires for an out-of-band signal (a
# supervisor's `kill`), which is precisely the case that must be forwarded.
function forward_exec_signal() {
    local sig="$1" rc=0
    if [ -z "${_exec_child}" ]; then
        # Signalled between trap installation and launch: record it and let
        # launch_exec() replay it, rather than swallowing it.
        _exec_pending_sig="${sig}"
        return 0
    fi
    _exec_sig_fired=1
    _exec_channel_used=1
    # </dev/null is mandatory, not defensive: without it this exec attaches
    # the caller's stdin and swallows bytes destined for the real command.
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
        sh -c "${AI_SANDBOX_EXEC_SIGNAL_HELPER}" sh \
        "${_exec_pid_file}" "${sig}" "${AI_SANDBOX_EXEC_SIGNAL_RETRIES}" \
        </dev/null >/dev/null 2>&1 || rc=$?
    # Exit 4 -- nothing alive left to signal -- stays silent: the process
    # simply finished first, which is a normal race, not a failure. Every
    # other non-zero outcome means the signal did NOT reach its target and
    # the operator needs to know which kind of miss it was.
    case "${rc}" in
        3) warn_exec_pid_file_unverified "${sig}" ;;
        5) echo "warn: ${sig} could not be delivered; the in-container process did not record a pid in time." >&2 ;;
        6) warn_exec_pid_file_not_regular "${sig} was not delivered" ;;
    esac
    return 0
}

# EXIT-trap cleanup. Only pays the ~72ms round trip when a signal channel was
# actually opened during this invocation; making it unconditional would tax
# every single user-exec (~17% of the ~420ms end-to-end call) to delete four
# bytes. The shim cannot clean up after itself -- it `exec`s, so nothing of it
# survives to run an exit hook -- and the shim's own opportunistic prune plus
# the per-container tmpfs lifetime bound what is left behind.
function cleanup_exec_pid_file() {
    [ "${_exec_channel_used}" -eq 1 ] || return 0
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
        rm -f "${_exec_pid_file}" </dev/null >/dev/null 2>&1 || true
}

# Background the compose exec with stdin explicitly preserved, and record the
# client pid in _exec_child.
#
# `exec 3<&0` + `<&3 &` is required: bash redirects an asynchronous list's
# stdin from /dev/null when job control is off, so a bare `&` breaks every
# interactive exec outright ("cannot attach stdin to a TTY-enabled container")
# and, without a TTY, silently empties piped stdin. `set -m` is not an
# alternative -- it would move the client into its own process group and break
# the terminal-ownership relationship the raw-mode/Ctrl-C behavior depends on.
function launch_exec() {
    local user="$1"
    shift
    # Both -e flags must precede the `ai-sandbox` service name, and the pid
    # token rides `-e` rather than an argv slot precisely so "$@" reaching the
    # shim stays byte-for-byte the caller's argv (no shift, no first-argument
    # collision) -- that is what keeps the argv-passthrough opacity guarantee
    # mechanical rather than careful.
    exec 3<&0
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -u "${user}" \
        "${TERM_FORWARD_ARGS[@]+"${TERM_FORWARD_ARGS[@]}"}" \
        -e "AI_SANDBOX_EXEC_PID_FILE=${_exec_pid_file}" \
        ai-sandbox "${AI_SANDBOX_EXEC_SHIM}" "$@" <&3 &
    _exec_child=$!
    if [ -n "${_exec_pending_sig}" ]; then
        local pending="${_exec_pending_sig}"
        _exec_pending_sig=''
        forward_exec_signal "${pending}"
    fi
}

# Wait for the backgrounded client, re-waiting across trap interruptions so
# the child's real status -- not 128+sig -- is what propagates.
function supervise_exec() {
    local status=0
    while :; do
        _exec_sig_fired=0
        status=0
        wait "${_exec_child}" || status=$?
        [ "${_exec_sig_fired}" -eq 1 ] || break
        # A trap-interrupted wait never reaps the child, so a second wait is
        # both safe and required to get its real status. But if the client is
        # already gone (e.g. a process-group signal hit it too) the status in
        # hand IS the real one, and re-waiting a reaped pid makes bash print
        # "not a child of this shell" and return 127, corrupting the exit
        # code. Hence the liveness check here, after the trap-flag test --
        # never inside the handler itself.
        kill -0 "${_exec_child}" 2>/dev/null || break
    done
    return "${status}"
}

# Run one user-exec/root-exec through the signal-forwarding transport and
# return the forwarded command's real exit status.
function forward_exec() {
    local user="$1"
    shift
    local status=0 shim_state=0 probe_rc=0

    term_forward_args

    # A container started from a pre-shim image cannot record a pid, so
    # forwarding is impossible: run exactly today's direct exec rather than
    # hard-failing, warning only when the shim is genuinely the thing that's
    # missing (state 1) rather than the container itself (state 2).
    exec_shim_label_state || shim_state=$?
    if [ "${shim_state}" -ne 0 ]; then
        if [ "${shim_state}" -eq 1 ]; then
            warn_no_exec_shim
        fi
        exec_direct "${user}" "$@" || status=$?
        return "${status}"
    fi

    _exec_pid_file="$(new_exec_pid_file)"

    trap 'forward_exec_signal INT' INT
    trap 'forward_exec_signal TERM' TERM
    trap 'forward_exec_signal HUP' HUP
    trap 'forward_exec_signal QUIT' QUIT
    trap 'cleanup_exec_pid_file' EXIT

    launch_exec "${user}" "$@"
    supervise_exec || status=$?

    # Backstop for a container whose image label claims a shim it does not
    # actually have (or has non-executable): the OCI runtime fails the exec
    # with 127/126 before the shim runs, so no pid file exists and re-running
    # is safe because the command never started. A command that genuinely
    # exits 126/127 -- both legitimate user outcomes -- always leaves a pid
    # file behind, which is what makes the discriminator exact.
    #
    # The probe is a `[ -L ]`-guarded script rather than a bare `test -e`,
    # because it runs as root against a path in a world-writable directory
    # and its answer decides whether the caller's command gets run a SECOND
    # time. A planted symlink would make `test -e` follow it and answer about
    # some other file entirely -- reporting "absent" for a command that did
    # run (a silent double execution) or "present" for one that did not.
    # "Not a regular file" is therefore its own answer, and the safe response
    # to it is to say so and re-run nothing.
    if [ "${status}" -eq 127 ] || [ "${status}" -eq 126 ]; then
        docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
            sh -c "${AI_SANDBOX_EXEC_PID_FILE_PROBE}" sh "${_exec_pid_file}" \
            </dev/null >/dev/null 2>&1 || probe_rc=$?
        if [ "${probe_rc}" -eq 2 ]; then
            warn_exec_pid_file_not_regular 'the command was not re-run'
        elif [ "${probe_rc}" -ne 0 ]; then
            warn_no_exec_shim
            trap - INT TERM HUP QUIT
            status=0
            exec_direct "${user}" "$@" || status=$?
        fi
    fi

    return "${status}"
}

function start_shell() {
    # Warn the user when they're entering a container with host-Docker access
    # enabled. DOCKER_HOST is only set inside the container when the proxy
    # overlay is in play (see docker-compose.proxy.yaml), so it doubles as a
    # runtime detector.
    # shellcheck disable=SC2016 # ${DOCKER_HOST} must be expanded by the in-container shell, not the host
    local banner='if [ -n "${DOCKER_HOST:-}" ]; then printf "\033[1;33m%s\033[0m\n" "WARNING: This container is running with docker support activated. This gives the container access to docker on the host and it may be possible for the AI or another program to breakout of the container via this access." >&2; fi; '
    term_forward_args
    # 'ai-sandbox' here is the compose service name, not the container name.
    # -p "${COMPOSE_PROJECT}" scopes the exec to this instance's compose
    # project, matching every other compose invocation in the codebase
    # (e.g. src/create.sh, src/index.sh) -- without it, exec resolves against
    # the wrong default project scope for named instances and fails with
    # "service \"ai-sandbox\" is not running".
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -u ${HOST_USER} \
        "${TERM_FORWARD_ARGS[@]+"${TERM_FORWARD_ARGS[@]}"}" ai-sandbox bash -c \
        "${banner}if [ -d \"${START_DIR}\" ]; then cd \"${START_DIR}\" && exec zsh; else exec zsh; fi"
}

# Enter the just-started/updated container's shell when CMD is "enter" (a
# bare `start` leaves the container running without attaching). Extracted
# from the start/enter dispatch branch in src/index.sh so start_shell's exit
# code can be exercised directly by unit tests: a start_shell failure must
# propagate through this function rather than being swallowed.
function run_enter_shell_if_requested() {
    if [ "${CMD}" == "enter" ]; then
        start_shell
    fi
}

# Return 0 if the ai-sandbox container exists (running or stopped), 1 otherwise.
function is_container_running_or_stopped() {
    docker inspect "$(sandbox_container_name)" >/dev/null 2>&1
}

# Return 0 if the ai-sandbox container is currently in `running` state, 1 otherwise.
#
# Optional $1: a status string an earlier `docker inspect` in this same call
# chain already fetched (e.g. cleanup_stale_container()'s own
# CLEANUP_STALE_CONTAINER_STATUS, src/index.sh's start/enter arm) -- when
# passed (even as an empty string, meaning "no container"), it is trusted
# as-is and no docker-inspect round trip is made. Distinguished from "not
# passed" via `$#`, not `-z`, so an explicit empty string (the "container
# was just removed" case) is not mistaken for "no cached value, query
# fresh". Called with no argument everywhere else in this codebase, which
# preserves the original always-query behavior for those call sites.
# shellcheck disable=SC2120 # optional $1 -- most callers pass none, see above
function is_container_running() {
    local state
    if [ "$#" -ge 1 ]; then
        state="$1"
    else
        state=$(docker inspect -f '{{.State.Status}}' "$(sandbox_container_name)" 2>/dev/null) || return 1
    fi
    [ "${state}" = "running" ]
}

# Return 0 if the current SANDBOX_NAME's container has a persisted
# ai.sandbox.docker-proxy label (docker/docker-compose.yaml) of "true", 1
# otherwise (label absent/false, or no container exists yet). Single-field
# docker inspect -- the inspect itself fails when no container exists for
# SANDBOX_NAME, and that failure is treated as "false" via `|| return 1`, so
# this is naturally scoped to "a container already exists" (mirroring
# is_container_running_or_stopped()'s guard semantics) without a second,
# separate existence-check round trip.
#
# Used as an authoritative fallback for EFFECTIVE_PROXY (src/index.sh) when
# this invocation's profile resolution would otherwise say the docker
# capability is absent, even though the instance was actually created with
# it -- see that call site's comment for the full rationale.
#
# Also sets the global DOCKER_PROXY_LABEL_INSPECT_FAILED to "true" when the
# underlying docker-inspect itself failed (as opposed to succeeding and
# finding the label absent/false), "false" otherwise -- every real call
# resets it first. This function's own boolean return collapses both
# outcomes into the same "false" for most callers (EFFECTIVE_PROXY
# resolution above is one; a stub that replaces this whole function, as
# several unit tests do, is another -- the flag is simply never touched
# then, which is the correct "did not fail" default), which is the right
# reading everywhere except start_consent_gate()'s sidecar-drop abort check
# (below): a transient inspect failure at that exact call site must not be
# silently read as "no sidecar to protect" (see that function's own header
# comment), so it consults this flag instead of collapsing on the plain
# boolean.
function is_docker_proxy_label_true() {
    local label
    DOCKER_PROXY_LABEL_INSPECT_FAILED=false
    label="$(docker inspect -f \
        '{{index .Config.Labels "ai.sandbox.docker-proxy"}}' \
        "$(sandbox_container_name)" 2>/dev/null)" || { DOCKER_PROXY_LABEL_INSPECT_FAILED=true; return 1; }
    [ "${label}" = "true" ]
}

# Return 0 if the named capability is present in PROFILE_CAPABILITIES (a
# space-separated list), 1 otherwise. Matches whole tokens, not substrings.
# $1 — capability name to test for.
function profile_has_capability() {
    local want="$1" cap
    for cap in ${PROFILE_CAPABILITIES:-}; do
        [ "${cap}" = "${want}" ] && return 0
    done
    return 1
}

# Return 0 (true) if src/index.sh's restore call site should attempt
# restore_saved_config() for the given CMD, 1 (false) otherwise.
#
# Every per-instance CMD value reachable at that call site --
# PER_INSTANCE_COMMANDS (src/options.sh) minus `create`, plus any arbitrary
# word forwarded to the docker-compose passthrough branch (src/index.sh's
# final dispatch `else`) -- operates on an already-created instance, so its
# compose-file assembly (and in particular EFFECTIVE_PROXY / the docker
# capability, which gates whether docker-compose.proxy.yaml's sidecar and
# network are included) must reflect that instance's actual persisted
# composition rather than just whatever --profile flags (usually none) this
# particular invocation passed. Without this, running e.g. `delete`/`clean`/
# `stop`/`fix-ssh` with no --profile flag on a docker-capable instance
# silently drops the docker capability for that invocation's compose-file
# list, leaving the docker-socket-proxy sidecar container/network orphaned
# (stop) or only partially torn down (delete/clean), or the recreated
# container missing DOCKER_HOST (fix-ssh).
#
# restore_saved_config()'s own internal guard (CONFIG_FLAGS_PROVIDED /
# is_container_running_or_stopped) already makes it safe to call
# unconditionally for all of those CMD values, so this predicate only needs
# to exclude `create`: it deliberately provisions fresh state and already
# rejects name collisions in do_create() (src/create.sh) before a restored
# value would ever be consulted -- calling restore_saved_config() ahead of
# that check would be a harmless but pointless `docker inspect`.
# $1 -- the CMD value to test.
function should_restore_config() {
    [ "${1:-}" != "create" ]
}

# Return 0 (true) if src/index.sh's EFFECTIVE_PROXY label-fallback block
# (the container's persisted ai.sandbox.docker-proxy label overriding this
# invocation's profile-resolved EFFECTIVE_PROXY from false to true) should
# apply for the given CMD and CONFIG_FLAGS_PROVIDED, 1 (false) otherwise.
#
# The orphaned-sidecar bug that fallback protects against (phase-01/003) only
# ever manifests on the four commands that can act on an *existing* instance
# without necessarily re-specifying its original composition: stop/delete/
# clean (whose `docker compose ... stop`/`down` calls silently drop the proxy
# sidecar/network from their compose-file list when EFFECTIVE_PROXY
# incorrectly resolves false) and fix-ssh (whose --force-recreate would drop
# DOCKER_HOST from the recreated container). stop/delete/clean apply the
# fallback unconditionally: these commands tear down (or pause) whatever
# composition *actually exists*, so there is no legitimate "explicit
# invocation" story for them to override the instance's persisted label.
#
# fix-ssh/start/enter/up, by contrast, can recompose the container (fix-ssh
# and start/enter force-recreate it; up drives the compose file list
# directly), so whether *this invocation* is the one deciding composition
# turns on CONFIG_FLAGS_PROVIDED (src/options.sh), not on which of these four
# CMD values was typed: when CONFIG_FLAGS_PROVIDED is "true" (this run itself
# passed a composition-changing flag such as --profile/--mode/etc.), that
# explicit, confirmed choice must win -- including deliberately dropping the
# docker capability (docs/architecture.md's "Matches" subsection, "explicit
# invocation always wins") -- so the fallback must NOT apply, or an explicit
# `start --profile <non-docker>` / `fix-ssh --profile <non-docker>` on a
# docker-capable instance would have the label fallback silently re-grant
# network access to the docker-socket-proxy sidecar (a documented
# container-escape vector, docker/docker-compose.proxy.yaml) against the
# user's explicit intent. When CONFIG_FLAGS_PROVIDED is not "true" (a bare
# restore/resume -- restore_saved_config() decided composition, not the
# user), the fallback DOES apply: otherwise a bare `start`/`enter` against an
# instance whose persisted docker-granting profile has since become
# unresolvable would silently lose the capability again (the same
# orphaned-sidecar bug class, reintroduced for this path).
#
# Every other per-instance CMD -- create/detail/build/user-exec/root-exec/
# attach -- must NOT apply the fallback regardless of CONFIG_FLAGS_PROVIDED:
# create is excluded because it provisions fresh state (no prior container to
# read a label from -- is_docker_proxy_label_true() would always return false
# there anyway, via its own container-existence guard); detail is excluded
# because do_status() never consumes EFFECTIVE_PROXY; the rest never touch
# composition. Neither exclusion changes behavior; both just skip a provably-
# wasted docker inspect call.
# $1 -- the CMD value to test.
# $2 -- this invocation's CONFIG_FLAGS_PROVIDED value ("true" or "false");
#       only consulted for fix-ssh/start/enter/up.
function should_force_proxy_label_fallback() {
    case "${1:-}" in
        stop|delete|clean) return 0 ;;
        fix-ssh|start|enter|up) [ "${2:-}" != "true" ] ;;
        *) return 1 ;;
    esac
}

# Return 0 if $1 is a valid dotted-decimal octet (0-255, no leading zero),
# 1 otherwise. Used by netmask_to_prefix()/network_address() below to
# validate each octet before handing it to bash arithmetic ($(( ))).
# Rejecting a leading zero isn't just canonical-form pedantry: bash
# arithmetic parses a leading-zero numeral (e.g. "008") as octal, and an
# invalid octal digit (8 or 9) aborts with "value too great for base" --
# this guard keeps that string from ever reaching `$(( ))` in the first
# place, so a malformed octet fails the clean "return 1" path uniformly
# instead of also leaking a bash-internal error to stderr.
function is_octet() {
    local octet="$1"
    case "${octet}" in
        ''|*[!0-9]*) return 1 ;;
        0) return 0 ;;
        0*) return 1 ;;
    esac
    [ "${octet}" -le 255 ]
}

# Count the set bits across a dotted-decimal netmask's four octets to derive
# its CIDR prefix length (e.g. "255.255.255.0" -> "24"). Echoes the prefix
# length and returns 0 on success; returns 1 (nothing echoed) if $1 is not
# exactly four dot-separated valid octets (see is_octet() above) -- callers
# (see compute_lan_cidr() below) treat that as "detection failed", not a
# crash. Bit-counted per octet rather than looked up from a fixed table so
# any octet value 0-255 is handled uniformly (including non-contiguous
# inputs; garbage in still yields a deterministic bit count rather than an
# error).
function netmask_to_prefix() {
    local netmask="$1"
    local -a octets
    IFS='.' read -ra octets <<< "${netmask}"
    [ "${#octets[@]}" -eq 4 ] || return 1
    local octet n bits prefix=0
    for octet in "${octets[@]}"; do
        is_octet "${octet}" || return 1
        n=${octet}
        bits=0
        while [ "${n}" -gt 0 ]; do
            bits=$((bits + (n & 1)))
            n=$((n >> 1))
        done
        prefix=$((prefix + bits))
    done
    printf '%s' "${prefix}"
}

# Bitwise-AND a dotted-decimal IP address with a dotted-decimal netmask,
# octet by octet, to derive the network address (e.g. "192.168.1.42" +
# "255.255.255.0" -> "192.168.1.0"). Echoes the network address and returns
# 0 on success; returns 1 (nothing echoed) if either $1 or $2 is not exactly
# four dot-separated valid octets (see is_octet() above).
function network_address() {
    local ip="$1" netmask="$2"
    local -a ip_octets mask_octets
    IFS='.' read -ra ip_octets <<< "${ip}"
    IFS='.' read -ra mask_octets <<< "${netmask}"
    [ "${#ip_octets[@]}" -eq 4 ] && [ "${#mask_octets[@]}" -eq 4 ] || return 1
    local i octet_val mask_val
    local -a result=()
    for i in 0 1 2 3; do
        octet_val="${ip_octets[$i]}"
        mask_val="${mask_octets[$i]}"
        is_octet "${octet_val}" || return 1
        is_octet "${mask_val}" || return 1
        result+=( "$(( octet_val & mask_val ))" )
    done
    printf '%s.%s.%s.%s' "${result[0]}" "${result[1]}" "${result[2]}" "${result[3]}"
}

# --- --allow-egress spec validation -------------------------------------
# Shared by src/options.sh's --allow-egress flag parser (fresh CLI input,
# per-failure-mode error messages) and restore_saved_config() below
# (restored ai.sandbox.config docker-label input, generic warn-and-drop) so
# both sites apply byte-for-byte the same rules. Factored into functions
# rather than duplicated inline the way --add-marketplace's simple scheme
# check is duplicated (see restore_saved_config()'s saved_marketplaces
# handling) because this check is materially more involved (colon-count +
# port-range + three-way host-format check) -- two independently
# hand-maintained copies of that would risk silently drifting apart, and a
# diverging restore-time check would let an invalid egress spec reach Task
# 002's container-init-time firewall-rule application.

# Return 0 if $1 is a syntactically valid dotted-decimal IPv4 address (four
# dot-separated valid octets -- see is_octet() above), 1 otherwise.
function is_valid_ipv4_literal() {
    local addr="$1"
    # Anchor-match the whole string against a strict 4-octet shape first.
    # Bash's `read -a` silently drops a single trailing empty field (e.g.
    # IFS='.' read -ra octets <<< "1.2.3.4." yields 4 elements, not 5), so a
    # naive split-and-count on a string with a trailing dot would incorrectly
    # pass. This regex anchor rejects that (and any other non-4-octet shape)
    # up front before the per-octet range checks below ever run.
    [[ "${addr}" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
    local -a octets
    IFS='.' read -ra octets <<< "${addr}"
    [ "${#octets[@]}" -eq 4 ] || return 1
    local octet
    for octet in "${octets[@]}"; do
        is_octet "${octet}" || return 1
    done
    return 0
}

# Return 0 if $1 is a syntactically valid IPv4 CIDR (a.b.c.d/n -- exactly one
# '/', a valid IPv4 literal address part, and a prefix length 0-32), 1
# otherwise.
function is_valid_ipv4_cidr() {
    local cidr="$1" slash_count addr prefix
    slash_count="$(grep -o '/' <<< "${cidr}" | wc -l | tr -d ' ')"
    [ "${slash_count}" -eq 1 ] || return 1
    addr="${cidr%%/*}"
    prefix="${cidr##*/}"
    is_valid_ipv4_literal "${addr}" || return 1
    [[ "${prefix}" =~ ^[0-9]{1,2}$ ]] || return 1
    [ "${prefix}" -le 32 ]
}

# Return 0 if $1 matches the --allow-egress task doc's "basic hostname
# regex" (letters, digits, hyphens, and dots only; non-empty; no spaces or
# other characters). Deliberately shallow -- no RFC 1123 label structure, no
# leading/trailing-dot rejection, no DNS resolution -- Task 002
# (002-wire-allow-egress-into-firewall.md) is responsible for any deeper
# validation, at container-init time.
function is_valid_egress_hostname() {
    local host="$1"
    [[ "${host}" =~ ^[A-Za-z0-9.-]+$ ]]
}

# Return 0 if $1 is a valid --allow-egress host-part: an IPv4 literal, an
# IPv4 CIDR, or a basic hostname (checked in that order -- a bare IPv4
# literal also matches the loose hostname regex above, so IPv4/CIDR are
# tried first to classify it correctly). A dotted-quad-shaped string (four
# dot-separated all-digit groups, e.g. "999.1.1.1", optionally with one
# trailing dot, e.g. "1.2.3.4.") that fails strict IPv4 validation is
# rejected outright rather than falling through to the loose hostname regex,
# which would otherwise silently accept an out-of-range octet -- or a
# malformed trailing-dot literal, which the loose hostname charset check
# alone can't distinguish from a genuine (if unusual) hostname -- as an
# opaque "hostname". Both are almost certainly a typo'd IP literal, not a
# genuine hostname.
function is_valid_egress_host() {
    local host="$1"
    is_valid_ipv4_literal "${host}" && return 0
    is_valid_ipv4_cidr "${host}" && return 0
    if [[ "${host}" =~ ^[0-9]+(\.[0-9]+){3}\.?$ ]]; then
        return 1
    fi
    is_valid_egress_hostname "${host}"
}

# Return 0 if $1 is a valid --allow-egress port -- an integer 1-65535. The
# {1,5} digit bound keeps an absurdly long digit string from ever reaching
# the `[ -le ]` numeric comparison below, where bash's test builtin would
# abort with an "integer expected" error rather than a clean validation
# failure (65535 is 5 digits, so 5 is the natural bound).
function is_valid_egress_port() {
    local port="$1"
    [[ "${port}" =~ ^[0-9]{1,5}$ ]] || return 1
    [ "${port}" -ge 1 ] && [ "${port}" -le 65535 ]
}

# Return 0 if $1 is a fully valid --allow-egress spec
# (<host-or-ip-or-cidr>:<port>): exactly one ':' separating a valid host part
# (is_valid_egress_host()) from a valid port part (is_valid_egress_port()).
# Used by restore_saved_config() below to re-validate a restored spec as a
# single pass/fail check (see the file header comment on this block).
function is_valid_allow_egress_spec() {
    local spec="$1" colon_count host port
    colon_count="$(grep -o ':' <<< "${spec}" | wc -l | tr -d ' ')"
    [ "${colon_count}" -eq 1 ] || return 1
    host="${spec%%:*}"
    port="${spec##*:}"
    is_valid_egress_port "${port}" || return 1
    is_valid_egress_host "${host}"
}

# --- --add-host spec validation ------------------------------------------
# Shared by src/options.sh's --add-host flag parser (fresh CLI input,
# per-failure-mode error messages) and restore_saved_config()'s
# defense-in-depth re-validation of a restored ai.sandbox.config label (task
# 003) so both sites apply byte-for-byte the same rules -- same sharing
# pattern as the --allow-egress block above.

# Return 0 if $1 (a --add-host name part, already syntactically validated by
# is_valid_egress_hostname()) is the reserved name "host.docker.internal",
# case-insensitively (DNS names are case-insensitive, and the collision this
# guards against is resolver-level, not string-level).
#
# docker/docker-compose.yaml's base file already statically maps this exact
# name to the container's host-gateway IP via its own
# `extra_hosts: - "host.docker.internal:host-gateway"` entry. A caller
# supplying `--add-host host.docker.internal:<ip>` would land as a *second*,
# conflicting /etc/hosts line for the same name once merged with the
# generated override -- Compose's extra_hosts lists APPEND across `-f` files
# rather than replace (empirically confirmed -- see src/volume-override.sh's
# file-header comment), and which line a given resolver treats as primary is
# not reliably controlled (observed /etc/hosts ordering did not match simple
# base-then-override concatenation order). Worse, the host-access
# capability's firewall ACCEPT-chain (docker/init-firewall.sh) is built by
# resolving that exact same name (`getent ahostsv4 host.docker.internal`, in
# the shared network namespace with this container's firewall-init sidecar),
# so the collision can indeterminately retarget which IP host-access's
# firewall rule opens. Rejected outright at parse/restore time (see callers)
# rather than accepted-then-warned, since there is no safe way to reconcile
# the collision after the fact.
#
# `tr` rather than bash 4's `${var,,}` lowercasing -- this project targets
# macOS's stock bash 3.2 (see CLAUDE.md: "macOS-first bash CLI").
function is_reserved_add_host_name() {
    local name_lc
    name_lc="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    [ "${name_lc}" = "host.docker.internal" ]
}

# Return 0 if $1 is a fully valid --add-host spec (<name>:<ip>): exactly one
# ':' separating a valid hostname (is_valid_egress_hostname()) that is not
# the reserved name (is_reserved_add_host_name()) from a valid IPv4 literal
# (is_valid_ipv4_literal()). Unlike --allow-egress's host part, --add-host's
# ip part must be a bare IPv4 literal specifically -- no CIDR, no hostname --
# since it is placed verbatim into the container's /etc/hosts (or
# equivalent), so is_valid_ipv4_literal() is used directly rather than the
# more permissive is_valid_egress_host().
function is_valid_add_host_spec() {
    local spec="$1" colon_count name ip
    colon_count="$(grep -o ':' <<< "${spec}" | wc -l | tr -d ' ')"
    [ "${colon_count}" -eq 1 ] || return 1
    name="${spec%%:*}"
    ip="${spec##*:}"
    is_valid_egress_hostname "${name}" || return 1
    is_reserved_add_host_name "${name}" && return 1
    is_valid_ipv4_literal "${ip}"
}

# Compute the host's primary LAN CIDR on macOS: the default-route
# interface's IP/netmask (via `route get default` + `ipconfig`), converted
# to network/prefixlen notation (e.g. "192.168.1.0/24"). Echoes the CIDR on
# success. Only meant to be called when the lan-access capability is active
# (see src/index.sh) -- avoids the route/ipconfig cost on every invocation,
# same rationale as the sibling host-access capability's lsof avoidance.
#
# Fails soft by design (plan/phase-02-network-capabilities/005-*.md
# Requirement 1): every failure path (no default route, VPN-only interface,
# unresolvable IP/netmask, unrecognized netmask, non-macOS host) logs a
# warning to stderr and echoes nothing, returning 0 -- a missing LAN CIDR
# must not block container start. Callers treat an empty result as "no rule
# to add", not an error.
#
# macOS-only: `route get default` / `ipconfig` have no portable Linux
# equivalent (`ip route` / `ip addr` would be the Linux analog) -- flagged
# explicitly here per Requirement 4 rather than silently producing an empty
# result with no explanation on Linux.
function compute_lan_cidr() {
    if [ "$(uname)" != "Darwin" ]; then
        echo "Warning: lan-access: host-side LAN CIDR detection (route get default / ipconfig) is macOS-only; AI_SANDBOX_LAN_CIDR left empty on this platform" >&2
        return 0
    fi

    local iface ip_addr netmask prefix network
    iface="$(route get default 2>/dev/null | awk '/interface:/{print $2}')" || true
    if [ -z "${iface}" ]; then
        echo "Warning: lan-access: could not determine the host's default-route interface (no default route? VPN-only?); AI_SANDBOX_LAN_CIDR left empty" >&2
        return 0
    fi

    ip_addr="$(ipconfig getifaddr "${iface}" 2>/dev/null)" || true
    netmask="$(ipconfig getoption "${iface}" subnet_mask 2>/dev/null)" || true
    if [ -z "${ip_addr}" ] || [ -z "${netmask}" ]; then
        echo "Warning: lan-access: could not determine IP address/subnet mask for interface '${iface}'; AI_SANDBOX_LAN_CIDR left empty" >&2
        return 0
    fi

    prefix="$(netmask_to_prefix "${netmask}")" || true
    if [ -z "${prefix}" ]; then
        echo "Warning: lan-access: unrecognized subnet mask '${netmask}' for interface '${iface}'; AI_SANDBOX_LAN_CIDR left empty" >&2
        return 0
    fi

    network="$(network_address "${ip_addr}" "${netmask}")" || true
    if [ -z "${network}" ]; then
        echo "Warning: lan-access: could not compute a network address from '${ip_addr}'/'${netmask}'; AI_SANDBOX_LAN_CIDR left empty" >&2
        return 0
    fi

    printf '%s/%s\n' "${network}" "${prefix}"
}

# Security-load-bearing predicate for do_status()'s STATUS_TEST_CHECK branch
# (src/status.sh) -- NOT a general-purpose "is HOME overridden" helper.
# Returns success (0) only when this invocation's effective $HOME is
# demonstrably NOT the live session's real system home directory, so the
# caller can safely conclude there is no possible collision with the real
# session's own ~/.claude / ~/.claude-mem state. Deliberately compares
# against the OS's canonical home directory for the current user (via
# `dscl`) rather than trusting $HOME alone: $HOME is just an env var, so
# comparing it to itself (or to some other env-derived value) would let a
# caller trivially "pass" this check by exporting a throwaway $HOME while
# still mirroring the real profile through some other path. `dscl` reads the
# system's own user-record database, which an ordinary process cannot
# rewrite by setting an env var. `dscl`/`id` are invoked by absolute path
# (`/usr/bin/dscl`, `/usr/bin/id`) rather than bare name, so a `$PATH` entry
# ahead of `/usr/bin` shimming either binary can't substitute a spoofed
# result -- otherwise the anti-spoofing property above would not hold.
# Both sides of the comparison are canonicalized to a resolved, physical
# path (`cd ... && pwd -P`; BSD `readlink` on this project's macOS-first
# target has no `-f`, so `pwd -P` is the portable idiom -- same precedent as
# compute_lan_cidr() above) before comparing, so a path alias -- a symlink,
# an alternate mount path for the same volume, a trailing slash, or (since
# most macOS installs default to a case-insensitive, case-preserving APFS
# volume) a letter-case variation -- can't make $HOME and canonical_home
# reference the same real directory while comparing unequal as raw strings.
# Returns failure (1, treat as "not demonstrably different" -- callers must
# fall back to the existing, unconditional behavior) when the comparison
# can't be made at all: non-macOS (dscl unavailable; macOS-only, same
# precedent as compute_lan_cidr() above), a `dscl` lookup failure, or either
# side failing to canonicalize (e.g. the directory doesn't exist).
# Optional $1 is the caller label used as the warning prefix ("Warning:
# <label>: ..."); it defaults to "test-check" (the `detail --test-check`
# caller) so that path is unchanged. Other callers pass their own label.
function home_differs_from_canonical_system_home() {
    local label="${1-test-check}"
    if [ "$(uname)" != "Darwin" ]; then
        echo "Warning: ${label}: host-side canonical-home detection (dscl) is macOS-only; cannot verify \$HOME is safely non-canonical on this platform" >&2
        return 1
    fi

    local user canonical_home
    user="$(/usr/bin/id -un)"
    # shellcheck disable=SC2016 # single-quoted '{print $2}' is awk syntax, not a shell variable to expand
    canonical_home="$(/usr/bin/dscl . -read "/Users/${user}" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
    if [ -z "${canonical_home}" ]; then
        echo "Warning: ${label}: could not determine the canonical system home directory for user '${user}' via dscl; cannot verify \$HOME is safely non-canonical" >&2
        return 1
    fi

    local resolved_home resolved_canonical_home
    resolved_home="$(cd "${HOME}" 2>/dev/null && pwd -P)"
    if [ -z "${resolved_home}" ]; then
        echo "Warning: ${label}: could not resolve \$HOME ('${HOME}') to a physical path; cannot verify it is safely non-canonical" >&2
        return 1
    fi
    resolved_canonical_home="$(cd "${canonical_home}" 2>/dev/null && pwd -P)"
    if [ -z "${resolved_canonical_home}" ]; then
        echo "Warning: ${label}: could not resolve the canonical system home directory ('${canonical_home}') to a physical path; cannot verify \$HOME is safely non-canonical" >&2
        return 1
    fi

    [ "${resolved_home}" != "${resolved_canonical_home}" ]
}

# Restore PROFILES / MODE_OVERRIDE / NO_ISOLATE_CONFIG / CLEAN_SLATE /
# CLI_MARKETPLACES / CLI_PLUGINS / CLI_ENABLE_ALL / CLI_ALLOW_EGRESS /
# STATIC_PLAYGROUND / CLI_ADD_HOST / CLAUDE_CREDENTIALS -- the complete
# eleven-dimension config-input
# record (see plan/notes/config-persistence-design.md; allow_egress is the
# eighth dimension, added alongside the original seven, static_playground is
# the ninth, add_host is the tenth, and claude_credentials is the eleventh)
# -- from the single ai.sandbox.config
# label saved on the container at `create` time, when the current invocation
# didn't pass any config-changing flags itself. Called for every CMD except
# `create` (see should_restore_config()) -- broadened from the original
# bare-`start`/`enter`-only trigger, since every other per-instance command
# (`stop`, `delete`, `clean`, `fix-ssh`, `build`, `user-exec`, `root-exec`,
# `attach`, `detail`, `up`, and the docker-compose passthrough) also acts on
# an already-created instance and needs its compose-file assembly to reflect
# that instance's actual persisted composition, not just whatever flags
# (usually none) this particular invocation passed. When
# CONFIG_FLAGS_PROVIDED is "true" (i.e.
# --profile/--mode/--no-isolate-config/--add-marketplace/--enable-plugin/
# --enable-all/--clean/--allow-egress/--static-playground/--add-host was
# explicitly passed this run) or no container exists yet, returns
# immediately without touching any of the eleven globals, so the explicit
# flags on the current invocation always win. CLAUDE_CREDENTIALS has no flag
# of its own (its input is the AI_SANDBOX_CLAUDE_TOKEN_FILE environment
# variable), so it is not part of CONFIG_FLAGS_PROVIDED; a run that supplies a
# token still wins, because resolve_claude_credentials_dimension()
# (src/claude-credentials.sh) gives a freshly-supplied token precedence over
# whatever this function restored.
#
# No fallback of any kind: only the single ai.sandbox.config label is read.
# When the label is absent or empty -- including on any container created
# before this label existed -- the function does nothing further. This is an
# explicit product decision (design note Sec 2.5/2.6: no external users yet, a
# single label-based config regime is preferred over supporting two), not a
# gap to guard against.
# shellcheck disable=SC2034 # PROFILES/MODE_OVERRIDE/NO_ISOLATE_CONFIG/CLEAN_SLATE/CLI_MARKETPLACES/CLI_PLUGINS/CLI_ENABLE_ALL/CLI_ALLOW_EGRESS/STATIC_PLAYGROUND/CLI_ADD_HOST/CLAUDE_CREDENTIALS are globals consumed downstream by src/index.sh (profile-resolution, EFFECTIVE_MODE, CLI-merge, and credential-dimension phases), not local to this function
function restore_saved_config() {
    if [ "${CONFIG_FLAGS_PROVIDED}" != "true" ] && is_container_running_or_stopped; then
        local ctr_name saved_config_b64 saved_config_json
        local saved_profiles saved_mode saved_no_isolate saved_clean
        local saved_marketplaces saved_plugins saved_enable_all saved_allow_egress
        local saved_static_playground saved_add_host saved_claude_credentials
        local saved_marketplaces_count saved_plugins_count saved_allow_egress_count saved_add_host_count
        ctr_name="$(sandbox_container_name)"
        saved_config_b64="$(docker inspect -f \
            '{{index .Config.Labels "ai.sandbox.config"}}' \
            "${ctr_name}" 2>/dev/null || true)"
        [ -n "${saved_config_b64}" ] || return 0

        # Defense-in-depth size bound (followup qVbA): the label is only
        # writable at container-create time by the host process itself, so
        # the practical risk here is low, but bound it anyway before
        # base64-decoding/jq-parsing. 16KB is generously larger than any real
        # ten-field config record (profiles/mode/marketplaces/plugins/
        # allow_egress/static_playground/add_host are short strings/lists/
        # booleans) could ever produce. An oversized value is treated the
        # same as an absent label -- nothing to restore -- rather than
        # erroring.
        local max_config_b64_len=16384
        [ "${#saved_config_b64}" -le "${max_config_b64_len}" ] || return 0

        saved_config_json="$(printf '%s' "${saved_config_b64}" | base64 -d 2>/dev/null || true)"
        [ -n "${saved_config_json}" ] || return 0

        # Extract each field with its own jq call (one per input dimension) so
        # every value is independently guarded rather than packed into a
        # delimited line -- packing risks a delimiter collision (and, with
        # whitespace-class separators like tab, bash `read`'s IFS collapses
        # leading/trailing empty fields, silently shifting values). Lists are
        # joined with '|' (not ',') so entries such as marketplace URLs that
        # may contain a comma pass through correctly -- same convention as
        # AI_SANDBOX_MARKETPLACES in src/index.sh. Booleans are tested against
        # `null` explicitly (rather than jq's `//` operator) because `//`
        # treats a `false` value itself as absent, which would otherwise make
        # an explicitly-saved `false` indistinguishable from a missing field.
        #
        # The join('|')/`IFS='|' read -ra` round-trip used for marketplaces,
        # plugins, and allow_egress below is itself not count-preserving: an
        # entry that itself contains a literal '|' (e.g. `["a|b", "c"]`)
        # joins to "a|b|c" and splits back into three entries instead of two,
        # silently changing the restored set (followup YjnD). Guard against
        # this by also capturing each list's original `length` here and
        # comparing it against the split result's element count at the
        # restore site below; a mismatch means the round-trip is corrupted
        # and the whole list is dropped (fail closed) rather than trusting a
        # split that can no longer be mapped back to the original entries.
        saved_profiles="$(printf '%s' "${saved_config_json}" | jq -r '(.profiles // []) | join("|")' 2>/dev/null || true)"
        saved_mode="$(printf '%s' "${saved_config_json}" | jq -r '.mode // ""' 2>/dev/null || true)"
        saved_no_isolate="$(printf '%s' "${saved_config_json}" | jq -r 'if .no_isolate_config == null then "" else (.no_isolate_config | tostring) end' 2>/dev/null || true)"
        saved_clean="$(printf '%s' "${saved_config_json}" | jq -r 'if .clean_slate == null then "" else (.clean_slate | tostring) end' 2>/dev/null || true)"
        saved_marketplaces="$(printf '%s' "${saved_config_json}" | jq -r '(.marketplaces // []) | join("|")' 2>/dev/null || true)"
        saved_marketplaces_count="$(printf '%s' "${saved_config_json}" | jq -r '(.marketplaces // []) | length' 2>/dev/null || true)"
        saved_plugins="$(printf '%s' "${saved_config_json}" | jq -r '(.plugins // []) | join("|")' 2>/dev/null || true)"
        saved_plugins_count="$(printf '%s' "${saved_config_json}" | jq -r '(.plugins // []) | length' 2>/dev/null || true)"
        saved_enable_all="$(printf '%s' "${saved_config_json}" | jq -r 'if .enable_all_plugins == null then "" else (.enable_all_plugins | tostring) end' 2>/dev/null || true)"
        saved_allow_egress="$(printf '%s' "${saved_config_json}" | jq -r '(.allow_egress // []) | join("|")' 2>/dev/null || true)"
        saved_allow_egress_count="$(printf '%s' "${saved_config_json}" | jq -r '(.allow_egress // []) | length' 2>/dev/null || true)"
        saved_static_playground="$(printf '%s' "${saved_config_json}" | jq -r 'if .static_playground == null then "" else (.static_playground | tostring) end' 2>/dev/null || true)"
        saved_add_host="$(printf '%s' "${saved_config_json}" | jq -r '(.add_host // []) | join("|")' 2>/dev/null || true)"
        saved_add_host_count="$(printf '%s' "${saved_config_json}" | jq -r '(.add_host // []) | length' 2>/dev/null || true)"
        saved_claude_credentials="$(printf '%s' "${saved_config_json}" | jq -r 'if .claude_credentials == null then "" else (.claude_credentials | tostring) end' 2>/dev/null || true)"

        if [ -n "${saved_profiles}" ]; then
            # Re-validate that each restored profile name still resolves via
            # the same three discovery locations profile-installer.js's
            # findProfile() checks (profile_exists(), src/profiles.sh) --
            # mirrors the marketplace-scheme re-validation a few lines below.
            # A profile that resolved fine at `create` time can go stale
            # later (deleted, renamed, or a project-local profile only
            # resolvable relative to the create-time CWD). Without this
            # check, restoring an unresolvable name verbatim makes
            # bin/profile-installer.js's loadProfile() call die() ->
            # process.exit(1), and src/index.sh's
            # `PROFILE_INSTALLER_OUTPUT="$(node ...)" || exit $?` propagates
            # that failure, hard-aborting the whole invocation before CMD
            # dispatch is ever reached -- including delete/clean/stop, the
            # exact commands a user needs when an instance is broken. Drop
            # (with a warning) any entry that doesn't resolve, rather than
            # restoring it verbatim; when every restored name is dropped,
            # PROFILES stays unset and profile-installer.js falls back to its
            # own default-profile resolution (config.yaml, else [base,
            # mirror]) instead of failing.
            #
            # Note: profile_exists() deliberately rejects symlinked profile
            # files (src/profiles.sh) as a security guard, while
            # bin/profile-installer.js's findProfile() follows symlinks and
            # would load the same path -- so a restored name that only
            # resolves via a symlink is spuriously dropped here even though
            # profile-installer.js would have loaded it fine. Safe direction
            # (over-conservative fallback, not a crash); left as-is.
            local _restored_profiles _validated_profiles=() _prof
            IFS='|' read -ra _restored_profiles <<< "${saved_profiles}"
            for _prof in "${_restored_profiles[@]}"; do
                if profile_exists "${_prof}"; then
                    _validated_profiles+=("${_prof}")
                else
                    echo "Warning: dropping restored profile '${_prof}' -- no longer found in any search location (./profiles, \${XDG_CONFIG_HOME:-\$HOME/.config}/ai-sandbox/profiles, or the bundled profiles/ dir); falling back to default profile resolution" 1>&2
                fi
            done
            if [ "${#_validated_profiles[@]}" -gt 0 ]; then
                PROFILES=("${_validated_profiles[@]}")
            fi
        fi
        if [ -n "${saved_mode}" ]; then
            MODE_OVERRIDE="${saved_mode}"
        fi
        if [ -n "${saved_no_isolate}" ]; then
            NO_ISOLATE_CONFIG="${saved_no_isolate}"
        fi
        if [ -n "${saved_clean}" ]; then
            CLEAN_SLATE="${saved_clean}"
        fi
        if [ -n "${saved_marketplaces}" ]; then
            # Re-validate the https://|file:// scheme constraint here too --
            # src/options.sh's --add-marketplace parser enforces it on
            # freshly-typed input, but a restored value comes from a
            # persisted docker label rather than this run's CLI args, so it
            # must be independently checked before being trusted. Drop (with
            # a warning) any entry that doesn't match, rather than restoring
            # it verbatim.
            local _restored_mp _validated_marketplaces=() _mp
            IFS='|' read -ra _restored_mp <<< "${saved_marketplaces}"
            if [ "${#_restored_mp[@]}" -ne "${saved_marketplaces_count:-0}" ]; then
                # Count-preserving check (followup YjnD): a literal '|' inside
                # a saved marketplace ref makes the join/split round-trip
                # produce more entries than the original JSON array had, and
                # there is no way to recover which split pieces belonged
                # together. Fail closed on the whole list rather than
                # restoring a set of entries that don't match what was saved.
                echo "Warning: dropping all restored marketplaces -- '|'-split produced ${#_restored_mp[@]} entries but the saved config had ${saved_marketplaces_count:-0}, indicating a literal '|' in an entry corrupted the round-trip" 1>&2
                _restored_mp=()
            fi
            for _mp in "${_restored_mp[@]}"; do
                case "${_mp}" in
                    https://*|file://*)
                        _validated_marketplaces+=("${_mp}")
                        ;;
                    *)
                        echo "Warning: dropping restored marketplace ref with invalid scheme (must be https:// or file://): '${_mp}'" 1>&2
                        ;;
                esac
            done
            if [ "${#_validated_marketplaces[@]}" -gt 0 ]; then
                CLI_MARKETPLACES=("${_validated_marketplaces[@]}")
            fi
        fi
        if [ -n "${saved_plugins}" ]; then
            local _restored_plugins
            IFS='|' read -ra _restored_plugins <<< "${saved_plugins}"
            if [ "${#_restored_plugins[@]}" -eq "${saved_plugins_count:-0}" ]; then
                CLI_PLUGINS=("${_restored_plugins[@]}")
            else
                # Count-preserving check (followup YjnD): see the identical
                # rationale on saved_marketplaces above -- a literal '|' in a
                # saved plugin name corrupts the join/split round-trip, so
                # drop the whole list (fail closed) rather than restore a
                # split that no longer maps to the saved entries.
                echo "Warning: dropping all restored plugins -- '|'-split produced ${#_restored_plugins[@]} entries but the saved config had ${saved_plugins_count:-0}, indicating a literal '|' in an entry corrupted the round-trip" 1>&2
            fi
        fi
        if [ -n "${saved_enable_all}" ]; then
            CLI_ENABLE_ALL="${saved_enable_all}"
        fi
        if [ -n "${saved_allow_egress}" ]; then
            # Re-validate each restored spec against
            # is_valid_allow_egress_spec() (same rationale as
            # saved_marketplaces above: a restored value comes from a
            # persisted docker label rather than this run's CLI args, so it
            # must be independently checked before being trusted). Drop
            # (with a warning) any entry that doesn't validate, rather than
            # restoring it verbatim.
            local _restored_ae _validated_allow_egress=() _ae
            IFS='|' read -ra _restored_ae <<< "${saved_allow_egress}"
            if [ "${#_restored_ae[@]}" -ne "${saved_allow_egress_count:-0}" ]; then
                # Count-preserving check (followup YjnD): see the identical
                # rationale on saved_marketplaces above -- a literal '|' in a
                # saved --allow-egress spec corrupts the join/split
                # round-trip, so drop the whole list (fail closed) rather
                # than restore a split that no longer maps to the saved
                # entries.
                echo "Warning: dropping all restored --allow-egress specs -- '|'-split produced ${#_restored_ae[@]} entries but the saved config had ${saved_allow_egress_count:-0}, indicating a literal '|' in an entry corrupted the round-trip" 1>&2
                _restored_ae=()
            fi
            for _ae in "${_restored_ae[@]}"; do
                if is_valid_allow_egress_spec "${_ae}"; then
                    _validated_allow_egress+=("${_ae}")
                else
                    echo "Warning: dropping restored --allow-egress spec that failed validation: '${_ae}'" 1>&2
                fi
            done
            if [ "${#_validated_allow_egress[@]}" -gt 0 ]; then
                CLI_ALLOW_EGRESS=("${_validated_allow_egress[@]}")
            fi
        fi
        if [ -n "${saved_static_playground}" ]; then
            STATIC_PLAYGROUND="${saved_static_playground}"
        fi
        if [ -n "${saved_add_host}" ]; then
            # Re-validate each restored spec against is_valid_add_host_spec()
            # (same rationale as saved_allow_egress above: a restored value
            # comes from a persisted docker label rather than this run's CLI
            # args, so it must be independently checked before being
            # trusted). Drop (with a warning) any entry that doesn't
            # validate, rather than restoring it verbatim.
            local _restored_ah _validated_add_host=() _ah
            IFS='|' read -ra _restored_ah <<< "${saved_add_host}"
            if [ "${#_restored_ah[@]}" -ne "${saved_add_host_count:-0}" ]; then
                # Count-preserving check: same rationale as saved_allow_egress
                # above -- a literal '|' in a saved spec corrupts the
                # join/split round-trip, so fail closed.
                echo "Warning: dropping all restored --add-host specs -- '|'-split produced ${#_restored_ah[@]} entries but the saved config had ${saved_add_host_count:-0}, indicating a literal '|' in an entry corrupted the round-trip" 1>&2
                _restored_ah=()
            fi
            for _ah in "${_restored_ah[@]}"; do
                if is_valid_add_host_spec "${_ah}"; then
                    _validated_add_host+=("${_ah}")
                else
                    echo "Warning: dropping restored --add-host spec that failed validation: '${_ah}'" 1>&2
                fi
            done
            if [ "${#_validated_add_host[@]}" -gt 0 ]; then
                CLI_ADD_HOST=("${_validated_add_host[@]}")
            fi
        fi
        if [ -n "${saved_claude_credentials}" ]; then
            # A plain boolean, restored the same way as clean_slate /
            # static_playground above (no re-validation pass: there is no
            # spec syntax to check, and every consumer tests it with
            # `= "true"`, so any other value simply reads as false).
            # resolve_claude_credentials_dimension()
            # (src/claude-credentials.sh) is what turns this restored value
            # into the effective dimension -- notably, it declines to honor
            # a restored `true` whose per-instance artifact has since gone.
            CLAUDE_CREDENTIALS="${saved_claude_credentials}"
        fi
    fi
}

# Derive the ai.sandbox.profiles label value (docker/docker-compose.yaml)
# from the effective PROFILES array, comma-joined in invocation order --
# byte-for-byte the same join `create` has always produced (`local IFS=,`;
# "${PROFILES[*]}"), so a pre-existing instance's persisted label still
# compares equal after this fix. Echoes "" for an empty PROFILES array.
#
# Called from src/index.sh for EVERY command, not just `create`, after
# restore_saved_config() above has run and PROFILES holds its final, settled
# value -- this invocation's own --profile flags on `create`, or the prior
# create's persisted list restored from the ai.sandbox.config label's
# `profiles` field on every other command. Closes followup 9bYu / 5bp3(c):
# SANDBOX_PROFILES used to be assigned only in src/options.sh's
# parse_options() Phase 4, and only for CMD=create, so it rendered "" on
# every later command. That changed the label's interpolated value, which
# changed Compose's own config-hash and silently recreated the container on
# a bare `start`/`enter` -- and running_config_matches() (below) didn't
# compare this label either, so the confirm-before-recreate gate never
# fired. Making this label a pure function of PROFILES, computed
# identically regardless of which verb was typed, is the other half of that
# fix.
function sandbox_profiles_label() {
    if [ "${#PROFILES[@]}" -eq 0 ]; then
        echo ""
        return 0
    fi
    local IFS=,
    echo "${PROFILES[*]}"
}

# Return 0 if the container's image + config-relevant labels match the
# current invocation's composition, 1 if they differ. Unlike before
# phase-03/001, this makes no existence or running-state check of its own --
# it is the "one mechanism, not two" label/derived-value comparison this
# task extracts out of what used to be running_config_matches()'s whole
# body, so it works the same way for a stopped container as for a running
# one. Callers establish "a container exists" themselves before calling this
# (running_config_matches() below via is_container_running(),
# container_config_drifted() further below via its own single `docker
# inspect`) -- calling this against a name with no container at all just
# means every field reads empty, which happens to compare true against an
# equally-empty/default current invocation rather than raising its own
# error; that is harmless because no caller reaches this function without
# having already confirmed existence for its own reason. Reads
# AI_SANDBOX_IMAGE_TAG / PROFILE_COMPOSITION_HASH / EFFECTIVE_MODE
# / NO_ISOLATE_CONFIG / EFFECTIVE_PROXY / AI_SANDBOX_CLEAN_SLATE /
# AI_SANDBOX_MARKETPLACES / AI_SANDBOX_PLUGINS / AI_SANDBOX_ENABLE_ALL_PLUGINS /
# AI_SANDBOX_ALLOW_EGRESS / STATIC_PLAYGROUND / AI_SANDBOX_ADD_HOST /
# AI_SANDBOX_MOUNTS / AI_SANDBOX_LAN_CIDR / AI_SANDBOX_HOST_LISTEN_PORTS /
# AI_SANDBOX_CLAUDE_CREDENTIALS / SANDBOX_PROFILES from
# caller scope. The
# allow-egress-through-add-host group completes the derived-value comparison
# to the full effective-config dimension set (design note
# plan/notes/config-persistence-design.md Sec 2.3/2.6): an explicit
# invocation that changes
# marketplaces/plugins/enable-all/allow-egress/static-playground/add-host
# (e.g. `enter --add-marketplace NEW`, `enter --allow-egress 1.2.3.4:443`,
# `enter --static-playground` on a container created without it, or `enter
# --add-host myhost:10.0.0.5`) must be detected as a config change so it
# prompts a recreate rather than silently never applying. `:-` defaults on
# both sides of each comparison mean a container missing these labels
# (created before this label existed) compares equal to an empty/default
# current invocation rather than false-positiving. AI_SANDBOX_ALLOW_EGRESS
# and AI_SANDBOX_ADD_HOST are simply the CLI_ALLOW_EGRESS/CLI_ADD_HOST arrays
# joined with '|' (src/index.sh) -- unlike marketplaces/plugins/enable-all,
# there is no profile-level equivalent to merge in, since --allow-egress and
# --add-host are both CLI-only (see the task doc's Requirement 4, and
# phase-01/003's Requirement 1 for --add-host). STATIC_PLAYGROUND is compared
# directly (no derived AI_SANDBOX_* value -- it has no profile-level or
# CLI-merge step of its own, just the plain boolean global set by
# src/options.sh / restored by restore_saved_config()). AI_SANDBOX_MOUNTS
# (phase-07/004) is, unlike allow-egress/add-host, profile-only with no
# CLI-only shape either -- it's the flattened `mounts:` composition from
# src/index.sh (see docs/ai-sandbox-profiles-spec.md); it is compared here so
# a profile edit that changes the declared mount set is detected as a config
# change, but it carries no ai.sandbox.config entry and is never restored by
# restore_saved_config(), since a bare `start` re-resolves the same profile
# names and re-derives the same mount set on its own.
#
# AI_SANDBOX_LAN_CIDR / AI_SANDBOX_HOST_LISTEN_PORTS are different in kind
# from every comparison above: they are not CLI inputs at all, but host-
# detected state recomputed from live host state on every invocation
# (src/index.sh) -- they have no config-input JSON record entry and are
# never rehydrated by restore_saved_config(). Comparing them here is
# intentional (phase-01/003, closing followup yS0R): when host state drifts
# between two `start` invocations of a lan-access/host-access container (a
# WiFi switch, a background process opening a port), the freshly recomputed
# value differs from the label captured at create/start time, so this
# comparison returns 1 and the caller's existing consent prompt fires before
# recreating -- upholding "no silent recreate without consent" for
# host-detected state, not just CLI-provided state. This is NOT a bug: an
# instance recreate here is the intended outcome of host-state drift, not an
# accidental one. Both values are empty when the corresponding capability is
# inactive, so the comparison is then a no-op `"" = ""`.
#
# AI_SANDBOX_CLAUDE_CREDENTIALS (phase-08/003) is the boolean PRESENCE of a
# mirror-mode Claude credential -- src/index.sh sets it from the same
# condition that decides whether docker-compose.claude-credentials.yaml joins
# COMPOSE_FILES, so the label and the container's actual mount set cannot
# disagree. It is compared here because a container carrying that nested
# single-file bind is genuinely not interchangeable with one that does not.
# What is deliberately NOT compared is the token: rotating it rewrites the
# per-instance artifact in place and Claude Code's credentials-file mtime poll
# picks the new value up live, so a rotation must not prompt a recreate. It
# was, until this task, read last -- a 16th field appended after
# host-listen-ports rather than inserted among the config-input labels -- so
# every container created before this label existed keeps its existing field
# alignment; `:-false` on both sides then makes such a container compare
# equal to a current invocation with no credential rather than
# false-positiving a recreate prompt.
#
# SANDBOX_PROFILES / ai.sandbox.profiles (followup 9bYu / 5bp3(c)) is now
# APPENDED as the 17th and final field, after ai.sandbox.claude-credentials,
# for the identical field-order-preservation reason: every field position
# ahead of it -- including every already-running container's label set --
# stays aligned. Unlike every other comparison above, this label is not part
# of the ai.sandbox.config JSON record and is not itself what restores
# PROFILES on a bare start/enter (that comes from the record's own
# `profiles` field via restore_saved_config() above); rather,
# src/index.sh derives it from the same effective PROFILES array via
# sandbox_profiles_label() (this file, above) for every command, so it's
# compared here the same way ai.sandbox.mounts is -- a derived label with no
# ai.sandbox.config entry of its own, `:-` defaults on both sides so a
# container created before this comparison existed compares equal to a
# current invocation with the same (possibly empty) profile list.
function container_labels_match() {
    local cur_image cur_hash cur_mode cur_no_isolate cur_proxy cur_clean ctr_name
    local cur_marketplaces cur_plugins cur_enable_all cur_allow_egress cur_static_playground
    local cur_add_host cur_mounts cur_lan_cidr cur_host_ports cur_claude_credentials
    local cur_profiles
    local sep fmt line
    ctr_name="$(sandbox_container_name)"

    # Single multi-field `docker inspect` call replaces what used to be 9
    # separate single-field calls (one subprocess spawn + Docker API round
    # trip each) -- see followup 4DzF. Fields are joined with the ASCII Unit
    # Separator (0x1F), not a tab: bash `read` classifies tab as
    # IFS-whitespace and collapses/strips consecutive or leading/trailing
    # empty fields (several of these labels, e.g. marketplaces/plugins/
    # allow-egress, are legitimately empty) -- the same footgun
    # restore_saved_config()'s comment above already calls out for this very
    # label set. A pipe is out too: marketplace/plugin/allow-egress/add-host
    # label values already use '|' as their own internal join delimiter (see
    # AI_SANDBOX_MARKETPLACES in src/index.sh).
    #
    # ai.sandbox.profiles is appended LAST (17th field, after
    # ai.sandbox.claude-credentials) rather than inserted among the other
    # fields -- see the function header comment above for why field order is
    # load-bearing here.
    sep=$'\x1f'
    fmt="{{.Config.Image}}${sep}{{index .Config.Labels \"ai.sandbox.profile-hash\"}}${sep}{{index .Config.Labels \"ai.sandbox.mode\"}}${sep}{{index .Config.Labels \"ai.sandbox.no-isolate-config\"}}${sep}{{index .Config.Labels \"ai.sandbox.docker-proxy\"}}${sep}{{index .Config.Labels \"ai.sandbox.clean-slate\"}}${sep}{{index .Config.Labels \"ai.sandbox.marketplaces\"}}${sep}{{index .Config.Labels \"ai.sandbox.plugins\"}}${sep}{{index .Config.Labels \"ai.sandbox.enable-all-plugins\"}}${sep}{{index .Config.Labels \"ai.sandbox.allow-egress\"}}${sep}{{index .Config.Labels \"ai.sandbox.static-playground\"}}${sep}{{index .Config.Labels \"ai.sandbox.add-host\"}}${sep}{{index .Config.Labels \"ai.sandbox.mounts\"}}${sep}{{index .Config.Labels \"ai.sandbox.lan-cidr\"}}${sep}{{index .Config.Labels \"ai.sandbox.host-listen-ports\"}}${sep}{{index .Config.Labels \"ai.sandbox.claude-credentials\"}}${sep}{{index .Config.Labels \"ai.sandbox.profiles\"}}"
    line="$(docker inspect -f "${fmt}" "${ctr_name}" 2>/dev/null || true)"
    IFS="${sep}" read -r cur_image cur_hash cur_mode cur_no_isolate cur_proxy \
        cur_clean cur_marketplaces cur_plugins cur_enable_all cur_allow_egress \
        cur_static_playground cur_add_host cur_mounts cur_lan_cidr cur_host_ports \
        cur_claude_credentials cur_profiles <<< "${line}"

    [ "${cur_image}" = "${AI_SANDBOX_IMAGE_TAG:-}" ] || return 1
    [ "${cur_hash}" = "${PROFILE_COMPOSITION_HASH:-}" ] || return 1
    [ "${cur_mode:-mirror}" = "${EFFECTIVE_MODE:-mirror}" ] || return 1
    [ "${cur_no_isolate:-false}" = "${NO_ISOLATE_CONFIG:-false}" ] || return 1
    [ "${cur_proxy:-false}" = "${EFFECTIVE_PROXY:-false}" ] || return 1
    [ "${cur_clean:-false}" = "${AI_SANDBOX_CLEAN_SLATE:-false}" ] || return 1
    [ "${cur_marketplaces:-}" = "${AI_SANDBOX_MARKETPLACES:-}" ] || return 1
    [ "${cur_plugins:-}" = "${AI_SANDBOX_PLUGINS:-}" ] || return 1
    [ "${cur_enable_all:-false}" = "${AI_SANDBOX_ENABLE_ALL_PLUGINS:-false}" ] || return 1
    [ "${cur_allow_egress:-}" = "${AI_SANDBOX_ALLOW_EGRESS:-}" ] || return 1
    [ "${cur_static_playground:-false}" = "${STATIC_PLAYGROUND:-false}" ] || return 1
    [ "${cur_add_host:-}" = "${AI_SANDBOX_ADD_HOST:-}" ] || return 1
    # Declared mount set (phase-07/004): AI_SANDBOX_MOUNTS is derived from
    # profile content, not a CLI-only input, but it's compared here the same
    # way as marketplaces/plugins above -- editing a profile's `mounts:` list
    # must be detected as a config change. `:-` on both sides means a
    # container created before the ai.sandbox.mounts label existed (no label
    # at all) compares equal to a current invocation with no declared mounts,
    # rather than false-positiving a recreate prompt.
    [ "${cur_mounts:-}" = "${AI_SANDBOX_MOUNTS:-}" ] || return 1
    # Host-detected-state drift comparisons (followup yS0R) -- see the
    # function header comment above for why an intended-recreate here is not
    # a bug.
    [ "${cur_lan_cidr:-}" = "${AI_SANDBOX_LAN_CIDR:-}" ] || return 1
    [ "${cur_host_ports:-}" = "${AI_SANDBOX_HOST_LISTEN_PORTS:-}" ] || return 1
    # Mirror-mode Claude credential presence (phase-08/003) -- see the
    # function header for why presence, and only presence, is compared.
    [ "${cur_claude_credentials:-false}" = "${AI_SANDBOX_CLAUDE_CREDENTIALS:-false}" ] || return 1
    # Effective profile list (followup 9bYu / 5bp3(c)) -- see the function
    # header comment above for why this is appended last. Closes the gate
    # gap: a genuine profile-list change (an explicit `start --profile X`
    # against an instance created without it, or a restored profile that
    # restore_saved_config() dropped as unresolvable) is now detected here
    # and prompts through confirm_stop_running() instead of silently
    # recreating.
    [ "${cur_profiles:-}" = "${SANDBOX_PROFILES:-}" ] || return 1
    return 0
}

# Thin wrapper over container_labels_match() for a running container. Its
# 2/1/0 contract is unchanged (2 = not running, 1 = running but differs, 0 =
# running and matches). phase-03/002 replaced its former src/index.sh
# start/enter call site (the running-only recreate-confirmation gate) with
# container_config_drifted() (below) plus start_consent_gate(), which cover
# stopped containers and every Compose-level recreate trigger too; this
# wrapper no longer has a production caller and is kept for its unit
# coverage of the running-state short-circuit.
function running_config_matches() {
    # shellcheck disable=SC2119 # no cached status available here; query fresh
    is_container_running || return 2
    container_labels_match
}

# Return 2 if no `ai-sandbox` container exists for this instance (running or
# stopped); 0 if the container exists and `docker compose ... up -d` would
# recreate it (drifted); 1 if it exists and would not (no drift).
#
# This is the general drift predicate phase-03/001 introduces: Compose
# itself recreates `ai-sandbox` whenever the hash of the WHOLE rendered
# service config, or the image ID, differs from what the existing container
# carries. running_config_matches()'s hand-maintained comparison (now
# container_labels_match(), above) is necessarily a subset of that -- every
# input in Compose's config that isn't also one of those 17 fields silently
# recreates the container without this predicate's two direct checks below.
# See plan/notes/root-cause-investigation.md (Q4, "Candidate A") and
# plan/notes/resolved-design.md ("Terms", the "Drift" definition) for the
# research and design this implements. container_labels_match() stays in the
# predicate anyway -- not because it is still load-bearing for "would this
# recreate", but because its individual fields can explain *what* differs,
# which the next task's prompt can surface.
#
# Call-order contract: only meaningful after ensure_image() has run for this
# invocation (a rebuild can change AI_SANDBOX_IMAGE_TAG's resolved image ID,
# which this predicate compares) and after the SSH render source has been
# exported (phase 2's select_ssh_render_source(), which this predicate's
# compose-hash comparison depends on to avoid flagging an ordinary socket
# rotation as drift). src/index.sh's start/enter arm (phase-03/002) calls it
# exactly once, after ensure_image() and cleanup_stale_container(), and feeds
# the result to start_consent_gate() and should_reset_firewall_handshake().
#
# Reads the container's .Image and its com.docker.compose.config-hash label
# together in one `docker inspect` -- the followup 4DzF pattern
# container_labels_match() above also uses -- rather than a separate
# existence probe plus two more single-field round trips: that inspect's own
# success/failure doubles as the "does a container exist at all" check.
# container_labels_match() still needs its own second `docker inspect` for
# its 17-field set, so this predicate issues two batched calls total, not
# the many single-field round trips 4DzF replaced.
#
# If the compose hash can't be computed (`config --hash` exits nonzero or
# prints nothing) or the image can't be inspected (e.g. a race with a
# concurrent `docker image rm`), this fails toward drift (returns 0) rather
# than toward "no drift": a false "recreate" costs the user one extra
# confirmation prompt, which is recoverable; a false "no recreate" would
# silently skip the consent gate phase-03/002 builds on this predicate,
# which is exactly the bug class this task exists to close. Either failure
# prints a one-line `warn:` to stderr naming what failed.
function container_config_drifted() {
    local ctr_name sep fmt line cur_image_id cur_hash
    local expected_hash_line expected_hash_status expected_hash
    local image_id image_status

    ctr_name="$(sandbox_container_name)"
    sep=$'\x1f'
    fmt="{{.Image}}${sep}{{index .Config.Labels \"com.docker.compose.config-hash\"}}"
    # `docker inspect`'s own exit status is the existence check (mirrors
    # is_container_running()/is_container_running_or_stopped() above) -- no
    # separate round trip just to answer "does a container exist".
    line="$(docker inspect -f "${fmt}" "${ctr_name}" 2>/dev/null)" || return 2
    IFS="${sep}" read -r cur_image_id cur_hash <<< "${line}"

    expected_hash_line="$(docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} config --hash ai-sandbox 2>/dev/null)"
    expected_hash_status=$?
    # `config --hash <service>` prints "<service> <hash>" -- take the token
    # after the last space rather than assuming a fixed field count, since
    # the service name itself is caller-controlled input to the format, not
    # this function's own.
    expected_hash="${expected_hash_line##* }"
    if [ "${expected_hash_status}" -ne 0 ] || [ -z "${expected_hash}" ]; then
        echo "warn: could not compute the expected compose config hash for service 'ai-sandbox' ('docker compose config --hash' failed or printed nothing); treating this as drift rather than risking a silent recreate." >&2
        return 0
    fi

    image_id="$(docker image inspect -f '{{.Id}}' "${AI_SANDBOX_IMAGE_TAG}" 2>/dev/null)"
    image_status=$?
    if [ "${image_status}" -ne 0 ] || [ -z "${image_id}" ]; then
        echo "warn: could not inspect image '${AI_SANDBOX_IMAGE_TAG}' to compare its ID against the container's; treating this as drift rather than risking a silent recreate." >&2
        return 0
    fi

    [ "${cur_hash}" = "${expected_hash}" ] || return 0
    [ "${cur_image_id}" = "${image_id}" ] || return 0
    container_labels_match || return 0

    return 1
}

# Return 0 (true) if src/index.sh's start/enter arm should call
# reset_firewall_handshake() before this invocation's `up -d`, 1 (false)
# otherwise.
#
# reset_firewall_handshake() (task 001, followup 2ST6) must run before every
# `up -d` that will actually (re)start the `ai-sandbox` container -- a
# genuine stop -> start cycle, or a fresh/mismatched-config recreate -- since
# that's the only time 03-init-firewall reruns and regenerates
# expected-token, and clearing the volume's leftover files ahead of that
# regeneration is exactly what closes 2ST6's stale-token race.
#
# It must NOT run when `ai-sandbox` is already running with a matching
# config (phase-01/002 review of task 001): `docker compose up -d` is then a
# no-op for the `ai-sandbox` service itself, so 03-init-firewall never
# reruns to regenerate expected-token -- but `up -d` unconditionally restarts
# the already-Exited, `restart: "no"`, `network_mode: service:ai-sandbox`
# `firewall-init` sidecar on every invocation regardless of whether
# `ai-sandbox` itself changes (verified empirically against a real Docker
# daemon). Clearing expected-token immediately before that no-op `up -d`
# would leave the restarted sidecar waiting out
# AI_SANDBOX_FIREWALL_TOKEN_WAIT_TIMEOUT for a token that never arrives, and
# exiting 1 with a spurious "did not write a boot token" error on every
# plain `enter`/`start` against an already-running, unchanged instance.
#
# phase-03/001: now expressed as "not (container is running and the general
# drift predicate reports no drift)", inheriting container_config_drifted()
# (above) rather than the narrower running_config_matches(). This is
# strictly stricter, never looser: container_config_drifted() reports drift
# on every input running_config_matches() already caught (it includes
# container_labels_match()) plus every input only Compose's own config-hash
# and image-ID comparison catch -- closing the same gate gap for the
# handshake reset that phase-03/002 closes for the recreate-confirmation
# prompt itself. The phase-01/002 constraint above is preserved exactly:
# "running AND NOT drifted" still skips the reset, still evaluated with the
# same short-circuit `is_container_running() &&` so an already-not-running
# container never pays for the predicate's extra `docker compose config
# --hash` / `docker image inspect` calls.
#
# phase-03/002: src/index.sh's start/enter arm now evaluates the container
# state and container_config_drifted() exactly once, for its consent gate
# (start_consent_gate(), below), and passes both results in here as
# `$1` = "true"/"false" (running) and `$2` = container_config_drifted()'s
# return code (0 = drift, 1 = no drift, 2 = no container; only 1 skips the
# reset), so this guard does not re-run the predicate's docker
# round trips. The rule itself stays in this one place for both forms.
# Called with no arguments, it computes both itself, exactly as before.
function should_reset_firewall_handshake() {
    if [ "$#" -ge 2 ]; then
        ! { [ "$1" = "true" ] && [ "$2" -eq 1 ]; }
        return
    fi
    # shellcheck disable=SC2119 # no cached status available here; query fresh
    ! { is_container_running && ! container_config_drifted; }
}

# Prompt the user to confirm a destructive action that would stop the running
# container. Returns 0 on confirmation, 1 on rejection. Auto-confirms when
# AUTO_YES is set or when stdin is not a TTY (scripted/test environments).
# $1 — short reason shown in the prompt, e.g. "stopping the running sandbox"
# $2 — optional line printed on rejection (default "Aborted."). phase-03/002's
#      stopped-container gate passes its own text here, because declining
#      there does not abort: the container is still started as it was
#      created.
function confirm_stop_running() {
    local reason="${1:-stopping the running sandbox}"
    local decline_msg="${2:-Aborted.}"
    if [ "${AUTO_YES:-false}" = "true" ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        return 0
    fi
    local answer
    printf 'About to %s. Continue? [y/N] ' "${reason}" >&2
    read -r answer || answer=""
    case "${answer}" in
        y|Y|yes|YES) return 0 ;;
        *) echo "${decline_msg}" >&2; return 1 ;;
    esac
}

# Echoes the image-tag suffix for the current profile composition. Used as the
# Docker image tag suffix so each distinct profile composition gets its own
# image. Reads PROFILE_COMPOSITION_HASH from caller scope (set by
# profile-installer.js via Task 004's profile resolution phase).
# The hash is owned by profile-installer.js — do NOT recompute it here.
#
# Also folds in a short digest of the effective mirrored home ($HOME, read
# directly rather than $HOST_HOME -- at the call site in index.sh, HOST_HOME
# has not been exported yet, but $HOME is already correct for the invocation,
# including under a staged-HOME test run that exports HOME before invoking
# ai-sandbox). docker/Dockerfile.base bakes the build-time HOST_HOME into the
# image's own Linux user and WORKDIR, so two builds with the same profile
# composition but a different $HOME would otherwise collide on the same tag
# and silently overwrite each other's image. Applied unconditionally
# (including for the real, unstaged host $HOME) so the fix stays
# self-contained here with no dependency on separately detecting "is this the
# real home". This changes the default interactive image tag once on
# upgrade, forcing a one-time rebuild -- an accepted, explicitly-scoped
# trade-off, not a regression.
function profile_image_suffix() {
    local home_hash
    if command -v shasum >/dev/null 2>&1; then
        home_hash="$(printf '%s' "${HOME:-}" | shasum -a 256 | cut -c1-8)"
    else
        # Portable fallback when shasum is unavailable: cksum ships with both
        # macOS and Linux and gives a deterministic, if weaker, digest.
        home_hash="$(printf '%s' "${HOME:-}" | cksum | cut -d' ' -f1)"
    fi
    printf 'profile-%s-home%s\n' "${PROFILE_COMPOSITION_HASH:-default}" "${home_hash}"
}

function variant_image_tag() {
    printf 'ai-sandbox:%s\n' "$(profile_image_suffix)"
}

# Echoes a single deterministic sha256 hex digest over the current content of
# every build input is_build_stale() (below) checks: the docker/ tree, the
# assembled Dockerfile (when PROFILE_ASSEMBLED_DOCKERFILE is set), and each
# profile input file (when PROFILE_INPUT_FILES is set) -- the exact same file
# set the old mtime-based check walked, just hashed instead of stat'd.
#
# Recipe: collect the candidate paths (NUL-delimited, so filenames with
# spaces/newlines can't corrupt the listing), sort them for traversal-order
# stability, hash all of them in a single batched `shasum -a 256`/`cksum`
# invocation (falling back to `cksum` when shasum is unavailable, matching
# profile_image_suffix()'s own fallback above) rather than forking one
# process per file -- a per-file loop measured at ~1.2s for this project's
# ~40-file docker/ tree (almost entirely process-fork overhead, not hashing
# work), against ~0.08s batched, and this runs on every is_build_stale()
# check (i.e. every start/enter/create), not just on an actual rebuild -- and
# reduce that combined listing down to one digest. Content-based, so an edit
# that doesn't actually change a file's bytes (e.g. a touch, or a save with
# no changes) does not move the hash.
function compute_build_inputs_hash() {
    local hash_cmd
    if command -v shasum >/dev/null 2>&1; then
        hash_cmd=(shasum -a 256)
    else
        hash_cmd=(cksum)
    fi

    {
        find "${PROJECT_ROOT}/docker" -type f -print0 2>/dev/null

        if [[ -n "${PROFILE_ASSEMBLED_DOCKERFILE:-}" && -f "${PROFILE_ASSEMBLED_DOCKERFILE}" ]]; then
            printf '%s\0' "${PROFILE_ASSEMBLED_DOCKERFILE}"
        fi

        if [[ -n "${PROFILE_INPUT_FILES:-}" ]]; then
            while IFS= read -r input_file; do
                [[ -z "${input_file}" ]] && continue
                [[ -f "${input_file}" ]] && printf '%s\0' "${input_file}"
            done <<< "${PROFILE_INPUT_FILES}"
        fi
    } | sort -z | xargs -0 "${hash_cmd[@]}" | "${hash_cmd[@]}" | awk '{print $1}'
}

# Return 0 (stale) if the variant image is missing, its stored profile hash
# label differs from the current PROFILE_COMPOSITION_HASH, or its stored
# build-inputs-hash label differs from compute_build_inputs_hash()'s current
# value. Return 1 (fresh) otherwise.
#
# Profile-hash label check: the label ai.sandbox.profile-hash is written into
# the assembled Dockerfile by assemble-dockerfile.sh at build time. If the hash
# stored in the image does not match the current PROFILE_COMPOSITION_HASH the
# image was built from a different composition and must be rebuilt.
#
# Build-inputs-hash label check (followup hioY): this used to compare each
# build input's mtime against the image's own `.Created` timestamp. That
# broke permanently once BuildKit was involved: a fully cache-hit `build`
# resolves to the same layers and does NOT bump `.Created`, so once any
# tracked file's mtime crossed the original build's `.Created` value, this
# check kept reporting "stale" on every single subsequent call forever, not
# just once. Comparing a content hash instead is self-healing regardless of
# build-cache state -- identical content always hashes identically, whether
# or not `.Created` ever moved. do_build() (below) computes and labels the
# image with this same hash at build time via BUILD_INPUTS_HASH (read by
# docker/docker-compose.yaml's `build.labels`).
#
# Transition: an image built before this fix carries no
# ai.sandbox.build-inputs-hash label at all (empty stored_hash). Treat that
# the same as a mismatch -- stale exactly once, which forces the rebuild that
# backfills the label; every check after that compares hashes normally.
#
# PROFILE_INPUT_FILES contract (set by Task 004's profile resolution phase):
#   A newline-delimited list of absolute paths to profile YAML files and the src
#   files referenced by skills/hooks/agents/setup_script in the merged profile.
#   When unset, only docker/ files are checked (non-profile / legacy path).
#
# PROFILE_ASSEMBLED_DOCKERFILE contract (set by profile-installer.js output,
#   sourced in Task 004): absolute path to the assembled Dockerfile. Checked in
#   addition to docker/ when set and the path is outside docker/.
function is_build_stale() {
    local tag stored_profile_hash stored_hash current_hash
    tag="${AI_SANDBOX_IMAGE_TAG}"
    docker image inspect "${tag}" >/dev/null 2>&1 || return 0

    # If a composition hash is known, verify the image was built from the same
    # composition. A hash mismatch means the image is stale regardless of the
    # build-inputs hash below.
    if [[ -n "${PROFILE_COMPOSITION_HASH:-}" ]]; then
        stored_profile_hash="$(docker image inspect \
            --format '{{index .Config.Labels "ai.sandbox.profile-hash"}}' \
            "${tag}" 2>/dev/null)" || true
        if [[ "${stored_profile_hash}" != "${PROFILE_COMPOSITION_HASH}" ]]; then
            return 0  # stale: composition changed
        fi
    fi

    stored_hash="$(docker image inspect \
        --format '{{index .Config.Labels "ai.sandbox.build-inputs-hash"}}' \
        "${tag}" 2>/dev/null)" || true
    current_hash="$(compute_build_inputs_hash)"
    if [[ -z "${stored_hash}" || "${stored_hash}" != "${current_hash}" ]]; then
        return 0  # stale: build inputs changed, or a pre-upgrade image with no label
    fi

    return 1  # fresh
}

function ensure_image() {
    if ! docker image inspect "${AI_SANDBOX_IMAGE_TAG}" >/dev/null 2>&1; then
        notice "Image not found, building ${AI_SANDBOX_IMAGE_TAG}... (the first build can take several minutes)"
        # do_build()'s own `docker compose build` prints its buildkit
        # progress straight to stdout with no QUIET awareness of its own
        # (confirmed via a live `start --quiet` stdout capture during the
        # phase-01/002 end-to-end audit: an is_build_stale rebuild leaked
        # the full multi-KB progress transcript onto stdout under --quiet).
        # Redirected at this call site, same pattern as the `docker volume
        # rm`/`docker rm -f` fix in src/index.sh's delete/clean arms, but
        # QUIET-conditional here rather than unconditional: unlike those
        # commands' pure-noise success output, build progress is genuinely
        # useful, so it still shows under verbose (QUIET=0).
        if [ "${QUIET:-1}" = "0" ]; then
            do_build
        else
            do_build >/dev/null
        fi
    elif is_build_stale; then
        notice "Build inputs changed since last build, rebuilding image ${AI_SANDBOX_IMAGE_TAG}... (this can take several minutes)"
        if [ "${QUIET:-1}" = "0" ]; then
            do_build
        else
            do_build >/dev/null
        fi
    fi
}

function do_build() {
    docker image rm -f "${AI_SANDBOX_IMAGE_TAG}" >/dev/null 2>&1 || true
    # Recompute the build-inputs content hash right before building and export
    # it so docker/docker-compose.yaml's `build.labels` block can bake it into
    # the built image as ai.sandbox.build-inputs-hash. is_build_stale() (above)
    # compares against this label on every later check -- see followup hioY.
    export BUILD_INPUTS_HASH
    BUILD_INPUTS_HASH="$(compute_build_inputs_hash)"
    # -p "${COMPOSE_PROJECT}" scopes the build to this instance's compose
    # project, matching every other compose invocation in the codebase (e.g.
    # start_shell() above, src/index.sh, src/create.sh) -- without it, this
    # resolves against Compose's default project-name derivation instead of
    # the named instance's actual project scope.
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} build --ssh "default=${SSH_AUTH_SOCK}"
}

# Lists every local ai-sandbox:* image, one "repo:tag" per line.
function list_sandbox_images() {
    docker images --format '{{.Repository}}:{{.Tag}}' \
        | awk -F: '$1 == "ai-sandbox" {print}' || true
}

# Remove exactly the images named in "$@" (the list `clean --all` printed and
# the user confirmed; see confirm_clean_all_images()). Does not re-query the
# daemon, so an image created after the confirmation is never deleted. No
# arguments is a no-op; any argument not in the ai-sandbox repository is
# skipped. The removal listing is verbose (QUIET=0) only.
function do_clean_images() {
    local img
    local -a to_remove=()
    for img in "$@"; do
        case "${img}" in ai-sandbox:*) to_remove+=("${img}") ;; esac
    done
    if [ "${#to_remove[@]}" -gt 0 ]; then
        docker image rm -f "${to_remove[@]}" >/dev/null 2>&1 || true
        # Same robust verbose test as qecho/download_tool: treats empty,
        # unset, or non-numeric QUIET as quiet (fail-safe default), and
        # works under `set -u`.
        if [ "${QUIET:-1}" = "0" ]; then
            echo "deleted images:"
            printf '  %s\n' "${to_remove[@]}"
        fi
    fi
}

# Remove only the images one instance used: each image named in "$@" (the
# instance's container image and its current composition tag; empty and
# duplicate arguments are ignored; any not in the ai-sandbox repository is
# skipped), skipping any that no longer exist and any
# that another container (running or stopped) still references. Call this
# after the instance's own container is gone, so it does not count as a user.
# One stderr line per kept image names the container(s) using it. The removal
# listing matches do_clean_images(): verbose (QUIET=0) only.
function do_clean_instance_images() {
    local img users seen=" "
    local -a to_remove=()
    for img in "$@"; do
        [ -n "${img}" ] || continue
        case "${seen}" in *" ${img} "*) continue ;; esac
        seen="${seen}${img} "
        # Only ai-sandbox images are ever removed (an instance's container image
        # is read from the container and could name anything).
        case "${img}" in ai-sandbox:*) ;; *) continue ;; esac
        docker image inspect "${img}" >/dev/null 2>&1 || continue
        users="$(docker ps -a --filter "ancestor=${img}" --format '{{.Names}}' 2>/dev/null | paste -sd, - | sed 's/,/, /g' || true)"
        if [ -n "${users}" ]; then
            echo "Kept image ${img} (in use by ${users})." >&2
            continue
        fi
        to_remove+=("${img}")
    done
    if [ "${#to_remove[@]}" -gt 0 ]; then
        docker image rm -f "${to_remove[@]}" >/dev/null 2>&1 || true
        if [ "${QUIET:-1}" = "0" ]; then
            echo "deleted images:"
            printf '  %s\n' "${to_remove[@]}"
        fi
    fi
}

# Separate function so tests can stub it
function stdin_is_tty() { [ -t 0 ]; }

# Gate for `clean --all`: prints every ai-sandbox:* image that would be
# deleted (stderr), then asks "Delete these N images? [y/N]" on a TTY. -y
# (AUTO_YES) skips the prompt. Without a TTY and without -y it refuses with a
# hint and returns AI_SANDBOX_EXIT_PRECONDITION. Returns 1 on a declined
# prompt, 0 to proceed (including when there are no images to delete). The
# exact list printed (possibly empty) is recorded in the global
# CLEAN_ALL_IMAGES on every path, for the caller to pass to do_clean_images().
function confirm_clean_all_images() {
    local images count answer
    images="$(list_sandbox_images)"
    CLEAN_ALL_IMAGES="${images}"
    [ -n "${images}" ] || return 0
    count="$(printf '%s\n' "${images}" | wc -l | tr -d ' ')"
    echo "Images to be deleted:" >&2
    # shellcheck disable=SC2086 # intentional word-splitting across image tags
    printf '  %s\n' ${images} >&2
    if [ "${AUTO_YES:-false}" = "true" ]; then
        return 0
    fi
    if ! stdin_is_tty; then
        echo "Error: refusing to delete ${count} images without confirmation: no TTY. Re-run with -y (e.g. 'ai-sandbox clean --all -y') to proceed." >&2
        return "${AI_SANDBOX_EXIT_PRECONDITION}"
    fi
    printf 'Delete these %s images? [y/N] ' "${count}" >&2
    read -r answer || answer=""
    case "${answer}" in
        y|Y|yes|YES) return 0 ;;
        *) echo "Aborted." >&2; return 1 ;;
    esac
}

# Clears the previous lifecycle's handshake-protocol files
# (expected-token/applied/applied-ipv6) -- and, since followup fFSX, the
# launcher's cont-init-chain completion marker (boot-complete, written by
# docker/rootfs/etc/cont-init.d/12-mark-boot-complete) -- from the
# firewall-handshake named volume before either container of the
# ai-sandbox/firewall-init pair starts. Clearing boot-complete here, on the
# same schedule and by the same mechanism as the firewall-handshake files,
# is what keeps wait_for_container_ready() (below) from ever observing a
# stale "complete" left over from a previous lifecycle: by the time this
# boot's containers exist, a genuine restart/recreate has already had its
# previous marker removed host-side, and the idempotent no-restart case
# (should_reset_firewall_handshake() below returns false) correctly skips
# the clear, leaving a still-valid marker in place for
# wait_for_container_ready() to see immediately.
# Fixes followup 2ST6 (see plan/notes/root-cause-analysis.md): the
# volume persists across stop/start (only delete/clean remove it -- see
# src/index.sh's delete/clean arms), so a leftover expected-token from the
# previous lifecycle is still present the instant firewall-init's
# existence-only wait loop (docker/init-firewall-sidecar.sh) starts polling
# on a restart -- well before this boot's OWN 03-init-firewall (much later
# in ai-sandbox's own cont-init.d chain) has overwritten it with a fresh
# token. The sidecar then signs its completion marker with the stale token,
# and 03-init-firewall's (otherwise-correct) content-equality check against
# its own fresh token never matches, so it times out and exits 1. Clearing
# the files host-side, before `up -d`, removes that window entirely: by the
# time either container's process starts, the volume is guaranteed to carry
# no stale handshake state for the sidecar's existence check to observe.
#
# This does NOT touch the in-container handshake scripts' content/nonce
# comparison logic at all -- that logic is correct and stays exactly as-is;
# the fix operates entirely host-side, before either container starts.
#
# Volume name mirrors src/index.sh's delete/clean arms
# ("${COMPOSE_PROJECT}_firewall-handshake") exactly.
#
# No-op -- and does NOT create the volume -- when it does not already exist:
# a genuinely fresh instance has nothing to clear, and a bare
# `docker run -v <name>:/path` against a volume name Docker has never seen
# would implicitly create it without docker compose's own
# com.docker.compose.* labels, which could confuse a later `up -d`'s volume
# reconciliation.
#
# Best-effort: a failure of the clearing `docker run` step only returns this
# one boot to today's pre-existing (fail-closed, merely spuriously-refusing)
# behavior -- it can never cause the fail-closed 03-init-firewall check
# itself to be bypassed -- so it is never treated as fatal here.
function reset_firewall_handshake() {
    local vol="${COMPOSE_PROJECT:-}_firewall-handshake"
    docker volume inspect "${vol}" >/dev/null 2>&1 || return 0

    # Filenames are taken directly from docker/init-firewall-sidecar.sh's and
    # docker/rootfs/etc/cont-init.d/03-init-firewall's own
    # MARKER/IPV6_MARKER/TOKEN_FILE constants. marker_dir is derived from the
    # same AI_SANDBOX_FIREWALL_MARKER_DIR env var those scripts default from
    # (rather than hardcoding the in-container default path), so this stays
    # correct if that default ever changes.
    local marker_dir="${AI_SANDBOX_FIREWALL_MARKER_DIR:-/var/lib/ai-sandbox-firewall}"

    # -u root: the marker directory is chmod 700, root-owned
    # (docker/init-firewall-sidecar.sh, security-005), while the image's
    # default user is the non-root ${HOST_USER} (docker/Dockerfile.base's
    # final USER) -- same override _status_gather_host_access()
    # (src/status.sh) already uses for the identical reason.
    # AI_SANDBOX_IMAGE_TAG is reused deliberately (not e.g. alpine/busybox)
    # so this introduces no new image-pull/network dependency -- it is
    # already guaranteed present locally at every call site (start/enter
    # after ensure_image, fix_ssh, and create after ensure_image).
    #
    # marker_dir is passed as $1 to the inner sh -c script (rather than
    # interpolated into the script string) so it is expanded by the
    # throwaway container's own shell, never by this one.
    # shellcheck disable=SC2016 # $1 is expanded by the throwaway container's sh, not here
    if ! docker run --rm -u root --entrypoint sh -v "${vol}:${marker_dir}" "${AI_SANDBOX_IMAGE_TAG:-}" \
        -c 'rm -f "$1/expected-token" "$1/applied" "$1/applied-ipv6" "$1/boot-complete"' sh "${marker_dir}" \
        >/dev/null 2>&1; then
        echo "warn: failed to clear stale firewall-handshake state on volume '${vol}'; this boot may spuriously fail the firewall handshake. Run 'ai-sandbox ${SANDBOX_NAME:-<name>} delete' and recreate the instance if it does." >&2
    fi
    return 0
}

# Default timeout (seconds) for wait_for_container_ready() below,
# overridable via AI_SANDBOX_START_READY_TIMEOUT. Must comfortably exceed
# AI_SANDBOX_FIREWALL_WAIT_TIMEOUT (default 60s, docker/rootfs/etc/
# cont-init.d/03-init-firewall) plus the slower network-bound cont-init.d
# stages that can still run after a confirmed firewall
# (05-install-claude, 10-plugin-setup, 11-flow-tools-provision: apt/npm/
# marketplace-registration/flow-tools-provisioning work). 300s (5 minutes)
# budgets the 60s firewall wait plus 4 minutes of headroom for those
# installs on a slow or congested network -- generous relative to their
# typical sub-minute completion time, without being so large that a
# genuinely wedged boot leaves the caller waiting indefinitely.
AI_SANDBOX_START_READY_TIMEOUT_DEFAULT=300

# Return 0 if the boot-complete marker at path $2 exists inside container $1
# AND was written at or after that container's own current-boot StartedAt
# ($3, already read by the caller via
# `docker inspect -f '{{.State.StartedAt}}'` so this function needs no
# docker-inspect round trip of its own), 1 otherwise -- including when the
# marker does not exist, $3 is empty, or either timestamp cannot be read.
# The existence check is folded into this same function (rather than a
# separate `test -f` the caller runs first) so wait_for_container_ready()
# below spends exactly one `docker exec` per poll iteration instead of two --
# followup HgH0 found the caller's prior separate `test -f` pre-check
# doubled Docker API round trips for every iteration a stale-but-present
# marker persisted across (bounded by AI_SANDBOX_START_READY_TIMEOUT).
# See wait_for_container_ready() below (security-001, followup task
# 005) for why the freshness half of this check exists: a bare `test -f`
# success on the marker only proves SOME boot-complete marker exists on the
# persistent firewall-handshake volume, not that THIS boot wrote it --
# a Compose-driven recreate can still leave a stale marker in place if
# should_reset_firewall_handshake() (this file) ever mispredicts a genuine
# restart as a no-op. Before phase-03/001, that was routine:
# should_reset_firewall_handshake()'s running_config_matches() check did not
# see every trigger Docker Compose can use to recreate a container -- a
# volume-maps edit, a new ~/.<plugin> dot-dir, a changed file:// marketplace
# path, or a same-tag rebuild landing a new image ID could all change what
# Compose's own `up -d` would do without changing anything
# running_config_matches() compared (docs/ai-sandbox-profiles-spec.md, "Why
# a file, not a label", documents the same class of gap for a different
# label). should_reset_firewall_handshake() now checks
# container_config_drifted() (this file, phase-03/001), which compares
# Compose's own config-hash and the image ID directly and so catches all
# four. This freshness check remains as defense in depth for whatever
# narrower gap turns up next, and for container_config_drifted()'s own
# fail-toward-drift behavior on a `docker inspect`/`docker compose config
# --hash` hiccup (see that function's header comment above).
#
# Both timestamps are compared entirely on the SAME Docker VM kernel clock:
# StartedAt is parsed and the marker's own mtime is read inside container
# $1's own userland, in one `docker exec`, via a GNU `date -d`/`stat -c %Y`
# pair -- rather than parsing the RFC3339Nano StartedAt string on the host,
# where a portable ISO-8601-with-fractional-seconds parse would need
# separate BSD (macOS)/GNU (Linux) codepaths. Ubuntu's base image ships GNU
# coreutils (date, stat) by default, so this adds no new binary to the image
# (verified directly against a locally built ai-sandbox image: both
# `date -d '<StartedAt>' +%s` and `stat -c %Y <file>` succeed). This keeps
# the added round trips to exactly one: the docker inspect the caller
# already made, plus this function's own single exec.
#
# marker/started_at are passed as $1/$2 to the container's own `sh -c`
# script, not interpolated into the script string, so they are expanded by
# the container's shell, never by this one (same pattern
# reset_firewall_handshake() above uses for marker_dir).
#
# `[ -f "$1" ] && [ ! -L "$1" ]` (not a bare `test -f`, which follows
# symlinks) so a symlink planted at the marker path -- pointing at some other
# regular file that happens to be old enough to look fresh -- is rejected as
# "not a marker" rather than accepted. The freshness comparison also rejects
# a future-dated marker (`marker_epoch -le now_epoch`, both read from the
# same container clock as started_epoch): a marker planted or clock-skewed
# ahead of "now" is exactly as untrustworthy as one planted before this
# boot's StartedAt.
function _boot_complete_marker_is_current() {
    local container="$1" marker="$2" started_at="$3"
    [ -n "${started_at}" ] || return 1
    # shellcheck disable=SC2016 # $1/$2 are expanded by the container's sh, not here
    docker exec -u root "${container}" sh -c \
        'test -f "$1" && [ ! -L "$1" ] && marker_epoch=$(stat -c %Y "$1" 2>/dev/null) && started_epoch=$(date -d "$2" +%s 2>/dev/null) && now_epoch=$(date +%s 2>/dev/null) && [ "${marker_epoch}" -ge "${started_epoch}" ] && [ "${marker_epoch}" -le "${now_epoch}" ]' \
        sh "${marker}" "${started_at}" >/dev/null 2>&1
}

# Block until THIS boot's cont-init.d chain has finished for the ai-sandbox
# container, or report why it cannot. Followup fFSX: `start`/`enter`
# previously returned, or attached, as soon as `docker compose up -d`
# returned -- before 03-init-firewall confirmed the firewall and before the
# later cont-init.d stages (credential write, ~/.config overlay, plugin
# setup) had run, so a caller that execs in immediately could race that
# chain (e.g. a probe right after `start` could get EACCES on a file the
# same probe could read moments later). Every launcher path that runs
# `docker compose ... up -d` against the ai-sandbox/firewall-init pair now
# calls this helper before reporting success or attaching.
#
# Polls docker/rootfs/etc/cont-init.d/12-mark-boot-complete's completion
# marker on the shared firewall-handshake volume (the same volume
# reset_firewall_handshake() above clears before a genuine restart/
# recreate, and deliberately leaves alone for the idempotent no-restart
# case -- see that function's header comment), via a root `docker exec`
# against the running container: the marker directory is chmod 700,
# root-owned (docker/rootfs/etc/cont-init.d/03-init-firewall), and the
# non-root exec user (${HOST_USER}) cannot traverse it.
#
# Returns 0 as soon as the marker is present AND bound to this container's
# own current boot (_boot_complete_marker_is_current() above) --
# immediately, with no added sleep, on the idempotent
# already-running/already-complete case, since the first check runs before
# the loop's only sleep. Returns 1 immediately (no waiting out the rest of
# the timeout) if the ai-sandbox container stops running during the wait --
# the most common cause is 03-init-firewall halting the boot because it
# could not confirm the egress firewall (see docs/architecture.md "Halting
# on firewall failure"); Phase 1 task 002's adversarial verification found
# that `start`/`fix-ssh` used to exit 0 even on a boot that then halted,
# which this closes. Returns 1 after AI_SANDBOX_START_READY_TIMEOUT (default
# AI_SANDBOX_START_READY_TIMEOUT_DEFAULT above) seconds otherwise. Emits one
# qecho progress line (silent under QUIET) once the wait has run for about a
# second, so a slow-but-healthy boot does not look hung.
#
# Binding the marker to this boot (security-001, followup task 005):
# _boot_complete_marker_is_current() below folds both the existence check
# and the freshness check into one `docker exec` per iteration (followup
# HgH0) -- a marker that is absent, present but older than this boot's
# StartedAt, or whose freshness could not be confirmed is all treated
# identically here as "not yet ready" (kept polling), never as an immediate
# failure -- this boot's own 12-mark-boot-complete may still legitimately
# write a fresh one before the timeout.
function wait_for_container_ready() {
    local marker_dir="${AI_SANDBOX_FIREWALL_MARKER_DIR:-/var/lib/ai-sandbox-firewall}"
    local marker="${marker_dir}/boot-complete"
    local timeout="${AI_SANDBOX_START_READY_TIMEOUT:-${AI_SANDBOX_START_READY_TIMEOUT_DEFAULT}}"
    local container
    container="$(sandbox_container_name)"
    local waited=0 printed_progress=0
    # Fetched unconditionally on the first iteration -- not gated on the
    # marker's presence -- and cached for the rest of the wait: a given
    # container's own StartedAt cannot change mid-wait, so re-inspecting it
    # every iteration would add a docker round trip to every poll for no
    # benefit. Re-attempted whenever still empty, so a transient
    # docker-inspect failure on an earlier iteration does not permanently
    # wedge the freshness check for the rest of this wait. Unconditional
    # (rather than only once the marker is first seen present) is what lets
    # _boot_complete_marker_is_current() below fold the existence check into
    # the same single `docker exec` as the freshness check every iteration
    # (followup HgH0), instead of this loop spending a separate `docker exec
    # test -f` first.
    local started_at=""

    while true; do
        [ -n "${started_at}" ] || started_at="$(docker inspect -f '{{.State.StartedAt}}' "${container}" 2>/dev/null)"
        if _boot_complete_marker_is_current "${container}" "${marker}" "${started_at}"; then
            return 0
        fi
        # Marker absent, present but predates this boot, or its freshness
        # could not be confirmed -- fall through and keep polling, per this
        # function's header comment above.
        # shellcheck disable=SC2119 # no cached status available here; query fresh
        if ! is_container_running; then
            echo "Error: sandbox '${SANDBOX_NAME:-<name>}' stopped while it was still initializing." >&2
            echo "       This usually means the egress firewall could not be confirmed for this boot. Check 'docker logs ${container}' (or its last lines) for the reason." >&2
            return 1
        fi
        if [ "${waited}" -ge "${timeout}" ]; then
            echo "Error: timed out after ${timeout}s waiting for sandbox '${SANDBOX_NAME:-<name>}' to finish initializing." >&2
            echo "       Override with AI_SANDBOX_START_READY_TIMEOUT=<seconds> if this instance legitimately needs more time (e.g. slow network installs), or check 'docker logs ${container}'." >&2
            return 1
        fi
        if [ "${printed_progress}" -eq 0 ] && [ "${waited}" -ge 1 ]; then
            qecho "Waiting for '${SANDBOX_NAME:-<name>}' to finish initializing (firewall handshake + cont-init chain)..."
            printed_progress=1
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# Sets CLEANUP_STALE_CONTAINER_STATUS to the `.State.Status` this function
# itself just fetched (its caller's immediately-following is_container_
# running() call, src/index.sh's start/enter arm, can pass this back in
# rather than re-inspecting the same container a third time in that arm --
# container_config_drifted() above already makes the second inspect for
# .Image + the compose-hash label). Set to "" both when no container exists
# yet and once this function has torn a stale one down below, since either
# way there is no longer a "running" container to report. Exported (rather
# than a plain shell global) for the same reason SSH_RECORDED_SOCK_DEAD
# above is: a genuine cross-scope read, not an unused-assignment shellcheck
# false positive.
function cleanup_stale_container() {
    local state
    export CLEANUP_STALE_CONTAINER_STATUS=""
    state=$(docker inspect -f '{{.State.Status}}' "$(sandbox_container_name)" 2>/dev/null) || return 0
    case "$state" in
        running|exited|paused)
            # Healthy states — let `docker compose up -d` handle the transition
            # (it will start a stopped/exited container without recreating it when
            # the config matches, and restart/recreate as needed otherwise).
            CLEANUP_STALE_CONTAINER_STATUS="${state}"
            return 0
            ;;
        *)
            qecho "Cleaning up stale container (state: ${state})..."
            docker compose -p "ai-sandbox-${SANDBOX_NAME}" ${COMPOSE_FILES} down 2>/dev/null \
                || docker rm -f "$(sandbox_container_name)" 2>/dev/null || true
            ;;
    esac
}

# SSH agent forwarding helpers.
#
# The container uses a stable internal socket path (/run/ai-sandbox/ssh-auth.sock)
# set in the Dockerfile. docker-compose.yaml bind-mounts a host socket path to
# that path and records the bound value in the ai.sandbox.ssh-auth-sock-host
# label. For an existing container, that bound value is whatever
# select_ssh_render_source() (below) picks as the render source: the recorded
# value for a Running container, or for a Stopped container whose recorded
# socket is still live; otherwise -- no container yet, an empty/missing
# recorded label, or a Stopped container whose recorded socket has died --
# it falls back to the live SSH_AUTH_SOCK. See plan/notes/resolved-design.md's
# "SSH render source selection (phase 2)" table for the full case breakdown.
# When the host agent restarts (logout, reboot, new `eval $(ssh-agent)`), the
# recorded label can drift from the current host env — the container's mount
# is stale and SSH inside the container will fail. warn_if_ssh_mount_stale()
# (below) detects this, always comparing against the live SSH_AUTH_SOCK, and
# tells the user to run `ai-sandbox fix-ssh`.

# Return 0 if the socket at $1 is a live SSH agent socket: the path is
# non-empty, passes `[ -S ]`, and `SSH_AUTH_SOCK="$1" ssh-add -l` does not
# exit 2 (rc 0 = has identities, rc 1 = reachable but no identities, rc 2 =
# cannot contact the agent). The `ssh-add -l` probe is what catches a stale
# socket file left behind by a SIGKILLed agent, which still passes `-S` but
# refuses connections (plan/notes/ssh-bind-source-liveness.md, Q3) -- it
# costs about 4ms. `[ -S ]` alone is not enough: it is true both for a live
# socket and for that stale-file case.
# Prints nothing -- this is a pure predicate; callers decide what to report.
# $1 -- path to test.
function ssh_socket_is_live() {
    local path="${1:-}"
    [ -n "${path}" ] || return 1
    [ -S "${path}" ] || return 1
    SSH_AUTH_SOCK="${path}" ssh-add -l >/dev/null 2>&1
    [ "$?" -ne 2 ]
}

# Return 0 if the running container's recorded host SSH_AUTH_SOCK matches the
# current host env. Return 1 if it has drifted. Return 2 if there's no container
# (or no label), so callers can distinguish "no-op" from "stale".
function _ssh_mount_is_fresh() {
    local recorded
    recorded=$(docker inspect -f \
        '{{index .Config.Labels "ai.sandbox.ssh-auth-sock-host"}}' \
        "$(sandbox_container_name)" 2>/dev/null) || return 2
    [ -z "${recorded}" ] && return 2
    [ "${recorded}" = "${SSH_AUTH_SOCK:-}" ]
}

# Warn (non-fatal) if the running container's SSH socket mount is stale.
#
# `_ssh_mount_is_fresh || rc=$?` (not a bare `_ssh_mount_is_fresh` statement
# followed by `case $?`) -- discovered via this task's own required manual
# smoke check (a live SSH_AUTH_SOCK change against a RUNNING container,
# reached via start/enter now that pinning stops that drift from recreating
# the container first). Under this script's `set -euo pipefail`
# (src/index.sh), a bare failing function-call statement trips errexit
# immediately, before the following `case $?` ever runs, silently killing the
# whole launcher with no message and no warning -- `attach`'s call site has
# carried the identical latent bug since before this plan, since it also
# never ran `up -d` first to force the label back in sync. The `||`
# short-circuit shields the call from errexit while still capturing its exit
# code; the case branches, return codes and warning text are all unchanged.
function warn_if_ssh_mount_stale() {
    local rc=0
    _ssh_mount_is_fresh || rc=$?
    case "${rc}" in
        0|2) return 0 ;;
        1)
            echo "warn: host SSH_AUTH_SOCK has changed since the container was created." >&2
            echo "      SSH-backed operations (e.g. git push) will fail inside the container." >&2
            echo "      Run 'ai-sandbox ${SANDBOX_NAME} fix-ssh' to refresh the socket mount." >&2
            return 0
            ;;
    esac
}

# Verify the host SSH agent is reachable. Non-fatal; returns 1 if not.
# ssh-add -l exits 0 with identities, 1 with no identities, 2 if it can't
# contact the agent. Refactored (phase-02-ssh-socket-pinning/001) onto
# ssh_socket_is_live() above so the liveness semantics live in exactly one
# place; this function's own two distinct qecho warnings and return codes are
# unchanged -- the first `[ ! -S ]` check is kept explicit (rather than
# collapsing straight into ssh_socket_is_live()) so it can still tell "not a
# socket at all" apart from "socket exists but the agent doesn't answer" for
# its warning text.
function ssh_preflight() {
    if [ -z "${SSH_AUTH_SOCK:-}" ] || [ ! -S "${SSH_AUTH_SOCK}" ]; then
        qecho "warn: host SSH_AUTH_SOCK (${SSH_AUTH_SOCK:-unset}) is not a live socket"
        return 1
    fi
    if ! ssh_socket_is_live "${SSH_AUTH_SOCK}"; then
        qecho "warn: cannot contact ssh-agent at ${SSH_AUTH_SOCK}"
        return 1
    fi
    return 0
}

# Shared "no reachable SSH agent" failure message -- printed verbatim by both
# fix_ssh() (below) and select_ssh_render_source() (below) so the two call
# sites cannot drift apart (phase-02-ssh-socket-pinning/001 Requirement 3).
function print_ssh_agent_unreachable_message() {
    echo "Host SSH agent is not reachable. Start one (e.g. 'eval \$(ssh-agent)') or" >&2
    echo "verify SSH_AUTH_SOCK points at a live socket, then retry." >&2
}

# Recreate the ai-sandbox container with the current host SSH_AUTH_SOCK mounted.
function fix_ssh() {
    if ! ssh_preflight; then
        print_ssh_agent_unreachable_message
        return 1
    fi
    # 'ai-sandbox' / 'firewall-init' here are compose service names, not
    # container names. -p "${COMPOSE_PROJECT}" scopes the recreate to this
    # instance's compose project, matching every other compose invocation in
    # the codebase (e.g. start_shell() above, src/index.sh, src/create.sh) --
    # without it, this resolves against Compose's default project-name
    # derivation instead of the named instance's actual project scope.
    # firewall-init must be recreated alongside ai-sandbox: recreating
    # ai-sandbox gives it a fresh network namespace, and its 03-init-firewall
    # cont-init stage blocks until the firewall-init sidecar re-applies the
    # egress rules into that new namespace (the sidecar is a one-shot that
    # already exited, so it will not re-run on its own). --no-deps is kept so
    # this does not also recreate the long-lived docker-socket-proxy sidecar
    # under --profile docker.
    # reset_firewall_handshake() clears any previous lifecycle's leftover
    # handshake-protocol files from the firewall-handshake volume before this
    # force-recreate: fix_ssh() force-recreates both containers against the
    # same, possibly-stale volume, so the restart race this fixes
    # (followup 2ST6; see reset_firewall_handshake()'s own header comment)
    # applies here too. Must run BEFORE `up -d` -- clearing after would not
    # remove the window the sidecar's existence-only wait loop can observe.
    reset_firewall_handshake
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} up -d --force-recreate --no-deps ai-sandbox firewall-init
    # Persist the mount state THIS `up -d` just applied (followup fism) --
    # reached only on success (set -euo pipefail). See
    # _vo_write_mounts_state()'s own comment (src/volume-override.sh) for why
    # this is not folded into generate_volume_override() itself. Recorded
    # before the readiness wait below: the mounts are already bound the
    # moment `up -d` returns, independent of whether the container's own
    # cont-init.d chain goes on to succeed or halt.
    # `${MOUNTS_STATE_FILE:-}`-gated (nounset-safe): a unit test calling
    # fix_ssh() directly, bypassing src/index.sh's own assembly of that path,
    # leaves this as a harmless no-op rather than an unbound-variable abort.
    [ -n "${MOUNTS_STATE_FILE:-}" ] && _vo_write_mounts_state "${MOUNTS_STATE_FILE}"
    # wait_for_container_ready() (followup fFSX): the force-recreate above
    # re-runs the whole cont-init.d chain (fresh network namespace, fresh
    # firewall handshake), same as a genuine start. Block here, before
    # reporting success, rather than declaring the fix done while the
    # recreated container is still initializing or -- per Phase 1 task 002's
    # adversarial verification -- about to halt on a firewall failure.
    wait_for_container_ready || return "${AI_SANDBOX_EXIT_NOT_READY}"
    qecho "Container recreated with SSH_AUTH_SOCK=${SSH_AUTH_SOCK}"
}

# Select and export AI_SANDBOX_SSH_AUTH_SOCK_HOST (docker/docker-compose.yaml),
# the host path Compose renders into both the ai.sandbox.ssh-auth-sock-host
# label and the SSH bind source, for THIS invocation. Implements the table in
# plan/notes/resolved-design.md, "SSH render source selection (phase 2)":
#
#   | Container state                    | SSH render source |
#   |-------------------------------------|--------------------|
#   | CMD is create or fix-ssh            | live               |
#   | No container, or empty/missing label| live               |
#   | Running                             | recorded (always)  |
#   | Stopped, recorded socket live       | recorded           |
#   | Stopped, recorded dead, live live   | live (+ dead flag) |
#   | Stopped, both dead, CMD start/enter | fail, exit 1       |
#   | Stopped, both dead, other CMD       | live (no failure)  |
#
# Pinning a RUNNING container unconditionally (even with a dead recorded
# value) is what stops a rotated host socket from forcing a silent recreate
# of a container the user is actively using -- `up -d` against a running
# container with a matching config is a no-op regardless of whether the bind
# source itself is still reachable; warn_if_ssh_mount_stale() (which always
# compares against the LIVE SSH_AUTH_SOCK, never this pinned value) is what
# tells the user to run `fix-ssh`. A stopped container instead needs the
# recorded value to itself be live, or Docker's bind-mount setup hard-fails
# the start with a raw `runc` error (ssh-bind-source-liveness.md, Q1) -- so a
# dead recorded value there falls through to the live value, which is
# ordinary drift for phase 3's consent gate (start_consent_gate()) to catch.
#
# Sets the global SSH_RECORDED_SOCK_DEAD to "true" when the stopped-container,
# dead-recorded-socket case above is hit, "false" otherwise (every call
# resets it). This is deliberately NOT phase 2's own concern to consume --
# it exists purely as phase 3's interface, so its unified consent gate can
# explain *why* a stopped container's drift prompt appeared (a dead SSH
# socket vs. some other config change) without re-deriving the same
# docker-inspect/liveness work this function already did. Exported (rather
# than a plain shell global) so phase 3's consumption of it is a genuine
# cross-scope read rather than shellcheck flagging it as unused (SC2034)
# until that consumer lands.
#
# Uses one multi-field `docker inspect` for container state + the recorded
# label (not two round trips) where practical, mirroring
# running_config_matches()'s own multi-field pattern above.
#
# Return 0 if $1 is shaped like a plausible absolute bind-mount source path:
# starts with `/`, and contains neither `:` (docker-compose's
# `${AI_SANDBOX_SSH_AUTH_SOCK_HOST}:/run/ai-sandbox/ssh-auth.sock` mount
# syntax would misparse a `:` inside the substituted value) nor an embedded
# newline. Guards select_ssh_render_source() below against re-exporting a
# corrupted or tampered `ai.sandbox.ssh-auth-sock-host` label verbatim into
# that unescaped interpolation.
function _ssh_label_shape_ok() {
    local val="${1:-}"
    case "${val}" in
        /*) ;;
        *) return 1 ;;
    esac
    case "${val}" in
        *:*|*$'\n'*) return 1 ;;
    esac
    return 0
}

# Preflight for select_ssh_render_source() below: for CMD in {create, start,
# enter}, fail closed (printing the shared unreachable-agent message) rather
# than rendering an empty AI_SANDBOX_SSH_AUTH_SOCK_HOST when SSH_AUTH_SOCK is
# unset. An empty render value reaches docker/docker-compose.yaml's
# `${AI_SANDBOX_SSH_AUTH_SOCK_HOST}:/run/ai-sandbox/ssh-auth.sock` bind-mount
# entry unescaped, and Docker's own bind-mount parser then hard-fails with a
# raw, ai-sandbox-opaque `invalid spec: :/run/ai-sandbox/ssh-auth.sock: empty
# section between colons` error instead of a clear one. fix-ssh is excluded
# here -- ssh_preflight() (fix_ssh(), above) already gates it, with its own
# message, before this render matters to it.
function _require_ssh_auth_sock_for_render() {
    case "${CMD:-}" in
        create|start|enter) ;;
        *) return 0 ;;
    esac
    [ -n "${SSH_AUTH_SOCK:-}" ] && return 0
    print_ssh_agent_unreachable_message
    return 1
}

# Returns 1 (after printing the shared unreachable-agent message) only for
# the CMD=start/CMD=enter dead/dead case, or the CMD=create/start/enter case
# where SSH_AUTH_SOCK is unset entirely (_require_ssh_auth_sock_for_render()
# above) -- every other outcome returns 0.
function select_ssh_render_source() {
    export SSH_RECORDED_SOCK_DEAD=false

    # create/fix-ssh always render the live socket -- create because no
    # container exists yet to have a recorded value, fix-ssh because its own
    # job (and its own ssh_preflight() gate, kept separately per Requirement
    # 3) is to adopt whatever is live right now.
    case "${CMD:-}" in
        create|fix-ssh)
            _require_ssh_auth_sock_for_render || return 1
            export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
            return 0
            ;;
    esac

    local sep line state recorded
    sep=$'\x1f'
    if ! line="$(docker inspect -f \
        "{{.State.Status}}${sep}{{index .Config.Labels \"ai.sandbox.ssh-auth-sock-host\"}}" \
        "$(sandbox_container_name)" 2>/dev/null)"; then
        # No container yet for this name -- unchanged behaviour, render live.
        _require_ssh_auth_sock_for_render || return 1
        export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
        return 0
    fi
    IFS="${sep}" read -r state recorded <<< "${line}"

    if [ -z "${recorded}" ]; then
        # Label empty or missing (e.g. a container created before this label
        # existed) -- unchanged behaviour, render live. Only preflighted when
        # NOT running: a running container's `up -d` is a no-op regardless of
        # this render value (see the "Pinning a RUNNING container" note
        # above), so an unset SSH_AUTH_SOCK never reaches Docker's bind-mount
        # setup in that case and blocking `enter`/`start` on it here would be
        # a needless regression for a container that needs no SSH work this
        # session.
        if [ "${state}" != "running" ]; then
            _require_ssh_auth_sock_for_render || return 1
        fi
        export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
        return 0
    fi

    if [ "${state}" = "running" ]; then
        if _ssh_label_shape_ok "${recorded}"; then
            export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${recorded}"
            return 0
        fi
        # Recorded label fails the shape check (e.g. corrupted/tampered) --
        # same fallback path as the empty-label case above.
        export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
        return 0
    fi

    # Not running (stopped/exited/paused/created/...): pin to the recorded
    # value only while it passes the shape check and is itself live.
    if _ssh_label_shape_ok "${recorded}" && ssh_socket_is_live "${recorded}"; then
        export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${recorded}"
        return 0
    fi

    # Recorded socket is dead. A no-recreate start against it hard-fails
    # inside Docker (ssh-bind-source-liveness.md, Q1(d)), so this is not
    # pinnable -- fall through to the live value, and flag the indicator for
    # phase 3's consent gate.
    export SSH_RECORDED_SOCK_DEAD=true
    if { [ "${CMD:-}" = "start" ] || [ "${CMD:-}" = "enter" ]; } \
        && ! ssh_socket_is_live "${SSH_AUTH_SOCK:-}"; then
        # No live fallback either -- a recreate would just bake in another
        # dead path (Docker Desktop silently creates an empty directory on
        # the host at a missing bind source; see the Q1 side note). Fail
        # closed before any container mutation, same message as fix_ssh()'s
        # own preflight failure so the two call sites cannot drift.
        print_ssh_agent_unreachable_message
        return 1
    fi
    # Either CMD isn't start/enter (no start path is being attempted, so
    # nothing here mutates the container -- render live without failing), or
    # CMD is start/enter and the live value is itself live.
    export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
    return 0
}

# Re-export AI_SANDBOX_SSH_AUTH_SOCK_HOST once a recreate of an EXISTING
# container has been confirmed (plan/notes/resolved-design.md, "Recreate
# adopts the live socket"), so the recreate adopts the current host agent the
# way `create` does, rather than baking in whatever
# select_ssh_render_source() above had already pinned (typically the
# recorded value, for a running container). Order of preference:
#
#   1. the live SSH_AUTH_SOCK, if it is live;
#   2. otherwise the recorded socket, if it is live -- already sitting in
#      AI_SANDBOX_SSH_AUTH_SOCK_HOST from the select_ssh_render_source() call
#      earlier in this invocation whenever it is live (a RUNNING container is
#      always pinned to the recorded value, a stopped one whenever that value
#      is live) -- so this needs no second docker inspect round trip to
#      re-fetch it;
#   3. otherwise the live value, unchanged from today's behaviour (a user
#      with no reachable agent at all; broadening this into a friendlier
#      error belongs to followup i3hO, not this plan).
#
# Call only once a recreate is already known/confirmed -- start_consent_gate()
# (below, phase-03/002) calls this right after a confirmed recreate of an
# existing container, running or stopped, before src/index.sh's `up -d`.
function adopt_ssh_source_for_recreate() {
    if ssh_socket_is_live "${SSH_AUTH_SOCK:-}"; then
        export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
        return 0
    fi
    if ssh_socket_is_live "${AI_SANDBOX_SSH_AUTH_SOCK_HOST:-}"; then
        return 0
    fi
    export AI_SANDBOX_SSH_AUTH_SOCK_HOST="${SSH_AUTH_SOCK:-}"
}

# Consent gate for src/index.sh's start/enter arm (phase-03/002;
# plan/notes/resolved-design.md, "Consent gate (phase 3)", which is
# authoritative, and plan/notes/stopped-drift-consent-policy.md). Decides how
# this invocation's `up -d` may treat an EXISTING container, so no existing
# container is ever recreated without consent -- running or stopped.
#
# $1 -- "true" if the container is running, "false" otherwise.
# $2 -- container_config_drifted()'s return code: 0 = drifted (up -d would
#       recreate), 1 = exists without drift, 2 = no container.
# Both are evaluated once by the caller, after ensure_image() and
# cleanup_stale_container(), and are also handed to
# should_reset_firewall_handshake() so neither is re-derived.
#
# Sets the global START_UP_MODE for start_compose_up() (below):
#   plain    -- no container, or no drift: nothing to consent to, no prompt.
#   recreate -- drift, and the recreate was confirmed (prompt answered yes,
#               --yes, or non-TTY auto-confirm via confirm_stop_running()).
#               adopt_ssh_source_for_recreate() has already run.
#   keep     -- stopped, drift, declined: start the container as it was
#               created (`up -d --no-recreate`); the changes are not applied.
# Returns 1 (caller exits 1, container untouched, nothing mutated) when:
#   - running, drift, declined (unchanged from before this plan);
#   - stopped, drift, declined, and SSH_RECORDED_SOCK_DEAD is "true"
#     (select_ssh_render_source()): a no-recreate start cannot succeed there
#     because the bind source is gone (plan/notes/ssh-bind-source-liveness.md,
#     Q1(d)), so this aborts instead (planner resolution, "Declining when the
#     recorded socket is dead");
#   - stopped, drift, declined, and this invocation's resolved EFFECTIVE_PROXY
#     would drop the docker capability that the persisted container's
#     ai.sandbox.docker-proxy label (is_docker_proxy_label_true()) says it
#     currently has: a no-recreate `up -d --no-recreate --remove-orphans`
#     start would tear down the docker-socket-proxy sidecar the unchanged
#     container still expects, so this aborts instead (phase-03/004, "Abort
#     Decline On Sidecar Drop") rather than falling through to `keep`;
#   - stopped, drift, declined, and the docker-inspect
#     is_docker_proxy_label_true() needs for this sidecar-drop check itself
#     fails (DOCKER_PROXY_LABEL_INSPECT_FAILED, that function's own header
#     comment above): fails toward the same abort as the "sidecar present"
#     case above rather than silently falling through to `keep`, printing a
#     one-line `warn:` to stderr, since is_docker_proxy_label_true()'s own
#     plain boolean return is indistinguishable from "no sidecar" here and
#     would otherwise reproduce the sidecar-torn-down-out-from-under-the-
#     container regression this whole check exists to prevent.
# Returns 0 otherwise.
# shellcheck disable=SC2034 # START_UP_MODE is this function's output, read by src/index.sh's start/enter arm
function start_consent_gate() {
    local running="$1" drift_rc="$2" recorded sidecar_will_drop=false
    START_UP_MODE=plain
    if [ "${drift_rc}" -ne 0 ]; then
        return 0
    fi

    if [ "${running}" = "true" ]; then
        confirm_stop_running "stop the running sandbox and recreate it with the requested options" || return 1
        START_UP_MODE=recreate
        adopt_ssh_source_for_recreate
        return 0
    fi

    if [ "${SSH_RECORDED_SOCK_DEAD:-false}" = "true" ]; then
        recorded="$(docker inspect -f '{{index .Config.Labels "ai.sandbox.ssh-auth-sock-host"}}' \
            "$(sandbox_container_name)" 2>/dev/null)" || recorded=""
        # Plain stderr, not qecho: this explains why a prompt is about to
        # appear (or why a decline will abort), so --quiet must not hide it.
        echo "The SSH agent socket this sandbox was created with (${recorded:-unknown}) is gone, so it can only be started by recreating it. 'ai-sandbox ${SANDBOX_NAME} fix-ssh' does this non-interactively." >&2
    fi

    # EFFECTIVE_PROXY (src/index.sh) is this invocation's resolved
    # composition, already exported before command dispatch -- read as a
    # global here, same as SSH_RECORDED_SOCK_DEAD and SANDBOX_NAME above.
    # is_docker_proxy_label_true() (above) reads the persisted container's
    # actual ai.sandbox.docker-proxy label, also setting
    # DOCKER_PROXY_LABEL_INSPECT_FAILED so this call site -- and only this
    # one -- can tell "label absent/false" apart from "inspect itself
    # failed" (that function's own header comment). When the label is true,
    # or the inspect fails, but this invocation would resolve the capability
    # away, a no-recreate `up -d --remove-orphans` (start_compose_up()'s
    # `keep` mode) would drop the docker-socket-proxy sidecar out from under
    # the unchanged container -- phase-03/002's Requirement 5 regression
    # (firewall-init then restarts against the missing sidecar and the
    # container exits). Abort instead of falling through to `keep`,
    # mirroring the dead-socket abort just above.
    if [ "${EFFECTIVE_PROXY:-false}" != "true" ]; then
        DOCKER_PROXY_LABEL_INSPECT_FAILED=false
        if is_docker_proxy_label_true; then
            sidecar_will_drop=true
            # Plain stderr, not qecho: mirrors the dead-socket explanatory line
            # above -- this explains why a decline will abort, so --quiet must
            # not hide it.
            echo "Declining this recreate will leave the sandbox unable to start, because dropping the docker capability would remove the docker-socket-proxy sidecar this stopped instance currently depends on." >&2
        elif [ "${DOCKER_PROXY_LABEL_INSPECT_FAILED:-false}" = "true" ]; then
            sidecar_will_drop=true
            echo "warn: could not inspect sandbox '${SANDBOX_NAME}' to check whether it currently has a docker-socket-proxy sidecar; treating this the same as 'yes, it does' rather than risk dropping one out from under it." >&2
        fi
    fi

    if confirm_stop_running \
        "recreate the stopped sandbox with the changed configuration (anything changed inside the container outside mounted volumes will be lost)" \
        "Not recreating."; then
        START_UP_MODE=recreate
        adopt_ssh_source_for_recreate
        return 0
    fi

    if [ "${SSH_RECORDED_SOCK_DEAD:-false}" = "true" ]; then
        echo "Error: sandbox '${SANDBOX_NAME}' cannot be started without recreating it, because its SSH agent socket is gone. Run 'ai-sandbox ${SANDBOX_NAME} fix-ssh', or re-run with --yes to recreate it." >&2
        return 1
    fi
    if [ "${sidecar_will_drop}" = "true" ]; then
        echo "Error: sandbox '${SANDBOX_NAME}' cannot be started without recreating it, because doing so would drop a capability its running docker-socket-proxy sidecar depends on. Re-run with --yes (or answer 'y') to recreate it with the dropped capability." >&2
        return 1
    fi
    START_UP_MODE=keep
    return 0
}

# Run this start/enter invocation's `docker compose up -d` in the mode
# start_consent_gate() (above) chose, then record the applied mount state
# where (and only where) this `up -d` actually applied it.
#
# $1 -- START_UP_MODE: plain | recreate | keep.
#
# plain/recreate: `up -d --remove-orphans`, then _vo_write_mounts_state().
# keep: `up -d --no-recreate --remove-orphans`, then a notice (plain echo to
#   stderr, so --quiet does not hide it) that the changes were not applied.
#   _vo_write_mounts_state() is deliberately skipped (followup fism's
#   write-after-success rule): the container kept its creation-time binds,
#   so recording this invocation's computed mount set would record binds
#   that were never applied.
#
# --remove-orphans (followup iLwl): this invocation's own resolved
# composition can legitimately drop a capability that adds a sidecar
# container/network (e.g. docker-compose.proxy.yaml's docker-socket-proxy) --
# most notably an explicit `start --profile <non-docker>` against a
# docker-capable instance, which should_force_proxy_label_fallback() lets
# through rather than silently reverting (the "explicit invocation always
# wins" rule, docs/architecture.md). Without --remove-orphans, `up -d` only
# warns ("Found orphan containers") and leaves the dropped sidecar running,
# orphaned outside every compose file this invocation passes. With it, the
# whole compose project's container set follows this invocation's
# composition.
#
# Called as a plain statement (never inside `||`/`&&`/`if`) so the caller's
# `set -e` still aborts on a failed `up -d` before the mounts-state write.
function start_compose_up() {
    local mode="$1"
    if [ "${mode}" = "keep" ]; then
        docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} up -d --no-recreate --remove-orphans
        echo "Notice: the requested or detected configuration changes were NOT applied; sandbox '${SANDBOX_NAME}' was started as it was created. Re-run with --yes (or answer 'y') to recreate it with the changes." >&2
        return 0
    fi
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} up -d --remove-orphans
    # `${MOUNTS_STATE_FILE:-}`-gated (nounset-safe): always set in a real
    # invocation (assembled in src/index.sh before command dispatch); the
    # guard only matters to a unit test exercising this in isolation.
    if [ -n "${MOUNTS_STATE_FILE:-}" ]; then
        _vo_write_mounts_state "${MOUNTS_STATE_FILE}"
    fi
}

# instance_cache_dir: echo the per-instance host cache directory that holds
# this instance's generated compose file, mounts-state record, and Claude
# credential artifact/marker (docker-compose.generated.yaml,
# mounts-state.json, claude-credentials.json,
# claude-credentials-mountpoint.created).
#
# Derived from SANDBOX_NAME alone -- the same
# "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}" expression
# src/index.sh (GENERATED_COMPOSE / MOUNTS_STATE_FILE) and
# claude_credentials_artifact_path() / claude_credentials_mount_point_marker_path()
# (src/claude-credentials.sh) already build independently; this is a display/
# removal-path helper, not a new source of truth.
#
# A caller that intends to `rm -rf` this path MUST guard on a non-empty
# SANDBOX_NAME first: the anonymous (unnamed) default instance has
# SANDBOX_NAME="" here, which collapses this expression down to
# "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox" itself -- the SHARED cache root
# every named instance's own subdirectory lives under, and where
# src/tool-versions.sh / src/github-ranges.sh also cache tool downloads and
# the GitHub IP-range snapshot. This function still echoes that (correct, if
# dangerous for `rm -rf`) path for a blank SANDBOX_NAME rather than special-
# casing it -- narrowing to a safe removal is each caller's job, exactly like
# claude_credentials_artifact_path() above it leaves teardown gating to its
# own caller.
function instance_cache_dir() {
    printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}"
}

# remove_instance_cache_dir: teardown entry point for `delete`/`clean`
# (followup 5bp3(a)). Removes instance_cache_dir() -- docker-compose.
# generated.yaml, mounts-state.json, and any credential artifact/marker
# remove_claude_credentials_state() didn't already remove -- so a deleted
# instance stops leaking its per-instance cache directory.
#
# Guarded on a non-empty SANDBOX_NAME: see instance_cache_dir()'s own header
# comment above for why an unguarded `rm -rf` would, for the anonymous
# (unnamed) default instance, delete the entire shared ai-sandbox cache root
# -- every other instance's subdirectory and every tool-cache download along
# with it. A blank SANDBOX_NAME is therefore a silent no-op here, same
# shape as remove_claude_credentials_state()'s own always-best-effort
# contract: a failed/skipped cleanup never fails a delete/clean.
function remove_instance_cache_dir() {
    [ -n "${SANDBOX_NAME}" ] || return 0
    rm -rf "$(instance_cache_dir)" 2>/dev/null || true
    return 0
}

# Emit tab-separated rows for each managed ai-sandbox container:
#   name<TAB>state<TAB>profiles
# Sorted by container name. Uses docker ps -a with label filter.
# Requires Docker Engine 23+ for the .Label "..." format syntax
# (Docker Desktop on macOS satisfies this).
#
# The second filter (presence-only, no "=value") excludes the firewall-init
# sidecar (docker/docker-compose.yaml): docker/scripts/assemble-dockerfile.sh
# bakes `LABEL ai.sandbox.managed="true"` directly into the image itself, so
# EVERY container started from it -- including firewall-init, which declares
# no `labels:` block of its own -- carries ai.sandbox.managed=true and matches
# the first filter alone. ai.sandbox.instance, by contrast, is set only by the
# ai-sandbox service's own `labels:` block (docker-compose.yaml), never baked
# into the image, so firewall-init never carries that label key at all (not
# even empty) and this second filter drops it cleanly. Without it, `ls`
# rendered one spurious blank-named exited row per instance -- one for each
# instance's own firewall-init-1 sidecar (followup 5bp3(b)).
function list_instances() {
    docker ps -a \
        --filter "label=ai.sandbox.managed=true" \
        --filter "label=ai.sandbox.instance" \
        --format '{{.Label "ai.sandbox.instance"}}\t{{.State}}\t{{.Label "ai.sandbox.profiles"}}' \
        2>/dev/null \
    | sort
}

# List installed claude plugin names (without @marketplace suffix), one per line.
# Returns nothing if the installed_plugins.json manifest is missing.
function list_installed_plugins() {
    local manifest="${HOME}/.claude/plugins/installed_plugins.json"
    if [ ! -f "${manifest}" ]; then
        return 0
    fi
    jq -r '.plugins // {} | keys[]' "${manifest}" 2>/dev/null \
        | sed -E 's/@[^@]+$//' \
        | sort -u
}

# List installed claude plugin install paths (the `installPath` of each recorded
# install), one per line. These can sit outside ~/.claude. Returns nothing if
# the manifest is missing.
function list_installed_plugin_paths() {
    local manifest="${HOME}/.claude/plugins/installed_plugins.json"
    if [ ! -f "${manifest}" ]; then
        return 0
    fi
    jq -r '.plugins // {} | .[] | arrays | .[] | objects | .installPath | strings' \
        "${manifest}" 2>/dev/null \
        | sort -u
}
