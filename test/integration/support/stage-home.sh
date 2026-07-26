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
#   - .claude/ -- pre-created for the same auto-create/root-ownership
#     reason: mirror mode (the default identity mode) bind-mounts
#     ${HOST_HOME}/.claude (docker/docker-compose.mirror-claude.yaml).
#
# Deliberately NOT staged: .claude-mem or any other live, mutable
# plugin-worker state. Cloning that state into the fixture would make the
# mount-aware --test-check pass while reintroducing the exact collision it
# exists to prevent.

set -euo pipefail

_tmpdir="${TMPDIR:-/tmp}"
STAGED_HOME="${_tmpdir%/}/ai-sandbox-test-home"

mkdir -p "${STAGED_HOME}/playground"
mkdir -p "${STAGED_HOME}/.claude"

if [ ! -f "${STAGED_HOME}/.claude.json" ]; then
  printf '{}' >"${STAGED_HOME}/.claude.json"
fi

printf '%s\n' "${STAGED_HOME}"
