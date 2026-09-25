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
# Two rules the teardown path below is built on (see
# remove_claude_credentials_mount_point()'s gates (c) and (d)):
#
#  * Remove the mountpoint only if it is still EMPTY (`[ ! -s ... ]`). Between
#    creation and teardown the user may have run `claude` on the host, which
#    would write a real credential into that very path; the marker says
#    ai-sandbox created the file, not that its current content is disposable.
#  * Concurrent instances share this one host path. The first instance to
#    start creates it and gets the marker; later instances find it present and
#    write no marker. So the marker-holder could otherwise tear down while
#    another instance is still live; teardown therefore checks Docker's own
#    running-container list before unlinking.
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
    # `umask 077` on the DIRECTORY too, not just on the file write below. The
    # artifact inside it is a plaintext credential; a 0755 enclosing directory
    # (the usual ambient-umask default) would let any local user traverse into
    # it and stat the credential's name, size, and mtime even though the file
    # itself is 0600. Same treatment ensure_claude_credentials_mount_point()
    # already gives ~/.claude, for the same reason.
    if ! ( umask 077; mkdir -p "${cred_dir}" ); then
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
    #
    # `set -o noclobber` closes the TOCTOU window between the existence test
    # just above and this write. Without it, anything that recreated the path
    # as a SYMLINK in between would have the `>` redirection follow it, so
    # ai-sandbox would truncate a file it never checked -- the plain `>` here
    # is the only place in this module that could clobber a path it did not
    # verify. With noclobber the redirection opens O_CREAT|O_EXCL and simply
    # FAILS instead, for a symlink (dangling or not) exactly as for a regular
    # file. `2>/dev/null` suppresses bash's own "cannot overwrite existing
    # file" text; the branch below says what matters.
    if ! ( umask 077; set -o noclobber; : > "${mount_point}" ) 2>/dev/null; then
        if [ -e "${mount_point}" ] || [ -L "${mount_point}" ]; then
            # Lost the race: something else put a file (or a symlink) at the
            # path between the check above and this write. Identical outcome
            # to finding it already there on entry -- leave it exactly as
            # found and write no marker, since this run did not create it and
            # so may never claim the authority to remove it.
            return 0
        fi

        # A genuine creation failure. Roll back the ~/.claude THIS call
        # created moments ago: the marker that authorizes teardown to remove
        # that directory is only written after the mount point exists, so
        # returning now without the rmdir would strand an empty,
        # ai-sandbox-created ~/.claude on the host that nothing is ever
        # allowed to clean up -- the exact unconsented-host-state defect this
        # function exists to prevent. `rmdir` succeeds only on an empty
        # directory, so it can never take anything else with it.
        if [ "${dir_created}" = 'true' ]; then
            rmdir "${claude_dir}" 2>/dev/null || true
        fi
        echo "Error: could not create the Claude credential mount point '${mount_point}'. Without it Docker would create it as a stray root-owned file in your ~/.claude." 1>&2
        return 1
    fi

    # Same symlink-safety treatment for the marker write, with one difference:
    # the marker is REWRITTEN in the same breath as every creation (see the
    # marker contract above), and a bare exclusive create would fail against a
    # stale marker left by an earlier run whose mount point has since been
    # removed by hand. So unlink first -- `rm -f` removes a symlink itself
    # rather than following it -- and let noclobber make the create that
    # follows exclusive.
    if ! ( umask 077
           rm -f "${marker}"
           set -o noclobber
           printf 'mountpoint=%s\nclaude_dir_created=%s\n' "${mount_point}" "${dir_created}" > "${marker}" ) 2>/dev/null; then
        # The mount point is created and usable; only the teardown record
        # failed. Warn rather than abort -- refusing to start a container over
        # a bookkeeping failure would be worse than the stray file it risks.
        echo "warn: created the Claude credential mount point '${mount_point}', but could not record the teardown marker '${marker}'. You may need to remove that file by hand." 1>&2
    fi

    qecho "Pre-created the Claude credential mount point at ${mount_point} (empty, mode 0600)."
    return 0
}

