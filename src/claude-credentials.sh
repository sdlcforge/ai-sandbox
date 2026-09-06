# shellcheck shell=bash

# ---------------------------------------------------------------------------
# Mirror-mode Claude credential intake.
#
# This module is deliberately SEPARATE from src/credentials.sh. That file owns
# the clean-slate (`--clean`) path: it reads the host Keychain / the host's
# ~/.claude/.credentials.json and hands the result to the container through
# AI_SANDBOX_CREDENTIALS_JSON_B64. It is not extended here, and nothing in this
# file reads the host Keychain. Keeping the two paths in two files is what
# makes the --clean boundary legible.
#
# What this module does: accept a Claude Code credential the CALLER already
# holds and materialize it as a per-instance host-side artifact that mirror
# mode can bind-mount over the container's ~/.claude/.credentials.json.
# ai-sandbox never goes looking for a credential -- it only accepts one.
#
# --- Input contract (the `flow` side consumes this verbatim) ---------------
#
#   AI_SANDBOX_CLAUDE_TOKEN_FILE  -- absolute path to a regular, readable file
#                                    whose single line is a `claude setup-token`
#                                    value (`sk-ant-oat01-...`). The TOKEN
#                                    ITSELF is never an ai-sandbox input: it
#                                    never appears in argv, and (because it is
#                                    read straight from the file by awk/jq)
#                                    never enters a shell variable or a `set -x`
#                                    trace either.
#
# A file path rather than a direct `AI_SANDBOX_CLAUDE_TOKEN` value because
# ai-sandbox shells out to a lot of helpers (docker, jq, node
# profile-installer.js, docker/scripts/assemble-dockerfile.sh, security, ...)
# and a token in ai-sandbox's own environment would be inherited by every one
# of them. That is the exact hazard flow-claude's launcher avoids by never
# `export`ing its token; a path-valued variable gives ai-sandbox the same
# posture. `ps eww` on the ai-sandbox process shows a path, never a credential.
#
# --- Transport: nested single-file bind mount ------------------------------
#
# The artifact written here is bind-mounted (by the compose wiring, NOT by this
# module) over ${HOST_HOME}/.claude/.credentials.json inside the container --
# a child bind nested inside the mirrored ~/.claude directory bind. Four hard
# constraints attach to that shape. All four are empirically established
# against Claude Code 2.1.261 and are NOT stylistic:
#
#  1. ANY host-side writer of this file writes IN PLACE (`> file`, or
#     open+truncate+write) -- never mktemp + mv. A host-side rename-replace
#     while the container is live leaves the mount root at `...//deleted` and
#     the container path permanently ENOENT for the rest of the container's
#     life. This is the OPPOSITE of the mktemp-then-move idiom used elsewhere
#     in this repo (src/utils.sh, src/status.sh) and of flow-claude's
#     account-config.sh atomic-write contract, so it cannot be left implicit.
#  2. The mount point must exist inside the mirrored ~/.claude before the
#     container starts, or Docker creates it on the host and leaves a stray
#     empty 0644 file behind after the container exits. Implemented here by
#     ensure_claude_credentials_mount_point(); teardown of what it creates is
#     driven by the marker it writes.
#  3. The mirrored ~/.claude must stay writable (never `:ro`): an in-container
#     credential refresh stages `.credentials.json.tmp.<8 hex>` and both lock
#     files (`.storage-write`, `.oauth_refresh.lock`) in the TARGET's
#     directory, and EROFS there is rethrown rather than falling back.
#  4. rename() over the bind returns EBUSY, which is inside Claude Code's own
#     fallback set {EXDEV, EPERM, EEXIST, EBUSY}, so its credential write
#     degrades transparently to an in-place truncate-and-rewrite. That is WHY
#     this design works; it is a load-bearing dependency on observed behavior
#     of Claude Code 2.1.261, not a coincidence.
#
# --- Why the emitted JSON looks the way it does ----------------------------
#
# Claude Code's stored-credential arm is the LAST rung of its auth ladder and
# gates on `lx(r?.scopes) && r?.accessToken`, where
# `lx(e) = Array.isArray(e) && e.includes("user:inference")`. The proven
# CLAUDE_CODE_OAUTH_TOKEN route synthesizes its own credential object with
# `scopes: D0()`, and `D0()` defaults to exactly `["user:inference"]`. So the
# wrapper below carries that one scope: it is what makes a bare setup-token
# usable through the file route at all. Verified end to end against the
# image's own Linux claude 2.1.261: with this shape the bearer reaching the
# API is the setup-token itself; with `scopes: []` the session dies at
# `Not logged in - Please run /login`.
#
# refreshToken is `null`, NOT `""`. The two are not interchangeable:
# `Q0()`/`Z0()` treat `refreshToken === ""` as "this credential is logged
# out", while `null` (which is what the proven CLAUDE_CODE_OAUTH_TOKEN route
# itself produces) does not. Either way there is no refresh token to
# duplicate, which is the point -- Claude Code's invalid_grant handler
# (`UUe()`) wipes the LOSING credential store to
# {accessToken:"", refreshToken:"", expiresAt:0}, so two independent
# refreshers sharing one refresh token means one side is silently logged out.
# This module must never emit a real refreshToken under any circumstances;
# the input contract above (a bare token, not a claudeAiOauth object) is what
# structurally guarantees it cannot.
#
# expiresAt is a far-future sentinel, not a claim about the token's real
# lifetime. A zero or past value makes Claude Code fire its proactive-refresh
# path, which -- with no refresh token -- fails as
# `OAuth session expired and could not be refreshed`. A far-future value keeps
# the local expiry check quiet and lets the server stay authoritative. The
# consequence, which is the same one the CLAUDE_CODE_OAUTH_TOKEN route
# already has, is that a genuinely expired setup-token surfaces as a plain
# 401 rather than a friendly "session expired" message.
# ---------------------------------------------------------------------------

