# Document CIDR And Mount-Drop Rulings

## Purpose and scope

This documentation-only task covers two decided followups. It changes no code.

- **RbKz.** CIDR breadth on `network.allow` (profile) and `--allow-egress` (CLI) is the operator's own responsibility. No validation floor is being added to `bin/profile-installer.js`'s schema check, `docker/init-firewall.sh`'s ACCEPT-rule loops, or `is_valid_ipv4_cidr()`. Document this.
- **DFR8.** Ratify current behavior in the spec's merge-rule table. When the winning (leftmost) `mounts:` entry for a destination is later dropped as an `optional: true` missing-src, the destination is simply absent from the composed output. It is never re-opened to a lower-precedence profile's competing declaration for that destination.

Both decisions are final (2026-09-23). Write them down as settled rules, not as open questions.

Files and the exact sections this task owns (other Phase 2 tasks edit other parts of the same files):

- `README.md`: only the `### Security caveat` subsection under `## Network access`. There is another subsection with the same heading under "Docker access" and one under "Claude Code credentials". Do not touch those.
- `docs/ai-sandbox-profiles-spec.md`:
  - a new paragraph directly **below** the `#### network (object)` field table. Do not edit the table cells themselves; task 001 edits the `allow` row's wording.
  - the "Destination-keyed list" row of the "Merge rules by field type" table, under `### Merge rules by field type`.

## Requirements

1. **README (RbKz).** The Network access "Security caveat" already explains that `--allow-egress`'s CIDR form has no minimum-prefix restriction. Extend it so that it:
   - says the same holds for profile `network.allow` CIDR entries: they are applied verbatim on port 443 with no breadth check, so a profile entry like `0.0.0.0/0` defeats default-deny scoping for that port;
   - states plainly that choosing a CIDR width is the operator's responsibility, for both `network.allow` and `--allow-egress`, and that neither the profile validator nor the firewall will narrow it or reject it;
   - keeps the existing guidance to prefer a single host/IP or the narrowest CIDR.

   Keep the tone and length consistent with the surrounding caveat: two to four added sentences, with no new headings.
2. **Spec `network.allow` caveat (RbKz).** `docs/ai-sandbox-profiles-spec.md`'s `#### network (object)` section currently carries no breadth caveat, so add a short paragraph below its table saying:
   - `allow` CIDR entries have no minimum-prefix validation;
   - a broad CIDR (up to `0.0.0.0/0`) allow-lists every matching destination on port 443;
   - breadth is the profile author's and operator's responsibility, which matches the README's Network access security caveat.

   Link to that caveat as `../README.md#security-caveat-2` only if you can confirm the anchor that GitHub generates for the Network access occurrence of the heading. It is the third `### Security caveat` in README.md, which gives `#security-caveat-2`. Otherwise link `../README.md#network-access`.
3. **Spec merge-rule ruling (DFR8).** Append one sentence to the "Destination-keyed list" row's rule cell, in the `mounts` merge-rules table. The sentence says that if the winning entry is later dropped because it is `optional: true` and its `src` is missing, the destination is absent from the composed output, and it is never re-opened to a lower-precedence profile's competing entry for that destination. Keep it to one sentence, inside the existing cell, and keep the table's pipe structure valid.
4. **No code.** Do not change `bin/profile-installer.js`, `docker/init-firewall.sh`, `src/`, or any test.

## Validation

- `git diff --stat`, excluding `plan/`, touches only `README.md` and `docs/ai-sandbox-profiles-spec.md`.
- `grep -n "responsib" README.md docs/ai-sandbox-profiles-spec.md` shows the new operator-responsibility wording in both files.
- `grep -n "re-opened\|reopened" docs/ai-sandbox-profiles-spec.md` shows the DFR8 ruling inside the merge-rules table row.
- The edited Markdown table still renders. The "Destination-keyed list" row has the same number of `|` cell separators as before. Check it with `grep -n "Destination-keyed list" docs/ai-sandbox-profiles-spec.md` and compare the pipe count.
- The README's other two `### Security caveat` subsections, Docker access and Claude Code credentials, are unchanged in the diff.

## References

- `plan/followups.yaml` items `RbKz` and `DFR8` in the main checkout.
- [Investigation findings: RbKz and DFR8](../notes/investigation-findings.md#rbkz-current-doc-coverage).
- `README.md` `## Network access` → `### Security caveat`.
- `docs/ai-sandbox-profiles-spec.md` `#### network (object)` and `### Merge rules by field type`.
- `bin/profile-installer.js` `compose()` / `validateMounts()`: confirms the ratified behavior (`validateMounts` runs on post-merge winners only).

## Status

**Implementation outcome:** succeeded

**Date:** 2026-09-23

**Validation summary:** All checks passed.
- `git diff --stat` touches only `README.md` and `docs/ai-sandbox-profiles-spec.md` (5 insertions, 1 deletion)
- "responsib" wording appears in both files (operator/profile author responsibility for CIDR breadth)
- "re-opened" ruling appears in the Destination-keyed list row of the merge-rules table
- Destination-keyed list row maintains valid Markdown table structure (pipe count unchanged)
- Other `### Security caveat` subsections (Docker access, Claude Code credentials) are unchanged

**Affected source files:**
- `README.md` (Network access → Security caveat)
- `docs/ai-sandbox-profiles-spec.md` (network object caveat paragraph + merge-rules table)
