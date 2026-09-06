# Credential Transport Documentation

## Purpose and scope

Document what phase 8 shipped: the user-facing at-rest-secret tradeoff in `README.md`, the mechanism
in `docs/architecture.md`, and — for the manager to relay — the three items the `flow` side needs
back from this phase.

The security tradeoff belongs where a user will actually find it, not only in a code comment. That
is the point of this task: the phase deliberately places a plaintext token on disk and makes a
container authenticate as a *different account* than the host, and a user who has not read the plan
must be able to learn both facts from the project's own documentation.

Scope is documentation and the task report. Do not change behavior. `docs/architecture.md`'s
system-level reconciliation across phases 5–9 is phase 10's job
([`plan/phase-10-doc-updates/001-update-architecture-docs.md`](../phase-10-doc-updates/001-update-architecture-docs.md));
this task owns phase 8's own sections, written accurately enough that phase 10 has nothing to
correct.

**Document what shipped, not what was planned.** Read tasks 001–004's task docs and their merged
diffs first; the transport decision task 001 recorded determines which facts below are true.

## Requirements

### Requirement 1 — the `README.md` tradeoff statement

A user-facing statement covering, at minimum:

- **A plaintext token is written to a per-instance host cache directory**
  (`${XDG_CACHE_HOME:-~/.cache}/ai-sandbox/<instance>/`), at mode `0600`, for the life of the
  instance, and is removed by `delete` / `clean`.
- **Container and host authenticate as different accounts, by design.** This is not an incidental
  detail — it is the reason the design is safe. A copied credential would share a refresh token, and
  Claude Code wipes the losing store to empty on `invalid_grant`, silently logging the other side
  out. State the consequence a user will actually notice: usage, history, and session state in the
  container belong to a different account than the host's.
- **Whatever transient host-side exposure the shipped transport actually has.** Under the nested
  single-file bind (transport A2), a token refresh briefly stages a `0600`
  `.credentials.json.tmp.<8 hex>` file inside the real host `~/.claude` before unlinking it, and the
  mount point itself is a zero-length `0600` file `ai-sandbox` creates there. Under transport A1
  those files land in the per-instance directory instead and the real `~/.claude` is untouched —
  in which case say *that*, and do not restate a hazard that did not ship. Under transport B, the
  token is visible to anyone who can run `docker inspect` and to every process in the container via
  `/proc/1/environ`; that must be stated outright.
- **How to supply a token** — the input contract task 001 defined, with its exact name and shape,
  and the note that `ai-sandbox` never sources a credential itself.
- **What happens when no token is supplied**: unchanged behavior, no error — and, when the input is
  supplied but unusable, the fail-closed error.
- **The `ANTHROPIC_API_KEY` gotcha**: `docker/docker-compose.yaml` passes the host's
  `ANTHROPIC_API_KEY` into every container, and Claude Code prefers it over the placed credential
  outright in headless mode (and prompts for approval interactively). A user with that variable
  exported will not be using the credential they think they are.

Place it where a user looking for security implications will find it, alongside the existing
credential/`--clean` material rather than in a new orphan section. Keep it in the README's voice and
respect [README Document Standards](flow-mcp:d) — the README is a user document, not a design note;
link to `docs/architecture.md` for the mechanism.

### Requirement 2 — the `docs/architecture.md` mechanism section

Document the mechanism as built:

- Where the credential comes from (a caller-supplied token; `ai-sandbox` never sources one) and the
  explicit boundary with `src/credentials.sh`'s `--clean`-only Keychain extraction, which this phase
  deliberately did not touch or extend.
- The per-instance artifact: path, mode, in-place-write contract, and why rename-replace is
  forbidden for any host-side writer while a container is live (`…//deleted` mount root, permanent
  `ENOENT` inside the container). This is the opposite of the atomic-write pattern used elsewhere in
  this codebase and in `flow-claude`'s `account-config.sh`, so state it as an explicit exception.
