# Mirror-Mode Auth Integration Coverage

## Purpose and scope

Prove, against a real container, that a mirror-mode instance supplied with a caller-provided
credential actually authenticates — and that an instance without one still boots exactly as it does
today. This is the phase's acceptance evidence; everything before it is placement.

Scope is `test/integration/` plus whatever small support helper the coverage needs. No `src/` or
`docker/` behavior changes: if the test finds a defect, report it rather than fixing it in this
task's diff (or fix it and say so explicitly, if it is a one-line, obviously-correct correction).

The coverage is built in two layers so that it **degrades rather than fails** on a machine with no
token available, which is the normal state of a development or CI host.

## Requirements

### Requirement 1 — layer one: the credential reaches the wire, with no real account

Runnable anywhere Docker is available, using a fake token and no Anthropic account:

- Supply a clearly-fake, obviously-test-only token (e.g. `sk-ant-oat01-TESTONLY-<random>`) through
  the input contract task 001 defined.
- Start a mirror-mode instance under a staged `HOME`
  (`test/integration/support/stage-home.sh`) and a unique instance name
  (`test/integration/support/unique-instance-name.sh`), following the conventions the existing
  integration specs use, including `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`.
- Inside the container, run `claude -p` with `ANTHROPIC_BASE_URL` pointed at a local HTTP sink that
  logs request headers and returns a canned response or a 401 — the same technique
  [the credential-resolution research](../notes/claude-code-credential-resolution.md) used. Run the
  sink inside the container on loopback; confirm the egress firewall does not interfere with
  loopback traffic (and if it does, say so — that is a finding worth reporting).
- Assert the sink observed `authorization: Bearer sk-ant-oat01-TESTONLY-…`. That single assertion
  covers the whole chain: intake, artifact materialization, placement, and Claude Code's own
  resolution picking it up.
- Ensure the environment cannot cheat the result: `ANTHROPIC_API_KEY` and `ANTHROPIC_AUTH_TOKEN`
  must be unset for the container (`docker/docker-compose.yaml` passes `ANTHROPIC_API_KEY` through
  from the host unconditionally, and it outranks the stored credential in headless mode), and
  `CLAUDE_CODE_OAUTH_TOKEN` must be unset unless transport B was chosen.
- Expect to pre-seed Claude Code's onboarding/folder-trust state so a headless run does not stall on
  first-run prompts; the research did this in the config dir's `.claude.json`. Solve it in the test
  fixture, not by changing product behavior.

### Requirement 2 — layer two: a real completion, opt-in

Gated on an explicitly-named environment variable holding a real token (e.g.
`AI_SANDBOX_TEST_CLAUDE_TOKEN`). When it is absent, the example **skips** with a message naming the
variable — never fails, and never silently passes.

When present: start a mirror-mode instance with that token and assert `claude -p '<short prompt>'`
returns a completion rather than `Not logged in` / `Please run /login` / a 401. This is the phase's
acceptance bar, adapted: the phase summary states it as
`claude --agent flow-manager -p '…'`, which additionally requires the Flow plugin, its marketplace,
and its agents — a `flow`-side composition this repository's suite should not depend on. Use a plain
prompt, and note the adaptation in the spec's header comment and the task report.

### Requirement 3 — the no-credential path is unchanged

An assertion that a mirror-mode instance started with **no** credential input still boots, produces
no new host state under `~/.claude`, and emits no error. This is the regression guard for every
existing user of `ai-sandbox`, and it is the cheapest test in the phase.

Include the stray-file assertion here as well, since only an integration test can see it: after the
instance is torn down, the staged `HOME`'s `~/.claude` contains no Docker-created `0644`
`.credentials.json`, and contains only the artifacts the recorded design intends.

### Requirement 4 — hygiene the suite already expects

- Never touch the real host `~/.claude`, `~/.config`, or the real `XDG_CACHE_HOME`. Stage `HOME`
  and, if the artifact path derives from it, `XDG_CACHE_HOME` too.
- Tear down the container and remove the instance in an `AfterAll`, including on failure.
- The fake token must never resemble a real credential in a way that could confuse a reader of CI
  logs; keep `TESTONLY` (or similar) in the literal.
- Follow the existing specs' comment style: a header comment explaining what the file exists to
  prove and why it is shaped as it is.

## Validation

