# Integration Spec Stale Comments

## Purpose and scope

Fix followups `1ej4`, `Tpp0`, and `ykz5` (research group 9): eleven files under `test/integration/` carry a stale comment claiming `.shellspec` never auto-loads `test/spec_helper.sh` via `--require`/`--helperdir`, each followed by an explicit `Include` line that worked around the (no-longer-true) gap. `.shellspec` (repo root) now carries both `--helperdir test` and `--require spec_helper` (confirmed during this planning pass), so `test/spec_helper.sh` — and, through its own top-level `source` line, `test/integration/support/unique-instance-name.sh` — is auto-loaded for every spec run without any per-file `Include`. The comments and their associated `Include` lines are stale and, per the followups, should be removed rather than merely reworded, unless removal would genuinely break a specific file. Pure documentation/test-scaffolding cleanup — no test *behavior* changes; every affected spec must still pass identically after the edit (auto-load already provides everything the removed `Include` provided).

**The eleven files in scope**, each confirmed during this planning pass to carry the stale comment pattern:

- `test/integration/add_host_spec.sh`
- `test/integration/allow_egress_spec.sh`
- `test/integration/host_access_spec.sh`
- `test/integration/lan_access_spec.sh`
- `test/integration/network_allow_spec.sh`
- `test/integration/container_spec.sh`
- `test/integration/docker_proxy_spec.sh`
- `test/integration/multi_capability_spec.sh`
- `test/integration/web_search_spec.sh`
- `test/integration/container_boot_spec.sh`
- `test/integration/lifecycle_spec.sh`

No other file under `test/integration/` or `test/unit/` carries this pattern (verified with `grep -rln "helperdir\|does not carry a\|never auto\|isn't auto-required" test/integration/*.sh test/unit/*.sh` during this planning pass) — do not expand scope to other files unless your own verification finds the same pattern elsewhere, in which case fix it there too and note the addition in your report.

## Requirements

1. Read `.shellspec` (repo root) and confirm it currently carries both `--helperdir test` and `--require spec_helper`. This is the fact that makes every file below's stale comment actually stale — verify it yourself rather than trusting this task document.
2. Read `test/spec_helper.sh` in full and confirm it `source`s `test/integration/support/unique-instance-name.sh` at its own top level (not inside a function), and defines `spec_helper_configure()`, `container_exec()`, `acquire_anonymous_instance_lock()`, and `release_anonymous_instance_lock()` at top level. Because `--require spec_helper` makes ShellSpec auto-load this file before any spec's own code runs, every one of these becomes available in every spec file with no per-file `Include` needed.
3. For each of the eleven files listed above, locate the stale comment block — it asserts, in some phrasing, that `.shellspec` lacks `--helperdir`/`--require spec_helper` and that therefore `spec_helper.sh` (or `unique_instance_name()`) is "never auto-loaded" / "not auto-required" — immediately followed by an `Include "$PWD/test/spec_helper.sh"` or `Include "$PWD/test/integration/support/unique-instance-name.sh"` line that exists specifically to work around that (no-longer-true) gap. Remove both the stale comment and that specific `Include` line.
4. **Do not remove any other `Include` line that serves a different purpose.** Two files in scope have a *second*, unrelated `Include` that must be left untouched:
   - `lan_access_spec.sh` and `lifecycle_spec.sh` each also carry `Include "$PWD/bin/ai-sandbox.sh"`, used to reach a function (e.g. `compute_lan_cidr()`) that genuinely is *not* provided by `spec_helper.sh`'s auto-load. Leave these lines and their comments exactly as they are.
   - `container_spec.sh`'s stale block is a longer header (roughly a dozen-plus lines just above its `Include` line) rather than a short one-paragraph comment like the other files — read its full header before editing so you remove the whole stale block cleanly, without leaving an orphaned partial comment or clipping into unrelated surrounding prose (e.g. the "Per-run-unique instance name" comment that follows the `Include` line in that file is unrelated and must stay).
5. After editing each file, confirm the file still parses and its `Describe`/example structure is intact: run `shellspec --dry-run <file>` for each of the eleven files. Dry-run mode does not require Docker and does not execute example bodies, but it does catch a malformed `Describe`/`Include`/hook structure or a stray removed line breaking the file's shell syntax.
6. If Docker is available in your environment and you're able to run the real suite (`make test.integration`, gated by `./bin/ai-sandbox.sh status --test-check`), a full pass is a good additional confidence check, but is not a hard requirement of this task — the dependency footprint (Docker Desktop, a built image) may not be available in every environment this task runs in. State in your final report whether you were able to run a live pass and, if so, the result.
7. Run shellcheck against every edited file (e.g. `shellcheck test/integration/*.sh` or `make lint`) to confirm no new warnings were introduced by the edit (removing a comment/Include should not change shellcheck's opinion of the file, but confirm).

## Validation

- `git diff --stat` shows exactly eleven files changed, the eleven listed above, and no others.
- `grep -rln "does not carry\|never auto\|isn't auto-required\|missing .helperdir\|confirmed empirically.*command not found" test/integration/*.sh` returns no results (the stale claim is gone from every file).
- `grep -n "Include \"\$PWD/bin/ai-sandbox.sh\"" test/integration/lan_access_spec.sh test/integration/lifecycle_spec.sh` still shows both lines present and untouched.
- `shellspec --dry-run test/integration/<file>` succeeds (exits 0, reports its example count with `[dry-run mode]`) for each of the eleven edited files.
- `shellcheck test/integration/*.sh` (or `make lint`) passes with no new warnings attributable to this task's edits.
- No file outside the eleven listed changed.

## Checkpoint hints

- After the first two or three files (to confirm the removal pattern is sound before repeating it across the rest).
- After all eleven files are edited, before running the dry-run/shellcheck validation pass.

## References

- [`.shellspec`](../../.shellspec) — the config file whose current `--helperdir test`/`--require spec_helper` lines are what make the removed comments stale.
- [`test/spec_helper.sh`](../../test/spec_helper.sh) — the auto-loaded helper file; its own header comment explains the `__SOURCED__` non-export rationale, unrelated to this task but useful context.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Group 9.
