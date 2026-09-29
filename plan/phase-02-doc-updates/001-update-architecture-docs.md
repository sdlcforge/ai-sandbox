# Update Architecture Docs

## Purpose and scope

Update the architecture and spec docs to reflect the plugin-safety preflight hardening shipped in phase 01: live-writer matching, scan completeness, classifier rules, bound acknowledgements, the `--allow-plugin` notice, and the `--force` rejection. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **Implementation task docs that surfaced architectural implications:**
  - `plan/phase-01-plugin-safety-hardening/001-widen-denied-writer-matching.md`: denied-plugin live-writer roots widened, and ancestor-claude intent.
  - `plan/phase-01-plugin-safety-hardening/002-close-scan-fail-open-gaps.md`: scan-incomplete warning and project-settings resolution.
  - `plan/phase-01-plugin-safety-hardening/003-harden-classifier-lists.md`: allowlist `installPath` provenance, the `other` capability, and bare denylisted profile names.
  - `plan/phase-01-plugin-safety-hardening/004-bind-acknowledgements.md`: bound acknowledgement format and matching, write-failure handling, and absolute-only `XDG_CONFIG_HOME`.
  - Also read `005-notice-ignored-allow-plugin.md` and `006-reject-removed-force-token.md` in the same directory. They are smaller user-visible changes that the architecture text may mention.
- **Files to review:**
  - `docs/architecture.md`, "Concurrency invariant (why plugin detection is strict about matching)". Check the *Sources*, *Classes*, and *Lists* bullets; the live-writer definition; the *Acknowledgements* paragraph; and "Why process matching is still strict".
  - `docs/ai-sandbox-profiles-spec.md`: the plugins note near the `AI_SANDBOX_PLUGINS` scan description, which covers bare names that equal a denylisted name.
  - `docs/next-steps.md`: the preflight description near its top.
- Describe the merged code (`src/plugin-safety.sh`, `src/index.sh`, `src/options.sh`), not the plan notes.
- role_doc: `plugins/flow/roles/architect-backend.md`
- Procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`

## Validation

- Each named file was reviewed. The task report lists, per file, what changed or why nothing needed to.
- `grep -n "plugin_worker_matches\|allowed-plugins\|XDG_CONFIG_HOME" docs/architecture.md` shows descriptions consistent with the merged code: widened roots, bound acknowledgements, and absolute-only XDG.
- `grep -n -- "--force" docs/*.md` shows no mention of `--force` as a usable flag. `--force-recreate` mentions are fine.
- `git diff --stat -- . ':!plan'` touches only files under `docs/`.

## Status

- Outcome: succeeded (2026-09-29).
- Validation: grep checks show widened roots, bound acknowledgements and absolute-only XDG in `docs/architecture.md`; the only `--force` mentions describe its removal (usage error); the diff outside `plan/` touches only `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md`.
- Files: `docs/architecture.md` (startup step 5, option-grammar removed-flag note, Sources, Classes, live-writer definition, Acknowledgements, new scan-incomplete/mktemp and known-limitation paragraphs, "Why process matching is still strict"); `docs/ai-sandbox-profiles-spec.md` (plugins note). `docs/next-steps.md` reviewed, no change needed (its preflight description is still accurate).
