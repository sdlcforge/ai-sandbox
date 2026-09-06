# Document Config Overlay Ownership

## Purpose and scope

Correct the record in the two user-facing documents that describe the `~/.config` copy-on-write
overlay's mechanics and will be wrong once tasks 001 and 002 land, and state the known limitations
this phase deliberately does not fix so they are not later read as its bugs.

Files in scope:

- **`README.md`** — the "Config isolation" section (line ~140), its "Inspecting and syncing overlay
  volumes: `sandbox-volumes`" subsection (line ~165), and the "Playground isolation" section
  (line ~217).
- **`docs/architecture.md`** — `### ~/.config is copy-on-write by default` (line ~579), its
  `#### sandbox-volumes: inspecting and syncing overlay state` subsection (line ~614), and
  `### ~/playground is copy-on-write when --static-playground is set` (line ~648).

Out of scope: `docs/ai-sandbox-profiles-spec.md`, any section not listed above, and phase 10's
system-level reconciliation across all of phases 5–9 (which runs later and separately).

There is no standard skill for this task; follow [Procedure](#procedure).

## Requirements

### Describe the mechanism as shipped, from the merged code

Read the **merged** `docker/rootfs/etc/cont-init.d/02-overlay-config` and
`docker/rootfs/usr/local/bin/sandbox-volumes`, not this plan's phase summary. Where the shipped
behavior differs from what was planned, the shipped behavior is authoritative and the divergence
should be noted in the task report.

The mechanics to describe: a per-mount `metacopy=on` option on the overlay mount, a boot-time
`chown -Rh "${HOST_USER}:${HOST_USER}"` pass through the mounted overlay, a retry-without-`metacopy`
fallback, and non-fatal handling of a partial-failure `chown` exit.

### Do not restate a causal explanation that has been wrong three times

Two published explanations of this behavior are disproved and must not be reintroduced anywhere:
"Docker Desktop's virtiofs presents a `:ro` bind's contents as `root:root`", and "virtiofs presents
every bind file as owned by the uid the container was created with (`Config.User`)". Neither `:ro`
nor `Config.User` is the discriminator.

If the docs state a cause at all, state only what
[the verification note](../notes/overlay-ownership-fix-verification.md) establishes: Docker Desktop's
virtiofs presents a host-owned file as owned by the uid/gid of **the process making the request**,
and overlayfs resolves its lower layer under the credentials of the process that *mounted* the
overlay (`ovl_override_creds()`) — which for this overlay is root. Prefer a behavioral statement plus
a one-line mechanism note over a long derivation; the derivation belongs in the plan notes, and a
short claim is a smaller thing to be wrong about a fourth time.

### State why `metacopy=on` is load-bearing

Without it, the same `chown` copies file **data** up (164 MB measured for a 162 MB `~/.config`) into
the RAM-backed tmpfs upper, and converts `~/.config` from a read-through overlay into a frozen
boot-time snapshot. README's existing claim — *"Reads pass through to the host for files the
container hasn't touched, so host edits during a session are still visible for untouched files"* —
must survive this edit and must remain true. Explain that the retry-without-`metacopy` fallback
therefore **skips** the ownership pass rather than performing it: degrading to the previous,
unfixed ownership behavior is deliberate, because chowning a full-copy-up overlay would be worse
than doing nothing.

### State the cost

~1.6–1.9 s at container boot over a 162 MB / 6,248-file `~/.config`, with a zero-byte overlay upper.
A user noticing a slightly slower boot should find the explanation here.

### Document three behaviors as known limitations, not bugs

All three are real, all three will look like this change's bugs if left unstated:

- **A host file created *after* the boot pass reads back as `uid=0`** and is unreadable at `0600`
  until the next pass. Name both remedies: recreating the container, and — if task 002 shipped it —
  `sandbox-volumes reown`.
- **A host-side *atomic rename-replace* write makes the file vanish inside the container**
  (`No such file or directory`) rather than reading through. State explicitly that this reproduces
  with **no `chown` and no `metacopy` at all** on today's shipping configuration, so it is a
  pre-existing consequence of overlayfs's "the lower layer must not change underneath the mount"
  contract and is not introduced by this change. This is the one most likely to be misfiled as a
  regression, so the "pre-existing" clause is load-bearing.
- **One line on the attribute-cache window**: an inode a root process resolved moments earlier can
  read back as `uid=0` for the duration of the guest virtiofs attribute-cache window.

### Document the `reown` verb

If task 002 shipped it (check the merged tree rather than assuming), add it to README's
`sandbox-volumes` command list and to `docs/architecture.md`'s `#### sandbox-volumes` subsection,
covering: what it is for (the after-boot residual case above), that it takes an optional path, that
it requires `sudo` internally, and that it **refuses on an overlay not mounted `metacopy=on`** — with
the one-sentence reason (chowning a non-metacopy overlay copies data up and freezes read-through),
which is also why it does not apply to the `--static-playground` overlay.

If task 002 halted and the verb does not exist, document the limitation and the container-recreate
remedy only, and note the omission in the task report.

### State that `--static-playground` remains unfixed, citing followup `XZgW`

In **both** README's "Playground isolation" section and `docs/architecture.md`'s
`### ~/playground is copy-on-write when --static-playground is set` section: the same ownership
defect remains **unfixed** for that overlay, tracked as `ai-sandbox` followup **`XZgW`**. Give the
reason in one sentence — measured ~11 min cold / ~3.5 min warm over a 25 GB / 2.1 M-file tree,
1.3 GB of overlay metadata, and tens of thousands of `EIO`/`ESTALE` failures against a live tree,
which is disqualifying for an unconditional boot-time pass under `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`.
Cite the followup; do not re-derive the numbers, re-measure, or re-litigate the exclusion.

### State the `~/.claude` and default-`~/playground` non-issue

New information, and the absence of which sent two investigations down the wrong path: `~/.claude`
and the **default** (non-`--static-playground`) `~/playground` bind need no fix — a `0600` host file
reached through either already presents the host uid to the host user's own process and is readable,
so an owning-uid check already passes there today. Put this where a reader asking "is my `0600` file
readable inside the sandbox?" will actually find it, i.e. in README's config-isolation section
rather than only in the architecture doc.

## Validation

- Every mechanical statement matches the merged
  `docker/rootfs/etc/cont-init.d/02-overlay-config` and
  `docker/rootfs/usr/local/bin/sandbox-volumes`, checked line by line rather than from the plan.
- `grep -n 'metacopy' README.md docs/architecture.md` — both files mention it, and neither describes
  a plain `chown -R`, a bare `-R` without `-h`, or a numeric `uid:gid` form.
- `grep -n 'XZgW' README.md docs/architecture.md` — the playground section of each cites the
  followup.
- `grep -n 'root:root\|Config.User' README.md docs/architecture.md` — every hit reviewed; no
  surviving text attributes the ownership behavior to `:ro` bind mounts or to the container's
  configured user.
- README's read-through sentence is still present and still accurate.
- `grep -rn '#config-isolation\|#playground-isolation\|#inspecting-and-syncing-overlay-volumes\|#sandbox-volumes' README.md docs/`
  — existing heading anchors are cross-referenced from other sections; if a heading is renamed, every
  inbound link is repointed in the same change. Preferably do not rename them.
- Markdown conforms to [`markdown/markdown-design-standards.md`](flow-mcp:d/J2) and
  [`markdown/markdown-style-standards.md`](flow-mcp:d/ZM): sentence-case section titles, no
  frontmatter added, language tags on fenced code blocks, repo-relative internal links.
- `make lint` passes (a docs-only change should not affect it, but confirm).
- Record in the task report which of the listed sections were updated and which were read and
  explicitly confirmed still accurate — phase 10 consumes that list.

## Assumptions

- Tasks 001 and 002 have merged; task 003's coverage may or may not have. Documentation follows the
  shipped code, not the other tasks' documents.
- Phase 10 will reconcile these documents again at the system level across phases 5–9. That is not a
  reason to under-document here: phase 10 explicitly expects each phase to own its own README and
  section-level edits and reconciles what those edits left inconsistent with each other.

## Procedure

1. Read the merged `02-overlay-config` and `sandbox-volumes` first, and the phase summary second.
2. Update `README.md`'s config-isolation section and its `sandbox-volumes` subsection.
3. Update `README.md`'s playground-isolation section with the unfixed-defect statement and `XZgW`.
4. Update `docs/architecture.md`'s `~/.config` section, its `sandbox-volumes` subsection, and its
   `~/playground` section.
5. Run the validation greps and the anchor check.

## Checkpoint hints

- After the `README.md` config-isolation and `sandbox-volumes` edits.
- After the `README.md` playground-isolation edit.
- After the `docs/architecture.md` edits.

## References

- [`plan/phases/config-overlay-ownership.md`](../phases/config-overlay-ownership.md) — the phase
  summary; its "Correct the record" and "Document two known behaviors as non-regressions" goals are
  this task's brief.
- [`plan/notes/overlay-ownership-fix-verification.md`](../notes/overlay-ownership-fix-verification.md)
  — the authoritative mechanism and every measurement cited above. The documentation's explanation
  must agree with this note, not with the two superseded ones.
- [`plan/notes/config-overlay-uid-root-cause.md`](../notes/config-overlay-uid-root-cause.md) —
  **superseded on cause**. Do not source any causal claim from it.
- [`plan/notes/overlay-fix-scope-decision.md`](../notes/overlay-fix-scope-decision.md) — the
  `--static-playground` exclusion.
- `plan/phase-09-config-overlay-ownership/001-metacopy-overlay-ownership.md` and
  `plan/phase-09-config-overlay-ownership/002-sandbox-volumes-reown-verb.md` — the behavior being
  documented.
- `plan/phase-10-doc-updates/001-update-architecture-docs.md` — the later, system-level pass; its
  phase-9 row names the same sections, so keeping this task's edits precise reduces its work.

## Status

Implementation outcome: **succeeded** (2026-09-05).

Read the merged `docker/rootfs/etc/cont-init.d/02-overlay-config` and
`docker/rootfs/usr/local/bin/sandbox-volumes` directly (not the plan) before writing, plus tasks
001–003's own `## Status` sections and the referenced notes. No divergence found between the shipped
code and what tasks 001/002 documented as shipped — the `metacopy=on` mount ladder, the boot-time
`chown -Rh "${HOST_USER}:${HOST_USER}"` pass, the retry-without-`metacopy` fallback with no chown on
that arm, the non-fatal chown-exit handling, and the `reown` verb (with its `metacopy=on` gate,
pre-`sudo` owner computation, and partial-failure tolerance) all match the merged source exactly as
described in tasks 001/002.

Sections updated:

- `README.md` — "Config isolation" (mechanics, causal one-liner, the `~/.claude`/default-`~/playground`
  non-issue statement, and a "Known limitations" list covering all four behaviors below); "Inspecting
  and syncing overlay volumes: `sandbox-volumes`" (added `reown` to the command list and a descriptive
  paragraph); "Playground isolation" (added the unfixed-defect statement citing followup `XZgW`).