- `make lint` passes over `test/`.
- `make test.integration` passes on a machine with no real token: layer one passes, layer two skips
  with its named-variable message, and the no-credential regression case passes.
- The same run, repeated with the real-token variable set, passes layer two. Report whether this was
  actually exercised; if no real token was available to the implementing agent, say so plainly
  rather than claiming coverage.
- The new spec leaves no container, image, volume, or host file behind: `docker ps -a`,
  `docker volume ls`, and the staged `HOME` are clean afterward.
- `git diff` shows no `src/` or `docker/` changes (or exactly the one-line correction described in
  the report).

## Assumptions

- Tasks 001–003 have landed and merged; the credential path works end to end for the transport that
  was chosen.
- `make test.integration`'s preflight (`status --test-check`) and the staged-`HOME` mechanism behave
  as documented in `CLAUDE.md`; if the staged `HOME` does not cover `~/.claude` mirroring in the way
  this coverage needs, report the gap rather than working around it silently.
- Layer two may be un-runnable in the implementing environment. That is expected and is not a
  reason to weaken layer one.

## References

- [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) — the phase
  summary; its first goal is the acceptance bar this task encodes.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — the local-sink technique, the precedence ladder (why `ANTHROPIC_API_KEY` must be unset), and the
  onboarding pre-seeding the headless runs needed.
- [`001-token-intake-and-transport-decision.md`](./001-token-intake-and-transport-decision.md) — the
  input contract this test drives.
- `test/integration/container_boot_spec.sh` — the closest existing model: a standalone spec that
  boots its own container, with the comment style and lifecycle hooks to follow.
- `test/integration/support/stage-home.sh`, `test/integration/support/unique-instance-name.sh` — the
  isolation helpers the suite already provides.

## Status

**Outcome: succeeded.** Implemented 2026-09-05, against transport **A2** as tasks 001-003 decided
and built. New files only — `git diff` against the pre-task commit shows zero changes to any
`src/`, `docker/`, or existing `test/` file.

### What was built

- **`test/integration/mirror_mode_auth_spec.sh`** *(new)* — the three-layer coverage:
  - **Layer one (Requirement 1, always runs, no real account).** A fresh
    `sk-ant-oat01-TESTONLY-<random>` token is staged via `AI_SANDBOX_CLAUDE_TOKEN_FILE`; the
    instance boots (staged `HOME`, `unique_instance_name()`, `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`); a
    local HTTP sink (below) is `docker cp`'d into the container and started detached
    (`docker exec -d`, root — see the spec's own header for why); `claude -p` runs via
    `user-exec` with `ANTHROPIC_BASE_URL` pointed at the sink, with
    `ANTHROPIC_API_KEY`/`ANTHROPIC_AUTH_TOKEN`/`CLAUDE_CODE_OAUTH_TOKEN` unset for the creating
    invocation (subshell-scoped `unset`, verified separately by a container-side echo assertion).
    The sink's log is asserted to contain `Bearer sk-ant-oat01-TESTONLY-...` — the single assertion
    the task doc calls out as covering intake, artifact materialization, placement, and Claude
    Code's own resolution end to end. A companion example re-probes the same loopback port
    (`docker exec ... python3 socket.create_connection`) as the empirical confirmation that
    `docker/init-firewall.sh`'s unconditional `-o lo -j ACCEPT` does not interfere with the sink
    (code-inspection finding, stated in the spec header); a further example asserts the pre-created
    mount point is `0600`, never a Docker-fallback `0644`.
  - **Layer two (Requirement 2, opt-in).** Gated on `AI_SANDBOX_TEST_CLAUDE_TOKEN` holding a real
    `claude setup-token` value. Absent (the environment this task ran in): the one example
    `Skip`s with a message naming the variable — the setup function itself no-ops before creating
    any container when the variable is unset, so the common case costs nothing. Present: starts a
    mirror-mode instance with that token, runs `claude -p 'Reply with exactly one word and nothing
    else: MIRROR_AUTH_OK'` against the **real** Anthropic API (no `ANTHROPIC_BASE_URL` override),
    and asserts the output contains the marker and neither `Not logged in` nor
    `Please run /login`. **No real token was available in the implementing environment** — layer
    two was exercised only as far as its skip path (see Validation summary below).
  - **Layer three (Requirement 3, regression guard, always runs).** An instance created with
    explicitly no `AI_SANDBOX_CLAUDE_TOKEN_FILE`/`AI_SANDBOX_CLAUDE_CREDENTIALS_FILE` boots, is
    asserted to still be running, emits no `Error`/`warn:` line to the captured startup stderr, and
    — the stray-file assertion the task doc calls for — the shared mount point
    (`${HOME}/.claude/.credentials.json`) is snapshotted (absent, or `exists:<mode>`) before
    creation and re-checked identical after full teardown, plus a standalone assertion that it is
    never left at mode `0644` (the Docker-fallback signature) if it exists at all.
  - **Test hygiene (closing `Describe`).** Greps `docker ps -a` / `docker volume ls` for this
    shellspec process's own `-$$-` PID suffix (embedded in every name `unique_instance_name()`
    mints) so a leftover container or volume from this file specifically fails loudly.
