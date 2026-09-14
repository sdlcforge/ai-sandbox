# Update Architecture Docs

## Purpose and scope

Updates the architecture and spec docs to reflect the firewall-handshake
restart fix delivered by
[phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md](../phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md)
(the implementation task this phase depends on — by the time this task
runs, that task document's plan is expected to be fully implemented).

That task surfaced a documentation-accuracy gap, not just a code bug:
`docs/architecture.md`'s "Egress firewall: default-deny, enforced by a
privilege-isolated sidecar" section currently states that the
`03-init-firewall`/`firewall-init` nonce handshake's content comparison is
"what makes the handshake race-free across restarts" — a claim this plan's
root-cause finding shows was incomplete. Content comparison is race-free
*within* a single boot (regardless of which of the two containers reaches
its checkpoint first, as originally designed and tested by
`007-nonce-based-firewall-handshake`), but a stale token surviving a
`stop`/`start` boundary could still be read by the sidecar *before* the new
boot's fresh token was published, defeating the comparison on a restart
specifically. The implementation task closes that gap with a host-side
reset step; this task's job is to make the docs accurately describe the
resulting design.

## Requirements

- Implementation task doc that surfaced this: `plan/phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md` (relative to this plan's worktree `plan/` directory).
- Review and update, as needed, the following architecture/spec files:
  - `docs/architecture.md` — specifically the "Egress firewall: default-deny,
    enforced by a privilege-isolated sidecar" section (the "**Handshake
    between the two containers.**" paragraph). Update the "Content
    comparison ... is what makes the handshake race-free across restarts"
    claim to accurately describe the full design as shipped: content
    comparison makes the handshake race-free *within* a single boot
    regardless of container-startup ordering, and a host-side reset step
    (naming the actual function/call sites the implementation task added)
    clears the previous lifecycle's token/marker files before either
    container starts on a `start`/`fix-ssh`/`create` (re)creation, which is
    what closes the *restart* case specifically. Cross-check against
    whatever the implementation task actually shipped (function name, exact
    call sites, exact filenames cleared) rather than this planning
    document's suggested names, in case they changed during implementation.
  - `docs/ai-sandbox-profiles-spec.md` — the `docs/*-spec.md` project
    specification (matches the `docs/*-spec.md` glob referenced by the
    `analyze-change-request` procedure). Confirm whether its existing
    firewall-handshake-adjacent mentions (e.g. the `/var/lib/ai-sandbox-firewall`
    reserved-mount-prefix entry, the `host-access` resolution-failure marker
    cross-reference) need any update; if the review finds nothing to change
    there, note that explicitly rather than silently skipping it.
- `role_doc:` `plugins/flow/roles/architect-backend.md` (default — the
  implications are backend/component-internal orchestration timing, not
  data-model, cloud/infra, or frontend).
- Task procedure to follow:
  `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- `docs/architecture.md`'s "Egress firewall" section's handshake description
  matches the shipped implementation (function name, call sites, and the
  restart-race-closure mechanism) — re-read it after editing as if you had
  no prior context and confirm it no longer overstates what content
  comparison alone achieves.
- `docs/ai-sandbox-profiles-spec.md` reviewed against the same change; either
  updated or explicitly confirmed to need no change, with the reasoning
  recorded in this task's own Status notes.
- No other doc drift introduced: spot-check that any other doc cross-references
  to the "Egress firewall" section (e.g. `docs/next-steps.md`'s boot-window-race
  entry, which links to this same section) still read coherently against the
  updated text.

## Metadata

architectural_impact: true

## Status

Implementation outcome: **succeeded**. Date: 2026-09-14.

Read both phase-01 task documents' `## Status` sections (in the plan
worktree, `plan/phase-01-firewall-handshake-restart-fix/001-*.md` and
`002-*.md`) to confirm the shipped mechanism rather than this task doc's
planning-time assumption, and cross-checked the function names/call sites
directly against `src/utils.sh`, `src/index.sh`, and `src/create.sh` in this
worktree before editing:

- `reset_firewall_handshake()` (`src/utils.sh`) clears
  `expected-token`/`applied`/`applied-ipv6` from the `firewall-handshake`
  volume before either container starts; no-op (never creates the volume)
  when it doesn't exist yet; best-effort (warns, doesn't abort) on failure.
- Called before every `up -d` that (re)starts the pair: `src/utils.sh`'s
  `fix_ssh()`, `src/create.sh`'s `do_create()`, and `src/index.sh`'s
  `start`/`enter` arm.
- The `start`/`enter` call site is additionally guarded by
  `should_reset_firewall_handshake()` (`src/utils.sh`, added by the
  phase-01 follow-up task `002-guard-reset-on-idempotent-start.md`), which
  combines the existing `is_container_running()`/`running_config_matches()`
  helpers and skips the reset when the instance is already running with a
  matching config — the idempotent no-op case where `ai-sandbox` doesn't
  actually restart, so clearing the still-valid token would otherwise strand
  the sidecar's harmless, unavoidable `up -d` restart with no token to find.

Edits:

- `docs/architecture.md` — "Egress firewall" section, "**Handshake between
  the two containers.**" paragraph: narrowed the "content comparison ... is
  what makes the handshake race-free across restarts" claim to what it
  actually establishes (race-free *within* a single boot, regardless of
  container-startup ordering), and added a new "**Closing the restart gap: a
  host-side reset before every (re)start.**" paragraph describing the actual
  restart-race root cause (the `firewall-handshake` volume persisting across
  `stop`/`start`, the sidecar's existence-only wait loop reading a stale
  token before the fresh one is written) and the shipped fix, naming
  `reset_firewall_handshake()`, its three call sites, and the
  `should_reset_firewall_handshake()` guard on the `start`/`enter` site and
  why it's needed. Re-read the updated section standalone afterward; it no
  longer overstates what content comparison alone achieves and reads
  coherently against the rest of the section (the "boot-window race"
  paragraph immediately after, which addresses a different, `enter`-vs-
  `docker exec` timing issue, is unaffected and unchanged).
- `docs/ai-sandbox-profiles-spec.md` — reviewed both firewall-handshake-adjacent
  mentions (the `/var/lib/ai-sandbox-firewall` reserved-mount-prefix entry
  under "Reserved and skipped destinations", and the `host-access`
  resolution-failure marker's cross-reference to `docs/architecture.md`'s
  "Capability-driven dynamic firewall rules" section). Neither makes any
  claim about the handshake's race-freedom or restart behavior — the first
  only names the volume as a reserved mount destination, the second
  cross-references an unrelated section of `docs/architecture.md`
  (`host-access` resolution-failure visibility, not the handshake/restart
  mechanism) whose heading is unchanged. **No change needed**; left as-is.
- `docs/next-steps.md`'s "Boot-window race between `enter`/`docker exec` and
  the firewall handshake" entry (the other doc cross-referencing the
  "Egress firewall" section): spot-checked for coherence against the edit.
  It documents a distinct timing gap (a racing `enter`'s `docker exec`
  landing before the firewall is confirmed applied on any boot, not a
  restart-specific stale-token issue) and does not repeat or depend on the
  narrowed claim; still reads coherently. No change needed.

### Assumptions applied

- None beyond the task doc's own instruction to cross-check the shipped
  implementation (function names, call sites) rather than the planning-time
  suggested names — confirmed by direct `grep` against `src/utils.sh`,
  `src/index.sh`, and `src/create.sh`, which matched the phase-01 task docs'
  `## Status` sections exactly (no drift between the two).

### Notes for the manager

- No deviations from this task's Requirements. No unrelated doc drift was
  found beyond what's described above.
