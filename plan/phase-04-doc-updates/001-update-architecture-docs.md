# Update Architecture Docs

## Purpose and scope

This task updates the architecture and spec documents to match the behaviour this plan changed: SSH socket pinning for existing instances, the Compose config-hash plus image-ID drift predicate, and the consent gate that now covers stopped as well as running instances. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **role_doc:** `plugins/flow/roles/architect-backend.md`
- **Implementation task documents that surfaced the architectural implications** (paths relative to the plan worktree; all will be complete when this phase runs):
  - `plan/phase-02-ssh-socket-pinning/001-pin-ssh-bind-source.md`
  - `plan/phase-03-compose-hash-drift-detection/001-compose-hash-drift-predicate.md`
  - `plan/phase-03-compose-hash-drift-detection/002-gate-start-enter-on-drift.md`
  - Also read their task reports and the landed diff. The authoritative behaviour summary is [resolved design](../notes/resolved-design.md).
- **Files to review:**
  - `docs/architecture.md`:
    - "SSH agent forwarding is decoupled from the host path": describe the render-source variable, pinning for existing instances, the liveness check, the dead-recorded-socket handling for stopped instances, recreate adopting the live socket, and that the stale-socket warning now genuinely fires on `start`/`enter`.
    - "Config persistence and restore" (around lines 1733-1838, subsections "Matches (running_config_matches, src/utils.sh)", "Host-detected labels close a config-persistence gap", "Why restore and matches don't read the same labels"): the `running_config_matches()` dimension enumeration and its "explicit invocation always wins" prose. `running_config_matches()` no longer has any production caller (phase-03/002) — it is now a thin running-only wrapper kept only for its own unit coverage. Name `container_labels_match()` (the extracted 17-field label comparison, used for both running and stopped containers) and `container_config_drifted()` (the general config-hash + image-ID predicate) as the mechanism actually feeding `start_consent_gate()` (src/utils.sh, wired in from `src/index.sh`'s start/enter arm). Describe the stopped-instance consent gate and its decline branches, and the one-time prompt per instance after a Compose upgrade changes the hash algorithm. [phase-3 gate finding correctness-003]
    - "Closing the restart gap" (around lines 335-338): also names `running_config_matches()` as still live ("the same `is_container_running()`/`running_config_matches()` checks used elsewhere ... for idempotency"). Update the parenthetical to name `container_config_drifted()`/`start_consent_gate()` as the current mechanism. [phase-3 gate finding architecture-002]
    - "Binding the marker to this boot" (around line 385): it names `volume-maps`, plugin dot-dir and same-tag rebuild as undetected recreate triggers. Correct it, and describe the handshake reset's new guard — this is a `security-001`-tagged rationale, so state plainly that `container_config_drifted()` now closes this specific gap (defense-in-depth framing only for the remaining in-container-root mtime-forgery residual). [phase-3 gate finding correctness-001 / architecture-001]
    - "Docker access: proxy, not socket or DinD" section: `is_docker_proxy_label_true()` is documented there only in its original role (the label-restore durability fallback via `should_force_proxy_label_fallback()`). Phase-03/004 added a second, independent caller inside `start_consent_gate()`, which reads the same label to detect a stopped-decline that would drop a sidecar-bearing capability, and aborts rather than silently tearing the sidecar down via `--no-recreate --remove-orphans`. Add a cross-reference or short paragraph noting this second consumer. [phase-3 gate finding architecture-004]
    - The exec-shim-label section (around lines 1253-1260): states the exec-shim-label-value label "is deliberately inert to `running_config_matches()` ... so upgrading the image never forces an unwanted recreate prompt on a running container." This is no longer accurate on its own: `container_config_drifted()` (phase-03/001) independently compares the container's `.Image` against the post-`ensure_image` image ID, so a same-tag rebuild (e.g. one that only bumps this label's value) now does surface a recreate/consent prompt. Correct the sentence to state that the label's exclusion from `container_labels_match()`'s field list only means it never independently *adds* a prompt beyond what an image-ID/config-hash change already triggers — image upgrades are not prompt-free. [phase-3 gate finding correctness-002]
    - "Plugin mount generation" (around line 155) and any other statement that host-derived mount drift is "outside container identity".
  - `docs/ai-sandbox-profiles-spec.md` (the spec found by the `docs/*-spec.md` glob):
    - "Declared mounts and mount-source precedence" (around line 583: "remains outside container identity") and the "Why a file, not a label" / "Why write-after-success" paragraphs (around lines 624 and 626), which reason from host-derived drift not recreating. Correct them for the new drift predicate and for the declined-start branch skipping the mounts-state write.
    - Any other statement that a stopped instance recreates without a prompt.
  - `README.md` and `src/help.sh` usage text, only if they describe `start`/`enter` recreate or consent behaviour.
