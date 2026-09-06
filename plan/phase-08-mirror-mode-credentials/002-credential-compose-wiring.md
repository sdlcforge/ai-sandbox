# Credential Compose Wiring

## Purpose and scope

Carry the credential artifact produced by
[`001-token-intake-and-transport-decision.md`](./001-token-intake-and-transport-decision.md) into a
running mirror-mode container, and regate `src/index.sh`'s two `CLEAN_SLATE`-keyed sites so mirror
mode can carry credentials without disturbing clean-slate mode.

This is the task where the phase's hard constraints become code. It is deliberately narrow: intake
and the transport decision are already settled by task 001, and container-identity labels plus
`delete`/`clean` teardown belong to
[`003-credential-lifecycle-and-teardown.md`](./003-credential-lifecycle-and-teardown.md). This task
must, however, **create** the teardown contract (what artifacts exist, and how a later teardown can
tell which of them `ai-sandbox` created) and hand it to task 003 in its report.

Start by reading task 001's report and its recorded transport decision. Requirements below are
written per transport; implement only the arm that was chosen.

## Requirements

### Requirement 1 — emit the transport as its own compose fragment

Emit the credential mount (or, under transport B, the environment entry) as a **static compose
fragment** under `docker/`, interpolated from the launcher's exported variables — following the
shape of `docker/docker-compose.mirror-claude.yaml` and `docker/docker-compose.claude-auth.yaml`,
each of which is a two-service-line file included conditionally by `src/index.sh`. Name it for what
it does (e.g. `docker/docker-compose.claude-credentials.yaml`) and give it the same style of header
comment those two files carry: when it applies, what it replaces, and why.

Prefer this over emitting the bind from `generate_volume_override()` (`src/volume-override.sh`).
Three reasons, all worth recording in the fragment's header comment or the task report:

- The active choice stays visible in `docker compose config` and in the `-f` list, exactly as the
  mirror-vs-clean-slate choice is today.
- `generate_volume_override()` also runs in clean-slate mode and already carries two nested-bind
  skip rules; adding a credential-specific branch there mixes concerns.
- Phase 7 (`profile-declared-mounts`) is expected to be editing `generate_volume_override()`
  concurrently. Keeping this phase out of that function preserves the plan's stated phase
  independence.

Include the fragment from `src/index.sh`'s compose-assembly phase, gated on the artifact/variable
task 001 exports being non-empty. Nested-bind ordering is not load-bearing (Docker applies the
parent bind before the child regardless of `-f` order), but list it after
`docker-compose.mirror-claude.yaml` so a reader sees the stacking in file order.

### Requirement 2 — regate the two `CLEAN_SLATE` sites, without rewriting them

Both sites are extended, not replaced:

- **The snapshot guard (`src/index.sh` line ~453).** Its long `fix-ssh` rationale explains why the
  credential decision must be made *before* `COMPOSE_FILES` is assembled — that reasoning applies
  unchanged to the new path, and task 001's intake call site is subject to it. Leave the existing
  comment intact and extend rather than reflow it.
- **The `mirror-claude.yaml` / `claude-auth.yaml` either/or (`src/index.sh` lines ~475–479).** This
  is the line the phase exists to change: mirror mode must be able to carry credentials, so the
  either/or stops being an either/or. Mirror mode keeps `docker-compose.mirror-claude.yaml` and
  *additionally* gets the new fragment when a credential artifact exists. Clean-slate mode keeps
  precisely today's behavior: `docker-compose.claude-auth.yaml` when
  `AI_SANDBOX_CREDENTIALS_JSON_B64` is set, nothing otherwise.

Non-negotiable: `docker/rootfs/etc/cont-init.d/04-write-credentials` is not modified and must not
fire in mirror mode. It is already inert unless `AI_SANDBOX_CREDENTIALS_JSON_B64` is set, so simply
never set that variable on the mirror path. Its `chown` of the mirrored `~/.claude` *directory* is
not obviously safe over virtiofs, and under the file transport no container-side writer is needed at
all — the host writes the file and the container reads it through the bind.

### Requirement 3 — transport A2 only: the mount point, and the stray-file hazard

Skip this requirement entirely if task 001 chose A1 or B; it exists only for the nested single-file
bind.

On a Keychain-only host `~/.claude/.credentials.json` does not exist — precisely the case this
hits. Docker then creates the mount point on the host and leaves a stray empty `0644` file behind
after the container exits: new, unconsented host state in `~/.claude`, which is the exact defect
this phase exists to avoid. Pre-create the mount point instead, with these rules:

