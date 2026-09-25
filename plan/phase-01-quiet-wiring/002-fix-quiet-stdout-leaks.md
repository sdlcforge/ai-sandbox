# Fix Quiet Stdout Leaks

## Purpose and scope

Resolve followup **ma7T**: `--quiet` leaks informational output to stdout. The planning investigation ([quiet investigation note](../notes/quiet-investigation.md)) found three things:

- **The check_docker leak ma7T describes does not reproduce against the current source.** `check_docker()` (`src/utils.sh:41-53`) prints only through `qecho`, and `QUIET` is always 1 under `--quiet`. The leak was fixed on 2026-07-10 by commit `6a5163d`, which corrected an inverted comparison in `qecho`. ma7T is a re-filing of that fix's own followup, Trit, with the old symptom text restored.
- **A real leak of the same class remains in `do_clean_images()`.** At `src/utils.sh:1556`, `if [ "${QUIET}" -ne 0 ]` is inverted: it prints `deleted images:` and the image list to stdout *under* quiet, which today means every `clean`.
- **Four integration specs still carry stale "check_docker preamble leaks" comments.** They also carry the loosened assertions that work around that leak.

This task has four parts:

1. Fix `do_clean_images()`.
2. Empirically audit `--quiet` stdout end to end against a real instance.
3. Fix any remaining leak that comes from ai-sandbox's own informational output.
4. Replace the stale workarounds with exact assertions that positively guard against the leak.

This is novel work; no standard skill covers it. Work through the Requirements in order.

## Requirements

1. **Fix `do_clean_images()`'s inverted check.** The `deleted images:` listing must print only when verbose (`QUIET=0`) and must be silent under `--quiet` and the default `QUIET=1`. Use the same robust verbose test that task 001 introduced for `qecho` and `download_tool`, so it is safe against an empty or unset value. Add a unit example in `test/unit/ai_sandbox_spec.sh` for each case. Stub `docker images` and `docker image rm`, as the existing `do_clean_images` or dispatch examples do if any exist. The cases are:
   - `QUIET=1` produces empty stdout.
   - `QUIET=0` prints the listing.
2. **Run the end-to-end `--quiet` stdout audit.** Build with `make build`. Create a real, uniquely named instance with `./bin/ai-sandbox.sh instances create <unique-name> --quiet`. Use `unique_instance_name` from `test/integration/support/unique-instance-name.sh`, and run it under the staged HOME that `make test.integration` uses (`HOME="$(test/integration/support/stage-home.sh)"`). Capture stdout **separately from stderr** for each of these, and record the exact captured stdout of each in the task's Status section:
   - `./bin/ai-sandbox.sh --quiet <name> user-exec true`
   - `./bin/ai-sandbox.sh --quiet <name> root-exec true`
   - `./bin/ai-sandbox.sh --quiet <name> user-exec zsh -c 'echo hi'` (expect exactly `hi`)
   - `./bin/ai-sandbox.sh <name> start --quiet`
   - `./bin/ai-sandbox.sh <name> fix-ssh --quiet`
   - `./bin/ai-sandbox.sh <name> stop --quiet`
   - `./bin/ai-sandbox.sh <name> delete --quiet`

   Delete the instance when you are done.
3. **Fix any line ai-sandbox itself prints to stdout under `--quiet`.** Only the forwarded command's own output and deliberate must-always-show output may remain; errors and warnings go to stderr, per `CLAUDE.md`'s `qecho` convention. How to fix depends on where the line comes from:
   - **ai-sandbox's own informational line:** route it through `qecho`.
   - **A third-party command that prints its result to stdout on success:** redirect that command's stdout at the call site. This is the proven pattern from the earlier `docker volume rm`/`docker rm -f` fix in `src/index.sh`'s delete and clean arms.
   - **Output you judge must-always-show:** leave it and justify it in the Status section.