- The compose fragment, the mirror-mode/clean-slate selection that is no longer an either/or, and
  the fact that `04-write-credentials` remains clean-slate-only.
- Why the design works: `rename()` over the bind returns `EBUSY`, which is in Claude Code's own
  fallback set, so its credential write degrades to an in-place truncate-and-rewrite (transport A2);
  or `CLAUDE_SECURESTORAGE_CONFIG_DIR` relocating only `.credentials.json` (transport A1). Name the
  Claude Code version the behavior was observed against.
- The container-identity label and the config-record dimension task 003 added, including why the
  label carries presence rather than the token or a fingerprint of it.
- The teardown story, including the cross-instance decision task 003 recorded.
- **`### Config persistence and restore`** (line ~758) needs revision regardless: it models
  `AI_SANDBOX_CONFIG_B64` on the `AI_SANDBOX_CREDENTIALS_JSON_B64` pattern, and this phase changes
  what that pattern covers.

### Requirement 3 — the `flow`-side feedback, consolidated in the task report

Not documentation in this repository — items the manager relays to the `flow`-side redesign. State
all three explicitly and completely in the task report, drawing on what actually shipped:

1. **A new, real prerequisite for `--sandbox`: `flow-claude setup` must have been run.** Sandbox
   mode now depends on `flow-claude`'s own account store holding a usable token. The
   `sandbox-launch-mode` / instance-lifecycle design must check for a configured account and report
   its absence clearly — pointing at `flow-claude setup` — rather than letting the launch proceed to
   an `ai-sandbox`-side fail-closed error or a container that dies at `/login`. `ai-sandbox` cannot
   produce that message itself: it cannot distinguish "caller has no account" from "caller never
   intended to supply a token".
2. **The exact input contract**: the flag or environment-variable name, its shape, the file-vs-env
   transport, and the in-place-write constraint on any host-side writer of the bind source — which
   contradicts `account-config.sh`'s deliberate `mktemp`+`mv` atomic-write contract and therefore
   cannot be left implicit.
3. **Whether the Flow profile still needs `optional_env: [ANTHROPIC_API_KEY]`** as its documented
   authentication path, and whether "authentication is an unsolved external dependency" can be
   struck from `flow`'s external-dependency risk register. Give a recommendation, with the
   `ANTHROPIC_API_KEY`-precedence caveat from Requirement 1 attached.

### Requirement 4 — verify before asserting

Every factual claim in both documents is checked against the merged code, not against this plan.
Where the implementation diverged from what the phase summary anticipated, the shipped behavior is
authoritative; note the divergence in the report rather than documenting the plan.

## Validation

- Every statement in the new `README.md` and `docs/architecture.md` text is traceable to merged
  code; list the checks performed in the report (file paths and greps, not assertions of diligence).
- Markdown conforms to [`markdown/markdown-design-standards.md`](flow-mcp:d/J2) and
  [`markdown/markdown-style-standards.md`](flow-mcp:d/ZM): sentence-case section titles, no
  frontmatter added, language tags on code blocks, repo-relative internal links, inline links rather
  than "see"-style pointers.
- All internal links resolve; the README links to the architecture section rather than duplicating
  it.
- No example token in either document could be mistaken for a real credential.
- `grep -rn --include='*.md' 'credentials\|CLAUDE_CODE_OAUTH_TOKEN\|\.credentials\.json' README.md
  docs/` surfaces no surviving statement that contradicts the merged implementation — in particular
  no claim that credentials require `--clean`.
- `make lint` passes (documentation-only changes should not affect it, but the phase may have
  touched `src/` alongside).
- The task report contains the three `flow`-side items in a form the manager can relay verbatim.

## Assumptions

- Tasks 001–004 have landed and merged; their task docs and diffs are readable from this worktree.
- Phase 10 will reconcile the architecture document across all of phases 5–9 afterwards. Write
  phase 8's sections so that phase 10 has nothing to correct, and do not attempt phases 5–7 or 9's
  edits here.

## Checkpoint hints

