# Decision: which credential source feeds the container

## Context

`claude-code-credential-resolution.md` surfaced a serious risk in the originally-chosen shape
(an ephemeral per-instance file, populated from the host's live default Keychain-backed
session): OAuth refresh-token rotation means a refresh by either the host session or the
container's copy can invalidate the other's copy, and Claude Code's own `invalid_grant` handler
(`UUe()`) silently wipes the losing credential store to empty — a real risk of silently logging
the user out of their actual host Claude Code session.

Separately, `flow-claude` already has its own isolated, at-rest, file-based multi-account
credential store (`account-config.sh`, used today for `--account`) whose tokens are never
derived from or shared with any live host Keychain session — `claude-code-credential-resolution.md`
confirmed `ensure_clean_slate_credentials()`'s `security find-generic-password` Keychain
extraction cannot even see these tokens, i.e. the two stores are already fully independent.

## Answer

**Require a dedicated `flow-claude` account for sandbox mode.** Sandbox mode always draws its
container credential from `flow-claude`'s own account store — auto-provisioning one via the
existing `flow-claude setup` wizard when none exists — and never touches or copies the host's
live default Keychain session. This eliminates the refresh-token collision risk entirely (the
two sessions are genuinely independent accounts/tokens, not copies of one), and needs no new
Keychain-extraction machinery at all: this phase becomes plumbing an already-stored,
already-at-rest-accepted token into the container (as the ephemeral per-instance file per
`credential-at-rest-decision.md`, or as `CLAUDE_CODE_OAUTH_TOKEN`), not a new credential-sourcing
feature.

## Consequences for task design

- The "at-rest secret" tradeoff decided in `credential-at-rest-decision.md` (ephemeral
  per-instance file) still stands, but the *content* of that file is now a `flow-claude`
  account-store token, not an extraction from the host Keychain.
- `src/credentials.sh`'s existing `ensure_clean_slate_credentials()`/Keychain-extraction path
  is **not** the mechanism this phase builds on — that code remains scoped to `--clean`'s
  existing use case. This phase's real dependency is on `flow-claude`'s own
  `account-config.sh`/shadow-config mechanism (a `flow`-side concern) to supply a token; the
  `ai-sandbox`-side work is limited to accepting and correctly placing whatever token
  `flow-claude` hands it (file bind and/or env var), plus the refresh-write-path constraints
  `claude-code-credential-resolution.md` already documented (write in place, never
  rename-replace; be aware the refresh temp/lock files land in the mounted directory containing
  the target file).
- If the user never runs `flow-claude setup` / has no account configured, sandbox mode should
  fail closed with an actionable message (e.g. "sandbox mode requires a flow-claude account —
  run `flow-claude setup`"), not silently fall back to any host Keychain extraction.
- Flag for the `flow`-side redesign: sandbox mode now has a real prerequisite —
  `flow-claude setup` must have been run — which the `sandbox-launch-mode` / instance-lifecycle
  design (already flow-managed/auto-created per `sandbox-instance-lifecycle-decision.md`) needs
  to check and report clearly.