# claude_credentials_cmd_starts_container: return 0 when $1 is one of the CMD
# values that can actually bring a container up, and so is a command for which
# the credential dimension has any effect at all.
#
# Same five verbs as src/index.sh's two credential guards (start/enter/create/
# up/fix-ssh), for the same reasons -- fix-ssh included because fix_ssh()
# (src/utils.sh) re-runs `up -d --force-recreate` against COMPOSE_FILES as
# assembled. Kept as a function here (rather than a third inline copy of the
# case list) because resolve_claude_credentials_dimension() below needs the
# same test from a different phase of src/index.sh.
function claude_credentials_cmd_starts_container() {
    case "${1:-}" in
        start|enter|create|up|fix-ssh) return 0 ;;
        *) return 1 ;;
    esac
}

# resolve_claude_credentials_dimension: settle whether THIS invocation carries
# a mirror-mode Claude credential, leaving the answer in CLAUDE_CREDENTIALS
# ("true"/"false"). $1 -- the CMD value.
#
# --- Why this is a persisted config-input dimension at all -----------------
#
# A container started with the credential fragment has a different mount set
# from one started without it, so the two are not interchangeable and
# running_config_matches() (src/utils.sh) has to be able to tell them apart --
# via the ai.sandbox.claude-credentials label. But the input that produces the
# credential (AI_SANDBOX_CLAUDE_TOKEN_FILE) is a one-shot: a later
# `ai-sandbox <name> enter` with no environment at all would otherwise compare
# unequal against the running container's label and prompt a spurious
# recreate. So the dimension joins the ai.sandbox.config record as an additive
# eleventh boolean field, exactly as allow_egress/static_playground/add_host
# did before it, and restore_saved_config() rehydrates it into
# CLAUDE_CREDENTIALS on every per-instance command except `create`. A flagless
# invocation then re-emits the same fragment against the still-present
# per-instance artifact, and nothing is recreated.
#
# A BOOLEAN, never the token, and never a hash or fingerprint of it: the
# ai.sandbox.config label is base64 but not secret, and `detail`/`status`
# renders the decoded record straight back to the user (src/status.sh).
#
# --- The three inputs, in precedence order --------------------------------
#
#  1. Clean-slate mode has its own, disjoint credential path -- the dimension
#     is never active there.
#  2. A token supplied to THIS run wins outright. Intake runs a few phases
#     later and either stages the artifact or hard-exits, so "a token was
#     supplied" is a safe stand-in for "an artifact will exist" here, where
#     the config record is assembled before intake has run.
#  3. Otherwise the restored value, but only if the per-instance artifact is
#     still there. A cleared cache, a hand-deleted file, or a machine that
#     never had it must NOT re-emit the fragment: Docker creates a DIRECTORY
#     at a bind source that does not exist, which would mount a directory over
#     the container's credential path and fail confusingly much further
#     downstream. The surviving artifact path is remembered for
#     adopt_restored_claude_credentials() below, and the
#     restored-but-artifact-gone case is remembered too, so that path can say
#     so once, on stderr, at the point a container is actually about to start.
#
# Silent by construction: this runs on every invocation, including ones that
# start no container.
function resolve_claude_credentials_dimension() {
    local cmd="${1:-}" restored="${CLAUDE_CREDENTIALS:-false}" artifact

    CLAUDE_CREDENTIALS=false
    CLAUDE_CREDENTIALS_RESTORED_FILE=''
    CLAUDE_CREDENTIALS_ARTIFACT_MISSING=false

    if [ "${CLEAN_SLATE:-false}" = "true" ]; then
        return 0
    fi
    if ! claude_credentials_cmd_starts_container "${cmd}"; then
        return 0
    fi

    if [ -n "${AI_SANDBOX_CLAUDE_TOKEN_FILE:-}" ]; then
        CLAUDE_CREDENTIALS=true
        return 0
    fi

    if [ "${restored}" != "true" ]; then
        return 0
    fi

    artifact="$(claude_credentials_artifact_path)"
    if [ -f "${artifact}" ] && [ -s "${artifact}" ]; then
        CLAUDE_CREDENTIALS=true
        CLAUDE_CREDENTIALS_RESTORED_FILE="${artifact}"
    else
        CLAUDE_CREDENTIALS_ARTIFACT_MISSING=true
    fi
    return 0
}

