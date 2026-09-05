# Token Intake And Transport Decision

## Purpose and scope

Give `ai-sandbox` a way to **accept** a Claude Code credential the caller already holds, and settle
**how** that credential is carried into a mirror-mode container. This task owns three things: the
one open verification this phase carries, the transport decision that verification settles, and the
host-side intake plus per-instance artifact that the decision implies.

Scope boundaries, all load-bearing:

- **No credential sourcing.** The token arrives from the caller (`flow-claude`, drawing on its own
  account store per [the credential-source decision](../notes/credential-source-decision.md)).
  Nothing in this task reads the host Keychain, and `src/credentials.sh` is read-only context —
  `ensure_clean_slate_credentials()` stays exactly as it is, scoped to `--clean`.
- **No compose wiring.** This task produces a host-side artifact and a small set of exported
  variables; `002-credential-compose-wiring.md` consumes them. Do not edit any file under `docker/`
  and do not touch `src/index.sh`'s compose-assembly block (lines ~466–530) beyond the single
  intake call site described in Requirement 5.
- **No lifecycle work.** Container-identity labels, config persistence, and `delete`/`clean`
  teardown belong to `003-credential-lifecycle-and-teardown.md`.

The transport decision this task records governs tasks 002–005, so record it explicitly and
completely in the task report, not only in code comments.

## Requirements

### Requirement 1 — settle the open verification

The phase carries exactly one unresolved implementation-level question, and it is resolved *here*,
first, before any design commitment:

> Can a long-lived `claude setup-token` value (`sk-ant-oat01-…`) be served through the
> stored-credential (file) route at all? The stored-credential arm of Claude Code's resolver gates
> on `lx(r?.scopes) && r?.accessToken`, and a synthesized `claudeAiOauth` wrapper around a
> setup-token is unverified.

Method (mirrors the method
[the credential-resolution research](../notes/claude-code-credential-resolution.md) already used, so
its evidence conventions carry over):

1. Read the shipped bundle — host binary `/Users/zane/.local/share/claude/versions/2.1.261`, the
   same 2.1.261 the image's Linux `arm64` binary self-reports — for `D0()` (the scope list the
   `CLAUDE_CODE_OAUTH_TOKEN` route synthesizes), `lx()` (the scope gate), `Ife()` (credential
   materialization), and `Gl()` (the precedence ladder). `D0()` is the authoritative answer to
   "which scopes make a synthesized wrapper pass `lx()`": whatever the proven env route puts there
   is what the file wrapper should carry.
2. Synthesize a `claudeAiOauth` wrapper around a **fake** `sk-ant-oat01-…` string with those
   scopes, **no** `refreshToken` (null or `""` — never a real one, see Requirement 3), and an
   `expiresAt` far enough in the future that no proactive refresh fires. An expired or zero
   `expiresAt` triggers the refresh path and fails with
   `OAuth session expired and could not be refreshed`, which would be a false negative.
3. Run the image's own Linux `claude` headless (`-p`) against a local HTTP sink
   (`ANTHROPIC_BASE_URL=http://127.0.0.1:<port>`) with `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`,
   and `CLAUDE_CODE_OAUTH_TOKEN` all unset, and the wrapper at the resolved credential path. The
   gate passes if the sink observes `authorization: Bearer sk-ant-oat01-…` and no refresh attempt.
4. Do **not** attempt to prove server-side acceptance with a real token. The bearer header the file
   route emits is byte-identical to the one the env route emits, and the env route with a
   setup-token is already proven, so a passing local gate settles the question.

Record the outcome, the exact JSON shape that passed (or failed), and the `D0()` scope list in the
task report. A negative result is a documented outcome, not a failure: it selects transport option
B below.

### Requirement 2 — decide the transport, from a ranked, verified-first list

Three shapes are on the table. Evaluate in order, time-boxed, and stop at the first one that
verifies:

