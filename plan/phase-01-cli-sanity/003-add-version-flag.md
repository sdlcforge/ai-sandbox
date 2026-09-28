# Add Version Flag

## Purpose and scope

Add `ai-sandbox --version` (the version part of audit finding M11). Today the flag is rejected with the "not one of ai-sandbox's pre-command options" error and exit 1. This is a standard implementation task. The scope is `src/options.sh` (flag recognition), `src/index.sh` (short-circuit), `src/utils.sh` (version lookup helper), `src/help.sh` (one line), and unit tests. A capabilities/features JSON is out of scope.

## Requirements

1. `ai-sandbox --version` prints `ai-sandbox <version>` followed by a newline to stdout and exits 0. `<version>` is the `version` field of the package's own `package.json`, for example `ai-sandbox 1.0.0-alpha.0`.
2. Recognize `--version` wherever `--help`/`-h` is recognized in ai-sandbox's own option space: the Phase 1 prescan, and the Phase 3 scan after a non-forwarding verb. Set `CMD=version`. After the argv-passthrough boundary (a forwarding verb or `--`), it must stay opaque payload, exactly like `--help`. For example, `ai-sandbox mybox user-exec foo --version` forwards `--version` to `foo`.
3. Add `--version` to the list of accepted pre-command options in Phase 2's pre-command diagnostic message.
4. Short-circuit `CMD=version` in `src/index.sh` next to the `help` short-circuit, before the docker preflight. It must not require docker, a running daemon, `jq`, or `node`.
5. Resolve `package.json` at runtime relative to the real script location: follow symlinks, as `src/index.sh`'s existing "resolve script dir / project root" block does for an npm global-install symlink, then take `<script dir>/../package.json`. Factor that symlink-following logic into a small `src/utils.sh` helper and use it from both places, rather than duplicating it. Extract the version with `sed`, `awk`, or `grep`, not `jq` or `node`. If the file is missing or has no version field, print an error to stderr and exit 1.
6. Don't edit `make/*.mk`. They are generated, which is why runtime lookup is preferred over build-time injection.
7. Add `--version  Print the ai-sandbox version and exit.` to `print_help`'s "Options (global)" block. Keep the `Global commands:` and `Per-instance commands (ai-sandbox <name> <command>):` lines byte-identical.
8. Add unit examples covering: the prescan sets `CMD=version`; `mybox stop --version` sets `CMD=version`; `mybox user-exec foo --version` keeps `--version` in `ARGS`; and the version helper returns the `package.json` version for a temporary fixture file. Use the stubbing conventions of the existing `parse_options()` `Describe` blocks.

## Validation

- `make build` succeeds, and `make lint` passes.
- `./bin/ai-sandbox.sh --version` prints `ai-sandbox 1.0.0-alpha.0` (or the current `package.json` version) and exits 0.
- `PATH=/usr/bin:/bin ./bin/ai-sandbox.sh --version` still works, which proves there is no docker, jq, or node dependency. Adjust `PATH` so `bash` and `sed` stay available.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'version'` and `shellspec test/unit/ai_sandbox_spec.sh -e 'argv passthrough'` pass.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M11 evidence, and the constraint that Flow greps the help headings.
- `src/options.sh`: the Phase 1 prescan, the `--help` handling in Phases 1 and 3, and `help_requested`.
- The `src/index.sh` block "resolve script dir / project root (follows symlinks)".
