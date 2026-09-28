# Mirror Mode Shared State

## Purpose and scope

Records what host state mirror mode shares with the container. The capability-based plugin preflight uses these findings to warn and refuse because of a shared state path, not merely because a host process is running. The findings come from reading the source on the main checkout at planning time. They cover item (5) of the change request.

## Findings

| Host path | How it reaches the container | Shared read-write? | Source |
|---|---|---|---|
| `~/.claude/` (whole directory) | Bind mount at the same absolute path | Yes | `docker/docker-compose.mirror-claude.yaml`, added in `src/index.sh` whenever `CLEAN_SLATE` is not `true` |
| `~/.claude/plugins/data/<plugin>-<marketplace>/` (per-plugin persistent data, e.g. `flow-sdlcforge`, `security-guidance-claude-plugins-official`) | Inside the `~/.claude` bind | Yes | follows from the row above |
| `~/.claude/projects/`, `~/.claude/sessions/`, `~/.claude/history.jsonl`, `~/.claude/file-history/`, `~/.claude/todos`/`tasks`, `~/.claude/settings.json` | Inside the `~/.claude` bind | Yes | follows from the first row |
| `~/.<plugin-name>/` (e.g. `~/.claude-mem`) | Auto-mounted per installed plugin when the directory exists | Yes | `src/volume-override.sh` "Source 3" (`list_installed_plugins` loop); skipped under `--clean` |
| `~/.config/` | Read-only lower plus overlayfs with a tmpfs upper (default) | No, container writes stay local | `docker/docker-compose.isolate-config.yaml` |
| `~/.config/` under `--no-isolate-config` | Read-write bind | Yes | `docker/docker-compose.shared-config.yaml` |
| `~/.claude.json` (user-scope MCP servers, per-project MCP servers, onboarding state) | Copied into the image at build time (`src/tool-versions.sh` copies it into the build context; `docker/Dockerfile.base` layer 13 `COPY`s it) | No: the container gets a build-time snapshot | as listed |
| Plugin `installPath`s outside `~/.claude` (e.g. under `~/.local/state/...`) | Not mounted by any compose fragment unless another mount happens to cover them | No | `installed_plugins.json` `installPath` values; no matching mount source |
| `~/playground/` | Read-write bind (overlay under `--static-playground`) | Yes | `docker/docker-compose.yaml` |

Static mode (`--clean` or `mode: static`) mounts none of the `~/.claude`, `~/.<plugin>` or `~/.config` state, which is why the preflight is scoped to mirror mode (`plugin_preflight_applies()` in `src/plugin-conflicts.sh`).

## Implications for the preflight

- **A shared path is the trigger, not a running process.** In mirror mode, a plugin's persistent state is shared with the host when any of the following exist: `~/.claude/plugins/data/<plugin>-<marketplace>/`, `~/.<plugin-name>/`, or `~/.config/<plugin-name>/` (the last only under `--no-isolate-config`). This holds whether or not a host `claude` process is running at container start. A later host session writes to the same files.
- **Cross-VM locking is the hazard for databases.** Docker Desktop shares these binds into its Linux VM through a file-sharing layer (virtiofs or gRPC FUSE). POSIX advisory locks (`fcntl` or `flock`) taken on one side are not reliably seen by the other. SQLite and similar stores rely on those locks, so two writers across the VM boundary can corrupt the database. This is why denylisted database-backed plugins (V1: exactly `claude-mem@thedotmack`) are the one case that stays a hard refusal.
- **Claude Code's own state is shared unconditionally in mirror mode.** Session transcripts, `history.jsonl` and `settings.json` are appended or rewritten by both sides. This has always been true of mirror mode and is independent of plugins. The files are mostly append-only JSONL or small whole-file rewrites rather than a lock-dependent database. This is an **accepted, documented risk** (user decision): the worst case is lost or interleaved writes, and plain text cannot be corrupted into an unusable state. The same applies to other `~/.claude`-style shared text files. The preflight adds no check and no warning for it. The docs tasks record it explicitly as an accepted risk. Databases and SQLite-like state (denylisted or unknown stateful plugins) remain the corruption risk, which the preflight does address.
- **`~/.claude.json` is not live-shared.** MCP servers declared there run inside the container from a build-time snapshot, so their configuration can be stale. Their state directories are still shared if they fall under the paths above. The scanner reads the host's `~/.claude.json` for the server list because that is the source the image snapshot was taken from.
- **The ancestor-process problem (followup fUDV) goes away.** A host `claude` process now matters only as the "live writer" condition in the denylist hard-refusal. That covers the Flow-sandbox case, where the invoking claude is the grandparent. If no denylisted plugin is loaded, a live host claude no longer blocks `instances create` or `fix-ssh`.
