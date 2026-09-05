# shellcheck shell=bash
# shellcheck disable=SC2016 # single-quoted probe scripts expand inside the container shell, not here
#
# Coordinated with plan/phase-05-exec-argv-passthrough/002-restructure-argv-grammar-boundary.md
# and 003-unit-coverage-argv-boundary.md: those tasks established and unit-
# tested the argv passthrough boundary in src/options.sh (a forwarding verb —
# user-exec/root-exec — stops ai-sandbox's own option scanning dead, so every
# token after it reaches the forwarded command byte-for-byte, however it's
# spelled) against a stubbed `docker`. This file proves the same guarantee
# end-to-end against a real, live container — the deliverable
# 004-integration-coverage-argv-round-trip.md exists for, and the one the
# federated `flow`-side plan is blocked on: can `flow-claude` hand
# `ai-sandbox <name> user-exec` a normal argv list, rather than the fragile
# single-token `zsh -c '<string>'` marshalling workaround documented in
# plan/notes/user-exec-interactive-verification.md Q4?
#
# Scope: user-exec/root-exec argv fidelity and exit-status propagation only.
# Deliberately NOT exercised here (out of scope per the task doc):
#   - The unrecognized-verb `docker compose <word>` fall-through path (a
#     third forwarding shape src/options.sh's is_argv_passthrough_command()
#     also covers, but this task's Requirements name only user-exec/root-exec).
#   - Whether the forwarded command still needs `zsh` for PATH resolution —
#     already answered, separately, by
#     user-exec-interactive-verification.md Q5 (bash/sh -c cannot find
#     `claude`; only zsh sources ~/.zshenv). The "claude --help" Describe
#     block below uses `zsh -lc` in its one positive-reachability assertion
#     purely as the known-working invocation shape to prove the real `claude`
#     binary is genuinely reachable end-to-end — it is not testing, and makes
#     no claim about, *why* zsh is required for that.
#
# Argv-echo probe choice: `bash -c 'printf "%s\n" "$@"' argv0 <tokens...>`,
# NOT a bare `printf`/coreutils binary. Discovered empirically while writing
# this spec: this image's Ubuntu base ships a uutils-coreutils `printf`
# (/usr/bin/printf) that treats a literal `--help` argument as ITS OWN
# `--help` flag (printing its own usage) rather than as an opaque %s
# substitution value — which would have silently defeated exactly the
# argument this probe exists to prove. Routing the echo through `bash -c`'s
# quoted script instead means the flag-shaped tokens are consumed by the
# script's own "$@" expansion (a shell builtin), never re-interpreted as
# flags by anything, so every token census below is unambiguous.
Describe 'exec argv passthrough (phase-05-exec-argv-passthrough)' integration
  # Explicit Include, not the (currently-unreachable, see add_host_spec.sh's
  # identical comment) test/spec_helper.sh auto-require.
  Include "$PWD/test/integration/support/unique-instance-name.sh"

  # Per-run-unique, static-mode (fast: no mirror-mode identity bind-mounts to
  # set up) instance shared by every example in this file — none of them
  # mutate persistent instance state, so one create/delete pair is enough.
  instance_name="$(unique_instance_name argv-passthrough)"

  create_instance() {
    ./bin/ai-sandbox.sh instances create "${instance_name}" --mode static --quiet \
      2> "./.ai-sandbox.${instance_name}.log" || {
      cat "./.ai-sandbox.${instance_name}.log" >&2
      echo "Instance '${instance_name}' failed to become ready" >&2
      return 1
    }
    return 0
  }
  delete_instance() {
    ./bin/ai-sandbox.sh "${instance_name}" delete --quiet --yes 2>/dev/null || true
  }

  BeforeAll 'create_instance'
  AfterAll 'delete_instance'

  Describe 'byte-for-byte argv round trip through user-exec'
    # Every ai-sandbox flag name (--help, --json, --clean, --profile, --mode)
    # and several ai-sandbox command words (stop, start, delete), plus a
    # literal `--`, all as SEPARATE argv tokens (the normal-argv shape this
    # phase exists to make safe) — exactly the "silent swallow" repertoire
    # from user-exec-interactive-verification.md Q4, run here against a real
    # container instead of a stub.
    round_trip() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec \
        bash -c 'printf "%s\n" "$@"' argv0 \
        --help -q -y --json --clean --profile x --mode static -- stop start delete
    }

    It 'forwards every token verbatim, in order, with none consumed by ai-sandbox'
      expected="$(printf '%s\n' --help -q -y --json --clean --profile x --mode static -- stop start delete)"
      When call round_trip
      The status should be success
      The output should equal "${expected}"
    End
  End

  Describe 'the same round trip through root-exec'
    # root-exec is the second FORWARDING_VERBS member (src/options.sh) —
    # confirms the boundary and the exec user selection both hold for it too,
    # not just user-exec.
    root_round_trip() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" root-exec \
        bash -c 'whoami; printf "%s\n" "$@"' argv0 --json --clean --profile x
    }

    It 'forwards every token verbatim and execs as root'
      expected="$(printf '%s\n' root --json --clean --profile x)"
      When call root_round_trip
      The status should be success
      The output should equal "${expected}"
    End
  End

  Describe 'ai-sandbox <name> user-exec claude --help actually reaching claude'
    # This is the literal, previously-broken invocation named in
    # plan/phases/exec-argv-passthrough.md's Goals: before this phase, the old
    # Phase 1 prescan walked the ENTIRE argv for --help/-h, found it after
    # `claude`, and printed ai-sandbox's OWN help — `claude` was never
    # exec'd at all.
    claude_help_direct() {
      ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec claude --help
    }

    It 'does not print ai-sandbox''s own help (the previously-broken behavior) and genuinely attempts to exec claude'
      When call claude_help_direct
      The output should not include 'run isolated, containerized AI dev environments'
      The output should not include 'Global commands:'
      # Proof this reached the container with "claude" as the target (not
      # intercepted earlier by ai-sandbox) — see this file's header comment
      # for why resolving the real binary needs zsh, which is deliberately
      # not exercised in this example.
      #
      # The diagnostic's wording and stream both moved with phase-06 task
      # 004: `user-exec` now execs /usr/local/bin/sandbox-exec-shim, so the
      # OCI runtime resolves the *shim* (which exists) and the "not found"
      # for `claude` comes from the container's own /bin/sh `exec`, on
      # stderr — not from docker's "executable file not found in $PATH". The
      # exit status is 127 either way, and the point of the assertion (the
      # token `claude` was handed through as the command to run) is
      # unchanged, so this matches the command name rather than any one
      # runtime's phrasing.
      The stderr should include 'claude'
      The status should equal 127
    End

    It 'reaches the real claude binary end-to-end when routed through a login zsh (positive reachability proof)'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -lc 'claude --help'
      The status should be success
      The output should include 'Claude Code'
      The output should include 'Usage: claude'
    End
  End

  Describe 'exit-status propagation is unaffected by the new boundary (Q2 matrix)'
    # The 0/1/7/42/255 matrix from
    # plan/notes/user-exec-interactive-verification.md Q2, re-run here to
    # confirm the phase-05 grammar restructuring didn't regress exit-code
    # fidelity.
    Parameters
      0
      1
      7
      42
      255
    End

    It "propagates exit $1 unchanged"
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec bash -c "exit $1"
      The status should equal "$1"
    End
  End
End
