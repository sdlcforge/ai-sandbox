# Source Survey Of The Six Gaps

## Purpose and scope

What the `ai-sandbox` sources at `/Users/zane/playground/ai-sandbox` actually do today for each of
the six gaps this plan addresses, read on 2026-09-04. This is the "is it already solved, and where
exactly does the fix land" pass that precedes design. It records two places where the incoming
empirical evidence is incomplete or contradicted by the source, so the phases below are designed
against the code rather than against the report of the code.

The empirical behavior these gaps produce is documented in the `flow` project's plan worktree and
is not restated here:
[`user-exec-interactive-verification.md`](/Users/zane/playground/sdlcforge/flow/worktrees/plan/flow-claude-ai-sandbox/plan/notes/user-exec-interactive-verification.md)
(gaps 1–3) and
[`flow-profile-container-verification.md`](/Users/zane/playground/sdlcforge/flow/worktrees/plan/flow-claude-ai-sandbox/plan/notes/flow-profile-container-verification.md)
(gaps 4–6). Gap 6's root cause is investigated separately in
[config overlay uid root cause](./config-overlay-uid-root-cause.md).

## Gap 1 — argv flat-scanning: not solved; parser restructure required

`parse_options()` (`src/options.sh`) is one function with five phases. Two of them scan tokens that
belong to the forwarded command:

- **Phase 1** (lines 212–245) walks the *entire* argv before any command word is identified,
  matching `--force`, `--yes|-y`, `--quiet|-q`, `--help|-h`. `--help` sets `CMD=help` and the
  function returns immediately at line 248. Any token it does not recognize — flag or not — is
  pushed onto `positional` and re-scanned later. Its `--` arm (line 227) only ends *Phase 1's*
  loop; the tokens after `--` still go through Phase 3, so `--` is not a terminator.
- **Phase 3** (lines 444–645) flat-scans everything left after the command word, consuming
  `--profile`, `--mode`, `--no-isolate-config`, `--static-playground`, `--add-marketplace`,
  `--enable-plugin`, `--enable-all`, `--allow-egress`, `--add-host`, `--clean`, `--enter`,
  `--json`, `--test-check`, and hard-erroring on `--no-chromium`/`--no-docker`/`-D`/`--docker`.
  Only unmatched tokens reach `ARGS`, which is what `user-exec`/`root-exec`/the docker-compose
  passthrough forward (`src/index.sh` lines 643–647, 698).

There is no existing notion of a passthrough boundary anywhere in the parser.

