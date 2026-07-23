# Update Architecture Docs

## Purpose and scope

Update architecture and spec documentation to reflect the new
`flow-tools-provisioning` `cont-init.d` stage and the new
`proxy.golang.org` firewall allow-list entry added in Phase 1, so
`docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` stay accurate
for the new subsystem, the new allow-list entry, and the residual
network-egress caveat that entry does *not* close, and `README.md` reflects
the resulting user-visible behavior change.

**Amendment note:** this task's scope was widened after initial authoring —
Phase 1 gained task 3
(`003-add-proxy-golang-org-firewall-allow-list.md`), which resolves part of
investigation finding 4 (the `proxy.golang.org` half) with a dedicated
firewall allow-list entry rather than leaving it purely as a documented,
`web-search`-only-workaround caveat. The bullet below that previously said to
document "the deliberate absence of any firewall/capability change" has been
rewritten accordingly — do not document an absence that no longer exists.

## Requirements

- **Implementation task docs that surfaced the architectural implications**
  (read these — by the time this phase runs they describe the actual shipped
  behavior, not just the plan):
  - `plan/phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md`
  - `plan/phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md`
  - `plan/phase-01-flow-tools-provisioning/003-add-proxy-golang-org-firewall-allow-list.md`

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
    - The new `docker/init-firewall.sh` allow-list entry for
      `proxy.golang.org` (Phase 1 task 3): what it covers (`make
      build.mcp`'s cold Go-module-cache `go build` dependency resolution,
      finding 4), why it is a `getent ahostsv4`-resolved per-boot rule
      rather than a hardcoded CIDR (no published, narrow, stable CIDR
      exists for this host, unlike GitHub/Anthropic), and that it is
      always-on rather than gated behind a capability. Document the
      **residual** caveat this entry does not close: `sum.golang.org` and
      any other Go-toolchain host remain unaddressed (out of scope per task
      3's Requirement 8), and a resolution failure for `proxy.golang.org`
      itself at a given boot still falls back to the pre-existing
      non-fatal warn-and-continue behavior, with the `web-search`
      capability remaining the general-purpose opt-in path for a user who
      hits either residual gap. Link this from the existing "Egress
      firewall" subsection, whichever reads more naturally once the new
      subsection is drafted.
  - `docs/ai-sandbox-profiles-spec.md` — check whether the `web-search`
    capability's description (`## Capabilities reference`) should gain a
    one-line cross-reference to the residual caveat above (a reader looking
    at `web-search` has no reason to already know it's relevant to
    flow-tools provisioning); add one if it reads naturally, skip if it
    would be off-topic clutter in that section — use judgment, this is a
    minor, optional addition, not a required rewrite of that file.
  - `README.md` — the "Plugin support" section documents how plugin
    state/mounts are discovered; add a short note (a new paragraph or a
    bullet under an existing subsection, whichever fits without disrupting
    the section's flow) that the `flow` plugin specifically gets its
    dev-tooling (`flow-claude` on `PATH`, `flow-mcp` binary) provisioned
    automatically at container start when enabled, pointing to
    `docs/architecture.md`'s new subsection for the mechanism.
  - `role_doc:` `plugins/flow/references/roles/architect-cloud.md` — this
    change is infrastructure/container-provisioning/topology in nature
    (a new `cont-init.d` stage, a new firewall allow-list entry, and their
    interaction with the firewall handshake and boot sequencing), not an
    API/data-model/frontend change.
  - Task procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- `docs/architecture.md` contains a new subsection describing the
  `11-flow-tools-provision` stage, its ordering rationale, its non-fatal
  constraint, the new `proxy.golang.org` allow-list entry, and the residual
  (not fully closed) network-egress caveat.
- `docs/ai-sandbox-profiles-spec.md` reviewed; either updated with a short
  cross-reference or left unchanged with the reviewing agent's rationale
  noted in its task report.
- `README.md`'s "Plugin support" section mentions the new automatic
  flow-tools provisioning behavior and links to the architecture doc.
- No unrelated content in any of the three files was altered.
- `make lint` still passes (Markdown files are not shellcheck targets, but
  confirm no accidental shell-script edits slipped in alongside the doc
  changes).
