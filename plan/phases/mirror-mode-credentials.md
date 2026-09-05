# Mirror Mode Credentials

## Purpose and scope

Phase 8 of the federated `flow-claude-ai-sandbox` plan. It gives a **mirror-mode** container a
working Claude Code authentication path — one that does not require `--clean`, which today is the
only way to get credentials in and which drops the mirrored `~/.claude` that the whole plugin and
skill ecosystem depends on. The two are mutually exclusive as `ai-sandbox` stands, which is why a
container that resolves the `flow` plugin, loads its 23 skills and 12 agents, and finds
`flow-manager` still dies at `Not logged in · Please run /login`.

**This phase's shape changed materially after research and a user decision landed.** It is no
longer a credential-*sourcing* feature. Per
[the credential-source decision](../notes/credential-source-decision.md), sandbox mode draws its
container credential from `flow-claude`'s own existing, isolated, at-rest multi-account store —
the one already backing `--account`, auto-provisioned through the existing `flow-claude setup`
wizard when absent — and **never** extracts or copies the host's live default Keychain session.
The `ai-sandbox`-side work is therefore narrow: **accept a token the caller already holds and
place it correctly**, under the constraints
[the credential-resolution research](../notes/claude-code-credential-resolution.md) established.
No new Keychain-extraction code is built in this phase.

The driving reason for that narrowing is a hazard the research surfaced rather than a preference.
Claude Code's `invalid_grant` handler (`UUe()`) wipes the losing credential store to
`{accessToken:"", refreshToken:"", expiresAt:0}`, so handing a container a *copy* of the host's
`claudeAiOauth` — refresh token included — risks silently logging the user out of their real host
session the next time either side refreshes. Two genuinely independent accounts remove the race
outright; nothing in this phase may reintroduce a duplicated `refreshToken`.

## Goals

- **A mirror-mode container reaches an authenticated `claude` with no `--clean` and no manual
  in-container `/login`.** The acceptance test is the one the prior research stopped at:
  `claude --agent flow-manager -p '…'` inside a mirror-mode container returns a completion rather
  than `Not logged in`.
- **`ai-sandbox` accepts a caller-supplied credential; it never goes looking for one.** The input
  is a token `flow-claude` hands over. `ensure_clean_slate_credentials()` and its
  `security find-generic-password` Keychain read stay exactly as they are, scoped to `--clean`'s
  existing use case — the research confirmed that path cannot even see `flow-claude`'s account
  tokens, so the two mechanisms are properly disjoint rather than merely separate.
- **The credential lands in an ephemeral per-instance file, not in the host's `~/.claude`.** Per
  [the at-rest decision](../notes/credential-at-rest-decision.md): a `0600` file under the
  per-instance host cache directory (`${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/<instance>/`,
  which already exists — `src/index.sh` line 462 puts the generated compose file there), nested
  single-file bind-mounted over `${HOST_HOME}/.claude/.credentials.json`. The research verified
  this shape end to end against the real image: Docker applies the parent `~/.claude` bind first
  and the child file bind on top, exactly one file's content differs, and an in-container refresh
  write lands in the cache file rather than in the mirrored host `~/.claude`.
