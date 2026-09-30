#!/bin/bash
# shellcheck disable=SC2086 # we want word splitting for 'COMPOSE_FILES'

set -euo pipefail

source ./utils.sh
source ./github-ranges.sh
source ./plugin-conflicts.sh
source ./plugin-safety.sh
source ./volume-override.sh
source ./tool-versions.sh
source ./xquartz.sh
source ./credentials.sh
source ./claude-credentials.sh
source ./options.sh
source ./help.sh
source ./kill-local.sh
source ./status.sh
source ./profiles.sh
source ./create.sh
source ./list.sh

${__SOURCED__:+return}

# --- Phase: parse options ---
parse_options "$@"

# Export SANDBOX_NAME early so all sourced modules can consume it.
export SANDBOX_NAME

# --- Phase: profile-kind short-circuit (no docker needed) ---
# A name that resolves to a profile only supports detail/delete
# (src/options.sh's parse_options() already verb-gated CMD to one of those
# two before returning). Dispatch here, before the Docker pre-flight and
# before profile-installer.js resolution below -- a bare YAML file
# lookup/deletion must not require Docker to be running or the
# profile-composition machinery to execute. Consumes SANDBOX_NAME_KIND,
# already computed once by parse_options() and exported above, rather than
# calling resolve_name_kind() again here -- a second call would re-run
# instance_exists()'s `docker ps -a` query on every per-name invocation for
# no benefit (see Bug 2 in the phase-02-profiles-resource follow-up review).
# SANDBOX_NAME_KIND is only ever set for the flat per-name dispatch path, so
# it's empty (falsy against "profile") for every other shape (global/noun
# commands, `create`), making this a no-op for those regardless.
if [ -n "${SANDBOX_NAME}" ] && [ "${SANDBOX_NAME_KIND:-}" = "profile" ]; then
    case "${CMD}" in
        detail)
            do_profiles_detail "${SANDBOX_NAME}"
            exit $?
            ;;
        delete)
            profiles_delete "${SANDBOX_NAME}"
            exit $?
            ;;
        *)
            # Unreachable in practice: parse_options()'s verb-gating already
            # rejects any CMD other than detail/delete for a profile-kind
            # name before parse_options() ever returns. Defensive fallback
            # only.
            echo "Error: '${SANDBOX_NAME}' is a profile, not an instance — 'ai-sandbox ${SANDBOX_NAME} ${CMD}' is not supported for profiles; only detail/delete are allowed" 1>&2
            exit "${AI_SANDBOX_EXIT_USAGE}"
            ;;
    esac
fi

# --- Phase: global command short-circuits (no docker needed) ---

# Bare `ls` shows the grouped Instances:/Profiles: listing; `instances ls`
# shows instances only. Bare invocation (no words at all) now defaults to
# `enter` (see options.sh), not `ls`. Both short-circuit before the Docker
# pre-flight so `ls` works even when the Docker daemon is down (do_list /
# do_profiles_list handle empty output gracefully).
# Host-tool preflight (require_tools, src/utils.sh) runs before each command
# prints anything. Per-command matrix, from reading the code paths:
#   help/--version           nothing
#   ls, instances ls         docker CLI (list_instances; a stopped daemon is
#                            still tolerated -- docker ps output is discarded)
#   kill-local-ai            jq (list_installed_plugins)
#   profiles ls              nothing (grep/awk only)
#   profiles create          node (node -e js-yaml emit)
#   profile-kind detail/delete  nothing (file lookup only)
#   everything below the docker pre-flight (reaches profile-installer.js):
#                            docker, node, jq; plus Compose v2 for every
#                            command except `detail` (which never runs
#                            `docker compose`)
if [ "${CMD}" = "ls" ] && [ -z "${SANDBOX_NAME}" ]; then
    require_tools docker
    do_list_all
    exit 0
fi

if [ "${CMD}" = "instances-ls" ]; then
    require_tools docker
    do_list
    exit 0
fi

if [ "${CMD}" = "help" ]; then
    print_help
    exit 0
fi

if [ "${CMD}" = "version" ]; then
    print_version || exit 1
    exit 0
fi

if [ "${CMD}" = "kill-local-ai" ]; then
    require_tools jq
    kill_local_ai "${ARGS[@]+"${ARGS[@]}"}"
    exit $?
fi

if [ "${CMD}" = "profiles-ls" ]; then
    do_profiles_list
    exit 0
fi

if [ "${CMD}" = "profiles-create" ]; then
    require_tools node
    # MODE_OVERRIDE is Phase 3's parsed --mode value (src/options.sh's shared
    # flag parser intercepts --mode before profiles_create() ever sees ARGS),
    # so it's reconstructed as a --mode flag here for profiles_create()'s own
    # (unchanged-in-substance) --mode/--output/--plugins parsing. --output and
    # --plugins aren't intercepted by src/options.sh and pass through in ARGS
    # unmodified.
    PROFILES_CREATE_ARGS=("${SANDBOX_NAME}")
    if [ -n "${MODE_OVERRIDE}" ]; then
        PROFILES_CREATE_ARGS+=(--mode "${MODE_OVERRIDE}")
    fi
    profiles_create "${PROFILES_CREATE_ARGS[@]}" "${ARGS[@]+"${ARGS[@]}"}" || exit $?
    exit 0
fi

# --- Phase: host-tool pre-flight ---
# Every path from here on reaches the profile-installer step (node + jq) and
# needs the docker CLI. This covers the CLI only; the daemon check follows
# below. The Compose v2 plugin check costs an extra `docker compose version`
# spawn, so it runs only for the verbs that create/build/recreate containers
# via `docker compose up`/`build`; exec, attach, detail, stop/delete/clean and
# passthrough verbs skip it.
require_tools docker node jq
case "${CMD}" in
    create|start|enter|up|fix-ssh|build) require_compose_v2 ;;
esac

# --- Phase: docker pre-flight ---
# `detail` tolerates docker being down; it will just report the container as
# stopped and no images. Anything else requires a running daemon.
if [ "${CMD}" != "detail" ]; then
    if ! check_docker "starting..."; then
        docker desktop start
        check_docker "bailing out." || exit "${AI_SANDBOX_EXIT_PRECONDITION}"
    fi
fi

# --- Phase: resolve script dir / project root (follows symlinks) ---
SCRIPT_DIR="$(resolve_script_dir "${BASH_SOURCE[0]}")"
PROJECT_ROOT="$(cd -P "${SCRIPT_DIR}/.." && pwd)"

# --- Phase: restore saved config for every per-instance command except create (no config flags) ---
# When any per-instance command other than `create` is called without any
# config-changing flags, read the profiles/mode/clean-slate settings that
# were saved at `create` time so this invocation's compose-file assembly
# reflects the instance's actual persisted composition (e.g. the `docker`
# capability / proxy sidecar) instead of just whatever --profile flags
# (usually none) this particular invocation passed. should_restore_config()
# excludes only `create`, which provisions fresh state and has no prior
# config to restore. See should_restore_config()'s doc comment (src/utils.sh)
# for the full rationale.
if should_restore_config "${CMD}"; then
    restore_saved_config
fi

# --- Phase: derive the ai.sandbox.profiles label ---
# Pure function of the effective PROFILES array (sandbox_profiles_label(),
# src/utils.sh), for every command -- not just `create` -- run after
# restore_saved_config() above has settled PROFILES to its final value and
# before compose-file assembly below interpolates it into the label.
# Followup 9bYu / 5bp3(c): SANDBOX_PROFILES used to be assigned only in
# src/options.sh's parse_options() Phase 4, and only for CMD=create, so it
# rendered "" on every later command -- silently changing Compose's own
# config-hash and recreating the container on a bare `start`/`enter` with no
# confirm-before-recreate prompt (running_config_matches(), src/utils.sh,
# now also compares this label as its own last field, closing that gap).
# Already exported by parse_options() above; reassigning here keeps it
# exported without a second `export` (bash retains the export attribute
# across a plain reassignment in the same shell).
SANDBOX_PROFILES="$(sandbox_profiles_label)"

