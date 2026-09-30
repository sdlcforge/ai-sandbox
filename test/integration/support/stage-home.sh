#!/usr/bin/env bash
# shellcheck shell=bash
#
# stage-home.sh -- Build (or reuse) the isolated HOME-staging fixture that
# `make test.integration` points $HOME at instead of the invoking user's
# real $HOME.
#
# Why: ai-sandbox mirrors host identity state (~/.claude, ~/.claude.json,
# ~/playground, ~/.config) from whatever $HOME the invocation sees. Running
# the integration suite against the real, live $HOME would mount the
# developer's actual, mutable plugin-worker state (in particular
# ~/.claude-mem) into the test container -- exactly the collision hazard the
# mount-aware `--test-check` (phase-01 task 003) exists to prevent. This
# script builds a pristine, isolated directory tree instead and prints its
# absolute path so callers can do:
#
#   HOME="$(test/integration/support/stage-home.sh)" ./bin/ai-sandbox.sh ...
#
# Fixture path: fixed and well-known
# (${TMPDIR:-/tmp}/ai-sandbox-test-home), not freshly generated per
# invocation. This is deliberate: phase-01 task 001
# (src/utils.sh:profile_image_suffix()) keys the built Docker image's tag off
# a short digest of the effective $HOME, so a fresh path on every invocation
# would force a full image rebuild on every single `make test.integration`
# run, defeating the per-variant image cache. A fixed path keeps the image
# tag -- and therefore the build cache -- stable across repeated runs.
#
# Known limitation: this fixed path is NOT concurrency-safe against two
# *simultaneous* staged-HOME runs -- both would target the same fixture
# directory and therefore the same image tag. Full concurrent-run isolation
# is deferred to phase 2/3's broader resource-namespacing work; this script
# only needs to be safe for a single staged-HOME run at a time, per phase 1's
# scope.
#
# Contract: prints the fixture's absolute path to stdout and nothing else
# (diagnostics, if any, go to stderr). Idempotent -- safe to call repeatedly;
# only creates fixture content that is missing and leaves existing content
# (including a pre-existing .claude.json) untouched, so re-runs never
# accumulate or reset state.
#
# What's staged and why (see plan/notes/investigation-findings.md #2):
#   - .claude.json -- src/tool-versions.sh's resolve_and_download_tools()
#     unconditionally `cp`s this file for every {enter,start,up,build,create}
#     invocation, with no existence guard, under `set -euo pipefail`. A
#     minimal stub is sufficient: no current integration spec exercises real
#     `claude` auth-dependent behavior. This script never copies the real
#     host ~/.claude.json.
#   - playground/ -- docker/docker-compose.yaml unconditionally bind-mounts
#     ${HOST_HOME}/playground; the host-side directory must exist before
#     `docker compose up` or Docker will auto-create it root-owned, causing
#     permission friction for the non-root container user.
#   - playground/ai-sandbox/README.md -- a minimal, static, purpose-built
#     stub (same philosophy as the .claude.json stub above: not a real git
#     checkout, not anything dynamic/host-dependent), added so
#     test/integration/static_playground_spec.sh's "read-through with no
#     upfront copy" example has something deterministic to compare. That
#     example reads the exact same path
#     ($HOME/playground/ai-sandbox/README.md) on both the host side (this
#     staged HOME) and, through the container's playground-overlay
#     read-through, the container side -- so any fixed, non-empty content
#     genuinely exercises the read-through behavior; the specific text
#     doesn't matter beyond being deterministic and clearly synthetic (not
#     mistakable for the real project README). Create-if-missing, like
#     .claude.json -- this is static fixture content a caller has no reason
#     to customize per-run, so there's nothing to keep "in sync" the way the
#     derived .docker/ context metadata below is.
#   - .claude/ -- pre-created for the same auto-create/root-ownership
#     reason: mirror mode (the default identity mode) bind-mounts
#     ${HOST_HOME}/.claude (docker/docker-compose.mirror-claude.yaml).
#   - .docker/config.json + .docker/contexts/meta/<hash>/meta.json --
#     discovered during phase-01 task 004's live-session validation: the
#     `docker` CLI itself (not just ai-sandbox) resolves which daemon socket
#     to talk to via ${HOME}/.docker/config.json's "currentContext" plus that
#     context's endpoint metadata. Neither file exists under a fresh staged
#     HOME, so on a host whose active docker context is not the built-in
#     "default" (e.g. Docker Desktop's "desktop-linux"), every `docker`
#     invocation under the staged HOME -- including ai-sandbox's own
#     `docker info` preflight -- silently falls back to the built-in
#     "default" context (unix:///var/run/docker.sock) and fails to connect,
#     independent of any HOME-mount-awareness logic. Mirrored (not copied
#     wholesale) from the invoking user's real ~/.docker: only the
#     currentContext name and the matching context's meta.json (socket
#     path/description). No credentials live in these files -- Docker
#     Desktop's credsStore keeps actual registry credentials in the OS
#     keychain, not in config.json -- so this carries no more risk than the
#     rest of this fixture. Nothing is staged when the host's active context
#     is already "default" (the CLI's built-in default already applies) or
#     when docker is unavailable -- and in that case any non-default
#     .docker/ content a prior run may have staged here is removed, so a
#     later reversion of the host's active context back to "default" doesn't
#     leave stale non-default state behind. Refreshed (overwritten) on every
#     run rather than create-if-missing, unlike .claude.json above -- this is
#     derived, read-only infrastructure state, not something a caller would
#     deliberately customize inside the fixture, so staying in sync with the
#     host's current context is more useful than preserving stale content.
#
# Deliberately NOT staged: .claude-mem or any other live, mutable
# plugin-worker state. Cloning that state into the fixture would make the
# mount-aware --test-check pass while reintroducing the exact collision it
# exists to prevent.