- Create it only when it does **not** already exist. A host file that exists — with any content —
  is never truncated, rewritten, chmod'ed, or removed by `ai-sandbox`. A user's real credential
  file is untouchable.
- Create it empty at mode `0600`, owned by the invoking user. An empty file is safe for Claude
  Code: the plaintext store's `read` JSON-parses and returns `null` on failure, and on macOS the
  Keychain leg is tried first anyway.
- `~/.claude` itself may not exist. Create it (`0700`) if needed — but note that this is host state
  too, so create it only on the path where a container is actually about to start.
- Record a marker — a file in the per-instance cache directory is the natural home — stating that
  *this* instance created the mount point, so task 003's teardown can remove only what `ai-sandbox`
  created. Define the marker's path and content here; task 003 consumes it.
- Run the pre-creation on the host before `docker compose up`, using `${HOME}` directly (`HOST_HOME`
  is exported later in `src/index.sh`, at line ~546, than the compose-assembly block — the same
  reason `src/utils.sh` line ~894 already reads `$HOME` at its call site).

### Requirement 4 — keep the mirrored `~/.claude` writable, and say why

Under A2 the refresh write stages `.credentials.json.tmp.<8 hex>` in the *target's* directory — the
mirrored host `~/.claude` — and both `.storage-write` and `.oauth_refresh.lock` resolve there too.
With that directory bound `:ro`, the staging write fails at `EROFS` and is rethrown (the call site
does not set `inPlaceOnTempCreateRefused`), so a refreshed token would exist only in memory. The
existing `docker-compose.mirror-claude.yaml` bind is already read-write; this task must not change
that, and must leave a comment at the fragment saying the read-write bind is load-bearing for
credential refresh, not incidental.

Equally load-bearing and equally worth a comment: `rename()` over the single-file bind returns
`EBUSY`, which is in Claude Code's own fallback set (`{EXDEV, EPERM, EEXIST, EBUSY}`), so its write
degrades to an in-place truncate-and-rewrite. That is *why* the nested bind survives a token
refresh. Record it as a dependency on observed behavior of Claude Code 2.1.261 rather than leaving
it unexplained.

### Requirement 5 — the `ANTHROPIC_API_KEY` interaction

`docker/docker-compose.yaml` line ~132 already passes `ANTHROPIC_API_KEY` from the host environment
into every container, and per Claude Code's precedence ladder it outranks the stored credential
outright in headless (`-p`) mode and prompts for approval in interactive mode. A host with that
variable set will therefore not use the credential this phase places, in exactly the headless mode
`flow-claude` uses most.

Decide and implement: warn when both an `ai-sandbox`-supplied credential and a non-empty host
`ANTHROPIC_API_KEY` are present (recommended — it is a one-line `qecho`-class warning that saves a
baffling debugging session), or document the precedence only. Either way the interaction is stated
in the fragment's header comment and reported for task 005's documentation.

### Requirement 6 — do not leak the token

Under transports A1/A2 the token must not appear in any compose `environment:` block, any container
label, or any `docker inspect` output. Verify this mechanically (Requirement 8). Under transport B
the exposure is inherent — `docker inspect --format '{{range .Config.Env}}…'` and
`/proc/1/environ` both show it — and must be stated in the fragment header and reported for task
005 rather than assumed away.

### Requirement 7 — unit coverage

Extend `test/unit/ai_sandbox_spec.sh` for the compose-assembly behavior:

- Mirror mode with a credential artifact includes both `docker-compose.mirror-claude.yaml` and the
  new fragment.
- Mirror mode without one includes `mirror-claude.yaml` alone — the `COMPOSE_FILES` string is
  unchanged from today.
- Clean-slate mode with `AI_SANDBOX_CREDENTIALS_JSON_B64` set includes `claude-auth.yaml` and
  neither of the other two — today's behavior, asserted so it cannot silently regress.
- Mount-point pre-creation (A2): creates when absent, never touches an existing file, writes the
  marker, and leaves `~/.claude` alone when no container is being started. Use a staged `HOME`,
  never the real one.

## Validation

- `make lint` passes; `make build` regenerates `bin/ai-sandbox.sh`.
- `make test.unit` passes, including the new cases.
- `docker compose ... config` for a mirror-mode instance with a credential shows exactly one
  container path differing from the no-credential rendering (the credential mount or env entry),
  and `docker inspect` on the started container shows no token under transports A1/A2. A grep of
  `docker inspect` output for the token value returns nothing.
