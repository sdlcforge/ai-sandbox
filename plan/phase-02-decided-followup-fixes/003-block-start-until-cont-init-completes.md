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

## Status

**Outcome:** succeeded (2026-09-23).

### Completion signal

The signal is a new final, gated `cont-init.d` stage,
`docker/rootfs/etc/cont-init.d/12-mark-boot-complete` (sorts after
`11-flow-tools-provision`, s6-overlay's byte-order run order), which writes
an empty marker file, `boot-complete`, into the *existing* `firewall-handshake`
named volume (`/var/lib/ai-sandbox-firewall`, `AI_SANDBOX_FIREWALL_MARKER_DIR`)
— the same volume `03-init-firewall` and its sidecar already use for the
nonce/token handshake. Its first command is the existing
`/usr/local/libexec/ai-sandbox/require-egress-firewall 12-mark-boot-complete || exit 1`
gate, required (and enforced by `test/unit/cont_init_firewall_gate_spec.sh`,
unchanged) of every stage ordered after `03-init-firewall`.

**Per-boot uniqueness, verified empirically.** `/run/ai-sandbox` (where the
firewall's own `egress-firewall-confirmed` file lives) is baked into the image
at build time (`docker/Dockerfile.base`) and is *not* tmpfs — Phase 1 task 001
already established this empirically ("the container's writable layer,
including `/run/ai-sandbox`, survives a restart"), which is why
`03-init-firewall` explicitly clears its own confirmation file every boot. The
`firewall-handshake` *named volume* behaves the same way (persists across
`stop`/`start`, only removed by `delete`/`clean`). Rather than add a second,
independent nonce/clear mechanism for the new marker, this task reuses the
volume's *existing* clearing point: `reset_firewall_handshake()`
(`src/utils.sh`) already runs host-side, before every `up -d` that will
actually (re)start the `ai-sandbox`/`firewall-init` pair (`start`/`enter` via
`should_reset_firewall_handshake()`'s idempotency guard, `instances create`,
`fix-ssh`), and already clears `expected-token`/`applied`/`applied-ipv6` from
that same volume — extended here to also clear `boot-complete`. Because this
clearing happens **host-side, before the new boot's containers are ever
created**, there is no window in which a reader (the launcher, which never
polls before `up -d` returns) can observe a stale marker left over from a
previous lifecycle: a genuine restart/recreate always has its previous marker
removed before anything can read it, and the idempotent no-restart case
(`should_reset_firewall_handshake()` returns false) correctly leaves the
still-valid marker in place so the wait returns immediately. This is stronger
than a per-boot nonce (which only narrows a race window) — it eliminates the
window this task's Requirement 1 describes.

**Unreachable on the halt/failure path, confirmed.** `12-mark-boot-complete`
sorts after `03-init-firewall` and its first command is the same fail-closed
gate `04-write-credentials` through `11-flow-tools-provision` already use.
Phase 1 task 001 designed that gate, and Phase 1 task 002's independent
adversarial verification (its Status section's scenario matrix, rows A, B1,
B2, C, D, L1, L2) confirmed empirically that **no stage ordered after
`03-init-firewall` runs its own work on any firewall-failure path** — the gate
refuses every one of them, `12-mark-boot-complete` included by construction,
without this task having to re-verify that property from scratch. This task's
own `firewall_fail_closed_launcher_spec.sh` additions (below) re-confirm the
launcher-visible consequence: `start`/`fix-ssh` now surface that halt as a
nonzero exit instead of ever seeing a `boot-complete` marker. One residual,
inherited unchanged from Phase 1 (out of this task's scope, per its
Assumptions): a *non-firewall* stage that fails hard for an unrelated reason
does not stop the legacy cont-init runner from continuing to later stages
(this is s6-overlay's own default fail-then-continue behavior, which Phase 1
deliberately did not change for stages other than the firewall gate) — in
that hypothetical, `12-mark-boot-complete` could still run and write the
marker before the aggregate `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` halt catches up
seconds later. `wait_for_container_ready()` would see `boot-complete` and
return 0 a moment before the container stops. This does not affect the
firewall-failure path (Phase 1's own gate covers it), and none of the stages
in this image's `cont-init.d` chain fail hard today: `11-flow-tools-provision`
is documented non-fatal, and `04`/`05`/`06`/`10` are not known to fail outside
the firewall gate. Flagged for the manager rather than fixed here — fixing it
would mean changing what a non-firewall stage does (this task's own "Out of
scope"), which is squarely Phase 1's territory.

### Shared wait helper

`wait_for_container_ready()` (`src/utils.sh`): polls `boot-complete` via a
root `docker exec` (the marker directory is `chmod 700`), returns 0 the
instant it is present (no sleep before the first check, so the idempotent
case is prompt), returns 1 immediately if the container stops mid-wait
(naming the firewall as the likely cause and pointing at `docker logs`), and
returns 1 after `AI_SANDBOX_START_READY_TIMEOUT` (default 300s) otherwise.
Emits one `qecho` progress line once the wait has run about a second, silent
under `QUIET`.

**Default timeout (300s), justified.** Must exceed `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`
(default 60s) plus the slower network-bound stages that can still run after a
confirmed firewall: `05-install-claude`, `10-plugin-setup`,
`11-flow-tools-provision`. In this task's own test runs (staged HOME, cached
image layers, no plugins enabled) a full boot after a genuine restart
consistently completed in ~4s. 300s budgets the 60s firewall wait plus 4
minutes of headroom for a cold-cache install of Claude Code / npm packages /
marketplace plugins over a slow or congested network — generous relative to
the observed sub-10s case, without being so large that a genuinely wedged
boot (one that never fails the firewall gate but also never progresses) leaves
the caller waiting indefinitely.

### Wired into every up-d site

`grep -n "up -d" src/*.sh` confirms exactly three literal invocation sites,
each immediately followed by `wait_for_container_ready()`:
- `src/index.sh`'s `start`/`enter` arm — after `up -d --remove-orphans`,
  before `warn_if_ssh_mount_stale` and `run_enter_shell_if_requested`.
- `src/create.sh`'s `do_create()` — after `up -d --remove-orphans`, before
  `warn_if_ssh_mount_stale` and `start_shell`/the "created and started"
  message.
- `src/utils.sh`'s `fix_ssh()` — after `up -d --force-recreate --no-deps`,
  before the "Container recreated" message.

`src/claude-credentials.sh`'s "`--force-recreate` re-run" (named in scope)
turned out to have no `up -d` call site of its own on inspection — its own
comments reference `fix_ssh()` (`src/utils.sh`), which is the single actual
call site and is covered above; no separate edit was needed there.

### Tests

- **Unit** (`test/unit/ai_sandbox_spec.sh`, `wait_for_container_ready()`
  Describe block, 9 examples): marker-present immediate return, marker-path
  derivation from `AI_SANDBOX_FIREWALL_MARKER_DIR`, container-stopped
  diagnostic, keeps-polling-while-running, timeout override, default 300s
  timeout, progress line under/without `QUIET`. `docker()`/`sleep()` are
  stubbed per the file's existing `CALL_LOG` convention. Also updated
  `reset_firewall_handshake()`'s existing "three target files" example to
  four (adds `boot-complete`).
- **Integration** (new `test/integration/start_ready_wait_spec.sh`): five
  consecutive `stop`+`start` cycles, each immediately followed (no extra
  poll) by a `~/.config` overlay `findmnt` check and a `boot-complete`
  marker check — matches this doc's own manual-check bullet, automated; plus
  an idempotent-`start`-returns-promptly example (bounded at 20s, actual
  ~1s). Also extended `test/integration/firewall_fail_closed_launcher_spec.sh`
  (Phase 1 task 002's launcher-path sabotage spec) rather than duplicate it:
  its `stop_sabotage_start()`/`fix_ssh_with_sabotage()` helpers used to
  discard `start`/`fix-ssh`'s exit code with a comment noting fFSX would
  change that; they now capture it, and two new examples per scenario assert
  the nonzero exit and the firewall diagnostic — this file's own comment
  is updated accordingly (task-caused drift, same file already in that
  spec's diff).
- Existing specs: none needed a genuine timing-assumption fix.
  `config_overlay_ownership_spec.sh`'s header comment still describes the
  pre-fix race as the reason for its own bounded poll; that poll is now
  technically redundant (the launcher already waits for the full chain) but
  still correct, so it was left alone rather than widen this task's diff for
  a non-required cleanup (noted below for the manager).

### Validation

- `make lint`: passed (includes the new stage script and spec file).
- `make test.unit` / `shellspec test/unit/ai_sandbox_spec.sh`: 622 examples,
  0 failures, 0 warnings (full suite, run twice for confirmation after the
  warning fix below).
- `shellspec test/unit/cont_init_firewall_gate_spec.sh`: 7/7 (the new stage
  is picked up automatically; no spec change needed).
- `shellspec test/integration/start_ready_wait_spec.sh`: 2/2.
- `shellspec test/integration/firewall_fail_closed_launcher_spec.sh`: 15/15
  (12 pre-existing + 3 new).
- `shellspec test/integration/firewall_fail_closed_spec.sh`: 29/29.
- `shellspec test/integration/container_boot_spec.sh`: 2/2.
- `shellspec test/integration/lifecycle_spec.sh`: 6/6.
- `shellspec test/integration/firewall_handshake_idempotent_start_spec.sh test/integration/firewall_handshake_restart_spec.sh`: 15/15.
- `shellspec test/integration/named_instance_enter_spec.sh test/integration/config_overlay_ownership_spec.sh`: 19/19 (1 pre-existing, unrelated warning: an unrecognized `status` verb forwarded to `docker compose status`, not asserted on stderr by that test; confirmed unrelated to this change).
- `shellspec test/integration/container_spec.sh`: 32/32 (2 pre-existing, unrelated warnings already documented in Phase 1 task 001's own report: unasserted stdout/stderr on the iptables-flush and blocked-egress examples).
- Manual check (matches this doc's Validation bullet exactly): `instances create`, then 5x `stop && start && user-exec ... findmnt ~/.config`, staged HOME, cached image layers — all 5 cycles: `start` exit 0, `~/.config` reports `overlay` immediately after `start` returns, ~4s per cycle.
- Manual/automated check: `start`/`fix-ssh` against a sabotaged sidecar (Phase 1 task 002's repro, reused via `firewall_fail_closed_launcher_spec.sh`) exit nonzero within the halt bound (~90s: the 60s default firewall wait plus s6 shutdown grace and boot overhead), not the 300s ready-timeout.
- `grep -n "up -d" src/*.sh`: exactly three literal invocation sites, each followed by the wait helper (see above).

### Assumptions applied

- Phase 1 has landed (confirmed: `plan/phase-01-fail-closed-boot-ordering/{001,002,003}` are all merged into this worktree's history) and its gate/halt mechanism was used as-is, unmodified.
- `docker exec -u root` against the running container is available during boot; reused for the marker poll exactly as `_status_gather_host_access()` and `reset_firewall_handshake()` already rely on it.

### Flagged for manager

- `config_overlay_ownership_spec.sh`'s bounded-poll workaround (its own header comment, "`docker compose up -d` ... can return before 02-overlay-config's cont-init stage has finished") is now redundant now that `instances create` blocks on the full chain — left alone rather than widen this task's diff; the manager may want a follow-up cleanup task.
- The non-firewall-stage-failure residual on the completion signal (see "Completion signal" above): `12-mark-boot-complete` could theoretically write its marker moments before an unrelated hard stage failure's aggregate halt catches up. Not reachable by any stage in this image today, and fixing it is Phase 1's territory (changing what a non-firewall stage does), not this task's.

### Affected files

- `docker/rootfs/etc/cont-init.d/12-mark-boot-complete` (new)
- `src/utils.sh` (`reset_firewall_handshake()` extended, `wait_for_container_ready()` new, `fix_ssh()` wired)
- `src/index.sh` (`start`/`enter` arm wired)
- `src/create.sh` (`do_create()` wired)
- `test/unit/ai_sandbox_spec.sh`
- `test/integration/start_ready_wait_spec.sh` (new)
- `test/integration/firewall_fail_closed_launcher_spec.sh`
- `README.md`
- `docs/next-steps.md`
- `docs/architecture.md`