- After the `README.md` tradeoff statement.
- After the `docs/architecture.md` mechanism section, including the `Config persistence and restore`
  revision.
- After the verification sweep of Requirement 4.

## References

- [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) — the phase
  summary; its "Outputs" section lists the three `flow`-side feedback items verbatim.
- [`plan/notes/credential-source-decision.md`](../notes/credential-source-decision.md) — the
  separate-accounts rationale, which belongs in the architecture doc and not only in the plan.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — every empirical claim the documentation makes about Claude Code's behavior, with the version it
  was observed against.
- [`plan/phase-10-doc-updates/001-update-architecture-docs.md`](../phase-10-doc-updates/001-update-architecture-docs.md)
  — the later reconciliation pass, and the architecture-doc sections it expects this phase to have
  covered.
- Tasks [001](./001-token-intake-and-transport-decision.md),
  [002](./002-credential-compose-wiring.md), [003](./003-credential-lifecycle-and-teardown.md), and
  [004](./004-mirror-mode-auth-integration-coverage.md) — the shipped behavior this documents.

## Status

**Outcome: succeeded.** Implemented 2026-09-05. Read tasks 001–004's task docs (including their
`## Status` sections) and their merged diffs in this worktree before writing anything; every factual
claim below traces to the merged code, not to the phase plan.

### Requirement 1 — the `README.md` tradeoff statement

Added a new top-level `## Claude Code credentials in sandbox mode` section to `README.md`
(placed after the identity-mirroring cluster — Config isolation / Playground isolation / Concurrency
invariant — and before `## SSH agent forwarding`, following the existing `## <Topic>` + `### Security
caveat` pattern already used by `## Docker access` and `## Network access`). No existing
"credential"/`--clean` section existed anywhere in `README.md` to fold this into — `--clean` was
previously documented only in `src/help.sh`'s CLI help text, not in the README — so this is the
README's first treatment of Claude Code authentication; the new section is the natural home for all
such material going forward. Covers, at minimum: how to supply a credential
(`AI_SANDBOX_CLAUDE_TOKEN_FILE`), the unchanged no-input behavior, the fail-closed error on an
unusable input, the per-instance `0600` at-rest location and its removal by `delete`/`clean`, the
separate-accounts-by-design model and its user-visible consequence, the transport-A2 transient
host-side exposure (the `.tmp.<8 hex>` refresh-staging file and the pre-created zero-length mount
point, with a pointer to the architecture doc for exactly when the mount point can outlive an
instance), the `--clean` interaction, and — in its own `### Security caveat` subsection — the
`ANTHROPIC_API_KEY` precedence gotcha and the plaintext-at-rest tradeoff stated outright. Links to
`docs/architecture.md`'s new mechanism section rather than duplicating it.

### Requirement 2 — the `docs/architecture.md` mechanism section

Added a new `### Mirror-mode Claude credentials` subsection under `## Key design decisions`,
positioned immediately before `### Config persistence and restore` (which references the credential
dimension). Covers: where the credential comes from and the explicit, deliberately-not-extended
boundary with `src/credentials.sh`'s `--clean`-only Keychain path; the per-instance artifact (path,
mode, exact JSON shape, and why each field is shaped the way it is); the write-in-place contract and
why it's the opposite of this codebase's own `mktemp`+`mv` convention (`src/utils.sh`,
`src/status.sh`) and of `flow-claude`'s `account-config.sh`; the compose fragment and the
no-longer-either/or mirror/clean-slate selection, including that `04-write-credentials` stays
clean-slate-only; why the design works (the `EBUSY` fallback in Claude Code's own write-retry set,
explicitly named as a **Claude Code 2.1.261**-specific dependency, not an inferred guarantee) and why
the verified-but-rejected A1 alternative (`CLAUDE_SECURESTORAGE_CONFIG_DIR`) was not chosen; the
mount-point pre-creation and stray-`0644`-file hazard; the `ai.sandbox.claude-credentials`
presence-only container-identity label and the `claude_credentials` eleventh config-record field; the
full teardown story including the cross-instance decision and the "left behind permanently" outcome
task 003 flagged as the behavior this task documents; and the `ANTHROPIC_API_KEY` precedence gotcha.