- A real smoke run: start a mirror-mode instance with a credential and confirm the in-container
  credential path resolves to the per-instance host artifact
  (`cat /proc/self/mountinfo` inside the container shows the expected bind, or
  `CLAUDE_SECURESTORAGE_CONFIG_DIR` resolves as expected under A1). The full authenticated-`claude`
  assertion is task 004's; this is a placement check.
- **The stray-file check, run explicitly**: on a host where `~/.claude/.credentials.json` did not
  exist before the run, start and then `docker compose down` the instance, and confirm the host's
  `~/.claude` contains either nothing new (A1/B) or exactly the pre-created `0600` mount point plus
  its marker (A2) — never a Docker-created `0644` file. Report the observed state.
- Clean-slate mode is unchanged: `ai-sandbox <name> enter --clean` produces the same `COMPOSE_FILES`
  list and the same container behavior as before this task.
- `git diff` shows no change to `docker/rootfs/etc/cont-init.d/04-write-credentials`,
  `src/credentials.sh`, or `src/volume-override.sh`.
- The task report hands task 003 the teardown contract: every host-side artifact this task can
  create, its exact path, and how teardown distinguishes `ai-sandbox`-created state from
  pre-existing user state.

## Metadata

architectural_impact: true

## Assumptions

- Task 001 has landed and its transport decision is recorded in its task doc and report; this task
  does not re-open that decision. If the decision is missing or ambiguous, halt and report rather
  than picking one.
- The host may or may not have `~/.claude/.credentials.json`. Both cases are exercised; neither is
  allowed to damage host state.
- Concurrent instances may be running. Two instances binding their own per-instance sources over the
  same host mount-point path is expected and must work; the cross-instance teardown race is task
  003's problem, but flag anything this task's design makes harder for it.

## Checkpoint hints

- After the compose fragment exists and is included, with the `COMPOSE_FILES` gating in place.
- After the two `CLEAN_SLATE` sites are regated and the clean-slate regression tests pass.
- After the mount-point pre-creation and its marker (A2), including the never-touch-existing rule.
- After unit tests and the stray-file check.

## References

- [`plan/phases/mirror-mode-credentials.md`](../phases/mirror-mode-credentials.md) — the phase
  summary; its four hard constraints are Requirements 3 and 4 here.
- [`plan/notes/claude-code-credential-resolution.md`](../notes/claude-code-credential-resolution.md)
  — the nested-bind verification, the rename-replace breakage, the stray-`0644`-file hazard, the
  refresh temp/lock file locations, and the `ANTHROPIC_API_KEY` precedence.
- [`001-token-intake-and-transport-decision.md`](./001-token-intake-and-transport-decision.md) — the
  transport decision, the artifact path, and the exported variables this task consumes.
- `src/index.sh` lines ~431–479 — the snapshot guard and the compose either/or.
- `docker/docker-compose.mirror-claude.yaml`, `docker/docker-compose.claude-auth.yaml` — the two
  fragments this task sits between, and the style the new fragment follows.
- `docker/rootfs/etc/cont-init.d/04-write-credentials` — the clean-slate container-side writer,
  which stays exactly as it is.

## Status

**Outcome: succeeded.** Implemented 2026-09-05. Transport implemented: **A2** (nested single-file
bind), per task 001's recorded decision. Requirement 3 therefore applies in full; no A1/B arm was
built.

### What was built

- **`docker/docker-compose.claude-credentials.yaml`** *(new)* — the transport as a static compose
  fragment, in the two-service-line shape of `docker-compose.mirror-claude.yaml` /
  `docker-compose.claude-auth.yaml`:

  ```yaml
  services:
    ai-sandbox:
      volumes:
        - ${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE}:${HOST_HOME}/.claude/.credentials.json
  ```

  Its header comment records when it applies, that it *replaces* nothing (it stacks on
  `mirror-claude.yaml`), the three reasons it is a fragment rather than a
  `generate_volume_override()` branch, the read-write/`EBUSY` reasoning of Requirement 4, the
  mount-point hazard of Requirement 3, and the `ANTHROPIC_API_KEY` precedence of Requirement 5.