# Claude Code will not accept a stored credential whose scopes array lacks
# this value (its `lx()` gate). Named so the coupling is greppable.
AI_SANDBOX_CLAUDE_CREDENTIAL_SCOPE='user:inference'

# Seconds added to `now` for the synthesized wrapper's expiresAt. See the
# header: a local "do not proactively refresh" sentinel, nothing more.
AI_SANDBOX_CLAUDE_CREDENTIAL_TTL_SECS=31536000 # 365 days

# claude_credentials_artifact_path: echo the per-instance host path of the
# staged credential artifact.
#
# Derived from SANDBOX_NAME alone so the compose-wiring and teardown paths can
# recompute it without this module having run. Deliberately built from the
# same `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/` expression
# src/index.sh already uses for docker-compose.generated.yaml, including its
# behavior for an empty SANDBOX_NAME (the anonymous instance), so both files
# always land in the same per-instance directory.
function claude_credentials_artifact_path() {
    printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/claude-credentials.json"
}

# claude_credentials_mount_point_path: echo the HOST path the credential
# artifact is bind-mounted over -- the machine-default credential location
# inside the mirrored ~/.claude.
#
# Reads ${HOME} directly rather than ${HOST_HOME}: HOST_HOME is exported by
# src/index.sh well AFTER the compose-assembly phase this runs above, so it is
# empty here. (src/utils.sh does the same thing for the same reason.) The two
# are the same value -- src/index.sh sets HOST_HOME=${HOME} -- so the path this
# yields is exactly the one docker-compose.claude-credentials.yaml's
# ${HOST_HOME}-interpolated bind target resolves to at `docker compose` time.
function claude_credentials_mount_point_path() {
    printf '%s\n' "${HOME}/.claude/.credentials.json"
}

# claude_credentials_mount_point_marker_path: echo the per-instance host path
# of the marker recording that THIS instance pre-created the bind mount point.
#
# --- The marker contract (teardown consumes this) --------------------------
#
# Path:    <per-instance cache dir>/claude-credentials-mountpoint.created
#          -- the same directory claude-credentials.json and
#          docker-compose.generated.yaml live in, derivable from SANDBOX_NAME
#          alone.
# Content: exactly two `key=value` lines, in this order:
#
#              mountpoint=<absolute host path that was created>
#              claude_dir_created=<true|false>
#
#          `mountpoint` is the file this instance created (always the value of
#          claude_credentials_mount_point_path() as of that run; recorded
#          literally so teardown never has to re-derive it from a possibly
#          different HOME). `claude_dir_created` says whether the enclosing
#          ~/.claude DIRECTORY had to be created too.
#
# Presence semantics: the marker is written if and only if this instance
# created the mount point, and it is rewritten in the same breath as every
# creation. It is NOT written when the file already existed -- a pre-existing
# host file is user state and must never be removed on ai-sandbox's authority.
# Teardown is expected to remove the marker along with what it names.
#
# Two rules for whoever implements teardown:
#
#  * Remove the mountpoint only if it is still EMPTY (`[ ! -s ... ]`). Between
#    creation and teardown the user may have run `claude` on the host, which
#    would write a real credential into that very path; the marker says
#    ai-sandbox created the file, not that its current content is disposable.
#  * Concurrent instances share this one host path. The first instance to
#    start creates it and gets the marker; later instances find it present and
#    write no marker. So the marker-holder may tear down while another
#    instance is still live, which merely re-exposes the stray-file case for
#    that instance rather than corrupting anything -- but it is a real
#    cross-instance race and belongs to the teardown design, not here.
function claude_credentials_mount_point_marker_path() {
    printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/claude-credentials-mountpoint.created"
}

