# Investigation Findings

Verified against the checkout as of 2026-07-25 (baseline `main`, commit
`c75492a`). Later tasks should re-confirm line numbers before editing —
they will drift as earlier phases/tasks in this plan land — but should not
need to re-derive these findings from scratch.

## 1. `--test-check` is unconditional and mount-blind

- `src/plugin-conflicts.sh:gather_plugin_conflicts()` (lines 9-34) builds its
  `pgrep` patterns from `${HOME}` (line 10: `plugin_cache="${HOME}/.claude/plugins/cache"`)
  but its *process-name* sweep (`pgrep -fl '(^|/)claude( |$)'`, line 15) matches
  on argv/comm content, not on the matched process's own `$HOME` — it will find
  the live orchestrating `claude` process regardless of what `$HOME` this
  invocation of `ai-sandbox` itself has set. Overriding `$HOME` for a test
  invocation does **not** by itself make this sweep pass.
- `src/status.sh:do_status()` (lines 267-294) is what `detail --test-check`
  actually runs: it calls `gather_plugin_conflicts()` directly (line 279),
  then `has_plugin_conflicts && return 1 || return 0` when
  `STATUS_TEST_CHECK=true` (lines 284-286). This is a **separate** code path
  from `check_host_plugin_conflicts()` (same file,
  `src/plugin-conflicts.sh:44-77`), which is what actually gates real
  `start`/`enter`/`up` (`src/index.sh:300-306`, itself already scoped to
  `EFFECTIVE_MODE == mirror` only). A mount-aware fix scoped to the
  `STATUS_TEST_CHECK` path in `do_status()` cannot accidentally weaken the
  real `start`/`enter`/`up` gate, since that gate is a different call site
  entirely.
- **Proposed mechanism**: compare this invocation's effective `$HOME` against
  the OS's canonical home directory for the current user — a value
  independent of the `$HOME` env var, so it can't be spoofed by simply
  exporting a different `$HOME` while still mirroring the real profile
  (`dscl . -read /Users/"$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}'`
  on macOS; this project is already macOS-first and other host-detection
  code, e.g. `compute_lan_cidr()` in `src/utils.sh`, is already macOS-only
  with an explicit non-macOS warn-and-noop fallback — follow that same
  precedent here). When `$HOME` differs from the canonical system home
  *and* the eventual test run's `EFFECTIVE_MODE` would be `mirror` against
  that (different, fixture) home, there is no possible collision with the
  live session's real `~/.claude`/`~/.claude-mem`, so the check may pass.
  When they match (a bare `detail --test-check` with no HOME override,
  e.g. accidental direct invocation, or genuine real-mirror-mode usage),
  the existing block must still apply unchanged.
- **Critical dependent requirement**: the staged-HOME fixture (finding 2
  below) must not itself copy the live, mutable `~/.claude-mem` SQLite state
  into the fixture — only a fixture with genuinely fresh/no claude-mem state
  actually closes the real hazard this check exists for. A fixture that
  cloned the live plugin-worker state would make the mount-aware check pass
  while reintroducing exactly the collision it's meant to prevent.

## 2. Mount wiring already keys off `${HOST_HOME}`, derived dynamically from `$HOME`

- `src/index.sh:546`: `export HOST_HOME=${HOME}` — set fresh on every
  invocation, from whatever `$HOME` the process sees.
- Every compose overlay that mounts host identity state reads `${HOST_HOME}`,
  not a baked-in path: `docker/docker-compose.yaml` (playground bind, line
  121), `docker/docker-compose.mirror-claude.yaml` (`~/.claude` bind, line 8),
  `docker/docker-compose.isolate-config.yaml` (lines 17, 24, 34),
  `docker/docker-compose.shared-config.yaml` (line 8),
  `docker/docker-compose.static-playground.yaml` (lines throughout). The
  `02-overlay-config`/`06-overlay-playground` cont-init scripts
  (`docker/rootfs/etc/cont-init.d/`) mount their overlays at
  `${HOST_HOME}/.config` / `${HOST_HOME}/playground` respectively (both
  read `HOST_HOME` from the container's own env, populated from the compose
  `HOST_HOME` build arg / `ai-sandbox` service — ultimately the host
  `$HOME` at invocation time).
