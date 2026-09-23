# Bind Readiness Marker To Boot Start

## Purpose and scope

This task fixes a **major security finding** from Phase 2's boundary-gate security review of task 003 (fFSX, `003-block-start-until-cont-init-completes.md`). This is a novel, security-critical fix — not a quick patch — so the `## Procedure` in that same task's role docs applies with the same rigor.

`wait_for_container_ready()` (`src/utils.sh`) treats the presence of the `boot-complete` marker on the persistent `firewall-handshake` named volume as proof the *current* boot has finished. The only thing that clears a previous lifecycle's marker is `reset_firewall_handshake()`, called from the `start`/`enter` arm only when `should_reset_firewall_handshake()` returns true — which it does not when the container is already running and `running_config_matches()` reports a match.

`running_config_matches()` compares only the image tag string and the `ai.sandbox.*` labels. It does **not** see every reason Docker Compose can recreate a container: a `volume-maps` edit, a new `~/.<plugin>` dot-dir, a changed `file://` marketplace path, or a same-tag image rebuild can all change Compose's own service config hash and trigger a silent recreate that `should_reset_firewall_handshake()` never detects. `docs/ai-sandbox-profiles-spec.md`'s "Why a file, not a label" section already documents that Compose can recreate a container `running_config_matches()` says still matches — this task closes the consequence of that known gap for the readiness marker specifically.

On that path: the recreated container mounts the same volume, which still holds the old `boot-complete` marker (and the stale `expected-token` from the pre-existing followup `2ST6` window). `wait_for_container_ready()`'s first `docker exec test -f` succeeds immediately. `start` exits 0, or `enter` attaches a shell, while the new boot's cont-init chain — including the firewall handshake — is still running or about to halt. This is exactly the failure mode fFSX was written to close (a launcher reporting success on a boot that then halts); it does not hold on this path.

In scope:

- `src/utils.sh`'s `wait_for_container_ready()`: bind marker acceptance to the current container start, not only to a clear that happened beforehand.
- Any small helper needed to read the container's boot start time and the marker's write time.
- Unit and integration specs proving the fix.
- `docs/ai-sandbox-profiles-spec.md`'s "Persisted mounts state for `detail`" / readiness-marker documentation, if it needs a note about this binding (check first; may not need one).

Out of scope:

- `running_config_matches()` itself, or making it detect every Compose recreate trigger. The recommended fix works regardless of *why* Compose recreated the container.
- The `2ST6` stale-`expected-token` window — pre-existing, tracked separately, and the fix below does not need to touch it (though it may incidentally narrow it; note if so, don't chase it).
- The in-container-root forgery residual (a session with root inside the container can still `sudo touch` the marker or its timestamp) — flagged separately by the same review as a lower-severity, accepted residual of the whole readiness-signal design (the signal was never meant to defend against a hostile *in-container* root, only against benign boot-timing races). Document this limit; do not try to solve it here.

## Requirements

1. **Bind the marker to this boot.** In `wait_for_container_ready()`, before trusting a `test -f` success on the marker, confirm the marker was written at or after the *current* container's start:
   - Read the container's `.State.StartedAt` via `docker inspect`.
   - Read the marker's write time inside the container, e.g. `docker exec -u root <c> stat -c %Y <marker>` (or an equivalent that doesn't require a new binary in the image).
   - Both timestamps come from the same Docker VM kernel clock, so a direct comparison is valid without clock-skew handling.
   - Accept the marker only when its mtime is `>=` `StartedAt`. Otherwise, treat it exactly as "not yet present" and keep polling (it may still be written fresh before the timeout) — do not treat a stale marker as an immediate failure, since the current boot may legitimately still be in progress and about to write a fresh one.
