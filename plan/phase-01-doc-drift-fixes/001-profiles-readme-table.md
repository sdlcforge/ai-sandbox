# Profiles Readme Table

## Purpose and scope

Fix followup `MUou` (research group 1): `profiles/README.md`'s "Available profiles" table has not been updated for the `web-search`, `host-access`, and `lan-access` capability profiles. This is a pure documentation edit — a single Markdown table in `profiles/README.md` — no code or behavior changes.

## Requirements

1. Read `profiles/README.md` in full, and read `docs/ai-sandbox-profiles-spec.md`'s "Standard profiles (bundled)" table and "Capabilities reference" section for the current, authoritative description of each capability profile. Do not invent descriptions — base each new row's wording on what the spec currently says these profiles do.
2. Add three new rows to the "Available profiles" table in `profiles/README.md`:
   - `web-search` — sets `capabilities: [web-search]`; allow-lists egress to any public (non-private) IPv4 host on port 443.
   - `host-access` — sets `capabilities: [host-access]`; allow-lists egress to any TCP port currently listening on the host, via `host.docker.internal`.
   - `lan-access` — sets `capabilities: [lan-access]`; allow-lists egress to any IP address and TCP port on the host's LAN.

   Match the existing table's description style (short, one-sentence, present-tense — compare the existing `docker` and `chromium` rows: "Adds Docker CLI and socket-proxy sidecar access." / "Adds Chromium browser and X11 forwarding."). Do not simply copy the spec's longer prose verbatim.
3. Place the new rows in a sensible position — grouping the capability-granting profiles (`docker`, `chromium`, `web-search`, `host-access`, `lan-access`) together, ahead of the mode-selecting profiles (`mirror`, `static`), is one reasonable ordering; use your judgment, but do not scatter related rows apart from each other without reason.
4. Do not edit any other part of `profiles/README.md` (its "Usage" and "Full schema reference" sections are already correct and out of scope for this task).
5. Verify that `profiles/base.yaml`, `profiles/web-search.yaml`, `profiles/host-access.yaml`, and `profiles/lan-access.yaml` (or equivalent bundled profile files under `profiles/`) actually exist with the capability names you're documenting, so the table doesn't describe a profile that doesn't exist under that name.

## Validation

- `git diff --stat` shows exactly one file changed: `profiles/README.md`.
- The "Available profiles" table in `profiles/README.md` has eight rows (the five existing plus the three new ones), each with a `Name` and `Description` cell, consistent with the existing table's Markdown formatting (`| \`name\` | Description. |`).
- `grep -n "web-search\|host-access\|lan-access" profiles/README.md` shows all three new profile names present.
- No other file in the repository changed (`git status` shows only `profiles/README.md` modified).

## Assumptions

- The bundled profile YAML files for `web-search`, `host-access`, and `lan-access` already exist under `profiles/` (created by prior implementation work); this task only updates the README table, it does not create or modify any profile YAML file.

## References

- [`docs/ai-sandbox-profiles-spec.md`](../../docs/ai-sandbox-profiles-spec.md) — "Standard profiles (bundled)" table and "Capabilities reference" section are the source of truth for each profile's current behavior.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Group 1 (`MUou`).

## Status

**Implementation outcome:** succeeded

**Date:** 2026-09-23

**Validation summary:** All four validation checks passed:
- `git diff --stat` shows exactly one file changed: `profiles/README.md`
- The "Available profiles" table now has eight rows (five existing + three new)
- All three new profile names (`web-search`, `host-access`, `lan-access`) are present
- No other files were modified

**Files modified:**
- `profiles/README.md` — Added three new rows to the "Available profiles" table for `web-search`, `host-access`, and `lan-access` profiles

**Decisions made:**
- Descriptions written in the existing table's style: short, one-sentence, present-tense, matching existing rows like "Adds Docker CLI..." and "Selects host-identity mirroring..."
- Three new rows placed immediately after `chromium` and before `mirror`, grouping all capability-granting profiles (`docker`, `chromium`, `web-search`, `host-access`, `lan-access`) together ahead of mode-selecting profiles (`mirror`, `static`)
