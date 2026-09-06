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
#     empty 0644 file behind after the container exits. (Owned by the compose
#     wiring / lifecycle tasks, not by this module.)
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
