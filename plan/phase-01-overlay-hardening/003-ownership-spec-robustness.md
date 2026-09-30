# Ownership Spec Robustness

## Purpose and scope

This task resolves project followup **`duGr`** ("Overlay ownership spec: robustness gaps"). To read its full text, call `mcp__flow-mcp__followups_list` with `ids: ["duGr"]`. When you finish, name `duGr` in this document's status/outcome note so the manager can close it.

Scope: `test/integration/playground_overlay_ownership_spec.sh` only. No standard skill covers this.

The line numbers the finding cites (for example 371–373, 480–485, 554–565, 671–690) are **stale**: the spec is now about 400 lines. Locate everything by symbol instead:

- `probe_name`, `outside_name`, `write_probe_name`
- `cleanup_host_fixtures`, `create_host_fixtures`, `create_instance`, `delete_instance`
- `wait_for_file_content`, `in_upper`, `reown_pg`
- the `BeforeAll`/`AfterAll` lines
- the `Describe` blocks: `'zero-copy-up: ...'`, `'tolerance: ...'`, `'persisted upper: ...'` and `'teardown ...'`

Out of scope: any product-code change, other integration specs, and `test/spec_helper.sh` / `test/integration/support/unique-instance-name.sh`.

## Requirements

Keep the examples' behavioral intent and their order-dependent flow. The examples share one instance and one probe subtree, and several depend on state left by earlier ones.

### 1. Unique host fixture names

The host fixtures currently use fixed names (`ai-sandbox-pg-ownership-probe`, `-outside`, `-write-probe`) directly under `$HOME/playground`. Run standalone, that is the real `$HOME`, so two concurrent runs would collide and delete each other's fixtures. Fold the per-run-unique `${instance_name}` into all three names, for example `probe_name="ai-sandbox-${instance_name}-probe"`. Everything derived from them must follow: the host paths, the relative symlink target `../${outside_name}/...`, the `in_upper` arguments and the `readlink` assertion. Update the header comment that says the subtree has a fixed name.

### 2. Teardown on setup failure

The spec's teardown relies on ShellSpec running `AfterAll` after a failed `BeforeAll`. Verify that behavior for ShellSpec 0.28.1, the installed version.

Write a throwaway two-hook spec in a scratch or temp directory: a `BeforeAll` that returns 1 and an `AfterAll` that touches a file. Run it with `shellspec` and check whether the file appears. Do not commit that spec. Record the observed result in this document and in a short comment next to the spec's `BeforeAll`/`AfterAll` lines.

- **If `AfterAll` does not run after a failed `BeforeAll`:** make the failing setup paths clean up for themselves. `create_instance`'s failure branch and `wait_for_playground_overlay`'s failure return must call `delete_instance` and `cleanup_host_fixtures` before returning 1. Consider the nested `'persisted upper'` group's `stop_instance`/`start_instance` hooks too; the outer `AfterAll` still covers them only if the observed behavior says so.
- **If `AfterAll` does run:** the comment is enough.

An interrupt trap (INT/TERM) is **optional**. Add one only if you can show that it does not clobber ShellSpec's own signal handling; `test/integration/support/unique-instance-name.sh`'s header explains why the project has avoided traps in spec context so far. Otherwise, document in the spec header that an interrupted run can leak the compose project, the `playground-overlay` volume and the (now uniquely named) host probe dirs, and give the manual cleanup: `./bin/ai-sandbox.sh <instance> delete`, then remove the `ai-sandbox-pg-ownership-*` dirs under `~/playground`.

Also optional: if the spec itself created `$HOME/playground`, `rmdir` it (empty only) during cleanup. Implement this only if "did the spec create it" can be recorded reliably, given how ShellSpec scopes variables set in hooks. Otherwise skip it and say so in the outcome note.

### 3. Explicit stub pre-check before the cold-remount assertion

The cold-remount example (`'counts the deleted stub as a skipped vanished origin against the cold remounted overlay'`) asserts `skipped >= 1`. That assertion is sound only if the earlier tolerance flow really turned `a/t2.txt` into an upper stub before its host origin was deleted.

Split the tolerance example (`'survives reowning a subtree after one of its stubbed host files was deleted'`) so the stubbing reown runs first, followed by a new example asserting `in_upper "${probe_name}/${tolerance_dir}/a/t2.txt"` succeeds. Only then does the host-side `rm -f .../a/t2.txt` run, along with the `b/` creation and the tolerant reown, in the following example. Update the cold-remount example's comment to point at the pre-check.

### 4. Read-through poll bound and cascade

- Raise `wait_for_file_content`'s bound from 15 × 1 s to 30 × 1 s. An earlier run saw container-read content stay stale for more than 15 s, and `docs/architecture.md` records the same. The extra time is spent only on a slow or failing run. Update its comment ("Poll (15 x 1s) ...") and the read-through example's comment so they state the bound and the accepted residual flake risk explicitly.
- The persisted-upper example `'still reads the previously reowned 0600 fixtures'` asserts `f600` and `frt` together, so a read-through problem with `frt` masks the persisted `f600` check. Split it into two examples: one for `f600`, and one for `frt` with its edited content.

### 5. Probe and teardown cleanup in hooks

