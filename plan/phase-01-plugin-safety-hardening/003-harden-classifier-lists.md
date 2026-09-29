# Harden Classifier Allow/Deny And Capability Rules

## Purpose and scope

Resolves followup rmXZ items (1), (2), and (4) in the classifier in `src/plugin-safety.sh`. All changes are warning-suppression-only: they can turn `allowed`/`safe` into `unknown`, or a bare profile entry into `denied`. They never add a refusal path except through the existing denied-plus-live-writer rule. Standard implementation task.

Scope: `src/plugin-safety.sh` (allowlist comment, `_ps_is_allowed_plugin()`/`_ps_apply_lists()`/`_ps_plugin_row()`, `_ps_detect_capabilities()`, `_ps_resolve_profile_key()`) and `test/unit/plugin_safety_spec.sh`.

## Requirements

1. **rmXZ(1a), user decision (a).** `flow@sdlcforge` stays allowlisted on its key alone. Extend its rationale comment to say two things:
   - the `sdlcforge` marketplace is commonly recorded as a local `directory` source, which has no fixed identity to verify;
   - the entry only suppresses warnings.
2. **rmXZ(1b), `installPath` provenance.**
   - An allowlist entry is honoured only when one of these holds:
     - its recorded `installPath` has the shape `*/plugins/cache/<marketplace>/<name>/<one-segment>`, for the plugin's own key (the trailing slash is tolerated);
     - there is no `installPath` at all (not installed; classified by the lists only, as today).
   - A mismatch drops the entry to capability classification. Do not require the path to be under `$HOME/.claude`: real installs can live under other config roots, e.g. a Flow shadow-config directory.
   - Add a comment explaining why the followup's literal "under the marketplace `installLocation`" check cannot work: `installLocation` is `.../plugins/marketplaces/<mkt>`, while `installPath` is under `.../plugins/cache/`.
3. **rmXZ(2), unrecognised manifest keys.**
   - `_ps_detect_capabilities()` adds the capability marker `other`, placed last in the comma order `hooks,mcp,lsp,bin,other`, when `plugin.json` has any top-level key outside a known set.
   - Build the known set from the current Claude Code plugin-manifest reference. The starting set is `name`, `version`, `description`, `author`, `homepage`, `repository`, `license`, `keywords`, `commands`, `agents`, `skills`, `outputStyles`, `$schema`, `hooks`, `mcpServers`, and `lspServers`.
   - Leave any key whose runtime nature is unclear out of the known set, so it fails toward `unknown`.
   - Keep the known set in one clearly commented variable.
   - Update the `_ps_detect_capabilities()` header comment and the classifier output comment to list `other`.
4. **rmXZ(4), bare denylisted profile name.**
   - A bare `AI_SANDBOX_PLUGINS` entry that resolves to no installed key, but equals the name part of a `PLUGIN_SAFETY_DENYLIST` entry, resolves to that denylist key, and so classifies `denied`.
   - A bare entry that does resolve to an installed key keeps today's behaviour, including the existing example that expects `claude-mem|denied|-|-|profile` for a registered `claude-mem@thedotmack`.
   - Update the function's header comment.
5. **Unit examples (in `plugin_safety_spec.sh`).**
   - A verified official allowlist entry with a well-shaped `installPath` is `allowed`. The same entry with an `installPath` of the wrong shape is classified by capabilities.
   - `flow@sdlcforge` remains `allowed` with no `known_marketplaces.json` entry.
   - A plugin whose manifest has only known declarative keys is `safe`.
   - A plugin with an unknown top-level key is `unknown` with capabilities `other`.
   - A bare unregistered `claude-mem` profile entry is `denied`.
6. Existing examples keep passing. If an existing fixture's `installPath` fails the new shape check, fix the fixture (e.g. place it under `plugins/cache/<mkt>/<name>/<ver>`). Do not weaken the check. Call out any fixture edit in the report.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/plugin_safety_spec.sh` passes.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh` and `test/unit/plugin_safety_spec.sh` (plus fixture files under `test/fixtures/` if requirement 6 needed them).

## Metadata

architectural_impact: true

## Assumptions

- Tasks 001 and 002 have landed in the same file.
- The user chose option (a) in `plan/notes/allowlist-verification-decision.md`.

## References

- `plan/notes/planner-decisions.md`: rmXZ(1b), (2), and (4), and the user-answer section.
- `plan/notes/allowlist-verification-decision.md`: the answered question.
- `CLAUDE.md`, "Conventions": every list entry needs a rationale comment.

## Status

- Outcome: succeeded (2026-09-29).
- Validation: `make build` ok; `make lint` ok; `shellspec test/unit/plugin_safety_spec.sh` 90 examples, 0 failures; `make test.unit` 1084 examples, 0 failures; diff touches only `src/plugin-safety.sh` and `test/unit/plugin_safety_spec.sh`.
- Files: `src/plugin-safety.sh`, `test/unit/plugin_safety_spec.sh`.
- Fixture edit (requirement 6): the official-allowlist and `flow@sdlcforge` examples now use `plugins/cache/<mkt>/<name>/<ver>` installPaths. The shape check is not weakened. `SC2016` added to the spec's shellcheck disable header with a reason.