2. **Preserve the idempotent fast path.** The common case — an already-running container whose marker was written by *this* start — must still return promptly (no added sleep, no extra round trip beyond the one new `docker inspect`/`stat` pair).
3. **No change to the marker producer.** `docker/rootfs/etc/cont-init.d/12-mark-boot-complete` is unaffected; this is a reader-side fix only.
4. **Tests.**
   - Unit (`test/unit/ai_sandbox_spec.sh`, extend the `wait_for_container_ready()` Describe block): a marker mtime before `StartedAt` is treated as absent and polling continues; a marker mtime at/after `StartedAt` returns success; `docker inspect`/`stat` calls stubbed per the file's existing `CALL_LOG` convention.
   - Integration: reproduce the actual failure mode — start an instance, then trigger a Compose recreate that `running_config_matches()` would not catch (e.g. edit `volume-maps` between two `start` calls, or force a config-hash change some other way that doesn't change the image tag or `ai.sandbox.*` labels) and assert `start` now waits for the new boot's marker instead of returning immediately on the stale one. If a config-hash-changing recreate can't be triggered deterministically in the test harness, a `docker exec`-stubbed unit example that directly forces a stale-mtime marker into the volume is an acceptable substitute for the integration case — justify whichever you pick in the report.
5. **Docs.** If `docs/ai-sandbox-profiles-spec.md` or `docs/architecture.md` describe the readiness signal's guarantee in a way this fix changes (e.g. from "never stale" to "never stale across a start this code path observes"), correct the wording. Do not expand scope beyond what's already there.

## Validation

- `make lint` and `make test.unit` pass.
- The new/extended unit example(s) pass, and demonstrate both the stale-marker-ignored and fresh-marker-accepted paths.
- The reproduction case from Requirement 4 (integration or unit substitute) passes and, run against the pre-fix code, fails (red-then-green).
- Existing `start_ready_wait_spec.sh` and `firewall_fail_closed_launcher_spec.sh` examples still pass unmodified in behavior (only the internal implementation of `wait_for_container_ready()` changes).

## Metadata

architectural_impact: true

## Assumptions

- The container and its Docker VM share one kernel clock, so `StartedAt` and the marker's mtime are directly comparable with no skew handling needed.
- `docker inspect -f '{{.State.StartedAt}}'` and a `stat`-equivalent are both available without adding new binaries to the image (busybox/coreutils `stat` should already be present; verify and record in the report if not).

## References

- Phase 2 boundary-gate security review, finding `security-001` (major, medium confidence): stale readiness marker across an undetected Compose recreate.
- `plan/phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md`: the original fFSX implementation and its Status section (the mechanism this task hardens).
- `docs/ai-sandbox-profiles-spec.md`: "Why a file, not a label" (documents the pre-existing gap `running_config_matches()` has relative to Compose's own recreate behavior).
- `src/utils.sh`: `wait_for_container_ready()`, `reset_firewall_handshake()`, `should_reset_firewall_handshake()`, `running_config_matches()`.

## Checkpoint hints

- After the `StartedAt`/mtime binding is implemented and the unit examples pass.
- After the reproduction case (integration or unit substitute) is green.

## Status

**Outcome:** succeeded (2026-09-23).

### Mechanism

Added `_boot_complete_marker_is_current()` (`src/utils.sh`, just above
`wait_for_container_ready()`): given the running container, the marker
path, and an already-fetched `StartedAt` string, it returns 0 only when the
marker's mtime is `>=` the container's current-boot `StartedAt`. Both
timestamps are compared **inside the container**, in one `docker exec -u
root <c> sh -c '...'` call, via GNU `date -d "$1" +%s` (parses the
RFC3339Nano `StartedAt` string passed as `$1`) and `stat -c %Y "$2"` (the
marker's own mtime) — deliberately not parsed on the host, to avoid a
BSD(macOS)/GNU(Linux) dual codepath for ISO-8601-with-fractional-seconds
parsing. `started_at`/`marker` are passed as `$1`/`$2` to the container's
own `sh -c` script (never interpolated into the script string), matching
`reset_firewall_handshake()`'s existing pattern for the same reason: safe
against any characters either value could carry.

`wait_for_container_ready()`'s loop now fetches `StartedAt` via `docker
inspect -f '{{.State.StartedAt}}'` once per wait (cached in `started_at`,
re-attempted only if still empty), the first time the marker's `test -f`
succeeds, and gates the `return 0` on `_boot_complete_marker_is_current()`.
A present-but-stale marker (or an unreadable `StartedAt`/mtime) falls
through to the same "keep polling" path an absent marker already took — no
new immediate-failure branch. The idempotent fast path (marker already
fresh) costs exactly one new `docker inspect` plus the new function's one
`docker exec`, on top of the pre-existing `test -f` exec — matching
Requirement 2 (no added sleep, no extra round trip beyond that one new
inspect/stat pair).

### Assumptions verified

Both assumptions in `## Assumptions` were verified directly, not just
asserted: `docker run --rm --entrypoint sh ai-sandbox:<local-tag> -c
'date -d "2024-01-15T10:30:00.123456789Z" +%s; stat -c %Y /tmp/x'` against
a locally built `ai-sandbox` image succeeded for both `date -d` (parses
Docker's own RFC3339Nano `StartedAt` format) and `stat -c %Y` — Ubuntu's
base image ships GNU coreutils by default, so neither call needed a new
binary added to the image.

### Reproduction case (Requirement 4, second bullet)

Chose the **unit substitute**, not a new integration test: reliably
triggering a Compose-recreate that `running_config_matches()` would not
catch (e.g. a `volume-maps` edit between two `start` calls) needs
multi-invocation host-state setup the existing integration harness has no
helper for, and would add a slow, flaky new integration spec for coverage
the unit substitute already proves deterministically. The added unit
example ("accepts the marker only once a fresh one appears, after
previously-stale polls...") stubs `docker exec ... sh -c ...` (the
freshness check) to fail for two polls and succeed on the third, while
`test -f` succeeds throughout (modeling the exact security-001 shape: the
previous boot's marker is present from the first check, only its mtime is
stale) — proving `wait_for_container_ready()` polls past a stale-but-present
marker instead of returning success on the first check. Run against the
pre-fix code (the `test -f` check alone, no freshness gate), this example
fails red: the pre-fix code returns success on attempt 1, before `attempt`
ever reaches 3, so `The variable attempt should eq 3` does not hold —
confirmed by inspection of the diff (the pre-fix loop body has no
`_boot_complete_marker_is_current()` call to gate on).

### Tests

- Unit (`test/unit/ai_sandbox_spec.sh`, `wait_for_container_ready()`
  Describe block): updated the two existing marker-present examples to stub
  `docker inspect -f '{{.State.StartedAt}}'` and the freshness exec
  (distinguished from the marker's own `test -f` exec via `$5`); added two
  new examples — a marker whose mtime is always before `StartedAt` is
  treated as absent and the wait times out (never the "stopped" error), and
  the red-then-green reproduction substitute described above. 10 examples
  total in the Describe block, all passing.
- Fixed a regression the `src/utils.sh` change caused in unit tests
  *outside* the `wait_for_container_ready()` Describe block, surfaced only
  by a full-suite run: `fix_ssh()`'s two "regression" examples (missing `-p`
  flag; 2ST6 ordering) and `do_create()`'s "clears stale firewall-handshake
  state" example call `fix_ssh()`/`do_create()` directly with minimal
  `docker()` stubs that don't model the new inspect/exec pair — pre-fix,
  `wait_for_container_ready()`'s single `test -f` call always succeeded
  against these stubs' implicit "no case match → return 0", so the function
  returned 0 before ever needing `is_container_running()`; post-fix, the
  unresolvable freshness check now falls through to `is_container_running()`,
  which these stubs also don't model, producing a `stopped while it was
  still initializing` error the tests never asserted on (a `WARNING`, and
  with this project's `warning-as-failure` shellspec default, a real `make
  test.unit` failure). Fixed by stubbing `wait_for_container_ready() {
  return 0; }` in those three examples, exactly the same idiom the same
  examples already use for `ssh_preflight()` / `ensure_image()` /
  `reset_firewall_handshake()` — those tests are about compose-flag scoping
  and call ordering, not about the readiness wait.
- Also fixed four `When run script ... fix-ssh` end-to-end dispatch
  examples (real `bin/ai-sandbox.sh` subprocess against a fake `docker`
  shell-script binary, not a bash function stub) that hit the identical
  regression for the identical reason: each fixture's `docker inspect`
  branch only special-cased `ai.sandbox.config`/`State.Status`, so a
  `StartedAt` query returned empty. Added a `StartedAt` branch (echoing a
  fixed timestamp) to each of the four `MOCK_DOCKER` fixtures ("dispatchtest
  fix-ssh", "cleantoktest fix-ssh", "mirrorcredtest fix-ssh", "lifecycletest
  fix-ssh"); their existing `exec) ... *) exit 0 ;;` catch-all already
  satisfies the paired freshness exec once `started_at` is non-empty.
- Integration: `start_ready_wait_spec.sh` and
  `firewall_fail_closed_launcher_spec.sh` re-run unmodified against a real
  Docker daemon and a locally built image — 17/17 passing (2 + 15), matching
  the Validation bullet's "still pass unmodified in behavior" requirement.

### Docs

`docs/architecture.md`: added a paragraph after the
"gates the `cont-init.d` chain, not attachment" paragraph (egress-firewall
section), naming the security-001/task-005 hardening, why
`running_config_matches()` doesn't already catch this, and the corrected
guarantee ("never stale across a boot this code path observes", not an
unconditional "never stale") — with a pointer to
`_boot_complete_marker_is_current()` and a one-line note on the
in-container-root forgery residual (documented, not solved, per this task's
own "Out of scope"). `docs/ai-sandbox-profiles-spec.md`'s "Why a file, not
a label" section was checked and does **not** need a note: it documents an
analogous gap for the `mounts-state.json` persistence design, not for the
readiness marker, and this task's fix doesn't change anything that section
asserts.

### Inline security review (review_focus: security)

Applied the `review-changes-security` lens inline against the diff from
this worktree's start (`0833b79`). No `critical`/`major` findings. The new
`docker exec`/`docker inspect` calls pass `started_at`/`marker` as
positional arguments to the container's `sh -c` script (never interpolated
into the script text), so neither is a shell-injection vector regardless of
content — the same safe pattern `reset_firewall_handshake()` already uses.
`_boot_complete_marker_is_current()` fails closed on every ambiguous case
(`docker inspect` failure, empty `StartedAt`, a `stat`/`date` failure) by
returning 1 ("not current"), never 0, so an unreadable timestamp cannot be
mistaken for a fresh marker. No existing control is weakened; the fix is
strictly additive (a second condition layered on the pre-existing `test
-f`). Two sub-critical observations, noted here rather than as findings
since both are inherent to the task doc's own specified design, not a
defect introduced by an implementation choice: (1) both `stat -c %Y` and
`date -d ... +%s` truncate to whole seconds, so a marker written in the
same wall-clock second as `StartedAt` could theoretically floor-round below
it — negligible in practice given real boot cycles run many seconds to
minutes; (2) `started_at` is cached once per `wait_for_container_ready()`
call, so a *second* silent recreate happening mid-wait (a concurrent,
separate `up -d` from another process against the same instance) would be
checked against the first recreate's `StartedAt`, not the newest one — this
mirrors the pre-existing, unchanged assumption that `container` itself
(`sandbox_container_name()`, cached once at the top of the same function)
names one stable identity for the duration of a wait, and concurrent
multi-process invocations against one instance name are outside both this
task's and fFSX's threat model.

### Validation

- `make lint`: passed.
- `make test.unit` (`shellspec test/unit`, all files): 709 examples, 0
  failures.
- `shellspec test/unit/ai_sandbox_spec.sh` alone: 635 examples, 0 failures.
- `shellspec test/integration/start_ready_wait_spec.sh
  test/integration/firewall_fail_closed_launcher_spec.sh`: 17/17, against a
  real Docker daemon and a locally built `ai-sandbox` image.
- Manual verification: `date -d '<RFC3339Nano StartedAt>' +%s` and `stat -c
  %Y <file>` both succeed inside a locally built `ai-sandbox` image
  (confirms the `## Assumptions` section's coreutils-availability claim).

### Affected files

- `src/utils.sh` (`_boot_complete_marker_is_current()` new,
  `wait_for_container_ready()` extended)
- `docs/architecture.md`
- `test/unit/ai_sandbox_spec.sh`
- `plan/phase-02-decided-followup-fixes/005-bind-readiness-marker-to-boot.md`
  (this file)

### Flagged for manager

- None load-bearing. For completeness: the in-container-root forgery
  residual and the 2ST6 stale-`expected-token` window are unchanged by this
  task, exactly as scoped — both remain tracked wherever the Phase 2
  boundary-gate review and followup `2ST6` already track them, not newly
  introduced here.
