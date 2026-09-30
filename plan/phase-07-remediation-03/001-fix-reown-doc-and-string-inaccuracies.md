# Fix False And Stale Reown Doc And Hint Wording

## Purpose and scope

Fixes findings 7yit and 1LFz from this plan's `plan/findings.yaml`. The work targets the plan branch `plan/static-playground-uid-fix` and lands through the ordinary per-task loop. Scope is wording only, in `README.md`, `docs/architecture.md`, and comments/strings in `docker/rootfs/usr/local/bin/sandbox-volumes` (plus its unit spec where a hint assertion must be kept in step). No behaviour change.

## Requirements

1. `README.md` ~l.430: replace "discarded with the container" with wording that the playground overlay upper persists across stop/start on the named volume `playground-overlay` and is removed by `delete`/`clean`. Check that the rest of that section stays consistent. README ~l.257 (tmpfs upper) is a different mount and must not be altered unless it is also false.
2. `docs/architecture.md` Vanished-origins bullet (~l.1382-1390): remove the EIO-cold and ESTALE-aged mapping, and state that the errno (EIO, ESTALE, or ENOENT on data reads) depends on cache state and is not stable across setups. Say the reducer accepts both.
3. Exit-contract prose (`README.md` ~l.408-411, `docs/architecture.md` ~l.1400-1403, `sandbox-volumes` `usage()`): add usage errors (unknown flag, more than one `<path>`, no registered volumes when a path is given) and the unreadable-diagnostics case to the non-zero causes, or list them. All three places must agree with `cmd_reown`'s die paths.
4. `sandbox-volumes` ~l.357 comment: replace "roughly 2-3x faster" with the measured, consistent wording. Phase 4 already moved `usage()` to "Roughly 2x", so match that.
5. `README.md` ~l.298 (`~/.config` limitations): reword "no metacopy at all on today's shipping configuration" into a timeless, accurate statement, consistent with README ~l.264-272 and ~l.364-369.
6. `PLAYGROUND_RECREATE_HINT` (`sandbox-volumes` ~l.39): drop the temporal "(an instance created before that mount option was supported)" phrase, or make it non-temporal. Keep the leading text "; recreate the container so the playground overlay is mounted metacopy=on" byte-identical unless the unit-spec assertions are updated to match.
7. `docs/architecture.md` `~/.config` section: add a one-sentence note on the overlayfs directory-listing-cache caveat, matching the wording used in the playground section.

## Validation

1. `grep` confirms "discarded with the container" no longer refers to the playground overlay, and that "2-3x", "no metacopy at all" and "before that mount option was supported" are gone from `README.md`, `docs/` and `sandbox-volumes`.
2. Read the three exit-contract locations and confirm they agree with `cmd_reown`'s die paths.
3. Run the unit suite `test/unit/sandbox_volumes_reown_spec.sh`. The hint assertions at ~l.353 and ~l.430 must pass, or be updated together with any hint text change. Run `make lint` and shellcheck on `sandbox-volumes`, and `make test.unit`. No behaviour change: only comments, strings and docs.

## References

- 7yit: finding in this plan's `plan/findings.yaml` (three doc inaccuracies).
- 1LFz: finding in this plan's `plan/findings.yaml` (three stale strings).
- `README.md`, `docs/architecture.md`, `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`

## Status

- Outcome: succeeded (2026-09-29). Wording only, no behaviour change.
- Validation: grep clean (only README l.257, the separate `~/.config` tmpfs upper, still says "discarded with the container"); `make lint` passed; `test/unit/sandbox_volumes_reown_spec.sh` 42 examples, 0 failures; `make test.unit` 1191 examples, 0 failures.
- Files: [README.md](../../README.md), [docs/architecture.md](../../docs/architecture.md), [sandbox-volumes](../../docker/rootfs/usr/local/bin/sandbox-volumes). Hint leading text unchanged, so the spec needed no edit.