# validate_claude_token_file: check that $1 names a usable token file.
#
# Prints a short machine-readable reason to stdout and returns 1 when it does
# not. NEVER prints, echoes, or assigns the token value itself -- validation
# runs entirely inside awk, reading the file directly, so the credential does
# not pass through a shell variable, an argv, or a `set -x` trace.
function validate_claude_token_file() {
    local token_file="${1:-}"

    if [ -z "${token_file}" ]; then printf 'unset\n'; return 1; fi
    if [ ! -e "${token_file}" ]; then printf 'missing\n'; return 1; fi
    if [ -d "${token_file}" ]; then printf 'not-a-file\n'; return 1; fi
    if [ ! -f "${token_file}" ]; then printf 'not-a-file\n'; return 1; fi
    if [ ! -r "${token_file}" ]; then printf 'unreadable\n'; return 1; fi

    # One pass, no capture. Blank/whitespace-only lines are tolerated (a
    # caller's trailing newline is not an error); anything else is not.
    # The shape check rejects, among other things, a whole claudeAiOauth JSON
    # object being handed in -- which is what keeps requirement 3 (never
    # duplicate a refreshToken) structurally true rather than merely intended.
    LC_ALL=C awk '
        {
            line = $0
            gsub(/\r/, "", line)
            gsub(/^[ \t]+/, "", line)
            gsub(/[ \t]+$/, "", line)
            if (line == "") next
            n++
            if (n == 1) tok = line
        }
        END {
            # Shape before length: for anything that is not a token at all
            # (a stray log line, a path, a JSON blob) "not token-shaped" is
            # the actionable message, whereas a length complaint about it
            # would just be confusing.
            if (n == 0)             { print "empty";     exit 1 }
            if (n > 1)              { print "multiline"; exit 1 }
            if (tok !~ /^sk-ant-[A-Za-z0-9_-]+$/) { print "bad-shape"; exit 1 }
            if (length(tok) < 20)   { print "too-short"; exit 1 }
            if (length(tok) > 4096) { print "too-long";  exit 1 }
        }
    ' "${token_file}"
}

# claude_token_file_error_detail: map a validate_claude_token_file() reason
# code to the human half of the fail-closed message.
function claude_token_file_error_detail() {
    case "${1:-}" in
        missing)    printf 'no such file\n' ;;
        not-a-file) printf 'not a regular file\n' ;;
        unreadable) printf 'file is not readable\n' ;;
        empty)      printf 'file is empty (or contains only blank lines)\n' ;;
        multiline)  printf 'file contains more than one non-blank line; expected exactly one\n' ;;
        too-short)  printf 'value is too short to be a token\n' ;;
        too-long)   printf 'value is too long to be a token\n' ;;
        bad-shape)  printf "value is not a plausible Claude token (it does not match 'sk-ant-<...>')\n" ;;
        *)          printf 'file could not be validated\n' ;;
    esac
}