- `docs/architecture.md` — `### ~/.config is copy-on-write by default` (full mechanism: metacopy
  option, ownership pass, retry/fallback asymmetry, non-fatal exit handling, the causal explanation,
  and the "Known limitations" list); `#### sandbox-volumes: inspecting and syncing overlay state`
  (added a `reown` mechanism paragraph); `### ~/playground is copy-on-write when --static-playground is
  set` (added the unfixed-defect statement citing followup `XZgW`).

Sections read and explicitly confirmed still accurate, no edit needed: none in scope — every section
this task's "Files in scope" list named received at least one addition, since none of them previously
described `metacopy=on`, the ownership pass, or the `reown` verb.

Divergence from the plan's phase summary: none found. The shipped `02-overlay-config` and
`sandbox-volumes` match tasks 001/002's own `## Requirements`/`## Procedure` verbatim (confirmed by
diffing the live file against task 001's reference-shape code block and by reading task 002's
`cmd_reown()`/`_overlay_is_metacopy()` addition against its own requirements).

The fourth known limitation this task was asked to close out — the boot-chown stale cached
overlay-side stat *size* surviving a later host-side in-place edit, which can read as spurious
`sandbox-volumes status`/`diff -qr` drift — was flagged by both task 002's and task 003's own `##
Status` sections as left for this task to document. It is now documented, in both files, immediately
alongside the pre-existing atomic-rename-replace caveat (same "lower must not change underneath the
mount" family), explicitly framed as a variant of that caveat and not a bug.

Validation summary:

- Every mechanical statement was checked line-by-line against the merged `02-overlay-config` and
  `sandbox-volumes` (read in full above) rather than sourced from the plan or from tasks 001–003's
  prose.
- `grep -n 'metacopy' README.md docs/architecture.md` — both files mention it repeatedly; reviewed
  every `chown` mention by hand and confirmed none describes a plain `chown -R`, a bare `-R` without
  `-h`, or a numeric uid:gid form (one generic-sounding `chown -R` reference was tightened to
  `chown -Rh` during self-review to remove any ambiguity, even though it was describing generic
  recursive-chown exit-status semantics, not this project's actual invocation).
- `grep -n 'XZgW' README.md docs/architecture.md` — the playground section of each cites the followup
  (README's "Playground isolation" and architecture.md's `### ~/playground …` section).
- `grep -n 'root:root\|Config.User' README.md docs/architecture.md` — zero hits in both files; no
  surviving text attributes the ownership behavior to `:ro` binds or `Config.User`.
- README's read-through sentence ("Reads pass through to the host for files the container hasn't
  touched…") is present, unchanged, and still accurate in both its original location and the new
  "Playground isolation" occurrence; also added as a new bullet to `docs/architecture.md`'s `~/.config`
  section, which previously lacked it.
- `grep -rn '#config-isolation|#playground-isolation|#inspecting-and-syncing-overlay-volumes|#sandbox-volumes' README.md docs/`
  — all pre-existing anchors remain cross-referenced; every new cross-reference added by this task
  targets one of these same anchors (or the existing `#sandbox-volumes-inspecting-and-syncing-overlay-state`
  anchor in `docs/architecture.md`); no heading was renamed.
- Markdown style: sentence-case section titles preserved (no new headings added — new material uses
  bold lead-ins matching the existing style, e.g. `docs/architecture.md`'s pre-existing
  "**Base-mount override…**"/"**Registry idempotency.**" pattern); no frontmatter added; no new fenced
  code blocks introduced (existing ```sh blocks gained lines only); all new internal links are
  repo-relative anchors/paths (`#anchor` or `../README.md#anchor`), consistent with the existing
  convention confirmed via `grep`.
- `make lint`: passed (shellcheck clean; docs-only change, confirmed not to affect it).
- `git diff --stat`: exactly the two in-scope files changed (`README.md`, `docs/architecture.md`; 76
  and 96 lines added respectively, 2 lines net removed/replaced), no other file touched.

Assumptions applied: both of this task's stated assumptions held — tasks 001 and 002 are merged in
this worktree, and task 003's coverage is also present (confirmed via `git log`/file presence), though
its presence or absence would not have changed this task's approach, which follows the shipped code
rather than any other task's document.

Affected source files:

- `README.md`
- `docs/architecture.md`