**Back-compatible behaviors any fix must preserve** (each has unit coverage in
`test/unit/ai_sandbox_spec.sh`'s `parse_options()` describe block, lines 1820+):

| Invocation | Required outcome | Spec line |
|---|---|---|
| `mybox stop --profile x` | flags *after* a non-forwarding verb are still ai-sandbox's | 1994 |
| `myname --profile x start` | verb pushed past leading flags is promoted to `CMD` | 1945 |
| `myname --profile x start stop` | promotion fires once; the rest goes to `ARGS` | 1972 |
| `mybox --add-marketplace file:///two --enable-plugin flow --clean` | flag parsing with `CMD` defaulted to `enter` | 1935/2002 |
| `instances create mybox --mode static` | `create` keeps its own flag set | 1896 |

Note that a leading flag before the *name* that Phase 1 does not recognize already fails today:
`ai-sandbox --json mybox detail` reaches Phase 2 with `first_arg=--json`, which
`validate_sandbox_name()` rejects. So "global flags may precede the name" is only true for the
four Phase 1 flags, and no fix needs to widen that.

## Gap 2 — signal forwarding: not solved, and `docker exec` cannot do it for us

`src/index.sh` line 645 runs `docker compose ... exec` as an ordinary foreground child of the
launcher's `bash`, with no `trap` and no `exec`. That is the whole reason for the empirically
observed behavior. Two constraints shape the fix:

- **`docker exec` has no signal-proxy.** Unlike `docker run --sig-proxy` (default on),
  `docker exec` does not forward signals received by the client to the in-container process.
  Trapping and re-raising on the client side therefore cannot work; the signal has to be delivered
  *inside* the container.
- **The in-container pid is not otherwise knowable.** Matching on `docker top` output is fragile.
  The robust shape is a tiny shim baked into the image that records its own `$$` to a
  per-invocation path on a tmpfs and then `exec "$@"` — since it `exec`s, the recorded pid *is*
  the final process — with the host trap doing `docker exec -u root <container> kill -<sig> <pid>`.
  A shim keeps the caller's argv opaque (it forwards it unmodified), so it composes with gap 1
  rather than fighting it.

Exit-status propagation is already correct today and must not regress; moving from a foreground
child to background-plus-`wait` is exactly where that is easy to break (`wait` returns `128+sig`
when a trap fires, and needs a second `wait` on the same pid to obtain the child's real status).

## Gap 3 — `TERM` forwarding: not solved anywhere

`TERM` appears nowhere in `docker/docker-compose.yaml`, `docker/Dockerfile.base`, or any `src/*.sh`
(the only near-hit is `ENV S6_CMD_USE_TERMINAL=1`). `docker compose exec` accepts `-e`, so the fix
is small. Worth noting that the gap is **not** limited to `user-exec`: `start_shell()`
(`src/utils.sh` lines 70–85), which backs `enter` and `attach`, has the same omission, so an
interactive `ai-sandbox <name> enter` also gets Docker's default `TERM=xterm`. A fix scoped to
`user-exec` alone would leave the more visible interactive path broken.

## Gap 4 — profile-declared mounts: not solved, but the evidence overstates the blocker

There is genuinely no mount field: `bin/profile-installer.js`'s `KNOWN_KEYS` (line 65) has no
`mounts` entry, and its three merge classes are `STRING_LIST_FIELDS`, `OBJECT_LIST_FIELDS`
(`skills`/`hooks`/`agents`), and `SCALAR_FIELDS` (line 82–84). Mounts come from exactly three
places, all in `generate_volume_override()` (`src/volume-override.sh`): the `~/.<plugin>`
dot-dir auto-detection, `~/.config/ai-sandbox/volume-maps`, and — this is the part the incoming
evidence misses — an automatic read-only bind for every `file://` **marketplace** entry.

`flow-profile-container-verification.md` §3 states that "adding profile `marketplaces:` entries
does **not** solve it: the field only accepts `https://` or `file://`, and a `file://` URL to an
unmounted path is just as absent". That is not what the code does. `src/index.sh` line 377 folds
the merged profile's `marketplaces` into `AI_SANDBOX_MARKETPLACES`, and
`src/volume-override.sh` lines 111–159 emit, for each `file://` entry, a bind at the identical
path:

```bash
mounts+=("${_mount_path}:${_mount_path}:ro")
```

So a profile declaring `marketplaces: ["file:///Users/zane/.local/share/sdlcforge-flow-source"]`
would already have mounted the Flow marketplace source without any `volume-maps` edit. Three
caveats keep this from being the answer:

1. It is **`:ro`**. The `11-flow-tools-provision` stage runs that checkout's own
   `provision-flow-tools.sh`, which builds `flow-mcp` into the checkout — a read-only mount
   breaks it.
2. It couples a mount to a marketplace declaration, and adding a `file://` marketplace entry has
   the side effects `flow-profile-container-verification.md` correctly names (it forces
   `metadata.local: true` and makes the profile unshareable).
3. It covers exactly one shape of path and nothing else.

A first-class `mounts:` field remains the right fix; this note exists so the phase is not written
as if no mount mechanism reachable from a profile exists at all, and so the implementer knows
`generate_volume_override()` already has the emission point, the `${HOME}/playground` skip rule
(lines 96–107, 143–155), and the nested-bind read-only hazard those skip rules exist to avoid.

Two integration points a `mounts:` field must not miss:

- **Container identity.** `running_config_matches()` (`src/utils.sh`) compares an explicit list of
  `ai.sandbox.*` labels. The composition hash is computed over profile *names* plus capabilities,
  not profile *content*, so editing a profile's `mounts:` list would change the container's real
  mount set without changing any compared dimension — a silent no-op on the next `start`. The
  precedent to follow is `ai.sandbox.add-host`/`ai.sandbox.allow-egress`.
- **Build staleness.** `is_build_stale` already tracks each resolved profile YAML's mtime, so a
  `mounts:` edit does force an image rebuild; it is only the *container recreate* decision that is
  blind.

## Gap 5 — mirror-mode credentials: the machinery exists and is gated on `--clean`

Three pieces already exist and work:

- `ensure_clean_slate_credentials()` (`src/credentials.sh`) reads the macOS Keychain item
  `Claude Code-credentials` (hex-encoded JSON, `xxd -r -p`), validates `.claudeAiOauth`, falls
  back to `~/.claude/.credentials.json`, warns on an expired `expiresAt`, and exports
  `AI_SANDBOX_CREDENTIALS_JSON_B64`.
- `docker/docker-compose.claude-auth.yaml` passes that variable into the container.
- `docker/rootfs/etc/cont-init.d/04-write-credentials` base64-decodes it to
  `${HOST_HOME}/.claude/.credentials.json`, `chown`s to `${HOST_USER}`, `chmod 0600`.

The gating is two `if`s, both keyed on `CLEAN_SLATE`: `src/index.sh` line 453 (whether to snapshot
the credentials at all) and lines 475–479 (whether to add `docker-compose.mirror-claude.yaml` or
`docker-compose.claude-auth.yaml` to `COMPOSE_FILES`, as an either/or).

**The reason this is not a two-line change.** In mirror mode `docker-compose.mirror-claude.yaml`
bind-mounts the host's `~/.claude` read-write. `04-write-credentials` writes to
`${HOST_HOME}/.claude/.credentials.json` — which, in mirror mode, *is the host path*. Naively
running the existing stage in mirror mode would therefore materialize a plaintext OAuth token at
`~/.claude/.credentials.json` **on the host**, on a machine whose Claude Code credentials
deliberately live only in the Keychain today. That is precisely remedy (b) that the prior research
flagged as "an at-rest-secret decision the user must make", arrived at by accident rather than by
consent. Any mirror-mode credential design has to answer where the credential lands such that it
is visible to the container and *not* newly persisted on the host, and that answer depends on
facts about Claude Code's own credential resolution that this survey cannot establish from
`ai-sandbox`'s sources.

Design shapes worth evaluating, none yet verified:

- **Per-instance host-side ephemeral file, bind-mounted over the single path.** Write the extracted
  credential `0600` to `${XDG_CACHE_HOME}/ai-sandbox/<instance>/claude-credentials.json` and bind
  it at `${HOST_HOME}/.claude/.credentials.json` (a nested bind inside the mirrored `~/.claude`;
  Docker applies parent-before-child so this works). In-container token refreshes land in the
  cache file, never in the mirrored `~/.claude`. Costs a new at-rest secret in the cache dir, and
  needs `delete`/`clean` to remove it.
- **Environment-only injection.** If Claude Code accepts a token through the environment, nothing
  touches disk at all — but an access token expires and there is no refresh path, which is poor for
  a long-lived Flow manager session, and env vars are readable via `docker inspect`.
- **Explicit opt-in that does write the host file**, with a consent prompt. Simplest, but changes
  host state.

## Gap 6 — copy-on-write `~/.config` ownership

See [config overlay uid root cause](./config-overlay-uid-root-cause.md). In short: the prior
note's stated cause (`:ro` binds) is disproved; the real mechanism is that Docker Desktop's
virtiofs presents bind contents with the *container-created* uid (root, for `ai-sandbox`, as
required by s6-overlay), virtiofs does not enforce that ownership on reads but overlayfs does, and
a post-mount `chown -R` over an overlay mounted with `metacopy=on` is a verified, zero-data-copy
remedy. The same defect exists in `06-overlay-playground`.
