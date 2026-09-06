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

## Status

**Outcome: succeeded.** Implemented 2026-09-05, against transport **A2** as task 001 decided and
task 002 built. Task 002's teardown contract (four artifacts, the two-line marker format, four
rules) is consumed unchanged; nothing about the transport was re-opened.

### Requirement 1 — the presence label

`docker/docker-compose.yaml` gains `ai.sandbox.claude-credentials:
"${AI_SANDBOX_CLAUDE_CREDENTIALS:-false}"`, and `running_config_matches()` (`src/utils.sh`) gains a
16th field in its single multi-field `docker inspect` format string plus a
`[ "${cur_claude_credentials:-false}" = "${AI_SANDBOX_CLAUDE_CREDENTIALS:-false}" ]` rung, with the
`:-false` default on both sides. The function header's enumeration of compared dimensions is
extended with the presence/rotation rationale.

Two deliberate details:

- **Appended last** (after `ai.sandbox.host-listen-ports`) rather than inserted among the
  config-input labels, so no existing container's field alignment shifts and the spec's
  `mock_inspect_line` helper stays backward-compatible with every caller that passes fewer
  positional args.
- **`AI_SANDBOX_CLAUDE_CREDENTIALS` is set from exactly the same condition that decides whether
  `docker-compose.claude-credentials.yaml` joins `COMPOSE_FILES`** (`src/index.sh`), so the label
  and the container's real mount set cannot drift apart. That is what makes comparing it
  meaningful rather than merely plausible.

Presence only — no token, no hash, no fingerprint. Rotation rewrites the per-instance artifact in
place and Claude Code's mtime poll picks it up live, so a rotated token must not force a recreate;
a unit example asserts equality for a `true`/`true` pair precisely to pin that.

### Requirement 2 — decision: persist it, as an additive eleventh field

Persisted, per the task doc's recommended shape. `claude_credentials` (boolean) joins
`AI_SANDBOX_CONFIG_JSON`; `version` stays `1`, matching what `allow_egress`, `static_playground`,
and `add_host` each did. `restore_saved_config()` rehydrates it into `CLAUDE_CREDENTIALS` using the
same `if .x == null then "" else (.x|tostring) end` form the other booleans use, so an explicitly
saved `false` stays distinguishable from a record that predates the field.

Because the record is assembled well above the intake call site, the dimension is settled by its
own small phase — `resolve_claude_credentials_dimension()` (`src/claude-credentials.sh`), called
just before the record — with three inputs in precedence order:

1. clean-slate mode → always `false` (it has its own credential path);
2. a token supplied to this run → `true` (intake either stages it or hard-exits, so this cannot
   record a credential that fails to materialize);
3. otherwise the restored value, **and only if the per-instance artifact still exists** (see
   Requirement 3).

Commands that start no container (`detail`, `stop`, `delete`, …) resolve to `false`: they never
create a container, so they have no composition to record.

**No token can reach `status`/`detail`.** Verified mechanically, not by argument: the field is a
bash boolean turned into JSON by `--argjson`, and a live `detail` and `detail --json` on a
credentialed instance both render the full decoded record with `claude_credentials: true` and zero
matches for the staged token or for `sk-ant-`.

### Requirement 3 — a missing artifact is never bound

Three layers, deliberately redundant, because the failure mode (Docker creating a *directory* at a
missing bind source) surfaces far downstream of its cause:

- `resolve_claude_credentials_dimension()` refuses to honor a restored `true` whose artifact is
  gone or empty, so the *recorded* dimension and the label both say `false`.
- `adopt_restored_claude_credentials()` — the intake-phase call that re-points
  `AI_SANDBOX_CLAUDE_CREDENTIALS_FILE` at a surviving artifact for a flagless invocation — says so
  once, on **stderr**, when the artifact is gone: `... the container will start UNAUTHENTICATED`.
  Plain `echo`, not `qecho`, for task 002's reason (`QUIET=1` is unconditional).
- The `COMPOSE_FILES` site itself requires `[ -n ] && [ -f ] && [ -s ]` before adding the fragment,
  and derives the label from that same test.

Live-verified: with the artifact deleted out from under a running credentialed instance, `start`
warned, omitted the fragment, recreated the container with the label flipped to `false`, and left
**no directory** at the artifact path.

### Requirement 4 — teardown, and the cross-instance decision

`remove_claude_credentials_state()` is called from both the `delete` and the `clean` arm, after
`compose down` (and, in `clean`, after the explicit `docker rm -f`, so the instance cannot count
itself in the check below). It removes the per-instance artifact and marker unconditionally, and
the shared host mount point only through four gates:

