# Clean Images And Version Hardening

## Purpose and scope

This task fixes three small review leftovers in `src/utils.sh`, plus their call site in `src/index.sh`:

- **(a)** Make the no-TTY check in `confirm_clean_all_images()` stubbable.
- **(b)** Make `clean --all` delete exactly the images it listed and the user confirmed. Today `do_clean_images()` re-queries at deletion time.
- **(c)** Anchor the `"version"` match in `get_version()` to the top-level `package.json` key.

The task also updates the affected unit specs, the destructive spec's call shape, and one sentence in `docs/architecture.md`. Use the standard `implement-task` flow.

Resolves followup: **`WSwH` items (a), (b), (c)**. Items (d) and (e) are handled by `005-document-confirmation-asymmetry-and-run-destructive-clean.md`. `WSwH` closes once both tasks land.

## Requirements

### (a) Stubbable TTY check

1. Add a small helper in `src/utils.sh`, for example `stdin_is_tty() { [ -t 0 ]; }`, with a one-line comment: "Separate function so tests can stub it". This mirrors `_kill_local_stdin_is_tty` in `src/kill-local.sh`.
2. `confirm_clean_all_images()` uses the helper in place of its inline `[ ! -t 0 ]`. Behavior is unchanged: without a TTY and without `-y`, it still refuses with the same message and `AI_SANDBOX_EXIT_PRECONDITION`.
3. Leave `confirm_stop_running()`'s behavior and `src/kill-local.sh` unchanged. `_kill_local_stdin_is_tty` stays as is, because its specs stub that name.

### (b) Delete only the listed and confirmed images

1. Factor the `docker images --format '{{.Repository}}:{{.Tag}}' | awk -F: '$1 == "ai-sandbox" {print}'` query into one helper, for example `list_sandbox_images()`. Both the listing and any test code should use it.
2. `confirm_clean_all_images()` records the exact list it printed, including the empty list, in a variable the `clean` arm can read, for example the global `CLEAN_ALL_IMAGES`. It is called in the current shell (`confirm_clean_all_images || exit $?` in `src/index.sh`), so a global works. Record the list on every path, including `-y`.
3. `do_clean_images()` takes the images to delete as arguments and deletes exactly those, with no `docker images` re-query:
   - Zero arguments means a no-op.
   - Skip any argument not in the `ai-sandbox` repository, as a defensive guard matching `do_clean_instance_images()`.
   - Keep the existing verbose-only (`QUIET=0`) `deleted images:` listing.
   - Update its header comment.
4. The `clean` arm in `src/index.sh` passes the recorded list to `do_clean_images`. Tags contain no whitespace, so intentional word-splitting with a `# shellcheck disable=SC2086` reason comment is acceptable, as is an array.
5. Update the `clean --all` sentence in `docs/architecture.md` (around "`clean --all` is the global sweep (`do_clean_images()`)") to say that it deletes exactly the images it listed. Change nothing else in that doc.

### (c) Anchor get_version

1. Change `get_version()`'s `sed` so it matches only the top-level `"version"` key. In this repo's `package.json` (npm formatting), that key sits at exactly two spaces of indentation. Print only the first match, so a later duplicate cannot produce multi-line output.
2. Keep it `sed`-based. `--version` runs before any `require_tools`, so do not introduce `jq` or `node`.

### Tests

Make these changes in `test/unit/ai_sandbox_spec.sh`, in the existing Describe blocks:

- **`do_clean_images()`:**
  - Update the existing examples to pass the image list as arguments.
  - Add an example with a stateful `docker` stub. `images` reports an extra `ai-sandbox:late` tag that was not passed in. Assert that `image rm` receives only the passed images, and that `docker images` is never consulted by `do_clean_images`.
  - Add an example showing that zero arguments call no `image rm` at all.
- **`confirm_clean_all_images()`:**
  - Add a TTY-stubbed example (`stdin_is_tty() { return 0; }`, answer supplied via `Data 'y'`) that proceeds and records the listed images in the chosen variable.
  - Add a declined example (`Data 'n'`) that returns 1 with `Aborted.`.
  - The existing no-TTY and `-y` examples keep passing. Stub the helper false in the no-TTY example rather than relying on the runner's stdin.
- **`get_version()`:** Add a fixture example where the `package.json` has a nested `"version"` key, both before and after the top-level key (for example inside an `"engines"`/`"config"` object at 4-space indent). Assert that only the top-level value is returned.

Make these changes in `test/destructive/clean_spec.sh`. Only its call shape is updated here; it is not run in this task:

- Call `do_clean_images` with the listed images, obtained from the new listing helper.
- Fix the stale first example. It sets `QUIET=1` yet expects `deleted images` in the output. Use `QUIET=0` for the output assertions.
- Keep the `'leaves no ai-sandbox images behind'` assertion.

Run `make build` after editing `src/`. Never edit `bin/ai-sandbox.sh`.

## Validation

- `make lint` passes.
- `make test.unit` passes, run as its own invocation.
- Targeted runs pass. Never use `-e`:
  - `shellspec test/unit/ai_sandbox_spec.sh --example '*do_clean_images*'`
  - `--example '*confirm_clean_all_images*'`, or globs matching your new example names
  - `--example '*version*'`
- `grep -n 'docker images' src/utils.sh` shows the query only inside the new listing helper, not in `do_clean_images()`.
- `grep -n '\[ ! -t 0 \]' src/utils.sh` no longer matches inside `confirm_clean_all_images()`. The `confirm_stop_running()` match is expected to remain.
- `bash -n test/destructive/clean_spec.sh` passes, and shellcheck covers it via `make lint`. **Do not run the destructive spec in this task.** Task 005 owns that run.
- Excluding the task document, the diff touches only:
  - `src/utils.sh`
  - `src/index.sh`
  - `test/unit/ai_sandbox_spec.sh`
  - `test/destructive/clean_spec.sh`
  - `docs/architecture.md`

## Assumptions

- Task 002 also adds examples to `test/unit/ai_sandbox_spec.sh`, in a different Describe block, and may run concurrently. Expect at most a trivial merge.
- `test/integration/docker_proxy_teardown_spec.sh` exercises `clean` only through the CLI. It needs no change.

## References

- [code grounding notes](../notes/code-grounding.md), sections "WSwH code sites (src/utils.sh)" and "Existing tests touching WSwH sites".
- `src/kill-local.sh`, `_kill_local_stdin_is_tty()`, the stubbable-TTY precedent.
- `test/unit/kill_local_spec.sh`, the TTY-stub test pattern.

## Checkpoint hints

- After (a) and (b) in `src/utils.sh`/`src/index.sh`, plus their unit specs.
- After (c) and its fixture test.
- After the `test/destructive/clean_spec.sh` and `docs/architecture.md` updates.

## Status

Outcome: succeeded (2026-09-30). `make lint` and `make test.unit` (1197 examples, 0 failures) pass; targeted runs for do_clean_images, confirm_clean_all_images, and version pass; destructive spec only syntax-checked/linted, not run.
Changed: `src/utils.sh`, `src/index.sh`, `test/unit/ai_sandbox_spec.sh`, `test/destructive/clean_spec.sh`, `docs/architecture.md`.