- **Four hard constraints, all empirically established, that the implementation must not violate:**
  - **Any host-side writer of the bind source writes in place** (`> file`, or
    `open`+`truncate`+`write`) — never `mktemp` + `mv`. A host-side rename-replace while the
    container is live leaves the mount root at `…//deleted` and the container path permanently
    `ENOENT`. This is the *opposite* of `account-config.sh`'s deliberate atomic-write contract, so
    it must be stated where an implementer will see it and not assume the usual pattern.
  - **The mount point must exist in the mirrored `~/.claude` before the container starts.** On a
    Keychain-only host `~/.claude/.credentials.json` does not exist, which is precisely the case
    this hits; Docker then creates the mount point on the host and leaves behind a stray empty
    `0644` file after the container exits. Pre-create it with known ownership and mode, or remove
    it on teardown — the phase decides which, but silently creating unconsented host state in
    `~/.claude` is the exact defect this phase exists to avoid.
  - **The mirrored `~/.claude` must stay writable.** A refresh stages
    `.credentials.json.tmp.<8 hex>` in the *target's* directory, and both the `.storage-write` and
    `.oauth_refresh.lock` lock files resolve there too. With the directory bound `:ro` the write
    fails at `EROFS` and is rethrown, so the refreshed token would exist only in memory.
  - **`rename()` over the bind returns `EBUSY`, which is in Claude Code's own fallback set**
    (`{EXDEV, EPERM, EEXIST, EBUSY}`), so its write degrades transparently to an in-place
    truncate-and-rewrite. This is *why* the design works and should be recorded as a load-bearing
    dependency on observed behavior, not left as an unexplained coincidence.
- **Decide the transport deliberately, with the fallback already proven.** The file route and the
  `CLAUDE_CODE_OAUTH_TOKEN` route are **mutually exclusive in a way that matters**: setting the env
  var disables the credentials-file watcher outright (`uvt()`), and with it the live host→container
  push channel the research demonstrated (a host-side in-place rewrite of the bind source was
  picked up mid-session in about two seconds, no restart). The env route is nonetheless genuinely
  usable interactively with no approval prompt, and a `claude setup-token` value — which is exactly
  what `flow-claude`'s account store holds — is the only sane thing to put there. One open
  implementation-level question attaches here and is resolved *inside* this phase rather than
  before it: whether a long-lived `sk-ant-oat01-…` setup-token can be served through the file route
  at all, since the stored-credential arm gates on `lx(r?.scopes) && r?.accessToken` and a
  synthesized `claudeAiOauth` wrapper for a setup-token is unverified. If it cannot, the env route
  is the proven fallback and the at-rest preference degrades from shape (a) to shape (b) — a
  documented outcome, not a blocker. If ai-sandbox transports the token through a compose
  `environment:` block, the resulting `docker inspect` / `/proc/1/environ` exposure must be stated
  rather than assumed away; the command-prefix trick `flow-claude` uses on the host has no compose
  analogue.
- **Fail closed, with an actionable message.** When no token is supplied, sandbox mode must not
  silently fall back to any host Keychain extraction and must not start a container that will die
  at `/login`. It errors naming the remedy — that `flow-claude setup` has not been run / no account
  is configured.
- **Clean-slate mode's behavior is unchanged.** It works today; nothing here regresses it. The two
  `CLEAN_SLATE`-keyed sites in `src/index.sh` (the snapshot guard at line 453 with its long
  `fix-ssh` rationale, and the `mirror-claude.yaml` / `claude-auth.yaml` either/or at lines
  475–479) are extended, not rewritten — the either/or is what has to stop being an either/or.
- **The security tradeoff is stated where a user will find it**, not only in a code comment. Three
  facts belong in that statement: the plaintext token in the per-instance cache directory, the
  transient `.credentials.json.tmp.<hex>` that briefly appears in the real host `~/.claude` during
  a refresh, and the fact that container and host authenticate as *different accounts* by design.
- **Teardown removes whatever the design creates.** `delete` and `clean` (`src/index.sh` lines
  ~655–696) already do targeted per-instance volume cleanup; the per-instance credential file — and
  the mount point, if pre-created — join that list.

## Inputs

- [Credential source decision](../notes/credential-source-decision.md) — the decisive input, and
  the one that narrows this phase. Read its "Consequences for task design" section before anything
  else.
- [At-rest secret decision](../notes/credential-at-rest-decision.md) — shape (a), the ephemeral
  per-instance file, still standing; only the file's *content* changed.