| gate | condition | why |
| ---- | --------- | --- |
| a | a marker exists and names an **absolute** path, **read from the marker** | the marker is written iff this instance created the mount point; re-deriving the path from `$HOME` would target the wrong file under a different `HOME` |
| b | the path is still a regular file, not a symlink or directory | anything else is something the user put there since |
| c | the file is still **empty** | the marker attests ai-sandbox *created* it, not that its content is disposable — a host `claude` login writes a real credential to that exact path |
| d | no **other** managed instance is running with `ai.sandbox.claude-credentials=true` | the cross-instance race |

**The cross-instance decision: a running-instance check, not refcounting.** Every mirror-mode
instance binds its own source over the same host path; the first to start creates it and holds the
only marker, so the marker-holder can be deleted while another instance is live. Docker's own
running-container list is used as the reference count — `docker ps --filter
label=ai.sandbox.managed=true --filter label=ai.sandbox.claude-credentials=true`, the `list`
filter narrowed by this task's own presence label. Chosen over a shared counter file because:

- a counter is durable state that must be decremented, and a `docker rm` outside ai-sandbox, a
  SIGKILL, or a reboot leaks a count permanently, with a repair story worse than the problem;
- a counter would itself be new unconsented state in a shared location — the defect class this
  phase exists to avoid;
- `docker ps` asks precisely the right question, needs no new state, and is crash-free by
  construction.

An unusable `docker ps` is treated as "another instance may be running" (fail closed): leaving a
harmless empty file beats unlinking a path a live container is bound over. The narrowing to
containers that actually carry a credential matters in practice — during validation an unrelated
managed instance from a concurrent session was running the whole time and correctly did not block
removal.

**What a skip costs, and why it is acceptable.** The marker is per-instance state and goes with the
instance, so a skipped removal leaves a zero-length `0600` file at
`${HOME}/.claude/.credentials.json` permanently. That is the outcome the task doc calls defensible:
not a secret, tolerated by Claude Code (its plaintext store JSON-parses and returns `null` on
failure), reused as-is by the next instance to start, and overwritten by a host `claude` login like
any other empty placeholder. Because it is the one path that leaves ai-sandbox-*created* host state
behind for good, it is announced on **stderr** (`note: left the empty Claude credential mount point
'…' in place …`) rather than through `qecho`. Gate (c)'s note stays a `qecho`: it reports the
opposite — a file ai-sandbox did not create and did not touch. **This is the behavior task 005
documents.**

Everything is best-effort (`2>/dev/null || true`), matching the neighboring `docker volume rm`
calls. The enclosing `~/.claude` is removed only when the marker says ai-sandbox created it, and
only via `rmdir`, never `rm -r` — `rmdir` succeeds exactly when the directory is empty, which is
exactly when removing it is safe. `stop` removes nothing, and now carries a comment saying why (the
same container is started again through the same bind).

### Requirement 5 — unit coverage

44 new examples (653 total, up from 609), covering: the label comparison in all four directions
including a container with no such label at all; the config record's round trip (restore of `true`,
of an explicit `false`, and a pre-phase record leaving the global untouched); the dimension
resolution's full precedence table; adoption and the unauthenticated warning; the cross-instance
query (shape of the filter, self-exclusion, fail-closed); every teardown gate including
marker-driven path resolution against a decoy at the `HOME`-derived path, a symlink, a
non-absolute mountpoint, a marker with no trailing newline and an unknown key, and the
`rmdir`-only directory rule; and a dispatch-level block driving the real
`bin/ai-sandbox.sh` end to end for the flagless round trip, the vanished-artifact path, and
`delete`/`clean`/`stop`.

### Validation summary

| check | result |
| ----- | ------ |
| `make lint` | clean; no new `# shellcheck disable` |
| `make build` | regenerates `bin/ai-sandbox.sh` with the new module content |
| `make test.unit` | **653 examples / 0 failures** (baseline before this task: 609 / 0 — the 7 failures tasks 001/002 recorded are already gone) |
| manual lifecycle sweep | see below, step by step |
| `docker inspect` on a credentialed container | `ai.sandbox.claude-credentials=true`; `grep -c` for the staged token and for `sk-ant-` over the whole `docker inspect` output → **0** and **0**; no token-bearing entry in `.Config.Env` |
| `detail` and `detail --json` | render the full decoded record ending in `claude_credentials: true`; zero token matches in either |
| pre-phase containers compare equal | unit example with **no 16th field at all** in the mocked `docker inspect` line vs. an invocation with no credential → `running_config_matches` returns 0 |
| clean-slate unchanged | `-f` list for `--clean` **byte-identical** to the same invocation against a rollup built from this task's start commit (`2cbd91c`) |
| mirror, no credential, unchanged | `-f` list likewise byte-identical to that baseline |

**Manual lifecycle sweep** (staged `HOME=/tmp/ai-sandbox-p08t003-home`, staged `XDG_CACHE_HOME`
inside it; the real `~/.claude` and the real `~/.cache/ai-sandbox` were never written to — verified
as a post-condition, and the real `~/.claude/.credentials.json` still does not exist):

