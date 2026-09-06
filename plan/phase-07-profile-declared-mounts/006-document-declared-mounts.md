# Document Declared Mounts And Report The Flow Profile Shape

## Purpose and scope

Rewrite the user-facing documentation for declaring mounts, now that a profile field exists, and
produce the concrete deliverable the federated `flow`-side plan is waiting on: the exact `mounts:`
entry a Flow profile should declare for its plugin-marketplace-source mount.

## Requirements

- Rewrite `README.md`'s "Declaring additional mounts" section (currently starting around line 110),
  which today presents `~/.config/ai-sandbox/volume-maps` as the only option. Lead with the new
  profile field; keep `volume-maps` documented as the machine-local escape hatch for cases a
  shareable profile can't express.
- Reconcile `docs/ai-sandbox-profiles-spec.md` (updated by task 001) against what actually shipped
  in tasks 002-004, if implementation deviated from the original design in any way.
- **Report deliverable for hand-off to the `flow`-side plan**: state, verbatim, the exact `mounts:`
  entry a Flow-authored profile should declare to mount its plugin marketplace source into the
  container — replacing the `~/.config/ai-sandbox/volume-maps` manual-edit step the `flow`-side
  research assumed was necessary.

## Validation

- Documentation accurately reflects shipped behavior (cross-check against tasks 002-004's actual
  code, not just task 001's original design intent).
- The flow-side hand-off deliverable is stated explicitly and unambiguously in this task's
  completion report, not merely implied by the doc prose.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Task 001's spec update (`docs/ai-sandbox-profiles-spec.md`)
- `README.md`'s existing "Declaring additional mounts" section

## Status

**succeeded** — 2026-09-05.

Rewrote `README.md`'s "Declaring additional mounts" section (`## Plugin support` →
`### Declaring additional mounts`, now around line 146, not line 110 as this task doc's
Purpose-and-scope estimate had it — the section moved down as the profiles feature landed
earlier in the file). The section now leads with the profile `mounts:` field (linking to
`docs/ai-sandbox-profiles-spec.md#mounts-list-of-objects` for the full field reference,
inline on first mention, per the Markdown Design Standards), with a short annotated example
(identity mount, explicit `dst`/`read_only`) mirroring the spec's own annotated-example
style. `~/.config/ai-sandbox/volume-maps` is kept, demoted to the machine-local escape
hatch — for a mount a shareable profile can't or shouldn't express, or a local override —
with a forward pointer to the spec's four-source precedence section
(`#declared-mounts-and-mount-source-precedence`) explaining that `volume-maps` outranks a
colliding profile-declared mount.

**Reconciliation of `docs/ai-sandbox-profiles-spec.md` against tasks 002-005's shipped
code**: no deviation found, so no spec-doc edit was needed. Verified directly against
source, not just against the prior tasks' own report claims:

- `bin/profile-installer.js`: `MOUNT_LIST_FIELDS`, `RESERVED_MOUNT_PREFIXES` (exact five
  prefixes plus the two exact-match `${HOME}/.claude`/`${HOME}/.config` destinations),
  `expandHomeTokens()`, `isReservedMountDestination()` all match the spec's "Character
  restrictions", "Reserved and skipped destinations", and "`src` and `dst` resolution"
  sections verbatim.
- `src/volume-override.sh`: the four-source precedence order (`volume-maps` > profile
  `mounts:` > dot-dir > `file://` marketplace), `_vo_claim_mount()`'s first-claim-wins
  dedup, and the emission-loop comments all match the spec's "Precedence" and
  "Deduplication" sections, including the section's own citation of this exact spec
  section by name.
- `docker/docker-compose.yaml`: `ai.sandbox.mounts: "${AI_SANDBOX_MOUNTS:-}"` label present
  exactly as specified, alongside `ai.sandbox.add-host`.

**Flow-side hand-off deliverable** (the concrete artifact this task exists to produce for
the federated `flow`-side plan, which is blocked on this phase's `mounts:` field for its own
profile authoring): a Flow profile should declare

```yaml
mounts:
  - src: /Users/zane/.local/share/sdlcforge-flow-source
```

— read-write by default (no `read_only` key), identity destination (`dst` defaults to the
resolved `src`). This is the mechanism that replaces the `~/.config/ai-sandbox/volume-maps`
manual-edit step the flow-side research assumed was necessary, and it is required (not
merely convenient) because the existing `:ro` marketplace auto-mount cannot express it:
ai-sandbox's `11-flow-tools-provision` stage builds `flow-mcp` into that checkout at
container init, which needs the mount writable. Note this exact path already appears,
independently, as the "Emitted compose output" worked example in
`docs/ai-sandbox-profiles-spec.md` (added by task 001/003), corroborating that this is the
intended real-world use case the field was designed against, not a hypothetical.

Validation:

- Documentation accurately reflects shipped behavior — **passed**. Cross-checked against
  tasks 002-005's actual code (see reconciliation above), not just task 001's spec-doc
  claims.
- Flow-side hand-off deliverable stated explicitly and unambiguously in this report — see
  above (verbatim `mounts:` entry, defaults, and rationale).
- No code changes — **passed**. `git diff --stat` shows `README.md` only (plus this task
  document).

Affected files:

- `README.md`
- `plan/phase-07-profile-declared-mounts/006-document-declared-mounts.md`
