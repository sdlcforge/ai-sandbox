# Fail Reown On Unusable Sudo, Record The Chown Race, And Polish Reown

## Purpose and scope

Fixes findings oOSX, 0YUC and MGjJ from this plan's `plan/findings.yaml`. The work targets the plan branch `plan/static-playground-uid-fix` and lands through the ordinary per-task loop, after the sibling task `001-harden-reown-stderr-reducer.md` has merged (both edit `_reown_walk`/`cmd_reown` and the same spec file). Scope is `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh` and `plan/notes/static-playground-ownership-design.md`.

## Requirements

1. (oOSX) Before any walk, and before the mount-parent pass in the no-path form, `cmd_reown` checks that sudo can run non-interactively (e.g. `sudo -n true`). If it cannot, it dies with a clear message (exit 1). Per-entry failures, both vanished-origin and other, keep exit 0 with the summary and warning, as in design note decision 5.
2. (oOSX) `usage()` states the exit contract: 0 when the walk ran (per-entry failures are reported in the summary line); non-zero for a bad `<path>`, an explicitly named non-qualifying volume, or unusable sudo. It also says the summary line `sandbox-volumes: reown <name> (<path>) -> owner <u>[ [owner-only]]: N skipped (vanished origin), M other error(s)` is a stable, greppable format. The design note's Tolerance decision gets a matching one-line addition about the sudo precondition.
3. (0YUC) The `_reown_walk` header comment and `plan/notes/static-playground-ownership-design.md` record the accepted residual: `find -exec chown -h {} +` resolves intermediate path components again, so a concurrent directory-to-symlink swap could redirect a chown. This is accepted because the owner is fixed to the host user, who already has passwordless sudo, and `-xdev`, `-h` and `readlink -f` containment bound it. `-execdir` was rejected for per-directory batching cost. No change to the find/chown argv.
4. (MGjJ-3) Replace the hardcoded `playground` literals with one `PLAYGROUND_VOLUME` constant, whose comment says the name is a contract with `06-overlay-playground`'s registry row.
5. (MGjJ-1) `--help` states that `--owner-only` never chowns symlinks (their mode is always 0777) or directories that grant any group/other bit. No change to the predicate.
6. (MGjJ-4) In the no-path form, when the playground is skipped and `_overlay_is_metacopy` fails for it, the skip message also carries the recreate-the-container hint used by the scoped refusal.
7. (MGjJ-2) Confirm, and record in the task status, whether any registered volume or compose bind mount places a nested mount under `~/.config` or `~/playground` that the old non-xdev `chown -Rh` used to reach. If one exists, report it rather than silently changing `-xdev`.
8. (MGjJ-5) Add unit examples: a path containing spaces; a path starting with a dash after `--`; `--owner-only` given twice; `--owner-only` appearing after `--` (treated as a path, resolved and rejected as outside every volume).

## Validation

1. Unit: a stubbed `sudo` that fails `-n true` makes `reown <path>` and no-path `reown` exit non-zero with the message, and find is never invoked. A stubbed find whose stderr holds only other errors still exits 0.
2. Unit: `--help` output includes the exit-contract text, the symlink/directory note for `--owner-only`, and the stable summary format.
3. Unit: the no-path form with a non-metacopy playground prints the skip message including the recreate hint. With a metacopy playground it prints the plain skip message.
4. Unit: the four new argument-edge examples pass. A grep for the quoted literal `"playground"` in `docker/rootfs/usr/local/bin/sandbox-volumes` shows only the constant definition.
5. The design note and the `_reown_walk` comment contain the TOCTOU residual paragraph. `git diff` shows no change to the find/chown argv.
6. `make lint` and `make test.unit` pass as separate invocations.

## References

- oOSX: finding in this plan's `plan/findings.yaml` (exit 0 hides sudo failures).
- 0YUC: finding in this plan's `plan/findings.yaml` (chown-by-path TOCTOU undocumented).
- MGjJ: finding in this plan's `plan/findings.yaml` (reown polish).
- `plan/notes/static-playground-ownership-design.md`

## Status

Outcome: succeeded (2026-09-29). Files: `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`, `plan/notes/static-playground-ownership-design.md`.

- Requirements 1-6 and 8 implemented as specified; find/chown argv and `-xdev` untouched. The sudo probe (`sudo -n true`) runs right after argument parsing, before path resolution, any walk, and the mount-parent pass.
- Requirement 7 (MGjJ-2, nested mounts under `~/.config` / `~/playground` that the old non-xdev `chown -Rh` reached): none found. Read from `docker/docker-compose*.yaml`, `src/volume-override.sh` and the cont-init scripts. The registry holds only `config` and `playground`. The compose binds for those trees (`/mnt/ai-sandbox/host-*`, `/var/lib/ai-sandbox-rw/*`, `/var/lib/ai-sandbox-overlay/playground`) are all outside the overlay targets. `volume-override.sh` drops any volume-maps, profile, or marketplace mount whose destination is under `${HOME}/playground` (three skip sites), and warns that a mount under `${HOME}/.config` is shadowed by the overlay in mirror mode. In `--no-isolate-config` mode there is no registry, so `reown` walks nothing. The one possible exception is a nested mount under the playground added outside these generators (a hand-edited compose override); not detectable statically, so `-xdev` is left unchanged.
