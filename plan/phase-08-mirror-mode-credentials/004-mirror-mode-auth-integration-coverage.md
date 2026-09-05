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
