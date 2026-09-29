# Plugin Safety Hardening

## Purpose and scope

Phase summary for phase 01 of the plugin-safety-followups plan. Both user decisions are answered. The task breakdown is in `plan/overview.md` and `plan/phase-01-plugin-safety-hardening/`.

## Goals

Close the correctness, security-hardening, UX, and efficiency followups on the capability-based plugin safety preflight (eOJk, rmXZ, mp7a, jVMS, lsji) in one phase. The same module owns all of them, and the pieces are small, so a single phase with tasks sequenced on `src/plugin-safety.sh` avoids same-file merge conflicts. Correctness and security fixes come first. The behaviour-preserving jq reduction comes last, so it optimises the final code.

## Inputs

- Current `src/plugin-safety.sh`, `src/plugin-conflicts.sh`, `src/options.sh`, and `src/index.sh` on the working branch.
- Existing specs: `test/unit/plugin_safety_spec.sh`, `test/unit/plugin_preflight_spec.sh`, and `test/unit/ai_sandbox_spec.sh`.
- `plan/notes/claude-mem-worker-location.md`: empirical worker paths.
- `plan/notes/planner-decisions.md`: the decided behaviour for every item.
- User answers recorded in `plan/notes/allowlist-verification-decision.md` and `plan/notes/ack-scoping-decision.md`.

## Outputs

- `plugin_worker_matches()` widened to marketplace-checkout and data-dir worker roots, with an optional marketplace argument.
- A scan-incomplete warning for unparseable settings, and project/local settings resolution aligned with Claude Code.
- Hardened classifier rules: allowlist provenance, unrecognised manifest keys, bare denylisted profile names.
- A hardened acknowledgement store: write-failure handling, absolute-only `XDG_CONFIG_HOME`, and the user-chosen scoping.
- A notice when `--allow-plugin` is not recorded.
- A usage error for the removed `--force` in ai-sandbox's own option space.
- Fewer jq spawns in the preflight, with timings recorded.
- Unit examples pinning each behaviour, and updated `README.md` and `CLAUDE.md`.
