# Update Architecture Docs

## Purpose and scope

Update the architecture, spec, and contributor docs so they reflect the CLI changes landed in Phase 01 (CLI sanity): the exit-code contract, the narrowed host-process matcher, the new global flags, `kill-local-ai`'s confirmation, the wider plugin-conflict preflight gate, the notice output level, instance-scoped `clean`, and the prerequisites preflight. Follow the `update-architecture-docs` task procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **Implementation tasks that raised architectural implications.** They change the public CLI surface and spec-described behavior. Paths are relative to the plan worktree:
  - `plan/phase-01-cli-sanity/001-define-exit-code-contract.md`
  - `plan/phase-01-cli-sanity/002-narrow-host-ai-process-matcher.md`
  - `plan/phase-01-cli-sanity/003-add-version-flag.md`
  - `plan/phase-01-cli-sanity/004-make-kill-local-ai-safe.md`
  - `plan/phase-01-cli-sanity/005-run-plugin-preflight-on-create-and-fix-ssh.md`
  - `plan/phase-01-cli-sanity/006-add-verbose-flag-and-build-notice.md`
  - `plan/phase-01-cli-sanity/007-scope-clean-to-instance.md`
  - `plan/phase-01-cli-sanity/008-add-prerequisites-preflight.md`
  - `plan/phase-01-cli-sanity/009-reconcile-readme-and-help.md`
- **Files to review**, updating them where they are now inaccurate:
  - `docs/architecture.md`. Known targets:
    - "Command flow": step 1's list of Phase 1 prescan flags gains `--version` and `-v/--verbose`. Step 2's short-circuits gain `--version` and the prerequisites check. Step 3's docker preflight exit code changes. Step 5's plugin-conflict gate now covers `create` and `fix-ssh` and has the staged-HOME skip.
    - "Concurrency invariant (why plugin detection is strict about matching)": the new program-identity matching rules replace the `(^|/)(name)( |$|/)` description.
    - "Per-variant image tagging": `clean` now removes only the instance's image, and `clean --all` removes every image.
    - "Status as both human and machine interface": check whether anything there changed.
  - `docs/ai-sandbox-profiles-spec.md`. Check for any statement about `clean`, exit codes, QUIET, or the preflight verbs. It is the only file matching `docs/*-spec.md`.
  - `CLAUDE.md`. Update the conventions bullets on `qecho`/`QUIET` (add the notice level and `-v`) and on plugin-name matching. Task 002 may already have updated the plugin-matching bullet; verify it.
- **Role doc.** `role_doc: plugins/flow/roles/architect-backend.md`. The implications concern CLI and component behavior.
- **Procedure.** `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.
- Don't add plan paths or followup IDs to user-facing docs.

## Validation

- Each of `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and `CLAUDE.md` was reviewed against the nine task documents listed above, and the task report records either an edit or "no change needed" for each.
- `grep -n 'start` / `enter` / `up`' docs/architecture.md` no longer describes the plugin-conflict preflight as limited to those three verbs.
- `grep -n '(^|/)(name)( |$|/)' docs/architecture.md` returns nothing, or appears only in explicitly historical context.
- Relative links in the edited files still resolve.
- `git diff --name-only -- . ':!plan'` lists only documentation files.