- Most other host-side lookups read `$HOME` directly (not `HOST_HOME`) and
  will also pick up an overridden `$HOME` automatically:
  `src/plugin-conflicts.sh` (`gather_plugin_conflicts()`, line 10),
  `src/utils.sh:list_installed_plugins()` (line 1071:
  `${HOME}/.claude/plugins/installed_plugins.json`),
  `src/volume-override.sh:generate_volume_override()` (line 56:
  `${HOME}/.config/ai-sandbox/volume-maps`, and the `GENERATED_COMPOSE` path
  computed in `src/index.sh:462`:
  `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/...`).
  `bin/profile-installer.js`'s `XDG_CONFIG_HOME`/`XDG_CACHE_HOME` defaults
  (lines 96-104) fall back to Node's `os.homedir()`, which on POSIX respects
  a `$HOME` env override — so profile discovery (`~/.config/ai-sandbox/profiles/`)
  also follows a staged `$HOME` automatically.
- **Known exceptions/requirements for the staging fixture**:
  - `src/tool-versions.sh:53` — `cp ${HOST_HOME}/.claude.json
    ${TOOL_CACHE_DIR}/.claude.json` inside `resolve_and_download_tools()`,
    called unconditionally (no existence guard, `set -euo pipefail` at the
    top of `src/index.sh`) for `CMD` in `{enter, start, up, build, create}`
    (`src/index.sh:596-598`). The staged fixture **must** contain a
    `${HOST_HOME}/.claude.json` file or every one of those commands will
    hard-fail before reaching the plugin-conflict/compose-assembly phases.
    Open implementation question (not user-blocking, but worth an explicit
    Assumptions note in whichever task builds the fixture): copy the real
    host `~/.claude.json` (needed if any spec exercises genuine `claude`
    auth) vs. a minimal stub (sufficient if the integration suite only
    needs the file to exist for the build-context `COPY`, which is the case
    for every current spec — none of them appear to invoke `claude` for
    real auth-dependent behavior). Default recommendation: start with a
    stub and only copy the real file if a specific spec is found to need
    it.
  - `docker/Dockerfile.base:116` — `RUN mkdir -p ${HOST_HOME}/playground`
    (image-build-time, inside the *image's own* filesystem, not a host
    requirement) and `docker/docker-compose.yaml:121` — the base compose
    file's unconditional `${HOST_HOME}/playground:${HOST_HOME}/playground`
    bind (README's "Playground isolation" section: unconditional regardless
    of mode). The **host-side** `${HOST_HOME}/playground` directory must
    exist before `docker compose up`, or Docker will auto-create it
    (typically root-owned, which can then cause permission friction for the
    non-root container user). The staging fixture must explicitly create an
    empty, correctly-owned `playground/` subdirectory.
  - SSH keys are **not** mounted at all — only the `SSH_AUTH_SOCK` socket
    path is bind-mounted (`docker/docker-compose.yaml:124`), and that path
    comes from the host env `$SSH_AUTH_SOCK`, which does not follow `$HOME`.
    Confirmed non-issue: no SSH fixture content is needed.

## 3. Image tagging/staleness does not account for the effective mirrored home

- `src/utils.sh:profile_image_suffix()` (lines 833-835) derives the image
  tag suffix **only** from `PROFILE_COMPOSITION_HASH` (profile names +
  resolved capabilities) — `printf 'profile-%s\n'
  "${PROFILE_COMPOSITION_HASH:-default}"`. `HOST_HOME`/`$HOME` never enters
  the tag.