4. **If the audit contradicts the planning finding, halt and report.** That means `check_docker`'s "Checking docker is running... confirmed." line *does* appear on stdout under `--quiet`. Report the exact reproduction instead of patching around it: it would mean a `QUIET` wiring path the planning investigation did not find.
5. **Replace the stale workarounds and comments.** Once the audit shows `user-exec` stdout under `--quiet` is exactly the forwarded command's output, tighten each of the following to an exact-match assertion where the forwarded output is deterministic. Remove or correct the stale "preamble leaks regardless of --quiet" comment at each one.
   - `test/integration/web_search_spec.sh` around line 62, the glob-wildcard `match pattern`. This is a live network probe, so keep a pattern match if the HTTP status is not fixed, but drop the "preamble" rationale.
   - `test/integration/lan_access_spec.sh` around line 64
   - `test/integration/docker_proxy_teardown_spec.sh` around line 133
   - `test/integration/docker_proxy_start_drift_spec.sh` around line 107. This one refers to "tool-cache/preflight noise" on `start --quiet`. Tighten it to `The output should equal ''` only if the audit shows `start --quiet` stdout is empty; otherwise update the comment to name what actually prints and why it is acceptable.
6. **Add at least one dedicated positive regression assertion.** An integration example must assert that `--quiet <name> user-exec <cmd>` stdout *equals* the command's own output exactly, with nothing prepended. Put it in the most natural existing spec: `test/integration/exec_transport_spec.sh` or `test/integration/container_spec.sh`, following that file's instance-lifecycle conventions.
7. **Triage the suites ma7T names.** Run each of these individually with `shellspec <file>` under the staged HOME:
   - `test/integration/container_spec.sh`
   - `test/integration/lifecycle_spec.sh`
   - `test/integration/docker_proxy_spec.sh`
   - `test/integration/clean_container_spec.sh`

   Every remaining failure must be classified in the Status section as one of: fixed by this task, a pre-existing unrelated failure (name it), or an environmental limitation. `CLAUDE.md` documents that `clean_container_spec.sh` cannot pass its Keychain assertions from an agent session; that is an expected environmental limitation. Do not weaken any assertion that is supposed to pass.
8. Do not edit `bin/ai-sandbox.sh` directly; edit `src/` and run `make build`.

## Validation

- `make build` succeeds, `make lint` passes, and `make test.unit` passes with zero failures. Run each as a separate invocation.
- The new `do_clean_images` unit examples pass. The `QUIET=1` example fails against the pre-fix inverted check.
- The Status section records the end-to-end audit's captured stdout for all seven commands in Requirement 2. The three exec commands show nothing beyond the forwarded command's own output.
- The new exact-match `--quiet user-exec` integration assertion passes.
- Each of the four specs named in Requirement 5 passes when run individually. Where one cannot run in the agent environment (for example `web_search_spec.sh` with `AI_SANDBOX_SKIP_EGRESS_NET` set, or no LAN CIDR detected), say so and show that the edited examples at least parse, for example with `shellspec --dry-run <file>`.
- The ma7T triage list in Requirement 7 is recorded in the Status section with a classification for every failing example.
- `grep -rn 'Checking docker is running' test/` returns no comment claiming the line leaks under `--quiet`.

## Assumptions

- Task 001 has landed. `QUIET` readers are already nounset-safe and use a robust verbose test, and Phase 5 decides the default.
- Docker Desktop is running and `make test.integration`'s staged-HOME mechanism works in this environment. Creating an instance builds an image the first time, which can take several minutes.
- Some integration failures may be pre-existing and unrelated to this task, for example flaky specs recorded in `plan/followups.yaml`. Classify them rather than fix them, unless the fix is inside this task's scope.

## References

- [the quiet investigation note](../notes/quiet-investigation.md): why the check_docker leak does not reproduce, the `do_clean_images` finding, and the list of stale comments.
- `git show 6a5163d`: the July fix that corrected `qecho`'s inverted comparison.
- `src/utils.sh:41-53` (`check_docker`) and `1546-1562` (`do_clean_images`).
- `src/index.sh:940-992`: the delete and clean arms, with the stdout-redirect precedent for `docker volume rm`/`docker rm -f`.
- `test/integration/support/stage-home.sh` and `unique-instance-name.sh`: the integration harness conventions.
- `CLAUDE.md`, "Build, lint, test": integration gating, the Keychain limitation, and the rule against using `make qa` as a gate.

## Checkpoint hints

- After the `do_clean_images` fix and its unit examples.
- After the end-to-end audit, with results recorded in Status, and any leak fixes.
- After tightening the four specs' assertions and comments.
- After adding the dedicated regression assertion and running the ma7T triage suites.

