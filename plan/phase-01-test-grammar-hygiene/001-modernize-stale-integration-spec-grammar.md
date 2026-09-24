# Modernize Stale Integration Spec Grammar

## Purpose and scope

Update the integration specs that still invoke CLI grammar the current `src/options.sh` parser rejects or reinterprets, so they stop failing for stale-grammar reasons. This closes followup `AQag`, corroborated by `EBRa` and `W4df`. It is test-only work. No `src/` change is permitted: the grammar being adapted to (README.md, "Passthrough boundary and the end-of-options marker") is deliberate and documented, not a bug to work around.

No standard Flow skill covers this. Follow the Requirements and Procedure below.

In scope (files that may be edited):

- `test/integration/docker_proxy_spec.sh`
- `test/integration/network_allow_spec.sh`
- `test/integration/named_instance_enter_spec.sh`

In scope, verify only: `test/integration/clean_container_spec.sh` and `test/integration/lifecycle_spec.sh`. Both are already grammar-clean. Planning-time verification is in `plan/notes/current-state-verification.md`.

## Requirements

1. **Flags after a forwarding verb (`docker_proxy_spec.sh`, `network_allow_spec.sh`).** Every `When call ./bin/ai-sandbox.sh "<name>" user-exec <ai-sandbox flags...> <inner command>` example currently places ai-sandbox's own flags (`--profile ...`, `--add-marketplace ...`, `--quiet`) after `user-exec`. Past the passthrough boundary they reach the container as the command itself (`sandbox-exec-shim: exec: --profile: not found`). Rewrite each one so those flags come **before** the verb. The current locations are `docker_proxy_spec.sh` lines 44, 50, 58, 64, 71 and `network_allow_spec.sh` lines 68, 76, 112, 120; re-grep, since the lines may have drifted.
   - Keep the inner command (`zsh -c '...'`) byte-for-byte unchanged. It's the thing under test.
   - Two legal shapes exist:
     - `./bin/ai-sandbox.sh --quiet "<name>" --profile docker user-exec zsh -c '...'`. Here `--quiet` goes in the prescan slot and `--profile` sits between the name and the verb, relying on Phase 3 command-word promotion.
     - `./bin/ai-sandbox.sh "<name>" --profile docker --quiet user-exec zsh -c '...'`.

     Pick one and use it consistently across both files. The prescan `--quiet "<name>"` form matches sibling specs such as `argv_passthrough_spec.sh` and `declared_mounts_spec.sh`.
   - If you find that re-passing the config flags on `user-exec` is itself a problem, drop them rather than moving them and explain why in the report. One such problem would be that `CONFIG_FLAGS_PROVIDED=true` bypasses `restore_saved_config()` in a way that changes the compose-file set for the exec. `restore_saved_config()` already rehydrates the instance's create-time profiles and marketplaces for a bare `user-exec`, so dropping them is behavior-preserving.
2. **Stale header comments.**
   - `docker_proxy_spec.sh` lines 9-16 currently teaches `"<name> user-exec --profile docker ..."` as valid.
   - `network_allow_spec.sh` lines 11-17 describes a flag-placement bug that no longer exists.

   Rewrite both so they describe the current grammar accurately: prescan flags, the passthrough boundary at a forwarding verb, and flags placed between name and verb. Keep them short and point at README.md's passthrough section and the `src/options.sh` header rather than restating the rules at length.
