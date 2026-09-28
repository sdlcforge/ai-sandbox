# Add Prerequisites Preflight

## Purpose and scope

Replace raw "command not found" failures and exit 127 with actionable errors when a required host tool is missing (the prerequisites part of audit finding M12). Today, with `docker` off PATH, `ai-sandbox ls` prints `Instances:` and exits 127. With `node` missing, `<name> detail` prints `bin/ai-sandbox.sh: line N: node: command not found`. This is a standard implementation task. The scope is a new prerequisite-check helper in `src/utils.sh`, its call sites in `src/index.sh`, and unit tests. The friendly error for a stopped instance on `user-exec`/`root-exec` is out of scope, because Flow string-matches docker compose's `is not running` text. The `~/playground` existence check is also out of scope.

## Requirements

1. **The helper.** Add a helper, for example `require_tools <tool>...`, that checks each tool with `command -v`. For the first missing tool it prints a single actionable error on stderr and exits `AI_SANDBOX_EXIT_PRECONDITION` (3, from task 001). The error names the tool, says which part of ai-sandbox needs it, and gives an install hint: Docker Desktop for `docker`, `brew install jq` for `jq`, Node.js for `node`. Add a separate check for Docker Compose v2 (`docker compose version` succeeds) with its own message. Run it only for commands that invoke `docker compose`.
2. **Per-command requirements.** Derive the matrix by reading the code paths, and record it in a comment next to the call site. The minimum is:
   - `help` and `--version` (the latter only if task 003 has merged): nothing.
   - `ls` and `instances ls`: `docker` (the CLI only; a stopped daemon is still tolerated as today) and `jq` if the listing uses it.
   - `kill-local-ai`: `jq`, because `list_installed_plugins` uses it. `pgrep`/`ps` are base macOS tools and are not checked.
   - `profiles ls`/`profiles create`, and a profile-kind name's `detail`/`delete`: whatever those paths actually invoke. `profiles create` uses `node -e`.
   - Every path that reaches the profile-installer step (`node "${PROFILE_INSTALLER}"`) needs `docker`, `node`, and `jq`. Paths that run `docker compose` also need Compose v2.
3. **Check before output.** The check runs before the command prints anything, so no partial output such as `Instances:` precedes the error. Keep `detail`'s tolerance of a *stopped daemon*. The existing `check_docker` / `docker desktop start` logic is unchanged; it covers the daemon, not the CLI.
4. **No regression on the happy path.** With every tool present, the output of every command is unchanged. The checks print nothing on success, even under `-v`.
5. **Unit tests.** Stub `command -v` or `PATH`, following the existing spec conventions. Cover:
   - Each tool missing gives the right message, exit 3, and empty stdout.
   - Compose v2 missing gives its own message.
   - All tools present gives silence and success.
   - Add at least one end-to-end example running `./bin/ai-sandbox.sh ls` with a `PATH` that lacks `docker`. It must exit 3, not 127, and must not print `Instances:`.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'require_tools'`, or the pattern your new block uses, passes.
- Manual check: `env PATH=/usr/bin:/bin ./bin/ai-sandbox.sh ls; echo $?` prints one actionable docker error and `3`, with no `Instances:` line. `./bin/ai-sandbox.sh --help` still works under the same `PATH`.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## Assumptions

- Task 001 (exit-code constants) has merged.
- `bash`, `sed`, `awk`, `grep`, `ps`, and `pgrep` are always present on the supported platform (macOS), so they are not checked.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M12 evidence and Flow constraint 2 (the `is not running` string must not change).
- `src/index.sh`: the "global command short-circuits", "docker pre-flight", and profile-installer blocks.
- `list_installed_plugins()` in `src/utils.sh`, and `src/profiles.sh` (`node -e` usage).

## Status

- Outcome: succeeded (2026-09-28).
- Validation: `make build` and `make lint` pass; full `test/unit/ai_sandbox_spec.sh` 739 examples, 0 failures; manual `env PATH=/usr/bin:/bin ./bin/ai-sandbox.sh ls` prints one docker error and exits 3 with no `Instances:`; `help` works under the same PATH.
- Files: `src/utils.sh` (`require_tools`, `require_compose_v2`), `src/index.sh` (call sites and per-command matrix comment), `test/unit/ai_sandbox_spec.sh`.
