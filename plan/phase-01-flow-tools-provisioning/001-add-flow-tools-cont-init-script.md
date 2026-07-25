# Add Flow Tools Cont-Init Provisioning Script

## Purpose and scope

Add a new `s6-overlay` `cont-init.d` stage,
`docker/rootfs/etc/cont-init.d/11-flow-tools-provision`, that resolves
followup `NbZK`: when the `flow` Claude Code plugin is enabled for this
container instance, run its bundled `scripts/provision-flow-tools.sh` (a.k.a.
`make link`) so `flow-claude` lands on `PATH` and the host `flow-mcp` binary
gets built/verified, without any manual step. No standard skill covers this
(it is a new, project-specific `cont-init.d` script); follow the shape and
conventions of the existing `docker/rootfs/etc/cont-init.d/10-plugin-setup`
and `docker/rootfs/etc/cont-init.d/05-install-claude` scripts closely — this
task is best understood as "one more script in that family," not a novel
mechanism.

Read `plan/overview.md`'s "Investigation findings" section before starting —
it documents *why* each design choice below is what it is (marketplace vs.
plugin-cache path resolution, mode-agnostic design, no new firewall rule, and
the hard non-fatal constraint from `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`). Do not
re-derive that investigation; apply it.

## Requirements

Create `docker/rootfs/etc/cont-init.d/11-flow-tools-provision` as a POSIX
`sh` script (`#!/command/with-contenv sh`, `# shellcheck shell=sh` — same
shebang/shellcheck-directive convention as `10-plugin-setup`), numbered `11-`
so s6's lexicographic `cont-init.d` ordering runs it strictly after
`10-plugin-setup` (which itself depends on `05-install-claude`'s `claude`
binary). Set `set -u`.

### 1. Locate every enabled `flow@<marketplace>` plugin

