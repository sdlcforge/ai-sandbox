# Drift Regression Integration Specs

## Purpose and scope

This task adds real-Docker integration specs proving that each confirmed host-state drift input now goes through the consent gate instead of silently recreating the container, for both a stopped and a running instance. It also covers the SSH-dead-socket prompt and abort that the previous task added. It adds test files only. Use the standard `implement-task` flow.

## Requirements

1. **Gate harness.** Integration specs normally run with a non-TTY stdin, which auto-confirms. To observe the gate, use the research's pty harness, `printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh <name> start` (it gives a real pty and answers "no"), and the same with `y`. Before writing the full matrix, confirm that it works reliably inside `shellspec`. If it does not, halt and report instead of switching to a harness that bypasses `confirm_stop_running()`'s TTY check. Put the harness in a small helper, either in the spec or under `test/integration/support/`, so every example uses the same one.
2. **Input matrix.** For each of these four inputs, one example against a **stopped** instance and one against a **running** instance:
   - `ANTHROPIC_API_KEY` set to a dummy value (`not-a-real-key`) where it was unset at create time;
   - a plugin dot-dir auto-mount: add an entry to the staged `HOME`'s `~/.claude/plugins/installed_plugins.json` plus a matching `~/.<plugin>/` directory (the research used `rrifake@rri-mkt` and `~/.rrifake/`). Restore both afterwards;
   - a `~/.config/ai-sandbox/volume-maps` edit in the staged `HOME`. Restore afterwards;
   - a profile `network.allow` edit: create the instance with a test-only user profile, then edit that profile's `network.allow`. Remove the profile afterwards.

   Each example asserts:
   - **Declined (`n`):** the output contains `About to` (the prompt was shown); `.Id` is unchanged. For a stopped instance: exit 0, the container is running, and the "changes were not applied" notice is printed. For a running instance: exit 1 and `Aborted.`.
   - **Confirmed (`y`, or the default non-TTY run):** `.Id` changes.
3. **SSH-dead stopped instance.** Using the socket-location approach and cleanup rules from `phase-02-ssh-socket-pinning/002-ssh-rotation-integration-specs.md` (private `ssh-agent -a` under a forwarding-capable `/Users/...` directory, and `timeout` around any in-container `ssh-add`): create with agent A, `stop`, `kill -TERM` A, then start with a live agent B.
   - Declined: exit 1, the output names `fix-ssh`, and `.Id` is unchanged with the container `exited`.
   - Confirmed: `.Id` changes and the label equals B.
4. **No-change baseline under a pty.** A no-change `start` and `enter` against a running instance, and a no-change `start` against a stopped instance, run under the pty harness with a queued `n`, show no `About to` and keep `.Id`. (For `enter`, use a command-mode or immediately-exiting shell as `test/integration/named_instance_enter_spec.sh` does. A queued `n` reaching the shell as `command not found` is the research's evidence that no prompt was shown.)
5. Isolate every host-state mutation to the staged `HOME` and restore it in an `After`/`AfterAll` hook, so other specs sharing the staged `HOME` fixture are not affected. Delete every instance in `AfterAll`.
6. Group examples into as few instances as keeps them independent, and keep the whole spec's runtime reasonable. Report the measured runtime.

## Validation

- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own.
- The new spec(s) pass individually under `shellspec`, with the staged `HOME`, after `./bin/ai-sandbox.sh detail --test-check` passes.
- A full `make test.integration` run passes, apart from `test/integration/clean_container_spec.sh`, whose failure from an agent session is expected (it needs host Keychain access). Report any other failure. That run re-verifies the invariant guards (firewall handshake restart and idempotent start, start readiness wait, docker-proxy drift, dropped-profile and explicit-override specs, lifecycle) together with phase 1's and phase 2's specs.
- The staged `HOME`'s `installed_plugins.json`, `volume-maps` and user profiles are byte-identical before and after the run.
- `git diff --stat` (excluding `plan/`) touches only files under `test/`.

## Assumptions

- Phase 3 tasks 001 and 002 have landed.
- If an example fails because the implementation disagrees with the [resolved design](../notes/resolved-design.md), report it as a finding. Do not change the assertion to match, and do not change `src/`.

## References

- [Resolved design](../notes/resolved-design.md), "Consent gate (phase 3)".
- [Root-cause investigation](../notes/root-cause-investigation.md): "Environment" (pty harness and positive control), the Q2 "Other confirmed inputs" table (exact setups for each input), and the Q3 table.
- [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md): "Environment" (socket location caveat).
- `test/integration/profiles_label_start_no_recreate_spec.sh`, `test/integration/network_allow_spec.sh`, `test/integration/plugin_install_spec.sh`, `test/integration/declared_mounts_spec.sh`, `test/integration/named_instance_enter_spec.sh`, `test/integration/support/stage-home.sh`.
