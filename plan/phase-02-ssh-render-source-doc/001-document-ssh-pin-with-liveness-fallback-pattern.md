# Document Ssh Pin-With-Liveness-Fallback Pattern

## Purpose and scope

Close follow-up `VsYC`'s remaining open item: `docs/architecture.md`'s
"Config persistence and restore" section, "Input vs. derived" subsection
(currently ~lines 1763-1768) states the general invariant that persisted
state is "never trusted across invocations" (only ever compared against,
never fed from) — but this invariant, as stated, does not account for
`select_ssh_render_source()`'s **pin-with-liveness-fallback** pattern
(`src/utils.sh`), which deliberately trusts the container's recorded
`ai.sandbox.ssh-auth-sock-host` label forward into this invocation's rendered
config for a **Running** or **live-Stopped** container. That is a real,
legitimate, deliberate third persistence pattern in this codebase — distinct
from the two patterns the section already documents — and the doc should say
so explicitly rather than leaving the general invariant statement reading as
though it has no exceptions.

This is a documentation-only task. It does not touch `src/` or `test/`, and
has no dependency on
`phase-01-fix-ssh-proxy-fallback-bug/001-fix-fix-ssh-proxy-label-regression.md`
— that task is an independent, parallel bug fix unrelated to this doc update.

`VsYC`'s companion item (the "SSH agent forwarding is decoupled from the host
path" section not describing the render-source table) is **already
resolved** — that section (`docs/architecture.md`, currently starting ~line
1422) was rewritten by the prior `start-restart-idempotency` plan's
`phase-04-doc-updates/001` task and already fully describes
`select_ssh_render_source()`'s per-state selection table. Do not duplicate
that content; link to it instead (see Requirements below).

**Important — do not rely on the prior plan's notes.** `VsYC`'s original text
says to link `plan/notes/resolved-design.md`'s "SSH render source selection
(phase 2)" table from the `start-restart-idempotency` plan. That plan's
worktree and branch no longer exist (confirmed during planning: the project
root's `plan/manifest.yaml` lists only the current plan, and no
`start-restart-idempotency` branch/worktree exists any more), so that notes
file is not reachable. Do not attempt to resurrect or reconstruct it.
Instead, describe the pattern directly from `select_ssh_render_source()`'s
actual current behavior in `src/utils.sh` (read the function and its
surrounding comments, `src/utils.sh:2366-2447`, and the already-updated "SSH
agent forwarding is decoupled from the host path" section of
`docs/architecture.md`, which already documents this function's behavior
faithfully) — and if you find any other reference to
`plan/notes/resolved-design.md` anywhere in `docs/architecture.md`, drop or
repoint it rather than leaving a dangling link to a file that no longer
exists in any active worktree.

## Requirements

1. In `docs/architecture.md`'s "Config persistence and restore" section, the
   "Input vs. derived" subsection (search for the exact text `**Input vs.
   derived.**`), add a new paragraph immediately after the existing one that
   explicitly names and describes the pin-with-liveness-fallback pattern as a
   deliberate, bounded exception to the general "never trusted across
   invocations" statement. The new paragraph must:
   - Name the pattern (e.g. "pin-with-liveness-fallback") and attribute it to
     `select_ssh_render_source()` (`src/utils.sh`).
   - State plainly that this is the one place in the codebase where a
     persisted value (the `ai.sandbox.ssh-auth-sock-host` label) is
     deliberately fed forward into a *rendered* value
     (`AI_SANDBOX_SSH_AUTH_SOCK_HOST`), rather than only ever being compared
     against a freshly-derived one — the exception to "never trusted across
     invocations" that the surrounding prose does not currently carve out.
   - Summarize *why* this is safe/deliberate rather than a violation of the
     invariant: the trust is bounded — it only applies to a Running container
     (unconditionally) or a Stopped container whose recorded socket is still
     live (`ssh_socket_is_live()`), it is scoped away entirely for
     `create`/`fix-ssh` (which always render the live socket), and a dead
     recorded value on a Stopped container falls back to live (or fails
     closed for `start`/`enter` with no live fallback either) rather than
     ever rendering a value known to be broken. This is what distinguishes it
     from a naive "trust the label" bug: the label is only trusted when a
     runtime liveness check corroborates it.
   - Distinguish it from the section's other two patterns by name/reference
     rather than re-explaining them: (a) the full round-trip pattern used for
     the eleven `ai.sandbox.config`-label inputs (`restore_saved_config()`,
     described just above in the same section) — pure inputs restored
     verbatim (with re-validation) when no config flags are supplied this
     run, never derived-then-fed-back; and (b) the env-var / label /
     `container_labels_match()` comparison pattern used for derived values
     like marketplaces, plugins, and `--allow-egress` (described in the
     "Matches" subsection below) — the persisted label there is only ever a
     *comparison operand* (to detect drift and prompt a recreate), never a
     source of the rendered value itself. The SSH render source is the only
     one of the three where the persisted value can become the rendered
     value directly.
   - Link to the "SSH agent forwarding is decoupled from the host path"
     section (`#ssh-agent-forwarding-is-decoupled-from-the-host-path`) for
     the full per-state selection table and mechanism detail, rather than
     restating that table here.

