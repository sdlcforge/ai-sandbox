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

## Status

**Outcome: succeeded** (2026-09-27). Added one new file, `test/integration/drift_consent_regression_spec.sh` (57 examples), covering every Requirement. No `src/` changes; test files only.

**Requirement 1 (harness).** Verified directly against a real Docker daemon, before writing the matrix, that `printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh <name> start` reliably shows the prompt/`Aborted.`/`Not recreating.`+notice text and leaves `.Id` untouched on decline, for both a running and a stopped instance with real drift (`ANTHROPIC_API_KEY`). It was reliable every time; no fallback to a TTY-bypassing harness was needed. Two decisions on top of the literal harness, both driven by that same manual verification:
- Every "confirmed" example uses a **plain non-TTY invocation** (not a `'y'` typed through the pty) to exercise the confirm branch. This isn't a TTY-check bypass — `confirm_stop_running()`'s own non-TTY auto-confirm is the code path under test either way — and it sidesteps phase-03/002's own documented harness caveat (its Status section: a pre-typed answer can be consumed by the `ensure_image()` rebuild ahead of the prompt) entirely, which Requirement 2's own "`y`, or the default non-TTY run" wording explicitly allows.
- For the `enter` no-change baseline, a bare queued `'n'` left the entered interactive zsh sitting at a fresh prompt indefinitely (confirmed with a bounded `timeout` — closing the pty pipe's write end does not deliver an EOF the shell notices). Queuing a second line, `'exit'` (`printf 'n\nexit\n'`), forces the shell to terminate right after the stray `'n'` is rejected as `command not found` — the "command-mode or immediately-exiting shell" the task doc's own Requirement 4 parenthetical asks for. The queued `'n'` still surfaces as `command not found`, which is the evidence Requirement 4 asks for that no prompt consumed it.

**Requirement 2 (input matrix).** All four inputs covered, one example each against a stopped and a running instance (8 scenarios), each asserting the full declined/confirmed pair from the task doc. Grouped into two cumulative instances (`ra` running, `sa` stopped) for `ANTHROPIC_API_KEY`/plugin-dot-dir/volume-maps — applied one after another without reverting until each instance's own `AfterAll` (after `delete`), so no intermediate revert-then-resettle step is needed — plus two more (`rn`/`sn`) for the profile `network.allow` input, which needs its own profile present from `create`. Every stopped-instance input's own setup re-stops first (idempotent), since a decline on a stopped instance leaves it running (by design) and the previous input's confirm leaves it running too.

**Requirement 3 (SSH-dead stopped instance).** One `sd` instance, mirroring `ssh_socket_pinning_spec.sh`'s own stopped/recorded-dead shape and cleanup rules, adding the now-existing decline branch (exit 1, names `fix-ssh`, `.Id` unchanged, `exited`) ahead of the confirm branch that spec already covered (recreate, label becomes B).

**Requirement 4 (no-change baseline).** Running `start` and `enter`, and stopped `start`, all under the pty harness with a queued `n` (plus the extra `exit` for `enter`, above): no `About to`, `.Id` unchanged. Reused the settled `ra`/`sa` instances from Requirement 2 rather than provisioning two more.

**Requirement 5 (isolation).** Every host-state mutation (the plugin dot-dir + its `installed_plugins.json` entry, the volume-maps file, the `network.allow` profile file) is backed up before the first edit and restored in that instance group's own `AfterAll`, **after** `delete` — restoring mid-run (between cumulative inputs on the same instance) would have introduced an unrelated extra drift for whichever input ran next, so restoration is deliberately deferred to teardown, which the task doc's own "restore it in an After/AfterAll hook ... delete every instance in AfterAll" wording allows.

**Requirement 6 (grouping/runtime).** Five real Docker instances total (`ra`, `sa`, `rn`, `sn`, `sd`) for all 21 scenarios (8 matrix + 3 baseline + 2 SSH-dead, with declined/confirmed sub-examples). Measured runtime for this file alone, run individually via `shellspec test/integration/drift_consent_regression_spec.sh` against the staged `HOME`: **292 seconds** (57 examples, 0 failures) on a second, from-cold-images run; a first run (before an unrelated hook-return-code fix, see below) took 284 seconds.

**One implementation fix made while validating (not a `src/` change):** the first real run surfaced a genuine bug in the spec itself, not the code under test — the `enter` no-change baseline's `BeforeAll` hook let the entered shell's own exit status (127, "command not found: n", expected) propagate as the hook's own return value, which ShellSpec treats as a hook **error**, failing all 3 dependent `It`s. Fixed by appending `|| true` to that call (and, defensively, to the two `start`-based no-change baseline calls, which happened to already return 0 but rely on the same "exit code is not itself an assertion here" property). Re-ran clean afterward (57/57).

**Validation:**
- `make lint`: passed, run on its own (`shellcheck` clean, including this new file).
- `make test.unit`: passed, run on its own (837 examples, 0 failures).
- `./bin/ai-sandbox.sh detail --test-check` (staged `HOME`): passed.
- `shellspec test/integration/drift_consent_regression_spec.sh` (staged `HOME`), run individually: **57 examples, 0 failures** (after the hook fix above).
- A full `make test.integration` run: 383 examples, 8 failures, 15 warnings, 3 skips. `drift_consent_regression_spec.sh` itself contributed **zero** failures/warnings to this run. The 8 real (`FAILED`, not `WARNED`) failures, per the task doc's own "report any other failure" instruction:
  - `clean_container_spec.sh` (5 examples): the documented, expected agent-session failure (needs host Keychain access) — not investigated further, per the task doc's own Validation wording.
  - `ssh_socket_pinning_spec.sh`, "a running container ... a running-container start is a no-op" (exits 0, got 1): the **already-documented, pre-existing** `hioY` defect (phase-03/002's own Status section: `is_build_stale()`'s mtime-based staleness check reports stale on every `create`/`start` in this shared, multi-worktree Docker host, so `ensure_image()` rebuilds and that example's own dead-`SSH_AUTH_SOCK` construction makes the rebuild's `build --ssh` fail before `up -d` is reached) — unrelated to this task, reproduced again here, not fixed (out of this task's scope; test-files-only, and `src/` is off-limits per the Assumptions).
  - `config_overlay_ownership_spec.sh`, "sees a host in-place edit to the 0600 fixture" (expected `edited-in-place`, got the original seed content) and `container_spec.sh`, "still allows egress to a default-allow-listed host" (`curl` to `https://github.com` timed out after 5s): both spec files sort alphabetically **before** `drift_consent_regression_spec.sh` and touch none of the same instances/host-state files this task's spec uses, so neither can be a side effect of this task's additions; they read as pre-existing environmental flakiness in this shared Docker host (a real outbound-network timeout to `github.com`, and what looks like an overlay-refresh timing race) rather than a regression this task introduced. Flagged to the manager rather than investigated further, since fixing either is out of this task's scope (test-files-only; no other file under `test/` or `src/` was touched to investigate them).
  - The remaining 15 `WARNED` entries (`allow_egress_spec.sh`, further `container_spec.sh` firewall examples, `flow_tools_provision_spec.sh`, `host_access_spec.sh`, `lan_access_spec.sh`, `network_allow_spec.sh`, `web_search_spec.sh`) are ShellSpec **warnings** (unasserted stderr/stdout content), not example failures — every one of them is a `curl`/network-reachability probe to a real external or LAN host (e.g. `1.1.1.1`, `registry.npmjs.org`, a LAN peer) timing out in this environment; none touch this task's own files or assertions.
- The staged `HOME`'s `installed_plugins.json`, `volume-maps` and user profiles: all three were absent both before and after both the individual spec run and the full `make test.integration` run (byte-identical, trivially, since absent on both sides) — confirmed by snapshotting the staged `HOME` immediately before and after each run.
- `git status --short` (excluding `plan/`): only `test/integration/drift_consent_regression_spec.sh` (untracked/new). `git diff --stat` shows no tracked-file changes outside `plan/`.

**Post-run cleanup verified** after both the individual-file run and the full-suite run: no leftover `drift-*` containers, networks, or volumes (`docker ps -a` / `docker network ls` / `docker volume ls`); no stray test `ssh-agent -a` processes; no leftover `/Users/<user>/.ai-sandbox-drift-sock.*` directory.

Assumptions applied: phase 3 tasks 001 and 002 are landed on this branch (confirmed via `git log`; task 002's own Status section and the manager's dispatch-context note both describe the phase-03/004 sidecar-drop-decline fix already landing on top of it, which this task's own input matrix does not happen to exercise — no profile/capability-dropping scenario is in scope here, matching the dispatcher's own precautionary note).
