# Current State Verification

## Purpose and scope

Planning-time verification (2026-09-23) of followups `AQag`, `EBRa`, `W4df`, `9bYu`, `5bp3`(c), and `M8ya` against the source tree at plan-branch base `c2e7a1b`. Several of the followups predate later CLI and spec changes. This note records what still holds, so task agents don't re-derive it and don't act on stale claims. Line numbers are as of that base and can drift.

## CLI grammar as currently implemented

The grammar lives in `src/options.sh` (`parse_options()`), with the documented rules in its header comment and README.md's "Passthrough boundary and the end-of-options marker" section.

- **Pre-command prescan (Phase 1).** Only `--force`, `--yes`/`-y`, `--quiet`/`-q`, `--help`/`-h`, and `--` are accepted before the first positional token. Any other leading flag, for example `ai-sandbox --profile docker start`, is a hard error: "Error: '--profile' is not one of ai-sandbox's pre-command options ...".
- **Passthrough boundary.** Once a forwarding verb resolves as `CMD`, every later token is copied verbatim into `ARGS` and never flag-scanned. The forwarding verbs are `user-exec`, `root-exec` (`FORWARDING_VERBS`), and any per-instance word that is not in `PER_INSTANCE_COMMANDS` (that one falls through to `docker compose <word>`). So `<name> user-exec --profile docker zsh -c ...` execs a command literally named `--profile` inside the container. W4df observed exactly that: `sandbox-exec-shim: exec: --profile: not found`.
- **Legal ways to pass ai-sandbox's own flags to a forwarding verb.** Put them between the name and the verb, relying on Phase 3 command-word promotion: `<name> --profile docker --quiet user-exec zsh -c ...`. Alternatively, put prescan-only flags before the name: `--quiet <name> user-exec ...`, the convention sibling specs such as `argv_passthrough_spec.sh` and `declared_mounts_spec.sh` already use.
- **No bare `status` verb.** `status` is not in `PER_INSTANCE_COMMANDS` (`start enter attach fix-ssh build user-exec root-exec detail stop delete clean up`). `<name> status` therefore falls through to `docker compose status`, which fails. `ai-sandbox status` with no name is parsed as an instance named `status`, which gets "not a known instance or profile". `detail` is the only spelling.

## AQag / EBRa / W4df: which spec files are actually stale

| File | AQag's claim | Current state |
|---|---|---|
| `test/integration/docker_proxy_spec.sh` | `--profile docker start` flag ordering | **Stale, but differently.** `BeforeAll` already uses `instances create "<name>" --profile docker`. All five `It` examples (lines 44, 50, 58, 64, 71) use `"<name>" user-exec --profile docker --quiet zsh -c ...`, which is past the passthrough boundary. The header comment at lines 9-16 also teaches that stale shape. |
| `test/integration/clean_container_spec.sh` | `--clean credtest start` flag ordering | **Already fixed.** It uses `instances create credtest --clean --quiet`, then `--quiet credtest user-exec sh -c ...`. The grammar is valid. |
| `test/integration/lifecycle_spec.sh` | retired `status` verb | **Already fixed.** It uses `--quiet detail`, `start`, `--quiet --yes stop`, and `clean`. The grammar is valid. |
| `test/integration/network_allow_spec.sh` | (W4df / EBRa) flags after `user-exec` | **Stale.** Lines 68, 76, 112, and 120 put `--profile ...` / `--add-marketplace ...` / `--quiet` after `user-exec`. The header comment at lines 11-17 is also stale and wrong. |
| `test/integration/named_instance_enter_spec.sh` | *(not named by any followup)* | **Stale.** Line 59 runs `./bin/ai-sandbox.sh --quiet enter-test status`, the retired verb. This is where AQag's item (b) actually lives today. |

A repo-wide sweep (`grep -nE '(user-exec|root-exec) +-'` plus a bare-`status` grep across `test/integration/` and `test/destructive/`) found no other occurrences. Phase-1 scope is therefore those three stale files. The two already-fixed files get a live confirmation run, not an edit.

## 9bYu / 5bp3(c): implicit recreate on a bare `start`

