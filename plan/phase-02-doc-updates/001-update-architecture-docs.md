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
