# Update Architecture Docs

## Purpose and scope

Review the architecture docs, the spec, and the developer-facing docs, and update them so they reflect the changes this plan implemented:

- the `QUIET` default wiring and the `--quiet` stdout-leak fixes (phase 01)
- the reserved-mount-destination ancestor guard (phase 02)

Follow the `update-architecture-docs` task-procedure.

## Requirements

- **Implementation task docs that surfaced the implications** (paths relative to `plan_worktree_path`). They will be complete when this phase runs:
  - `plan/phase-01-quiet-wiring/001-fix-quiet-default-wiring.md`
  - `plan/phase-01-quiet-wiring/002-fix-quiet-stdout-leaks.md`
  - `plan/phase-02-mount-ancestor-guard/001-reject-reserved-ancestor-destinations.md`

  Phase 02's task changes spec-defined behavior: the reserved-destination validation rule in `docs/ai-sandbox-profiles-spec.md`. That task already updates the spec's "Reserved and skipped destinations" section itself. Here, confirm that the update is complete and consistent with every other place the rule is summarized.
- **Files to review:**
  - `docs/ai-sandbox-profiles-spec.md`, found via the `docs/*-spec.md` glob. Check the "Reserved and skipped destinations" section, the Decision index table, and any other summary of the reserved list.
  - `docs/architecture.md`. Check the declared-mount precedence summary around line 185, and anything describing `QUIET`, `--quiet`, or `parse_options` Phase 5, in the "Command flow" section around lines 49-75.
  - `CLAUDE.md`, "Conventions". The line "`status` defaults to verbose (`QUIET=0`)..." still uses the pre-restructure verb name `status`; the verb is now `detail`. Make sure it accurately describes the now-working Phase 5 default.
  - `README.md`, where `--quiet`/`-q` is described around line 93. Check that it matches the effective behavior.
- **role_doc:** `plugins/flow/roles/architect-backend.md`
- **Procedure:** follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- Each file listed above was read and reviewed against the completed task docs. The task Status records, per file, whether it was already correct or which sections were edited.
- `docs/ai-sandbox-profiles-spec.md` states the strict-ancestor rejection rule consistently everywhere it summarizes reserved destinations.
- `CLAUDE.md`'s QUIET convention line names `detail` rather than `status`, and matches the implemented default.
- No doc edit contradicts the landed code: spot-check against `src/options.sh` Phase 5 and `bin/profile-installer.js`'s reserved-destination functions.

## Status

**Outcome:** succeeded. 2026-09-25.

Followed the `update-architecture-docs` procedure: read `plan/overview.md` and all three completed task docs (`phase-01-quiet-wiring/001-fix-quiet-default-wiring.md`, `phase-01-quiet-wiring/002-fix-quiet-stdout-leaks.md`, `phase-02-mount-ancestor-guard/001-reject-reserved-ancestor-destinations.md`, all `Outcome: succeeded`), then read all four target docs in full before editing.

**Per-file findings:**

- **`docs/ai-sandbox-profiles-spec.md`** — already correct, no edit needed. Its "Reserved and skipped destinations" section already states the strict-ancestor rule (added by phase-02 task 001 itself): the dedicated ancestor paragraph, the alias-resolution paragraph (both updated to cover "or is a strict ancestor of one"), the `RESERVED_MOUNT_PREFIXES` comment block in `bin/profile-installer.js` (cross-checked directly), and the exit-code/error summary (`docs/ai-sandbox-profiles-spec.md:715`, "a `mounts` `dst` that is relative or reserved") are all mutually consistent — the ancestor rejection is a species of the same "reserved destination" error family, and the summary line's generic wording already covers it. Checked the Decision index table specifically per the task's instruction: it has no dedicated row for the base reserved-destination rejection rule either (confirmed via `git log`/`git show` back to the phase-07 task that first introduced that rule, `584c2fe`/`1bb498d`) — the table itemizes `mounts`-field *design* decisions, not the pre-existing/derived reserved-list content, so the ancestor addition following that same non-itemized pattern is consistent, not an omission this task should correct.
- **`docs/architecture.md`** — already correct, no edit needed. The "declared-mount precedence summary" (the "Plugin mount generation" section, ~line 155-190) describes precedence among the four mount sources, which neither phase 01 nor phase 02 touched (e2zY changed *validation rejection*, not precedence), and it already cross-references the spec's "Reserved and skipped destinations" section by name for the reserved/ancestor rules rather than restating them. The "Command flow" section (~lines 49-75) lists `QUIET` only as one of the flag globals `parse_options()` populates; it makes no claim about the default value itself, so vDYY's fix introduced no contradiction here. Grepped the whole file for `QUIET`/`quiet`/`reserved` to confirm no other stale mention exists.
- **`CLAUDE.md`, "Conventions"** — **edited.** Changed "`status` defaults to verbose (`QUIET=0`) but goes silent under `--json` or `--test-check`." to "`detail` defaults to verbose (`QUIET=0`) but goes silent under `--json` or `--test-check`." — the pre-restructure verb name `status` is now `detail` (confirmed current verb name via `src/options.sh`), and the claim itself is now true rather than aspirational: `src/options.sh:101`'s header comment and Phase 5 (`src/options.sh:948-955`) confirm `detail` without `--json`/`--test-check` yields `QUIET=0`, per phase-01 task 001's landed fix. Grepped for other `status`/verbose-default mentions in `CLAUDE.md`/`README.md`/`docs/*.md`; the only other `status` hits found (`docs/architecture.md:1045,1069`, `README.md:317`) refer to the unrelated in-container `sandbox-volumes status`/`diff`/`sync` subcommand, not this CLI's `detail` verb — left untouched, out of scope.
- **`README.md`** — already correct, no edit needed. The `--quiet`/`-q` description at line 93 ("suppress informational output") already matches the effective, now-fully-working behavior after phase 01's fixes (the wiring fix and the stdout-leak fixes); nothing in that line made a claim the phase-01 work contradicted.

**Spot-checks against landed code** (Validation's last bullet): `src/options.sh:101` (header comment) and `:948-955` (Phase 5) directly read and confirmed to match `CLAUDE.md`'s corrected line. `bin/profile-installer.js:111-125` (the `RESERVED_MOUNT_PREFIXES`/`homeReservedExactDestinations` comment block) directly read and confirmed to match the spec's "Reserved and skipped destinations" section.

**Files edited:** `CLAUDE.md` (one line). No other file in `arch_files` required a change.

**Assumptions applied:** none beyond the task doc's own text — no ambiguity encountered.

**Flagged for manager:** none. No structural gaps, no cross-file contradictions, no stale passage requiring information the completed task docs didn't provide.
