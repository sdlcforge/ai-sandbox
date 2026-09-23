# Update Architecture Docs

## Purpose and scope

Update the architecture and spec docs so they match what this plan changed. Several Phase 1 and Phase 2 tasks edited these docs as they went. This task checks that the landed documentation matches the landed code, and fills any gaps and resolves any contradictions between the tasks' separate edits. Follow the `update-architecture-docs` task-procedure at `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Requirements

- **Implementation tasks that surfaced architectural implications.** These are completed by the time this phase runs:
  - `plan/phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md`: the boot-halt ordering on firewall failure (the s6 stage structure and the fail-closed guarantee).
  - `plan/phase-01-fail-closed-boot-ordering/002-verify-fail-closed-boot.md`: any residual gaps it recorded.
  - `plan/phase-01-fail-closed-boot-ordering/003-close-raw-exec-boot-window.md`: whether the raw-`docker exec` boot-window race is now fully closed or left with a measured residual (its "W1" segment); if a residual remains, confirm it was recorded as its own `docs/next-steps.md` entry rather than folded back into the boot-window entry.
  - `plan/phase-02-decided-followup-fixes/002-show-effective-and-dropped-mounts.md`: the `detail` human and JSON output contract (`mounts` effective with `source`, new `dropped_mounts`) and any new persistence mechanism.
  - `plan/phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md`: the `start`/`enter`/`create`/`fix-ssh` return semantics, the cont-init completion signal, and the ready-timeout env var.
  - `plan/phase-02-decided-followup-fixes/001-allow-list-npm-registry.md`: the default egress allow-list gained the registry host or hosts.
- **Files to review:**
  - `docs/architecture.md`, especially:
    - "Command flow";
    - "Egress firewall: default-deny, enforced by a privilege-isolated sidecar", including "Halting on firewall failure", the attachment/boot-window paragraph, and "Rule shape";
    - "Flow-tools provisioning …", which also describes the `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` interaction;
    - "`~/.config` is copy-on-write by default", which carries the same halt note;
    - "Status as both human and machine interface".
  - `docs/ai-sandbox-profiles-spec.md` (the project spec, found via the `docs/*-spec.md` glob): the default allow-list wording, "Declared mounts and mount-source precedence", and the `detail` reporting.
  - `docs/next-steps.md`: the boot-window race entry should now be resolved or narrowed.
- `role_doc: plugins/flow/roles/architect-backend.md`
- Procedure: `plugins/flow/task-procedures/update-architecture-docs/SKILL.md`.

## Validation

- Each file listed above has been reviewed against the landed code. The report says, for each one, whether it was already correct or what was changed.
- No doc statement still claims that s6-overlay runs every remaining `cont-init.d` stage before halting on a firewall failure, except where it explicitly describes the pre-fix behavior.
- No doc statement still claims that `start`/`enter` return or attach before cont-init completes. This includes `docs/next-steps.md`'s boot-window entry, which Phase 2 task 003 removes entirely once it lands (Phase 1 task 003 narrows it first, to the launcher-path residual only). If Phase 1 task 003 recorded an unclosed W1 residual, it lives in its own separate `docs/next-steps.md` entry — confirm that entry still exists and accurately reflects the landed measurement, rather than expecting it inside the (by now removed) boot-window entry.
- The default egress allow-list is described the same way in `README.md`, `docs/architecture.md`, and `docs/ai-sandbox-profiles-spec.md`.
- The `detail --json` field description in `docs/architecture.md` (if present) matches `_render_status_json()`'s actual output keys.

## Status

**Outcome:** succeeded (2026-09-23). **No edits were required** to
`docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, `docs/next-steps.md`,
or `README.md`: every task in scope (Phase 1 tasks 001–003; Phase 2 tasks
001–006, including the two post-gate security-hardening fixes 005/006 and the
doc-accuracy correction commit `4fc3e84` that followed 005) had already landed
its own doc updates, and those updates are internally consistent with the
final, iterated state of the code as of this worktree's `HEAD`
(`1b795d9`). This is a genuine conformance pass with a negative finding, not a
skipped task — every file and cross-cutting concern named in `## Requirements`
and `## Validation` was individually read against the current source and
found accurate; nothing was assumed correct because a prior task claimed so.

### Per-file review