- **`src/index.sh`** — three changes, no rewrites. (1) The snapshot guard's comment is *extended*
  with a short paragraph pointing at the mirror-mode path below and noting the two are mutually
  exclusive; the original `fix-ssh` rationale is untouched. (2) The `mirror-claude.yaml` /
  `claude-auth.yaml` either/or stops being an either/or: the non-clean-slate arm now also appends
  `claude-credentials.yaml` when `AI_SANDBOX_CLAUDE_CREDENTIALS_FILE` is non-empty; the clean-slate
  arm is byte-identical to before. (3) Task 001's intake block gained two calls,
  `ensure_claude_credentials_mount_point` (fail-closed, `|| exit 1`) and
  `warn_anthropic_api_key_precedence`.
- **`src/claude-credentials.sh`** — `claude_credentials_mount_point_path()`,
  `claude_credentials_mount_point_marker_path()`, `ensure_claude_credentials_mount_point()`,
  `warn_anthropic_api_key_precedence()`; plus one line in `ensure_mirror_mode_credentials()` that
  `unset`s `AI_SANDBOX_CLAUDE_CREDENTIALS_FILE` on entry, so the compose gate and the host-state
  gate both mean "this run staged a credential" rather than "some parent process exported a path".
- **`test/unit/ai_sandbox_spec.sh`** — 18 new examples (587 total, up from 569).

### Requirement 5 decision — warn, do not merely document

`warn_anthropic_api_key_precedence()` prints one stderr line when *both* a staged credential and a
non-empty host `ANTHROPIC_API_KEY` are present. Plain `echo … 1>&2`, not `qecho`: `src/utils.sh`
exports `QUIET=1` unconditionally, so a `qecho` warning would be invisible in exactly the case it
exists for. Silent otherwise, so no existing invocation gains output.

### Requirement 4 decision — the credential bind is read-write, not `:ro`

Neither the parent `~/.claude` directory bind nor this child single-file bind carries `:ro`, and
both omissions are load-bearing for a *different* reason: the directory because refresh staging
(`.credentials.json.tmp.<8 hex>`, `.storage-write`, `.oauth_refresh.lock`) resolves there and
`EROFS` is rethrown; the file because the `rename()`→`EBUSY`→in-place-truncate-and-rewrite fallback
would hit `EROFS` under `:ro` and lose the refreshed token. Verified live (below).

### The teardown contract — for task 003

Every host-side artifact this task can create, and how teardown tells `ai-sandbox`-created state
from pre-existing user state:

| # | Path | Created by | Mode | How teardown knows it may remove it |
| - | ---- | ---------- | ---- | ---------------------------------- |
| 1 | `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/claude-credentials.json` | task 001's `ensure_mirror_mode_credentials()` | `0600` | Per-instance and `ai-sandbox`-owned by construction; `claude_credentials_artifact_path()` derives it from `SANDBOX_NAME` alone. |
| 2 | `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/claude-credentials-mountpoint.created` | this task | `0600` | The marker itself; remove alongside what it names. `claude_credentials_mount_point_marker_path()` derives it from `SANDBOX_NAME` alone. |
| 3 | `${HOME}/.claude/.credentials.json` (the bind mount point) | this task, **only when absent** | `0600`, empty | Removable **only if** marker 2 exists **and** the file is still empty (`[ ! -s ]`). |
| 4 | `${HOME}/.claude` (the directory) | this task, only when absent | `0700` | Marker 2's `claude_dir_created=true` line. |

Marker format — exactly two `key=value` lines, in this order:

```
mountpoint=<absolute host path that was created>
claude_dir_created=<true|false>
```

Four rules task 003 inherits:

1. **The marker is written if and only if this instance created the mount point.** When the host
   file already exists — a user's real credential, or another instance's pre-created mount point —
   nothing is written and no marker appears, so nothing later claims authority to delete it.
2. **Emptiness is a second, independent gate on removing #3.** Between creation and teardown the
   user may run `claude` on the host, which writes a real credential to that very path. The marker
   says `ai-sandbox` created the file, not that its current content is disposable. Check
   `[ ! -s "${mountpoint}" ]` before unlinking.
3. **Read `mountpoint=` from the marker rather than re-deriving it.** A teardown running under a
   different `HOME` than the run that created the file would otherwise target the wrong path.