# ensure_mirror_mode_credentials: intake the caller-supplied token and stage it
# as this instance's credential artifact. Exports
# AI_SANDBOX_CLAUDE_CREDENTIALS_FILE (a path, never a secret) on success.
#
# Three outcomes, and the difference between the first two is load-bearing:
#
#  * No input at all -> return 0, silently, having created nothing. This is the
#    overwhelmingly common case for every existing ai-sandbox user and must
#    behave EXACTLY as it did before this module existed: no error, no warning
#    on every launch, no new host state. ai-sandbox cannot know whether a
#    caller INTENDED to supply a token, so there is no ai-sandbox-level error
#    for an absent input. (The "sandbox mode requires a configured account"
#    check belongs to the caller, which does know.)
#  * Input present but unusable -> hard error on stderr, return 1. The caller
#    site turns that into a non-zero exit BEFORE any container is started. It
#    never falls back to a host Keychain read, and never starts a container
#    that would die at /login.
#  * Input present and usable -> write the artifact, export its path.
function ensure_mirror_mode_credentials() {
    local token_file="${AI_SANDBOX_CLAUDE_TOKEN_FILE:-}"

    # AI_SANDBOX_CLAUDE_CREDENTIALS_FILE is an OUTPUT of this function, never
    # an input. Clearing any inherited value up front is what lets the compose
    # gate in src/index.sh, and ensure_claude_credentials_mount_point() below,
    # treat "the variable is non-empty" as "this run staged a credential" --
    # rather than mounting, or pre-creating host state for, a path some parent
    # process happened to export.
    unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE

    # No input: today's behavior, unchanged and silent.
    if [ -z "${token_file}" ]; then
        return 0
    fi

    local reason
    if ! reason="$(validate_claude_token_file "${token_file}")"; then
        echo "Error: AI_SANDBOX_CLAUDE_TOKEN_FILE ('${token_file}') is unusable: $(claude_token_file_error_detail "${reason}"). Expected a readable file whose single line is a 'claude setup-token' value. Fix the file or unset AI_SANDBOX_CLAUDE_TOKEN_FILE; ai-sandbox will not fall back to any other credential source." 1>&2
        return 1
    fi

    local cred_file cred_dir expires_at
    cred_file="$(claude_credentials_artifact_path)"
    cred_dir="$(dirname "${cred_file}")"
    if ! mkdir -p "${cred_dir}"; then
        echo "Error: could not create the per-instance cache directory '${cred_dir}' for the Claude credential artifact." 1>&2
        return 1
    fi

    expires_at=$(( ( $(date +%s) + AI_SANDBOX_CLAUDE_CREDENTIAL_TTL_SECS ) * 1000 ))

    # The write. Two things here are contracts, not preferences:
    #
    #  * `umask 077` rather than a create-then-chmod: the file is CREATED at
    #    0600, so it never exists in a world-readable state, not even briefly.
    #  * `> "${cred_file}"` truncates an EXISTING file in place, preserving its
    #    inode. Constraint 1 in this file's header: a host-side rename-replace
    #    of this path while a container holds it as a bind source breaks the
    #    mount permanently. Do not "improve" this into mktemp + mv.
    #
    # jq --rawfile reads the token straight out of the file into jq: the value
    # never becomes a shell variable and never lands in any argv (which rules
    # out `jq --arg`), so it cannot leak through `ps` or a shell trace.
    if ! ( umask 077
           jq -n \
              --rawfile tok "${token_file}" \
              --argjson exp "${expires_at}" \
              --arg scope "${AI_SANDBOX_CLAUDE_CREDENTIAL_SCOPE}" \
              '{claudeAiOauth: {
                   accessToken: ($tok | sub("^\\s+";"") | sub("\\s+$";"")),
                   refreshToken: null,
                   expiresAt: $exp,
                   scopes: [$scope],
                   subscriptionType: null,
                   rateLimitTier: null
                 }}' > "${cred_file}" ); then
        echo "Error: failed to write the Claude credential artifact to '${cred_file}'." 1>&2
        return 1
    fi

    AI_SANDBOX_CLAUDE_CREDENTIALS_FILE="${cred_file}"
    export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    qecho "Claude credential staged for this instance at ${cred_file} (mode 0600)."
    return 0
}