# adopt_restored_claude_credentials: re-point AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
# at this instance's surviving artifact when the credential dimension was
# restored from the ai.sandbox.config label rather than supplied fresh.
#
# Runs immediately after ensure_mirror_mode_credentials() -- never before it,
# since that function deliberately unsets AI_SANDBOX_CLAUDE_CREDENTIALS_FILE on
# entry -- and does nothing when this run staged its own artifact, so a
# supplied token always wins over the restored value.
#
# The one case that talks: the dimension was restored but the artifact is gone.
# The container is about to start unauthenticated, which the user cannot
# otherwise discover until `claude` says "Not logged in" inside it, so this is
# said on stderr rather than through qecho (this only runs for verbs that
# actually start a container, none of which is `detail`, so parse_options()
# Phase 5 (src/options.sh) has already defaulted QUIET to 1 here -- a qecho
# notice would be invisible in exactly the case it exists for). Said once,
# here -- the only place a container is actually about to start -- rather
# than from resolve_claude_credentials_dimension() above, which also runs
# for `detail`, `stop`, `delete` and every other command with no container
# to authenticate.
function adopt_restored_claude_credentials() {
    if [ -n "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-}" ]; then
        return 0
    fi

    if [ "${CLAUDE_CREDENTIALS_ARTIFACT_MISSING:-false}" = "true" ]; then
        echo "warn: instance '${SANDBOX_NAME}' was created with an ai-sandbox-supplied Claude credential, but its per-instance credential file ('$(claude_credentials_artifact_path)') is missing, so no credential is mounted and the container will start UNAUTHENTICATED. Set AI_SANDBOX_CLAUDE_TOKEN_FILE to stage a fresh one." 1>&2
        return 0
    fi

    if [ -z "${CLAUDE_CREDENTIALS_RESTORED_FILE:-}" ]; then
        return 0
    fi

    AI_SANDBOX_CLAUDE_CREDENTIALS_FILE="${CLAUDE_CREDENTIALS_RESTORED_FILE}"
    export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    qecho "Reusing this instance's existing Claude credential artifact at ${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE}."
    return 0
}