**A1 — per-instance directory bind plus `CLAUDE_SECURESTORAGE_CONFIG_DIR` (evaluate first,
time-boxed).** Bind the per-instance host cache directory into the container at a fixed path and
set `CLAUDE_SECURESTORAGE_CONFIG_DIR` to it. Per the bundle's `A_()`
(`CLAUDE_SECURESTORAGE_CONFIG_DIR` → `CLAUDE_CONFIG_DIR` → `$HOME/.claude`), this relocates *only*
`.credentials.json`, leaving the mirrored `~/.claude` intact as `CLAUDE_CONFIG_DIR`. If it holds,
it dissolves three of the phase's four hard constraints at once: no nested single-file bind, so no
`EBUSY`/in-place-write dependency and no rename-replace hazard; no mount point to pre-create in the
host's `~/.claude`, so no stray `0644` file; and the refresh staging file
`.credentials.json.tmp.<8 hex>` plus both lock files (`.storage-write`, `.oauth_refresh.lock`)
resolve inside the per-instance directory rather than the real host `~/.claude`, removing the
transient-plaintext-token-on-the-host exposure entirely. It is also worth noting that
`CLAUDE_SECURESTORAGE_CONFIG_DIR` set at the container level *pins* credential storage even if an
in-container caller redirects `CLAUDE_CONFIG_DIR` (which `flow-claude` does for its shadow config) —
the same pinning `flow-claude` relies on today on the host.

This shape is **not** covered by the existing research. Verify it directly: relocation of the
credential file, relocation of the temp/lock files, that the mtime-poll push channel (`xfe()`)
still follows the relocated path, and that the mirrored `~/.claude` is not written for credentials
at all. Time-box the check. If any part is unclear, **stop and fall back to A2** rather than
expanding scope — A2 is fully verified end to end and is the phase's decided shape.

**A2 — nested single-file bind (the verified fallback, and the phase's decided shape).** A `0600`
per-instance file bind-mounted over `${HOST_HOME}/.claude/.credentials.json`, verified end to end
against the real image. Choosing A2 means adopting **all four** hard constraints, which task 002
implements and which must be restated in code comments where an implementer will see them:

- Any host-side writer of the bind source writes **in place** (`> file`, or
  `open`+`truncate`+`write`) — never `mktemp` + `mv`. A host-side rename-replace while the container
  is live leaves the mount root at `…//deleted` and the container path permanently `ENOENT`. This is
  the *opposite* of the `mktemp`-then-move idiom used elsewhere (`src/utils.sh` line ~957,
  `src/status.sh` line ~23) and of `flow-claude`'s deliberate `account-config.sh` atomic-write
  contract, so it cannot be left implicit.
- The mount point must exist in the mirrored `~/.claude` before the container starts, or Docker
  creates it on the host and leaves a stray empty `0644` file behind after the container exits.
- The mirrored `~/.claude` must stay writable (not `:ro`): the refresh stages its temp file and both
  lock files in the *target's* directory, and `EROFS` there is rethrown rather than falling back.
- `rename()` over the bind returns `EBUSY`, which is in Claude Code's own fallback set
  (`{EXDEV, EPERM, EEXIST, EBUSY}`), so its write degrades transparently to an in-place
  truncate-and-rewrite. This is *why* A2 works; record it as a load-bearing dependency on observed
  behavior of Claude Code 2.1.261, not as a coincidence.

**B — `CLAUDE_CODE_OAUTH_TOKEN` (only if Requirement 1 fails).** Proven to work interactively with
no approval prompt, but it is mutually exclusive with the file route in a way that matters: setting
it disables the credentials-file watcher outright (`uvt()`), and with it the live host→container
push channel a file route gets for free. It is also non-refreshable — on a 401 the client keeps the
supplied token and tells the user to restart with a fresh one. If B is chosen, the `docker inspect`
/ `/proc/1/environ` exposure of a compose `environment:` value must be **stated**, not assumed away;
`flow-claude`'s host-side command-prefix trick has no compose analogue. Evaluate, and record,
whether the token is better set on the in-container `claude` invocation by the caller than on the
container by `ai-sandbox`.

A1 and A2 are variants of one route and are decided the same way for tasks 002–005; B changes what
task 002 builds. Never combine a file route with `CLAUDE_CODE_OAUTH_TOKEN` — the env var silences
the file watcher.

### Requirement 3 — never duplicate a refresh token

The artifact this task writes must not carry a real `refreshToken` under any transport. Claude
Code's `invalid_grant` handler (`UUe()`) wipes the losing credential store to
`{accessToken:"", refreshToken:"", expiresAt:0}`, so two independent refreshers sharing one refresh
token means one of them is silently logged out. The phase exists partly to avoid exactly this. A
`setup-token` has no refresh token to duplicate, which is the point; if a future caller ever hands
over a full `claudeAiOauth` object, this code strips `refreshToken` rather than passing it through.

### Requirement 4 — the input contract

Define exactly one primary input by which the caller supplies the token, and record its name and
shape verbatim in the task report — the `flow` side consumes this contract.

Requirements on whatever is chosen:

- The token must never appear in `ai-sandbox`'s own argv (so: not a `--flag value` carrying the
  token itself). A flag naming a *file* that holds the token is acceptable; the token value itself
  is not.