- **`docs/architecture.md`** ("Command flow"; "Egress firewall" section in
  full, including "Halting on firewall failure", the attachment/boot-window
  paragraph, "Binding the marker to this boot" (security-001/task-005, and
  its `4fc3e84` in-container-root-forgery-scope correction), and "Rule
  shape"; "Flow-tools provisioning …"; "`~/.config` is copy-on-write by
  default"; "Status as both human and machine interface"). Already correct.
  Specifically verified: (1) "Command flow" step 10 already documents that
  `start`/`enter`, `instances create`, and `fix-ssh` block in
  `wait_for_container_ready()` before attaching/reporting success; (2) "Rule
  shape" already describes the `registry.npmjs.org` entry as conditional on
  the pre-baked `claude` binary's absence (security-002/task-006), states
  the SNI-fronting/shared-Cloudflare-edge rationale, and already describes
  the baseline-then-stage-then-atomic-promote mechanism (Phase 1 task 003)
  rather than a flush-then-append sequence; (3) "Halting on firewall
  failure" already describes the gate-plus-halt mechanism (Phase 1 task 001)
  with no residual claim that later stages run before the halt, except the
  explicitly-labeled "before this change (FCGy)" pre-fix paragraph; (4)
  "Binding the marker to this boot" already carries the corrected,
  broader-scope in-container-root-forgery description (multi-lifecycle
  persistence via a planted symlink, not just single-boot forgery) that
  commit `4fc3e84` added, plus the once-per-wait `StartedAt`-caching note;
  (5) the "Effective and dropped mounts" subsection under "Status as both
  human and machine interface" documents `mounts`/`dropped_mounts` JSON
  shapes that match `_render_status_json()`'s actual keys and field names
  exactly (verified by reading `src/status.sh` directly — see Validation
  below).
- **`docs/ai-sandbox-profiles-spec.md`** (default allow-list wording,
  "Declared mounts and mount-source precedence", `detail` reporting). Already
  correct. The `network (object)` field table's `allow` row and the
  `web-search` "Absence" paragraph both already describe the conditional
  `registry.npmjs.org` entry; the RbKz CIDR-breadth caveat paragraph below
  the `network` table and the DFR8 "never re-opened" ruling in the
  "Destination-keyed list" merge-rules row are both present and correctly
  worded (task 004). "Persisted mounts state for `detail`" documents the
  `mounts-state.json` mechanism, its JSON shape, and the `dropped_mounts`
  field vocabulary (`source` ∈ `{volume-maps, profile-mounts, dot-dir,
  marketplace}`, `reason` ∈ `{destination-collision, optional-src-missing,
  playground-reserved}`) exactly matching `bin/profile-installer.js` and
  `src/volume-override.sh` (verified by reading both directly).
- **`docs/next-steps.md`**. Already correct. The "Boot-window race between
  `enter`/`docker exec` and the firewall handshake" entry Phase 1 task 003
  narrowed and Phase 2 task 003 (fFSX) was to remove entirely is in fact
  gone — only the separate "Pre-sidecar egress window (W1)" entry Phase 1
  task 003 added remains, and its wording ("Current mitigation" section)
  already reflects fFSX having landed (`start`/`enter`/`instances
  create`/`fix-ssh` now block on `wait_for_container_ready()`).
- **`README.md`**. Already correct (reviewed even though not in the task
  doc's explicit "Files to review" list, since Validation requires it to
  match the other two docs on the default allow-list). "Network access"
  names `proxy.golang.org` and the conditional `registry.npmjs.org` entry
  identically to the other two docs; "What's inside" no longer enumerates a
  stale "GitHub + Anthropic" list; the "Security caveat" under Network
  access carries both the RbKz `--allow-egress` and `network.allow` CIDR
  wording (task 004); the "Startup readiness" paragraph documents the fFSX
  wait contract and `AI_SANDBOX_START_READY_TIMEOUT`; "Declaring additional
  mounts" was grepped per task 002's own Requirement 7 finding and
  correctly does not describe `detail`'s Mounts output (out of this task's
  scope to add, since Requirements name only the three files above for
  content review — noted here for completeness, not edited).

### Cross-cutting Validation checks (literal commands, run against this worktree's final `HEAD`)

- `grep -rn "every cont-init.d script\|before deciding pass/fail\|only after every" docker/ test/ docs/` — one match,
  `test/integration/firewall_fail_closed_spec.sh:17`, which is the spec's own
  header comment explicitly describing pre-fix behavior ("before the fix, …
  ran … with a default-ACCEPT OUTPUT policy"). No doc file matched. Passed.
- Manual review (no single grep pattern captures every phrasing) confirmed no
  doc statement claims `start`/`enter` attach or report success before
  cont-init completes, except historical/pre-fix framing. `README.md`'s
  "Startup readiness" paragraph and `docs/architecture.md`'s "gates the
  `cont-init.d` chain, not attachment" paragraph both correctly state the
  post-fFSX contract. Passed.
- `grep -n "By default the sandbox" README.md` and the equivalent `network.allow`/`web-search` passages in
  `docs/ai-sandbox-profiles-spec.md` and the "Rule shape" paragraph in
  `docs/architecture.md`: all three name the identical default set (GitHub,
  Anthropic, `proxy.golang.org`, and `registry.npmjs.org` conditionally on
  the pre-baked `claude` binary's absence). Passed.
- Read `src/status.sh`'s `_render_status_json()` (lines 320–416) directly
  and compared its emitted top-level keys (`container`, `images`, `runnable`,
  `blockers`, `config`, `host_access`, `mounts`, `dropped_mounts`) and the
  `mounts`/`dropped_mounts` element shapes against
  `docs/architecture.md`'s "Effective and dropped mounts" subsection: exact
  match, including the `source`/`reason`/`winner` vocabulary. Passed.
- Checked for internal and cross-file dangling anchors across
  `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and
  `README.md` (script-assisted heading/link extraction, manually verified
  the two ambiguous cases: README.md's three "### Security caveat" headings
  resolve the Network-access occurrence to GitHub's auto-deduped
  `#security-caveat-2`, matching the spec's link; `read_only`'s underscore
  survives GitHub's slugger, matching
  `#read-write-by-default-spelled-read_only`). No dangling anchors found.

### Assumptions applied

- None beyond the task doc's own framing — this is a read/verify task, and
  every claim checked was checked against the actual source
  (`src/status.sh`, `bin/profile-installer.js`, `src/volume-override.sh`,
  `docker/init-firewall.sh`, `docker/rootfs/etc/cont-init.d/*`), not against
  a prior task's report alone.

### Flagged for manager

None. No unresolved doc gap or cross-file inconsistency was found.
