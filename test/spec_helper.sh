# shellcheck shell=bash

spec_helper_configure() {
  # Set __SOURCED__ so Include'd scripts don't execute top-level code
  export __SOURCED__=1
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