3. **Retired `status` verb (`named_instance_enter_spec.sh`).** Line 59, `When call ./bin/ai-sandbox.sh --quiet enter-test status`, uses the retired verb, which now falls through to `docker compose status`. Replace it with `detail`. Keep the assertion's intent, that the container is still running. Adjust the expected text only if the `detail` output differs, and confirm it against `lifecycle_spec.sh`'s identical `--quiet detail` / `'running'` assertion.
4. **Sweep.** Re-run the sweep over `test/integration/` and `test/destructive/` to confirm no other spec uses either stale shape:
   - a forwarding verb followed by an ai-sandbox flag (`grep -nE '(user-exec|root-exec)[" ]+-'`, multi-line `\` continuations included);
   - an ai-sandbox non-prescan flag in the first-operand slot (`ai-sandbox.sh --profile`, `--clean`, `--mode`, and so on);
   - a bare `status` verb.

   Fix any additional hit in the same way and list it in the report.
5. **No out-of-scope fixes.** Some examples may still fail for non-grammar reasons: GitHub egress (`vqQr`, fixed in phase 03), the implicit-recreate bug (`9bYu`, phase 02), or host preconditions. Diagnose these, record them in the task document's status/report with the failing example and the evidence, and do not fix them.

## Validation

- `make build` succeeds (run `npm install` first; the worktree has no dependencies).
- `make lint` passes with no new shellcheck findings in the edited files.
- Grep checks:
  - `grep -nE '(user-exec|root-exec)[" \\]*$' test/integration/*.sh` shows only continuation lines whose next line starts with the inner command, not with an ai-sandbox flag.
  - `grep -nE '(user-exec|root-exec) +--?(profile|add-marketplace|quiet|clean|mode)' test/integration/*.sh` returns nothing.
  - `grep -nE "ai-sandbox.sh[^|]* status( |$|')" test/integration/*.sh` returns nothing.
- Live runs. Stage the isolated HOME exactly as `make/60-test.integration-bash.mk` does: `HOME="$(test/integration/support/stage-home.sh)"`, then `./bin/ai-sandbox.sh detail --test-check`, then `shellspec <file>`. Run each of these individually:
  - `test/integration/docker_proxy_spec.sh`
  - `test/integration/network_allow_spec.sh`
  - `test/integration/named_instance_enter_spec.sh`
  - `test/integration/clean_container_spec.sh`
  - `test/integration/lifecycle_spec.sh`

  Each must pass, or every failing example must be attributed in the report to a specific non-grammar cause with evidence. **Exception:** per CLAUDE.md, `clean_container_spec.sh` needs an interactive terminal with real host Keychain access, and it is expected to fail from a dispatched agent's `Bash` session because `ensure_clean_slate_credentials()` Keychain reads are denied. For that file, confirm statically that its grammar is valid: `instances create credtest --clean --quiet`, and `--quiet credtest user-exec sh -c ...` with no flag after `user-exec`. Record any live failure as the known Keychain limitation rather than a regression, and note that a human-terminal run is still needed for positive validation.
- One full `make test.integration` run. Record the pass/fail summary and a triage line per failing example (file, example, cause, owning followup if known). The whole suite exiting 0 is desirable but is **not** required by this task.
- `make test.unit` still passes. This is a no-op check, since no `src/` changes.

## Assumptions

- Docker Desktop is running, and the host can run integration specs. Per CLAUDE.md, the staged HOME normally satisfies the `--test-check` preflight. If it doesn't, `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` is the documented bypass.
- `network_allow_spec.sh`'s reachability examples need real outbound network. `AI_SANDBOX_SKIP_EGRESS_NET` skips them, but don't set it for the validation run unless the host is offline, and say so if you do.
- The followup texts (`AQag`, `EBRa`, `W4df`) are dated. `plan/notes/current-state-verification.md` records which of their claims still hold; trust the current source over the followup text.

## References

- `src/options.sh`: header comment (lines 1-63) and `parse_options()` Phases 1-3. This is the authoritative grammar.
- README.md, "Passthrough boundary and the end-of-options marker".
- `plan/notes/current-state-verification.md`: per-file stale/clean table and the sweep method.
- `test/integration/argv_passthrough_spec.sh` and `test/integration/declared_mounts_spec.sh`: examples of the current `--quiet "<name>" user-exec ...` convention.
- `make/60-test.integration-bash.mk`: how the suite stages HOME and runs the preflight.

## Checkpoint hints

- After rewriting `docker_proxy_spec.sh` and live-running it.
- After rewriting `network_allow_spec.sh` and live-running it.
- After fixing `named_instance_enter_spec.sh` and confirming the two already-clean files.

## Status

**Outcome:** succeeded. Date: 2026-09-23/24.

- `docker_proxy_spec.sh`: rewrote lines 9-16 (header) and the five `user-exec` examples (former lines 44, 50, 58, 64, 71) to the prescan `--quiet "<name>" user-exec ...` form. Dropped the re-passed `--profile docker` rather than moving it before the verb: the instance is already created with that profile, and a bare `user-exec` (no config-changing flags) goes through `restore_saved_config()` (`src/utils.sh`), which rehydrates the create-time profile for compose-file assembly — re-passing it would set `CONFIG_FLAGS_PROVIDED=true` and bypass that rehydration for no behavioral benefit. Live run: `shellspec test/integration/docker_proxy_spec.sh` — 5 examples, 0 failures.
- `network_allow_spec.sh`: rewrote lines 11-17 (header) and all four `user-exec` examples (former lines 68, 76, 112, 120) the same way, dropping the re-passed `--profile`/`--add-marketplace` flags for the same `restore_saved_config()` reason. Live run: `shellspec test/integration/network_allow_spec.sh` — 4 examples, 0 failures, 2 warnings (ShellSpec "output not asserted" warnings on the two "still blocks" examples' `curl` timeout stdout/stderr — pre-existing, unrelated to grammar, not introduced by this change).
- `named_instance_enter_spec.sh`: replaced the retired `status` verb (former line 59) with `detail`, keeping the `--quiet enter-test` prescan placement and the `'running'` assertion unchanged (`detail`'s output matches `lifecycle_spec.sh`'s identical `--quiet detail` / `'running'` assertion, so no text adjustment was needed). Live run: `shellspec test/integration/named_instance_enter_spec.sh` — 3 examples, 0 failures.
- Verify-only files: `clean_container_spec.sh`'s grammar is already valid (`instances create credtest --clean --quiet`, `--quiet credtest user-exec sh -c ...` with no flag after `user-exec`). Its live run has 5 failures, all in the "Clean-slate credential injection" examples — the known Keychain limitation (per CLAUDE.md and this task's own Validation exception): `ensure_clean_slate_credentials()`'s Keychain reads are denied from a dispatched agent's `Bash` session, so no `.credentials.json` is ever written. Not a regression; a human-terminal run is still needed for positive validation of that file. `lifecycle_spec.sh`'s grammar is already valid (`--quiet detail`, `start`, `--quiet --yes stop`, `clean`). Live run: 6 examples, 0 failures.
- Repo-wide sweep (Requirement 4) across `test/integration/` and `test/destructive/` for (a) a forwarding verb followed by an ai-sandbox flag, (b) a non-prescan ai-sandbox flag in the first-operand slot, (c) a bare `status` verb: no additional hits beyond the three files already listed in scope. Sweep commands and results are recorded in this task's structured report.
- Out-of-scope failure noticed during the full-suite run (Requirement 5): `test/integration/docker_proxy_dropped_profile_spec.sh:62` ("succeeds (no hard-abort, task 002) when deleting with no --profile flag against the now-unresolvable profile") failed — `The output should include "deleted"` got `"ai-sandbox-docker-td-capdrop_firewall-handshake"` instead. This file is not in this task's in-scope or verify-only list, its command (`docker-td-capdrop delete --quiet`) is not stale grammar, and it isn't attributable to `vqQr` (egress) or `9bYu` (implicit recreate) from `plan/notes/current-state-verification.md`. Diagnosed as out of this task's scope; not fixed. Left for manager triage.

### Validation summary

- `make build`: succeeded.
- `make lint`: passed, no shellcheck findings.
- `make test.unit`: 714 examples, 0 failures.
- Grep checks (all three): passed as specified.
- Live per-file runs: `docker_proxy_spec.sh` 5/5 passed; `network_allow_spec.sh` 4/4 passed (2 pre-existing unrelated warnings); `named_instance_enter_spec.sh` 3/3 passed; `clean_container_spec.sh` grammar confirmed valid statically, 5 failures live are the documented Keychain limitation; `lifecycle_spec.sh` 6/6 passed.
- Full `make test.integration`: 276 examples, 6 failures, 15 warnings, 4 skips (exit 101, not required to be 0 per this task's Validation). Of the 6 failures: 5 are `clean_container_spec.sh`'s known Keychain limitation; 1 is the unrelated `docker_proxy_dropped_profile_spec.sh` anomaly noted above. `AI_SANDBOX_SKIP_EGRESS_NET` was not set (host had live outbound network).

### Files changed

- `test/integration/docker_proxy_spec.sh`
- `test/integration/network_allow_spec.sh`
- `test/integration/named_instance_enter_spec.sh`
- `plan/phase-01-test-grammar-hygiene/001-modernize-stale-integration-spec-grammar.md` (this file, Status section)