## Status

**Outcome:** succeeded. 2026-09-25.

**Requirement 1 — `do_clean_images()` fix.** `src/utils.sh`'s `do_clean_images()`
used the pre-`6a5163d` inverted test `[ "${QUIET}" -ne 0 ]`, which printed
`deleted images:` and the image list to stdout under `--quiet` (and every
default invocation) and stayed silent under verbose. Replaced with the same
robust test task 001 introduced for `qecho`/`download_tool`:
`[ "${QUIET:-1}" = "0" ]`. Added two unit examples to
`test/unit/ai_sandbox_spec.sh` (`Describe 'do_clean_images()'`), stubbing
`docker images`/`docker image rm` the same way the existing `ensure_image()`/
`do_build()` examples do:
- `QUIET=1` produces empty stdout.
- `QUIET=0` prints the listing.

Verified failure-then-pass directly: with the inverted check temporarily
restored and rebuilt, the `QUIET=1` example failed (`expected: "", got:
"deleted images:\n..."`) and the `QUIET=0` example also failed (`expected: ""`
because `The output should include` found nothing — the stub's own docker
calls succeeded but the pre-fix code only ever prints on the *quiet* branch,
so with `QUIET=0` it printed nothing); with the fix restored, both pass.

**Requirement 2 — end-to-end `--quiet` stdout audit.** Built with `make
build`. Ran the full 7-command audit twice against a real, uniquely named
instance (`unique_instance_name quiet-audit`) under the staged HOME
(`HOME="$(test/integration/support/stage-home.sh)"`), with stdout and stderr
captured to separate files. `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` was required for
the explicit `start` step (mirror mode's `check_host_plugin_conflicts()`
correctly detects this agent session's own live `claude` processes and
refuses to start without it — the same bypass `docker_proxy_start_drift_spec.sh`
already uses from an agent session; this is expected/documented behavior, not
a bug).

Captured stdout, verbatim (first run, before the Requirement 3 fix below):

| Command | Captured stdout |
|---|---|
| `--quiet <name> user-exec true` | *(empty)* |
| `--quiet <name> root-exec true` | *(empty)* |
| `--quiet <name> user-exec zsh -c 'echo hi'` | `hi` |
| `<name> start --quiet` | *(empty on a fresh/non-rebuild start; see Requirement 3 below for the rebuild case)* |
| `<name> fix-ssh --quiet` | *(empty)* |
| `<name> stop --quiet` | *(empty)* |
| `<name> delete --quiet` | *(empty)* |

The three exec commands show nothing beyond the forwarded command's own
output: `true` produces no stdout either way, and `echo hi` produces exactly
`hi` with nothing prepended — no "Checking docker is running... confirmed."
preamble, confirming the planning investigation's finding holds against the
current source. **No contradiction found — Requirement 4's halt condition
did not trigger.**

