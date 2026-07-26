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