- **`test/integration/support/mirror-mode-auth-sink.py`** *(new)* — the "small support helper" the
  task doc anticipated: a dependency-free (stdlib `http.server`) sink that drains the request body,
  logs the `Authorization` header verbatim to a file, and answers 401 with a small
  Anthropic-error-shaped JSON body. Runs entirely inside the container on `127.0.0.1`.

### Requirement 1 finding — the onboarding-bypass fixture, and why the trust dialog needed none

Reading the shipped `claude` 2.1.261 bundle directly (same technique task 001 used) resolved the
task doc's "pre-seed onboarding/folder-trust state" instruction precisely rather than by
inference:

- **The workspace trust dialog needs no seeding at all.** The bundle's own `-p`/`--print` help text
  states plainly: *"The workspace trust dialog is skipped when Claude is run in non-interactive
  mode (via -p, or when stdout is not a TTY...)"*. Both layers here run exclusively via `-p`, so no
  `projects[<cwd>].hasTrustDialogAccepted` seeding was needed or added.
- **Onboarding is seeded, as insurance.** `seed_onboarding_bypass()` merges
  `{hasCompletedOnboarding: true, autoUpdates: false, bypassPermissionsModeAccepted: false}` into
  the container's `~/.claude.json` before the `claude -p` call — exactly the shape Claude Code's
  **own internal eval harness** uses for a from-scratch config directory (found verbatim in the
  bundle's `ra()` function). Runs as root via plain `docker exec` (no `-u`): `.claude.json` is
  baked into the image by `docker/Dockerfile.base`'s `COPY --from=tool-cache .claude.json ...`
  with no `--chown`, so Docker's default (root:root) ownership applies regardless of the
  Dockerfile's `USER` directives, and only root can unconditionally rewrite it.

### Requirement 1 finding — the egress firewall never touches loopback

`docker/init-firewall.sh` line 139 unconditionally `ACCEPT`s all outbound loopback traffic
(`iptables -A OUTPUT -o lo -j ACCEPT`), applied before any allow-listed destination rule. The
sink's `127.0.0.1`-only listener is therefore never subject to the egress allow-list. Confirmed
both by reading the rule and empirically, via the dedicated "loopback reachability" example (a
second `python3 socket.create_connection` probe against the already-running sink) — no
firewall/loopback interference was observed or needed reporting as a finding.

### Requirement 2 — not exercised beyond its skip path

No real Claude account / `claude setup-token` value was available to the implementing agent in
this environment, and none was fabricated. `AI_SANDBOX_TEST_CLAUDE_TOKEN` was left unset for every
run recorded below; the one example gated on it reported `SKIPPED: no real Claude token available
-- set AI_SANDBOX_TEST_CLAUDE_TOKEN=<claude setup-token value> to exercise layer two`, exactly the
degrade-not-fail behavior Requirement 2 specifies. This is reported plainly rather than claimed as
coverage, per the task doc's own Assumptions.

### Acceptance-bar adaptation (recorded per the task doc's instruction)

The phase summary states the acceptance bar as `claude --agent flow-manager -p '...'`. Both layers
here use a plain `claude -p '<prompt>'` instead: the `--agent flow-manager` form additionally
requires the `flow` plugin, its marketplace, and its agents to be installed and resolvable inside
the container — a `flow`-side composition this repository's own suite has no business depending
on. A plain `-p` invocation exercises exactly what this phase built (credential intake, placement,
and Claude Code's own resolution reaching an authenticated state) without that cross-repository
coupling. Stated in the spec file's own header comment as well as here.

### Validation summary

| check | result |
| ----- | ------ |
| `make lint` | clean (shellcheck across `src/`, `docker/`, `test/`, including both new files); no new `# shellcheck disable` beyond `SC2030`/`SC2031` at the three deliberate env-isolation subshells, each with an inline reason comment |
| `make build` | unaffected (no `src/` changes); regenerates `bin/ai-sandbox.sh` identically |
| `make test.unit` | **657 examples / 0 failures** — unaffected, since no `src/` or `test/unit/` file changed |
| `mirror_mode_auth_spec.sh` run standalone (`HOME=<staged>`, same preflight `make test.integration` uses) | **12 examples, 0 failures, 1 skip** (layer two, as expected with no real token) |
| `mirror_mode_auth_spec.sh` run again inside the **full** `make test.integration` | same result for this file: all examples passed, layer two skipped with its named-variable message |
| stray-file check (layer three) | mount-point presence/mode snapshot identical before and after full create→delete lifecycle in every run observed; never `0644` |
| test-hygiene `Describe` (this file's own leak check) | 0 leftover containers, 0 leftover volumes, in every run observed |
| manual post-run inspection | `docker ps -a` / `docker volume ls` grepped for this file's instance names: empty, both after the standalone run and after the full-suite run; staged `HOME`'s `~/.claude` carries no `.credentials.json` (present neither before nor after) |
| `git diff` | no `src/` or `docker/` changes; no changes to any pre-existing `test/` file — two new files only |

**`make test.integration` (the full target) exited non-zero in the implementing environment**, but
not because of this task's coverage: of 200 total examples (16 failures, 14 warnings, 4 skips),
**zero** failures or warnings are attributable to `mirror_mode_auth_spec.sh` — its own 12 examples
all passed (11 passed, 1 expected skip). The 16 failures are pre-existing and environmental,
concentrated in files this task's diff never touches: `clean_container_spec.sh` (the unrelated
`--clean`/Keychain credential-injection path — `src/credentials.sh` is untouched by this phase by
design), `docker_proxy_spec.sh` / `docker_proxy_dropped_profile_spec.sh` /
`docker_proxy_start_drift_spec.sh` (docker-socket-proxy reachability), `container_spec.sh`
(firewall-rule and SSH-agent-forwarding assertions), and several public-internet reachability
checks in `network_allow_spec.sh` / `web_search_spec.sh` / `lan_access_spec.sh` /
`host_access_spec.sh` (`curl: Connection timed out` — this dispatched-agent environment's network
egress does not behave like the host these specs assume). Since this task's diff adds only two new
files under `test/integration/` and touches nothing these other specs depend on, these failures
cannot be caused by this change; flagged for the manager below rather than fixed, per scope.

### Assumptions relied on

- Tasks 001-003 landed and merged (confirmed: transport A2, the exact input contract, and the
  four-gate teardown all behaved exactly as their own Status sections record).
- `make test.integration`'s preflight and the staged-`HOME` mechanism behaved as documented in
  `CLAUDE.md` — confirmed directly (`./bin/ai-sandbox.sh detail --test-check` passed under the
  staged `HOME` before every run).
- Layer two was un-runnable in the implementing environment (no real token) — expected per this
  task's own Assumptions, and did not weaken layer one.

### Affected source files

- `test/integration/mirror_mode_auth_spec.sh` *(new)*
- `test/integration/support/mirror-mode-auth-sink.py` *(new)*

### Notes for the manager

- **The full `make test.integration` target does not currently exit 0 in this environment**, for
  16 pre-existing, environment-specific reasons unrelated to phase-08 (see Validation summary
  above for the exact file list — clean-slate credential injection, docker-socket-proxy
  reachability, firewall/SSH-agent assertions in `container_spec.sh`, and several public-internet
  reachability probes). None of these files are touched by this task's diff or any of tasks
  001-003's diffs (confirmed by `git diff` on this task's own commit range). Worth a look
  independent of this phase — likely an artifact of the sandboxed dispatch environment's network/
  Keychain/docker-socket posture rather than a real regression, but not something this task's scope
  authorizes fixing.
- Layer two's real-completion path is implemented and was exercised only through its skip branch;
  the manager or a future run with `AI_SANDBOX_TEST_CLAUDE_TOKEN` set is the first opportunity to
  confirm it end to end.
