# shellcheck shell=bash
# shellcheck disable=SC2016 # single-quoted probe scripts expand inside the container shell, not here
#
# Coordinated with plan/phase-06-exec-transport-fidelity/: task 002 (TERM
# forwarding), task 003 (the in-container /usr/local/bin/sandbox-exec-shim),
# and task 004 (the host-side INT/TERM/HUP/QUIT traps, process-group
# delivery, and the re-wait loop that keeps exit status intact). This file is
# task 005 -- the one that actually validates those three landed correctly
# TOGETHER, because the failure mode the phase fixes (an in-container process
# orphaned onto pid 1, a swallowed SIGINT, a wrong TERM) is invisible to any
# unit test that stubs `docker`. Every assertion below runs against a real,
# live container.
#
# The signal scenarios are driven by
# test/integration/support/exec-signal-probe.sh rather than written inline.
# See that script's header for the full rationale; the short version is that
# the scenarios REQUIRE `set -m` in the launching shell (bash sets SIGINT to
# SIG_IGN for an asynchronous list when job control is off, and a signal
# ignored on entry cannot be trapped -- so a SIGINT scenario launched as a
# plain background job could never pass, for reasons outside ai-sandbox's
# control), and flipping job control on inside the ShellSpec process itself
# would change the execution environment of every other example in the run.
#
# Deliberately NOT asserted here, per
# plan/notes/exec-signal-forwarding-design.md's "Constraints tasks 003, 004,
# and 005 must honor": any specific exit disposition for a forwarded SIGQUIT
# (which does not terminate `zsh -c` at all -- only its `sleep` child dies,
# and the command runs on to completion) or SIGHUP (1 under a PTY, 129
# without). The wrapper is a transport: it delivers faithfully and the
# in-container process decides. What this file asserts for the signals it
# does cover is delivery, the absence of orphans, and status fidelity.
Describe 'exec transport fidelity (phase-06-exec-transport-fidelity)' integration
  # Explicit Include rather than relying on test/spec_helper.sh's own
  # `source`, matching argv_passthrough_spec.sh and add_host_spec.sh.
  Include "$PWD/test/integration/support/unique-instance-name.sh"

  # Per-run-unique, static-mode (fast: no mirror-mode identity bind-mounts)
  # instance shared by every example in this file. Nothing here mutates
  # persistent instance state -- the signal scenarios kill only their own
  # exec'd process group, never the container -- so one create/delete pair is
  # enough, matching argv_passthrough_spec.sh.
  instance_name="$(unique_instance_name exec-transport)"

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

  Describe 'a host signal reaches the in-container process and leaves no orphan'
    # The regression this phase exists to close
    # (plan/notes/user-exec-interactive-verification.md Q3): SIGINT to the
    # host wrapper was swallowed entirely, and SIGTERM killed the wrapper
    # while the in-container command survived, reparented onto pid 1. Both
    # halves matter, so both are asserted for every scenario: the wrapper's
    # propagated status AND a container-side process-group census.
    #
    # Coverage grid: {with PTY, without PTY} x {signal the wrapper's pid,
    # signal its whole process group}. The pgrp column is the case that
    # kills the backgrounded compose client out from under the host's
    # `wait` -- the one an earlier draft of task 004's trap handler got
    # wrong, orphaning the container process.
    signal_probe() {
      test/integration/support/exec-signal-probe.sh "${instance_name}" "$@"
    }

    Parameters
      'no-pty' INT  pid  130
      'no-pty' TERM pid  143
      'no-pty' INT  pgrp 130
      'pty'    INT  pid  130
      'pty'    TERM pid  143
      'pty'    INT  pgrp 130
    End

    It "delivers SIG$2 to the $3 ($1) and exits $4 with nothing left running"
      When call signal_probe "$1" "$2" "$3"
      The status should be success

      # Harness preconditions. Asserted, not assumed: each one, if it
      # silently stopped holding, would turn this example into a test that
      # proves nothing (job control off => the wrapper cannot trap SIGINT at
      # all; not a group leader => `kill -<sig> -<pid>` fails with ESRCH;
      # no forked child => the orphan the process-group delivery exists to
      # prevent was never created).
      The output should include 'JOB_CONTROL=on'
      The output should include 'WRAPPER_IS_PGRP_LEADER=yes'
      The output should include 'READY=yes'
      The output should include 'PRE_FORKED_CHILD=yes'
      The output should include 'SIGNAL_SENT=yes'

      # The wrapper propagated the forwarded command's real 128+signal
      # status -- not a trap-interrupted `wait`'s, and not 127 from
      # re-waiting an already-reaped pid.
      The output should include "WRAPPER_EXIT=$4"

      # Zero live *or* <defunct> processes left in the in-container process
      # group. This is the orphan assertion; the probe polls for it with a
      # bounded timeout rather than sleeping a fixed interval.
      The output should include 'POST_SURVIVORS=0'
    End
  End

  Describe 'exit-status fidelity through the signal-forwarding transport'
    # The matrix that is correct today and must not regress. 130 and 137 are
    # real signal deaths inside the container (not `exit 130`), so they also
    # exercise the path where the status the wrapper must propagate is one
    # its own traps could plausibly manufacture. 127 is the discriminator
    # from plan/notes/exec-signal-forwarding-design.md s6: a command that
    # genuinely exits 127 leaves a pid file behind, so it must NOT be
    # mistaken for a missing shim and silently re-run.
    Parameters
      0   'exit 0'
      1   'exit 1'
      7   'exit 7'
      42  'exit 42'
      255 'exit 255'
      127 'no-such-command-xyz'
      130 'kill -INT $$'
      137 'kill -KILL $$'
    End

    It "propagates exit $1 unchanged"
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec bash -c "$2"
      The status should equal "$1"
      The stderr should not include 'built before the exec signal shim'
    End
  End

  Describe 'no trailing command (task 003 /usr/local/bin/sandbox-exec-shim edge case)'
    # user-exec/root-exec open an argv-passthrough boundary (src/options.sh)
    # with no host-side check that a command word actually follows -- an
    # empty ARGS forwards straight through forward_exec() to `docker exec ...
    # sandbox-exec-shim` with zero trailing args. The shim itself is what
    # refuses this ("$#" -eq 0, docker/rootfs/usr/local/bin/sandbox-exec-shim)
    # rather than silently exec-ing nothing or hanging. Confirmed expected
    # behavior per the phase-06-exec-transport-fidelity work, but previously
    # unasserted anywhere in the suite.
    It 'user-exec with no trailing command yields "no command given" and exit 2'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec
      The status should equal 2
      The stderr should include 'sandbox-exec-shim: no command given'
    End
  End

  Describe '--quiet stdout is exactly the forwarded command output (phase-01-quiet-wiring/002 regression)'
    # Dedicated positive regression assertion for followup ma7T: confirms
    # `--quiet <name> user-exec <cmd>` stdout equals the forwarded command's
    # own output exactly, with nothing ai-sandbox itself prepends (e.g. no
    # "Checking docker is running... confirmed." preamble). Established via
    # phase-01/002's end-to-end --quiet stdout audit against a real instance;
    # this example locks that finding in as ongoing regression coverage.
    It 'echoes exactly the forwarded output and nothing else'
      When call ./bin/ai-sandbox.sh --quiet "${instance_name}" user-exec zsh -c 'echo hi'
      The output should equal 'hi'
      The status should be success
    End
  End

  Describe 'TERM forwarding across the four exec-shaped verbs'
    # Task 002: every exec-shaped verb must show the caller's real terminal
    # capabilities inside the container instead of Docker's 8-colour default.
    # user-exec/root-exec route through forward_exec(); enter/attach route
    # through start_shell() -- two separate call sites of
    # term_forward_args(), so both are exercised.
    #
    # enter/attach take their probe on stdin because they exec an
    # interactive shell rather than a caller-supplied command; the piped
    # line is what that shell reads and runs. `</dev/null`'s role in
    # named_instance_enter_spec.sh -- keeping the entered shell from
    # consuming ShellSpec's own stdin pipe -- is served here by the pipe
    # itself, which gives that shell a stdin of its own.
    probe_term='echo "TERMPROBE=[$TERM]"'

    user_exec_term() {
      TERM=xterm-256color ./bin/ai-sandbox.sh --quiet "${instance_name}" \
        user-exec bash -c "${probe_term}" </dev/null
    }
    root_exec_term() {
      TERM=xterm-256color ./bin/ai-sandbox.sh --quiet "${instance_name}" \
        root-exec bash -c "${probe_term}" </dev/null
    }
    # `enter` also runs `compose up -d`, whose progress lines land on stderr.
    # Merged into stdout inside the function body -- not appended to the
    # `When call` line -- so ShellSpec's stdout capture actually receives the
    # combined stream, matching named_instance_enter_spec.sh's own
    # enter_instance() convention.
    enter_term() {
      printf '%s\n' "${probe_term}" \
        | TERM=xterm-256color ./bin/ai-sandbox.sh --quiet "${instance_name}" enter 2>&1
    }
    attach_term() {
      printf '%s\n' "${probe_term}" \
        | TERM=xterm-256color ./bin/ai-sandbox.sh --quiet "${instance_name}" attach
    }

    It 'forwards the caller TERM through user-exec'
      When call user_exec_term
      The status should be success
      The output should include 'TERMPROBE=[xterm-256color]'
    End

    It 'forwards the caller TERM through root-exec'
      When call root_exec_term
      The status should be success
      The output should include 'TERMPROBE=[xterm-256color]'
    End

    It 'forwards the caller TERM through enter'
      When call enter_term
      The status should be success
      The output should include 'TERMPROBE=[xterm-256color]'
    End

    It 'forwards the caller TERM through attach'
      When call attach_term
      The status should be success
      The output should include 'TERMPROBE=[xterm-256color]'
    End

    Describe 'the unset-TERM degradation case'
      # term_forward_args() must degrade silently -- never error -- when the
      # caller has no TERM at all: no `-e TERM=` flag is emitted and the
      # container falls back to whatever default it would have had before
      # this phase. Asserted at both call sites, and asserted as "the
      # command still ran, cleanly, without the caller's value" rather than
      # against a specific container-side default (which belongs to the
      # image, not to ai-sandbox).
      #
      # Exported-but-empty (`env TERM=`), not `env -u TERM`: bin/ai-sandbox.sh
      # execs under `#!/bin/bash`, and bash itself defaults an absent $TERM to
      # the literal "dumb" at shell start-up (verified: `env -u TERM
      # /bin/bash -c 'echo $TERM'` prints `dumb`), so a genuinely unset $TERM
      # can never survive into term_forward_args() anyway -- `env -u TERM`
      # here would only prove "TERM=dumb gets forwarded", not "no TERM
      # forwards nothing". Same idiom task 002's unit tests use for this
      # reason -- see test/unit/ai_sandbox_spec.sh's exec/passthrough
      # dispatch TERM examples.
      unset_term_user_exec() {
        env TERM= ./bin/ai-sandbox.sh --quiet "${instance_name}" \
          user-exec bash -c 'echo "TERMPROBE=[${TERM:-UNSET}]"' </dev/null
      }
      unset_term_attach() {
        printf '%s\n' 'echo "TERMPROBE=[${TERM:-UNSET}]"' \
          | env TERM= ./bin/ai-sandbox.sh --quiet "${instance_name}" attach
      }

      It 'runs user-exec cleanly with no TERM to forward'
        When call unset_term_user_exec
        The status should be success
        The output should include 'TERMPROBE=['
        The output should not include 'xterm-256color'
        The stderr should equal ''
      End

      It 'runs attach cleanly with no TERM to forward'
        When call unset_term_attach
        The status should be success
        The output should include 'TERMPROBE=['
        The output should not include 'xterm-256color'
        The stderr should equal ''
      End
    End
  End

  # Deliberately LAST in this file. The read-side cases hand the root-
  # privileged delivery helper deliberately hostile pid files; if one of the
  # guards under test regressed, the blast radius is a signal delivered
  # somewhere inside this throwaway instance, and nothing above should be
  # asked to run afterwards.
  Describe 'pid-file rendezvous hardening (phase-06 task 006)'
    # The pid directory is world-writable (tmpfs, mode 1777) and delivery is
    # always `-u root`, so before this task any co-resident process could
    # overwrite a session's pid file -- ordinary same-owner file-write
    # permission, no race -- and redirect an operator's Ctrl-C into a
    # root-privileged `kill` against a process group of its choosing. The
    # shim now records `<pid> <start-time>` under noclobber, and the helper
    # refuses anything that is not a plain regular file naming that same
    # process instance, owned by the pid file's own owner.
    #
    # These run against a live container because every mechanic involved is
    # a Linux property evaluated by the container's /bin/sh: /proc start
    # times, O_EXCL vs a symlink, file-vs-process ownership. The macOS host
    # running these specs has no /proc at all.
    hardening_probe() {
      test/integration/support/exec-pidfile-hardening-probe.sh "${instance_name}" "$1"
    }

    Describe 'the write side'
      It 'refuses a symlink pre-placed at the pid-file path instead of following it'
        # For root-exec the shim itself runs as root, so following a planted
        # symlink is a root-privileged create-or-truncate of an
        # attacker-chosen file. Recording is best-effort by contract, so the
        # command must still run.
        When call hardening_probe write-symlink
        The status should be success
        The output should include 'COMMAND_RAN=yes'
        The output should include 'DECOY_INTACT=yes'
        The output should include 'PATH_STILL_SYMLINK=yes'
        The output should include 'SHIM_WARNED=yes'
      End

      It 'refuses to overwrite a regular file already occupying the pid-file path'
        # The host mints a fresh path per invocation, so an occupied one is
        # never legitimate -- noclobber makes the write fail rather than
        # truncate whatever is there.
        When call hardening_probe write-existing-file
        The status should be success
        The output should include 'COMMAND_RAN=yes'
        The output should include 'FILE_INTACT=yes'
        The output should include 'SHIM_WARNED=yes'
      End

      It 'records a pid and start time that identify the exec-d process itself'
        # Both halves survive execve, which is what makes the record name one
        # specific process *instance* rather than a reusable number.
        When call hardening_probe write-binding
        The status should be success
        The output should include 'RECORD_PID_MATCHES=yes'
        The output should include 'RECORD_STARTTIME_MATCHES=yes'
      End
    End

    Describe 'the read side'
      It 'refuses a symlink at the pid-file path, distinctly from an absent pid file'
        # Helper exit 6 and probe exit 2 are both "not a regular file", which
        # the host reports as tampering -- never as the "pid file not yet
        # written" case, whose backstop response is to RE-RUN the command.
        When call hardening_probe read-symlink
        The status should be success
        The output should include 'HELPER_RC=6'
        The output should include 'PROBE_RC=2'
      End

      It 'refuses a bare-pid record with no invocation binding'
        When call hardening_probe read-legacy-pid
        The status should be success
        The output should include 'HELPER_RC=3'
        The output should include 'TARGET_ALIVE=yes'
      End

      It 'refuses a live pid whose recorded start time does not match'
        When call hardening_probe read-wrong-starttime
        The status should be success
        The output should include 'HELPER_RC=3'
        The output should include 'TARGET_ALIVE=yes'
      End

      It 'refuses to signal a root-owned process named by a user-owned pid file'
        # The escalation the finding described: delivery is root, so without
        # this check a same-uid process gets "root signals any process group
        # I name" out of a four-byte file write.
        When call hardening_probe read-foreign-uid
        The status should be success
        The output should include 'TARGET_UID=0'
        The output should include 'HELPER_RC=3'
        The output should include 'TARGET_ALIVE=yes'
      End

      It 'still delivers to an untampered record'
        # The guards must not cost the happy path: an intact record is
        # verified and signalled exactly as before.
        When call hardening_probe read-valid
        The status should be success
        The output should include 'HELPER_RC=0'
        The output should include 'TARGET_ALIVE=no'
      End
    End
  End
End
