# Credential Lifecycle And Teardown

## Purpose and scope

Make the per-instance credential artifact a first-class part of an instance's lifecycle: visible to
the container-identity comparison that decides whether a running container must be recreated,
correctly carried across invocations that pass no flags, and removed by `delete` and `clean` along
with the instance's other per-instance state.

Consumes the teardown contract task
[`002-credential-compose-wiring.md`](./002-credential-compose-wiring.md) reports — the artifact
path, the mount-point marker (if the chosen transport creates one), and how `ai-sandbox`-created
state is distinguished from pre-existing user state. Do not re-open the transport decision.

Out of scope: documentation (task 005) and integration coverage (task 004).

## Requirements

### Requirement 1 — container identity: presence, never the token

A container started with the credential fragment has a different mount (or environment) set from
one started without it, so the two are not interchangeable and `running_config_matches()` must say
so. Follow the `ai.sandbox.add-host` / `ai.sandbox.allow-egress` precedent exactly:

- Add a label to `docker/docker-compose.yaml`'s `labels:` block (e.g.
  `ai.sandbox.claude-credentials: "${AI_SANDBOX_CLAUDE_CREDENTIALS:-false}"`), carrying a
  **boolean presence** value.
- Add it to `running_config_matches()`'s single multi-field `docker inspect` format string and its
  comparison ladder in `src/utils.sh`, with `:-false` defaults on both sides so a container created
  before the label existed compares equal rather than false-positiving into a recreate prompt.
- Extend the function's header comment, which enumerates the compared dimensions.

The label carries presence only — never the token, and never a hash or fingerprint of it. Rationale
worth a comment at the label: under the file transport a rotated token is picked up live through
the credentials-file mtime poll (about two seconds, no restart), so token *rotation* must not force
a container recreate; only credential *presence* changes the container's real composition.

### Requirement 2 — decide how the dimension survives a flagless invocation

`restore_saved_config()` (`src/utils.sh`) rehydrates a ten-dimension config-input record from the
single `ai.sandbox.config` label for every per-instance command except `create`, so that a bare
`ai-sandbox <name> enter` reproduces the instance's actual composition instead of the flag defaults.
Without a decision here, a container created with a credential and later entered without one would
compare unequal and prompt a recreate.

Decide, implement, and document one of:

- **Persist the dimension** as an additive eleventh field in `AI_SANDBOX_CONFIG_JSON`
  (`src/index.sh` lines ~267–287) and restore it, keeping `version: 1` — the project's own
  convention for additive optional fields, already applied for `allow_egress`, `static_playground`,
  and `add_host`. A later flagless invocation then re-emits the same fragment against the
  still-present per-instance artifact, no recreate. This is the recommended shape.
- **Do not persist it**, and accept a recreate prompt on the first flagless invocation after a
  credentialed launch. Only choose this if persistence turns out to conflict with something.

Whichever is chosen, the record holds a **boolean**, never the token — the `ai.sandbox.config` label
is base64 but not secret, and `status`/`detail` renders the decoded record to the user
(`src/status.sh`). Verify by inspection that no token can reach that output.

### Requirement 3 — a missing artifact must never become a bind of a nonexistent path

If the credential dimension is restored (Requirement 2) but the per-instance artifact is gone — a
cleared cache, a manually deleted file, a machine that never had it — the compose fragment must not
be included. Docker creates a **directory** at a bind source that does not exist, which would mount
a directory over the container's credential path and produce a confusing failure well downstream.

Gate fragment inclusion on the artifact existing and being a non-empty regular file, in
`src/index.sh` where the fragment is added to `COMPOSE_FILES`. When the dimension is restored but
the artifact is absent, say so once, clearly, on stderr — this is the one case where the user needs
to know that the container will start unauthenticated.

### Requirement 4 — teardown in `delete` and `clean`

`src/index.sh`'s `delete` (lines ~657–682) and `clean` (lines ~684–696) arms already do targeted
per-instance volume cleanup with explicit `docker volume rm` calls and a comment explaining why the
teardown is targeted rather than a blanket `down -v`. The credential artifacts join that list, in
the same style and with the same self-documenting comments:

- Remove the per-instance credential artifact and any marker file task 002 defined, in both arms.
- Remove the pre-created mount point **only** when every condition holds: the marker says this
  instance created it, the file is still zero-length, and removing it is safe with respect to other
  instances (below). A file with any content is never removed — it is a user's real credential file.
- Removal is best-effort (`2>/dev/null || true`), matching the existing `docker volume rm` calls: a
  failed cleanup is never a failed `delete`.
- `stop` must **not** remove anything. The bind source has to still exist when the container is
  started again.

**The cross-instance case is real and must be reasoned about explicitly.** Every mirror-mode
instance binds its own per-instance source over the *same* host path,
`${HOME}/.claude/.credentials.json`. Deleting instance A must not remove a mount point instance B is
still using. Pick one and record the reasoning: check for other running managed containers before
removing the mount point (`docker ps --filter label=ai.sandbox.managed=true`, the filter
`src/utils.sh` already uses for `list`), or leave the empty `0600` mount point in place permanently
and remove only the per-instance artifacts. Leaving a zero-length `0600` file behind is a defensible
outcome — it is not a secret and Claude Code tolerates it — but it must be a decision, and whatever
is decided is what task 005 documents.

### Requirement 5 — unit coverage

Extend `test/unit/ai_sandbox_spec.sh`:

- `running_config_matches()` returns unequal when the label and the current invocation disagree on
  credential presence, and equal when a pre-existing container carries no such label and the current
  invocation has no credential.
- The config record round-trips the new dimension (if Requirement 2 persists it) and contains no
  token.
- Fragment inclusion is skipped when the artifact is missing, with the stderr notice emitted.
- `delete`/`clean` remove the artifact and marker; do not remove a non-empty host mount point; and
  `stop` removes nothing. Use a staged `HOME` and a temporary `XDG_CACHE_HOME`, never the real ones.

## Validation

- `make lint` passes; `make build` regenerates `bin/ai-sandbox.sh`.
- `make test.unit` passes, including the new cases.
- Manual lifecycle sweep on a real instance, reported step by step: create with a credential →
  flagless `enter` (no recreate prompt, if Requirement 2 persists) → `stop` (artifact still present)
  → `start` (still authenticated placement) → `delete` (artifact and marker gone; host `~/.claude`
  left with no `ai-sandbox`-created content beyond what the recorded decision allows).
- `docker inspect` on a credentialed container shows the presence label and no token anywhere in
  labels or environment (under transports A1/A2).
- `ai-sandbox <name> detail` (and `--json`) renders the config record without any token.
- Existing instances created before this phase — no `ai.sandbox.claude-credentials` label, no
  eleventh config field — still compare equal and do not prompt a spurious recreate. Assert this
  with a test, not by argument.
- Clean-slate mode remains unchanged end to end.

## Metadata

architectural_impact: true

## Assumptions

- Tasks 001 and 002 have landed; the artifact path and marker contract are recorded in task 002's
  report.
- The per-instance cache directory also holds `docker-compose.generated.yaml`, which today survives
  `delete`. Removing the whole directory is **not** in scope; if it looks like the right cleanup,
  raise it as a follow-up rather than doing it here.

## Checkpoint hints

- After the label is added and `running_config_matches()` compares it.
- After the config-record decision is implemented (or explicitly declined) and round-trips.
- After the `delete` / `clean` teardown arms, including the cross-instance decision.
- After unit tests pass.

## References

- [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) — the phase
  summary; its teardown goal is Requirement 4 here.
- [`002-credential-compose-wiring.md`](./002-credential-compose-wiring.md) — the teardown contract
  and artifact paths this task consumes.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — the mtime-poll push channel that makes token rotation a non-recreate event, and the
  stray-`0644`-file hazard the mount-point rules exist for.
- `src/utils.sh` — `running_config_matches()` and `restore_saved_config()`, and the
  `ai.sandbox.managed` filter used by `list`.
- `src/index.sh` lines ~250–290 (the config record), ~657–696 (the `delete` and `clean` arms).
- `docker/docker-compose.yaml` `labels:` block — the `ai.sandbox.*` label set the new label joins.
