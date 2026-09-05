# Mirror Mode Credentials

## Purpose and scope

Phase 8 of the federated `flow-claude-ai-sandbox` plan. It gives a **mirror-mode** container a
working Claude Code authentication path — one that does not require `--clean`, which today is the
only way to get credentials in and which drops the mirrored `~/.claude` that the whole plugin and
skill ecosystem depends on. The two are mutually exclusive as `ai-sandbox` stands, which is why a
container that resolves the `flow` plugin, loads its 23 skills and 12 agents, and finds
`flow-manager` still dies at `Not logged in · Please run /login`.

## Goals

- **A mirror-mode container reaches an authenticated `claude` with no `--clean` and no manual
  in-container `/login`.** The acceptance test is the one the prior research stopped at:
  `claude --agent flow-manager -p '…'` inside a mirror-mode container returns a completion rather
  than `Not logged in`.
- **Without newly persisting a plaintext credential on the host as a side effect.** This is the
  crux of the phase, and the reason it is not a two-line gate change. In mirror mode
  `docker-compose.mirror-claude.yaml` bind-mounts the host `~/.claude` read-write, and the
  existing container-side writer targets `${HOST_HOME}/.claude/.credentials.json` — which in
  mirror mode *is the host path*. Simply un-gating the existing machinery would materialize a
  plaintext OAuth token at `~/.claude/.credentials.json` on a host whose Claude Code credentials
  deliberately live only in the macOS Keychain, arriving at an at-rest-secret decision by accident
  instead of by consent.
- **Reuse what already exists, and correct its gating rather than fork it.**
  `ensure_clean_slate_credentials()` already does the Keychain extraction (hex-decode, validate
  `.claudeAiOauth`, fall back to the on-disk file, warn on expiry) and exports
  `AI_SANDBOX_CREDENTIALS_JSON_B64`; `docker-compose.claude-auth.yaml` already transports it; and
  `04-write-credentials` already writes and `chmod 0600`s it. The function's name and its two
  `CLEAN_SLATE`-keyed call sites in `src/index.sh` (the snapshot guard around line 453, and the
  either/or compose selection at lines 475–479) are what need rethinking.
- **Whatever the container writes back stays contained.** Claude Code refreshes its token; the
  design must be explicit about where a refreshed credential lands and whether it reaches the
  host. A design where in-container refreshes silently rewrite host state would be the same defect
  in slower motion.
- **The security tradeoff is stated where a user will find it**, not only in a code comment — the
  `flow` repository's own precedent for an at-rest OAuth token is an explicit, permanent statement
  in user-facing documentation, and this phase should match it.
- **Clean-slate mode's behavior is unchanged.** It works today; nothing here regresses it.
- **Teardown removes whatever the design creates.** `delete` and `clean` already do targeted
  per-instance volume cleanup; any new per-instance credential artifact joins that list.

## Inputs

- `src/credentials.sh` — read in full; `ensure_clean_slate_credentials()` is the whole file.
- `src/index.sh` lines ~431–479 — the credential-snapshot guard (with its long comment explaining
  why `fix-ssh` is in the trigger set) and the `mirror-claude.yaml` / `claude-auth.yaml` either/or.
- `docker/rootfs/etc/cont-init.d/04-write-credentials` and
  `docker/docker-compose.claude-auth.yaml` — the container-side write and its transport.
- `docker/docker-compose.mirror-claude.yaml` — the read-write `~/.claude` bind that makes the
  naive fix unsafe.
- `docs/architecture.md`'s "Config persistence and restore" section — `AI_SANDBOX_CONFIG_B64` is
  explicitly modelled on the `AI_SANDBOX_CREDENTIALS_JSON_B64` pattern, so the two evolve together.
- The empirical baseline: `flow-profile-container-verification.md` §1d in the `flow` plan
  worktree, which reaches `Not logged in` with everything else working, and enumerates the three
  remedies available today (host `ANTHROPIC_API_KEY`, an in-container `/login` that writes back
  through the bind, or exactly this `ai-sandbox` change).
- **Blocking, not yet available:** answers to the outstanding research question about Claude Code's
  own credential resolution — which stores it consults and in what precedence, whether an
  environment-only credential is honored, and whether it writes refreshed tokens back — and the
  user's decision on the at-rest-secret tradeoff. Both are raised with this plan's `needs input`
  return; task breakdown for this phase should not be attempted before they land.
- Independent of phases 5, 6, 7, and 9.

## Outputs

- A mirror-mode credential path, with its write target chosen deliberately and documented.
- Whatever renaming/regating `src/credentials.sh` and its `src/index.sh` call sites need so the
  mechanism is no longer named and gated for clean-slate only.
- A user-facing statement of the at-rest-secret tradeoff in `README.md`, and the mechanism in
  `docs/architecture.md`.
- Teardown coverage for any new per-instance artifact in the `delete` / `clean` arms.
- Integration coverage that a mirror-mode container reaches an authenticated `claude`, gated so it
  degrades rather than fails on a machine with no credentials available.
- **For the `flow` side:** whether the Flow profile still needs `optional_env: [ANTHROPIC_API_KEY]`
  as its documented authentication path, and whether "authentication is an unsolved external
  dependency" can be struck from `flow`'s external-dependency risk register.