# ensure_claude_credentials_mount_point: make sure the host path the credential
# artifact is bind-mounted over exists BEFORE the container starts.
#
# No-op unless this run actually staged a credential
# (AI_SANDBOX_CLAUDE_CREDENTIALS_FILE set by ensure_mirror_mode_credentials
# above), so it creates no host state on any path where no container is about
# to start.
#
# Why it exists: on a Keychain-only host ~/.claude/.credentials.json does not
# exist -- precisely the case this transport hits. Docker then creates the
# bind's mount point on the host itself, as root, and leaves a stray empty
# 0644 file behind in the user's real ~/.claude after the container exits.
# Unconsented host state in ~/.claude is the exact defect this whole path
# exists to avoid, so ai-sandbox creates the mount point on its own terms
# instead: empty, 0600, owned by the invoking user.
#
# An empty file is safe for Claude Code: the plaintext store's read
# JSON-parses and returns null on failure, and on macOS the Keychain leg is
# tried first anyway. In practice the container never sees the empty file at
# all -- the bind covers it for the container's whole life.
#
# THE RULE THAT MATTERS MOST: a host file that already exists -- with any
# content, including a user's real credential -- is never truncated,
# rewritten, chmod'ed, or removed here. ai-sandbox only ever ADDS a file that
# was absent, and only then records the marker that authorizes teardown to
# take it away again.
function ensure_claude_credentials_mount_point() {
    if [ -z "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-}" ]; then
        return 0
    fi

    local mount_point claude_dir marker dir_created='false'
    mount_point="$(claude_credentials_mount_point_path)"
    claude_dir="$(dirname "${mount_point}")"
    marker="$(claude_credentials_mount_point_marker_path)"

    # ~/.claude may not exist either. Create it at 0700 rather than letting
    # Docker create it as a root-owned directory -- but only here, on the path
    # where a container is genuinely about to start.
    if [ ! -d "${claude_dir}" ]; then
        if ! ( umask 077; mkdir -p "${claude_dir}" ); then
            echo "Error: could not create '${claude_dir}', which the Claude credential mount point lives in." 1>&2
            return 1
        fi
        dir_created='true'
    fi

    if [ -e "${mount_point}" ] || [ -L "${mount_point}" ]; then
        # Already there: leave it exactly as found, and write no marker. This
        # run did not create the file, so nothing may later remove it on this
        # run's authority. Any marker from an earlier run of this instance is
        # left alone -- its subject is still the file sitting right here, so
        # it is still accurate.
        return 0
    fi

    # Created at 0600 via umask, never create-then-chmod: the file must not
    # exist in a world-readable state even briefly, since a refresh write from
    # inside the container could in principle land on it.
    if ! ( umask 077; : > "${mount_point}" ); then
        echo "Error: could not create the Claude credential mount point '${mount_point}'. Without it Docker would create it as a stray root-owned file in your ~/.claude." 1>&2
        return 1
    fi

    if ! ( umask 077
           printf 'mountpoint=%s\nclaude_dir_created=%s\n' "${mount_point}" "${dir_created}" > "${marker}" ); then
        # The mount point is created and usable; only the teardown record
        # failed. Warn rather than abort -- refusing to start a container over
        # a bookkeeping failure would be worse than the stray file it risks.
        echo "warn: created the Claude credential mount point '${mount_point}', but could not record the teardown marker '${marker}'. You may need to remove that file by hand." 1>&2
    fi

    qecho "Pre-created the Claude credential mount point at ${mount_point} (empty, mode 0600)."
    return 0
}

# warn_anthropic_api_key_precedence: say so when the host's ANTHROPIC_API_KEY
# will outrank the credential ai-sandbox just staged.
#
# docker/docker-compose.yaml passes ANTHROPIC_API_KEY from the host
# environment into every container, and Claude Code's precedence ladder puts
# it ABOVE the stored credential: in headless (-p) mode -- the mode
# flow-claude uses most -- it wins outright and silently, and interactively it
# prompts for approval. So a host with that variable set gets a container that
# does not use the credential mounted for it, with nothing on screen to say
# why. One line of stderr here is cheap next to that debugging session.
#
# Deliberately not qecho: QUIET=1 is src/utils.sh's unconditional default, and
# a warning nobody sees is not a warning. Silent unless BOTH are present, so
# it adds no noise to any existing invocation.
function warn_anthropic_api_key_precedence() {
    if [ -z "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-}" ]; then
        return 0
    fi
    if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
        return 0
    fi
    echo "warn: ANTHROPIC_API_KEY is set on the host and is passed into the container, where it OUTRANKS the Claude credential ai-sandbox just staged (silently in headless '-p' mode; with an approval prompt interactively). Unset ANTHROPIC_API_KEY if you want the staged credential to be used." 1>&2
    return 0
}

# warn_claude_token_ignored_under_clean_slate: tell the caller its token is
# being ignored, when one was supplied alongside --clean.
#
# --clean forces static mode and has its own, unrelated credential path
# (ensure_clean_slate_credentials, src/credentials.sh). A supplied token must
# not silently do nothing there -- but it must not be a hard error either, so
# that clean-slate behavior itself is completely unchanged by this phase.
# Silent when no token was supplied, which is the normal --clean case.
function warn_claude_token_ignored_under_clean_slate() {
    if [ -z "${AI_SANDBOX_CLAUDE_TOKEN_FILE:-}" ]; then
        return 0
    fi
    echo "warn: AI_SANDBOX_CLAUDE_TOKEN_FILE is set, but this is a clean-slate (--clean) invocation, which has its own credential path. The supplied token is IGNORED and no per-instance credential file is written. Re-run without --clean to use it." 1>&2
    return 0
}
