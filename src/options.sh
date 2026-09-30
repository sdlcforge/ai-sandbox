# shellcheck shell=bash
# shellcheck disable=SC2034 # globals are consumed by index.sh after sourcing

# Parse CLI flags and the command word, per the noun-based dispatch grammar:
#   ai-sandbox                          -> enter the default/unnamed instance
#   ai-sandbox ls                       -> grouped Instances:/Profiles: listing
#   ai-sandbox instances ls             -> list instances only
#   ai-sandbox instances create <name>  -> create instance <name>
#   ai-sandbox profiles ls              -> list profiles only
#   ai-sandbox profiles create <name>   -> scaffold profile <name>
#   ai-sandbox <name> [<verb>]          -> per-instance/per-profile dispatch,
#                                          resolved by resolve_name_kind() and
#                                          verb-gated against the resolved
#                                          kind's allowed-verb set; default
#                                          verb "enter" (instance kind only --
#                                          a bare `<profile-name>` with no
#                                          verb is rejected, since "enter"
#                                          isn't a profile-appropriate verb)
#   ai-sandbox help | kill-local-ai
#
# Argv passthrough boundary (phase-05-exec-argv-passthrough task 002).
# ai-sandbox's own option scanning is left-to-right and stops for good at the
# first of these two boundaries, whichever comes first:
#
#   1. A forwarding verb resolving as this invocation's command -- user-exec,
#      root-exec (FORWARDING_VERBS below), or a per-instance verb that is not
#      a PER_INSTANCE_COMMANDS member and therefore falls through to
#      `docker compose <word>` in src/index.sh's dispatch chain. See
#      is_argv_passthrough_command() below.
#   2. A literal `--`, which is a genuine, universal end-of-ai-sandbox-options
#      terminator honored in both the Phase 1 prescan and the Phase 3 flag
#      scan. The `--` itself is consumed by ai-sandbox and does not reach ARGS.
#
# Past either boundary every remaining token is opaque: it is copied
# byte-for-byte into ARGS, is never matched against ai-sandbox's own flag
# names, and is never promoted to CMD -- even when it is spelled exactly like
# one of ai-sandbox's own flags or command words (`--help`, `-q`, `-y`,
# `--json`, `--clean`, `--profile x`, `--mode static`, `stop`, ...). `--` is
# the caller's escape hatch for the no-verb shapes; a caller using a
# forwarding verb never needs it.
#
# The Phase 1 prescan is bounded: it consumes only its own pre-command
# flags (`--yes`/`-y`, `--quiet`/`-q`, `--verbose`/`-v`, `--help`/`-h`, `--version`) plus
# `--`, and stops at the first token that is none of those -- for a per-instance
# invocation, `<name>`. Those same flags are therefore also accepted by
# the Phase 3 post-command scan, so every non-forwarding verb keeps the flag
# surface it has always had (`<name> delete -y`, `<name> stop -q`,
# `<name> --help`, ...). Between a sandbox name and its verb they keep working
# too, via Phase 3's pre-existing command-word promotion
# (`<name> -y stop`).
#
# One narrowing falls out of bounding the prescan, and it is deliberate: those
# pre-command flags are no longer accepted *inside* the two-word noun grammar, i.e.
# between `instances`/`profiles` and its sub-verb or name
# (`ai-sandbox instances -y ls`, `ai-sandbox instances create -y foo`).
# The prescan now stops at `instances`, and the noun grammar has no promotion
# step to recover a displaced sub-verb the way the per-instance shape does, so
# those shapes now fail loudly ("not a recognized command" / "sandbox name
# '-y' is invalid") instead of silently working. Every other flag already
# behaved this way there (`ai-sandbox instances --mode static ls` has always
# failed); the prescan flags were the only exception. Write them before
# the noun word (`ai-sandbox -y instances ls`) or after the name
# (`ai-sandbox instances create foo -y`), both of which still work.
#
# Sets globals consumed by index.sh:
#   SANDBOX_NAME  — empty for global/noun commands; instance name for per-instance commands
#   SANDBOX_NAME_KIND — resolve_name_kind()'s result ("instance"/"profile"/"unknown")
#                   for the flat per-name dispatch path; empty for every other
#                   dispatch shape (ls / instances / profiles noun / global /
#                   bare per-instance command word / create). Computed once
#                   here and exported so src/index.sh's profile-kind
#                   short-circuit can reuse it instead of re-resolving (which
#                   would double the docker ps -a round trip on every
#                   per-name invocation).
#   SANDBOX_PROFILES — initialized empty here; NOT assigned in this function
#                   any more (followup 9bYu / 5bp3(c)). src/index.sh's
#                   sandbox_profiles_label() (src/utils.sh) derives its real
#                   value from the effective PROFILES array, comma-joined,
#                   for every command -- run after restore_saved_config() has
#                   settled PROFILES to its final value, so the
#                   ai.sandbox.profiles label (docker/docker-compose.yaml) is
#                   a pure function of the instance's persisted profile list
#                   regardless of which verb was typed. Previously this was
#                   assigned only in this function's own Phase 4, and only
#                   for CMD=create, so it rendered empty on every later
#                   command -- silently changing Compose's own config-hash
#                   and recreating the container on a bare start/enter.
#   CMD           — subcommand (e.g. "create", "ls", "enter", "detail", "stop").
#                   "detail" is the sole spelling for the status-report verb —
#                   there is no remaining alias or normalization step.
#   ARGS          — array of remaining args forwarded to the subcommand
#   PROFILES      — array of --profile names, in invocation order (current run's profile resolution)
#   MODE_OVERRIDE — "mirror" / "static" from --mode, or "" if not given
#   NO_ISOLATE_CONFIG — "true" if --no-isolate-config was passed
#   STATIC_PLAYGROUND — "true" if --static-playground was passed
#   CONFIG_FLAGS_PROVIDED — "true" if any flag changing container config was passed
#   AUTO_YES      — "true" if --yes / -y was passed (skip confirmation prompts)
#   ENTER_AFTER_CREATE — "true" if --enter was passed to `create`
#   STATUS_JSON   — "true" if --json was passed (per-instance commands only)
#   STATUS_TEST_CHECK — "true" if --test-check was passed (per-instance commands only)
#   CLEAN_ALL     — "true" if --all was passed (valid only with `clean`)
#   QUIET         — 0 (verbose) or 1 (quiet); defaults to 0 for `detail`, 1 otherwise
#   QUIET_REQUESTED — 1 only when the last of -q/-v seen was an explicit
#                   -q/--quiet (silences notice()); 0 otherwise
#   CLI_MARKETPLACES — array of --add-marketplace refs (https:// or file://)
#   CLI_PLUGINS   — array of --enable-plugin names
#   CLI_ENABLE_ALL — "true" if --enable-all was passed
#   CLEAN_SLATE   — "true" if --clean was passed (no host ~/.claude or plugin mounts)
#   CLI_ALLOW_EGRESS — array of --allow-egress specs
#                   (<host-or-ip-or-cidr>:<port>), syntactically validated at
#                   parse time (see the --allow-egress case below, which calls
#                   src/utils.sh's is_valid_egress_host()/is_valid_egress_port()
#                   directly for per-failure-mode error messages). CLI-only --
#                   there is no profile-level equivalent to merge, unlike
#                   CLI_MARKETPLACES/CLI_PLUGINS.
#   CLI_ADD_HOST  — array of --add-host specs (<name>:<ip>), syntactically
#                   validated at parse time (see the --add-host case below,
#                   which calls src/utils.sh's
#                   is_valid_egress_hostname()/is_valid_ipv4_literal()
#                   directly for per-failure-mode error messages, plus
#                   is_reserved_add_host_name() to reject the reserved name
#                   "host.docker.internal"). CLI-only --
#                   there is no profile-level equivalent to merge, matching
#                   CLI_ALLOW_EGRESS. Like the other CLI_* arrays, it is a
#                   bash array serialized across the sourced-options boundary
#                   the same way CLI_ALLOW_EGRESS is (see the comment near the
#                   final export statement below).
#   CLI_ALLOW_PLUGIN — array of --allow-plugin ids (a plugin name, `mcp:<name>` or
#                   `hooks:<scope>`), syntax-checked at parse time by
#                   src/plugin-safety.sh's is_valid_plugin_ack_id(). A
#                   preflight acknowledgement only: it is deliberately NOT part
#                   of CONFIG_FLAGS_PROVIDED, AI_SANDBOX_CONFIG_JSON, any
#                   container label, running_config_matches() or
#                   restore_saved_config(). CLI-only, like CLI_ALLOW_EGRESS.