**Requirement 3 — real leak found and fixed (build-progress leak).** The
first audit run happened to hit `ensure_image()`'s `is_build_stale()` rebuild
path on the `start --quiet` step (a real rebuild was triggered because the
image's build inputs had changed since it was last built). That path's
`docker compose build --ssh ...` (`do_build()`) prints its full buildkit
progress transcript straight to stdout with no `QUIET` awareness at all —
captured stdout for that run was 8604 bytes of `#N [stage] ...`/`CACHED`/
`exporting to image` lines. This is a genuine, previously-undiscovered
(b)-class leak of the same species as `do_clean_images()`'s, just gated on a
rarer trigger (a stale image) rather than every invocation — the planning
investigation's live-audit gap ("I did not run a live, end-to-end `start
--quiet` stdout capture during planning") is exactly what surfaced it.

Fixed per the task's "third-party command that prints its own result to
stdout" guidance, using the proven redirect-at-call-site pattern from
`src/index.sh`'s delete/clean arms, but `QUIET`-conditional rather than
unconditional (build progress is genuinely useful under verbose, unlike
`docker volume rm`'s pure-noise success line): `ensure_image()` now redirects
`do_build()`'s stdout to `/dev/null` under quiet, and leaves it alone under
`QUIET=0`. `do_build()` itself is untouched, so its own existing unit test
(`Describe 'do_build()'`) needed no changes.

Re-ran the full 7-command audit a third time after the fix, again landing on
the `is_build_stale()` rebuild path (confirmed via stderr: `Image ...
Building` / `Built`) — captured stdout for `start --quiet` was empty (0
bytes), where it had been 8604 bytes before the fix on an equivalent rebuild.
All other six commands remained empty/exact as in the table above. Deleted
the audit instance after each run; no stray containers, networks, or
`.ai-sandbox.*.log` files were left in the worktree (`.ai-sandbox.*.log` is
gitignored regardless).

**Requirement 5 — tightened stale workarounds.** All four named specs'
"preamble leaks" rationale and loosened assertions were replaced:
- `test/integration/web_search_spec.sh` (~62): kept the glob-pattern match
  (live network probe against a real HTTP status, not fixed), dropped the
  stale "preamble" comment, replaced with a comment citing this task's
  end-to-end audit and `exec_transport_spec.sh`'s new regression assertion.
- `test/integration/lan_access_spec.sh` (~64): tightened `should include` to
  `should equal "${expected_lan_cidr}"` — the echoed `AI_SANDBOX_LAN_CIDR` is
  deterministic.
- `test/integration/docker_proxy_teardown_spec.sh` (~133): tightened
  `should include 'tcp://docker-socket-proxy:2375'` to `should equal` the
  same string — the echoed `DOCKER_HOST` is deterministic.
- `test/integration/docker_proxy_start_drift_spec.sh` (~107): the audit
  confirmed `start --quiet` stdout is empty (including on this scenario's own
  rebuild path, per Requirement 3 above), so tightened `The output should be
  present` to `The output should equal ''` and replaced the stale
  "tool-cache/preflight noise" comment.

Ran each of the four individually under the staged HOME
(`AI_SANDBOX_SKIP_PLUGIN_CHECK=1` where the scenario needs it):
- `docker_proxy_teardown_spec.sh`: 10 examples, 0 failures.
- `docker_proxy_start_drift_spec.sh`: 3 examples, 0 failures (this is the
  spec whose tightened `should equal ''` assertion directly exercises the
  Requirement 3 fix on its own rebuild-triggering scenario).
- `web_search_spec.sh`: cannot fully run in this agent environment (live
  public-internet egress probe from a sandboxed session) — ran with
  `AI_SANDBOX_SKIP_EGRESS_NET=1`: 4 examples, 0 failures, 4 skips (all via
  the pre-existing `Skip if` guard). The edited example parses and its
  Skip-if guard fires correctly.
- `lan_access_spec.sh`: cannot fully exercise the tightened exact-match
  example in this agent environment — `compute_lan_cidr()` cannot resolve a
  LAN CIDR for this sandbox's own network interface (`utun9`, a VPN tunnel
  interface with no determinable subnet mask), so the example's own pre-existing
  `Skip if 'host-side LAN CIDR detection did not resolve...'` guard fires,
  exactly the exception the task doc names ("or no LAN CIDR detected"). Ran
  with `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`: 6 examples, 0 failures, 3 skips (the
  tightened example plus two other pre-existing LAN-topology-dependent
  examples); with `AI_SANDBOX_SKIP_EGRESS_NET=1` also set, the two
  network-probe examples that otherwise WARN on this sandbox's own
  egress-timeout behavior (unasserted stdout/stderr from a `curl` that times
  out rather than failing cleanly — pre-existing, unrelated to `--quiet`)
  additionally skip cleanly, for a fully clean 0-failure/5-skip run.
  `shellspec --dry-run test/integration/lan_access_spec.sh`: 6 examples, 0
  failures, confirming the edited example parses.

**Requirement 6 — dedicated positive regression assertion.** Added to
`test/integration/exec_transport_spec.sh` (natural fit: already exercises
`user-exec` against a real instance under this file's own
create/BeforeAll–delete/AfterAll convention): a new
`Describe '--quiet stdout is exactly the forwarded command output
(phase-01-quiet-wiring/002 regression)'` block with one example asserting
`--quiet <name> user-exec zsh -c 'echo hi'` stdout `should equal 'hi'`
exactly. Ran the full file: 29 examples, 0 failures (includes the new
example; the existing signal/TERM-forwarding/exec-shim examples are
unaffected).

**Requirement 7 — ma7T triage.** Ran each individually under the staged
HOME, with `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`:

- `test/integration/container_spec.sh`: 33 examples, 0 failures. One
  pre-existing, unrelated WARNED example ("cannot flush the firewall from
  inside the container (security-001 regression)") — `sudo iptables -F`
  inside the container prints an unasserted "Permission denied (you must be
  root)" line to stderr; the example only asserts `The status should not be
  success` and never asserted on stdout/stderr, so ShellSpec's
  unasserted-output warning-as-failure gate fires. Classification:
  **pre-existing, unrelated to this task** — the example predates this task,
  doesn't touch `--quiet`, and its only fix would be adding a stderr
  assertion the task doc didn't ask for. Two live-egress-probe examples
  ("blocks egress to a disallowed host", "blocks egress to
  registry.npmjs.org...") WARN identically to `lan_access_spec.sh`'s probes
  above under this sandbox's own network restrictions (curl times out rather
  than failing cleanly) — with `AI_SANDBOX_SKIP_EGRESS_NET=1` and
  `AI_SANDBOX_SKIP_SSH_NET=1` set, both skip cleanly via their existing
  `Skip if` guards, along with a third SSH-egress example, leaving only the
  one iptables WARNED example (33 examples, 0 failures, 1 warning, 3 skips).
  Classification: **environmental limitation**, same class as
  `web_search_spec.sh`/`lan_access_spec.sh` above.
- `test/integration/lifecycle_spec.sh`: 6 examples, 0 failures. Clean.
- `test/integration/docker_proxy_spec.sh`: 5 examples, 0 failures. Clean.
- `test/integration/clean_container_spec.sh`: 5 examples, 5 failures — all
  five assert on `~/.claude`/`~/.credentials.json` contents that
  `ensure_clean_slate_credentials()` (`src/credentials.sh`) never populated,
  because that function's real host-Keychain read is denied by this
  dispatched agent session's own permission classifier (captured stderr:
  `stat: cannot stat '.../.claude': No such file or directory`, `jq: error:
  Could not open file .../.claude/.credentials.json`). Classification:
  **expected environmental limitation**, exactly as `CLAUDE.md`'s "Build,
  lint, test" section documents for this file from an agent session — not a
  regression, and not something this task's `--quiet` fixes touch.

**Requirement 8.** Only `src/` and `test/` were edited; `bin/ai-sandbox.sh`
was regenerated via `make build` after every `src/utils.sh` change, never
edited directly.

**Validation summary (all green):**
- `make build`: succeeds (run standalone; also re-verified after every
  `src/utils.sh` edit).
- `make lint`: passes, no new shellcheck disables needed.
- `make test.unit`: 752 examples, 0 failures (run as its own invocation).
- `grep -rn 'Checking docker is running' test/`: no matches — no comment
  anywhere under `test/` claims the line leaks under `--quiet`.

**Assumptions applied.** Task 001 had already landed (confirmed via git log
and by reading the current `src/utils.sh`/`src/options.sh`): `QUIET` readers
were already nounset-safe and `qecho`/`download_tool` already used the robust
verbose test reused here for `do_clean_images()` and the new `ensure_image()`
gate. Docker Desktop was running and the staged-HOME mechanism worked as
documented; the first `instances create` in this session reused an
already-cached image build (no multi-minute wait was needed in practice,
though the harness was prepared for one). The `container_spec.sh`/
`lan_access_spec.sh` live-egress-probe WARN and the `clean_container_spec.sh`
failures were classified as pre-existing/environmental per the task's own
Assumptions section rather than fixed, since fixing either is outside this
task's `--quiet` scope.

**Affected files:** `src/utils.sh`, `test/unit/ai_sandbox_spec.sh`,
`test/integration/web_search_spec.sh`, `test/integration/lan_access_spec.sh`,
`test/integration/docker_proxy_teardown_spec.sh`,
`test/integration/docker_proxy_start_drift_spec.sh`,
`test/integration/exec_transport_spec.sh`,
`plan/phase-01-quiet-wiring/002-fix-quiet-stdout-leaks.md` (this file).