1. **`instances create p08t003` with `AI_SANDBOX_CLAUDE_TOKEN_FILE`** → container running; host
   `~/.claude/.credentials.json` pre-created `-rw------- 0 bytes`; per-instance dir holds the
   `0600` artifact, the `0600` marker (`mountpoint=…/.claude/.credentials.json`,
   `claude_dir_created=false`) and `docker-compose.generated.yaml`. Label `true`; config record
   `claude_credentials: true`; `/proc/self/mountinfo` inside the container shows the per-instance
   artifact bound `rw` over the machine-default path.
2. **Flagless `start` (no token in the environment)** → **no recreate prompt** (`About to` count 0),
   **same container ID**, not even restarted, label still `true`. Requirement 2's whole point,
   observed rather than argued.
3. **`stop`** → container exited; artifact, marker, and mount point **all still present**.
4. **`start`** → running again, bind re-established (260-byte credential visible in-container),
   label `true`, no prompt.
5. **`delete`** → container and network gone; artifact and marker gone; the empty mount point
   removed; `~/.claude` itself left in place (marker said `claude_dir_created=false`); the
   per-instance cache dir left holding only `docker-compose.generated.yaml`, per the task's
   Assumptions.
6. **Two concurrent instances (the cross-instance scenario, run for real).** Re-created `p08t003`
   (took the marker), then created `p08t003b` with a credential — which found the mount point
   present and **wrote no marker**, exactly as task 002's rule 1 says. Deleting `p08t003` while
   `p08t003b` ran: A's artifact and marker removed, **the shared mount point left in place** with
   the stderr note, and B still running with its own artifact still bound (`mountinfo` re-checked).
   Deleting B then removed only B's own state, silently, since B holds no marker — leaving the
   empty `0600` file, which is the recorded decision.
7. **Vanished artifact** (Requirement 3, live): removing B's artifact and running `start` warned
   `… will start UNAUTHENTICATED`, omitted the fragment, recreated the container with the label and
   the record both `false`, and left no directory at the artifact path.

### Assumptions relied on

Both `## Assumptions` held. Tasks 001 and 002 had landed and their contract was recorded
unambiguously; the marker format and the four rules were consumed as written. The per-instance
cache directory is **not** removed — only the two credential files inside it — and the
`docker-compose.generated.yaml` survival is asserted both in a unit example and in the live sweep.
Whether that directory should eventually be removed wholesale is raised as a follow-up, not done
here.

### Affected source files

- `docker/docker-compose.yaml` — the `ai.sandbox.claude-credentials` label; the `ai.sandbox.config`
  comment updated from ten inputs to eleven.
- `src/claude-credentials.sh` — `claude_credentials_cmd_starts_container()`,
  `resolve_claude_credentials_dimension()`, `adopt_restored_claude_credentials()`,
  `other_credentialed_instances_running()`, `remove_claude_credentials_mount_point()`,
  `remove_claude_credentials_state()`, plus a teardown-design header block.
- `src/index.sh` — the dimension phase, the eleventh config-record field, the adoption call in the
  intake block, the artifact-existence gate and label derivation at `COMPOSE_FILES`, the
  `remove_claude_credentials_state` calls in `delete`/`clean`, and the `stop`-removes-nothing
  comment.
- `src/utils.sh` — `restore_saved_config()`'s eleventh dimension; `running_config_matches()`'s 16th
  compared field.
- `test/unit/ai_sandbox_spec.sh` — 44 new examples.

### Notes for the manager

- **`docs/architecture.md` is now stale in two places** and this task's scope explicitly excludes
  documentation (task 005): lines ~966–993 and ~1019–1021 enumerate the config record's *ten*
  fields and name the tenth as the last additive one; lines ~1049–1068 enumerate the labels
  `running_config_matches()` compares. Both need `claude_credentials` /
  `ai.sandbox.claude-credentials` added. (That label list is *already* missing `ai.sandbox.mounts`
  from phase-07/004, independently of this task.)
- **`clean` was exercised at the dispatch/unit level but not against live Docker**, deliberately:
  `do_clean_images()` removes **every** `ai-sandbox:*` image on the host, and other worktrees were
  running concurrently against those images. Its credential teardown is the same
  `remove_claude_credentials_state()` call as `delete`'s, covered by a dispatch-level example.
- **A stray image `ai-sandbox:profile-49a9dbc1-home74b3707d`** (built for the sweep's staged HOME)
  could not be removed at cleanup: an unrelated container from a concurrent session had started
  from it. It is safe to `docker image rm` once that container is gone.
- The `qecho`-suppression defect tasks 001 and 002 both recorded (`src/utils.sh` exports `QUIET=1`
  unconditionally, so `parse_options()`'s `[ -z "${QUIET}" ]` default never fires and `QUIET=0` is
  unreachable) still stands. It is why gate (c)'s note and the artifact-reuse note are invisible in
  practice today, and why the two messages that must be seen use plain `echo` to stderr.
