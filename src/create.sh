# shellcheck shell=bash
# shellcheck disable=SC2086 # we want word splitting for 'COMPOSE_FILES'

# Provision a new named sandbox instance.
#
# Called from index.sh after profile resolution and compose-file assembly have
# already run, so PROFILE_* env vars, AI_SANDBOX_IMAGE_TAG, and COMPOSE_FILES
# are available.
function do_create() {
    # --- 1. Validate sandbox name ---
    if [ -z "${SANDBOX_NAME}" ]; then
        echo "Error: sandbox name is required for 'create'" >&2
        return "${AI_SANDBOX_EXIT_USAGE}"
    fi
    if ! printf '%s' "${SANDBOX_NAME}" | grep -qE '^[a-zA-Z0-9_-]+$'; then
        echo "Error: sandbox name '${SANDBOX_NAME}' is invalid. Only alphanumeric characters, hyphens, and underscores are allowed." >&2
        return "${AI_SANDBOX_EXIT_USAGE}"
    fi
    if [ "${#SANDBOX_NAME}" -gt 40 ]; then
        echo "Error: sandbox name '${SANDBOX_NAME}' exceeds 40 characters." >&2
        return "${AI_SANDBOX_EXIT_USAGE}"
    fi

    # --- 2. Check for name collision ---
    # A create-collision check must reject a name colliding with any of: an
    # existing instance, an existing profile, or a reserved word -- regardless
    # of which noun (instances create / profiles create) is being used, since
    # a name can't be both an instance and a profile (see
    # plan/phase-02-profiles-resource/001-build-profiles-module.md
    # Requirements item 5). Reserved-word collisions are already rejected
    # upstream in src/options.sh's dispatch layer via check_reserved_name.
    if instance_exists "${SANDBOX_NAME}"; then
        echo "Error: sandbox '${SANDBOX_NAME}' already exists. Use 'ai-sandbox ${SANDBOX_NAME} start' to start it." >&2
        return 1
    fi
    if profile_exists "${SANDBOX_NAME}"; then
        echo "Error: '${SANDBOX_NAME}' already exists as a profile. Choose a different sandbox name." >&2
        return 1
    fi

    # --- 3. Ensure image is built and up-to-date ---
    # `|| return $?` is required here, not just style: do_create() is invoked
    # as `do_create || exit $?` in index.sh, and bash's documented `set -e`
    # exception for a compound command (a function call) used as the left
    # operand of `||` suppresses errexit for this entire function body. An
    # explicit check on each unguarded step is the only way a failure here
    # reliably aborts do_create() instead of silently falling through.
    ensure_image || return $?

    # reset_firewall_handshake() clears any previous lifecycle's leftover
    # handshake-protocol files from the firewall-handshake volume before this
    # `up -d` (followup 2ST6; see reset_firewall_handshake()'s own header
    # comment, src/utils.sh). Defensive here, not the primary bug: a genuine
    # `create` gets a fresh volume with nothing to clear (the helper's own
    # existence-guard makes this a no-op), but this mirrors the
    # --remove-orphans rationale below -- guarding against a volume left over
    # from an interrupted prior `create` attempt for the same name.
    reset_firewall_handshake

    # --- 4. Start the container with the full label set ---
    # --remove-orphans: SANDBOX_NAME just passed the name-collision checks
    # above (no existing instance/profile of this name), but the compose
    # project namespace itself (COMPOSE_PROJECT) isn't guaranteed pristine --
    # e.g. a prior `create` for this same name that failed or was interrupted
    # partway (before this step) can leave containers registered under this
    # project without matching entries in this invocation's COMPOSE_FILES
    # list. --remove-orphans makes this first `up -d` authoritative over the
    # whole project's container set from the start, so no leftover sidecar
    # (e.g. docker-socket-proxy) from an earlier attempt survives into the
    # freshly (re)created instance (same orphan-cleanup rationale as
    # src/index.sh's start/enter recreate path; followup iLwl).
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} up -d --remove-orphans || {
        local rc=$?
        echo "Error: failed to start sandbox '${SANDBOX_NAME}' (docker compose up -d failed)." >&2
        return "${rc}"
    }

    # Persist the mount state THIS `up -d` just applied (followup fism) --
    # only reached on success, so a failed create never leaves a mounts-state
    # file describing binds that were never actually applied. See
    # _vo_write_mounts_state()'s own comment (src/volume-override.sh) for why
    # this is not folded into generate_volume_override() itself. Recorded
    # before the readiness wait below: the mounts are already bound the
    # moment `up -d` returns, independent of whether the container's own
    # cont-init.d chain goes on to succeed or halt.
    # `${MOUNTS_STATE_FILE:-}`-gated (nounset-safe): a unit test calling
    # do_create() directly, bypassing src/index.sh's own assembly of that
    # path, leaves this as a harmless no-op rather than an unbound-variable
    # abort or a write to an empty path.
    [ -n "${MOUNTS_STATE_FILE:-}" ] && _vo_write_mounts_state "${MOUNTS_STATE_FILE}"

    # --- 4b. Wait for this boot's cont-init.d chain to finish ---
    # wait_for_container_ready() (followup fFSX, src/utils.sh): a fresh
    # `create` always starts a brand-new container, so this never returns
    # "almost immediately" the way an idempotent start/enter can -- it
    # blocks for the real firewall handshake plus init chain. Must run
    # before both start_shell() (step 6) and the "created and started"
    # success message (step 7), so neither happens while the container is
    # still initializing or after it has already halted on a firewall
    # failure.
    wait_for_container_ready || return "${AI_SANDBOX_EXIT_NOT_READY}"

    # --- 5. Warn if SSH mount is stale ---
    warn_if_ssh_mount_stale

    # --- 6. Optionally enter an interactive shell ---
    if [ "${ENTER_AFTER_CREATE}" = "true" ]; then
        start_shell
    fi

    # --- 7. Confirm success ---
    qecho "Sandbox '${SANDBOX_NAME}' created and started."
}
