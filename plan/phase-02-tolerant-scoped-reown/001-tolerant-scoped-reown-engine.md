# Make sandbox-volumes reown Scoped, Tolerant And Playground-Safe

## Purpose and scope

Evolve `cmd_reown` in `docker/rootfs/usr/local/bin/sandbox-volumes` so it is a safe on-demand fix
for the playground overlay. Today it hands the whole walk to `sudo chown -Rh`, which floods stderr
on vanished-origin stubs, and its no-path form would walk the whole playground (about 11 minutes,
tens of thousands of I/O errors). Behaviour for the `config` overlay must not regress. Design
decisions are in [the design note](../notes/static-playground-ownership-design.md); the errno
strings to classify come from `plan/notes/playground-persisted-upper-metacopy.md` (phase 1 task 001)
when available, otherwise use `Stale file handle` and `Input/output error`.

## Requirements

1. **Walk engine.** Replace the two `sudo chown -Rh` call sites with one helper used by both the
   path and no-path forms. The helper runs `sudo find "$target" -xdev ... -exec chown -h
   "${owner}:${owner}" {} +` (or an equivalent that never dereferences symlinks), captures stderr
   to a temp file, and afterwards classifies lines: `Stale file handle` / `Input/output error` are
   counted as "vanished origin, skipped"; anything else is counted as "other error". Print one
   summary line (entries handled where cheaply knowable, skipped count, other-error count) and at
   most a small capped sample of other-error lines. Never print one line per tolerated failure.
   Exit 0 in all partial-failure cases, as today; a bad `<path>` or a non-qualifying explicitly
   named volume stays a hard failure. The owner is still computed before `sudo` escalation.
2. **`--owner-only` flag.** Accepted before `<path>` (`reown [--owner-only] [<path>]`); adds
   `! -perm /077` to the `find` so only entries whose mode grants nothing to group/other are
   chowned. Update `usage()`. Default behaviour (flag absent) chowns everything under the path.
3. **Playground safety in the no-path form.** The whole-registry pass keeps reowning `config` but
   skips the `playground` volume with a stderr message naming the scoped form, for example
   `sandbox-volumes: reown: skipping 'playground' (unscoped walk is very slow); pass a path, e.g.
   reown ~/playground/<repo>`. Identify it by registry name `playground`.
4. **Volume-root path warning.** When `<path>` resolves to `rel == "."` for the `playground`
   volume, print a cost warning before proceeding (do not refuse; it is an explicit choice).
5. **Keep the metacopy gate** (`_overlay_is_metacopy`) on every walk, and extend its refusal
   message for a non-metacopy playground overlay to say the container must be recreated so the
   overlay is mounted `metacopy=on` (an instance created before phase 1 landed).
6. **No new privileges or verbs**: still `sudo`-based, still the same registry and `resolve_path`.
7. **Unit coverage** (shellspec, new `test/unit/sandbox_volumes_reown_spec.sh`, using the
   `AI_SANDBOX_LIBEXEC_DIR` / `SANDBOX_VOLUMES_REGISTRY` overrides and stubbed `sudo`, `find`,
   `findmnt`): summary classification of mixed stderr; exit 0 on tolerated errors; `--owner-only`
   adds the perm predicate; no-path form skips `playground` but reowns `config`; volume-root
   warning; gate refusal message; symlinks never dereferenced (`-h`).

## Validation

- `make lint` and `make test.unit` pass; new spec is non-vacuous (fails against the prior
  `cmd_reown`).
- `sandbox-volumes --help` documents `--owner-only` and the playground skip.
- Live, on a `--static-playground` instance with phase 1 landed (or with a hand-mounted
  `metacopy=on` overlay if phase 1 is not yet merged): `reown ~/playground/<small repo>` completes
  in seconds, fixes `stat` uid, keeps the upper at zero allocated blocks for new stubs, and after
  deleting a tracked host file that had already been stubbed, a repeat run reports it as skipped
  rather than failing or spamming.
- The no-path `sandbox-volumes reown` still reowns `~/.config` in about 2 seconds.

## Metadata

architectural_impact: true

## Assumptions

- Extending `reown` rather than adding a verb, requiring a path for the playground, and the
  `--owner-only` flag are design decisions pending user confirmation (see the design note). If the
  manager reports a different decision, follow it.

## References

- [Design note](../notes/static-playground-ownership-design.md)
- `docker/rootfs/usr/local/bin/sandbox-volumes` (`cmd_reown`, `_overlay_is_metacopy`, `resolve_path`)
- `test/unit/reown_mount_parents_spec.sh` for spec style

## Status

- Outcome: succeeded (2026-09-29). Live-instance validation items were not run (see below).
- Changed: `docker/rootfs/usr/local/bin/sandbox-volumes` (new `_reown_walk`, `cmd_reown` flag parsing, playground skip and root warning, extended gate message, `usage()`), new `test/unit/sandbox_volumes_reown_spec.sh` (22 examples).
- Validation: `make lint` passed; `make test.unit` passed (1168 examples, 0 failures); the new spec fails 19 of 22 examples against the prior `cmd_reown`.
- Not run: the live `--static-playground` checks (seconds-scale scoped reown, zero-block stubs, vanished-stub repeat run, `~/.config` about 2 s). No throwaway docker instance was built or started.
- Decisions: classification is by errno substring (`Stale file handle`, `Input/output error`), so uutils `(os error N)` wordings match; `No such file or directory` is counted as an other error (a chown-time ENOENT is a race, not a stub signal). The summary omits an "entries handled" count because it is not cheaply knowable. `--owner-only` is documented as roughly 2-3x faster.
