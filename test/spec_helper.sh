# shellcheck shell=bash

spec_helper_configure() {
  # Set __SOURCED__ so Include'd scripts (test/unit/ai_sandbox_spec.sh,
  # test/integration/lan_access_spec.sh) don't execute their top-level code
  # when sourced into this same shellspec process via `Include`. Deliberately
  # NOT exported: this process also shells out to the real CLI directly
  # (e.g. `./bin/ai-sandbox.sh instances create/delete/user-exec` from a
  # spec's hooks/examples) as a genuine child process, and an exported
  # __SOURCED__=1 would leak into that child's environment too, tripping its
  # own `${__SOURCED__:+return}` guard (src/index.sh) and short-circuiting
  # the real CLI before it does anything -- observed as "return: can only
  # `return' from a function or sourced script" on stderr and a silent no-op
  # exit. A plain (non-exported) shell variable stays visible to `Include`'s
  # `source`, which runs in this same process, but is not inherited by a
  # separately exec'd subprocess.
  __SOURCED__=1
}

# unique_instance_name() -- see test/integration/support/unique-instance-name.sh
# for the full doc comment. Sourced here (rather than left to each spec's own
# Include) so every spec, unit and integration alike, gets it for free.
# shellcheck disable=SC1091 # path is dynamic (SHELLSPEC_PROJECT_ROOT); file
# is checked directly by the same `make lint` shellcheck invocation
source "${SHELLSPEC_PROJECT_ROOT}/test/integration/support/unique-instance-name.sh"

# Helper to run commands inside the ai-sandbox container
container_exec() {
  docker exec ai-sandbox "$@"
}

# --- Anonymous-instance test lock -----------------------------------------
#
# container_boot_spec.sh and lifecycle_spec.sh deliberately exercise the
# anonymous/default sandbox instance (empty SANDBOX_NAME) -- see each file's
# own header comment for why they don't adopt unique_instance_name() (above)
# like the rest of the integration suite. sandbox_container_name()
# (src/utils.sh) and COMPOSE_PROJECT (src/index.sh) both resolve to the same
# literal "ai-sandbox-" for any invocation with no name given, so the
# anonymous instance is a genuine process-wide singleton: two concurrent
# `make test.integration` invocations both exercising these two files at the
# same time would collide on that one container/compose project regardless
# of any naming scheme, because the whole point of these two files is to
# exercise that exact, unparameterized path.
#
# acquire_anonymous_instance_lock()/release_anonymous_instance_lock() are a
# small, portable mutex those two files' BeforeAll/AfterAll hooks use to
# serialize their access to the anonymous instance across concurrent runs,
# rather than renaming it away (which would defeat what those tests exist to
# check). `mkdir` is the lock primitive because it's atomic on every POSIX
# filesystem and needs no extra tooling (no `flock`, which isn't reliably
# available on macOS) -- portable to the macOS host bash 3.2 this project
# targets (CLAUDE.md).
#
# Lock directory: a fixed, well-known path so every concurrent shellspec
# process contends on the same lock, mirroring stage-home.sh's fixed-fixture-
# path rationale.
#
# Timeout: 180s, polled once per second. One full pass through either file's
# anonymous-instance exercise (clean -> start -> boot-wait (up to 45s) ->
# stop/clean) comfortably finishes in well under a minute in normal
# conditions; 180s gives generous headroom for a slow CI host or a second
# concurrent run queued ahead of this one, while still bounding the wait so
# a lock left behind by a crashed prior run produces a clear, diagnosable
# timeout error instead of hanging the suite forever. Matches the
# bounded-poll style of firewall_fail_closed_spec.sh's wait_until_stopped().
_ANONYMOUS_INSTANCE_LOCK_DIR="${TMPDIR:-/tmp}/ai-sandbox-test-anonymous-instance.lock"
_ANONYMOUS_INSTANCE_LOCK_TIMEOUT_SECS=180
# Tracks whether *this* shellspec process actually holds the lock, so
# release_anonymous_instance_lock() never rmdir's a lock directory owned by
# some other, still-running concurrent process (e.g. after this process's
# own acquire attempt timed out without ever acquiring it).
_ANONYMOUS_INSTANCE_LOCK_HELD=0

acquire_anonymous_instance_lock() {
  local elapsed=0
  while ! mkdir "${_ANONYMOUS_INSTANCE_LOCK_DIR}" 2>/dev/null; do
    if [ "${elapsed}" -ge "${_ANONYMOUS_INSTANCE_LOCK_TIMEOUT_SECS}" ]; then
      echo "acquire_anonymous_instance_lock: timed out after ${_ANONYMOUS_INSTANCE_LOCK_TIMEOUT_SECS}s waiting for ${_ANONYMOUS_INSTANCE_LOCK_DIR} (held by another concurrent test run, or leaked by a crashed one -- 'rmdir ${_ANONYMOUS_INSTANCE_LOCK_DIR}' clears a leaked lock manually)" >&2
      return 1
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  _ANONYMOUS_INSTANCE_LOCK_HELD=1
  return 0
}

release_anonymous_instance_lock() {
  if [ "${_ANONYMOUS_INSTANCE_LOCK_HELD}" = "1" ]; then
    rmdir "${_ANONYMOUS_INSTANCE_LOCK_DIR}" 2>/dev/null || true
    _ANONYMOUS_INSTANCE_LOCK_HELD=0
  fi
}