- **Do not** fold in followup `80fo` (the claim at `docs/ai-sandbox-profiles-spec.md` around line 484 that `network.allow` carries its own `ai.sandbox.*` label). Leave that sentence as it is even though it sits near text this task edits, and mention in the report that it remains open under `80fo`.
- Do not describe followups `i3hO` or `hioY` as fixed.

## Validation

- Each file and section listed above was reviewed, and the report states per section whether it was changed or already correct.
- `grep -n "outside container identity" docs/` returns no statement that contradicts the new drift predicate.
- `grep -n "running_config_matches" docs/` returns only references that match the landed code (renamed or retained helper) — this also covers the scattered mentions at approximately lines 691, 711, 1254, and 1565 [phase-3 gate finding architecture-003].
- The exec-shim-label section's "upgrading the image never forces an unwanted recreate prompt" claim is corrected per the bullet above.
- "Docker access: proxy, not socket or DinD" documents `is_docker_proxy_label_true()`'s second caller (`start_consent_gate()`'s sidecar-drop-decline abort) per the bullet above.
- The "SSH agent forwarding" section no longer says the compose file bind-mounts "the host's current socket" unconditionally.
- The `80fo` sentence in `docs/ai-sandbox-profiles-spec.md` is unchanged (`git diff` shows no edit to it).
- `make lint` passes, run on its own.

## Status