- `src/utils.sh:is_build_stale()` (lines 859-919) checks: the image's
  presence, its stored `ai.sandbox.profile-hash` label against
  `PROFILE_COMPOSITION_HASH`, the `docker/` tree's mtime, the assembled
  Dockerfile's mtime, and each profile input file's mtime. It never
  inspects `HOST_HOME`/`$HOME` in any form.
- `docker/Dockerfile.base` bakes the build-time `HOST_HOME` value into the
  image at multiple points: `ARG HOST_HOME` / `ENV HOST_HOME=${HOST_HOME}`
  (lines 90-91), `docker/scripts/create-user.sh:32`
  (`useradd ... -d "$HOST_HOME" -m ... "$HOST_USER"` — the Linux user's
  actual home directory inside the image), `WORKDIR ${HOST_HOME}` (line
  102), and `COPY --from=tool-cache .claude.json ${HOST_HOME}/.claude.json`
  (line 178, sourced from the file `resolve_and_download_tools()` copied
  into the build context per finding 2 above).
- **Consequence**: a staged-HOME test build and a normal interactive build
  with the same profile composition currently resolve to the **same** image
  tag (`ai-sandbox:profile-<hash>`) despite having a different baked-in
  `HOST_HOME`/user home directory. Whichever build runs second silently
  overwrites the image the other one depends on — either corrupting the
  image normal interactive `ai-sandbox` usage relies on with a
  fixture-`HOST_HOME`-baked image, or vice versa. This must be fixed
  (image tag or staleness check keyed on the effective `HOST_HOME`, or an
  equivalent derived marker) **before** any staged-HOME build is allowed to
  run, including phase 1's own small-scale validation task.

## 4. Shared-resource collisions independent of HOME

