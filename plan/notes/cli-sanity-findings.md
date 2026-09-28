# CLI Sanity Findings

## Purpose and scope

This note records the release-readiness audit findings that this plan acts on, with their evidence, so task agents don't need the original audit. The audit was taken at `aba012e`. It lived in a session scratchpad and may no longer exist. The note also records the Flow integration constraints that bound each fix. Line numbers are from `aba012e` (with `d60f78f` on top). Re-locate them by symbol before editing.

## Findings in scope

| ID | Finding | Evidence |
|---|---|---|
| H7 | `kill-local-ai` kills every match with no confirmation. It ignores `-y`, prints nothing by default (QUIET defaults to 1), and its matcher hits unrelated processes. | `src/kill-local.sh:14-46`. The plugin-name rule `(^|/)(<names>)( |$|/)` matches any argv path segment named like an installed plugin. With `flow` installed, it matched bash wrappers whose argv contained `/Users/zane/playground/sdlcforge/flow/worktrees/...`, a `bun test` run, and Python hooks. |
| H8 | The plugin-conflict preflight runs only for `start`/`enter`/`up` in mirror mode. `instances create` and `fix-ssh` skip it, even though both start a mirror-mode container. Its refusal banner goes to stdout, not stderr. | `src/index.sh:348-351`; `src/create.sh` (no call); `fix_ssh()` in `src/utils.sh`; `src/plugin-conflicts.sh:58-75` (printf to stdout). |
| M9 | Quiet-by-default makes `-q` a no-op for every verb except `detail`. There is no `--verbose`. The first-build notice "Image not found, building..." never prints by default. | `src/options.sh` Phase 5 (QUIET default); `src/utils.sh` `ensure_image()`. `QUIET` is reset at source time (`src/utils.sh:10`), so exporting `QUIET=0` does not work either. |
| M10 | `<name> clean` removes every `ai-sandbox:*` image, including images other instances use. | `do_clean_images()` in `src/utils.sh`; `clean` arm in `src/index.sh`; `help.sh` "Delete container and remove all ai-sandbox:* images". |
| M11 (version part only) | There is no `--version`. `ai-sandbox --version` fails with the "not one of ai-sandbox's pre-command options" error and exit 1. | `src/options.sh` Phase 1 prescan and the Phase 2 pre-command diagnostic. |
| M12 (prerequisites part only) | A missing tool gives a raw error. With `docker` off PATH, `ai-sandbox ls` prints `Instances:` and exits 127. With `node` off PATH, `<name> detail` prints `bin/ai-sandbox.sh: line N: node: command not found`. `jq` is a hard dependency. | `src/index.sh` (no prerequisite check); `list_installed_plugins()` uses jq; `PROFILE_INSTALLER` is run through `node`. |
| M13 | No exit codes are documented except for `detail --test-check`. Parse errors, refusals, readiness failures, and "not running" all return 1. Missing tools return 127. | `src/help.sh:68`; `src/options.sh` (29 `exit 1` sites). |
| M1 | The `--help` output and the README tables disagree. The README table omits `enter`, `stop`, `clean`, `up`, and `kill-local-ai`, and says `start` opens a shell (it does not). The README Flags table omits `--allow-egress`, `--add-host`, `--clean`, `--enter`, `--add-marketplace`, `--enable-plugin`, `--enable-all`, `--json`, `--test-check`, `-y`, and `-q`. `--help` omits `--static-playground`, `--add-host`, and `AI_SANDBOX_START_READY_TIMEOUT`. It lists the config flags only under `instances create`, although `start`/`enter`/`up` accept them too. | `README.md:37-67`; `src/help.sh`; `src/options.sh` Phase 3 case arms. |
| H1 | The README examples `ai-sandbox --no-isolate-config` (`README.md:272`) and `ai-sandbox --static-playground` (`README.md:380`) fail at parse time with exit 1. | `src/options.sh` Phase 2 pre-command diagnostic. Only `--force`, `-y`, `-q`, `-h`, and `--` are accepted before the command word. |