# ---------------------------------------------------------------------------
# Teardown (delete / clean)
#
# Three host-side artifacts can exist, and they are NOT equally disposable:
#
#  1. <per-instance cache dir>/claude-credentials.json  -- the artifact.
#  2. <per-instance cache dir>/claude-credentials-mountpoint.created -- the
#     marker.
#  3. ${HOME}/.claude/.credentials.json -- the bind mount point, which is the
#     MACHINE-DEFAULT credential path and is SHARED by every instance.
#
# 1 and 2 are per-instance and ai-sandbox-owned by construction: both are
# derived from SANDBOX_NAME alone, inside a directory ai-sandbox created, so
# both go unconditionally with the instance.
#
# 3 is a different kind of thing entirely and gets four independent gates:
#
#  a. The marker must exist AND name it. The marker is written if and only if
#     this instance created the mount point (ensure_claude_credentials_mount_
#     point() above writes none when the file was already there), so its
#     absence means ai-sandbox never had the authority to remove that file.
#     The path is READ FROM THE MARKER rather than re-derived from ${HOME}: a
#     teardown running under a different HOME than the run that created the
#     file would otherwise target the wrong path.
#  b. It must still be a regular file, not a symlink or a directory.
#  c. It must still be EMPTY. This gate is independent of the marker and just
#     as load-bearing: the marker attests that ai-sandbox CREATED the file,
#     not that its current content is disposable. Between creation and
#     teardown the user may have run `claude` on the host, which writes a real
#     credential to that exact path -- it is the machine default. A file with
#     any content is never removed. Gates (b) and (c) are re-tested a second
#     time immediately before the unlink, because gate (d) below sits between
#     the first test and the removal and costs a `docker ps` round trip.
#  d. No OTHER managed instance may be running with a mirror-mode credential.
#
# --- Gate (d): the cross-instance decision --------------------------------
#
# Every mirror-mode instance binds its own per-instance source over the SAME
# host path. The first instance to start creates the mount point and holds the
# only marker; later instances find it present and write none. So without a
# gate here, deleting the marker-holder would unlink a path other, still-live
# instances are bound over.
#
# The decision: consult Docker's own running-container list -- the running
# instances ARE the reference count -- and skip the removal when any other
# managed container is running with ai.sandbox.claude-credentials=true.
# Chosen over a shared counter file for three reasons:
#
#  * Correctness under crashes. A counter file is durable state that has to be
#    decremented; a `docker rm` outside ai-sandbox, a SIGKILL, or a machine
#    reboot leaks a count permanently, and the file's repair story is worse
#    than the problem it solves. A container that is gone is gone from
#    `docker ps` for free.
#  * No new host state. A counter would itself be new unconsented state in a
#    shared location -- the exact defect class this whole path exists to
#    avoid.
#  * It reuses the label filter `list` already relies on
#    (ai.sandbox.managed=true, src/utils.sh's list_instances()), narrowed by
#    the presence label this phase adds, so it asks precisely the right
#    question: is any other instance relying on this shared path RIGHT NOW.
#
# A skip says so on stderr (see the gate itself), because it is the one
# outcome that leaves ai-sandbox-created host state behind for good.
# The cost of a skip is bounded and known: a zero-length 0600 file is left at
# ${HOME}/.claude/.credentials.json -- not a secret, tolerated by Claude Code
# (its plaintext store JSON-parses and returns null on failure), reused as-is
# by the next instance that starts, and overwritten by a host-side `claude`
# login like any other empty placeholder. Since the marker is per-instance
# state that goes with the instance, that leftover is then permanent; that is
# the deliberate trade, and it is what the documentation task records.
# `docker ps` failing is treated as "another instance may be running" for the
# same reason -- leaving a harmless empty file beats unlinking a live bind.
#
# Everything here is best-effort (`2>/dev/null || true`), matching the
# existing `docker volume rm` calls in the same teardown arms: a failed
# cleanup never fails a `delete`.
#
# NOT called from `stop`, deliberately: a stopped container is started again
# through the same bind, so its source and mount point both have to survive.
# ---------------------------------------------------------------------------

# other_credentialed_instances_running: return 0 when some managed ai-sandbox
# container OTHER than this instance's is currently running with a mirror-mode
# credential (gate (d) above). Fails closed -- an unusable `docker ps` answers
# "yes".
function other_credentialed_instances_running() {
    local self names name
    self="$(sandbox_container_name)"

    if ! names="$(docker ps \
            --filter 'label=ai.sandbox.managed=true' \
            --filter 'label=ai.sandbox.claude-credentials=true' \
            --format '{{.Names}}' 2>/dev/null)"; then
        return 0
    fi

    while IFS= read -r name; do
        if [ -z "${name}" ]; then continue; fi
        if [ "${name}" = "${self}" ]; then continue; fi
        return 0
    done <<< "${names}"

    return 1
}