- `docker/docker-compose.yaml` sets the `ai.sandbox.profiles: "${SANDBOX_PROFILES:-}"` label on the `ai-sandbox` service (around line 128). Its comment claims "subsequent `start` invocations read this label to reconstruct the PROFILES array". That is stale: `restore_saved_config()` (`src/utils.sh`, around line 983) restores `PROFILES` from the `ai.sandbox.config` label's `profiles` field, not from `ai.sandbox.profiles`.
- `SANDBOX_PROFILES` is assigned in exactly one place, `parse_options()` Phase 4 (`src/options.sh`, around lines 926-930), and only when `CMD = create`. On every other command it stays `""`.
- The chain of events:
  1. The instance is created with `--profile base --profile mirror`, so the label is `base,mirror`.
  2. A bare `start` restores `PROFILES=(base mirror)` from `ai.sandbox.config`, but `SANDBOX_PROFILES` is still `""`.
  3. The rendered compose label becomes `""`, which changes Compose's own `com.docker.compose.config-hash`.
  4. `docker compose up -d` (`src/index.sh`, around line 813) recreates the container.
- `running_config_matches()` (`src/utils.sh`, around line 1238) compares 16 fields and none of them is `ai.sandbox.profiles`, so the `confirm_stop_running` gate (`src/index.sh`, around line 770) never fires. The same gap also defeats `should_reset_firewall_handshake()`, which treats "running and matching" as "`up -d` is a no-op". On this path the handshake reset is skipped even though the container is in fact recreated.
- Instances created without any `--profile` are unaffected, because both sides are `""`. `list_instances()` (`src/utils.sh`, around line 1857) reads the same label for the `ls` Profiles column.

## M8ya: delete leaks the handshake volume

- The `delete` arm (`src/index.sh`, around lines 879-914) and the `clean` arm (around lines 916-935) both run `docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} down`, then `docker volume rm "${COMPOSE_PROJECT}_firewall-handshake" 2>/dev/null || true`. `COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"` (around line 691). The volume is declared as a bare `firewall-handshake:` key (`docker/docker-compose.yaml`, around line 329) with no explicit `name:`, so the expected Docker name is `ai-sandbox-<name>_firewall-handshake`. `reset_firewall_handshake()` (`src/utils.sh`, around line 1551) derives the identical name.
- **History.** The explicit `volume rm` was added by commit `1876bb0`, "Remove orphaned firewall-handshake volume on delete/clean", on 2026-07-29. That predates M8ya's filing (commit `e21d1d4`, 2026-09-04). Followup 5bp3(a), filed later, observed `delete` removing the volume cleanly.
- **Live verification (2026-09-23).** Current plan-branch source was rolled up into a scratch tree with a staged HOME; neither checkout's generated `bin/` was touched. Two create → delete cycles were run:
  1. `instances create <n> --mode static`, then `<n> delete --yes`. The volume was removed.
  2. `instances create <n> --profile base --profile docker --mode static`, then a bare `<n> start` (which triggered the 9bYu recreate), then `<n> stop`, then `<n> delete --yes`. The volume, both networks, and all containers were removed.

  **Conclusion: M8ya does not reproduce against current source, so it was dropped from this plan.**
- **Unexplained post-fix orphan.** One orphaned volume on the planning host, `ai-sandbox-flow-research-tmp2_firewall-handshake`, was created 2026-09-05, after the fix, and has no containers. The most likely explanation is a stale generated `bin/ai-sandbox.sh`: the project-root build was observed seven `src/` commits behind at planning time. Removal by some path other than `ai-sandbox delete` is also possible. It can't be attributed conclusively. Four other orphans on the host (`docker-proxy-88221-1`, `multi-capability-93938-1`, `web-search-4091-1`, `web-search-98855-1`) all predate the fix (2026-07-26). One more, `plugin-install-81846-3`, still has its exited containers, so it is not a leak.
- **Live 9bYu reproduction as a byproduct of cycle 2.** After `create` the container ID was `2c0d455e` and `ai.sandbox.profiles` was `base,docker`. After a bare `start` the ID was `d372623c`, the label was `''`, and Compose printed "Recreate"/"Recreated" for both `ai-sandbox` and `firewall-init`.

## Implication for Phase 1 validation

The integration suite can still fail for reasons outside Phase 1's scope:
- the GitHub egress gap (`vqQr`, fixed in Phase 3);
- the recreate-on-start bug (`9bYu`, Phase 2);
- host or environment preconditions such as the plugin-conflict preflight.

Phase 1's acceptance bar is that the edited spec files no longer fail for stale-grammar reasons. Every remaining failure is diagnosed and reported, not fixed in that phase.