Also revised `### Config persistence and restore` regardless, per the task doc's explicit instruction
that it needed revision either way: the field enumeration now lists `claude_credentials` as the
additive eleventh field (was ten), `restore_saved_config()`'s "rehydrates all ten input globals" is
now eleven, `running_config_matches()`'s label enumeration now includes
`ai.sandbox.claude-credentials` (nine additional derived labels is now ten), and a new sentence notes
that the `AI_SANDBOX_CREDENTIALS_JSON_B64` pattern `AI_SANDBOX_CONFIG_B64` was modeled on now covers
only the clean-slate path, since mirror mode's own credential uses an unrelated, file-bind-based
mechanism.

**`ai.sandbox.mounts` was already present in the `running_config_matches()` label list** by the time
this task ran (added by `584c2fe`, a phase-07 task that merged after task 003 wrote its note) — the
independent gap task 003 flagged from phase-07/004 was already closed, so no action was needed there.

### Requirement 3 — the `flow`-side feedback (verbatim for the manager to relay)

1. **A new, real prerequisite for `--sandbox`: `flow-claude setup` must have been run.** Sandbox mode
   now depends on `flow-claude`'s own account store holding a usable token. The
   `sandbox-launch-mode` / instance-lifecycle design must check for a configured account and report
   its absence clearly — pointing at `flow-claude setup` — rather than letting the launch proceed to
   an `ai-sandbox`-side fail-closed error or a container that dies at `/login`. `ai-sandbox` cannot
   produce that message itself: it cannot distinguish "caller has no account" from "caller never
   intended to supply a token".
2. **The exact input contract**, as tasks 001–002 built and shipped it:
   `AI_SANDBOX_CLAUDE_TOKEN_FILE=<absolute path>` — a regular, readable file whose single non-blank
   line is a `claude setup-token` value (`sk-ant-oat01-…`, matched against
   `^sk-ant-[A-Za-z0-9_-]+$`, 20–4096 characters). The token value itself must never be an
   `ai-sandbox` input in any other form: not in argv, not as a shell variable. **In-place-write
   constraint on any host-side writer of the bind source**: write with `> file` or
   `open`+`truncate`+`write`, **never** `mktemp` + `mv` — a host-side rename-replace while the
   container is live leaves the mount root at `…//deleted` and the container path permanently
   `ENOENT`. This directly contradicts `account-config.sh`'s deliberate `mktemp`+`mv` atomic-write
   contract, so `flow-claude`'s own writer of this file (if it ever writes the artifact directly
   rather than only supplying the token) cannot reuse that pattern here.
3. **`optional_env: [ANTHROPIC_API_KEY]` and the external-dependency risk register.**
   Recommendation: the Flow profile can now drop `optional_env: [ANTHROPIC_API_KEY]` as *the*
   documented authentication path for sandbox mode — `AI_SANDBOX_CLAUDE_TOKEN_FILE` is now the
   primary, working path, and "authentication is an unsolved external dependency" can be struck from
   `flow`'s external-dependency risk register on that basis. Caveat attached, from Requirement 1:
   `ANTHROPIC_API_KEY` is still passed into every container from the host environment
   (`docker/docker-compose.yaml`), and Claude Code's precedence ladder prefers it over the placed
   credential outright in headless (`-p`) mode (and prompts for approval interactively) — so if
   `ANTHROPIC_API_KEY` remains listed as `optional_env` anywhere in the Flow profile or its
   documentation, a user who exports it will silently *not* use the credential
   `AI_SANDBOX_CLAUDE_TOKEN_FILE` staged, with `ai-sandbox`'s own stderr warning being the only signal.
   If the profile intends `AI_SANDBOX_CLAUDE_TOKEN_FILE` to be the primary path, `flow` should
   consider actively unsetting/not-forwarding `ANTHROPIC_API_KEY` for sandbox launches, or otherwise
   documenting the precedence loudly, rather than merely listing it as one more optional env var among
   others.