Read `${HOST_HOME}/.claude/settings.json` (the same host-mirrored path
`10-plugin-setup` already assumes exists for its own `CLAUDE_BIN` check
pattern — but note this script reads the *settings/marketplace* files, not
just the `claude` binary path). Use `jq` (already present in the image; see
`README.md`'s Tools list) to extract every key in `.enabledPlugins` whose
value is `true` and whose key matches the pattern `flow@<anything>` — e.g.:

```sh
jq -r '.enabledPlugins // {} | to_entries[] | select(.value == true) | .key' \
  "${HOST_HOME}/.claude/settings.json" 2>/dev/null | grep -E '^flow@'
```

**Do not assume exactly one match.** A single container instance's mirrored
`~/.claude` state can plausibly have `flow` enabled from more than one
marketplace (e.g. a developer's own real `flow@sdlcforge` alongside a
test-fixture marketplace during this very plan's own integration test — see
task 002). Loop over every matched `flow@<marketplace>` key found, processing
each independently and idempotently (see below). If `settings.json` is
missing, unreadable, or no line matches, treat this as "flow plugin not
enabled for this instance" and `exit 0` immediately — this is the common
case and must be silent (matching `10-plugin-setup`'s own early
`exit 0` when neither of its governing env vars is set).

**Why `settings.json`, not `AI_SANDBOX_PLUGINS`/`AI_SANDBOX_MARKETPLACES`.**
Those two env vars only capture *this invocation's* incremental CLI/profile
plugin requests; in `mirror` mode (the default), a plugin already enabled on
the *host* — via any mechanism, not necessarily one ai-sandbox's own CLI ever
passed — is already live inside the container the moment `~/.claude` is
bind-mounted. This is precisely the originally-reported gap in followup
`NbZK`: `flow` was enabled via ordinary host plugin installation, not via
`--enable-plugin flow`, so gating on the env vars would silently never fire
for the exact scenario this plan exists to fix. Reading `settings.json`
directly after `10-plugin-setup` has already run also correctly covers the
CLI/profile-driven case for free (10-plugin-setup's `claude plugins install`
call updates the same `settings.json`), and is mode-agnostic: in `static`
mode there is no host mirroring, but `10-plugin-setup`'s in-container
`claude plugins marketplace add`/`install` calls populate this exact,
container-local `settings.json` path before this stage runs — no special
per-mode branching is needed anywhere in this script.

### 2. Resolve each matched marketplace's `installLocation`

For each `flow@<marketplace>` key found, extract `<marketplace>` (everything
after the first `@`) and look up that marketplace's `installLocation`,
preferring `${HOST_HOME}/.claude/plugins/known_marketplaces.json`:

```sh
jq -r --arg mp "${marketplace}" '.[$mp].installLocation // empty' \
  "${HOST_HOME}/.claude/plugins/known_marketplaces.json" 2>/dev/null
```

If that yields nothing (older Claude Code version, or the entry is only
recorded in `settings.json`'s `extraKnownMarketplaces` — both were observed
present and in agreement on this project's own dev host), fall back to:

```sh
jq -r --arg mp "${marketplace}" '.extraKnownMarketplaces[$mp].source.path // empty' \
  "${HOST_HOME}/.claude/settings.json" 2>/dev/null
```

**Never use `~/.claude/plugins/installed_plugins.json`'s `installPath`** for
this — that field points at the per-plugin *cache* copy
(`~/.claude/plugins/cache/<marketplace>/flow/<version>/`), which contains
only the `plugins/flow/` subtree, never the repo-root `Makefile` or
`scripts/` this task needs (confirmed by direct inspection during planning —
see `plan/overview.md` finding 1).

### 3. Validate the resolved location, then provision

For each resolved `installLocation`:

- If empty, or the directory does not exist, or
  `${installLocation}/scripts/provision-flow-tools.sh` is not present (e.g.
  an older flow version predating this entrypoint, or a `directory`-source
  marketplace whose path isn't reachable inside this container at all — see
  overview finding 2's volume-maps caveat), print a warning to stderr naming
  the marketplace and the resolved (or empty) path, and move on to the next
  match (or `exit 0` if this was the only/last match). Do not treat this as
  fatal.
- Otherwise, run the provisioning script **as the host-mirrored user**,
  matching `10-plugin-setup`'s existing `_run()` helper exactly (same
  `/command/s6-setuidgid "${HOST_USER}" env HOME="${HOST_HOME}" ...` shape —
  copy that helper verbatim rather than inventing a new one), from within
  `installLocation`:

  ```sh
  _run sh -c "cd '${installLocation}' && bash scripts/provision-flow-tools.sh"
  ```

  `bun link`/`make build.mcp` must run as the host-mirrored user (not root)
  so `bun link`'s global-link registration and any build artifacts land with
  correct ownership in the bind-mounted checkout — exactly why
  `10-plugin-setup` already runs every `claude` invocation this same way.

  No idempotency guard is needed around this call itself:
  `scripts/provision-flow-tools.sh`'s own header comment documents it as
  "idempotent (safe to re-run)" — unlike `claude plugins marketplace
  add`/`install`, which are not natively idempotent and is why
  `10-plugin-setup` has its own "already registered"/"already enabled"
  pre-checks. Do not add a redundant pre-check here.

### 4. Hard non-fatal requirement

Per `plan/overview.md` finding 5: `docker/Dockerfile.base` bakes in
`ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, which halts the **entire container
boot** if *any* `cont-init.d` script exits non-zero. This script must
therefore:

- Never use `set -e`.
- Guard every fallible command (the `jq` calls, the provisioning invocation)
  so a failure only ever produces a `printf ... >&2` warning, never an
  unguarded non-zero return that reaches the script's own exit.
- End with an explicit, unconditional `exit 0` as the script's last line,
  reached regardless of which branch above was taken.

This is stricter than ordinary "best effort" framing — a bug that lets this
script exit non-zero takes down container boot for every user, including
those with no interest in flow at all, not merely a missing-plugin skip.

## Validation

- `make lint` passes (shellcheck covers `docker/`, including this new
  script; use `# shellcheck shell=sh` at the top as the existing scripts do,
  and add an inline reason comment for any disabled check per this
  project's shellcheck-disable convention).
- Manual/inspection check: confirm the script contains no `set -e` and that
  every logical exit path reaches `exit 0` (no bare `exit 1`, no unguarded
  command whose failure would propagate a non-zero script exit).
- Confirm `docker/Dockerfile.base`'s existing `RUN chmod +x /etc/cont-init.d/*
  ...` wildcard picks up the new file with no other Dockerfile change needed
  (verified during planning: it is a glob, not an explicit file list).
- Confirm ordering: the new file is named so it sorts after `10-plugin-setup`
  lexicographically (`11-flow-tools-provision`).
- Full end-to-end behavioral validation (enabled/absent/idempotent/
  non-fatal-on-failure) is covered by task 002's integration test — this
  task's own validation is limited to static/lint checks plus a local manual
  smoke run if convenient (e.g. `ai-sandbox --clean start` on a machine with
  flow enabled, then `ai-sandbox user-exec zsh -c 'command -v flow-claude'`),
  not a required gate for this task's completion.

## Assumptions

- `jq` is present in the image (confirmed: `README.md`'s Tools list; already
  relied on by `10-plugin-setup`'s own sibling logic for its file-marketplace
  manifest parsing).
- `bash` is present in the image (needed to run
  `scripts/provision-flow-tools.sh`, which itself uses `bash`-only
  constructs like `${BASH_SOURCE[0]}`) — confirmed available via the base
  image's shell toolchain; `10-plugin-setup` itself is POSIX `sh` but this
  task's target script is the flow repo's own `bash` script, invoked via an
  explicit `bash scripts/provision-flow-tools.sh` call, not sourced or run
  via `sh`.
- No new Docker image layer, Dockerfile change, or firewall/capability
  change is required or in scope for this task (see overview finding 4).

## References

- `docker/rootfs/etc/cont-init.d/10-plugin-setup` — the closest existing
  precedent; copy its `_run()` helper, its pipe-separated-list style (not
  applicable here, single value per key, but keep the same quoting/guard
  discipline), and its warn-and-continue idiom verbatim where they apply.
- `docker/rootfs/etc/cont-init.d/05-install-claude` — the other adjacent
  precedent for a `HOST_HOME`-relative binary-presence check with a graceful
  skip.
- `/Users/zane/playground/sdlcforge/flow/scripts/provision-flow-tools.sh` —
  the actual script this task invokes; read it in full before implementing
  (referenced here via the `plugin_root`'s parent repo checkout, i.e.
  `plugin_root/../../scripts/provision-flow-tools.sh` relative to
  `plugins/flow/`).
- `/Users/zane/playground/sdlcforge/flow/Makefile`'s `link:` target — confirms
  `make link` is a thin wrapper (`bash scripts/provision-flow-tools.sh`); this
  task invokes the script directly rather than via `make link`, since `make`
  itself is not guaranteed to be in this image's default `PATH` for the
  host-mirrored user in every profile (bash is a safer, more minimal
  dependency to assume here — confirm at implementation time whether `make`
  is already guaranteed present per `docker/Dockerfile.base`/`base` profile
  before deciding definitively; if `make` is confirmed always present,
  either invocation form is acceptable, but prefer the direct script
  invocation for one fewer moving part).
- `docker/Dockerfile.base` (search `S6_BEHAVIOUR_IF_STAGE2_FAILS`) — the
  fail-closed constraint this task's non-fatal requirement exists to satisfy.
- `docs/architecture.md`'s "Egress firewall" and "Capability-driven dynamic
  firewall rules" sections — background for why this task deliberately adds
  no firewall change (Phase 2 documents the resulting caveat).

## Metadata

architectural_impact: true

## Status

**Outcome:** succeeded
**Date:** 2026-07-25

Implemented `docker/rootfs/etc/cont-init.d/11-flow-tools-provision` following
`10-plugin-setup`/`05-install-claude`'s conventions exactly: `#!/command/with-contenv sh`,
`# shellcheck shell=sh`, `set -u`, no `set -e`, and the `_run()` s6-setuidgid
helper copied verbatim. The script reads `${HOST_HOME}/.claude/settings.json`
for every `flow@<marketplace>` key with value `true`, resolves each
marketplace's `installLocation` (preferring `known_marketplaces.json`,
falling back to `settings.json`'s `extraKnownMarketplaces`), and — when a
`scripts/provision-flow-tools.sh` is present at that location — runs it as
the host-mirrored user via `_run sh -c "cd '<installLocation>' && bash
scripts/provision-flow-tools.sh"`, exactly as specified. Every fallible
command is guarded; both exit points in the script are `exit 0`.

**Validation summary:**
- `shellcheck docker/rootfs/etc/cont-init.d/11-flow-tools-provision` — passed
  directly (exit 0, no warnings).
- `make lint` — passed (exit 0), but does **not** actually exercise this file
  (or any pre-existing `cont-init.d` script): `make/15-dynamic-resources.mk`'s
  `SDLC_ALL_SHELL_FILES` glob is `find . -type f -name '*.sh'`, and every
  `cont-init.d` script (including all pre-existing siblings) is
  extension-less per s6-overlay's stage-naming convention, so none of them
  are in the file set `make lint`'s shellcheck invocation covers. This is a
  pre-existing gap unrelated to this task; flagged for the manager rather
  than fixed here since the Makefile fragments are `@sdlcforge/gen-make`
  generated ("Do not edit manually").
- Manual inspection confirmed: no `set -e` anywhere in the file; both exit
  paths (line ~25 early-exit, and the final unconditional exit at EOF) are
  `exit 0`; no bare `exit 1`; no unguarded fallible command reaches the
  script's own exit.
- Confirmed `docker/Dockerfile.base`'s `RUN chmod +x /etc/cont-init.d/* ...`
  is a glob (not an explicit file list) — the new file needs no Dockerfile
  change, and its on-disk mode (`644`, non-executable) matches the existing
  sibling scripts (`05-install-claude`, `10-plugin-setup`), which rely on
  that same build-time chmod.
- Confirmed filename ordering: `11-flow-tools-provision` sorts after
  `10-plugin-setup` lexicographically.
- Full end-to-end behavioral validation is out of scope for this task per
  the task doc (deferred to task 002's integration test); no manual smoke
  run was performed (requires a host with `flow` plugin enabled and a live
  container boot, not exercised here).

**Assumptions applied:** `jq` and `bash` are present in the image (confirmed
via `README.md`'s Tools list and `docker/Dockerfile.base`'s package
install); `make` is also confirmed present in `docker/Dockerfile.base`
(explicit `make \` package line), so either invocation form was viable —
the direct `bash scripts/provision-flow-tools.sh` form was used per the task
doc's stated preference.