# --- Phase: resolve profiles ---
# Run profile-installer.js to compose the requested (or default) profiles and
# emit the resolved env block. Source PROFILE_* from it, assemble the effective
# Dockerfile, and derive the image tag. Drives compose-overlay selection below.
PROFILE_INSTALLER="${PROJECT_ROOT}/bin/profile-installer.js"
PROFILE_INSTALLER_ARGS=()
if [ "${#PROFILES[@]}" -gt 0 ]; then
  PROFILE_INSTALLER_ARGS+=("${PROFILES[@]}")
fi
if [ -n "${MODE_OVERRIDE}" ]; then
  PROFILE_INSTALLER_ARGS+=(--mode "${MODE_OVERRIDE}")
fi

PROFILE_INSTALLER_OUTPUT="$(node "${PROFILE_INSTALLER}" "${PROFILE_INSTALLER_ARGS[@]+"${PROFILE_INSTALLER_ARGS[@]}"}")" || exit $?

# Source only the KEY=VALUE env lines (between the ENV sentinel and the first
# subsequent '###' sentinel). awk emits them; eval sets PROFILE_* in this scope.
PROFILE_ENV_BLOCK="$(printf '%s\n' "${PROFILE_INSTALLER_OUTPUT}" \
  | awk '/^### PROFILE_ENV ###$/{f=1;next} /^###/{f=0} f && /^[A-Z_]+=/{print}')"
eval "${PROFILE_ENV_BLOCK}"
export PROFILE_MODE PROFILE_CAPABILITIES \
  PROFILE_COMPOSITION_HASH PROFILE_ASSEMBLED_DOCKERFILE

# Extract the JSON blob for downstream structured-data access (plugin config,
# capability list, network allow). Merged with CLI-supplied flags below.
PROFILE_JSON="$(printf '%s\n' "${PROFILE_INSTALLER_OUTPUT}" \
  | awk '/^### PROFILE_JSON ###$/{f=1;next} /^###/{f=0} f{print}')"

# Merge CLI-supplied marketplace/plugin values into the JSON blob.
# CLI values union with profile-declared values; enable_all_plugins ORs.
# _cli_marketplaces_json/_cli_plugins_json/_cli_enable_all_json are computed
# unconditionally (not just under the guard below) because the later
# config-persistence block (assembling AI_SANDBOX_CONFIG_JSON) reuses these
# same array->JSON conversions for the same CLI_MARKETPLACES/CLI_PLUGINS
# arrays -- see followup 85Na. Only the merge-into-PROFILE_JSON step itself
# needs the guard, since an empty/false CLI delta is a no-op merge.
if [ "${#CLI_MARKETPLACES[@]}" -gt 0 ]; then
  _cli_marketplaces_json="$(printf '%s\n' "${CLI_MARKETPLACES[@]}" | jq -R . | jq -s .)"
else
  _cli_marketplaces_json='[]'
fi
if [ "${#CLI_PLUGINS[@]}" -gt 0 ]; then
  _cli_plugins_json="$(printf '%s\n' "${CLI_PLUGINS[@]}" | jq -R . | jq -s .)"
else
  _cli_plugins_json='[]'
fi
_cli_enable_all_json=false
[ "${CLI_ENABLE_ALL}" = "true" ] && _cli_enable_all_json=true
# _cli_allow_egress_json is computed here too (alongside the other CLI->JSON
# conversions) even though --allow-egress has no profile-level equivalent to
# merge into PROFILE_JSON below -- it's CLI-only (task doc Requirement 4) --
# purely so it's computed once and reused by both the config-persistence
# block and the AI_SANDBOX_ALLOW_EGRESS derivation further down, rather than
# recomputing the same array->JSON conversion twice (same rationale as
# followup 85Na for marketplaces/plugins).
if [ "${#CLI_ALLOW_EGRESS[@]}" -gt 0 ]; then
  _cli_allow_egress_json="$(printf '%s\n' "${CLI_ALLOW_EGRESS[@]}" | jq -R . | jq -s .)"
else
  _cli_allow_egress_json='[]'
fi
# _cli_add_host_json follows the same computed-once rationale as
# _cli_allow_egress_json above -- --add-host is also CLI-only (no
# profile-level equivalent to merge), so this is reused by both the
# config-persistence block and the AI_SANDBOX_ADD_HOST derivation below.
if [ "${#CLI_ADD_HOST[@]}" -gt 0 ]; then
  _cli_add_host_json="$(printf '%s\n' "${CLI_ADD_HOST[@]}" | jq -R . | jq -s .)"
else
  _cli_add_host_json='[]'
