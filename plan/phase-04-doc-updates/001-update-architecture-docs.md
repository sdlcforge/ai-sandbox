# Update Architecture Docs

## Purpose and scope

Update the project's architecture and specification docs to reflect the lifecycle and egress-policy changes this plan makes: the `ai.sandbox.profiles` label semantics and `running_config_matches()` dimension set (phase 02), the `delete`/`clean` teardown behavior (phase 02), and the GitHub egress allow-list's new source and rule shape (phase 03). Run it after phases 01-03 have landed, against the merged state.

Follow the `update-architecture-docs` task-procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`, resolved against the Flow plugin root.

## Requirements

- **The implementation task documents that surfaced the architectural implications**, as paths relative to the plan worktree. Read each one's status/report section for what actually landed, since it may differ from the plan:
  - `plan/phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle.md`: `SANDBOX_PROFILES` is now derived post-restore for every command, and `ai.sandbox.profiles` is a new `running_config_matches()` dimension, plus any other drift fixed by its audit.
  - `plan/phase-02-lifecycle-correctness/002-fix-delete-handshake-volume-leak.md`: the `delete`/`clean` teardown root cause and fix, plus any shared volume-removal helper or `--remove-orphans` change. This task isn't flagged `architectural_impact`, but its teardown behavior is described in `docs/architecture.md`, so review it here.
  - `plan/phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md`: the `AI_SANDBOX_GITHUB_CIDRS` sidecar-only contract, the new section-2 rule shape, and the `140.82.112.0/20` floor.
  - `plan/phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md`: host-side meta resolution (cache, live fetch, stale cache, vendored snapshot), which commands trigger it, and the widened default egress set.
- **Architecture and spec files to review:**
  - `docs/architecture.md`, especially these sections:
    - "Matches (`running_config_matches`, `src/utils.sh`)": the label enumeration and the field-order note, plus the new `ai.sandbox.profiles` field;
    - "Why restore and matches don't read the same labels";
    - the `firewall-handshake` volume and `delete`/`clean` teardown paragraphs (around the `playground-overlay` "Named volume, not tmpfs" paragraph and the firewall-handshake section);
    - the egress-firewall section and every mention of GitHub's `140.82.112.0/20` (for example the "`proxy.golang.org` firewall allow-list entry" paragraph, which contrasts GitHub's CIDR with Google's);
    - the "Why unconditional, not capability-gated" baseline posture discussion, since GitHub's baseline now comes from a host-resolved published list.
  - `docs/ai-sandbox-profiles-spec.md`, which the `docs/*-spec.md` glob finds. Its "Container identity: the `ai.sandbox.mounts` label" section currently says restore works by "re-running `profile-installer.js` against the persisted `ai.sandbox.profiles` list". Restore actually reads `ai.sandbox.config`'s `profiles` field, so correct this against the landed phase-02 behavior. Also check the "Why a file, not a label" paragraph for consistency.
  - `README.md`: any user-facing description of default GitHub egress, or of `delete` as full teardown.
  - `docs/next-steps.md`: remove or adjust any entry the landed work makes obsolete.
- **role_doc:** `plugins/flow/roles/architect-backend.md`. Most of the impact is CLI and component behavior (label and matches semantics, teardown). The egress change is a policy-data change inside an existing component, not a topology change.
- **Procedure:** `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- Each file listed above has been reviewed against the landed code. The report lists, per file, either "updated (sections: ...)" or "reviewed, no change needed (reason)".
- `grep -rn '140\.82\.112\.0/20' docs/ README.md`: every remaining hit accurately describes it as the unconditional floor within the published-range list, not as the sole GitHub range.
- `grep -rn 'ai\.sandbox\.profiles' docs/ README.md`: every hit matches the landed semantics. It is not described as the restore source, and it is described as compared by `running_config_matches()`.
- The `running_config_matches()` label enumeration in `docs/architecture.md` matches the `docker inspect` format string in `src/utils.sh` field-for-field, in order.
- The docs contain no reference to plan, phase, or task names as durable pointers.