## Decision on the README-documented flags (H1)

Both flags get the same resolution: correct the README, don't extend the grammar.

- `--no-isolate-config`: change the example to `ai-sandbox enter --no-isolate-config`.
- `--static-playground`: change the example to `ai-sandbox enter --static-playground`. Use `enter` because the bare form being replaced means "enter the default instance". The audit suggested `start`, but `start` does not attach.

Why:

- The README's own grammar section (`README.md:92-100`, "Passthrough boundary and the end-of-options marker") says only four flags are accepted before the command word. It also says that any flag-looking token where a name or verb is expected is "a loud, named parse error". The two examples contradict the documented grammar, so the examples are the defect.
- The bounded Phase 1 prescan and the loud pre-command diagnostic came from the argv-passthrough work that Flow's sandbox mode depends on. Widening what the pre-command position accepts is a grammar change with its own design surface. For example, would `ai-sandbox --profile x start` promote `start`? That work doesn't belong in a docs-consistency fix.
- Both flags already work in every documented non-pre-command position (`ai-sandbox enter --no-isolate-config`, `ai-sandbox mybox --static-playground`).

An open product question is flagged to the manager: should the bare form accept config flags in the pre-command position when no name is given? If the answer is yes, that is a separate grammar task.

## Flow integration constraints

Flow's sandbox mode drives ai-sandbox through `flow/src/flow-claude/sandbox-launch.sh` in the sibling `sdlcforge/flow` checkout. These behaviors were read from that file and are load-bearing:

1. **Plugin-conflict refusal text.** Flow detects the refusal by searching captured **stderr** for the exact substring `host processes would conflict with plugins running in the VM`. Keep this substring byte-for-byte, and don't apply the audit's "VM" to "container" wording fix (M4) to it. Moving the banner from stdout to stderr repairs Flow's detection. Today `flow_sandbox_start_instance` redirects stdout away from its capture file, so it never sees the banner.
2. **Stopped and unknown classification.** Flow classifies failures by the stderr substrings `is not running` (docker compose's own text) and `is not a known instance or profile`. Neither string may change.
3. **Exit codes.** Flow tests `status -ne 0` and never tests for exactly 1, so distinct nonzero codes are safe. A Flow function is named `flow_sandbox_classify_exit1_failure`, and its comments say "exit-1". A Flow-side comment refresh is a followup, not a blocker.
4. **Help headings.** Flow's argv-passthrough probe greps `--help` output for the literal lines `Global commands:` and `Per-instance commands (ai-sandbox <name> <command>):`. Any `help.sh` edit must keep both lines exactly.
5. **`instances create` is called without `-y`,** and its stderr is re-emitted to the user. New stderr notices, such as a build notice, are harmless. A new plugin-conflict refusal on `create` is surfaced by Flow as a generic "could not create" error with ai-sandbox's output above it. Flow does not run the refusal classifier on `create` today, so that is a Flow-side followup.
6. **`kill-local-ai` and `--force`.** Flow never invokes `kill-local-ai` or `--force`. It only names them as remedies in its messages.

## Test-harness constraints

- The unit specs `Include "$PWD/bin/ai-sandbox.sh"`, so run `make build` after every `src/` edit before running shellspec. Never edit `bin/ai-sandbox.sh` directly.
- The full unit suite takes about 400s. Validate with targeted runs such as `shellspec test/unit/<file>_spec.sh -e '<pattern>'`, plus `make lint`.
- `make test.integration` stages an isolated `HOME`. Its preflight uses `home_differs_from_canonical_system_home()` (the mount-aware skip, `src/status.sh` `do_status()`). Integration specs that call `start`/`enter`/`fix-ssh` set `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, but many of the 36 spec files that call `instances create` do not. Integration runs need Docker and take a long time, so they are not part of any task's required validation.
- `test/destructive/clean_spec.sh` calls `do_clean_images()` directly and needs an interactive terminal (`make test.destructive`). Agents can't run it.
- `make/*.mk` files are generated by gen-make ("Do not edit manually"). Don't edit them.