- **`SANDBOX_NAME` defaults to `""`.** `src/options.sh:parse_options()`
  initializes `SANDBOX_NAME=""` (line 159) and it stays empty for the
  default/bare invocation. `src/utils.sh:sandbox_container_name()` (lines
  13-15) then produces the literal container name `ai-sandbox-` (trailing
  dash, empty suffix), and `src/index.sh:533`
  (`COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"`) produces the literal
  compose project `ai-sandbox-`. Two concurrent invocations against the
  default instance — two test runs, or a test run alongside interactive
  use — collide on this exact container name and on every
  compose-project-scoped resource (the `firewall-handshake` named volume,
  and — when `--static-playground` is active — the `playground-overlay`
  named volume).
  - **Existing precedent to generalize** (already in the test suite, not
    invented by this plan): `test/integration/named_instance_enter_spec.sh`
    uses a named instance (`enter-test`, with an explicit comment
    explaining it avoids colliding with the default instance),
    `clean_container_spec.sh` uses `credtest`, and
    `docker_proxy_teardown_spec.sh` / `docker_proxy_dropped_profile_spec.sh`
    / `docker_proxy_explicit_profile_override_spec.sh` /
    `docker_proxy_fix_ssh_explicit_override_spec.sh` each use their own
    `docker-td-*` names, provisioned via `instances create <name>
    [options]`. This is a proven, low-risk pattern — phase 2's naming-
    convention task should generalize it (e.g. derive a
    per-run-unique suffix, not just a per-spec-file-unique literal, so two
    *concurrent* `make test.integration` invocations don't collide on the
    same literal name either) rather than invent a new mechanism.
  - **Specs still using the shared, unnamed default instance** (confirmed
    via `grep -n "start --quiet\|delete --quiet\|BeforeAll\|AfterAll"` — the
    absence of a name argument before the verb is the signal): at minimum
    `container_spec.sh`, `add_host_spec.sh`, `allow_egress_spec.sh`,
    `network_allow_spec.sh`, `host_access_spec.sh`, `lan_access_spec.sh`,
    `web_search_spec.sh`, `static_playground_spec.sh`,
    `multi_capability_spec.sh`, `container_boot_spec.sh`,
    `firewall_fail_closed_spec.sh`, `lifecycle_spec.sh`,
    `flow_tools_provision_spec.sh`, `plugin_install_spec.sh`,
    `docker_proxy_spec.sh`. Phase 3 should re-enumerate this list against
    the current checkout (it will have shifted once phase 2's tasks land)
    rather than trust this exact list.
- **Fixed, non-project-scoped docker-proxy sidecar name (followup DvGv).**
  `docker/docker-compose.proxy.yaml:11` — `container_name:
  ai-sandbox-docker-proxy`, a literal, not derived from `${COMPOSE_PROJECT}`
  or `${SANDBOX_NAME}` in any way. Six existing specs already hardcode this
  same literal, several with comments explicitly acknowledging it as a
  known, fixed-name limitation:
  `docker_proxy_start_drift_spec.sh:81`, `docker_proxy_spec.sh:21`,
  `docker_proxy_explicit_profile_override_spec.sh:65`,
  `docker_proxy_dropped_profile_spec.sh:53`,
  `docker_proxy_teardown_spec.sh:46,84,101,118,161`,
  `docker_proxy_fix_ssh_explicit_override_spec.sh:48`. Fixing this requires
  both the compose-file change (scope `container_name` to
  `${COMPOSE_PROJECT}` — e.g. `${COMPOSE_PROJECT}-docker-proxy` — or drop
  the explicit `container_name:` entirely and let Compose's default
  per-project naming apply) **and** updating all six specs' hardcoded
  literal references to compute the same per-instance name their own
  `instances create <name> ...` calls already use.
- **`do_create()` error-swallowing (followup 1C2m, not one of the four
  explicitly-named followups but directly relevant).** `src/index.sh:604`
  invokes `do_create || exit $?`. Under bash's documented `set -e`
  exception for a compound command used as the left operand of `||`,
  errexit is suppressed for `do_create()`'s entire body
  (`src/create.sh:9-57`) — so a real failure inside it (e.g. `docker
  compose up -d` failing on a container-name conflict, which is exactly the
  kind of failure a concurrent-creation race could trigger) is silently
  swallowed and `do_create()` still prints `"Sandbox '...' created and
  started."` on stdout. Phase 2 should fix this (e.g. capture `do_create`'s
  own internal command failures with an explicit `local rc=$?` pattern
  rather than relying on the outer `||`) so the new concurrency-focused
  tests this plan adds can trust their own pass/fail signal.
- **Makefile test invocation itself.** `make/60-test.integration-bash.mk`
  (generated by `@sdlcforge/gen-make`, "Do not edit manually" header,
  trailing hash comment) recipe (lines 16-29) runs `./bin/ai-sandbox.sh
  detail --test-check` then `shellspec test/integration` with no HOME
  override of its own — both need to run against the same staged `$HOME`
  phase 1 establishes. Given the generated-file constraint, prefer wiring
  this through a small helper script the Makefile recipe merely calls
  (minimizing the literal diff to the generated fragment) over inlining
  staging logic directly into the `.mk` file.

## 5. Non-findings / confirmed non-issues

- SSH agent forwarding: confirmed not affected by HOME staging (finding 2).
- `bin/profile-installer.js`'s `XDG_CONFIG_HOME`/`XDG_CACHE_HOME` resolution
  already follows an overridden `$HOME` via `os.homedir()` — no code change
  needed there for the staging mechanism itself.
- `test/spec_helper.sh`'s top-level `container_exec()` helper hardcodes the
  literal container name `ai-sandbox` (no trailing dash/suffix at all,
  distinct from `sandbox_container_name()`'s actual `ai-sandbox-<name>`
  scheme) — but every current caller (`container_spec.sh`,
  `firewall_fail_closed_spec.sh`) shadows it with a local, correctly-scoped
  redefinition before use. Confirmed dead/unreachable as currently written;
  not a concurrency hazard and out of scope for this plan.