# Validate a sandbox name against Docker Compose's project-name constraint.
# Compose derives the container/network/volume namespace from -p <name>,
# which only accepts lowercase letters, digits, hyphens, and underscores,
# starting with a letter or digit. Reject invalid names here so the error
# is clear, instead of surfacing later as a confusing failure deep inside
# `docker compose -p ai-sandbox-<name>`.
function validate_sandbox_name() {
    local name="$1"
    if [[ ! "${name}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
        echo "Error: sandbox name '${name}' is invalid — must start with a lowercase letter or digit and contain only lowercase letters, digits, hyphens, and underscores" 1>&2
        exit "${AI_SANDBOX_EXIT_USAGE}"
    fi
}

# Reject a sandbox name that collides with a reserved command word (a member
# of RESERVED_NAMES). Shared by both the `create <name>` path and the
# implicit `<name> [<cmd>]` per-instance path, so the same words are rejected
# consistently regardless of how the sandbox name was supplied.
function check_reserved_name() {
    local name="$1"
    local reserved_names="$2"
    local rn
    for rn in ${reserved_names}; do
        if [ "${name}" = "${rn}" ]; then
            echo "Error: '${name}' is a reserved name and cannot be used as a sandbox name" 1>&2
            exit "${AI_SANDBOX_EXIT_USAGE}"
        fi
    done
}

# Derive the reserved-name set from the live command tables instead of a
# hand-maintained literal, so a future addition to any table is automatically
# reserved without a second edit.
#   $1 - global command words (space-separated)
#   $2 - per-instance command words (space-separated)
#   $3 - noun words (space-separated)
#   $4 - extra words that are recognized during parsing but aren't part of any
#        of the tables above (e.g. "create"/"ls", which are only reachable as
#        a noun sub-verb / standalone bare word — see Phase 2)
function compute_reserved_names() {
    echo "$1 $2 $3 $4"
}

# resolve_name_kind <name>
# Echoes one of: instance | profile | unknown
# Consults instance_exists() (src/utils.sh) and profile_exists()
# (src/profiles.sh). Both are function definitions registered by the time
# this is ever called at runtime -- src/index.sh sources utils.sh/profiles.sh
# before invoking parse_options(), even though profiles.sh is sourced after
# options.sh in that file's source list; only the *order functions are
# called in* matters, not the order the files defining them were sourced in.
# An existing instance always wins over a same-named profile: the
# create-collision checks in profiles_create()/do_create() (phase-02 task
# 001) already prevent a name from being both, so this branch order is
# defensive, not load-bearing, in case that invariant is ever violated by
# pre-existing state.
#
# instance_exists() returns 2 (rather than the falsy 1) when the underlying
# `docker ps` query itself failed -- i.e. Docker is unreachable, not "no such
# container". When that happens we cannot confirm an instance, but
# profile_exists() is filesystem-only and therefore safe to consult without
# Docker: a name matching a profile resolves to "profile", so that
# `<profile> detail`/`delete` reach src/index.sh's Docker-free profile-kind
# short-circuit instead of failing the Docker preflight. Anything else still
# falls back to "instance" rather than "unknown": returning "unknown" would let
# a perfectly ordinary instance name get hard-rejected by parse_options()'s
# Phase 3.5 verb-gating before the pre-existing Docker-preflight/auto-start
# logic in src/index.sh (or `detail`'s documented tolerance of a down daemon)
# ever gets a chance to run. Treating it as a plausible instance matches this
# function's pre-verb-gating behavior, where any name was simply assumed to be
# an instance and let downstream Docker calls sort it out. See Bug 1 in the
# phase-02-profiles-resource follow-up review.
function resolve_name_kind() {
    local name="${1:-}"
    local instance_rc
    instance_exists "${name}"
    instance_rc=$?
    if [ "${instance_rc}" -eq 0 ]; then
        echo "instance"
        return 0
    fi
    if [ "${instance_rc}" -eq 2 ]; then
        if profile_exists "${name}"; then
            echo "profile"
        else
            echo "instance"
        fi
        return 0
    fi
    if profile_exists "${name}"; then
        echo "profile"
        return 0
    fi
    echo "unknown"
}

# Forwarding verbs -- the CMD values whose src/index.sh dispatch arm forwards
# the remaining ARGS array untouched, either to `docker compose exec`
# (user-exec, root-exec) or to `docker compose <word>` (the unrecognized-verb
# fall-through), rather than routing through an ai-sandbox-specific command
# implementation. This table names the two fixed members explicitly; the
# unrecognized-verb fall-through has no fixed member of its own to list here
# -- it is whatever CMD value src/index.sh's dispatch chain doesn't otherwise
# recognize, which is_forwarding_verb() below cannot enumerate, only the
# dispatch chain's own trailing `else` can express structurally (see
# src/index.sh's command-dispatch section). Declared at file scope (not
# `local` like GLOBAL_COMMANDS/PER_INSTANCE_COMMANDS/NOUN_WORDS inside
# parse_options() below) because it must stay readable from src/index.sh's
# dispatch section, which runs after parse_options() has already returned and
# its own locals have gone out of scope.
readonly FORWARDING_VERBS="user-exec root-exec"

# is_forwarding_verb <word>
# True (0) when <word> is a member of FORWARDING_VERBS; false (1) otherwise.
# Single source of truth for src/index.sh's user-exec/root-exec dispatch arm,
# so the verb set is expressed once here instead of being re-tested inline at
# each call site.
function is_forwarding_verb() {
    local word="${1:-}"
    local fv
    for fv in ${FORWARDING_VERBS}; do
        if [ "${word}" = "${fv}" ]; then
            return 0
        fi
    done
    return 1
}

# is_argv_passthrough_command <word> <per-instance-commands>
# True (0) when <word>, resolved as this invocation's per-instance verb, opens
# the argv passthrough boundary -- i.e. every token after it is opaque
# passthrough argv for an inner command rather than more of ai-sandbox's own
# option space.
#
# Two disjoint cases, matching the two forwarding shapes src/index.sh's
# dispatch chain implements:
#   * <word> is a FORWARDING_VERBS member (user-exec / root-exec), which
#     forwards ARGS to `docker compose exec`; or
#   * <word> is not a PER_INSTANCE_COMMANDS member at all, so no dispatch arm
#     in src/index.sh names it and it lands in the trailing `else` that
#     forwards to `docker compose <word>`. That fall-through is deliberately
#     unconditional (no known-subcommand allowlist), so a misspelled verb
#     (`stpo` for `stop`) now fails inside `docker compose` rather than at the
#     ai-sandbox boundary -- an accepted, named tradeoff of this grammar (see
#     plan/phase-05-exec-argv-passthrough/002-restructure-argv-grammar-boundary.md).
#
# The PER_INSTANCE_COMMANDS table is passed in rather than read from a
# file-scope global, matching compute_reserved_names()/check_reserved_name()'s
# existing convention of taking the command tables as arguments so the tables
# stay `local -r` inside parse_options().
function is_argv_passthrough_command() {
    local word="${1:-}"
    local per_instance_commands="${2:-}"
    if is_forwarding_verb "${word}"; then
        return 0
    fi
    local pic
    for pic in ${per_instance_commands}; do
        if [ "${word}" = "${pic}" ]; then
            return 1
        fi
    done
    return 0
}

function parse_options() {
    SANDBOX_NAME=""
    SANDBOX_NAME_KIND=""
    SANDBOX_PROFILES=""
    CMD=""
    PROFILES=()
    MODE_OVERRIDE=""
    NO_ISOLATE_CONFIG=false
    STATIC_PLAYGROUND=false
    CONFIG_FLAGS_PROVIDED=false
    AUTO_YES=false
    ENTER_AFTER_CREATE=false
    STATUS_JSON=false
    STATUS_TEST_CHECK=false
    CLEAN_ALL=false
    ARGS=()
    CLI_MARKETPLACES=()
    CLI_PLUGINS=()
    CLI_ENABLE_ALL=false
    CLEAN_SLATE=false
    CLI_ALLOW_EGRESS=()
    CLI_ADD_HOST=()
    CLI_ALLOW_PLUGIN=()

    # Global command words — first non-flag arg matching one of these is a global command.
    # "create" and "list" are no longer free-standing global words: they are
    # only reachable as sub-verbs of the "instances" noun (or, for "ls", also
    # as a standalone bare word — see Phase 2). "new-profile" is dropped
    # entirely (not aliased) as of phase-02-profiles-resource; scaffolding a
    # profile is now "profiles create <name>" below.
    local -r GLOBAL_COMMANDS="help kill-local-ai"
    # Noun words — first non-flag arg matching one of these introduces a
    # noun-scoped sub-verb (see the "instances"/"profiles" handling in Phase 2).
    local -r NOUN_WORDS="instances profiles"
    # Per-instance command words that may appear without a sandbox-name prefix
    # (see Phase 2) or after one. Declared here (rather than only where first
    # used) so RESERVED_NAMES below can derive from it.
    local -r PER_INSTANCE_COMMANDS="start enter attach fix-ssh build user-exec root-exec detail stop delete clean up"
    # Verb-gating allow-list for a name that resolves to a profile (see the
    # Phase 3.5 check below). Every PER_INSTANCE_COMMANDS word, plus the
    # passthrough fallback, remains available unrestricted when the name
    # resolves to an instance instead -- no allow-list needed for that case.
    local -r PROFILE_COMMANDS="detail delete"
    # Words recognized during parsing that aren't part of any table above:
    # "create" only appears as "instances create", and "ls" is a standalone
    # bare word (see Phase 2) — neither is a GLOBAL_COMMANDS/PER_INSTANCE_COMMANDS
    # entry, but both must still be reserved.
    local -r EXTRA_RESERVED_WORDS="create ls"
    # Reserved names — may not be used as sandbox instance names. Derived from
    # the tables above so a future addition to any of them is automatically
    # reserved without a second, hand-maintained edit.
    local -r RESERVED_NAMES="$(compute_reserved_names "${GLOBAL_COMMANDS}" "${PER_INSTANCE_COMMANDS}" "${NOUN_WORDS}" "${EXTRA_RESERVED_WORDS}")"

    # --- Phase 1: consume leading flags that apply before the command word ---
    # Bounded prescan (phase-05 task 002): this loop consumes ONLY its own
    # pre-command flags plus the `--` terminator and stops at the very first token that is
    # none of those -- concretely, the first positional token, which for a
    # per-instance invocation is `<name>`. It no longer walks the entire argv,
    # so a token that belongs to a forwarded command (`ai-sandbox <name>
    # user-exec claude --help`) is never seen here. The same flags are
    # accepted again by the Phase 3 post-command scan below, so every
    # non-forwarding verb keeps the flag surface it has today.
    #
    # opts_terminated  -- a literal `--` was consumed in ai-sandbox's own
    #                     option space. Gates the "looks like a pre-command
    #                     option" diagnostic in Phase 2 (after `--`, a leading
    #                     `-` token is an ordinary -- if invalid -- operand,
    #                     not a mis-placed ai-sandbox flag).
    # argv_passthrough -- the passthrough boundary is open. Set by `--` here,
    #                     and by a forwarding verb resolving as CMD in Phase 2
    #                     (or via Phase 3's promotion). Once true, Phase 3
    #                     copies every remaining token into ARGS verbatim.
    local opts_terminated=false
    local argv_passthrough=false
    while [ $# -gt 0 ]; do
        case "$1" in
            --yes|-y)
                AUTO_YES=true
                ;;
            --quiet|-q)
                QUIET=1
                QUIET_REQUESTED=1
                ;;
            --verbose|-v)
                QUIET=0
                QUIET_REQUESTED=0
                ;;
            --help|-h)
                CMD="help"
                ;;
            --version)
                CMD="version"
                ;;
            --)
                # End of ai-sandbox's own options, universally. The remaining
                # tokens are still operands (Phase 2 resolves `<name>` and the
                # verb from them, POSIX-style), but Phase 3 never interprets
                # any of them as an ai-sandbox flag or command word. The `--`
                # itself is ai-sandbox's and is consumed here.
                opts_terminated=true
                argv_passthrough=true
                shift
                break
                ;;
            *)
                # First token that is not one of this prescan's own flags:
                # the prescan ends here. Everything from this token on is
                # positional/operand material for Phase 2 and Phase 3.
                break
                ;;
        esac
        shift
    done
    # We collect remaining positional args here, then process them below.
    local positional=("$@")

    # If --help/-h or --version was already set via leading flag, nothing else to do for CMD
    if [ "${CMD}" = "help" ] || [ "${CMD}" = "version" ]; then
        export SANDBOX_NAME SANDBOX_NAME_KIND SANDBOX_PROFILES CMD ARGS PROFILES MODE_OVERRIDE \
               NO_ISOLATE_CONFIG STATIC_PLAYGROUND CONFIG_FLAGS_PROVIDED AUTO_YES ENTER_AFTER_CREATE \
               STATUS_JSON STATUS_TEST_CHECK CLEAN_ALL QUIET QUIET_REQUESTED \
               CLI_MARKETPLACES CLI_PLUGINS CLI_ENABLE_ALL CLEAN_SLATE CLI_ALLOW_EGRESS CLI_ADD_HOST CLI_ALLOW_PLUGIN
        if [ -z "${QUIET:-}" ]; then
            QUIET=1
        fi
        export QUIET
        return 0
    fi

    # --- Phase 2: determine whether first positional arg is a global command or sandbox name ---
    local remaining=("${positional[@]+"${positional[@]}"}")
    local n_remaining="${#remaining[@]}"
    # Set true only when CMD is assigned its Phase-2 fallback value ("enter")
    # because no bare command word was found immediately after the sandbox
    # name (either a flag came next, or nothing did). Phase 3 uses this to
    # recognize that a later bare word may be the per-instance command word
    # that got pushed past leading flags (e.g. `mybox --profile x start`),
    # rather than a passthrough arg. Left false whenever CMD is assigned
    # explicitly (global command, bare per-instance command, or an explicit
    # `<name> <cmd>` word), so promotion never fires in those cases.
    local cmd_defaulted=false
    # SANDBOX_NAME_KIND holds resolve_name_kind()'s result for the flat
    # per-name dispatch path (Phase 2's per-name else branch below) --
    # "instance" | "profile" | "unknown". It's initialized to "" at the top
    # of this function (so it's always defined under `set -u` for Phase 3.5's
    # verb-gating check below, and for the export list, regardless of which
    # dispatch shape this invocation took) and stays "" for every shape that
    # never resolves a name (ls / instances / profiles noun / global / bare
    # per-instance command word / create). It's a function-global (not
    # `local`) so it can be exported below for src/index.sh's profile-kind
    # short-circuit to reuse, avoiding a second resolve_name_kind() call and
    # its docker ps -a round trip (see Bug 2 in the phase-02-profiles-resource
    # follow-up review).
    if [ "${n_remaining}" -eq 0 ]; then
        # Bare invocation → enter the default/unnamed instance (matches the
        # "name given, no verb → enter" default already established below for
        # named instances). The old bare-invocation listing behavior now
        # requires the explicit "ls" word.
        CMD="enter"
    else
        local first_arg="${remaining[0]}"

        # Loud failure at the pre-command boundary. The Phase 1 prescan stops
        # at the first token that is not one of its own pre-command flags, so a
        # flag-looking token in the first operand slot is a token ai-sandbox
        # cannot classify: it is neither a pre-command option nor a usable
        # sandbox name / command word. Say so by name instead of letting
        # validate_sandbox_name() report the misleading "sandbox name
        # '--json' is invalid" that this shape produced before -- and instead
        # of the silent swallowing this phase exists to remove. Suppressed
        # after an explicit `--`, where a leading-dash token is an ordinary
        # (still invalid) operand rather than a mis-placed ai-sandbox flag, so
        # the plain invalid-name error stays the accurate diagnosis there.
        if [ "${opts_terminated}" != "true" ] && [[ "${first_arg}" == -* ]]; then
            echo "Error: '${first_arg}' is not one of ai-sandbox's pre-command options (--yes/-y, --quiet/-q, --verbose/-v, --help/-h, --version, --) — ai-sandbox's own pre-command option scanning ends at the first non-option token, and '${first_arg}' was read there as a sandbox name or command word. Put ai-sandbox's own flags after the command word (e.g. 'ai-sandbox <name> <verb> ${first_arg}')." 1>&2
            exit "${AI_SANDBOX_EXIT_USAGE}"
        fi

        if [ "${first_arg}" = "ls" ]; then
            # Standalone bare word, not a per-instance verb — "ls" never takes
            # a sandbox-name prefix (an instance's own `<name> ls` isn't a
            # thing), so it's checked before the per-instance-command-word
            # loop below rather than living in PER_INSTANCE_COMMANDS.
            SANDBOX_NAME=""
            CMD="ls"
            remaining=("${remaining[@]:1}")
        elif [ "${first_arg}" = "instances" ]; then
            # Noun word supporting exactly two sub-verbs: ls and create.
            # "instances ls" is namespaced to CMD="instances-ls" (distinct
            # from bare CMD="ls" above) so src/index.sh can dispatch it to an
            # instances-only listing, while bare `ls` produces the grouped
            # Instances:/Profiles: view -- see
            # plan/phase-02-profiles-resource/002-complete-name-resolution-and-verb-gating.md
            # Requirement 6.
            remaining=("${remaining[@]:1}")
            if [ "${#remaining[@]}" -eq 0 ]; then
                echo "Error: 'instances' requires a sub-verb (ls or create)" 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
            fi
            local instances_verb="${remaining[0]}"
            remaining=("${remaining[@]:1}")
            case "${instances_verb}" in
                ls)
                    SANDBOX_NAME=""
                    CMD="instances-ls"
                    ;;
                create)
                    CMD="create"
                    if [ "${#remaining[@]}" -eq 0 ]; then
                        echo "Error: 'instances create' requires a sandbox name" 1>&2
                        exit "${AI_SANDBOX_EXIT_USAGE}"
                    fi
                    SANDBOX_NAME="${remaining[0]}"
                    validate_sandbox_name "${SANDBOX_NAME}"
                    check_reserved_name "${SANDBOX_NAME}" "${RESERVED_NAMES}"
                    remaining=("${remaining[@]:1}")
                    ;;
                *)
                    echo "Error: 'instances ${instances_verb}' is not a recognized command (expected ls or create)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                    ;;
            esac
        elif [ "${first_arg}" = "profiles" ]; then
            # Noun word supporting exactly two sub-verbs: ls and create.
            # Profile deletion is deliberately NOT a third verb here — per the
            # resolved plan/notes/profiles-delete-ambiguity.md, deletion is
            # exclusively "ai-sandbox <name> delete" via the shared
            # flat-namespace per-name dispatch (completed in
            # phase-02-profiles-resource task 002), symmetric with how
            # instances are deleted. CMD values are namespaced
            # ("profiles-ls"/"profiles-create", not "ls"/"create") because
            # those bare CMD values are already contractually tied to
            # do_list()/do_create() in src/index.sh's dispatch.
            remaining=("${remaining[@]:1}")
            if [ "${#remaining[@]}" -eq 0 ]; then
                echo "Error: 'profiles' requires a sub-verb (ls or create)" 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
            fi
            local profiles_verb="${remaining[0]}"
            remaining=("${remaining[@]:1}")
            case "${profiles_verb}" in
                ls)
                    SANDBOX_NAME=""
                    CMD="profiles-ls"
                    ;;
                create)
                    CMD="profiles-create"
                    if [ "${#remaining[@]}" -eq 0 ]; then
                        echo "Error: 'profiles create' requires a profile name" 1>&2
                        exit "${AI_SANDBOX_EXIT_USAGE}"
                    fi
                    SANDBOX_NAME="${remaining[0]}"
                    validate_sandbox_name "${SANDBOX_NAME}"
                    check_reserved_name "${SANDBOX_NAME}" "${RESERVED_NAMES}"
                    remaining=("${remaining[@]:1}")
                    ;;
                *)
                    echo "Error: 'profiles ${profiles_verb}' is not a recognized command (expected ls or create)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                    ;;
            esac
        else
            # Check if first_arg is a global command word
            local is_global=false
            local gc
            for gc in ${GLOBAL_COMMANDS}; do
                if [ "${first_arg}" = "${gc}" ]; then
                    is_global=true
                    break
                fi
            done

            # Per-instance command words that may appear without a sandbox-name prefix.
            # When the first positional arg matches one of these, route to CMD with an
            # empty (default) SANDBOX_NAME instead of treating the word as a sandbox
            # name.  Without this, `ai-sandbox clean` parses as SANDBOX_NAME=clean /
            # CMD=enter, which triggers the plugin-conflict check and enters the wrong
            # sandbox.
            local is_per_instance_cmd=false
            local pic
            for pic in ${PER_INSTANCE_COMMANDS}; do
                if [ "${first_arg}" = "${pic}" ]; then
                    is_per_instance_cmd=true
                    break
                fi
            done

            if [ "${is_global}" = "true" ]; then
                CMD="${first_arg}"
                remaining=("${remaining[@]:1}")
            elif [ "${is_per_instance_cmd}" = "true" ]; then
                # Command word used without a sandbox-name prefix; apply to the
                # default (empty-name) sandbox.
                SANDBOX_NAME=""
                CMD="${first_arg}"
                remaining=("${remaining[@]:1}")
                # `ai-sandbox user-exec <cmd> ...` (default instance) opens the
                # passthrough boundary exactly as the named form does. Only
                # user-exec/root-exec can reach this branch as forwarding
                # verbs -- first_arg is a PER_INSTANCE_COMMANDS member here by
                # construction, so the unrecognized-verb leg cannot apply.
                if is_argv_passthrough_command "${CMD}" "${PER_INSTANCE_COMMANDS}"; then
                    argv_passthrough=true
                fi
            else
                # Per-instance: first arg is sandbox name
                SANDBOX_NAME="${first_arg}"
                validate_sandbox_name "${SANDBOX_NAME}"
                check_reserved_name "${SANDBOX_NAME}" "${RESERVED_NAMES}"

                # Resolve whether SANDBOX_NAME is an existing instance,
                # existing profile, or neither. Phase 3.5 below gates CMD
                # against the resolved kind's allowed-verb set once CMD's
                # final value (after any Phase 3 promotion) is known.
                SANDBOX_NAME_KIND="$(resolve_name_kind "${SANDBOX_NAME}")"

                remaining=("${remaining[@]:1}")
                # Second positional arg is the per-instance command; default to "enter".
                # If the next token looks like a flag (e.g. --add-marketplace, --clean) rather
                # than a command word, leave it for Phase 3's flag parser instead of
                # swallowing it as CMD.
                if [ "${#remaining[@]}" -gt 0 ] && [[ "${remaining[0]}" != -* ]]; then
                    CMD="${remaining[0]}"
                    remaining=("${remaining[@]:1}")
                    # This is the verb slot, so this is where the passthrough
                    # boundary opens for the common `<name> user-exec <cmd>
                    # ...` / `<name> <unrecognized-verb> ...` shapes: from
                    # here on Phase 3 must not flag-scan a single token.
                    if is_argv_passthrough_command "${CMD}" "${PER_INSTANCE_COMMANDS}"; then
                        argv_passthrough=true
                    fi
                else
                    CMD="enter"
                    cmd_defaulted=true
                fi
            fi
        fi
    fi

    # --- Phase 3: parse remaining args as command-specific flags ---
    # Everything Phase 2 did not consume as a name / noun / verb, including
    # flags that preceded the command word inside the per-instance shape.
    local all_remaining=("${remaining[@]+"${remaining[@]}"}")
    # Set when `--help`/`-h` or `--version` is seen in ai-sandbox's own option space;
    # handled after the loop so the short-circuit is expressed once (see below).
    local help_requested=false
    local version_requested=false
    local i=0
    while [ "${i}" -lt "${#all_remaining[@]}" ]; do
        local rarg="${all_remaining[${i}]}"

        # --- The passthrough boundary ---
        # Once the boundary is open -- a forwarding verb resolved this
        # invocation's command (Phase 2 above, or the promotion arm below), or
        # a literal `--` terminated ai-sandbox's own option scanning -- every
        # remaining token is opaque. It is copied byte-for-byte into ARGS and
        # is never matched against ai-sandbox's own flag names, never consumed
        # as a flag's value, and never promoted to CMD, however it is spelled.
        # This check is deliberately the first thing in the loop body so no
        # `case` arm below can ever see a post-boundary token.
        if [ "${argv_passthrough}" = "true" ]; then
            ARGS+=("${rarg}")
            i=$(( i + 1 ))
            continue
        fi

        case "${rarg}" in
            --)
                # The universal end-of-ai-sandbox-options terminator, honored
                # here exactly as in the Phase 1 prescan. Consumed by
                # ai-sandbox (it does not reach ARGS); everything after it is
                # opaque via the boundary check above -- including a bare word
                # that would otherwise have been promoted to CMD, since
                # promotion is part of ai-sandbox's own scanning. (Only
                # argv_passthrough is set: opts_terminated exists solely for
                # Phase 2's pre-command diagnostic, which has already run by
                # the time this loop starts.)
                argv_passthrough=true
                ;;
            --yes|-y)
                AUTO_YES=true
                ;;
            --quiet|-q)
                QUIET=1
                QUIET_REQUESTED=1
                ;;
            --verbose|-v)
                QUIET=0
                QUIET_REQUESTED=0
                ;;
            --help|-h)
                # ai-sandbox's own help, same as a pre-command `--help`. Stop
                # scanning immediately: today's Phase 1 prescan returned the
                # moment it saw --help, so nothing after it was ever
                # interpreted (`ai-sandbox <name> --help --profile` prints
                # help rather than erroring on the value-less --profile), and
                # that must stay true. Unreachable past the boundary, so
                # `<name> user-exec claude --help` keeps --help for `claude`.
                CMD="help"
                help_requested=true
                break
                ;;
            --version)
                # ai-sandbox's own version, same as a pre-command `--version`.
                # Stop scanning immediately, matching --help's behavior.
                # Unreachable past the boundary.
                CMD="version"
                version_requested=true
                break
                ;;
            --profile)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --profile requires a profile name" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                PROFILES+=("${all_remaining[${i}]}")
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --mode)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --mode requires a value (mirror or static)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                MODE_OVERRIDE="${all_remaining[${i}]}"
                if [ "${MODE_OVERRIDE}" != "mirror" ] && [ "${MODE_OVERRIDE}" != "static" ]; then
                    echo "Error: --mode must be 'mirror' or 'static' (got '${MODE_OVERRIDE}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --no-chromium)
                echo "Error: --no-chromium has been removed. Chromium is opt-in via '--profile chromium'." 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
                ;;
            --no-docker|-D)
                echo "Error: --no-docker/-D has been removed. The Docker CLI is opt-in via '--profile docker'." 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
                ;;
            --docker)
                echo "Error: --docker has been removed. Use '--profile docker' instead." 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
                ;;
            --force)
                echo "Error: --force has been removed. Use --allow-plugin <id> to acknowledge a flagged item, or AI_SANDBOX_SKIP_PLUGIN_CHECK=1 to bypass the whole plugin check." 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
                ;;
            --no-isolate-config)
                NO_ISOLATE_CONFIG=true
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --static-playground)
                STATIC_PLAYGROUND=true
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --add-marketplace)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --add-marketplace requires a ref (https:// or file://)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _ref="${all_remaining[${i}]}"
                case "${_ref}" in
                    https://*|file://*) ;;
                    *)
                        echo "Error: --add-marketplace ref must start with https:// or file:// (got '${_ref}')" 1>&2
                        exit "${AI_SANDBOX_EXIT_USAGE}"
                        ;;
                esac
                CLI_MARKETPLACES+=("${_ref}")
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --enable-plugin)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --enable-plugin requires a plugin name" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                CLI_PLUGINS+=("${all_remaining[${i}]}")
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --enable-all)
                CLI_ENABLE_ALL=true
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --allow-egress)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --allow-egress requires a spec (<host-or-ip-or-cidr>:<port>)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _spec="${all_remaining[${i}]}"
                # Reject anything but exactly one ':' up front -- this also
                # rejects an unbracketed IPv6 literal (out of scope; see the
                # task doc's Assumptions) before it ever reaches the
                # host/port split below.
                _colon_count="$(grep -o ':' <<< "${_spec}" | wc -l | tr -d ' ')"
                if [ "${_colon_count}" -ne 1 ]; then
                    echo "Error: --allow-egress spec must contain exactly one ':' separating host from port (got '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _egress_host="${_spec%%:*}"
                _egress_port="${_spec##*:}"
                # is_valid_egress_port()/is_valid_egress_host() (src/utils.sh)
                # are the single source of truth for these checks -- also
                # reused by restore_saved_config()'s defense-in-depth
                # re-validation of a restored ai.sandbox.config label, so both
                # sites apply byte-for-byte the same rules.
                if ! is_valid_egress_port "${_egress_port}"; then
                    echo "Error: --allow-egress port must be an integer 1-65535 (got '${_egress_port}' in '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                if ! is_valid_egress_host "${_egress_host}"; then
                    echo "Error: --allow-egress host part must be an IPv4 address, IPv4 CIDR, or hostname (got '${_egress_host}' in '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                CLI_ALLOW_EGRESS+=("${_spec}")
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --add-host)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --add-host requires a spec (<name>:<ip>)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _spec="${all_remaining[${i}]}"
                # Reject anything but exactly one ':' up front, matching the
                # --allow-egress colon-count guard above.
                _colon_count="$(grep -o ':' <<< "${_spec}" | wc -l | tr -d ' ')"
                if [ "${_colon_count}" -ne 1 ]; then
                    echo "Error: --add-host spec must contain exactly one ':' separating name from ip (got '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _add_host_name="${_spec%%:*}"
                _add_host_ip="${_spec##*:}"
                # is_valid_egress_hostname()/is_valid_ipv4_literal()
                # (src/utils.sh) are the single source of truth for these
                # checks -- also reused by is_valid_add_host_spec(), which
                # restore_saved_config()'s defense-in-depth re-validation of a
                # restored ai.sandbox.config label (task 003) calls, so both
                # sites apply byte-for-byte the same rules.
                if ! is_valid_egress_hostname "${_add_host_name}"; then
                    echo "Error: --add-host name part must be a valid hostname (got '${_add_host_name}' in '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                # host.docker.internal is reserved: it is already the
                # container's static host-gateway alias
                # (docker/docker-compose.yaml's extra_hosts entry), and
                # Compose's extra_hosts lists APPEND rather than replace
                # across -f files, so a caller-supplied mapping for this
                # exact name would collide with it (nondeterministic
                # /etc/hosts resolution order) and could indeterminately
                # retarget which IP the host-access capability's firewall
                # rule opens (docker/init-firewall.sh resolves this same
                # name). See is_reserved_add_host_name() (src/utils.sh) for
                # the full rationale; also enforced on restore of a
                # previously-saved config via is_valid_add_host_spec().
                if is_reserved_add_host_name "${_add_host_name}"; then
                    echo "Error: --add-host name part 'host.docker.internal' is reserved -- it is already the container's static host-gateway alias and cannot be overridden via --add-host (got '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                if ! is_valid_ipv4_literal "${_add_host_ip}"; then
                    echo "Error: --add-host ip part must be an IPv4 address (got '${_add_host_ip}' in '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                CLI_ADD_HOST+=("${_spec}")
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --allow-plugin)
                i=$(( i + 1 ))
                if [ "${i}" -ge "${#all_remaining[@]}" ]; then
                    echo "Error: --allow-plugin requires an id (<plugin>, mcp:<server> or hooks:<user|project|local>)" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                _spec="${all_remaining[${i}]}"
                if ! is_valid_plugin_ack_id "${_spec}"; then
                    echo "Error: --allow-plugin id must be a plugin name, mcp:<server>, or hooks:<user|project|local> (got '${_spec}')" 1>&2
                    exit "${AI_SANDBOX_EXIT_USAGE}"
                fi
                CLI_ALLOW_PLUGIN+=("${_spec}")
                # Deliberately does NOT set CONFIG_FLAGS_PROVIDED: this is a
                # preflight acknowledgement, not container config, and must
                # not influence saved-config restore or config matching.
                ;;
            --clean)
                CLEAN_SLATE=true
                CONFIG_FLAGS_PROVIDED=true
                ;;
            --enter)
                # Only meaningful for `create`; silently accepted for other commands
                ENTER_AFTER_CREATE=true
                ;;
            --json)
                STATUS_JSON=true
                ;;
            --test-check)
                STATUS_TEST_CHECK=true
                ;;
            --all)
                # Only meaningful for `clean` (removes every ai-sandbox:*
                # image); rejected for any other verb after the loop below.
                CLEAN_ALL=true
                ;;
            *)
                # If a flag (or flag+value pair) preceded the per-instance
                # command word, Phase 2 couldn't see the command word and
                # fell back to CMD="enter" (cmd_defaulted=true). The first
                # bare, non-flag token here that matches PER_INSTANCE_COMMANDS
                # is that command word — promote it to CMD instead of the
                # passthrough ARGS array. Once promoted, cmd_defaulted is
                # cleared so any further bare words (a second command-like
                # word, or genuine docker-compose passthrough args) fall
                # through to ARGS as before.
                local promoted_cmd=false
                if [ "${cmd_defaulted}" = "true" ] && [[ "${rarg}" != -* ]]; then
                    local pic2
                    for pic2 in ${PER_INSTANCE_COMMANDS}; do
                        if [ "${rarg}" = "${pic2}" ]; then
                            promoted_cmd=true
                            break
                        fi
                    done
                fi
                if [ "${promoted_cmd}" = "true" ]; then
                    CMD="${rarg}"
                    cmd_defaulted=false
                    # Promotion is the other way a forwarding verb can become
                    # this invocation's command (`<name> --profile x user-exec
                    # <cmd> ...`), so the boundary opens here too -- otherwise
                    # the inner command's own flags would still be flat-scanned
                    # by the rest of this loop.
                    if is_argv_passthrough_command "${CMD}" "${PER_INSTANCE_COMMANDS}"; then
                        argv_passthrough=true
                    fi
                else
                    ARGS+=("${rarg}")
                fi
                ;;
        esac
        i=$(( i + 1 ))
    done

    # `--help`/`-h` or `--version` seen in ai-sandbox's own option space
    # resolves to the global help/version command, with no instance context --
    # byte-identical to what `ai-sandbox --help` has always produced, so
    # `ai-sandbox <name> --help` keeps printing help rather than
    # resolving/verb-gating <name>. Clearing SANDBOX_NAME_KIND also makes
    # Phase 3.5's verb-gating a no-op below, which is what keeps
    # `ai-sandbox <unknown-name> --help` printing help instead of erroring, as
    # it does today.
    if [ "${help_requested}" = "true" ] || [ "${version_requested}" = "true" ]; then
        SANDBOX_NAME=""
        SANDBOX_NAME_KIND=""
        ARGS=()
    fi

    # `--all` is a `clean`-only flag. Skipped when help or --version was
    # requested, since both short-circuit everything else the same way.
    if [ "${CLEAN_ALL}" = "true" ] && [ "${help_requested}" != "true" ] && [ "${version_requested}" != "true" ] && [ "${CMD}" != "clean" ]; then
        echo "Error: --all is only valid with the 'clean' command (got '${CMD}')" 1>&2
        exit "${AI_SANDBOX_EXIT_USAGE}"
    fi

    # --- Phase 3.5: verb-gating for the flat per-name dispatch path ---
    # SANDBOX_NAME_KIND is only ever non-empty when SANDBOX_NAME was resolved
    # from a bare name in Phase 2's per-name else branch above, so this is a
    # no-op for every other dispatch shape (ls / instances / profiles noun /
    # global / bare per-instance command word). Runs after Phase 3 so CMD
    # reflects any promotion of a command word pushed past a leading flag.
    #
    # Note: when Docker was unreachable, resolve_name_kind() returns "profile"
    # for a name matching a profile (profile_exists() is filesystem-only) and
    # otherwise falls back to "instance" rather than "unknown" (see Bug 1 in
    # the phase-02-profiles-resource follow-up review). So no special-casing is
    # needed in this gate: an unreachable-docker profile name is gated like any
    # profile, and any other name is allowed through unrestricted, same as a
    # confirmed instance, with the downstream Docker-preflight/auto-start logic
    # in src/index.sh deciding what happens next.
    if [ -n "${SANDBOX_NAME_KIND}" ]; then
        if [ "${SANDBOX_NAME_KIND}" = "unknown" ]; then
            echo "Error: '${SANDBOX_NAME}' is not a known instance or profile" 1>&2
            exit "${AI_SANDBOX_EXIT_USAGE}"
        elif [ "${SANDBOX_NAME_KIND}" = "profile" ]; then
            local profile_verb_ok=false pc
            for pc in ${PROFILE_COMMANDS}; do
                if [ "${CMD}" = "${pc}" ]; then
                    profile_verb_ok=true
                    break
                fi
            done
            if [ "${profile_verb_ok}" != "true" ]; then
                echo "Error: '${SANDBOX_NAME}' is a profile, not an instance — 'ai-sandbox ${SANDBOX_NAME} ${CMD}' is not supported for profiles; only detail/delete are allowed" 1>&2
                exit "${AI_SANDBOX_EXIT_USAGE}"
            fi
        fi
        # SANDBOX_NAME_KIND = "instance": every PER_INSTANCE_COMMANDS word,
        # plus the passthrough fallback, is allowed unrestricted -- matches
        # today's existing, unchanged per-instance dispatch (no allow-list
        # needed).
    fi

    # Phase 4 (build SANDBOX_PROFILES from PROFILES, for `create` only) was
    # removed here (followup 9bYu / 5bp3(c)): it left SANDBOX_PROFILES empty
    # on every non-`create` command, so the ai.sandbox.profiles label
    # (docker/docker-compose.yaml) rendered "" on a bare start/enter of a
    # profile-created instance, changing Compose's own config-hash and
    # silently recreating the container. src/index.sh now derives
    # SANDBOX_PROFILES for every command via sandbox_profiles_label()
    # (src/utils.sh), after restore_saved_config() has settled PROFILES to
    # its final, persisted value -- see that function's own comment.

    # --- Phase 5: QUIET default ---
    if [ -z "${QUIET:-}" ]; then
        if [ "${CMD}" = "detail" ] \
            && [ "${STATUS_JSON}" != "true" ] \
            && [ "${STATUS_TEST_CHECK}" != "true" ]; then
            QUIET=0
        else
            QUIET=1
        fi
    fi

    # Note: CLI_MARKETPLACES, CLI_PLUGINS, CLI_ALLOW_EGRESS, CLI_ADD_HOST, and
    # CLI_ALLOW_PLUGIN are bash arrays; bash cannot export arrays across process boundaries.
    # They are consumed within the same shell session by index.sh before any
    # subprocess boundary is crossed — same pattern as PROFILES.
    export SANDBOX_NAME SANDBOX_NAME_KIND SANDBOX_PROFILES CMD ARGS PROFILES MODE_OVERRIDE \
           NO_ISOLATE_CONFIG STATIC_PLAYGROUND CONFIG_FLAGS_PROVIDED AUTO_YES ENTER_AFTER_CREATE \
           STATUS_JSON STATUS_TEST_CHECK CLEAN_ALL QUIET QUIET_REQUESTED \
           CLI_MARKETPLACES CLI_PLUGINS CLI_ENABLE_ALL CLEAN_SLATE CLI_ALLOW_EGRESS CLI_ADD_HOST CLI_ALLOW_PLUGIN
}