### Requirement 4 — verification sweep

Every factual claim in both documents was checked against the merged worktree, not the plan. Checks
performed (paths and greps, not diligence assertions):

- Read `src/claude-credentials.sh` in full (all 765 lines) and cross-checked every documented
  behavior against its code and header comments.
- Read `src/index.sh`'s credential-intake block (~lines 480–625), the config-record assembly
  (~lines 225–320), and the `COMPOSE_FILES` assembly (~lines 564–625).
- Read `docker/docker-compose.claude-credentials.yaml`, `docker/docker-compose.mirror-claude.yaml`,
  and `docker/docker-compose.yaml`'s `labels:` block (confirmed neither bind carries `:ro`, confirmed
  the exact label text and its position in the label block, confirmed `ANTHROPIC_API_KEY` passthrough
  at `docker-compose.yaml:177`).
- `grep -n 'CLAUDE_CREDENTIALS' src/utils.sh` — confirmed `restore_saved_config()` rehydrates it
  (line 1166) and `running_config_matches()` compares it (line 1292), and read the surrounding header
  comments.
- `grep -n 'AI_SANDBOX_CREDENTIALS_JSON_B64' src/credentials.sh docker/docker-compose.claude-auth.yaml
  docker/rootfs/etc/cont-init.d/04-write-credentials` — confirmed the clean-slate mechanism is
  untouched and disjoint from the new one.
- `grep -n -i 'ten \|nine \|eight \|tenth\|ninth\|eighth' docs/architecture.md` (post-edit) — confirmed
  no other stale field-count reference survived besides the ones this task updated.
- `git log --oneline -- docs/architecture.md` — used to confirm the `ai.sandbox.mounts` label-list gap
  task 003 flagged had already closed via a later phase-07 merge (`584c2fe`), before deciding not to
  touch it.
- `grep -rn --include='*.md' 'credentials\|CLAUDE_CODE_OAUTH_TOKEN\|\.credentials\.json' README.md
  docs/` — reviewed all 48 matches; none contradicts the merged implementation and none claims
  credentials require `--clean`.
- `grep -n 'sk-ant-' README.md docs/architecture.md` — the only two example-token strings are
  `sk-ant-oat01-…` (ellipsis, in prose) and a JSON example with an explicit `<the supplied token>`
  placeholder; neither could be mistaken for a real credential.
- `make lint` — clean (shellcheck across `src/`, `docker/`, `test/`; unaffected by this docs-only
  change, run anyway per the task's Validation).

### Affected files

- `README.md` — new `## Claude Code credentials in sandbox mode` section (with a `### Security
  caveat` subsection).
- `docs/architecture.md` — new `### Mirror-mode Claude credentials` subsection, plus revisions to
  `### Config persistence and restore`'s field enumeration, restore-count, and
  `running_config_matches()` label enumeration.
- `plan/phase-08-mirror-mode-credentials/005-credential-transport-documentation.md` — this file.

### Assumptions relied on

Both `## Assumptions` held: tasks 001–004 were confirmed landed and merged (their `## Status`
sections and diffs were read from this worktree), and phase 10's later reconciliation pass is left to
cover phases 5–7 and 9 — this task wrote only phase 8's own sections, accurately enough that phase 10
should find nothing here to correct (per the task doc's own framing).

### Flagged for the manager

- `src/help.sh`'s CLI help text (the `--clean` line and the global `Environment:` block) does not
  mention `AI_SANDBOX_CLAUDE_TOKEN_FILE` at all. This task's scope is `README.md`/`docs/architecture.md`
  plus the task report, so `src/help.sh` was left untouched; worth a follow-up so the in-CLI help text
  and the README stay in sync.
- No other documentation gaps were found beyond the three the prior tasks handed off (all three are
  addressed above); no new drift was introduced by tasks 001–004 that this sweep could find.