2. Search `docs/architecture.md` for any existing reference to
   `plan/notes/resolved-design.md` (e.g. `grep -n "resolved-design" docs/
   architecture.md`). If found, remove the reference or repoint it to the
   "SSH agent forwarding is decoupled from the host path" section instead
   (whichever reads more naturally in context) — do not leave a link to a
   file that no longer exists in any active worktree.

3. Keep the edit scoped to this one subsection (plus removing/repointing any
   stray `resolved-design.md` reference found under Requirement 2). Do not
   otherwise restructure "Config persistence and restore" or "SSH agent
   forwarding is decoupled from the host path" — both are correct and
   current as-is apart from this one gap.

4. Follow this repo's existing Markdown conventions for `docs/architecture.md`
   (prose style, cross-reference link format `[text](#anchor)`, inline code
   for identifiers) — match the surrounding section's voice rather than
   introducing a new style.

## Validation

- `grep -n "pin-with-liveness-fallback\|select_ssh_render_source" docs/
  architecture.md` shows the new paragraph in the "Input vs. derived"
  subsection, naming the pattern and the function.
- `grep -n "resolved-design.md" docs/architecture.md` returns no results (or,
  if any other unrelated reference to that file existed elsewhere in the doc
  for a different reason, confirm it was intentionally left and is not the
  one this task's follow-up refers to).
- The new paragraph correctly links to
  `#ssh-agent-forwarding-is-decoupled-from-the-host-path` and does not
  duplicate that section's per-state table.
- Manual read-through: the "Input vs. derived" subsection now reads
  correctly as "always recompute, except this one bounded case," not as an
  unqualified absolute that the SSH pattern silently contradicts.
- No files other than `docs/architecture.md` (and this task document's own
  required status update) are touched.
- In the task's completion report, note explicitly that follow-up `VsYC`
  should be removed via `followups_remove` once this task's branch merges —
  do not remove it from `plan/followups.yaml` as part of this task; that is
  the manager's job after merge.

## Status

**Outcome:** succeeded — 2026-09-28.

Added a new paragraph in `docs/architecture.md`'s "Config persistence and
restore" section, immediately after the "Input vs. derived" paragraph (now
~lines 1770-1801), naming and describing the **pin-with-liveness-fallback**
pattern implemented by `select_ssh_render_source()` (`src/utils.sh`). The
paragraph states plainly that this is the one place a persisted value
(`ai.sandbox.ssh-auth-sock-host`) is deliberately fed forward into a rendered
value (`AI_SANDBOX_SSH_AUTH_SOCK_HOST`), explains why the trust is bounded
(scoped away for `create`/`fix-ssh`; dead recorded values fall back to
live or fail closed for `start`/`enter`; the label is only trusted when a
runtime liveness check corroborates it), distinguishes it by name/reference
from the section's other two patterns (`restore_saved_config()`'s full
round-trip restore, and `container_labels_match()`'s comparison-only use of
persisted labels) without re-explaining either, and links to
[SSH agent forwarding is decoupled from the host
path](../../docs/architecture.md#ssh-agent-forwarding-is-decoupled-from-the-host-path)
for the full per-state selection table rather than duplicating it.

Searched `docs/architecture.md` for `resolved-design.md` references
(Requirement 2); none were found, so no removal/repoint was needed.

Validation: all checks in `## Validation` above passed. Only
`docs/architecture.md` (plus this task document's own Status update) was
touched.

**Manager follow-up:** follow-up `VsYC` should be removed via
`followups_remove` once this task's branch merges. This task does not modify
`plan/followups.yaml` itself, per the operating contract.

Affected file: `docs/architecture.md`.

## References

- Follow-up `VsYC` (`plan/followups.yaml`, project root) — the original
  report; note its bracketed context confirms item (1), the "SSH agent
  forwarding is decoupled from the host path" rewrite, is already resolved,
  and only item (2) (this task) remains open.
- `src/utils.sh:2366-2447` — `select_ssh_render_source()`, the function this
  paragraph documents.
- `docs/architecture.md`'s "SSH agent forwarding is decoupled from the host
  path" section (~line 1422) — already-current documentation of this
  function's per-state behavior; link to it, don't duplicate it.
- `docs/architecture.md`'s "Config persistence and restore" section
  (~line 1720) — the section this task edits; read the whole section (through
  the "Matches" subsection, ~line 1820-1887) for accurate context on the
  other two patterns being distinguished from.
