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