set -euo pipefail

_tmpdir="${TMPDIR:-/tmp}"
STAGED_HOME="${_tmpdir%/}/ai-sandbox-test-home"

# Guard the fixed, predictable path before any mkdir/write touches it: on a
# shared host with a world-writable temp dir, another user could pre-create a
# symlink (or their own directory) here and redirect the fixture -- which is
# later bind-mounted as the isolated $HOME -- into a location they control.
# Refuse if the path is a symlink, or exists but is not owned by the invoking
# user. Owner uid via `stat -c %u` (GNU) with a fallback to `stat -f %u`
# (BSD/macOS). Residual TOCTOU: the check and the later mkdir/writes are not
# atomic, so a racing attacker could still swap the path after the check; this
# guards against pre-planted paths only (see also the concurrency caveat).
if [ -L "${STAGED_HOME}" ]; then
  printf 'stage-home.sh: refusing to use %s: it is a symlink\n' "${STAGED_HOME}" >&2
  exit 1
fi
if [ -e "${STAGED_HOME}" ]; then
  _owner_uid="$(stat -c %u "${STAGED_HOME}" 2>/dev/null || stat -f %u "${STAGED_HOME}" 2>/dev/null || true)"
  if [ -z "${_owner_uid}" ] || [ "${_owner_uid}" != "$(id -u)" ]; then
    printf 'stage-home.sh: refusing to use %s: not owned by the invoking user (owner uid: %s)\n' \
      "${STAGED_HOME}" "${_owner_uid:-unknown}" >&2
    exit 1
  fi
fi

mkdir -p "${STAGED_HOME}/playground/ai-sandbox"
mkdir -p "${STAGED_HOME}/.claude"

if [ ! -f "${STAGED_HOME}/.claude.json" ]; then
  printf '{}' >"${STAGED_HOME}/.claude.json"
fi

if [ ! -f "${STAGED_HOME}/playground/ai-sandbox/README.md" ]; then
  cat >"${STAGED_HOME}/playground/ai-sandbox/README.md" <<'FIXTURE_README'
# ai-sandbox staged-HOME playground fixture

Synthetic, static stub content -- not a copy of the real project README --
staged here solely so static_playground_spec.sh's "read-through with no
upfront copy" example has deterministic content to read through the
playground overlay on both the host and container sides.
FIXTURE_README
fi

_docker_ctx=""
if command -v docker >/dev/null 2>&1; then
  _docker_ctx="$(docker context show 2>/dev/null || true)"
fi

if [ -n "${_docker_ctx}" ] && [ "${_docker_ctx}" != "default" ]; then
  mkdir -p "${STAGED_HOME}/.docker"
  printf '{\n  "currentContext": "%s"\n}\n' "${_docker_ctx}" \
    >"${STAGED_HOME}/.docker/config.json"
  _host_ctx_meta_dir="${HOME}/.docker/contexts/meta"
  if [ -d "${_host_ctx_meta_dir}" ]; then
    mkdir -p "${STAGED_HOME}/.docker/contexts/meta"
    # Copy only the meta.json whose top-level "Name" field matches the
    # host's current context -- not every configured context -- keyed by
    # docker's own content-hash directory names -- simplest way to
    # guarantee the fixture's directory name matches what `docker` looks
    # up, without recomputing docker's internal hash here.
    for _ctx_dir in "${_host_ctx_meta_dir}"/*/; do
      [ -d "${_ctx_dir}" ] || continue
      _ctx_name="$(basename "${_ctx_dir}")"
      if [ -f "${_ctx_dir}meta.json" ] \
        && [ "$(jq -r '.Name // empty' "${_ctx_dir}meta.json" 2>/dev/null)" = "${_docker_ctx}" ]; then
        mkdir -p "${STAGED_HOME}/.docker/contexts/meta/${_ctx_name}"
        cp "${_ctx_dir}meta.json" \
          "${STAGED_HOME}/.docker/contexts/meta/${_ctx_name}/meta.json"
      fi
    done
  fi
else
  # Host's active context is the built-in "default" (or docker is
  # unavailable/unreadable): clear any non-default .docker state a prior run
  # may have staged here, so the fixture's docker-context state reflects the
  # host's *current* context rather than a stale one from an earlier
  # invocation.
  rm -rf "${STAGED_HOME}/.docker"
fi

printf '%s\n' "${STAGED_HOME}"
