# shellcheck shell=bash
#
# unique-instance-name.sh -- Derive a sandbox instance name that is unique
# for the current integration-test *run*, not just for the current spec
# file.
#
# Why: the existing named-instance precedent (named_instance_enter_spec.sh's
# "enter-test", clean_container_spec.sh's "credtest", the
# docker_proxy_*_spec.sh files' "docker-td-*" names) is unique per spec
# file -- fine for one suite running alone, but every one of those names is
# still a fixed literal. Two *concurrent* `make test.integration`
# invocations (two worktrees, or a live session running the suite alongside
# itself) still collide on the exact same literal name and fight over the
# same `docker compose -p ai-sandbox-<name>` project. unique_instance_name()
# generalizes the precedent so a name is unique across concurrent runs too.
#
# Sourced (not executed) into every integration spec via test/spec_helper.sh
# -- see that file's existing container_exec() for the same pattern.
#
# Uniqueness derivation: "<label>-$$-<counter>", where $$ is this
# shellspec process's own PID (distinct across concurrent `make
# test.integration` invocations) and <counter> is a per-run monotonic
# counter that distinguishes repeated calls with the same label within one
# run -- e.g. docker_proxy_teardown_spec.sh's four named instances.
#
# The counter lives in a small state file
# (${TMPDIR:-/tmp}/ai-sandbox-unique-instance-name.$$.count), not a plain
# bash variable, because of how callers are expected to use this function:
# the usage example below captures the echoed name with command
# substitution ("$(unique_instance_name ...)"), and bash always runs command
# substitution in a forked subshell. A plain variable incremented inside
# that subshell would be discarded the instant the subshell exits -- two
# separate "$(unique_instance_name docker-td-delete)" calls in the very same
# spec file would each start the counter over and collide. Routing the
# counter through a file sidesteps that: every call, however it's invoked,
# reads and advances the same on-disk count. $$ (rather than $BASHPID, which
# needs bash >= 4 and isn't available under macOS's default bash 3.2) is the
# right key for the state-file name precisely because bash caches $$ at
# shell startup and never updates it inside a forked subshell -- so every
# call within one shellspec process, subshelled or not, resolves to the same
# file. The file is reset once per run at *source* time (this script's own
# top level, which runs unforked in the sourcing shell) rather than inside
# the function, so a stale leftover file from an earlier process that
# happened to reuse this same PID never leaks a nonzero starting count into
# a fresh run.
#
# Known limitation: the tiny per-PID count file is never explicitly deleted
# (there is no safe, non-disruptive point in a sourced-into-every-spec
# helper to hook an EXIT trap without risking interference with shellspec's
# own or another spec's traps); it is small, gets reset whenever its PID is
# reused, and lives under $TMPDIR, which is routinely cleared.
#
# Naming constraints enforced (both required because the result is passed
# straight to `./bin/ai-sandbox.sh instances create <name> ...`):
#   - src/options.sh's validate_sandbox_name(): the result must match
#     ^[a-z0-9][a-z0-9_-]*$ -- lowercase letters/digits/hyphens/underscores
#     only, starting with a lowercase letter or digit. <label> is checked
#     against this same pattern up front; an invalid label (e.g. one
#     containing an uppercase letter) is a caller bug, so it is surfaced
#     (nonzero exit, message on stderr, nothing on stdout) rather than
#     silently rewritten.
#   - src/create.sh's do_create(): the result's total length must not
#     exceed 40 characters. The uniqueness suffix ("-$$-<counter>") is
#     never truncated -- truncating it would reintroduce the exact
#     collision this helper exists to prevent -- so the *label* is
#     truncated from the right to whatever budget remains after reserving
#     room for the suffix.
#
# Usage:
#   local name
#   name="$(unique_instance_name docker-td-delete)" || return 1
#   ./bin/ai-sandbox.sh instances create "${name}" --mode static --quiet

_UNIQUE_INSTANCE_NAME_COUNTER_FILE="${TMPDIR:-/tmp}/ai-sandbox-unique-instance-name.$$.count"
: >"${_UNIQUE_INSTANCE_NAME_COUNTER_FILE}"

unique_instance_name() {
  local label="$1"

  if [[ ! "${label}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "unique_instance_name: label '${label}' is invalid -- must start with a lowercase letter or digit and contain only lowercase letters, digits, hyphens, and underscores" >&2
    return 1
  fi

  local prev_counter counter
  prev_counter="$(cat "${_UNIQUE_INSTANCE_NAME_COUNTER_FILE}" 2>/dev/null)"
  counter=$(( ${prev_counter:-0} + 1 ))
  echo "${counter}" >"${_UNIQUE_INSTANCE_NAME_COUNTER_FILE}"

  local suffix="-$$-${counter}"
  local max_len=40
  local label_budget=$(( max_len - ${#suffix} ))
  if [ "${label_budget}" -lt 1 ]; then
    echo "unique_instance_name: uniqueness suffix '${suffix}' alone is ${#suffix} characters, leaving no room for a label within the ${max_len}-character limit" >&2
    return 1
  fi

  printf '%s%s\n' "${label:0:label_budget}" "${suffix}"
}
