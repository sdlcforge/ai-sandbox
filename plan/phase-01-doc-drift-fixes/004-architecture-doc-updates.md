# Architecture Doc Updates

## Purpose and scope

Fix followup `3Q5E` (research group 12): document the signal-forwarding degradation for pre-hardening containers as an explicit, user-visible upgrade consequence. This task owns `docs/architecture.md` only. Pure documentation edit — no code or behavior changes.

This task also re-verifies (without necessarily editing) that four other followup groups' `docs/architecture.md`-side content is genuinely already present, per this planning pass's own findings (see `plan/overview.md`'s "Pre-task verification finding"). Do not skip this re-verification — it could be stale by the time you run, and group 6 in particular carries an explicit warning below.

**File-ownership note:** this task edits `docs/architecture.md` only. `README.md` is owned by a sibling task (`002-readme-link-chain-network.md`) running in this same phase. If your investigation concludes the group-12 note would read better in `README.md` (e.g. under "Current limitations and goals") instead of or in addition to `docs/architecture.md`, do not edit `README.md` yourself — note the recommendation in your final report instead, so it can be picked up as a follow-up.

## Requirements

### 1. Document the signal-forwarding degradation as a user-visible consequence (group 12, `3Q5E`)

Read the "In-container exec signal shim (`sandbox-exec-shim`)" and "Host-side exec signal forwarding" sections of `docs/architecture.md` in full — both already describe the *mechanism* in detail (the `ai.sandbox.exec-shim` image label, `AI_SANDBOX_EXEC_SHIM_LABEL_VALUE` in `src/utils.sh`, and the pre-shim degrade-to-direct-exec fallback with its one-time warning). Verify the current label value and fallback behavior directly against `src/utils.sh` and `docker/Dockerfile.base` before writing — do not restate this task document's own paraphrase without checking the source.

What's currently missing is an explicit framing of this as an **upgrade consequence**: when `ai-sandbox` itself is upgraded (a new release bumps the `ai.sandbox.exec-shim` image label value), any **already-running** container instance was built from the old image and therefore carries the old (or absent) label — so `user-exec`/`root-exec` against that already-running instance silently loses signal forwarding (a supervisor's `SIGTERM`, or an out-of-band `kill`, will no longer reach the in-container process) until that instance is rebuilt (`ai-sandbox <name> build` or an equivalent recreate). The existing warning-and-fallback behavior already covers this at the mechanism level; what's missing is calling it out plainly as something a user upgrading `ai-sandbox` should expect, not just an implementation detail of the fallback path.

Add a short paragraph or bullet making this explicit, in the most natural of the two existing sections (your judgment — the end of "Host-side exec signal forwarding"'s "A pre-shim container degrades to today's direct exec" bullet is one reasonable place, since it already covers the mechanics). Keep it concise: state the consequence (existing running instances lose signal forwarding after an `ai-sandbox` upgrade, until rebuilt), and point to the existing warning message and `ai-sandbox <name> build` as the remedy — do not re-explain the whole shim mechanism again, it's already there.

### 2. Re-verify already-documented groups (no edit expected)

For each of the following, re-read the named section(s) and confirm the content described is still present and accurate. If you find a genuine gap, fix it as part of this task; if it's already correct, make no edit for that item and note this in your final report.

- **Group 5 (`Inni`).** The "Mirror-mode Claude credentials" section's "The `ANTHROPIC_API_KEY` precedence gotcha" paragraph documents the precedence, and "Why the design works at all" documents the `EBUSY`/Claude Code 2.1.261 dependency.
- **Group 6 (`PMFk`) — verify carefully; this section may have been touched by other recently-landed work.** In "Config persistence and restore": (a) the config-record field enumeration should account for eleven total fields (ten CLI-flag inputs plus `claude_credentials`), not describe a stale ten-field total; (b) the `running_config_matches()` label list should include both `ai.sandbox.claude-credentials` and `ai.sandbox.mounts` among its derived labels. Run `git log --oneline -10 -- docs/architecture.md` first to check for very recent commits touching this section before concluding either way, per the manager's own note that a concurrently-dispatched doc-owning task may have already touched this exact section. Cross-check the actual field/label set against `src/index.sh` (where `AI_SANDBOX_CONFIG_B64` is assembled) and `src/utils.sh` (`running_config_matches()`) directly — do not trust either this task document's or the doc's own prose without checking source.
- **Group 7 (`cfdc`), architecture.md side only.** The Command flow section's step 10 dispatch-word enumeration and the `PER_INSTANCE_COMMANDS` prose include `up`. (The `src/help.sh` side of this followup is a separate task, `003-help-text-updates.md`, in this same phase — do not duplicate that edit here.)
- **Group 11 (`nOYH`).** The "Mirror-mode Claude credentials" section's "Teardown" subsection documents the leftover zero-length `0600` credentials file at `${HOME}/.claude/.credentials.json`.

## Validation

- `git diff --stat` shows exactly one file changed: `docs/architecture.md`.
- `grep -n -i "exec-shim\|signal forwarding" docs/architecture.md` shows the new upgrade-consequence text alongside the existing mechanism description.
- Re-read the four "re-verify" items above one more time after your edits (or non-edits) and confirm each is still true in the final file; for group 6 specifically, state in your final report what you found in `git log` and in `src/index.sh`/`src/utils.sh` and whether any edit was needed.
- No other file in the repository changed.

## References

- [`docs/architecture.md`'s "In-container exec signal shim"](../../docs/architecture.md#in-container-exec-signal-shim-sandbox-exec-shim) and ["Host-side exec signal forwarding"](../../docs/architecture.md#host-side-exec-signal-forwarding) — the existing mechanism description this task adds an upgrade-consequence note to.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Groups 5, 6, 7, 11, 12.