- [Claude Code credential resolution](../notes/claude-code-credential-resolution.md) — the
  precedence ladder, the refresh write path and its `EBUSY` in-place fallback, the nested-bind
  verification, the stray-`0644`-file hazard, the refresh-token collision hazard, and the
  mtime-poll push channel. Every constraint above traces to a specific section here.
- `src/index.sh` lines ~431–479 — the credential-snapshot guard and the compose either/or; and
  line 462, the existing per-instance cache directory that the credential file joins.
- `src/index.sh` lines ~655–696 — the `delete` / `clean` teardown arms.
- `docker/docker-compose.mirror-claude.yaml` — the read-write `~/.claude` bind the nested file bind
  stacks on top of.
- `docker/docker-compose.claude-auth.yaml` and
  `docker/rootfs/etc/cont-init.d/04-write-credentials` — the existing env-var transport and
  container-side writer. Worth evaluating rather than assuming: with the nested bind in place, the
  writer's `> "${HOST_HOME}/.claude/.credentials.json"` is already an in-place truncate-and-write
  onto the bind target, so it may be reusable unchanged — but its `chown` of the mirrored
  `~/.claude` *directory* is not obviously safe over virtiofs and must be checked.
- `src/volume-override.sh` `generate_volume_override()` — the existing per-instance compose
  emission point, if the nested bind is emitted there rather than in a static fragment.
- `src/credentials.sh` — read to confirm the boundary, **not** to extend. It stays `--clean`-only.
- `docs/architecture.md`'s "Config persistence and restore" section — `AI_SANDBOX_CONFIG_B64` is
  explicitly modelled on the `AI_SANDBOX_CREDENTIALS_JSON_B64` pattern, so the two evolve together.
- The empirical baseline: `flow-profile-container-verification.md` §1d in the `flow` plan
  worktree, which reaches `Not logged in` with everything else working.
- Independent of phases 5, 6, 7, and 9. Its only external dependency is a `flow`-side one: that
  `flow-claude` supplies a token at all.

## Outputs

- A mirror-mode credential path that accepts a caller-supplied token, places it per the decided
  transport, and is documented — including which of the two transports was chosen and why the other
  was not.
- A fail-closed error path with an actionable message when no token is supplied.
- Whatever regating `src/index.sh`'s two `CLEAN_SLATE` sites need so mirror mode can carry
  credentials without disturbing clean-slate mode. `src/credentials.sh` itself is expected to be
  untouched.
- Teardown coverage for the per-instance credential artifact (and its mount point) in the `delete`
  and `clean` arms.
- A user-facing statement of the at-rest-secret tradeoff in `README.md` — covering the cache-dir
  token, the transient host-side temp file during refresh, and the separate-accounts model — and
  the mechanism in `docs/architecture.md`.
- Integration coverage that a mirror-mode container reaches an authenticated `claude`, gated so it
  degrades rather than fails on a machine with no token available.
- **For the `flow` side**, three items to feed back into the `flow`-side redesign:
  - **A new, real prerequisite: `flow-claude setup` must have been run before `--sandbox` can
    work.** Sandbox mode now depends on `flow-claude`'s own account store holding a usable token.
    The `sandbox-launch-mode` / instance-lifecycle design must *check* for a configured account and
    *report the absence clearly* — pointing at `flow-claude setup` — rather than letting the launch
    proceed to an `ai-sandbox`-side fail-closed error or, worse, a container that dies at `/login`.
    Auto-provisioning via the existing wizard is the intended remedy, per the source decision.
  - **The exact input contract** `ai-sandbox` exposes for the token (flag or environment variable
    name, and the file-vs-env transport), plus the in-place-write constraint on any host-side
    writer of the bind source — which contradicts `account-config.sh`'s atomic-write pattern and so
    cannot be left implicit.
  - Whether the Flow profile still needs `optional_env: [ANTHROPIC_API_KEY]` as its documented
    authentication path, and whether "authentication is an unsolved external dependency" can be
    struck from `flow`'s external-dependency risk register.
