# Update Architecture Docs

## Purpose and scope

Update architecture and spec documentation to reflect the new
`flow-tools-provisioning` `cont-init.d` stage added in Phase 1, so
`docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` stay accurate
for the new subsystem and its network-egress caveat, and `README.md` reflects
the resulting user-visible behavior change.

## Requirements

- **Implementation task docs that surfaced the architectural implications**
  (read these — by the time this phase runs they describe the actual shipped
  behavior, not just the plan):
  - `plan/phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md`
  - `plan/phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md`

- **Architecture and spec files needing review:**
  - `docs/architecture.md` — add a new subsection (near the existing
    "Egress firewall" / "Capability-driven dynamic firewall rules" /
    "Config persistence and restore" subsections under "Key design
    decisions") describing:
    - The new `docker/rootfs/etc/cont-init.d/11-flow-tools-provision` stage:
      what it does, why it must run after `10-plugin-setup`, and why it
      reads `~/.claude/settings.json`/`known_marketplaces.json` directly
      rather than gating on `AI_SANDBOX_PLUGINS`/`AI_SANDBOX_MARKETPLACES`
      (see `plan/overview.md`'s "Investigation findings" 1–2 for the
      marketplace-vs-plugin-cache distinction and the mode-agnostic
      rationale).
    - The hard non-fatal constraint imposed by the pre-existing
      `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` setting (finding 5), and how the new
      stage satisfies it (no `set -e`, guarded commands, unconditional
      `exit 0`).
    - The deliberate absence of any firewall/capability change: `make
      build.mcp`'s Go module download may need network beyond the default
      GitHub+Anthropic allow-list on a cold module cache (finding 4);
      document this as a known operational caveat (link it from the
      existing "Egress firewall" or "Capability-driven dynamic firewall
      rules" subsection, whichever reads more naturally once the new
      subsection is drafted) rather than a gap this plan closes, and note
      the `web-search` capability as the existing opt-in path for a user
      who hits it.
  - `docs/ai-sandbox-profiles-spec.md` — check whether the `web-search`
    capability's description (`## Capabilities reference`) should gain a
    one-line cross-reference to the new caveat (a reader looking at
    `web-search` has no reason to already know it's relevant to flow-tools
    provisioning); add one if it reads naturally, skip if it would be
    off-topic clutter in that section — use judgment, this is a minor,
    optional addition, not a required rewrite of that file.
  - `README.md` — the "Plugin support" section documents how plugin
    state/mounts are discovered; add a short note (a new paragraph or a
    bullet under an existing subsection, whichever fits without disrupting
    the section's flow) that the `flow` plugin specifically gets its
    dev-tooling (`flow-claude` on `PATH`, `flow-mcp` binary) provisioned
    automatically at container start when enabled, pointing to
    `docs/architecture.md`'s new subsection for the mechanism.
  - `role_doc:` `plugins/flow/references/roles/architect-cloud.md` — this
    change is infrastructure/container-provisioning/topology in nature
    (a new `cont-init.d` stage and its interaction with the firewall
    handshake and boot sequencing), not an API/data-model/frontend change.
  - Task procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- `docs/architecture.md` contains a new subsection describing the
  `11-flow-tools-provision` stage, its ordering rationale, its non-fatal
  constraint, and the network-egress caveat.
- `docs/ai-sandbox-profiles-spec.md` reviewed; either updated with a short
  cross-reference or left unchanged with the reviewing agent's rationale
  noted in its task report.
- `README.md`'s "Plugin support" section mentions the new automatic
  flow-tools provisioning behavior and links to the architecture doc.
- No unrelated content in any of the three files was altered.
- `make lint` still passes (Markdown files are not shellcheck targets, but
  confirm no accidental shell-script edits slipped in alongside the doc
  changes).