- Under transports A1/A2 the token must **not** be re-exported into the compose environment — the
  launcher reads it and writes the per-instance artifact, and it never reaches `docker inspect`.
- The existing precedent is `AI_SANDBOX_CREDENTIALS_JSON_B64` (an exported env var consumed by
  `docker/docker-compose.claude-auth.yaml`). Follow the naming shape (`AI_SANDBOX_*`), not
  necessarily the transport.
- Weigh a direct env var (e.g. `AI_SANDBOX_CLAUDE_TOKEN`, set as a command prefix by the caller)
  against a file-path input (e.g. `AI_SANDBOX_CLAUDE_TOKEN_FILE`). The file input keeps the secret
  out of the launcher's own environment; the env var is simpler and matches how `flow-claude`
  already injects tokens. Pick one, state why, and note whether the other is worth adding later.
- Validate the value: a non-empty, single-line, plausibly-shaped token. Reject with the fail-closed
  error of Requirement 6 when the input is present but unusable.

### Requirement 5 — materialize the per-instance artifact

- Write the credential to the **existing** per-instance host cache directory,
  `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/` — the same directory
  `src/index.sh` line 462 already creates for `docker-compose.generated.yaml`. Use a stable
  filename so the path is derivable by tasks 002 and 003 from `SANDBOX_NAME` alone.
- Mode `0600`, created with that mode (do not create-then-`chmod` and leave a window).
- **Write in place.** Even if transport A1 is chosen, where rename-replace is safe, write in place
  anyway: it costs nothing, keeps one rule for every writer of this file, and preserves the
  live-push channel semantics if the transport is ever revisited.
- Put the new code in its own module, `src/claude-credentials.sh`, sourced from `src/index.sh`'s
  header block alongside `source ./credentials.sh`. Do not extend `src/credentials.sh` — keeping
  the Keychain path and this path in separate files is what makes the `--clean` boundary legible.
- The intake call site in `src/index.sh` goes **before** the compose-assembly phase (the same
  reason `ensure_clean_slate_credentials()` runs at line ~453: the compose-file list is fixed
  immediately after, and a later decision cannot affect it). Gate it on the same condition as the
  mirror-`~/.claude` bind — `CLEAN_SLATE != true` — plus the per-instance commands that can start a
  container (`start`, `enter`, `create`, `up`, `fix-ssh`), matching the existing guard's command
  set and its `fix-ssh` rationale.
- Export the results task 002 needs (e.g. the artifact path, and/or the token value for transport
  B) as clearly-named `AI_SANDBOX_*` variables, and export nothing secret unless transport B was
  chosen.

### Requirement 6 — fail closed, without regressing today's default

Two distinct cases; do not conflate them:

- **Input present but unusable** (empty, unreadable file, malformed token): hard error, non-zero
  exit, before any container is started. The message names what was expected and what was wrong. It
  must not silently fall back to any host Keychain extraction, and must not start a container that
  will die at `/login`.