4. **Cross-instance race (flagged per the task doc's third assumption).** All instances share the
   one host mount-point path. The first to start creates it and holds the only marker; later
   instances find it present and write none. So the marker-holder can tear down while another
   instance is still live. Consequences are bounded — the live instance's own bind is already
   established and keeps working (its container path resolves through the mount, not through the
   host dentry), and the worst case is that the *next* instance to start re-creates the mount point
   — but a teardown that unlinks a path another running instance still binds is worth an explicit
   decision in task 003 rather than an accident. A running-instance check, or refcounting the
   marker across instances, are the two obvious shapes.

### Validation summary

| check | result |
| ----- | ------ |
| `make lint` | clean (shellcheck across `src/`, `docker/`, `test/`); no new `# shellcheck disable` |
| `make build` | regenerates `bin/ai-sandbox.sh` with the new module content |
| `make test.unit` | 587 examples / 7 failures — the same 7 **pre-existing** failures task 001 recorded (they assert on `qecho` output that the exported `QUIET=1` default suppresses); all 18 new examples pass |
| `docker compose config` diff, mirror + credential vs mirror + no credential | **exactly one** container path differs: one added `type: bind` entry, source = the per-instance artifact, target = `<HOME>/.claude/.credentials.json`. No other line changes. |
| `read_only` in the rendered config | the only `read_only: true` is the pre-existing `~/.config` host-config bind; neither `~/.claude` nor the credential file carries one |
| token in `docker inspect` | `docker inspect ai-sandbox-credsmoke \| grep -c 'sk-ant-'` → **0**; `{{range .Config.Env}}` shows no token-bearing entry; `/proc/1/environ` inside the container shows none |
| token in the compose argv | `grep -c 'sk-ant-'` over the recorded `docker` argv → **0** |
| smoke run, `/proc/self/mountinfo` | `… /<staged-home>/.cache/ai-sandbox/credsmoke/claude-credentials.json /<staged-home>/.claude/.credentials.json rw,nosuid,nodev,relatime - virtiofs …` — correct source, correct target, **`rw`** |
| in-container credential content | `{"scopes":["user:inference"],"refreshToken":null,"tokenPrefix":"sk-ant-oat01-FAKES"}`, mode `-rw-------` |
| mirrored `~/.claude` writable | `touch $HOME/.claude/.credentials.json.tmp.deadbeef` inside the container succeeds (no `EROFS`) |
| in-place rewrite over the single-file bind | container-side `> $HOME/.claude/.credentials.json` succeeds and lands in the **per-instance cache artifact**; the host's real `~/.claude` mount point stays 0 bytes |
| **stray-file check** | see below |
| clean-slate unchanged | `-f` list byte-identical to a rollup built from the task-start commit; also asserted as a unit example |
| mirror, no credential, unchanged | `-f` list byte-identical to the same baseline rollup |
| `git diff` on the protected files | empty for `docker/rootfs/etc/cont-init.d/04-write-credentials`, `src/credentials.sh`, `src/volume-override.sh` |

**The stray-file check, observed state.** Run under a staged `HOME` whose `~/.claude` existed but
whose `~/.claude/.credentials.json` did **not** (the Keychain-only case). After
`instances create` → container running → `delete` (`docker compose down`), the host's `~/.claude`
contained exactly one new entry:

```
-rw-------@ 1 zane  staff  0 .credentials.json
```

— the pre-created `0600`, zero-byte mount point, owned by the invoking user. **No Docker-created
`0644` file appeared**, and nothing else in `~/.claude` changed. The marker
(`claude-credentials-mountpoint.created`, 132 bytes, `0600`) and the artifact
(`claude-credentials.json`, `0600`) both remained in the per-instance cache directory, which is
correct — removing all three is task 003's work. All of it was then removed by hand, and the real
host `~/.claude/.credentials.json` still does not exist (verified as a post-condition; the real
`~/.claude` and the real `~/.cache/ai-sandbox` were never written to at any point).

### Assumptions relied on

All three `## Assumptions` held. Task 001's transport decision was recorded unambiguously (A2) and
was not re-opened. Both host cases were exercised: absent `~/.claude/.credentials.json` (the smoke
run and the dispatch unit examples) and a pre-existing one (unit examples assert content, mode, and
inode are all unchanged and that no marker is written). The concurrent-instance case is covered by
a unit example and its consequence for teardown is written up as rule 4 above.

### Affected source files

- `docker/docker-compose.claude-credentials.yaml` *(new)*
- `src/claude-credentials.sh`
- `src/index.sh`
- `test/unit/ai_sandbox_spec.sh`