# remove_claude_credentials_mount_point: apply gates (a)-(d) above to the host
# mount point named by the marker at $1, and remove it (and, if the marker says
# ai-sandbox created it too, the enclosing ~/.claude) only when all of them
# hold.
function remove_claude_credentials_mount_point() {
    local marker="${1:-}" key value mount_point='' dir_created='false'

    if [ ! -f "${marker}" ]; then
        return 0
    fi

    # `IFS='=' read -r key value` keeps everything after the FIRST '=' in
    # value, so a path containing '=' survives. The `|| [ -n "${key}" ]`
    # tail-guard picks up a final line with no trailing newline. Unknown keys
    # are ignored rather than rejected, so a future marker field does not make
    # an older teardown refuse to run.
    while IFS='=' read -r key value || [ -n "${key}" ]; do
        case "${key}" in
            mountpoint)         mount_point="${value}" ;;
            claude_dir_created) dir_created="${value}" ;;
            *) ;;
        esac
    done < "${marker}"

    # Gate (a): the marker has to name an absolute path. A relative or empty
    # value means a corrupt marker, and a corrupt marker authorizes nothing.
    case "${mount_point}" in
        /*) ;;
        *)  return 0 ;;
    esac

    # Gate (b): a symlink or a directory at that path is not the empty file
    # this instance created; it is something the user (or something else) put
    # there since. Also covers "already gone", which needs no work.
    if [ -L "${mount_point}" ] || [ ! -f "${mount_point}" ]; then
        return 0
    fi

    # Gate (c): content means a real credential -- most likely the user ran
    # `claude` on the host after this instance started. Never removed.
    if [ -s "${mount_point}" ]; then
        qecho "Left '${mount_point}' in place: ai-sandbox created it empty, but it has content now (a host 'claude' login writes to that exact path), and ai-sandbox never removes a credential file with content."
        return 0
    fi

    # Gate (d): the cross-instance check. Said on stderr rather than through
    # qecho, unlike gate (c) above: this is the one outcome that leaves
    # ai-sandbox-CREATED state behind on the host permanently (the marker is
    # per-instance and goes with the instance, so nothing will claim the
    # authority to remove this file later). Unannounced host state in
    # ~/.claude is the exact defect this whole path exists to avoid, so it is
    # announced at the moment it becomes permanent. Gate (c)'s note stays a
    # qecho because it reports the opposite: a file ai-sandbox did not create
    # and left untouched.
    if other_credentialed_instances_running; then
        echo "note: left the empty Claude credential mount point '${mount_point}' in place -- another ai-sandbox instance is running with a credential bound over that shared host path. It is a zero-length file, not a secret; the next instance to start reuses it, and a host 'claude' login overwrites it like any other empty placeholder. Remove it by hand if you want it gone." 1>&2
        return 0
    fi

    # Gates (b) and (c) again, immediately before the unlink. They were first
    # evaluated ABOVE gate (d), which is a `docker ps` round trip -- a window
    # measured in Docker API latency rather than syscalls, and the machine
    # default credential path is exactly where a host-side `claude login`
    # lands. Re-testing here shrinks that window to the gap between this test
    # and the `rm` itself. It does not close it -- POSIX has no atomic
    # "unlink only if still empty" -- but it removes the part of it that was
    # large enough to lose a real credential to.
    if [ -L "${mount_point}" ] || [ ! -f "${mount_point}" ] || [ -s "${mount_point}" ]; then
        echo "warn: left '${mount_point}' in place: between this teardown's checks and the removal it stopped being the empty regular file ai-sandbox created (a host 'claude' login writes a real credential to that exact path). Nothing was removed." 1>&2
        return 0
    fi

    rm -f "${mount_point}" 2>/dev/null || true

    # Only ever rmdir -- never rm -r. It succeeds exactly when the directory
    # is empty, which is precisely the condition under which removing it is
    # safe, so no separate emptiness check is needed and any other content in
    # the user's ~/.claude protects itself.
    if [ "${dir_created}" = "true" ]; then
        rmdir "$(dirname "${mount_point}")" 2>/dev/null || true
    fi
    return 0
}

# remove_claude_credentials_state: teardown entry point for `delete`/`clean`.
# Removes this instance's credential artifact and marker unconditionally, and
# the shared host mount point only through the gates above.
#
# Deliberately not gated on CLEAN_SLATE or on the restored credential
# dimension: the paths are derived from SANDBOX_NAME alone and a `rm -f` of a
# file that was never created costs nothing, so an instance whose config label
# has been lost still gets cleaned up rather than leaking its artifact.
function remove_claude_credentials_state() {
    local artifact marker
    artifact="$(claude_credentials_artifact_path)"
    marker="$(claude_credentials_mount_point_marker_path)"

    rm -f "${artifact}" 2>/dev/null || true
    remove_claude_credentials_mount_point "${marker}"
    rm -f "${marker}" 2>/dev/null || true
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
# Deliberately not qecho: this only runs for verbs that actually start a
# container, none of which is `detail`, so parse_options() Phase 5
# (src/options.sh) has already defaulted QUIET to 1 here, and a warning
# nobody sees is not a warning. Silent unless BOTH are present, so it adds no
# noise to any existing invocation.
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