- **No input at all**: this is the overwhelmingly common case for every existing `ai-sandbox` user,
  and it must behave **exactly as it does today** — no error, no warning noise on every launch, no
  new host state. The phase summary's "fail closed when no token is supplied" is a statement about
  `flow`'s `--sandbox` mode, whose remedy (`flow-claude setup` has not been run) is a `flow`-side
  check recorded in the phase's feedback outputs; `ai-sandbox` cannot know whether a caller
  *intended* to supply a token. Do not invent an `ai-sandbox`-level error for an absent input.

Also decide and implement the `--clean` interaction: `--clean` forces static mode and has its own
credential path. A token supplied alongside `--clean` must not silently do nothing — warn clearly
(preferred) or error — and clean-slate behavior itself must not change.

### Requirement 7 — unit coverage

Add `shellspec` coverage in `test/unit/ai_sandbox_spec.sh` (or a new spec file if the existing one
is the wrong home) for: input validation accept/reject cases, the fail-closed message and exit
status, the derived artifact path, the `0600` mode, the in-place write (the file's inode is
unchanged across a second write), and the no-input path leaving no artifact and no error.

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`); any new `# shellcheck disable`
  carries an inline reason comment.
- `make build` regenerates `bin/ai-sandbox.sh` and the new module is present in the rollup. Never
  edit `bin/ai-sandbox.sh` directly.
- `make test.unit` passes, including the new cases from Requirement 7.
- A second write to the artifact path leaves the inode unchanged (`stat -f %i` on macOS) —
  the in-place-write contract, asserted mechanically rather than by inspection.
- `git diff` shows **no** change to `src/credentials.sh`, none to `docker/`, and none to
  `src/index.sh`'s compose-assembly block other than the single intake call site.
- An invocation with no credential input produces byte-identical `docker compose config` output to
  the pre-change build for the same instance and flags (the no-regression check that matters most
  for existing users).
- `AI_SANDBOX_CLEAN_SLATE=true` / `--clean` invocations behave as before, and the decided
  supplied-token-under-`--clean` behavior is covered by a test.
- The task report records: the Requirement 1 verification outcome and the exact JSON shape used, the
  `D0()` scope list, the chosen transport with the reasons the other two were not chosen, and the
  final input contract (name, shape, and the in-place-write constraint on any host-side writer) in a
  form the manager can hand to the `flow` side verbatim.

## Metadata

architectural_impact: true

## Assumptions

- Docker Desktop is available and the `ai-sandbox` image can be built or is already built, so the
  Requirement 1 verification can run against the image's own Linux `claude`.
- No real Claude account credential is needed: every verification in this task uses fake token
  strings against a local HTTP sink.
- The host running this task is Keychain-only (`~/.claude/.credentials.json` does not exist), which
  is the case the A2 mount-point hazard is about. Leave the host's `~/.claude` exactly as found.

## Checkpoint hints

- After the Requirement 1 verification lands and the transport is decided (before writing
  production code).
- After `src/claude-credentials.sh` exists and is sourced, with intake and validation working.
- After the fail-closed path and its message.
- After unit tests pass.

## References

- [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) — the phase
  summary; its "Goals" section is the acceptance bar this task's decision has to satisfy.
- [`plan/notes/credential-source-decision.md`](../notes/credential-source-decision.md) — why the
  token comes from `flow-claude`'s own account store and never from the host Keychain session. Read
  its "Consequences for task design" section first.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — the precedence ladder, the `A_()`/`Sx()` path resolution this task's option A1 turns on, the
  refresh write path and its `EBUSY` in-place fallback, the `uvt()` watcher gate, and the
  `invalid_grant` store-wipe hazard. Every constraint above traces to a section here.
- [`plan/notes/credential-at-rest-decision.md`](../notes/credential-at-rest-decision.md) — the
  ephemeral per-instance file shape, still standing; only the file's content changed.
- `src/credentials.sh` — read to confirm the boundary, not to extend.
- `src/index.sh` lines ~431–479 — the existing credential-snapshot guard (and its `fix-ssh`
  rationale) plus the compose either/or the intake call site sits above.
