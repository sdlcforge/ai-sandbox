# Update Architecture Docs

## Purpose and scope

Reconcile `docs/architecture.md` (and, if review shows it necessary,
`docs/ai-sandbox-profiles-spec.md`) with the architectural implications of
this plan's Phase 1 changes — specifically the GitHub CIDR rule-application
mechanism change made by
`plan/phase-01-github-cidr-hardening/004-batch-github-cidr-rules-via-iptables-restore.md`,
which is the only Phase 1 task flagged `architectural_impact: true`.

Invoke the `update-architecture-docs` task-procedure at
`plugins/flow/task-procedures/update-architecture-docs/SKILL.md` to perform
this review.

role_doc: `plugins/flow/roles/architect-backend.md` — the implications here
are backend/infrastructure (the firewall rule-application mechanism inside
the firewall-init sidecar), not data-model, cloud/deployment-topology, or
frontend in nature, so the default architect role applies.

## Requirements

1. **Task document that surfaced the architectural implication:**
   `plan/phase-01-github-cidr-hardening/004-batch-github-cidr-rules-via-iptables-restore.md`
   — read it and its resulting diff (once task 4 has landed) before editing
   any docs, so the doc update reflects what was actually implemented, not
   just what the task document specified.

2. **Architecture/spec files to review:**
   - `docs/architecture.md` — specifically the "Egress firewall
     (default-deny, enforced by a privilege-isolated sidecar)" section,
     whose "Build in staging chains" paragraph currently states "Every
     allow-list rule is appended with an ordinary `iptables -A`" (near line
     576-577). This statement is no longer fully accurate once task 4 lands:
     the GitHub CIDR block becomes a documented exception (a batched
     `iptables-restore` payload), while every other allow-list block in the
     file still uses ordinary `iptables -A` calls. Update this paragraph to
     carve out that exception precisely — do not rewrite the whole
     paragraph as if every block changed, and do not lose the paragraph's
     existing correct description of the baseline/build/promote three-part
     mechanism, which task 4 does not change.
     - Also review the "GitHub's range list" subsection (near lines
       526-560) and the "Rule shape" paragraph (near lines 480-524) for any
       other language that assumes a per-entry-loop mechanism specifically
       for GitHub (e.g. line 553's "applies the same three port rules...to
       the staging chain for each distinct, validated, non-floor entry" —
       this sentence remains true in effect after task 4 (same rules,
       same chain, same semantics) even though the *mechanism* producing
       them changed; judge whether it needs a mechanism-level caveat added
       or reads fine as-is describing the outcome rather than the
       mechanism).
   - `docs/ai-sandbox-profiles-spec.md` — grep for any language describing
     the GitHub CIDR rule-application mechanism specifically (as opposed to
     the `network.allow`/`--allow-egress` mechanisms, which task 4 does not
     touch); likely no change needed here, but confirm rather than skip.
   - Also check task 1's floor-tightening change (`/8` → `/16`) and task 2's
     cap-alignment change against both files for any stale numeric
     references — this plan's own investigation during planning found none
     today (`docs/architecture.md` does not state the `/8` floor or either
     `256`/`255` cap value explicitly), but re-confirm this still holds once
     tasks 1-2 have actually landed, in case their implementation surfaced
     something worth documenting that wasn't anticipated at planning time.

3. Follow the `update-architecture-docs` task-procedure's own process for
   how to scope and apply the edits; this task document does not restate
   that procedure's mechanics.

## Validation

- `docs/architecture.md`'s "Build in staging chains" paragraph accurately
  distinguishes the GitHub CIDR block's batched-restore mechanism from
  every other allow-list block's continued per-entry `iptables -A` pattern,
  once task 4 has landed.
- No stale "every allow-list rule is appended with an ordinary `iptables
  -A`"-style absolute claim survives uncaveated in `docs/architecture.md`
  after this task.
- `docs/ai-sandbox-profiles-spec.md` reviewed; either updated or confirmed
  to need no change, with that determination recorded in this task's
  Status section.
- No plan/phase/task-name references (e.g. "task 4", "phase-01-github-cidr-hardening")
  are introduced into `docs/architecture.md` or `docs/ai-sandbox-profiles-spec.md`
  themselves — those documents describe the system as it is, not this
  plan's own history (matching this project's established convention, per
  the `lifecycle-egress-fixes` plan's own doc-updates task outcome, which
  explicitly checked for and avoided this).
- `make lint` passes if any non-`.md` file was touched incidentally (should
  not be necessary for this task, which is documentation-only).
