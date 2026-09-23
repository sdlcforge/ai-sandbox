# Block Start Until Cont-Init Completes

## Purpose and scope

This task fixes followup **fFSX**. `<name> start` currently returns as soon as `docker compose up -d` returns. At that point the container's cont-init chain, including the `~/.config` overlay (`02-overlay-config`) and the egress firewall (`03-init-firewall`), has not finished. A caller that execs in immediately races that chain. For example, a probe issued right after `start` got EACCES on a file that the same probe read successfully a few seconds later.

The decision (2026-09-23, final): `start` itself must not return until the cont-init chain has completed. Implement this by polling or waiting on an s6 completion signal, or an equivalent completion marker, from within the `start` command path. Do **not** add a separate readiness verb. Update README.md once implemented.

This task depends on Phase 1 (`phase-01-fail-closed-boot-ordering`), which settled how and when the boot halts when the firewall fails. Read `001-halt-boot-on-firewall-failure.md`'s Status section for the chosen mechanism before you design the completion signal. On the failure path, your signal must never report "complete".

In scope:

- The launcher code paths that bring the container up. `src/index.sh`'s `start`/`enter` arm is required. `src/create.sh`'s `do_create()` is required because it also starts the container and may enter it. `src/utils.sh`'s `fix_ssh()` and `src/claude-credentials.sh`'s `--force-recreate` re-run are required as well, since they force-recreate and re-run the whole chain.
- A completion-marker producer under `docker/rootfs/` if one is needed.
- Specs.
- `README.md`.
- The `docs/next-steps.md` boot-window race entry.
- The related `docs/architecture.md` paragraph ("This handshake gates the `cont-init.d` chain, not attachment …").

Out of scope:

- A raw `docker exec` issued outside the launcher.
- Changing what any cont-init stage does.
- Changing Phase 1's halt mechanism.

## Requirements

1. **Completion signal.**
   - The signal must mean *every* cont-init stage for the **current boot** has completed successfully, and only that.
   - It must not be satisfied by a signal left over from a previous lifecycle of the same container. The writable layer and named volumes survive `stop`/`start`, so the signal needs to live on a per-boot tmpfs, or be nonce-checked the way the firewall handshake is. Verify empirically which paths are per-boot in this image.
   - It must be unreachable when a stage fails and the boot halts, which Phase 1 guarantees for `03-init-firewall`.
   - Use documented s6-overlay v3 behavior only (the s6-overlay version is not pinned). A final ordered cont-init stage that writes the marker is acceptable if Phase 1's mechanism guarantees it never runs after a failure. Confirm this, and record the confirmation in the task doc's Status section.
2. **Shared wait helper.** Add one helper, for example `wait_for_container_ready` in `src/utils.sh`, that:
   - polls for the signal, using a root `docker exec` or reading it host-side;
   - returns 0 as soon as the signal is present;
   - returns nonzero immediately, with a clear error, if the ai-sandbox container stops running during the wait. The error names the likely cause: the firewall not being confirmed, pointing the user to `docker logs` / the last lines of the log. This is the Phase 1 halt surfacing to the caller;
   - returns nonzero after a timeout, with a clear error. The timeout is overridable by an env var (for example `AI_SANDBOX_START_READY_TIMEOUT`). Its default must comfortably exceed `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT` (60s) plus the slow network-bound stages (`05-install-claude`, `10-plugin-setup`, `11-flow-tools-provision`). Justify the default you pick in the report;
   - emits a `qecho` progress line when the wait lasts longer than about a second, so the user knows why `start` has not returned. The line is silent under `QUIET`.
3. **Wire it into every up path.** Call the helper after each `up -d` listed in scope, and before anything that attaches or returns success:
   - `start`/`enter`: before `warn_if_ssh_mount_stale` and before `run_enter_shell_if_requested`;
   - `create`: before `start_shell` and before the "created and started" message;
   - `fix-ssh` and the credentials recreate: before they report success.

   A nonzero result makes the command exit nonzero. When `up -d` was a no-op against an already-running, already-completed container (the idempotent `start`/`enter` case), the helper must return almost immediately.
4. **Tests.**
   - Integration: `start` does not return before the signal is present. Make this deterministic. For example, stall a late stage with a test-only env hook, or run a probe right after `start` returns and assert that the `~/.config` overlay is mounted and the firewall marker content matches this boot's token. Also cover the idempotent `start` against a running instance returning promptly, and `start` against a forced firewall failure exiting nonzero with the diagnostic instead of hanging until the timeout.
   - Unit, in `test/unit/ai_sandbox_spec.sh` with docker stubbed: signal present, container stopped mid-wait, and timeout.
   - Existing specs that assumed `start` returns immediately must still pass. Adjust any timing assumptions that relied on the race only if they are genuinely wrong, and justify each change.
5. **Docs.**
   - `README.md`: state that `start` (and `enter`/`create`) return only after the container has finished initializing, name the timeout override, and say what a nonzero exit means. Edit only the CLI or command-behavior text. Task 004 owns the "Network access" → "Security caveat" subsection, and task 001 owns the "Network access" intro paragraph.
   - `docs/next-steps.md`: once your launcher-side fix lands, remove the "Boot-window race between `enter`/`docker exec` and the firewall handshake" entry entirely. By the time this task runs, Phase 1 task 003 (`003-close-raw-exec-boot-window.md`) will already have fixed the raw `docker exec` sub-case and narrowed the entry to the launcher-path residual that this task closes. That task may have added its own, separate `docs/next-steps.md` entry for a residual window between container start and firewall-init sidecar start. If it did, leave that entry alone.
   - `docs/architecture.md`: update the "This handshake gates the `cont-init.d` chain, not attachment …" paragraph in the egress-firewall section, and the "Command flow" section if it describes `start`'s return point.

## Validation

- `make lint` and `make test.unit` pass.
- The new integration examples pass. These also still pass: `lifecycle_spec.sh`, `container_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `named_instance_enter_spec.sh`, `config_overlay_ownership_spec.sh`, and `firewall_fail_closed_spec.sh`.
- Manual check: run `ai-sandbox <name> start && ai-sandbox <name> user-exec -- sh -c 'findmnt ~/.config'` from a stopped instance five times in a row. The overlay is present every time.
- Manual check: `start` with the sidecar sabotaged, per the Phase 1 task 002 repro, exits nonzero with the firewall diagnostic within roughly the firewall wait timeout plus a small margin, not the full ready-timeout.
- `grep -n "up -d" src/*.sh` shows that every `up -d` site that (re)starts `ai-sandbox` is followed by the wait helper.

## Metadata

architectural_impact: true

## Assumptions

- Phase 1 has landed. After a `03-init-firewall` failure no later stage runs and the container halts promptly.
- `docker exec -u root` against the container is available during boot. The existing `_status_gather_host_access()` already relies on it.

## References

- `plan/followups.yaml` item `fFSX` in the main checkout.
- [Investigation findings](../notes/investigation-findings.md): the related boot-window race and the list of `up -d` call sites.
- `plan/phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md`: the halt mechanism, in its Status section.
- `src/index.sh` (the `start`/`enter` dispatch arm), `src/create.sh` `do_create()`, `src/utils.sh` `fix_ssh()` / `start_shell()`, `src/claude-credentials.sh`.
- `docker/rootfs/etc/cont-init.d/`: the stage order.
- `docs/next-steps.md` "Boot-window race …"; `docs/architecture.md` "Egress firewall …" and "Command flow".

## Checkpoint hints

- After the completion-signal producer is added and verified per-boot.
- After the wait helper and its unit specs.
- After it is wired into all `up -d` sites and the integration specs are green.
- After the doc updates.