fi
if [ "${#CLI_MARKETPLACES[@]}" -gt 0 ] || [ "${#CLI_PLUGINS[@]}" -gt 0 ] || [ "${CLI_ENABLE_ALL}" = "true" ]; then
  PROFILE_JSON="$(printf '%s\n' "${PROFILE_JSON}" | jq \
      --argjson cm "${_cli_marketplaces_json}" \
      --argjson cp "${_cli_plugins_json}" \
      --argjson ea "${_cli_enable_all_json}" \
      '.marketplaces = ((.marketplaces // []) + $cm | unique) |
       .plugins      = ((.plugins      // []) + $cp | unique) |
       .enable_all_plugins = ((.enable_all_plugins // false) or $ea)')"
fi
export PROFILE_JSON

# --- Phase: settle the mirror-mode credential dimension ---
# Decides CLAUDE_CREDENTIALS -- whether this invocation carries a mirror-mode
# Claude credential -- from three inputs: clean-slate mode, a token supplied to
# this run (AI_SANDBOX_CLAUDE_TOKEN_FILE), and the value
# restore_saved_config() rehydrated from the ai.sandbox.config label above.
# src/claude-credentials.sh owns the precedence between them and the
# does-the-artifact-still-exist check.
#
# It runs HERE, above the config-input record, because the record has to carry
# the dimension: without it, a container created with a credential and later
# entered with a bare `ai-sandbox <name> enter` would compare unequal against
# its own ai.sandbox.claude-credentials label and prompt a spurious recreate.
# That is also why it cannot wait for the intake phase further below, which
# runs where it does so its result can still affect COMPOSE_FILES.
resolve_claude_credentials_dimension "${CMD}"

# --- Phase: assemble the full config-input record for persistence ---
# Capture all eleven config-input dimensions (see
# plan/notes/config-persistence-design.md; allow_egress is the eighth,
# added alongside the original seven, static_playground is the ninth, added
# alongside allow_egress, add_host is the tenth, added alongside
# static_playground, and claude_credentials is the eleventh) as a single JSON
# record, then base64-encode it
# single-line -- mirroring src/credentials.sh's
# AI_SANDBOX_CREDENTIALS_JSON_B64 pattern -- for safe embedding in the
# ai.sandbox.config Docker label (docker/docker-compose.yaml).
# restore_saved_config() decodes this label to rehydrate all eleven inputs on
# every per-instance command except create (see should_restore_config(),
# src/utils.sh) -- broadened from the original bare-start/enter-only trigger,
# since every other per-instance command also acts on an already-created
# instance and needs its compose-file assembly to reflect that instance's
# actual persisted composition. Persist CLI_MARKETPLACES/CLI_PLUGINS/
# CLI_ENABLE_ALL/CLI_ALLOW_EGRESS/CLI_ADD_HOST (the CLI deltas), not the
# profile-merged PROFILE_JSON set: profile-contributed entries are
# reproduced for free by re-running profile-installer.js on restore, so only
# the CLI additions need to round-trip through the label (allow_egress and
# add_host both have no profile-level equivalent at all, so their persisted
# values are simply the CLI arrays themselves).
# Reuses _cli_marketplaces_json/_cli_plugins_json/_cli_enable_all_json/
# _cli_allow_egress_json/_cli_add_host_json computed by the CLI-merge block
# above (same CLI_MARKETPLACES/CLI_PLUGINS/CLI_ALLOW_EGRESS/CLI_ADD_HOST
# arrays) instead of recomputing the same jq -R . | jq -s . conversion a
# second time -- see followup 85Na.
if [ "${#PROFILES[@]}" -gt 0 ]; then
  _config_profiles_json="$(printf '%s\n' "${PROFILES[@]}" | jq -R . | jq -s .)"
else
  _config_profiles_json='[]'
fi
_config_no_isolate_json=false
[ "${NO_ISOLATE_CONFIG}" = "true" ] && _config_no_isolate_json=true
_config_clean_slate_json=false
[ "${CLEAN_SLATE:-false}" = "true" ] && _config_clean_slate_json=true
_config_static_playground_json=false
[ "${STATIC_PLAYGROUND:-false}" = "true" ] && _config_static_playground_json=true
# The mirror-mode credential dimension, settled by the phase above. A BOOLEAN
# and nothing else: this record is base64 but not secret (the label is
# readable by anyone who can run `docker inspect`), and `detail`/`status`
# renders the decoded record straight back to the user (src/status.sh), so a
# token -- or a hash of one -- must never reach it.
_config_claude_credentials_json=false
[ "${CLAUDE_CREDENTIALS:-false}" = "true" ] && _config_claude_credentials_json=true

# version stays 1: allow_egress (8th field), static_playground (9th field),
# add_host (10th field), and claude_credentials (11th field) are all additive
# optional fields, same reasoning
# already applied elsewhere in this project's own schema conventions (task
# doc Requirement 4/Assumptions) -- no code branches on `version` today, so
# an additive field doesn't warrant a bump.
AI_SANDBOX_CONFIG_JSON="$(jq -n \
    --argjson profiles "${_config_profiles_json}" \
    --arg mode "${MODE_OVERRIDE}" \
    --argjson no_isolate_config "${_config_no_isolate_json}" \
    --argjson clean_slate "${_config_clean_slate_json}" \
    --argjson marketplaces "${_cli_marketplaces_json}" \
    --argjson plugins "${_cli_plugins_json}" \
    --argjson enable_all_plugins "${_cli_enable_all_json}" \
    --argjson allow_egress "${_cli_allow_egress_json}" \
    --argjson static_playground "${_config_static_playground_json}" \
    --argjson add_host "${_cli_add_host_json}" \
    --argjson claude_credentials "${_config_claude_credentials_json}" \
    '{version: 1, profiles: $profiles, mode: $mode,
      no_isolate_config: $no_isolate_config, clean_slate: $clean_slate,
      marketplaces: $marketplaces, plugins: $plugins,
      enable_all_plugins: $enable_all_plugins,
      allow_egress: $allow_egress,
      static_playground: $static_playground,
      add_host: $add_host,
      claude_credentials: $claude_credentials}')"
# macOS base64 may line-wrap; tr -d '\n' guarantees a single-line label value.
AI_SANDBOX_CONFIG_B64="$(printf '%s' "${AI_SANDBOX_CONFIG_JSON}" | base64 | tr -d '\n')"
export AI_SANDBOX_CONFIG_B64

# MODE_OVERRIDE wins; else the profile's mode; else mirror (legacy default).
# --clean always forces static mode regardless of MODE_OVERRIDE or profile mode.
if [ "${CLEAN_SLATE:-false}" = "true" ]; then
  EFFECTIVE_MODE=static
elif [ -n "${MODE_OVERRIDE}" ]; then
  EFFECTIVE_MODE="${MODE_OVERRIDE}"
else
  EFFECTIVE_MODE="${PROFILE_MODE:-mirror}"
fi
export EFFECTIVE_MODE

# Derive the profile's plugin list before the preflight: check_plugin_safety's
# _ps_enumerate_profile_plugins reads AI_SANDBOX_PLUGINS, so it must be set here
# rather than with the other AI_SANDBOX_* derivations below (which export it).
# PROFILE_JSON is already the CLI-merged JSON at this point (set above).
AI_SANDBOX_PLUGINS="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '(.plugins // []) | join("|")')"

# --- Phase: plugin-conflict pre-flight (start/enter/up/create/fix-ssh, mirror mode only) ---
# Static mode doesn't mount ~/.claude from the host, so there's no shared state
# that could be corrupted. check_plugin_safety (src/plugin-safety.sh) classifies
# the loaded AI extensions by capability: it warns on unknown or denied items and
# refuses only for a denylisted item with a live host writer.
if plugin_preflight_applies "${CMD}" "${EFFECTIVE_MODE}"; then
    check_plugin_safety || exit "${AI_SANDBOX_EXIT_PRECONDITION}"
else
    # Notice if --allow-plugin was provided but preflight doesn't apply to this command/mode.
    # ${arr[@]+...} keeps an unset CLI_ALLOW_PLUGIN safe under `set -u`.
    # Create a temporary array to check if CLI_ALLOW_PLUGIN has elements.
    _notice_allow_ids=(${CLI_ALLOW_PLUGIN[@]+"${CLI_ALLOW_PLUGIN[@]}"})
    if [ "${#_notice_allow_ids[@]}" -gt 0 ]; then
        # shellcheck disable=SC2145 # CLI_ALLOW_PLUGIN is an array; [*] correctly splats its elements
        notice "Notice: --allow-plugin ${CLI_ALLOW_PLUGIN[*]} not recorded: the plugin safety check does not run for '${CMD}' in ${EFFECTIVE_MODE} mode."
    fi
fi

AI_SANDBOX_CLEAN_SLATE="${CLEAN_SLATE:-false}"
export AI_SANDBOX_CLEAN_SLATE

# Per-composition image tag consumed by docker/docker-compose.yaml.
# profile_image_suffix() reads PROFILE_COMPOSITION_HASH set above from the
# installer output. Using the function keeps utils.sh as the single source of
# truth for the tag-suffix derivation.
AI_SANDBOX_IMAGE_TAG="ai-sandbox:$(profile_image_suffix)"
export AI_SANDBOX_IMAGE_TAG

# Capability-derived proxy state. The proxy sidecar overlay and the
# ai.sandbox.docker-proxy label are keyed off this.
if profile_has_capability docker; then
  EFFECTIVE_PROXY=true
else
  EFFECTIVE_PROXY=false
fi

# Fallback: the computation above only reflects *this invocation's* profile
# resolution, which can drift from the instance's actual persisted
# composition -- e.g. restore_saved_config() (src/utils.sh) drops a restored
# profile name that no longer resolves (task 002's graceful-degradation
# fix), or a directly-provided --profile flag names a profile that has since
# lost the docker capability it once had. When that drift silently flips a
# docker-capable instance's EFFECTIVE_PROXY to false, COMPOSE_FILES below
# omits docker-compose.proxy.yaml and delete/stop/clean leave the
# docker-socket-proxy sidecar orphaned (or, for stop, left running) -- the
# exact orphaned-sidecar bug this codebase exists to prevent, reintroduced in
# a narrower scenario. Use the container's own persisted
# ai.sandbox.docker-proxy label (docker/docker-compose.yaml) as an
# authoritative fallback, independent of profile resolution:
# is_docker_proxy_label_true() (src/utils.sh) is naturally scoped to "a
# container already exists" (its docker inspect fails, and so it returns
# false, when SANDBOX_NAME has no container yet -- e.g. `create`), so no
# separate existence guard is needed here. Only the "label true, current
# false" direction is forced: the reverse (label false, current resolution
# true) is not a regression risk -- an invocation that correctly resolves the
# docker capability today should get it.
#
# should_force_proxy_label_fallback() (src/utils.sh) scopes this to
# stop/delete/clean unconditionally (teardown/preserve commands with no
# legitimate "explicit invocation" story to override the label), and to
# fix-ssh/start/enter/up only when this invocation's CONFIG_FLAGS_PROVIDED is
# not "true" -- i.e. a bare restore/resume, not this run's own explicit
# composition choice. create/detail/build/user-exec/root-exec/attach are
# never in scope. When CONFIG_FLAGS_PROVIDED is "true" for fix-ssh/start/
# enter/up, an explicit, confirmed invocation (docs/architecture.md's
# "Matches" subsection, "explicit invocation always wins") must be allowed to
# actually change the composition, including deliberately dropping the docker
# capability -- applying the fallback there would silently re-grant network
# access to the docker-socket-proxy sidecar (a documented container-escape
# vector) against the user's explicit intent (phase-01/004, refined by
# phase-01/005 to gate on CONFIG_FLAGS_PROVIDED rather than CMD alone).
if should_force_proxy_label_fallback "${CMD}" "${CONFIG_FLAGS_PROVIDED}" \
    && [ "${EFFECTIVE_PROXY}" != "true" ] && is_docker_proxy_label_true; then
  echo "Warning: honoring the persisted ai.sandbox.docker-proxy label (true) for '${SANDBOX_NAME}' over this invocation's resolved profile composition (false) -- '${CMD}' did not explicitly change this instance's composition this run, so the instance's actual persisted composition is used instead of what this run's profile resolution would otherwise produce." 1>&2
  EFFECTIVE_PROXY=true
fi
export EFFECTIVE_PROXY NO_ISOLATE_CONFIG STATIC_PLAYGROUND

# Extract plugin-marketplace configuration for container passthrough.
# When phase-02 is present, PROFILE_JSON is already set by the CLI merge block;
# otherwise extract it here from the raw installer output.
if [ -z "${PROFILE_JSON:-}" ]; then
  PROFILE_JSON="$(printf '%s\n' "${PROFILE_INSTALLER_OUTPUT}" \
    | awk '/^### PROFILE_JSON ###$/{f=1;next} /^###/{f=0} f{print}')"
  export PROFILE_JSON
fi
# Join arrays with | (not :) so URLs containing colons pass through correctly.
AI_SANDBOX_MARKETPLACES="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '(.marketplaces // []) | join("|")')"
AI_SANDBOX_ENABLE_ALL_PLUGINS="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '.enable_all_plugins // false')"
# Profile `network.allow` entries (hostnames or CIDRs) -- extends the default
# GitHub/Anthropic allow-list applied by docker/init-firewall.sh. Same '|'
# join convention as AI_SANDBOX_MARKETPLACES above (see that comment).
AI_SANDBOX_NETWORK_ALLOW="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '(.network_allow // []) | join("|")')"
# Declared `mounts:` (phase-07/001's transport encoding): each already-
# resolved/defaulted {src, dst, read_only} object flattens to a single
# "<src>:<dst>:<mode>" token, entries joined with '|' (the same convention
# AI_SANDBOX_MARKETPLACES above uses, and for the same reason -- src/dst are
# guaranteed free of ':' and '|' by profile-installer.js's character-
# restriction validation, so a consumer can split unambiguously). mode is
# always literally "rw" or "ro"; src/dst are already fully resolved by
# profile-installer.js, so there is no further defaulting for bash to do.
# generate_volume_override() (src/volume-override.sh) reads this in the same
# nounset-safe "${AI_SANDBOX_MOUNTS:-}" form it already uses for
# AI_SANDBOX_MARKETPLACES.
AI_SANDBOX_MOUNTS="$(printf '%s\n' "${PROFILE_JSON}" \
  | jq -r '(.mounts // [])
           | map(.src + ":" + .dst + ":" + (if .read_only then "ro" else "rw" end))
           | join("|")')"
# --allow-egress specs (task doc Requirement 4): CLI-only, no profile-level
# merge equivalent (unlike marketplaces/plugins/enable-all above), so the
# "effective" value running_config_matches() compares is simply the CLI
# array itself. Reuses _cli_allow_egress_json computed by the CLI-merge
# block above instead of recomputing the same array->JSON conversion a
# second time (same rationale as followup 85Na for marketplaces/plugins).
AI_SANDBOX_ALLOW_EGRESS="$(printf '%s\n' "${_cli_allow_egress_json}" \
  | jq -r 'join("|")')"
# --add-host specs (task doc Requirement 1, this task): CLI-only, no
# profile-level merge equivalent, same rationale as AI_SANDBOX_ALLOW_EGRESS
# immediately above. Reuses _cli_add_host_json computed by the CLI-merge
# block above instead of recomputing the same array->JSON conversion a
# second time (same rationale as followup 85Na).
AI_SANDBOX_ADD_HOST="$(printf '%s\n' "${_cli_add_host_json}" \
  | jq -r 'join("|")')"
export AI_SANDBOX_MARKETPLACES AI_SANDBOX_PLUGINS AI_SANDBOX_ENABLE_ALL_PLUGINS \
  AI_SANDBOX_NETWORK_ALLOW AI_SANDBOX_ALLOW_EGRESS AI_SANDBOX_ADD_HOST AI_SANDBOX_MOUNTS

# lan-access capability: host-side LAN CIDR detection (macOS `route get
# default` + `ipconfig`, see src/utils.sh's compute_lan_cidr()), consumed by
# docker/init-firewall.sh's lan-access capability-dispatch case to gate a
# CIDR-wide TCP ACCEPT rule. Only computed when the capability is active
# (avoids the route/ipconfig cost on every invocation, same rationale as
# EFFECTIVE_PROXY/AI_SANDBOX_DOCKERFILE's capability-gated work above).
# compute_lan_cidr() itself fails soft -- an undetectable LAN CIDR (no
# default route, VPN-only interface, etc.) logs a warning and leaves this
# empty rather than aborting; docker/init-firewall.sh treats an empty value
# as "no rule to add".
AI_SANDBOX_LAN_CIDR=""
if profile_has_capability lan-access; then
  AI_SANDBOX_LAN_CIDR="$(compute_lan_cidr)"
fi
export AI_SANDBOX_LAN_CIDR

# Assemble the effective Dockerfile from the resolved capabilities and point the
# compose build at it (docker-compose.yaml reads ${AI_SANDBOX_DOCKERFILE}).
# --hash embeds the composition hash as a LABEL so is_build_stale() can detect
# composition changes by inspecting the built image without re-running the installer.
"${PROJECT_ROOT}/docker/scripts/assemble-dockerfile.sh" \
  --hash "${PROFILE_COMPOSITION_HASH}" \
  "${PROFILE_CAPABILITIES}" "${PROFILE_ASSEMBLED_DOCKERFILE}" >/dev/null
export AI_SANDBOX_DOCKERFILE="${PROFILE_ASSEMBLED_DOCKERFILE}"

# --- Phase: credential snapshot (clean-slate mode, start/enter/create/up/fix-ssh only) ---
# Export AI_SANDBOX_CREDENTIALS_JSON_B64 before compose assembly so the claude-auth
# compose file is included only when credentials are actually available.
#
# fix-ssh is included alongside start/enter/create/up (regression fix): once
# should_restore_config() (src/utils.sh) started restoring CLEAN_SLATE for
# every per-instance CMD except create, a bare `fix-ssh` on a --clean-created
# instance now correctly restores CLEAN_SLATE=true, which routes the
# COMPOSE_FILES assembly below into the AI_SANDBOX_CREDENTIALS_JSON_B64-gated
# docker-compose.claude-auth.yaml branch instead of docker-compose.mirror-
# claude.yaml. fix_ssh() (src/utils.sh) then runs `docker compose ... up -d
# --force-recreate --no-deps ai-sandbox` using COMPOSE_FILES as already
# assembled below -- by the time fix_ssh() itself runs (command-dispatch
# phase, well after COMPOSE_FILES is fixed), it is too late for fix_ssh() to
# populate credentials itself, since that decision has already been baked
# into COMPOSE_FILES. Without this guard here, the credentials would never
# have been captured, so neither compose overlay would apply them, and
# --force-recreate would destroy the previous container's writable-layer
# credentials with nothing to replace them (clean-slate mode never bind-
# mounts host ~/.claude). Populating the snapshot here, before COMPOSE_FILES
# assembly, is the only point in the pipeline where it can still affect
# which overlay gets selected.
#
# All of the above still describes only the clean-slate path, and is unchanged.
# What has since been added is a second, disjoint credential path immediately
# below (mirror mode), which sits here for exactly the same reason and inherits
# this same fix-ssh rationale verbatim -- see its own comment. The two are
# mutually exclusive: this guard requires CLEAN_SLATE=true, that one requires
# CLEAN_SLATE!=true, so at most one credential mechanism ever runs.
if [ "${CLEAN_SLATE:-false}" = "true" ] && \
   { [ "${CMD}" = "start" ] || [ "${CMD}" = "enter" ] || \
     [ "${CMD}" = "create" ] || [ "${CMD}" = "up" ] || \
     [ "${CMD}" = "fix-ssh" ]; }; then
    ensure_clean_slate_credentials
fi

# --- Phase: mirror-mode credential intake (start/enter/create/up/fix-ssh only) ---
# Accept a Claude credential the caller already holds (AI_SANDBOX_CLAUDE_TOKEN_FILE)
# and stage it as this instance's credential artifact. src/claude-credentials.sh
# owns the whole mechanism and its header carries the transport constraints;
# src/credentials.sh (the --clean Keychain path) is untouched by it.
#
# This runs HERE, immediately above the compose-assembly phase, for the same
# reason ensure_clean_slate_credentials() does: COMPOSE_FILES is fixed a few
# lines below, so a credential decision made any later cannot affect which
# overlays get selected. The command set matches the clean-slate guard's
# exactly, including fix-ssh for the same reason spelled out above it --
# fix_ssh() re-runs `up -d --force-recreate` against COMPOSE_FILES as
# assembled here, so a fix-ssh that skipped intake would recreate the
# container with no credential at all.
#
# The CLEAN_SLATE gate mirrors the mirror-~/.claude bind's own gate below:
# clean-slate mode is static and has its own credential path, so intake is
# skipped there entirely -- but a token supplied alongside --clean is warned
# about rather than silently dropped. Clean-slate behavior itself is unchanged.
if [ "${CMD}" = "start" ] || [ "${CMD}" = "enter" ] || \
   [ "${CMD}" = "create" ] || [ "${CMD}" = "up" ] || \
   [ "${CMD}" = "fix-ssh" ]; then
    if [ "${CLEAN_SLATE:-false}" != "true" ]; then
        # Fail closed: an unusable supplied credential aborts before any
        # container is started, rather than starting one that dies at /login.
        ensure_mirror_mode_credentials || exit 1
        # No token supplied this run, but this instance was created with one?
        # Then the still-present per-instance artifact is what gets bound, so
        # a bare `enter` reproduces the instance's actual composition instead
        # of silently dropping its credential (and prompting a recreate).
        # Runs AFTER ensure_mirror_mode_credentials(), which clears
        # AI_SANDBOX_CLAUDE_CREDENTIALS_FILE on entry and would otherwise
        # discard what this sets; a token supplied this run therefore always
        # wins. This is also the one place that reports a restored credential
        # whose artifact has since disappeared.
        adopt_restored_claude_credentials
        # Transport constraint: the credential is carried by a nested
        # single-file bind over ${HOME}/.claude/.credentials.json (see
        # docker/docker-compose.claude-credentials.yaml). Its mount point has
        # to exist on the host BEFORE `docker compose up`, or Docker creates
        # it there itself and leaves a stray root-owned 0644 file in the
        # user's real ~/.claude. Both of the calls below no-op unless
        # ensure_mirror_mode_credentials() actually staged a credential, so
        # neither adds host state or output to any existing invocation.
        ensure_claude_credentials_mount_point || exit 1
        # ...and if the host exports ANTHROPIC_API_KEY, that credential will
        # be outranked inside the container; say so rather than let it become
        # a silent no-effect.
        warn_anthropic_api_key_precedence
    else
        warn_claude_token_ignored_under_clean_slate
    fi
fi

# --- Phase: assemble docker-compose file list ---
# Each instance has its own generated compose file to avoid cross-instance collisions.
GENERATED_COMPOSE="${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/docker-compose.generated.yaml"
mkdir -p "$(dirname "${GENERATED_COMPOSE}")"
generate_volume_override "${GENERATED_COMPOSE}"

# Per-instance mounts-state file (followup fism): _vo_write_mounts_state()
# (src/volume-override.sh) persists the effective + dropped mount sets THIS
# invocation's generate_volume_override() call just computed, for `detail`
# to read back on a later invocation. Path only -- the write itself happens
# at each call site that actually runs a successful `up -d` (create/start/
# enter/fix-ssh below), never unconditionally here, so a `detail`/`stop`/
# `delete` invocation (which also reaches this line) never overwrites the
# creation-time record with a fresh recomputation against the host's
# current state. See _vo_write_mounts_state()'s own comment for the full
# rationale.
MOUNTS_STATE_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/mounts-state.json"
export MOUNTS_STATE_FILE

COMPOSE_FILES="-f ${PROJECT_ROOT}/docker/docker-compose.yaml"
if profile_has_capability chromium; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.chromium.yaml"
fi

# ~/.claude mount: applied in all non-clean-slate invocations regardless of mode.
# In clean-slate mode the container gets a fresh empty ~/.claude directory, but
# credentials are injected via AI_SANDBOX_CREDENTIALS_JSON_B64 (env var passthrough)
# so the container init script can write them directly, bypassing virtiofs caching.
#
# This used to be a strict either/or between the mirrored ~/.claude and a
# credential overlay, which is precisely why a mirror-mode container could
# never be authenticated without --clean. It no longer is: mirror mode keeps
# docker-compose.mirror-claude.yaml and ADDITIONALLY gets
# docker-compose.claude-credentials.yaml when this run staged a credential
# artifact. Clean-slate's arm is untouched -- claude-auth.yaml when
# AI_SANDBOX_CREDENTIALS_JSON_B64 is set, nothing otherwise -- and the two
# credential overlays remain mutually exclusive, since the outer condition
# already partitions on CLEAN_SLATE.
#
# The gate is AI_SANDBOX_CLAUDE_CREDENTIALS_FILE being non-empty, which
# ensure_mirror_mode_credentials() (src/claude-credentials.sh) sets only when
# it actually wrote this instance's artifact and clears otherwise, and which
# adopt_restored_claude_credentials() re-points at a surviving artifact when
# the dimension was restored rather than supplied. With no credential the -f
# list is byte-for-byte what it was before this path existed. Nested-bind
# ordering is not load-bearing (Docker applies the parent ~/.claude bind
# before the child file bind regardless of -f order), but the credential
# fragment is listed immediately after mirror-claude.yaml so the stacking is
# visible in file order.
#
# The artifact must also still BE there, as a non-empty regular file, and that
# check belongs here rather than only at the two functions above: Docker
# creates a DIRECTORY at a bind source that does not exist, so including the
# fragment for a vanished artifact would mount a directory over the
# container's credential path and fail confusingly, far downstream of the
# cause. Cheap, and the last word before the path reaches compose.
#
# AI_SANDBOX_CLAUDE_CREDENTIALS is set from exactly this decision so the
# ai.sandbox.claude-credentials label (docker/docker-compose.yaml) and the
# container's actual mount set cannot drift apart -- which is what makes
# running_config_matches()'s comparison of it meaningful.
AI_SANDBOX_CLAUDE_CREDENTIALS=false
if [ "${CLEAN_SLATE:-false}" != "true" ]; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.mirror-claude.yaml"
  if [ -n "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-}" ] \
     && [ -f "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE}" ] \
     && [ -s "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE}" ]; then
    COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.claude-credentials.yaml"
    AI_SANDBOX_CLAUDE_CREDENTIALS=true
  fi
elif [ -n "${AI_SANDBOX_CREDENTIALS_JSON_B64:-}" ]; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.claude-auth.yaml"
fi
export AI_SANDBOX_CLAUDE_CREDENTIALS

# ~/playground overlay is mode-independent (the base compose file's RW bind
# of ~/playground that it replaces is itself unconditional on mode today),
# unlike the ~/.config overlay below which only applies in mirror mode.
# Compute a single "either overlay active" predicate so the shared
# privileges fragment (docker-compose.overlay-privileges.yaml) is included
# at most once regardless of which overlay(s) are active -- duplicate
# security_opt entries across merged compose files is a hard `docker compose
# config` validation error (see that fragment's header comment). Critical:
# because the caps moved out of isolate-config.yaml into the shared
# fragment, the fragment must be included wherever isolate-config.yaml is,
# or default config isolation loses CAP_SYS_ADMIN and breaks.
_config_isolation_active=false
if [ "${EFFECTIVE_MODE}" = "mirror" ] && [ "$NO_ISOLATE_CONFIG" != "true" ]; then
  _config_isolation_active=true
fi
if [ "$_config_isolation_active" = "true" ] || [ "${STATIC_PLAYGROUND:-false}" = "true" ]; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.overlay-privileges.yaml"
fi

# Host-identity / config overlays only apply in mirror mode. static mode is
# self-contained: no ~/.config overlay is applied (see decisions in task report
# for the V1 scope of static-mode mount suppression).
if [ "${EFFECTIVE_MODE}" = "mirror" ]; then
  # ~/.config handling: either overlay (default, isolates container writes) or
  # passthrough. Kept as separate overlay files so the base compose doesn't
  # have to know about either form and the active choice is obvious from
  # `docker compose config`.
  if [ "$NO_ISOLATE_CONFIG" = "true" ]; then
    COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.shared-config.yaml"
  else
    COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.isolate-config.yaml"
  fi
fi

# ~/playground overlay: unlike ~/.config isolation, applies regardless of
# EFFECTIVE_MODE -- the base playground bind mount it replaces
# (docker-compose.yaml) is unconditional on mode today, so the flag
# replacing it must be too. Compose replaces same-target volume entries
# (last -f file wins), and COMPOSE_FILES always starts with the base
# docker-compose.yaml, so this file's `:ro` override at the same target
# wins regardless of where in the remaining assembly it's added.
if [ "${STATIC_PLAYGROUND:-false}" = "true" ]; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.static-playground.yaml"
fi

COMPOSE_FILES="${COMPOSE_FILES} -f ${GENERATED_COMPOSE}"

if [ "${EFFECTIVE_PROXY}" = "true" ]; then
  COMPOSE_FILES="${COMPOSE_FILES} -f ${PROJECT_ROOT}/docker/docker-compose.proxy.yaml"
fi

# Compose project name scopes all containers to this sandbox instance.
COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"
export COMPOSE_PROJECT

# --- Phase: XQuartz setup (macOS, chromium capability, start/enter only) ---
if { [ "${CMD}" = "start" ] || [ "${CMD}" = "enter" ]; } && [ "$(uname)" = "Darwin" ] && profile_has_capability chromium; then
    ensure_xquartz
fi

# --- Phase: export host-derived env vars consumed by docker compose ---
export HOST_USER=${USER}
export START_DIR="${PWD}"
HOST_ARCH=$(uname -m)
export HOST_ARCH
export HOST_HOME=${HOME}
HOST_TZ=$(date +%Z)
export HOST_TZ
HOST_UID=$(id -u)
export HOST_UID
HOST_GID=$(id -g)
export HOST_GID
GIT_USER_NAME="$(git config --global user.name || true)"
export GIT_USER_NAME
GIT_USER_EMAIL="$(git config --global user.email || true)"
export GIT_USER_EMAIL
export DOCKER_DEFAULT_PLATFORM=linux/${HOST_ARCH}
export TOOL_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox"
mkdir -p "${TOOL_CACHE_DIR}"

# select_ssh_render_source() (src/utils.sh) selects and exports
# AI_SANDBOX_SSH_AUTH_SOCK_HOST, the host path docker/docker-compose.yaml
# renders into both the ai.sandbox.ssh-auth-sock-host label and the SSH bind
# source -- see plan/notes/resolved-design.md, "SSH render source selection
# (phase 2)". Must run before every `docker compose` invocation below that
# could render the compose file: the start/enter arm's `up -d`, fix-ssh's
# `up -d --force-recreate`, do_create()'s `up -d`, and the catch-all
# passthrough at the bottom of this dispatch (e.g. a bare `up`). It can fail
# closed (stopped container, both the recorded and live sockets dead, CMD is
# start/enter) before any container mutation, so its own failure aborts the
# launcher here rather than being allowed to silently render a dead path.
select_ssh_render_source || exit 1

# host-access capability: enumerate currently-LISTENing TCP ports on the host
# so docker/init-firewall.sh's host-access case can allow-list them via
# host.docker.internal (see plan/phase-02-network-capabilities/003-*.md).
# Only computed when the capability is active, to avoid the lsof cost on
# every invocation. Only this host-side *enumeration* step is macOS-specific
# (lsof) -- documented Linux gap; the Linux equivalent would be `ss -ltnp` or
# similar, not implemented in V1, consistent with this project's macOS-first
# stance. host.docker.internal *resolution* itself is not macOS-exclusive
# (Docker Engine 20.10+ on Linux also supports the host-gateway extra_hosts
# value already present in docker-compose.yaml).
if profile_has_capability host-access; then
  if command -v lsof >/dev/null 2>&1; then
    # `lsof` exits 1 (not just on a real error, but also on the legitimate
    # "no matching processes" case -- e.g. a host with zero currently-
    # LISTENing TCP sockets) -- `|| true` on lsof's own invocation keeps that
    # from tripping `pipefail`/`set -e` and aborting the whole launcher; the
    # awk/sed/sort/tr stages downstream handle empty input fine, correctly
    # producing an empty AI_SANDBOX_HOST_LISTEN_PORTS.
    AI_SANDBOX_HOST_LISTEN_PORTS=$( (lsof -iTCP -sTCP:LISTEN -n -P 2>/dev/null || true) \
      | awk 'NR>1 {print $9}' | sed -E 's/.*:([0-9]+)$/\1/' | sort -un | tr '\n' ' ')
  else
    # lsof missing (e.g. a non-macOS host, or a broken PATH) -- degrade to no
    # host ports allow-listed rather than letting a missing-binary error
    # under `set -euo pipefail` abort the entire launcher. See the Linux-gap
    # comment above: this capability's enumeration step is macOS-only by
    # design, so an absent lsof is expected outside macOS, not a hard error.
    echo "ai-sandbox: lsof not found; host-access capability will not allow-list any host ports (host-side port enumeration is macOS-only in V1)" >&2
    AI_SANDBOX_HOST_LISTEN_PORTS=""
  fi
else
  AI_SANDBOX_HOST_LISTEN_PORTS=""
fi
export AI_SANDBOX_HOST_LISTEN_PORTS

# --- Phase: tool-version resolution + downloads (build-related commands) ---
if [ "${CMD}" = "enter" ] || [ "${CMD}" = "start" ] || [ "${CMD}" = "up" ] || [ "${CMD}" = "build" ] || [ "${CMD}" = "create" ]; then
    resolve_and_download_tools
fi

# --- Phase: resolve AI_SANDBOX_GITHUB_CIDRS (host-side; task
# phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md) ---
# Only for commands that bring the firewall-init sidecar up -- Requirement 3:
# resolve_github_cidrs() (src/github-ranges.sh), which may make a short-timeout
# network call on a cache miss, is otherwise skipped entirely, so
# detail/stop/delete/clean/user-exec/root-exec/attach/build/ls never pay for
# it. fix-ssh always force-recreates both containers via `docker compose up
# -d --force-recreate` whenever it gets past its own ssh_preflight() gate
# (see fix_ssh(), src/utils.sh) -- that gate runs later, well after this
# phase, so fix-ssh is included here unconditionally rather than trying to
# predict its outcome this early.
#
# Exported unconditionally (even when empty) immediately below, before any
# docker compose invocation below this point, and consumed ONLY by the
# firewall-init service's environment: block in docker/docker-compose.yaml --
# never by the ai-sandbox service, which would otherwise change that
# service's Compose config-hash on every list change and silently recreate
# the user's container (the 9bYu bug class; task 001's landed contract, see
# plan/notes/github-egress-design.md). For the same reason, this is
# deliberately never added to running_config_matches() (src/utils.sh) or to
# any ai-sandbox-service label.
if [ "${CMD}" = "create" ] || [ "${CMD}" = "start" ] || [ "${CMD}" = "enter" ] \
    || [ "${CMD}" = "up" ] || [ "${CMD}" = "fix-ssh" ]; then
    AI_SANDBOX_GITHUB_CIDRS="$(resolve_github_cidrs)"
else
    AI_SANDBOX_GITHUB_CIDRS=""
fi
export AI_SANDBOX_GITHUB_CIDRS

# --- Phase: command dispatch ---

# For create: provision a new named sandbox instance and exit.
if [ "${CMD}" == "create" ]; then
    do_create || exit $?
    exit 0
fi

if [ "${CMD}" == "start" ] || [ "${CMD}" == "enter" ]; then
    # Order matters (phase-03/002; plan/notes/resolved-design.md, "Consent
    # gate (phase 3)"):
    #   1. ensure_image, 2. cleanup_stale_container, 3. evaluate the drift
    #   predicate and the container state once, 4. the consent gate (which
    #   also adopts the live SSH socket on a confirmed recreate), 5. the
    #   handshake reset, 6. `up -d` in the gate's mode, plus the mounts-state
    #   write on the plain/recreate branches only, 7. readiness wait, stale-SSH
    #   warning, shell.
    #
    # The gate must follow ensure_image: container_config_drifted() compares
    # the container's .Image against the post-ensure_image image ID of
    # AI_SANDBOX_IMAGE_TAG -- a rebuild is itself a recreate trigger that
    # `up -d` would act on, so gating before it would let that recreate
    # through unprompted. It must follow cleanup_stale_container so a
    # dead/created leftover is gone (and reads as "no container", never
    # prompted) before the state is sampled. The drift predicate covers every
    # input Compose itself recreates on (whole-service config-hash and image
    # ID), not just the hand-maintained label subset the old running-only
    # gate compared, and applies to stopped containers too, which previously
    # recreated silently.
    ensure_image
    cleanup_stale_container
    start_drift_rc=0
    container_config_drifted || start_drift_rc=$?
    start_running=false
    # Passes cleanup_stale_container()'s own already-fetched status back in
    # (src/utils.sh) rather than letting is_container_running() make a third
    # `docker inspect` for the same `.State.Status` field that function just
    # read (container_config_drifted() above already makes the second, for
    # .Image + the compose-hash label).
    if is_container_running "${CLEANUP_STALE_CONTAINER_STATUS}"; then
        start_running=true
    fi
    # Sets START_UP_MODE (plain | recreate | keep); returns 1 on an abort
    # (running + declined, or stopped + declined with a dead recorded SSH
    # socket), leaving the container untouched. See its header comment,
    # src/utils.sh.
    start_consent_gate "${start_running}" "${start_drift_rc}" || exit 1
    # reset_firewall_handshake() clears any previous lifecycle's leftover
    # handshake-protocol files from the firewall-handshake volume before this
    # (re)start -- the primary fix for followup 2ST6 (see
    # reset_firewall_handshake()'s own header comment, src/utils.sh, and
    # plan/notes/root-cause-analysis.md): the volume persists across
    # stop/start, so a leftover expected-token would otherwise be read by
    # firewall-init's existence-only wait loop before this boot's own
    # 03-init-firewall overwrites it, causing a spurious handshake timeout on
    # every restart. Must run BEFORE `up -d` -- clearing after would not
    # remove the window. It also runs on the declined-stopped (`keep`)
    # branch, since `ai-sandbox` genuinely restarts there too.
    #
    # Guarded by should_reset_firewall_handshake() (src/utils.sh,
    # phase-01/002 review of task 001), fed the state and drift result
    # sampled above rather than re-running the predicate: when this
    # invocation's `up -d` below is a no-op against an already-running,
    # non-drifted instance (the common plain `enter` case), `ai-sandbox`
    # itself never restarts and so never regenerates expected-token, but
    # `up -d` still unconditionally restarts the `firewall-init` sidecar --
    # clearing the token first would turn that previously-harmless
    # idempotent path into a guaranteed spurious firewall-init failure. See
    # that function's header comment for the full analysis.
    if should_reset_firewall_handshake "${start_running}" "${start_drift_rc}"; then
        reset_firewall_handshake
    fi
    # `up -d --remove-orphans` (plain/recreate) or `up -d --no-recreate
    # --remove-orphans` plus a not-applied notice (keep). --remove-orphans
    # (followup iLwl) keeps a dropped sidecar-bearing capability (e.g. the
    # docker-socket-proxy after an explicit `start --profile <non-docker>`)
    # from being leaked as an orphan. Persists the applied mount state
    # (followup fism) only when this `up -d` actually applied it -- not on
    # the keep branch, where the container kept its creation-time binds. See
    # start_compose_up()'s header comment, src/utils.sh. Called as a plain
    # statement so `set -e` aborts on a failed `up -d`.
    start_compose_up "${START_UP_MODE}"
    # wait_for_container_ready() (followup fFSX): block here until this
    # boot's cont-init.d chain (firewall handshake, ~/.config overlay,
    # credentials, plugin setup) has actually finished, before warning about
    # a stale SSH mount or attaching a shell -- rather than returning, or
    # entering, the instant `up -d` does. Returns almost immediately for the
    # common idempotent case (already running, already complete); surfaces a
    # firewall-halt or a timeout as a loud, nonzero exit instead of letting
    # `start`/`enter` report success while the boot is still initializing or
    # has already halted (see src/utils.sh's header comment on the
    # function).
    wait_for_container_ready || exit "${AI_SANDBOX_EXIT_NOT_READY}"
    warn_if_ssh_mount_stale

    run_enter_shell_if_requested
elif [ "${CMD}" == "attach" ]; then
    warn_if_ssh_mount_stale
    start_shell
elif [ "${CMD}" == "fix-ssh" ]; then
    fix_ssh || exit $?
elif [ "${CMD}" == "build" ]; then
    do_build
elif is_forwarding_verb "${CMD}"; then
    # Compose exec targets the service name (ai-sandbox), not the container
    # name. is_forwarding_verb()/FORWARDING_VERBS (src/options.sh) are the
    # single source of truth for which CMD values land in this arm; user-exec
    # execs as the mirrored host user, root-exec as root -- both consult the
    # same table rather than re-testing the verb names as two separate `elif`
    # conditions.
    if [ "${CMD}" == "user-exec" ]; then
        _forward_exec_user="${HOST_USER}"
    else
        _forward_exec_user="root"
    fi
    # forward_exec() (src/utils.sh) owns the whole exec transport for these two
    # verbs: TERM forwarding, the pid-recording shim, the INT/TERM/HUP/QUIT
    # traps that deliver a host-side signal into the container, the wait loop
    # that propagates the forwarded command's real exit status, and the
    # pre-shim-image fallback to a plain `docker compose exec`.
    forward_exec "${_forward_exec_user}" "${ARGS[@]+"${ARGS[@]}"}"
elif [ "${CMD}" == "detail" ]; then
    do_status || exit $?
elif [ "${CMD}" == "stop" ]; then
    if is_container_running; then
        confirm_stop_running "stop the running sandbox" || exit 1
    fi
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} stop
    # Nothing is removed here, deliberately -- not the per-instance credential
    # artifact and not the host mount point. `stop` preserves the container,
    # and the same container is started again through the same nested bind, so
    # both the bind source and the mount point have to still exist. Teardown
    # of either belongs to delete/clean below (remove_claude_credentials_state,
    # src/claude-credentials.sh).
    qecho "Sandbox '${SANDBOX_NAME}' stopped (container preserved)."

elif [ "${CMD}" == "delete" ]; then
    if is_container_running; then
        confirm_stop_running "stop and delete the running sandbox" || exit 1
    fi
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} down
    # Targeted cleanup of the per-instance named volumes, rather than a
    # blanket `down -v`, so this stays precise about what gets discarded
    # (followup K4K8): a blanket `-v` is fine in principle since every named
    # volume here is instance-scoped (COMPOSE_PROJECT-prefixed, never shared
    # across instances), but explicit `volume rm` calls keep the two volumes'
    # differing lifetimes/conditions self-documenting at the call site rather
    # than folded into compose's own (unconditional, unlisted) teardown.
    # firewall-handshake (docker/docker-compose.yaml) always exists -- it is
    # declared in the base compose file, not gated behind an overlay -- so it
    # is removed unconditionally here; previously this volume was never
    # removed by delete/clean at all, leaking one per deleted instance.
    # Both stdout and stderr are suppressed here (task
    # phase-01-github-cidr-hardening/005): on success, `docker volume rm`
    # prints the removed volume's name to stdout, not just stderr, and that
    # name was leaking into this command's own semantic output (observed as
    # followup olny -- see docker_proxy_dropped_profile_spec.sh).
    docker volume rm "${COMPOSE_PROJECT}_firewall-handshake" >/dev/null 2>&1 || true
    # playground-overlay (docker/docker-compose.static-playground.yaml) only
    # exists when the (restored -- delete triggers restore_saved_config())
    # STATIC_PLAYGROUND value is true. This discards any unsynced
    # container-side playground edits by design, matching plain
    # `docker compose down` expectations.
    if [ "${STATIC_PLAYGROUND:-false}" = "true" ]; then
        docker volume rm "${COMPOSE_PROJECT}_playground-overlay" >/dev/null 2>&1 || true
    fi
    # Mirror-mode credential state (phase-08), in the same targeted, explicit
    # style as the volume removals above: this instance's credential artifact
    # and its mount-point marker always, plus the shared host mount point
    # ~/.claude/.credentials.json only when the marker says ai-sandbox created
    # it, it is still empty, and no other running instance is bound over it.
    # Runs AFTER `compose down` so nothing is unlinked out from under a live
    # container, and it is best-effort throughout -- a failed cleanup never
    # fails a delete. See src/claude-credentials.sh's teardown header for the
    # full gate list and the cross-instance reasoning.
    remove_claude_credentials_state
    # Followup 5bp3(a): previously left behind on every delete, holding at
    # minimum a 141-byte docker-compose.generated.yaml that every consumer
    # ended up removing by hand. See remove_instance_cache_dir()'s own header
    # comment (src/utils.sh) for the anonymous-instance guard this relies on.
    remove_instance_cache_dir
    qecho "Sandbox '${SANDBOX_NAME}' deleted."

elif [ "${CMD}" == "clean" ]; then
    # `clean --all`: list + confirm (or refuse without a TTY) BEFORE anything,
    # including this instance's teardown, is removed.
    if [ "${CLEAN_ALL:-false}" = "true" ]; then
        confirm_clean_all_images || exit $?
    fi
    if is_container_running; then
        confirm_stop_running "stop and delete the running sandbox" || exit 1
    fi
    # Read the image this instance's container runs BEFORE `compose down`
    # removes the container; empty when the container does not exist.
    _clean_container_image="$(docker container inspect -f '{{.Config.Image}}' "$(sandbox_container_name)" 2>/dev/null || true)"
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} down
    # See the `delete` arm above for why these are targeted rather than
    # `down -v`, and for why stdout is suppressed alongside stderr here (task
    # phase-01-github-cidr-hardening/005: `docker volume rm`'s success output
    # is not "no output on success", it is "removed-name on stdout").
    docker volume rm "${COMPOSE_PROJECT}_firewall-handshake" >/dev/null 2>&1 || true
    if [ "${STATIC_PLAYGROUND:-false}" = "true" ]; then
        docker volume rm "${COMPOSE_PROJECT}_playground-overlay" >/dev/null 2>&1 || true
    fi
    # Remove the container by its explicit name in case compose down left it.
    # `docker rm -f` has the same success-prints-the-name-to-stdout behavior
    # as `docker volume rm` above, so it gets the same stdout+stderr
    # suppression (task phase-01-github-cidr-hardening/005).
    docker rm -f "$(sandbox_container_name)" >/dev/null 2>&1 || true
    # See the `delete` arm above. Placed after the explicit `docker rm -f` so
    # this instance's own container is definitely gone before the
    # cross-instance "is anyone else still bound over the shared mount point"
    # check runs. That check excludes this instance by container name anyway,
    # so the ordering is belt-and-braces rather than load-bearing -- but the
    # cheapest correct order is the one where the question cannot even come up.
    remove_claude_credentials_state
    # See the `delete` arm above for the followup 5bp3(a) rationale.
    remove_instance_cache_dir
    if [ "${CLEAN_ALL:-false}" = "true" ]; then
        # shellcheck disable=SC2086 # tags contain no whitespace; intentional word-splitting of the confirmed list
        do_clean_images ${CLEAN_ALL_IMAGES:-}
    else
        do_clean_instance_images "${_clean_container_image}" "${AI_SANDBOX_IMAGE_TAG}"
    fi
