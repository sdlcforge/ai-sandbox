# Reconcile README And Help

## Purpose and scope

Make the README's CLI reference and flag tables, `--help`, and the parser agree, and fix the two README examples that fail at parse time. Also document the exit-code contract. This covers audit findings M1 and H1, plus the README side of M13. It is a docs-and-test task. The scope is `README.md`'s "CLI reference" and "Flags" sections and the two broken examples, `src/help.sh`, and a new unit guard. All other README sections are out of scope.

## Requirements

1. **Fix the broken examples.** Change the example at `README.md:272` from `ai-sandbox --no-isolate-config` to `ai-sandbox enter --no-isolate-config`. Change the example at `README.md:380` from `ai-sandbox --static-playground` to `ai-sandbox enter --static-playground`. The grammar is not extended; the reason is in [the findings note](../notes/cli-sanity-findings.md#decision-on-the-readme-documented-flags-h1). Line numbers may have shifted, so find the examples by text.
2. **CLI reference table.**
   - Correct the `start` row: it starts the instance in the background and doesn't attach.
   - Add rows for `enter` (the default verb), `stop`, `clean`, `clean --all`, `up`, `kill-local-ai`, and `--version`, with semantics matching tasks 003, 004, and 007 as landed.
   - Make the rows for per-instance verbs use a consistent `<name> <verb>` form, noting that the name defaults to the default instance.
3. **Flags table.**
   - List every flag the `src/options.sh` Phase 1 and Phase 3 case arms accept: `--profile`, `--mode`, `--force`, `-y/--yes`, `-q/--quiet`, `-v/--verbose`, `--version`, `-h/--help`, `--no-isolate-config`, `--static-playground`, `--add-marketplace`, `--enable-plugin`, `--enable-all`, `--allow-egress`, `--add-host`, `--clean`, `--enter`, `--json`, `--test-check`, `--all`, and `--dry-run` (the last if it is parsed there), plus `--`.
   - Say which verbs each flag applies to.
   - State explicitly that config flags go after the command word, or after the instance name. Only `--force`, `-y`, `-q`, `-v`, `-h`, `--version`, and `--` are accepted before it.
   - The removed flags (`--docker`, `--no-docker`, `--no-chromium`) are not listed as usable flags.
4. **Exit codes.** Add a short "Exit codes" subsection under "CLI reference" that mirrors the `--help` section from task 001: 0, 1, 2, 3, 4 (reserved), and 5, the `detail --test-check` 0/1 exception, and forwarded-command passthrough.
5. **`--help`.**
   - Add the missing items: `--static-playground`, `--add-host`, and `AI_SANDBOX_START_READY_TIMEOUT` under Environment.
   - Show that the config flags (`--profile`, `--mode`, `--no-isolate-config`, `--static-playground`, `--allow-egress`, `--add-host`, `--add-marketplace`, `--enable-plugin`, `--enable-all`, `--clean`) apply to `start`/`enter`/`up` as well as `instances create`, for example with a shared "Config options" block.
   - Reword `stop` as "Stop the container (preserved; restart with start/enter)", because it is `docker compose stop`, not a pause.
   - **Keep `Global commands:` and `Per-instance commands (ai-sandbox <name> <command>):` byte-identical.** Flow's version probe greps both lines.
6. **Unit guards.** Add them to `test/unit/ai_sandbox_spec.sh` or a new small spec file:
   - (a) `print_help` output contains both Flow-probed heading lines exactly, with a comment marking them as an integration contract.
   - (b) A parity check: every long flag named in a `src/options.sh` Phase 1 or Phase 3 case arm appears in `print_help` output, excluding the removed-flag migration arms (`--docker`, `--no-docker`, `-D`, `--no-chromium`). Parse the case-arm labels from `src/options.sh` with `grep`/`sed` at test time, so a future flag without help text fails the test.
7. **Scope.** Don't touch other README sections: install, quickstart, profiles, network, troubleshooting, and so on.

## Validation

- `make build` succeeds, and `make lint` passes.
- The new guard examples pass (`shellspec <file> -e '<pattern>'`).
- `grep -nE '^ai-sandbox --(no-isolate-config|static-playground)' README.md` returns nothing.
- Manual check: every flag in the README Flags table is accepted by `./bin/ai-sandbox.sh` in the documented position. Spot-check with commands that fail fast without starting a container:
  - `./bin/ai-sandbox.sh enter --no-isolate-config --help` prints help.
  - `./bin/ai-sandbox.sh --version` works.
- `./bin/ai-sandbox.sh --help | grep -Fx 'Global commands:'` and `./bin/ai-sandbox.sh --help | grep -Fx 'Per-instance commands (ai-sandbox <name> <command>):'` both match.
- `git diff --name-only -- . ':!plan'` lists only `README.md`, `src/help.sh`, and `test/` files.

## Assumptions

- Tasks 001-008 have merged. Document their flags and behavior as they actually landed, and read the code rather than the plan when they differ.
- If the manager answers the flagged question (whether the bare form should accept config flags before the command word) with "yes, extend the grammar", that change is a separate task. This task still fixes the examples to the currently working form.

## References

- [CLI sanity findings](../notes/cli-sanity-findings.md): M1, H1, and M13 evidence, the H1 decision, and Flow constraint 4.
- `README.md`: "CLI reference", "Flags", and "Passthrough boundary and the end-of-options marker". The last is context only; don't edit it.
- `src/options.sh` Phase 1 and Phase 3 case arms, the source of truth for accepted flags.

## Checkpoint hints

- After fixing the README examples and tables.
- After the `src/help.sh` changes.
- After adding the unit guards.

## Status

- Outcome: succeeded (2026-09-28).
- README CLI reference, Flags (with placement rule and per-verb applicability), and new Exit codes subsection rewritten from `src/options.sh`; the two broken examples now use `enter`.
- `src/help.sh`: shared "Config options" block, `stop` reworded, `AI_SANDBOX_START_READY_TIMEOUT` added; Flow-probed headings unchanged.
- New guards: `test/unit/help_parity_spec.sh`. `make build`, `make lint`, and the full `test/unit/ai_sandbox_spec.sh` (770 examples, 0 failures) pass.
