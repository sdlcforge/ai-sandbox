# Code Grounding

## Purpose and scope

These are code facts I verified while planning, for the task agents to use. Line numbers are approximate and may drift. Re-locate each item by its symbol.

## shellspec flags

`shellspec --help` on this machine lists `-e, --env NAME[=VALUE]` and `-E, --example PATTERN`. A run with `-e 'pattern'` therefore sets an env var and runs the whole file. The only project doc that uses the wrong form is `CLAUDE.md` (the "Build, lint, test" code block, around line 30). README and `docs/` have no occurrence.

## resolve_name_kind

- `src/options.sh`, `resolve_name_kind()` (around lines 179-222), has two rc branches that both echo `instance`:
  - `instance_rc -eq 0`
  - `instance_rc -eq 2` (Docker unreachable)
- A long comment above the function explains the rc-2 choice ("Bug 1 in the phase-02-profiles-resource follow-up review").
- A second comment describes the same fallback: the Phase 3.5 verb-gating comment around line 965 ("SANDBOX_NAME_KIND = "instance" here also covers the "Docker was unreachable" case").
- `profile_exists()` (`src/profiles.sh`, around line 57) only runs file tests on three locations:
  - `./profiles/<name>.yaml`
  - `${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/profiles/<name>.yaml`
  - bundled `<root>/profiles/<name>.yaml`
- `src/index.sh`'s profile-kind short-circuit (around line 45) dispatches `detail`/`delete` before any `require_tools docker`/`check_docker`.
- The existing unit tests are in `test/unit/ai_sandbox_spec.sh`, `Describe 'parse_options() — per-name verb-gating (resolve_name_kind())'` (around line 4848). They stub `docker() { return 0; }` and override `profile_exists` directly.
- Bundled profiles: `base`, `chromium`, `docker`, `host-access`, `lan-access`, `mirror`, `static`, `web-search`. With Docker down, any bare name equal to one of these now resolves as `profile`. Create-collision checks prevent a name from being both an instance and a profile.

## help_parity_spec

`test/unit/help_parity_spec.sh` extracts case-arm labels from `src/options.sh` and keeps only `^--[a-z]` tokens. Filtering the same extraction for single-dash tokens yields `-D`, `-h`, `-q`, `-v`, `-y`:

- `-D` is the removed `--no-docker|-D` migration arm and must be excluded.
- Plain substring matching is wrong: `-y` is a substring of `--yes`, and `-v` of `--verbose`. The match has to be token-bounded.

`src/help.sh` documents the short flags as follows:

- `-y, --yes`, `-q, --quiet`, and `-v, --verbose` appear in the options section.
- `help, -h, --help` appears in the global commands.
- `[-y]` appears on the `kill-local-ai` line.

## WSwH code sites (src/utils.sh)

- `get_version()` (around line 73): `sed -n 's/^[[:space:]]*"version":...` matches at any indentation. `package.json` puts the top-level key at 2-space indent (`  "version": "1.0.0-alpha.0",` on line 3). `--version` runs with no `require_tools`, so the fix must stay `sed`-based (no `jq`/`node`).
- `confirm_stop_running()` (around line 1748): an inline `[ ! -t 0 ]` auto-confirms. This behavior stays as it is.
- `do_clean_images()` (around line 1953): runs its own `docker images | awk` query and then `docker image rm -f`. The verbose listing prints only under `QUIET=0`.
- `confirm_clean_all_images()` (around line 2011): runs the same query, lists the images on stderr, applies `AUTO_YES`, then `[ ! -t 0 ]` (refuse, exit 3), then the prompt.
- Call sites in `src/index.sh`, `clean` arm (around lines 1047-1082): `confirm_clean_all_images || exit $?` runs first, in the current shell (not a subshell). `do_clean_images` runs at the end, only when `CLEAN_ALL=true`.
- `src/kill-local.sh`: `_kill_local_stdin_is_tty()` (around line 29), stubbed in `test/unit/kill_local_spec.sh`.

## Existing tests touching WSwH sites

`test/unit/ai_sandbox_spec.sh`:

- `Describe 'do_clean_images()'` (around line 749). Its docker stub answers `images` and `image rm`.
- `Describe 'confirm_clean_all_images() and clean --all'` (around line 851)
- `Describe 'get_version()'` (around line 912). It uses fixture `package.json` files.

`test/destructive/clean_spec.sh`:

- Calls `do_clean_images` with no args.
- Its first example sets `QUIET=1` but expects the output to include `deleted images`. That expectation is stale: since the inverted-QUIET fix, the listing prints only under `QUIET=0`. As written, this example fails independently of this plan.

## Destructive run gating

- `make test.destructive` (`make/97-test.destructive.mk`) warns that all `ai-sandbox:*` images are removed. It aborts without a TTY and requires typing `yes`.
- A dispatched agent's Bash session has no TTY. Running `shellspec test/destructive/clean_spec.sh` directly would bypass that human-confirmation gate.
- The run also deletes every `ai-sandbox:*` image on the host, not only the seeded ones. Every instance would then need an image rebuild on its next start.