else
    # Unrecognized verb -- forwards to `docker compose <word>` untouched.
    # Not a FORWARDING_VERBS member itself (that table only names
    # user-exec/root-exec, the two verbs needing the special exec handling
    # above); this fall-through is the third leg of the forwarding-verb set
    # this dispatch chain implements (see
    # plan/phase-05-exec-argv-passthrough/001-centralize-forwarding-verb-table.md)
    # -- it structurally covers every CMD value none of the arms above name,
    # which is_forwarding_verb() has no fixed member list to enumerate.
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} "${CMD}" "${ARGS[@]+"${ARGS[@]}"}"
    # A bare `ai-sandbox <name> up [-d]` reaches this catch-all too (it names
    # no dedicated arm above) and can itself apply this invocation's mount
    # set. Persist the mount state THIS command just applied (followup
    # fism) -- reached only on success (set -euo pipefail). No other verb
    # this catch-all forwards (down/stop/logs/ps/...) creates or recreates
    # the container, so nothing else here needs the same treatment. See
    # _vo_write_mounts_state()'s own comment (src/volume-override.sh) for why
    # this is not folded into generate_volume_override() itself.
    if [ "${CMD}" = "up" ] && [ -n "${MOUNTS_STATE_FILE:-}" ]; then
        _vo_write_mounts_state "${MOUNTS_STATE_FILE}"
    fi
fi
