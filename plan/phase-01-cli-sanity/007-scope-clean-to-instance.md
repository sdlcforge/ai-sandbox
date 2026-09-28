# Scope Clean To Instance

## Purpose and scope

Stop `ai-sandbox <name> clean` (and bare `ai-sandbox clean`, which targets the default instance) from deleting every `ai-sandbox:*` image, including images other instances use (audit finding M10). The global sweep stays available behind an explicit, confirmed `clean --all`. This is a standard implementation task. The scope is the `clean` arm in `src/index.sh`, the image-cleanup helpers in `src/utils.sh`, the `--all` flag in `src/options.sh`, the `clean` line in `src/help.sh`, and unit tests. An `images prune` for stale images is out of scope.

## Requirements

1. **Instance-scoped by default.** The container, volume, credential, and cache teardown of `clean` stays exactly as it is. The image step changes: remove only the images this instance used.
   - The image its container was running, read from `docker inspect` before `docker compose down` removes the container, if the container exists.
   - The instance's current composition tag, `AI_SANDBOX_IMAGE_TAG`.
   - Skip any such image that another container still references, running or stopped. Check with, for example, `docker ps -a --filter ancestor=<image>` after this instance's container is gone. Print one stderr line per kept image naming the container(s) using it, for example `Kept image ai-sandbox:profile-... (in use by ai-sandbox-other).`.
2. **Removal listing.** Removed images are listed the same way `do_clean_images()` lists them today, as a "deleted images:" listing under verbose (QUIET=0), and never on stdout under quiet.
3. **`clean --all`.** Add a `--all` flag, valid only with `clean`; with any other verb it is a usage error exiting `AI_SANDBOX_EXIT_USAGE`. `clean --all` does the instance teardown above and then removes every `ai-sandbox:*` image, as the old behavior did, but first:
   - It prints the full list of images to be deleted.
   - It asks `Delete these N images? [y/N]` on a TTY.
   - `-y` skips the prompt.
   - With no TTY and no `-y`, it refuses with a hint and exits `AI_SANDBOX_EXIT_PRECONDITION` (3). The refusal happens before anything, including the instance teardown, is removed.
4. **Keep the `do_clean_images()` name and contract.** It still means "remove all `ai-sandbox:*` images", and `test/destructive/clean_spec.sh` calls it directly. Add a new helper for the instance-scoped removal.
5. The existing "confirm before stopping a running instance" prompt on `clean` stays unchanged.
6. Update `print_help`'s `clean` line to say it deletes the container and this instance's image(s), and add a `clean --all` line for all `ai-sandbox:*` images, with confirmation. Keep the Flow-probed heading lines byte-identical.
7. **Unit tests.** Stub `docker` as the existing `do_clean_images()` examples do. Cover:
   - The instance-scoped helper removes the instance's tag and its container's image.
   - It keeps an image that another container references, and reports it on stderr.
   - It removes nothing outside the instance's set.
   - `--all` parses only with `clean`; `mybox stop --all` exits 2.
   - `--all` with no TTY and no `-y` refuses with exit 3.
   - The existing `do_clean_images()` examples still pass.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'clean'` passes. Also run `-e 'parse_options'` if you added parse examples there.
- `./bin/ai-sandbox.sh --help | grep -n 'clean'` shows the updated wording, and no longer says `clean` removes all images.
- `test/destructive/clean_spec.sh` is unchanged or still consistent with `do_clean_images()`. Agents can't run it, because it needs an interactive `make test.destructive`, so say so in the task report.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## Assumptions

- Task 001 (exit-code constants) has merged.
- Two instances with the same profile composition share one image tag, which is why the shared-image skip is required rather than optional.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M10 evidence.
- The `clean` and `delete` arms in `src/index.sh`, and `do_clean_images()` and `confirm_stop_running()` in `src/utils.sh`.
- `profile_image_suffix()` in `src/utils.sh`, the image-tag derivation.

## Status

Outcome: succeeded (2026-09-28). `make build` and `make lint` pass; `--example '*clean*'` (55) and `--example '*parse_options*'` (206) pass; `--help` shows the updated `clean` / `clean --all` lines. `test/destructive/clean_spec.sh` was not run (needs interactive `make test.destructive`); it is unchanged and `do_clean_images()` keeps its contract. Changes: `src/index.sh`, `src/utils.sh` (`do_clean_instance_images`, `confirm_clean_all_images`), `src/options.sh` (`--all`, `CLEAN_ALL`), `src/help.sh`, `test/unit/ai_sandbox_spec.sh`.