- **Write-probe cleanup.** In the zero-copy-up group, the container-side `rm -rf` of the write probe currently runs as a bare statement after the assertion in `'keeps that write out of the host ~/playground (write isolation)'`. Move it into a hook. Wrap the two write examples (`'lets the container write under ~/playground'` and the write-isolation example) in a nested `Describe` whose `AfterAll` removes the container-side write probe. The hook must tolerate absence (`|| true`) and redirect stdin (`</dev/null`), per the spec's own note on bare exec calls.
  - The cleanup must run only **after** the host-side `test -e` check. If it ran between the write and that check, a broken overlay that let writes reach the host would be cleaned up before the check, and the check would pass vacuously. Do not use a per-example `After` on the write example.
  - `'has no upper file with allocated blocks after the reown'` must still run before any container write.
- **Checked delete.** In the teardown group, the real `delete` runs as an unchecked bare statement. Split it: first an example that runs the delete under `When call` and asserts success, with stderr handled so ShellSpec does not flag unasserted output (for example, a small wrapper that redirects stderr), then the existing example asserting `docker volume inspect` fails. `AfterAll 'delete_instance'` stays as the idempotent backstop.

## Validation

- `make lint` passes; shellcheck covers `test/`.
- `shellspec --syntax-check test/integration/playground_overlay_ownership_spec.sh` passes.
- `shellspec --list examples test/integration/playground_overlay_ownership_spec.sh` shows the new and split examples in the intended order:
  - the stub pre-check before the deletion example;
  - the checked delete before the volume-inspect example;
  - the two persisted-read examples.
- `grep -nE "ai-sandbox-pg-ownership-(probe|outside|write-probe)\"" test/integration/playground_overlay_ownership_spec.sh` finds no fixed fixture names; every fixture name includes `${instance_name}`.
- The ShellSpec `AfterAll`-after-failed-`BeforeAll` observation is recorded in this document, with the resulting code or comment in the spec.
- `make test.unit` still passes. Nothing here should affect it; run it to confirm lint-adjacent helpers are intact.
- **Required when Docker is available:** run the whole file once with `make build && HOME="$(test/integration/support/stage-home.sh)" shellspec test/integration/playground_overlay_ownership_spec.sh`. Its examples depend on each other's state, so an `--example` filter cannot validate the flow. The run takes several minutes. Never use `-e`, which ShellSpec 0.28.1 reads as `--env`. Afterwards:
  - no `ai-sandbox-pg-ownership-*` directory remains under the staged `~/playground`;
  - `docker volume ls` shows no leftover `ai-sandbox-pg-ownership-*_playground-overlay` volume.
  If Docker is unavailable, say so in the outcome note and mark the spec as unexercised.
- The substantive diff touches only `test/integration/playground_overlay_ownership_spec.sh`. This check excludes this task document.

## Assumptions

- `${instance_name}` (from `unique_instance_name pg-ownership`, formatted `pg-ownership-<pid>-<n>`) is already safe in a path segment and unique per concurrent run. Reuse it rather than adding a new uniqueness source.
- Tasks 001 and 002 in this phase change `06-overlay-playground` and `sandbox-volumes`, but not the happy-path behavior or the summary-line format this spec asserts, so no coordination is needed. Task 002's anchored skip rule is exercised by this spec's cold-remount example. If your integration run happens after task 002 has merged and that example fails with `0 skipped`, report it as a possible task-002 regression rather than loosening the assertion.

## References

- `test/integration/playground_overlay_ownership_spec.sh`: the file under change.
- `test/integration/static_playground_spec.sh`: the sibling lifecycle pattern (unique instance, host probe cleanup before and after).
- `test/integration/support/unique-instance-name.sh`: `unique_instance_name`, and the rationale for avoiding traps in spec context.
- `make/60-test.integration-bash.mk`: how `make test.integration` stages `HOME` (`test/integration/support/stage-home.sh`).
- `docs/architecture.md` "Known limitations specific to a host-live tree": directory-listing cache and stale read content (more than 15 s).

## Checkpoint hints

- After the unique fixture names.
- After the `AfterAll` verification and any setup-failure backstop.
- After the tolerance split and pre-check.
- After the poll-bound and persisted-read split.
- After the hook-based cleanup and checked delete.

## Status

- Outcome: succeeded (2026-09-30). Resolves followup `duGr`.
- Changed: `test/integration/playground_overlay_ownership_spec.sh` only.
- AfterAll observation (ShellSpec 0.28.1, throwaway spec in scratch): `AfterAll` DOES run after a failed `BeforeAll` (the marker file appeared; the example was reported as an error). Recorded as a comment next to the spec's BeforeAll/AfterAll lines; no per-path setup-failure cleanup added.
- No INT/TERM trap added; the spec header documents the interrupted-run leak and manual cleanup. The optional `rmdir $HOME/playground` was skipped: "did the spec create it" cannot be recorded reliably across ShellSpec hook scoping.
- Fixture names now embed `${instance_name}`; tolerance example split (stub reown, `in_upper` pre-check, deletion+tolerant reown); poll bound 30 x 1s; persisted-read split into f600 and frt; write-probe cleanup moved into a nested Describe `AfterAll`; checked delete example added.
- Validation: `make lint`, `--syntax-check`, `--list examples` order, fixed-name grep, `make test.unit` (1195 examples, 0 failures) passed. Live Docker whole-file run under staged HOME: 32 examples, 0 failures; no `ai-sandbox-pg-ownership-*` dirs or volumes left.