- **Outcome:** succeeded, 2026-09-27.
- **Per-section review results:**
  - `docs/architecture.md`:
    - "SSH agent forwarding is decoupled from the host path" — **changed.** Rewrote the bullet list to describe the `AI_SANDBOX_SSH_AUTH_SOCK_HOST` render-source variable, the per-state selection table (no container/empty label, running, stopped+live, stopped+dead, stopped+both-dead fail-fast), `ssh_socket_is_live()`'s liveness check, `adopt_ssh_source_for_recreate()`'s recreate-time adoption, and a note that pinning is what makes `warn_if_ssh_mount_stale` actually reachable on `start`/`enter` now.
    - "Config persistence and restore" — **changed.** Renamed the "Matches" heading and its body to `container_labels_match()`, inserted a new "The general drift predicate and the consent gate" block naming `container_config_drifted()` and `start_consent_gate()`, describing the stopped-instance prompt, both decline-abort conditions (dead SSH socket, sidecar-drop), the no-drift no-prompt case, and the one-time post-hash-algorithm-upgrade prompt; noted `running_config_matches()` is now a thin wrapper kept only for unit coverage. Updated the "Host-detected labels" and "Why restore and matches" paragraphs to the new function name and to "container (running or stopped)" phrasing.
    - "Closing the restart gap" — **changed.** Parenthetical now names `container_config_drifted()`/`start_consent_gate()` instead of `running_config_matches()`.
    - "Binding the marker to this boot" — **changed.** States plainly that `container_config_drifted()` now closes the volume-maps/dot-dir/marketplace-path/same-tag-rebuild gap, and reframes the marker-mtime check as defense-in-depth solely for the in-container-root forgery residual.
    - "Docker access: proxy, not socket or DinD" — **changed.** Added a paragraph documenting `is_docker_proxy_label_true()`'s second caller inside `start_consent_gate()` and the sidecar-drop-decline abort, cross-referenced to the Matches section's consent-gate description.
    - Exec-shim-label section — **changed.** Corrected the "never forces an unwanted recreate prompt" claim: the label's exclusion from `container_labels_match()` only means it doesn't *independently* add a prompt; `container_config_drifted()`'s image-ID comparison already makes a same-tag rebuild prompt-worthy.
    - "Plugin mount generation" — **already correct**, no edit. It makes no claim about drift/recreate behavior (it's purely about mount-source precedence and defers to the profiles spec for the normative rules); no "outside container identity" or similar statement was found there.
    - Scattered `running_config_matches()` mentions (add-host label, `AI_SANDBOX_GITHUB_CIDRS`, claude-credentials label — approximately the old lines 691/711/1565, plus the exec-shim one at ~1254) — **changed**, all renamed to `container_labels_match()`.
  - `docs/ai-sandbox-profiles-spec.md`:
    - "Declared mounts and mount-source precedence" ("Container identity: the `ai.sandbox.mounts` label" subsection, the "remains outside container identity" sentence) — **changed.** Corrected: host-derived mount drift (volume-maps, dot-dir, marketplace path) still doesn't touch the `ai.sandbox.mounts` label, but now surfaces through `container_config_drifted()`'s Compose config-hash comparison instead of being silent.
    - "Why a file, not a label" — **changed.** Renamed the `running_config_matches()` reference to `container_labels_match()`.
    - "Why write-after-success" / "Where it is written" — **changed.** Added that the `start`/`enter` arm's `_vo_write_mounts_state()` call is now conditional on the plain/confirmed-recreate branches and explicitly skipped on a declined stopped instance's keep branch, per phase-03/002's write-after-success rule.
    - Scattered `running_config_matches()` mentions (character-restrictions field-separator note, the `ai.sandbox.mounts`/`ai.sandbox.profiles` label paragraphs) — **changed**, all renamed to `container_labels_match()`.
    - No other "stopped instance recreates without a prompt" statement was found.
  - `README.md` — **changed.** "SSH agent forwarding" section's opening no longer claims the host's *current* `SSH_AUTH_SOCK` is unconditionally bind-mounted; it now distinguishes instance-creation time from restarting an existing instance.
  - `src/help.sh` — **changed.** `-y, --yes` help line broadened from "before stopping a container" to "before stopping or recreating a container", since it now also auto-confirms the stopped-instance recreate/keep prompt.
- **Followups:** `80fo`'s sentence (`docs/ai-sandbox-profiles-spec.md`, the `network.allow` own-label claim near "Image tagging by profile") is confirmed unchanged (`git diff` shows no edit to that line) and remains open. `i3hO` and `hioY` are not described as fixed anywhere in this task's edits.
- **Validation:**
  - `grep -n "outside container identity" docs/`: no matches (was 2, both in `docs/ai-sandbox-profiles-spec.md`; both corrected).
  - `grep -n "running_config_matches" docs/`: one match, `docs/architecture.md`'s "Matches" section, describing the retained no-production-caller thin wrapper — consistent with the landed code.
  - Exec-shim-label section's claim: corrected.
  - "Docker access" documents the second caller: added.
  - "SSH agent forwarding" no longer claims an unconditional current-socket bind-mount.
  - `80fo` sentence: unchanged (`git diff -- docs/ai-sandbox-profiles-spec.md` shows no hunk touching it).
  - `make lint`: passed, run standalone, 0 shellcheck findings (`qa/shell-lint.txt` empty).
- **Affected source files:** `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, `README.md`, `src/help.sh`.
