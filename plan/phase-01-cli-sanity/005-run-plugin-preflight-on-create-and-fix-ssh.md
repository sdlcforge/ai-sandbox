# Run Plugin Preflight On Create And Fix SSH

## Purpose and scope

Close the gap where `instances create` and `fix-ssh` start a mirror-mode container without the host plugin-conflict preflight. Also send the refusal banner to stderr (audit finding H8). This is a standard implementation task. The scope is the preflight gate in `src/index.sh`, `check_host_plugin_conflicts()` in `src/plugin-conflicts.sh`, and unit tests. Plugin-aware scoping, which would block only on plugins with shared-state hazards (audit M16), is out of scope.

## Requirements

1. **Gate.** Move the verb/mode decision into a small predicate function in `src/plugin-conflicts.sh`, for example `plugin_preflight_applies <cmd> <effective_mode>`, so it can be unit-tested. It returns true for `start`, `enter`, `up`, `create`, and `fix-ssh`, and only when the effective mode is `mirror`. `src/index.sh` calls it where the current inline condition is. The preflight must still run before any container is created or recreated, and before `do_create`/`fix_ssh` run.
2. **Banner to stderr.** Every line `check_host_plugin_conflicts()` prints on refusal goes to stderr. **The text stays byte-for-byte the same**, including the phrase `host processes would conflict with plugins running in the VM`. Flow greps stderr for that exact substring (see [the findings note](../notes/cli-sanity-findings.md#flow-integration-constraints)). Don't apply the "VM" to "container" wording change here.
3. **Staged-HOME skip.** Apply the same mount-aware skip that `do_status()` uses for `--test-check`: when `home_differs_from_canonical_system_home` is true and the mode is mirror, the preflight is skipped, with a `qecho` note saying why. When `$HOME` is not the real home, the container mounts the staged home's `~/.claude` and cannot collide with the host's. This keeps the `instances create` integration specs, which run under a staged `HOME` and often don't set `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, from newly failing on a host with live Claude sessions. `--force` and `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` keep working as today.
4. **Exit code.** A refusal exits with `AI_SANDBOX_EXIT_PRECONDITION` (3, from task 001) on every gated verb.
5. **Unit tests** in `test/unit/plugin_preflight_spec.sh`:
   - The predicate is true for the five verbs in mirror mode and false in static mode. It is false for `stop`, `delete`, `clean`, `detail`, `build`, and `attach`.
   - On a refusal, the banner appears on stderr and stdout is empty. Stub `gather_plugin_conflicts` or the matcher and the home-differs helper.
   - The staged-HOME skip returns success without calling the gatherer.
   - The existing bypass examples still pass. Note that the existing `bypasses silently ... QUIET=1` example asserts empty stdout.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/plugin_preflight_spec.sh` passes.
- `shellspec test/unit/ai_sandbox_spec.sh -e 'do_status'` passes, which confirms the `--test-check` skip behavior is unchanged.
- `grep -n "printf 'ERROR: host processes would conflict with plugins running in the VM" src/plugin-conflicts.sh` still finds the phrase, now redirected to stderr.
- The diff of `src/index.sh` shows the gate now covers `create` and `fix-ssh` through the predicate.
- `git diff --name-only -- . ':!plan'` lists only `src/` and `test/` files.

## Assumptions

- Tasks 001 (exit-code constants) and 002 (shared matcher) have merged.
- Flow's `instances create` path doesn't run its refusal classifier, so a refusal there appears in Flow as a generic "could not create" error with ai-sandbox's output shown. Changing that is a Flow-side followup, already flagged to the manager.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): H8 evidence and Flow constraints 1 and 5.
- `src/status.sh` `do_status()`, which has the mount-aware skip to mirror.
- `home_differs_from_canonical_system_home()` in `src/utils.sh`.
- `docs/architecture.md` "Command flow" step 5 and "Concurrency invariant". They are updated in the doc-updates phase.

## Status

Outcome: succeeded (2026-09-28). Added `plugin_preflight_applies()` and the staged-HOME skip in `src/plugin-conflicts.sh`, moved the refusal banner to stderr (text unchanged), and switched the `src/index.sh` gate to the predicate (now covering create and fix-ssh). Tests in `test/unit/plugin_preflight_spec.sh`. Validation: make build and make lint pass; plugin_preflight_spec 46/0; do_status examples 27/0.
