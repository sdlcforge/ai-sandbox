# Plan Summary: flow-claude-ai-sandbox

## What was planned and why

This is the `ai-sandbox` slice of a **federated plan** spanning two co-developed repositories:
`flow` (`/Users/zane/playground/sdlcforge/flow`) and `ai-sandbox` (this project). `flow` is
extending its `flow-claude` wrapper to launch Claude Code inside a pre-configured `ai-sandbox`
container; that work is tracked under this same plan slug in `flow`'s own `plan/TODO.yaml` as
phases 1–4. This project's phases start at **5** and carry the `ai-sandbox`-side changes that make
that integration robust rather than possible-with-workarounds.

The plan's scope is **`ai-sandbox` only**. Nothing here changes `flow` or `flow-claude`. Where a
design decision here dictates something the `flow` side must do (a flag name, a profile field
name), it is recorded for the manager to feed back into the `flow`-side redesign, not planned
here.

The governing instruction from the user, which supersedes the earlier "treat `ai-sandbox` as a
fixed external interface" assumption both prior research passes worked under:

> It's OK to make changes to `ai-sandbox` as well. It's not a locked in product, but being
> co-developed along with Flow. Set aside what *can* be done today, and let's focus on what
> would be the most elegant and robust solution.

So each phase below designs the mechanism that *should* exist, not the smallest diff that unblocks
the caller. Preserving today's behavior is not a goal where today's behavior is the defect;
preserving today's behavior for every *other* caller and every existing test **is** a hard
constraint.

## Purpose and scope

This is the `ai-sandbox` slice of a **federated plan** spanning two co-developed repositories:
`flow` (`/Users/zane/playground/sdlcforge/flow`) and `ai-sandbox` (this project). `flow` is
extending its `flow-claude` wrapper to launch Claude Code inside a pre-configured `ai-sandbox`
container; that work is tracked under this same plan slug in `flow`'s own `plan/TODO.yaml` as
phases 1–4. This project's phases start at **5** and carry the `ai-sandbox`-side changes that make
that integration robust rather than possible-with-workarounds.

The plan's scope is **`ai-sandbox` only**. Nothing here changes `flow` or `flow-claude`. Where a
design decision here dictates something the `flow` side must do (a flag name, a profile field
name), it is recorded for the manager to feed back into the `flow`-side redesign, not planned
here.

The governing instruction from the user, which supersedes the earlier "treat `ai-sandbox` as a
fixed external interface" assumption both prior research passes worked under:

> It's OK to make changes to `ai-sandbox` as well. It's not a locked in product, but being
> co-developed along with Flow. Set aside what *can* be done today, and let's focus on what
> would be the most elegant and robust solution.

So each phase below designs the mechanism that *should* exist, not the smallest diff that unblocks
the caller. Preserving today's behavior is not a goal where today's behavior is the defect;
preserving today's behavior for every *other* caller and every existing test **is** a hard
constraint.

## Current status

Planning is complete and every phase is decomposed into tasks, ready for execution. Six phases are
registered, 26 tasks total: phase 5 (5 tasks), phase 6 (5 tasks), phase 7 (6 tasks), phase 8
(5 tasks), phase 9 (4 tasks), phase 10 (1 task).

**Data-loss note, for the record.** The five phase-decomposition agents for phases 5–9 were
dispatched concurrently into this shared plan worktree, per the framework's own default
concurrency guidance. All five reported success, but a post-hoc audit found that the three
earliest-finishing phases' task documents (phases 5, 6, 7 — 16 files) had been silently dropped
from both disk and git history by a race between concurrent `git commit` invocations sharing one
`.git` directory (phases 8, 9, and 10, committed later, were unaffected). This was caught before
any task was dispatched for implementation. All 16 documents were reconstructed by the manager
from the original agents' detailed structured reports (which fully specified every task's
requirements, validation criteria, tier, and dependency shape) and re-committed
(`436180f`, and the two commits following it). Content fidelity to the original agent output is
high but this reconstruction was not independently re-verified against source the way the original
agent runs were — worth an extra pass of scrutiny during phase 5/6/7's actual implementation and
review, particularly for any exact line-number citations.

Both research requests and all three user questions raised by the prior planning pass have landed,
and two of them reshaped their phases materially rather than merely unblocking them:

- **Phase 8 shrank.** The
  [credential-resolution research](./notes/claude-code-credential-resolution.md) surfaced a
  refresh-token rotation hazard in which a duplicated credential can silently log the *host* out,
  so [the credential-source decision](./notes/credential-source-decision.md) rules that sandbox
  mode draws its token from `flow-claude`'s own isolated account store and never touches the host
  Keychain session. Phase 8 is now "accept and correctly place a token the caller already holds,"
  not "extract a credential" — no new Keychain machinery is built.
- **Phase 9's root cause was corrected**, twice over, by
  [the overlay ownership fix verification](./notes/overlay-ownership-fix-verification.md), which
  also narrowed the phase's surface: `~/.claude` and the default `~/playground` bind turn out to
  need no fix.
  [The scope decision](./notes/overlay-fix-scope-decision.md) keeps `--static-playground` out,
  tracked as `ai-sandbox` followup `XZgW`.
- **Phase 5 is confirmed a hard break**, with no deprecation shim, per
  [the CLI-grammar decision](./notes/cli-grammar-breaking-change-decision.md).

Work begins at phase 5, which is also the phase the `flow` side is most directly blocked on — its
resulting argv contract determines whether `flow-claude` marshals its inner command as a single
`zsh -c` string or passes a normal argv list.

## Overview

Six gaps were identified by name. They resolve into five implementation phases (5–9), followed by a
closing documentation phase (10); the sixth item (`TERM` forwarding) is folded into phase 6 with
signal forwarding because both are defects in the same `docker compose exec` invocation and fixing
them apart would touch the same lines twice.

Two findings from the pre-decomposition investigation change the shape of the work relative to the
incoming brief. They are recorded in
[source survey of the six gaps](./notes/source-survey-of-the-six-gaps.md) and — for the ownership
defect, whose mechanism took three passes to pin down — authoritatively in
[the overlay ownership fix verification](./notes/overlay-ownership-fix-verification.md), which
supersedes [config overlay uid root cause](./notes/config-overlay-uid-root-cause.md) on cause:

- The stated cause of the `~/.config` ownership defect (read-only bind mounts) is **disproved**.
  So, subsequently, was this plan's own first replacement for it. Per
  [the overlay ownership fix verification](./notes/overlay-ownership-fix-verification.md) — run
  against a real `ai-sandbox` instance rather than an ad-hoc probe — Docker Desktop's virtiofs
  presents a host-owned file as owned by the uid/gid of **the process making the request**, and the
  overlay is the only thing that breaks because overlayfs resolves its lower layer under the
  credentials of the process that *mounted* it, which is root. Neither `:ro` nor `Config.User` is
  the discriminator. Two consequences: `~/.claude` and the default read-write `~/playground` bind
  need no fix at all (they already present the host uid to the host user's own process), and the
  fix is scoped to the overlay, where it is verified, zero-data-copy, and cheap (~1.6–1.9 s).
- A profile can **already** cause a bind mount today, indirectly, via a `file://` entry in
  `marketplaces:`, which `src/volume-override.sh` turns into a read-only bind at the identical
  path. That does not remove the need for a first-class `mounts:` field (the auto-mount is
  read-only, is coupled to a marketplace declaration, and forces `metadata.local: true`), but it
  does mean the phase is an upgrade of an existing mechanism rather than the introduction of the
  first one.

### Phase 5 — opaque argv passthrough for forwarding verbs

Establishes a real parsing boundary in `src/options.sh`: once a verb that forwards argv
(`user-exec`, `root-exec`, and the docker-compose passthrough fallback) has been recognized,
every remaining token is opaque and is never matched against `ai-sandbox`'s own flag names again.
A literal `--` becomes a real, honored terminator for every verb, but is never *required*.
Phase 1's whole-argv prescan — the reason `ai-sandbox <name> user-exec claude --help` prints
`ai-sandbox`'s help — stops at the first non-flag token. Non-forwarding verbs keep their existing
flag surface, including flags that appear after the verb word and the promotion of a verb pushed
past leading flags. This is the phase the `flow` side is blocked on.

See [`plan/phases/exec-argv-passthrough.md`](./phases/exec-argv-passthrough.md).

### Phase 6 — exec transport fidelity: signals and TERM

Makes `ai-sandbox`'s exec path a faithful transport for a supervised, interactive process. Signals
delivered to the host `ai-sandbox` process are forwarded to the in-container process, waited on,
and the real exit status is propagated — today SIGINT is silently swallowed and SIGTERM orphans a
live in-container process. `docker exec` has no signal proxy of its own, so the forwarding is done
by delivering the signal *inside* the container against a pid a shim records. The caller's `TERM`
is forwarded when set, on the `enter`/`attach` path as well as `user-exec`/`root-exec`.

See [`plan/phases/exec-transport-fidelity.md`](./phases/exec-transport-fidelity.md).

### Phase 7 — profile-declared mounts

Adds a first-class `mounts:` field to the profile schema, composed the same way `network.allow`
and the `skills`/`hooks`/`agents` object lists already are, so a profile declares the mounts it
needs instead of requiring a hand edit of the global, user-owned
`~/.config/ai-sandbox/volume-maps`. Covers the schema, `bin/profile-installer.js`'s validation and
merge, `src/volume-override.sh`'s emission, participation in the container-identity label set so a
changed `mounts:` list is not a silent no-op on the next `start`, and the spec/README documentation.

See [`plan/phases/profile-declared-mounts.md`](./phases/profile-declared-mounts.md).

### Phase 8 — mirror-mode container credentials

Gives mirror mode a working Claude Code authentication path that does not require `--clean`. The
phase **accepts and correctly places a token `flow-claude` already holds** in its own isolated
account store; it does not source one. `src/credentials.sh`'s Keychain extraction stays untouched
and `--clean`-scoped, because copying the host's live session into a container risks a
refresh-token collision that silently logs the host out. What remains is placement and its
constraints: an ephemeral per-instance `0600` file nested-bind-mounted over
`${HOST_HOME}/.claude/.credentials.json` (verified to work, including through Claude Code's own
refresh write), host-side writes that must be in place rather than rename-replace, a mount point
that must be pre-created to avoid leaving stray host state, teardown, and a fail-closed error when
no token is supplied. `CLAUDE_CODE_OAUTH_TOKEN` is the proven alternative transport.

See [`plan/phases/mirror-mode-credentials.md`](./phases/mirror-mode-credentials.md).

### Phase 9 — copy-on-write overlay ownership

Makes the copy-on-write `~/.config` overlay present the invoking host user's uid/gid, so a `0600`
host file is both readable inside the container and passes an owning-uid check. The mechanism —
mount with `metacopy=on` and `chown -Rh "${HOST_USER}:${HOST_USER}"` through it at container init —
is verified on the real image: ~1.6–1.9 s cold, a zero-byte upper, and non-destructive to both host
read-through and container-write isolation. `metacopy=on` is load-bearing for read-through and not
only for RAM, so the required retry-without-`metacopy` fallback must degrade to today's behavior
rather than chown a full-copy-up overlay. Two behaviors are documented as non-regressions rather
than fixed: a host file created after the pass reads `uid=0` until the next one, and a host atomic
rename-replace makes a file vanish inside the container (pre-existing overlayfs behavior, present
without any of this phase's changes). `--static-playground` is out of scope — followup `XZgW`.

See [`plan/phases/config-overlay-ownership.md`](./phases/config-overlay-ownership.md).

### Phase 10 — documentation updates

Reconciles `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` with what phases 5–9
actually shipped. Registered because the plan trips every item on the architectural-implications
checklist: phase 5 changes a public CLI contract, phase 7 changes spec-defined profile behavior and
adds tracked container-identity state, phase 6 adds a new in-image component, and phase 8 adds a
cross-cutting credential layer with a new per-instance artifact. Runs last, after 5–9 have merged.

See [`plan/phase-10-doc-updates/001-update-architecture-docs.md`](./phase-10-doc-updates/001-update-architecture-docs.md).

### Sequencing and parallelism

Phases 5 and 6 both touch the `user-exec` code path and are sequenced 5 → 6 to avoid two agents
rewriting the same dispatch arm; phase 5 is also the one with an external consumer waiting on its
contract. Phases 7, 8, and 9 are independent of 5, 6, and of each other — they touch
`bin/profile-installer.js` + `src/volume-override.sh`, `src/index.sh`'s compose assembly plus a new
per-instance credential artifact, and `docker/rootfs/etc/cont-init.d/02-overlay-config`
respectively, with `src/index.sh` as the only shared file and disjoint regions within it. Phase 8's
narrowed scope leaves `src/credentials.sh` untouched, which makes that independence cleaner than it
was. Once decomposed, 7 / 8 / 9 are parallel-eligible with each other and with the 5 → 6 chain.
Phase 10 depends on all of 5–9 and runs alone at the end.

## What shipped

### Phase 05 — Opaque Argv Passthrough For Forwarding Verbs

1. **Centralize The Forwarding-Verb Table** (`001-centralize-forwarding-verb-table.md`, tier `sonnet-med`) — Centralized the forwarding-verb set (user-exec, root-exec, plus the unrecognized-verb fall-through) into a new FORWARDING_VERBS table and is_forwarding_verb() predicate in src/options.sh, and refactored src/index.sh's dispatch to consult it, collapsing two separate elif arms into one. Verified zero behavior change via make build/make lint (both clean) and a targeted A/B git worktree comparison against unmodified HEAD for make test.unit, which showed the 7 failing examples are pre-existing and already tracked by followup Trit (a qecho/QUIET output-gating bug unrelated to CMD dispatch routing) - the exec/passthrough dispatch tests this task's change directly touches are all green.
   Commit `95d1226`, merged at `1dbfc124e6f7885479949930d8fcbf301bea8af0`.

2. **Restructure Option Parsing Around An Argv Passthrough Boundary** (`002-restructure-argv-grammar-boundary.md`, tier `opus-high`) — Restructured parse_options() in src/options.sh around a real argv-passthrough boundary: a new is_argv_passthrough_command() predicate (true for FORWARDING_VERBS members user-exec/root-exec, or any word not in PER_INSTANCE_COMMANDS - the unrecognized-verb docker-compose fall-through) gates all three verb-resolution sites so every token past the boundary is copied byte-for-byte into ARGS, never flag-matched. A literal -- is now a genuine universal end-of-ai-sandbox-options terminator honored in both Phase 1 and Phase 3. The Phase 1 prescan is bounded to --force/--yes|-y/--quiet|-q/--help|-h/--, with those four also accepted in Phase 3. A flag-looking token in the first operand slot now errors naming the violated boundary instead of a misleading invalid-sandbox-name message. 83 new unit examples added (all passing); the 7 pre-existing failures (followup Trit) are byte-identical to the task 001 baseline. make build and make lint both clean. Finalized grammar contract recorded in the task doc's new Status section for tasks 003/004/005 to consume.
   Commit `c677435`, merged at `03e663536069852fa5fa361e610c02ab47a7aa98`.

3. **Unit Coverage For The Argv Passthrough Boundary** (`003-unit-coverage-argv-boundary.md`, tier `sonnet-high`) — Task 002 already added 83 examples covering most of the argv-passthrough boundary's contract; read existing coverage first, then re-derived Requirements 1 and 4 independently from task 002's finalized grammar report and found two real gaps: (1) the full required-token-set proof was only run against user-exec - root-exec and the unrecognized-verb fall-through were only spot-checked, so added full parity tests for both; (2) the parameterized 10-verb matrix claimed coverage of both --quiet/-q and --help/-h short forms but only ever invoked the long forms - added 20 dedicated short-form examples plus -h positional tests, and a -q/-y non-consumption test after a forwarding verb. Verified genuinely-new-behavior tests fail against task 002's parent commit and pass on current code, while back-compat-preservation tests correctly pass on both. 482 examples total, 7 pre-existing failures unchanged (followup Trit). make build/lint clean.
   Commit `a1871d8`, merged at `27b2a2dcd3bf761d97d16d33d37477f3c8d81b60`.

4. **Integration Coverage For The End-To-End Argv Round Trip** (`004-integration-coverage-argv-round-trip.md`, tier `sonnet-high`) — Definitive answer for the flow-side plan: YES, flow-claude can pass a normal argv list to 'ai-sandbox <name> user-exec' (and root-exec), proven end-to-end against a real live container - the single-token zsh -c string marshalling workaround is no longer necessary. New test/integration/argv_passthrough_spec.sh (9 examples, all passing) proves: (1) byte-for-byte argv round trip through user-exec and root-exec for the full silent-swallow flag repertoire plus a literal --, using a bash -c printf probe (the container's uutils printf treats --help as its own flag, so a bare printf probe would have been unsound); (2) 'ai-sandbox <name> user-exec claude --help' no longer prints ai-sandbox's own help and genuinely reaches Docker's exec layer (claude not on PATH there directly - a separate, already-answered, explicitly out-of-scope zsh/PATH question, confirmed reachable via zsh -lc); (3) the 0/1/7/42/255 exit-status matrix propagates unchanged. make test.integration's full suite shows 16 pre-existing, environment-caused failures (no live network egress, no real host credentials/SSH-agent in the staged-HOME fixture, no docker-proxy reachability on this host) confirmed unrelated to argv/option-parsing and outside this task's scope.
   Commit `551ba5f`, merged at `31b0d06669e41f8fb44532ba92639e1d73cf3edb`.

5. **Document The Argv Passthrough Contract And Breaking Change** (`005-document-argv-contract.md`, tier `sonnet-high`) — Documented the finalized argv-passthrough grammar contract (forwarding-verb set, byte-for-byte passthrough boundary, universal -- terminator, loud-failure diagnostic, and the deliberate noun-grammar narrowing) in a new README CLI-reference subsection and in docs/architecture.md's Command-flow item 1, with the required explicit breaking-change callout and before/after example; no CHANGELOG file exists so that requirement was a no-op. The docs/architecture.md edit was kept strictly to the Phase 1/Phase 3 parse_options() paragraph per this task's own scope note, verified against phase 10's task doc to avoid overlap.
   Commit `8e65477`, merged at `357378588ff7618c85fe0680d8d77bbe2d0aa638`.

### Phase 06 — Exec Transport Fidelity: Signal And TERM Forwarding

1. **Design And Validate Signal-Forwarding Mechanics** (`001-signal-forwarding-design-spike.md`, tier `opus-high`) — Empirically settled the signal-forwarding contract against a real running ai-sandbox container: shim /usr/local/bin/sandbox-exec-shim (#!/bin/sh, mode 0755), pid-token via env var AI_SANDBOX_EXEC_PID_FILE (not argv), tmpfs /run/ai-sandbox/exec-pids:mode=1777 in the base compose file (tmpfs lists append across merged compose files - a size= or mode=0755 alternative was verified insufficient), signal delivery targets the process group (kill -sig -<pid>, pid-only orphans forked children) via one docker compose exec -T -u root call per signal with a bounded 100x20ms retry inside that exec, pid-file lifecycle with host-side cleanup and shim-side pruning, and traps for INT/TERM/HUP/QUIT. Full exit-status matrix (0/1/7/42/255/127/130/137), PTY fidelity, piped stdin, single-delivery in-band Ctrl-C, and nine out-of-band signal cases all verified correct with zero orphans against the reference implementation. Total happy-path cost +9ms. Five items flagged for tasks 003/004/005 to incorporate.
   Commit `7e3d115`, merged at `1d98bedb15321e03d9eca07d28e915604ff2cc21`.

2. **Forward Caller TERM On All Exec-Shaped Verbs** (`002-term-forwarding.md`, tier `sonnet-med`) — Added a shared term_forward_args() helper in src/utils.sh and applied it at both call sites named in the task doc (src/index.sh's user-exec/root-exec dispatch arm, and start_shell(), which backs enter/attach/create), so all four exec-shaped verbs now forward the caller's real TERM when set and degrade silently when it isn't. Discovered and worked around a real bash quirk (an absent $TERM is auto-defaulted to 'dumb' by bash itself at process start, so a genuinely unset $TERM cannot survive an exec boundary) - tests use TERM= (empty) rather than unset for full-script dispatch. Placed enter/attach TERM tests in start_shell()'s existing describe block rather than the exec/passthrough full-script block, since driving enter/attach through the full script triggers real network I/O that block's design explicitly disallows. make test.unit (491 examples, same 7 pre-existing unrelated failures) and make lint both clean, zero regressions.
   Commit `a6519af`, merged at `b702918424e05073fae47ed2cc04ac5d95347c4b`.

3. **Add In-Container Exec Signal Shim** (`003-container-exec-signal-shim.md`, tier `sonnet-high`) — Implemented the image-side exec signal shim per task 001's settled design contract: docker/rootfs/usr/local/bin/sandbox-exec-shim (new, #!/bin/sh, 0755), wired into docker/Dockerfile.base's chmod +x list plus a baked pid-dir fallback and the ai.sandbox.exec-shim="1" stale-container label (verified inert to running_config_matches()), and a mode=1777 tmpfs declaration in the base docker/docker-compose.yaml. Validated against a real Docker build/run on the live daemon: label, mode, tmpfs append-not-replace, pid-recording-equals-exec'd-pid (no wrapper indirection), argv fidelity (including -- and embedded-space args), and exit-code fidelity all confirmed empirically. make build/make lint both clean.
   Commit `23e35e3`, merged at `5f23c9ac532c4e9087951f5a13afc92d601186f9`.

4. **Trap And Forward Signals In The Host Exec Path** (`004-host-signal-trap-forwarding.md`, tier `opus-high`) — Implemented the host half of exec signal forwarding in src/utils.sh (forward_exec and friends) and rewired src/index.sh's user-exec/root-exec arm to it, per task 001's settled design note. Two deliberate, reasoned deviations: the task doc's proposed SIGINT/TTY gate is omitted (task 001 disproved its premise), and a pre-shim container takes a genuinely trap-free foreground exec (exec_direct()) rather than the design note's reference shape, since installing traps that cannot deliver would swallow the SIGTERM that today aborts the wrapper and turn a clean abort into a hang - a real defect found in the note's own reference implementation. container_has_exec_shim became a 0/1/2 exec_shim_label_state so the rebuild warning doesn't fire when the real problem is no container exists. make lint clean; make test.unit adds 21 examples with zero new failures (7 pre-existing unrelated failures unchanged from base commit). No ai-sandbox image existed on this host, so validated load-bearing mechanics (5 out-of-band signal cases, 126/127 backstop, pre-shim fallback, full exit-status matrix) end-to-end under real bash 3.2 with real signals against a scripted docker stand-in - every case delivered exactly once, no orphans, correct propagation. PTY/real-container confirmation remains task 005's job.
   Commit `ec99202`, merged at `5953c5f70b791908331c91abcf6971c59d249173`.

5. **Integration Coverage For Exec Transport Fidelity** (`005-exec-transport-integration-tests.md`, tier `opus-med`) — Added test/integration/exec_transport_spec.sh (20 examples) plus a standalone exec-signal-probe.sh harness, validating phase-06 tasks 002/003/004 together against a real, live container. All six signal scenarios ({PTY, no-PTY} x {INT->pid, TERM->pid, INT->pgrp}) deliver exactly once, propagate 130/143, and leave zero live or defunct processes in the in-container process group; the full 0/1/7/42/255/127/130/137 exit-status matrix propagates unchanged; TERM forwards through all four exec-shaped verbs and degrades silently when unset. Task 004's re-expressed 'claude --help' assertion (which it could not verify without a container) passes on the first real-container run, unchanged. make test.integration's 16 pre-existing failures were proven unrelated by a same-tree control run with the new spec excluded, which reproduced them identically. 5 consecutive runs of the new spec: 20/20 passing, no flakiness. make lint clean.
   Commit `18f2e77`, merged at `5c8cef3fd7453c09e4b8eac7d69886767b468af8`.

6. **Harden The Exec Signal Pid-File Rendezvous** (`006-harden-pid-file-rendezvous.md`, tier `opus-med`) — Hardened the phase-06 exec pid-file rendezvous on both sides, closing both major security findings. The shim now records '<pid> <start-time>' under set -C (noclobber/O_EXCL) and refuses an already-occupied path; the always-root delivery helper treats the pid file as untrusted input, requiring a plain regular file, a numeric <pid> <start-time> with pid > 1, a matching /proc start time, AND a process owned by the pid file's own owner (a uid-equality check added beyond the task's recommended approach, since start-time alone is forgeable from world-readable /proc - the uid check re-imposes in software the privilege bound that always-root delivery removes). Also guards against pid=1 (kill -sig -1 signals everything). Helper exits 3 (tampered) and 6 (symlink/non-regular) now warn distinctly; the 126/127 backstop's bare root test -e was replaced with a symlink-guarded probe. Image label bumped to a protocol version ('2') so pre-hardening containers degrade down the existing pre-shim path rather than failing on every signal. Verified empirically against live containers: 28 exec-transport integration examples (0 failures) including a live A/B proving the pre-hardening helper really did deliver a root SIGTERM to a root-owned process named by a user-owned pid file, and that the hardened code refuses this while still delivering untampered records. make build/lint/test.unit clean, same 7 pre-existing unrelated failures as base.
   Commit `a242229`, merged at `37ae7bc773f39374ba4b85bd515df331779080cb`.

### Phase 07 — Profile-Declared Mounts

1. **Specify The Profile Mounts Field** (`001-specify-mounts-field.md`, tier `opus-high`) — Specified the profile mounts: field end to end in docs/ai-sandbox-profiles-spec.md - entry shape {src, dst?, read_only?, optional?}, bounded ~/${HOME}-only expansion, hard-error-on-missing-src with an optional: opt-in, no local:/hash participation, JSON-blob to AI_SANDBOX_MOUNTS transport, ai.sandbox.mounts label, and a destination-keyed precedence rule across all four mount sources (volume-maps > profile mounts > dot-dir > file:// marketplace). Four live Docker/Compose checks grounded the design and corrected a load-bearing premise the plan carried: a same-destination collision does not fail at container create through Compose - it silently drops a mount, last-wins, which in the volume-maps-vs-marketplace case is a silent read-write to read-only downgrade. Three small implementation additions beyond the enumerated decisions (an optional: flag, a reserved-destination denylist, single-quoted YAML emission) flagged for manager approval.
   Commit `1bb498d`, merged at `82d346c31a4949991df9d6fff3906ce3bc80eaf0`.

2. **Implement Mounts In The Profile Installer** (`002-implement-mounts-in-profile-installer.md`, tier `sonnet-high`) — Implemented the mounts: field end-to-end in bin/profile-installer.js per task 001's finalized spec - schema validation, bounded ~/${HOME} expansion (no eval), src/dst resolution, character restrictions, destination-keyed composition merge with leftmost-wins and warn-on-conflict, missing-src hard-error, local:-detection exclusion, and JSON-blob transport - plus the two manager-approved additions (optional: true skip and the reserved-destination rejection list, including the exact-vs-subpath carve-out for ${HOME}/.claude/${HOME}/.config). Added 18 new unit examples and 20 fixture profiles. make lint and the new/pre-existing profile_installer_spec.sh suite fully green (46 examples, 0 failures); make test.unit carries the same 7 pre-existing, already-tracked failures in an unrelated file, confirmed via A/B swap not caused by this change.
   Commit `7a6fd88`, merged at `c6914dea23935f3973b443354add3dc1b36e417f`.

3. **Emit Declared Mounts In The Generated Compose Override** (`003-emit-declared-mounts-in-compose-override.md`, tier `sonnet-high`) — Wired AI_SANDBOX_MOUNTS from PROFILE_JSON in src/index.sh, then rewrote generate_volume_override() in src/volume-override.sh to process all four mount sources (volume-maps, profile mounts:, dot-dir auto-mounts, file:// marketplace auto-mounts) in destination-keyed precedence order via two new helpers (_vo_normalize_dst, _vo_claim_mount), fixing the pre-existing silent-collision-drop defect and single-quoting every emitted volumes: entry to close the latent ' #'-truncation bug. Empirically reproduced the pre-fix silent-downgrade shape before writing the fix. Also implemented and tested the spec's ${HOME}/.config overlay-shadow warning rule (a pickup beyond the explicitly-bulleted Requirements). Added 15 new unit examples; make test.unit and make lint green modulo the (at-the-time-still-present, since-fixed by a concurrent task) 7 pre-existing dispatch-test failures.
   Commit `9313d0b`, merged at `33abaae0998e210e3001d24ae69a92292f24c7c9`.

4. **Add The Mount Set To Container Identity** (`004-add-mounts-to-container-identity.md`, tier `sonnet-med`) — Added ai.sandbox.mounts as a container-identity dimension: the label is now emitted in docker-compose.yaml, read and compared (with :- defaults on both sides for pre-existing-container compatibility) in running_config_matches(), and confirmed - not assumed - that restore_saved_config() correctly leaves it untouched since mounts is profile-only and re-derives itself on a bare start. Also implemented the task's optional ask: a Mounts: section in ai-sandbox detail's human and --json output. Added targeted unit coverage for both the identity-comparison logic and the new status display; make test.unit (591 examples) and make lint both green with zero failures.
   Commit `78f017b`, merged at `f67dc25c0bbbf8d83bfcd6610fc01266eaa2be23`.

5. **Integration Coverage For Declared Mounts** (`005-integration-coverage-declared-mounts.md`, tier `sonnet-high`) — Added test/integration/declared_mounts_spec.sh, proving the phase-07 mounts: mechanism end-to-end against a real container: presence at destination, a genuine read-write bind (container write visible on host), and kernel-enforced read-only rejection - all 6 examples pass cleanly both standalone and inside a full make test.integration run. The full suite itself does not exit 0, but every one of its 15 failures sits in pre-existing, previously-untouched spec files with an airtight scope argument (this diff adds one file and edits nothing else) plus independent followups.yaml corroboration (AQag and the qecho-pollution entry) that the suite was already broken as a whole before this task. make lint clean.
   Commit `bc254a7`, merged at `fb1a6e28a067802f9ed5c4b003f306d9debecd7d`.

6. **Document Declared Mounts And Report The Flow Profile Shape** (`006-document-declared-mounts.md`, tier `sonnet-med`) — Rewrote README.md's Declaring additional mounts section to lead with the profile mounts: field, demoting ~/.config/ai-sandbox/volume-maps to the machine-local escape-hatch role and cross-linking the spec's four-source precedence section. Reconciled docs/ai-sandbox-profiles-spec.md against tasks 002-005's actual shipped code by direct source inspection and found it already accurate - no spec edit needed. Flow-side hand-off deliverable stated: a Flow profile should declare mounts: [{src: /Users/zane/.local/share/sdlcforge-flow-source}] (read-write, identity destination) since the existing :ro marketplace auto-mount cannot express what 11-flow-tools-provision needs.
   Commit `868d6eb`, merged at `ca2e3ca3e8f07b7cbb1162fc1d3623c5ec644737`.

7. **Harden The Reserved-Destination Check Against Filesystem Aliases** (`007-harden-reserved-destination-check.md`, tier `opus-high`) — EMPIRICALLY CONFIRMED EXPLOITABLE, and stronger than the review's medium confidence: reproduced end-to-end through the real docker compose path against a live container. /var/run is a symlink to /run in the real ai-sandbox image; a declared mount at /var/run/ai-sandbox/x is created by runc at the reserved /run/ai-sandbox/x, stacking on top of and shadowing the SSH-agent socket and the phase-6 exec-pid tmpfs, and docker compose does not dedupe the two entries (target strings differ literally) so the bypass survives the real emission path. Hardened bin/profile-installer.js with a CONTAINER_DIR_SYMLINKS table (/var/run->/run, /var/lock->/run/lock) built from an exhaustive audit of the image's actual directory symlinks (confirmed /var/run is the only one aliasing a reserved path), driving reservedMountDestination(dst) which tests both the literal and symlink-resolved destination against RESERVED_MOUNT_PREFIXES generically (not hardcoded to /run). Added 3 new fixtures/tests, 2 of which fail pre-hardening and pass post-hardening (verified via A/B), 1 negative control confirming /var/run/myapp is still accepted. Also completed the batched docs/architecture.md currency fix (four-source precedence, ai.sandbox.mounts label) and a task-caused-drift update to the spec's reserved-destinations contract. make build/lint/test.unit all clean (612/0).
   Commit `584c2fe`, merged at `1577a962512f24ae422ddba3f05861ff5100460f`.

### Phase 08 — Mirror-Mode Container Credentials

1. **Token Intake And Transport Decision** (`001-token-intake-and-transport-decision.md`, tier `opus-high`) — Empirically settled mirror-mode credential intake and transport. Requirement 1: confirmed the file-based claude setup-token route works, with the correct claudeAiOauth JSON shape (refreshToken must be null, not empty string, per the logged-out predicate in claude's own bundle). Requirement 2: chose transport A2 (nested single-file bind at the machine-default ~/.claude/.credentials.json path) over A1 (env-var-relocated CLAUDE_SECURESTORAGE_CONFIG_DIR), because A1 is verified to break under flow-claude's own credential-isolation mechanism (it deliberately empties/redirects that same env var for token-free and account-branch launches, which would make an in-container flow-claude find no credential). Requirement 4: defined the input contract as AI_SANDBOX_CLAUDE_TOKEN_FILE=<path> (never a raw token in argv/env), validated via awk without ever touching a shell variable, with jq --rawfile writing the artifact. New src/claude-credentials.sh module, wired into src/index.sh's dispatch (gated on CLEAN_SLATE != true, with a warn-and-skip on --clean). 34 new unit examples, all passing; make lint/build clean; no-input invocation produces byte-identical docker compose config output; fail-closed on malformed/missing token with no docker compose invocation at all.
   Commit `ff36fe8`, merged at `7263460eec5594019505754f8f8de14ee8594b6a`.

2. **Credential Compose Wiring** (`002-credential-compose-wiring.md`, tier `opus-med`) — Wired task 001's staged credential into mirror mode as docker/docker-compose.claude-credentials.yaml, a nested single-file bind stacked on mirror-claude.yaml, leaving the clean-slate arm byte-identical. Implemented both constraints task 001 handed forward: ensure_claude_credentials_mount_point() pre-creates the host mount point empty at 0600 (never touching an existing file), and both binds are deliberately read-write (parent dir needed for refresh staging, file needed for the rename-EBUSY-fallback in-place rewrite). Verified end-to-end against a real container under a staged HOME: exactly one path differs in docker compose config, bind lands rw at the machine-default credential path, in-container rewrite lands in the per-instance artifact not the host's ~/.claude, no token in docker inspect or /proc/1/environ, and after teardown the host holds the pre-created 0600 mount point rather than a Docker-created 0644 stray. 18 new unit examples all pass; make lint/build clean.
   Commit `729eddb`, merged at `9d6676454d43f07f2ca0300265b42845dc640cd6`.

3. **Credential Lifecycle And Teardown** (`003-credential-lifecycle-and-teardown.md`, tier `sonnet-high`) — Resolved both design concerns task 002 flagged. Cross-instance teardown race: solved via a running-instance check (docker ps filtered on ai.sandbox.managed + ai.sandbox.claude-credentials labels, self-excluded) rather than refcounting - Docker's own running set is the refcount, crash-free with no new host state to leak. Second safety gate: implemented as four gates before removing the credential mount point - marker exists and names an absolute path read FROM the marker (never re-derived from $HOME), still a regular file (not symlink/directory), still zero-length, and no other credentialed instance running. New claude_credentials container-identity dimension (11th config-record field, ai.sandbox.claude-credentials label) so a flagless restart after intake doesn't trigger a recreate prompt. Verified live end-to-end including a real two-concurrent-instance scenario: instance B started second found the mount point present and wrote no marker; deleting marker-holder A while B ran left the shared mount point intact and only removed A's own state; deleting B afterward cleanly removed only B's. make test.unit 653/0 (up from 609/0 baseline - the earlier-tracked 7 failures are already gone on this branch). Clean-slate and mirror-without-credential paths byte-identical to baseline. make lint/build clean.
   Commit `04551cc`, merged at `9c4a1f63e8c2cae2be3209a6dbdfbc1a0e1ae9cf`.

4. **Mirror-Mode Auth Integration Coverage** (`004-mirror-mode-auth-integration-coverage.md`, tier `sonnet-high`) — Added test/integration/mirror_mode_auth_spec.sh (three-layer coverage: fake-token wire proof via a local in-container HTTP sink, an opt-in real-completion layer gated on AI_SANDBOX_TEST_CLAUDE_TOKEN, and a no-credential regression/stray-file guard) plus its supporting sink script; src/ and docker/ untouched. Standalone and full-suite runs of this file both passed (12/12, 1 expected skip since no real token was available); make lint/build/test.unit all green (657/0). make test.integration's full-target exit is non-zero due to 16 pre-existing, environment-specific failures in unrelated files (network egress, docker-socket-proxy, Keychain, SSH agent) - none touched by this task.
   Commit `841eec9`, merged at `3b6972a90789ce10c4a3ec187c1db5e93257e06c`.

5. **Credential Transport Documentation** (`005-credential-transport-documentation.md`, tier `sonnet-high`) — Documented phase 8's shipped mirror-mode credential mechanism: a new README section states the at-rest tradeoff (per-instance plaintext token, separate-accounts-by-design, transient host-side refresh exposure, --clean interaction, ANTHROPIC_API_KEY precedence) and links to a comprehensive docs/architecture.md mechanism section covering intake, artifact shape, write-in-place contract, compose fragment selection, the EBUSY-fallback rationale (pinned to Claude Code 2.1.261), the rejected A1 alternative, the mount-point/stray-file hazard, the container-identity label, the config-record dimension, and the full teardown story including the cross-instance left-behind-permanently outcome. Also corrected the pre-existing 'ten fields'/'nine labels' enumerations to eleven/ten. make lint clean.
   Commit `9b62275`, merged at `7c0d0efee6dcac125f7faca57d51bc9d469e3307`.

### Phase 09 — Copy-On-Write Overlay Ownership

1. **Metacopy Overlay Ownership** (`001-metacopy-overlay-ownership.md`, tier `sonnet-high`) — Implemented the three-arm mount ladder (metacopy=on -> chown -Rh; fallback plain mount -> warn, no chown; both fail -> existing warn-and-continue) in docker/rootfs/etc/cont-init.d/02-overlay-config, per the task doc's reference procedure. Verified live against a real built image: metacopy=on mounts, presents host uid/gid, keeps the upper at zero bytes, preserves read-through and write isolation, and the fallback arm correctly skips the chown with no copy-up at all. make test.integration's two named at-risk checks (sandbox-volumes clean-status and container_boot_spec.sh) both passed; the suite's other 16 failures are pre-existing environmental gaps unrelated to this one-file change. make lint clean.
   Commit `18186a6`, merged at `ada1aa346145f283133fd0dd7b3b7b3226c933a0`.

2. **Sandbox Volumes Reown Verb** (`002-sandbox-volumes-reown-verb.md`, tier `sonnet-high`) — Added a sandbox-volumes reown [<path>] verb (_overlay_is_metacopy() gate + cmd_reown(), wired into usage()/main()) to re-run the boot-time ownership pass on demand for the after-boot-file residual case task 001 left open. Verified live end-to-end: no-path and scoped-path reown, out-of-registry refusal, metacopy-gate refusal and skip on --static-playground's playground overlay, upper-stays-empty, read-through/write-isolation survival, fast idempotent re-run. make test.integration passes unchanged against task 001's own baseline (16 pre-existing environmental failures, identical set). make lint clean.
   Commit `4c7d047`, merged at `fa572c518fd6e9130a396e652ddc2c798208485f`.

3. **Overlay Ownership Integration Coverage** (`003-overlay-ownership-integration-coverage.md`, tier `sonnet-high`) — Added test/integration/config_overlay_ownership_spec.sh (16 examples), a dedicated-instance integration spec asserting phase 9's behavioral goal (0600/0700/symlinked host ~/.config fixtures read correctly as the mirrored host user) paired with metacopy=on/zero-copy-up mechanism guards, read-through/write-isolation preservation checks, and task 002's reown verb coverage. Confirmed non-vacuous by reverting task 001's fix, rebuilding, and observing the spec fail before restoring and re-confirming a clean pass. No production code touched; container_spec.sh untouched. make test.integration shows only the same pre-existing environmental failures already documented (one fewer than the prior 16-failure baseline). make lint clean.
   Commit `594d83e`, merged at `caf4735bc132b4c91fc5bc8056f147ea687e56df`.

4. **Document Config Overlay Ownership** (`004-document-config-overlay-ownership.md`, tier `sonnet-high`) — Documented phase 9's shipped config-overlay-ownership mechanism (metacopy=on mount ladder, boot-time chown -Rh pass, retry-without-metacopy fallback, non-fatal chown-exit handling, the reown verb and its metacopy=on gate) in both README.md and docs/architecture.md. Added the four known-limitations caveats including the new stale-cached-overlay-size quirk handed off from tasks 002/003, documented as a variant of the existing atomic-rename-replace caveat, plus the --static-playground unfixed-defect statement (followup XZgW). No divergence found between shipped code and the plan's phase summary. make lint clean.
   Commit `ff85a92`, merged at `e0eab76b3731fe4335ec244dcd32ac312dd759e1`.

### Phase 10 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Final holistic reconciliation pass across phases 5-9's documentation, verified directly against merged source (src/options.sh, src/utils.sh, bin/profile-installer.js, src/index.sh, docker/rootfs/etc/cont-init.d/02-overlay-config) rather than trusting prior task reports. No docs/architecture.md edit was needed - each phase's own incremental doc task had already updated it accurately and completely. Only in-scope fix: added language tags to 4 pre-existing (pre-plan) code fences missing them, per this task's own Validation criterion. This is the final task in the entire ai-sandbox side of the federated flow-claude-ai-sandbox plan (phases 5-10 complete).
   Commit `8186273`, merged at `eb365729eaed67f5e570375e54e615f26ce07579`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`Oe6b`** — **Minor process note: the task doc's own Metada** — [phase-02-doc-updates/001-update-architecture-docs.md] Minor process note: the task doc's own Metadata lines named role_doc: architect-cloud.md and task-procedure: update-architecture-docs/SKILL.md, differing from the architect-backend.md role and implement-task-only skill chain actually dispatched. The agent additionally consulted the task-doc-named update-architecture-docs/SKILL.md procedure on its own initiative since the task doc's own Purpose and scope named it. No impact on output quality, but worth checking whether task-doc authoring and dispatch role-derivation are drifting apart for this task type.

- **`t1on`** — **README.md's Network access section documents** — [phase-02-doc-updates/001-update-architecture-docs.md] README.md's Network access section documents --allow-egress in prose but has no equivalent coverage for --add-host (pre-existing convention gap, not a regression) — candidate follow-up doc task, out of this task's scope (docs/architecture.md and docs/ai-sandbox-profiles-spec.md only).

- **`edL3`** — **Pre-existing defect (predates this plan, sinc** — Pre-existing defect (predates this plan, since at least ecbf143): src/index.sh's unrecognized-verb fall-through to docker compose never passes ${CMD} itself, so e.g. 'ai-sandbox <name> logs -f' produces a dangling '-f' with no subcommand, and 'ai-sandbox <name> up' produces no subcommand at all. Not touched by this task (out of file scope), but directly relevant to task 004's integration round-trip coverage of the unrecognized-verb leg, which will hit it.

- **`V8Za`** — **Deliberate grammar narrowing: the four presca** — Deliberate grammar narrowing: the four prescan flags (--force/--yes|-y/--quiet|-q/--help|-h) are no longer accepted inside the two-word noun grammar (e.g. 'ai-sandbox instances --force ls' now errors) because the noun grammar has no promotion step to recover a displaced sub-verb. Every other flag already behaved this way there. Documented in src/options.sh's header and pinned by a test; task 005 should carry this into the published docs as-is unless the manager wants it restored (which would need a new per-branch flag-consuming step).

- **`GA6S`** — **make test.integration's full run has 16 pre-e** — make test.integration's full run has 16 pre-existing failures and 14 warnings unrelated to argv passthrough, confined to specs this task did not touch: real network egress unavailable to containers on this host (web_search_spec.sh, network_allow_spec.sh, allow_egress_spec.sh, container_spec.sh firewall block), no real host credentials/SSH-agent in the staged-HOME fixture (clean_container_spec.sh credential injection, container_spec.sh SSH-agent-forwarding), and docker-socket-proxy specs failing for an apparent docker-in-docker/proxy-reachability limitation on this host. Inspected each category's failure output - none mention option parsing, argv, or the forwarding boundary. This looks like a genuine environment-provisioning gap on this particular host rather than a code defect; out of scope to fix here.

- **`m6AP`** — **Task agent used git stash in worktree** — [fix-unrecognized-verb-cmd-forwarding, ad-hoc simple-task fix] The dispatched agent used `git stash`/`git stash pop` inside its task worktree (worktrees/task/fix-unrecognized-verb-cmd-forw) to establish a pre-change baseline for make test.unit, directly contradicting this repo's own CLAUDE.md instruction: "Never use git stash inside a task worktree" (shared .git directory across concurrent Flow worktrees means a stash can leak into or be clobbered by a different concurrently-running worktree's uncommitted WIP). The agent self-reported this deviation. Verified post-hoc by the manager: stash list is empty, the task worktree is clean and committed at fc17527, the plan worktree and main checkout are both clean at their expected tips — no corruption occurred this time, but the risk pattern remains and this project has already suffered at least one real data-loss incident from a similar concurrent-git-worktree race during this same plan's decomposition phase. Consider reinforcing this instruction more prominently in the implement-task/dispatch-simple-task procedures (e.g. an explicit reminder in the dispatch prompt) so task agents don't reach for git stash when establishing a baseline comparison.

- **`TfdZ`** — **Two docs orphaned from README link chain** — [phase-review, phase-05-exec-argv-passthrough, link-chain structural check] Two project docs are not reachable from README.md's link chain: root-level `next-steps.md` (appears to be an older, possibly-superseded duplicate of `docs/next-steps.md` — last touched by pre-2026 commits like "reorganize code and prep for release") and `profiles/README.md` (already has a separate content-gap followup tracked, but is also structurally unlinked from the main README). Neither predates or was touched by phase 5's diff. Needs a decision: link them from README.md (if still current/relevant), or remove the stale root `next-steps.md` if it has been fully superseded by `docs/next-steps.md`. Not fixed immediately since it requires an editorial call on which of these files is still authoritative.

- **`x1LQ`** — **Requirement 3's premise in task 004 is empiri** — Requirement 3's premise in task 004 is empirically false: docker CLI puts the host terminal in raw mode during an exec, so a terminal Ctrl-C never reaches the host launcher's trap at all - gating out-of-band SIGINT on a TTY check would buy nothing and would break the case flow-claude needs (supervisor cancelling a sandboxed session). Task 004's requirement bullet 4 needs re-reading against the design note before implementation - carrying this forward into task 004's dispatch.

- **`Z7po`** — **Task 003's scope grows by one line: LABEL ai.** — Task 003's scope grows by one line: LABEL ai.sandbox.exec-shim="1" in docker/Dockerfile.base, the stale-container detector (inert to running_config_matches(), triggers no recreate prompt); the 126/127-plus-no-pid-file discriminator stays as mandatory backstop (126 = non-executable shim, distinct from 127) - carrying this forward into task 003's dispatch.

- **`m3mX`** — **Task 005 has three hard integration-test harn** — Task 005 has three hard integration-test harness constraints that would otherwise produce false failures: (1) `ai-sandbox ... user-exec ... &` from a non-interactive shell inherits SIGINT as SIG_IGN and can never be trapped - tests must use `set -m` or a PTY; (2) a pgrp-signal test needs the wrapper to actually be a group leader; (3) forwarded SIGQUIT does not terminate zsh -c consistently (SIGHUP yields 1 under a PTY, 129 without) - assert delivery/no-orphans, not a specific disposition. Carrying this forward into task 005's dispatch.

- **`Xb53`** — **A materially simpler alternative (discovering** — A materially simpler alternative (discovering pid via /proc/*/environ with an env marker, needing no shim/tmpfs/pid-file/rebuild) was measured (~48ms) but not adopted because it requires the discovery exec to run as the same user as the target (no CAP_SYS_PTRACE by default) - documented in the note's appendix as a scope option, not an open question; the shim remains the normative contract.

- **`Kvl8`** — **Incidental: this host's cached ai-sandbox ima** — Incidental: this host's cached ai-sandbox images (profile-*-homed268276c, 5 variants, built ~1h before this task) carry HOST_HOME pointed at the integration suite's staged test home rather than the operator's normal HOME - harmless for this spike, informational only.

- **`mAgz`** — **Validation's cleanup step (ai-sandbox <name>** — Validation's cleanup step (ai-sandbox <name> clean) deleted all pre-existing ai-sandbox:profile-* image tags on this host (5 of them), not just the validation instance's own - this is documented, pre-existing CLI behavior (clean removes all ai-sandbox:* images), not something this task changed, but a real side effect of running real-Docker validation on a shared daemon. No other ai-sandbox container was running at the time; BuildKit layer cache is intact so affected profiles should rebuild quickly, but worth noting for future tasks doing live-Docker validation on this shared host.

- **`XXtR`** — **Task 004's src/index.sh dispatch-arm diff sho** — Task 004's src/index.sh dispatch-arm diff should compose cleanly with this task's 3-line addition (term_forward_args call + one wrapped line splicing TERM_FORWARD_ARGS) directly adjacent to the existing docker compose exec line - noted for task 004's dispatch.

- **`ihW6`** — **This task edited test/integration/argv_passth** — This task edited test/integration/argv_passthrough_spec.sh's 'claude --help' assertion (re-expressed to check stderr contains 'claude' + exit 127, since the shim now intercepts the OCI exec and changes which layer reports 'not found') but could not verify this against a live container (none exists on this host) - task 005 should confirm this assertion on its first real-container run, since task 005 is the integration-test task that will actually build and run against a live image.

- **`zcfP`** — **While iterating, a shellspec --focus invocati** — While iterating, a shellspec --focus invocation was mistyped without a file argument and briefly ran the project's full default spec set (including destructive tests) before being killed ~2 min in - built 3 ai-sandbox:profile-* images (normal cached artifacts) and untagged the destructive suite's own fixture images; no containers left running, no user data touched, but a handful of ai-sandbox-*_firewall-handshake volumes exist that could not be distinguished as pre-existing vs. from this run. Flagging for awareness/cleanup, not urgent.

- **`S6yV`** — **Behavior change worth knowing for task 005's** — Behavior change worth knowing for task 005's integration harness: user-exec with no trailing command now reaches the shim, which prints 'sandbox-exec-shim: no command given' and exits 2, where previously docker compose exec reported its own arity error - both are errors but text/code differ.

- **`Nhw6`** — **Minor, contract-conformant observation not ac** — Minor, contract-conformant observation not acted on: signal delivery and pid-file cleanup use -u root for both user-exec and root-exec per task 001's explicit contract (needed for root-exec cleanup under the sticky-bit tmpfs); -u ${HOST_USER} would suffice for user-exec specifically, but this was left as designed.

- **`gr6G`** — **make test.integration does not pass as a whol** — make test.integration does not pass as a whole on this host (16 failures + 14 warnings, all pre-existing/environmental - network-egress curl timeouts and clean_container credential-injection, confirmed unrelated via control run) - the same category of pre-existing environment gap already flagged by task 004 in phase 5. Not touched, per scope.

- **`oJjY`** — **Three ai-sandbox:profile-*-homeddb6abe4 image** — Three ai-sandbox:profile-*-homeddb6abe4 images present on this host at task start were gone by end of work; nothing this task ran can account for it (no integration spec removes images, no Untagged/Deleted log lines) - likely a concurrent worktree/agent or Docker Desktop builder GC on this shared host. Flagging in case a sibling task reports a surprise rebuild.

- **`kgsa`** — **Pre-existing *_firewall-handshake volumes rem** — Pre-existing *_firewall-handshake volumes remain on the host (docker-proxy-88221-1, flow-research-tmp2, multi-capability-93938-1, web-search-4091-1, web-search-98855-1) - present before this task started, not this task's to remove.

- **`FELG`** — **Deliberately not covered (outside this task's** — Deliberately not covered (outside this task's Requirements): the user-exec-with-no-trailing-command edge case (shim now yields 'no command given'/exit 2) - confirmed expected per task 004 but not asserted anywhere in the suite.

- **`3Q5E`** — **Existing running instances lose signal forwar** — Existing running instances lose signal forwarding until rebuilt (the image label bump from '1' to '2' means a pre-hardening container degrades to unshimmed direct-exec with the existing 'rebuild' warning) - this is the phase's own documented upgrade path but is a user-visible consequence worth mentioning in phase 10's doc-updates/release notes.

- **`VAEO`** — **Two of the eight new integration hardening te** — Two of the eight new integration hardening test cases (read-wrong-starttime, read-foreign-uid) do not discriminate against the base commit for an unrelated reason (base helper's single-variable read already treats the two-field record as malformed) - still meaningful as regression guards against a future implementation that records the binding but doesn't check it, but flagged for honesty since the task's Validation asked for tests that fail pre-hardening.

- **`eWd2`** — **Full make test.integration was not run; targe** — Full make test.integration was not run; targeted exec-transport and argv_passthrough_spec.sh subsets were run against a real live container per the task's own validation wording.

- **`vALj`** — **IMPORTANT for task 003's dispatch: both this** — IMPORTANT for task 003's dispatch: both this task's original doc and task 003's doc state the pre-existing cross-source mount collision is one Docker rejects at container create. Empirically this is false - through the Compose path the collision is a silent last-wins drop, and in the volume-maps + file://-marketplace case the survivor is the marketplace's :ro entry (a silent read-write to read-only downgrade). Task 003's 'empirically confirm the current failure mode' requirement should be read as confirming the silent-drop shape, not a create-time error.

- **`LIGM`** — **Design additions beyond the Requirements' enu** — Design additions beyond the Requirements' enumerated decisions, approved by the manager for tasks 002/003 to implement: (a) an optional: true per-entry flag (warn-and-skip on missing src rather than hard error); (b) a reserved-destination rejection list in profile-installer.js (/run/ai-sandbox, /mnt/ai-sandbox, /var/lib/ai-sandbox-rw, /var/lib/ai-sandbox-overlay, /var/lib/ai-sandbox-firewall prefixes, plus exact ${HOME}/.claude and ${HOME}/.config) - needed because ${GENERATED_COMPOSE} is appended to COMPOSE_FILES after every base/overlay file, so an unguarded declared mount would silently replace the SSH-agent socket, firewall handshake volume, or ~/.claude/~/.config identity mounts; (c) single-quoted YAML emission in generate_volume_override(), which also fixes a latent pre-existing bug (an unquoted volume-maps/dot-dir/marketplace path containing ' #' truncates and Compose reinterprets the remainder as an anonymous named volume).

- **`Vkzo`** — **Stale line references found in sibling task d** — Stale line references found in sibling task docs (not caused by this task, drift from phases 5/6): task 004 cites src/utils.sh:840-862 for running_config_matches() - now at 1195-1238; task 003 cites test/unit/ai_sandbox_spec.sh:3039+/~2987-3150 for generate_volume_override() describes - now at 3879-4010+ (plus a second block in test/unit/plugin_preflight_spec.sh:66+); task 006 cites README.md 'around line 110' - now at 146. Will be corrected in each task's dispatch context.

- **`EU72`** — **Deliberate, documented limitation: ai.sandbox** — Deliberate, documented limitation: ai.sandbox.mounts carries only the declared mounts: set, so drift from the other three sources (a new ~/.<plugin> dir, a hand-edited volume-maps, a changed file:// path) stays outside container identity - unchanged from today's behavior, now explicitly scoped. Candidate followup if broader identity coverage is wanted later; not required by this phase.

- **`IK8y`** — **Hand-off input for task 006 / the flow-side p** — Hand-off input for task 006 / the flow-side plan (design-level, task 006 owns the verbatim deliverable): a Flow profile should declare mounts: [{src: /Users/zane/.local/share/sdlcforge-flow-source}] - read-write by default, identity destination, no read_only key - which the existing :ro marketplace auto-mount cannot express, since 11-flow-tools-provision builds flow-mcp into that checkout.

- **`1r97`** — **New finding for task 002/004: after the boot-** — New finding for task 002/004: after the boot-time chown pass has already metadata-copied-up a file, a subsequent host-side in-place edit to that same file is read through correctly by cat/normal reads, but the file's cached stat size on the overlay side stays frozen at the copy-up-time value (confirmed reproducible: edited a probe file 14->24 bytes on host, cat returned new 24-byte content, but stat -c %s kept reporting 14 indefinitely). Because sandbox-volumes status/diff -qr appears to rely on that stale size for its own comparison, this manifests as sandbox-volumes status reporting spurious 'drift' for a file whose actual content is unchanged - a false positive distinct from genuine container-side-write drift. Variant of the already-documented 'lower must not change underneath the mount' overlayfs contract violation (same family as the existing atomic-rename-replace caveat), manifesting as stale metadata rather than a vanished file. Does not cause a false positive in the base case the existing test covers (metadata-only copy-up alone, no subsequent lower-side edit) - only appears once a post-copy-up host edit lands. Out of this task's one-file scope; flagging for whichever of tasks 002/004 covers sandbox-volumes behavior/documentation.

- **`DFR8`** — **Design judgment call worth a ruling: when a d** — Design judgment call worth a ruling: when a destination-keyed merge across composed profiles has a losing duplicate, and the winning (leftmost) entry is later dropped as an optional:true missing-src, the dst is simply absent from output rather than re-opened to the next profile's competing declaration. Not explicitly addressed by task 001's spec merge-rule table; documented in this task's Status section. Worth a one-line ruling in a future spec revision or task 003 if the manager wants the alternative (re-opening to the next profile's declaration).

- **`hpj2`** — **Task 002 input note: this task's module expor** — Task 002 input note: this task's module exports only AI_SANDBOX_CLAUDE_CREDENTIALS_FILE. Task 002 still owns two remaining transport-A2 constraints not implemented here: pre-creating the mount point in the mirrored ~/.claude (else Docker leaves a stray 0644 file on the host) and keeping the mirrored ~/.claude writable (never :ro).

- **`0gsl`** — **Minor, unfixed edge case: if jq fails after v** — Minor, unfixed edge case: if jq fails after validation, the artifact would already have been truncated by the shell redirection. Practically unreachable (inputs are validated, --argjson is program-controlled) but flagged as a real if remote edge on a live bind source.

- **`hwNZ`** — **flow-side prerequisite confirmed and sharpene** — flow-side prerequisite confirmed and sharpened: an in-container flow-claude token-free launch (CLAUDE_SECURESTORAGE_CONFIG_DIR=) authenticates correctly from the bind-mounted file only because transport A2 was chosen over A1 - if the transport is ever revisited, this compatibility is the first thing to re-check.

- **`ZMDN`** — **Task 001's documented status/diff stale-cache** — Task 001's documented status/diff stale-cached-size quirk (a metadata-copied-up file's overlay-side stat size can stay frozen after a later host in-place edit, causing spurious sandbox-volumes status/diff drift) is not addressed by this task (out of its file-scope: only usage()/main()/reown were touched). Recorded in the task doc's own Status section for task 003/004 to pick up.

- **`TVNd`** — **Unprompted observation on the untouched playg** — Unprompted observation on the untouched playground overlay: a stat-reported uid on one playground file drifted from 0 to the host uid between two checks with no reown command having touched it - consistent with already-documented virtiofs/overlayfs guest attribute-cache non-determinism (plan/notes/config-overlay-uid-root-cause.md), not a defect introduced by this change. Informational only, no action requested.

- **`4wGw`** — **IMPORTANT for task 003's dispatch: cross-inst** — IMPORTANT for task 003's dispatch: cross-instance teardown race - all instances share the one host path ${HOME}/.claude/.credentials.json; the first instance to start creates it and holds the only marker, later instances find it present and write none, so the marker-holder can tear down while another instance is still live. Consequences bounded but needs a deliberate decision in task 003 (a running-instance check or cross-instance refcounting).

- **`0euH`** — **IMPORTANT for task 003's dispatch: a second s** — IMPORTANT for task 003's dispatch: a second safety gate is needed on removal beyond checking the marker - the marker attests ai-sandbox CREATED the file, not that its current content is disposable. Between creation and teardown the user may run claude on the host, writing a real credential to that exact path. Teardown must also require the mount point file is still empty (zero bytes) before removing it, and should read the mountpoint path from the marker rather than re-deriving it from a possibly-different HOME.

- **`a46K`** — **Task doc references a non-existent 'Requireme** — Task doc references a non-existent 'Requirement 8' (Requirement 6 says 'Verify this mechanically (Requirement 8)' but requirements stop at 7) - minor doc correction worth making.

- **`Inni`** — **For task 005 (documentation): ANTHROPIC_API_K** — For task 005 (documentation): ANTHROPIC_API_KEY precedence is now stated in the fragment header and warned about at runtime, but not yet in README.md/docs/architecture.md; the fragment header is currently the only place the read-write/EBUSY dependency on Claude Code 2.1.261 is recorded outside src/claude-credentials.sh.

- **`Bw8c`** — **Pre-existing, unrelated to this task: 7 faili** — Pre-existing, unrelated to this task: 7 failing unit examples at this worktree's start-of-task baseline (assert on qecho stdout suppressed by QUIET=1) - this was cut before a concurrent task's fix for this exact issue merged; will resolve on the next pull-forward. This task's own new examples deliberately assert only on stderr/docker-argv/filesystem state so they're unaffected.

- **`lzHw`** — **Environment note, not investigated: first smo** — Environment note, not investigated: first smoke-test attempt with a fresh XDG_CACHE_HOME hit a curl 404 re-downloading a build tool (unrelated to this task, a stale tool-version URL); re-running against the staged home's existing tool cache succeeded.

- **`osD2`** — **Task 001/002's documented sandbox-volumes sta** — Task 001/002's documented sandbox-volumes status/diff stale-size quirk is not naturally exercised by this new spec (deliberately never calls status/diff, since that coverage lives in container_spec.sh which this task must not disturb) - no regression-avoiding test added here since it would require touching container_spec.sh's sandbox-volumes Describe, out of this task's one-file scope. Left for task 004 to document.

- **`j8xZ`** — **The virtiofs/overlayfs guest attribute-cache** — The virtiofs/overlayfs guest attribute-cache non-determinism task 002 flagged surfaced again during the deliberately-vacuous verification check (one assertion passed unexpectedly on the unfixed image's first run, then failed cleanly on a second run) - a pre-existing platform quirk, not a defect in this task's coverage, noted for visibility only.

- **`tPCZ`** — **make test.integration does not exit 0 as a wh** — make test.integration does not exit 0 as a whole - not new or caused by this task, already tracked in followup AQag (stale CLI grammar vs current dispatch grammar in docker_proxy_spec.sh/clean_container_spec.sh/lifecycle_spec.sh). The new spec's own contribution is fully green.

- **`W4df`** — **New data point for followup AQag's family of** — New data point for followup AQag's family of issues: network_allow_spec.sh's two 'user-exec --profile .../--add-marketplace ...' examples now fail with 'sandbox-exec-shim: exec: --profile: not found' - the spec file is unmodified from phase-03, but its invocation shape places --profile/--add-marketplace AFTER user-exec, which phase 5's new argv-passthrough boundary now correctly treats as opaque passthrough to the inner command rather than ai-sandbox's own flags (the old, buggy pre-phase-5 behavior this test apparently relied on). The fix is moving these flags before user-exec in the test's own invocation - same stale-CLI-grammar category AQag already covers for three other files, just not previously observed for this one.

- **`VUIv`** — **Flow-side plan hand-off deliverable (informat** — Flow-side plan hand-off deliverable (informational, for flow's own plan to consume - not actionable on the ai-sandbox side): a Flow-authored profile should declare mounts: [{src: /Users/zane/.local/share/sdlcforge-flow-source}], read-write by default, identity destination - replaces the ~/.config/ai-sandbox/volume-maps manual-edit step the flow-side research assumed was necessary.

- **`fism`** — **detail Mounts shows declared not effective** — [phase-review, phase-07-profile-declared-mounts, correctness lens] `ai-sandbox detail`'s optional 'Mounts:' section (src/status.sh's _status_gather_mounts()/_render_status_human()/_render_status_json(), added by task 004) reads the ai.sandbox.mounts container-identity label directly, which per docs/ai-sandbox-profiles-spec.md is deliberately the pre-dedup, pre-playground-skip 'declared, composed' set (correct for the container-identity/recreate comparison it was designed for). But task 004's own Requirement asked to 'surface the effective mount set', so the status display can silently disagree with what generate_volume_override() actually bound: e.g. if a lower-precedence profile mounts: entry loses a destination collision to a higher-precedence volume-maps entry, or a declared mount under ${HOME}/playground is skipped-with-warning at emission time, ai-sandbox detail still shows the declared (not actually-mounted) src/dst/mode. Fix: either reword the section to make clear it shows the declared set (e.g. 'Declared mounts:' with a note that volume-maps/playground can override), or expose the post-precedence, post-skip winners from generate_volume_override() so do_status() can render what is actually mounted.

- **`PMFk`** — **docs/architecture.md is now stale in two plac** — docs/architecture.md is now stale in two places (deliberately not edited, out of this task's scope per task 005's ownership, and to avoid conflicting with a concurrently-dispatched task 005): the config-record field enumeration (currently states ten fields) and the running_config_matches() label list both need claude_credentials/ai.sandbox.claude-credentials added. Note: that label list already separately omits ai.sandbox.mounts from phase-07 task 004, independent of this task.

- **`6CUn`** — **clean was exercised at dispatch/unit level bu** — clean was exercised at dispatch/unit level but not against live Docker (deliberate - do_clean_images() removes every ai-sandbox:* image on the host, and other worktrees were running concurrently against those images). Its credential teardown uses the same remove_claude_credentials_state() call as delete's.

- **`LOPU`** — **Stray image ai-sandbox:profile-49a9dbc1-home7** — Stray image ai-sandbox:profile-49a9dbc1-home74b3707d from the live sweep could not be removed at cleanup since an unrelated concurrent-session container had started from it (no ai.sandbox.* labels) - safe to remove once that container is gone. All of this task's own staged HOME, containers, volumes, and networks were removed.

- **`x79B`** — **Follow-up candidate (noted in the task doc's** — Follow-up candidate (noted in the task doc's Assumptions): delete/clean still leave the per-instance cache directory itself (holding only docker-compose.generated.yaml after credential cleanup) - removing the whole directory looks right but was explicitly out of this task's scope.

- **`nOYH`** — **Task 005 input: a skipped cross-instance remo** — Task 005 input: a skipped cross-instance removal leaves a zero-length 0600 file at ${HOME}/.claude/.credentials.json permanently (the marker is per-instance and goes with the instance) - not a secret, tolerated by Claude Code, reused by the next instance, overwritten by a host claude login. Worth documenting.

- **`e2zY`** — **SECOND, DISTINCT GAP found and verified, deli** — SECOND, DISTINCT GAP found and verified, deliberately not fixed (needs a scoping decision, not urgent - lower realistic likelihood than the fixed finding since it requires declaring an entire top-level system directory as dst, not a plausible accidental collision): the reserved-destination check rejects a dst AT OR UNDER a reserved prefix but not one that is an ANCESTOR of it. dst: /run, /var/run, and /var/lib are all still accepted. Empirically verified this replaces the container's entire /run with a profile-supplied host directory, and Docker then creates the reserved child mountpoints (ssh-auth.sock, exec-pids) INSIDE that host-controlled directory - giving a profile a persistent host-visible foothold in the reserved namespace. Closing this requires deciding which ancestor paths to reject as exact destinations (/, /run, /var/run, /var/lib, /mnt, ${HOME}) without over-broadly restricting legitimate subpaths - a small, scoped follow-up task, not a full spec rewrite.

- **`vZba`** — **Related, minor: src/volume-override.sh's _vo_** — Related, minor: src/volume-override.sh's _vo_normalize_dst() does not resolve symlinks for its cross-source dedup key, so /var/run/myapp and /run/myapp from two different mount sources would both be emitted and silently stack rather than being deduped with a warning. Residual risk is now confined to user-declared (not reserved) mounts given the profile-installer.js fix, so lower severity.

- **`NaWj`** — **Defense-in-depth decision (manager sign-off r** — Defense-in-depth decision (manager sign-off recorded here): the task evaluated the reviewing lens's secondary recommendation (a second reserved-destination check in generate_volume_override()) and declined it on 'validate at boundaries, trust within' grounds - profile-installer.js is the trust boundary where profile YAML enters, and duplicating the alias table in bash would be a drift hazard rather than real redundancy. Manager agrees with this reasoning; no further action needed on this item.

- **`lAj5`** — **Naming drift in historical task docs 002/006** — Naming drift in historical task docs 002/006 (informational only): isReservedMountDestination() was renamed to isReservedContainerPath()/reservedMountDestination() as part of this fix. No live documentation under docs/ names the old function, so nothing user-facing drifted.

- **`U7qE`** — **make test.integration's full-target exit code** — make test.integration's full-target exit code is non-zero in this dispatch environment, independent of this task: 16 failures/14 warnings across clean_container_spec.sh, docker_proxy_spec.sh (+dropped_profile/+start_drift), container_spec.sh, network_allow_spec.sh, web_search_spec.sh, lan_access_spec.sh, host_access_spec.sh - all pre-existing, none in files this task or tasks 001-003 touch. Same category already flagged repeatedly (no live network egress, no docker-socket-proxy, no SSH agent, no Keychain entry in this environment) rather than a real regression.

- **`kaWm`** — **Layer two (real-completion assertion against** — Layer two (real-completion assertion against a genuine Anthropic account) has never actually been exercised end-to-end by any task so far - the task doc's own Assumptions anticipated this; first opportunity is a future run with AI_SANDBOX_TEST_CLAUDE_TOKEN set.

- **`ykz5`** — **Pre-existing, harmless drift noticed in passi** — Pre-existing, harmless drift noticed in passing (not touched, out of scope): add_host_spec.sh/docker_proxy_spec.sh/host_access_spec.sh carry stale comments claiming .shellspec lacks --helperdir test/--require spec_helper, but the current .shellspec already sets both.

- **`n7tg`** — **src/help.sh's CLI help text does not mention** — src/help.sh's CLI help text does not mention AI_SANDBOX_CLAUDE_TOKEN_FILE - out of this task's scope (README/architecture only), worth a small follow-up so in-CLI help and README don't drift.

- **`QvAQ`** — **Flow-side feedback items (informational hand-** — Flow-side feedback items (informational hand-off for the separate flow project's own plan, not actionable on the ai-sandbox side): (1) flow-claude setup is now a real prerequisite for --sandbox and must be checked/reported clearly; (2) the input contract AI_SANDBOX_CLAUDE_TOKEN_FILE requires in-place writes, contradicting flow-claude's own account-config.sh mktemp+mv atomic-write convention; (3) ANTHROPIC_API_KEY is passed into every container and outranks the placed credential in headless mode - flow should consider suppressing it for sandbox launches or documenting the precedence loudly.

- **`am8y`** — **plan/followups.yaml has diverged between this** — plan/followups.yaml has diverged between this plan branch and main: followup XZgW exists on main (added there directly, predating or outside this plan branch's own history) but not in this plan branch's copy. This is expected, by-design divergence for an in-progress plan - followups.yaml reconciles naturally at plan close-out when the plan branch merges into main (git merge combines both changesets; the random ID scheme avoids collisions). No action needed now; will resolve at close-out.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 05 — Opaque Argv Passthrough For Forwarding Verbs

- [x] [001-centralize-forwarding-verb-table.md](./phase-05-exec-argv-passthrough/001-centralize-forwarding-verb-table.md) — tier `sonnet-med` · branch `plan/flow-claude-ai-sandbox-05-001` · commit `95d1226` · merge `1dbfc124e6f7885479949930d8fcbf301bea8af0`
- [x] [002-restructure-argv-grammar-boundary.md](./phase-05-exec-argv-passthrough/002-restructure-argv-grammar-boundary.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-05-002` · commit `c677435` · merge `03e663536069852fa5fa361e610c02ab47a7aa98`
- [x] [003-unit-coverage-argv-boundary.md](./phase-05-exec-argv-passthrough/003-unit-coverage-argv-boundary.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-05-003` · commit `a1871d8` · merge `27b2a2dcd3bf761d97d16d33d37477f3c8d81b60`
- [x] [004-integration-coverage-argv-round-trip.md](./phase-05-exec-argv-passthrough/004-integration-coverage-argv-round-trip.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-05-004` · commit `551ba5f` · merge `31b0d06669e41f8fb44532ba92639e1d73cf3edb`
- [x] [005-document-argv-contract.md](./phase-05-exec-argv-passthrough/005-document-argv-contract.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-05-005` · commit `8e65477` · merge `357378588ff7618c85fe0680d8d77bbe2d0aa638`

### Phase 06 — Exec Transport Fidelity: Signal And TERM Forwarding

- [x] [001-signal-forwarding-design-spike.md](./phase-06-exec-transport-fidelity/001-signal-forwarding-design-spike.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-06-001` · commit `7e3d115` · merge `1d98bedb15321e03d9eca07d28e915604ff2cc21`
- [x] [002-term-forwarding.md](./phase-06-exec-transport-fidelity/002-term-forwarding.md) — tier `sonnet-med` · branch `plan/flow-claude-ai-sandbox-06-002` · commit `a6519af` · merge `b702918424e05073fae47ed2cc04ac5d95347c4b`
- [x] [003-container-exec-signal-shim.md](./phase-06-exec-transport-fidelity/003-container-exec-signal-shim.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-06-003` · commit `23e35e3` · merge `5f23c9ac532c4e9087951f5a13afc92d601186f9`
- [x] [004-host-signal-trap-forwarding.md](./phase-06-exec-transport-fidelity/004-host-signal-trap-forwarding.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-06-004` · commit `ec99202` · merge `5953c5f70b791908331c91abcf6971c59d249173`
- [x] [005-exec-transport-integration-tests.md](./phase-06-exec-transport-fidelity/005-exec-transport-integration-tests.md) — tier `opus-med` · branch `plan/flow-claude-ai-sandbox-06-005` · commit `18f2e77` · merge `5c8cef3fd7453c09e4b8eac7d69886767b468af8`
- [x] [006-harden-pid-file-rendezvous.md](./phase-06-exec-transport-fidelity/006-harden-pid-file-rendezvous.md) — tier `opus-med` · branch `plan/flow-claude-ai-sandbox-06-006` · commit `a242229` · merge `37ae7bc773f39374ba4b85bd515df331779080cb`

### Phase 07 — Profile-Declared Mounts

- [x] [001-specify-mounts-field.md](./phase-07-profile-declared-mounts/001-specify-mounts-field.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-07-001` · commit `1bb498d` · merge `82d346c31a4949991df9d6fff3906ce3bc80eaf0`
- [x] [002-implement-mounts-in-profile-installer.md](./phase-07-profile-declared-mounts/002-implement-mounts-in-profile-installer.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-07-002` · commit `7a6fd88` · merge `c6914dea23935f3973b443354add3dc1b36e417f`
- [x] [003-emit-declared-mounts-in-compose-override.md](./phase-07-profile-declared-mounts/003-emit-declared-mounts-in-compose-override.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-07-003` · commit `9313d0b` · merge `33abaae0998e210e3001d24ae69a92292f24c7c9`
- [x] [004-add-mounts-to-container-identity.md](./phase-07-profile-declared-mounts/004-add-mounts-to-container-identity.md) — tier `sonnet-med` · branch `plan/flow-claude-ai-sandbox-07-004` · commit `78f017b` · merge `f67dc25c0bbbf8d83bfcd6610fc01266eaa2be23`
- [x] [005-integration-coverage-declared-mounts.md](./phase-07-profile-declared-mounts/005-integration-coverage-declared-mounts.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-07-005` · commit `bc254a7` · merge `fb1a6e28a067802f9ed5c4b003f306d9debecd7d`
- [x] [006-document-declared-mounts.md](./phase-07-profile-declared-mounts/006-document-declared-mounts.md) — tier `sonnet-med` · branch `plan/flow-claude-ai-sandbox-07-006` · commit `868d6eb` · merge `ca2e3ca3e8f07b7cbb1162fc1d3623c5ec644737`
- [x] [007-harden-reserved-destination-check.md](./phase-07-profile-declared-mounts/007-harden-reserved-destination-check.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-07-007` · commit `584c2fe` · merge `1577a962512f24ae422ddba3f05861ff5100460f`

### Phase 08 — Mirror-Mode Container Credentials

- [x] [001-token-intake-and-transport-decision.md](./phase-08-mirror-mode-credentials/001-token-intake-and-transport-decision.md) — tier `opus-high` · branch `plan/flow-claude-ai-sandbox-08-001` · commit `ff36fe8` · merge `7263460eec5594019505754f8f8de14ee8594b6a`
- [x] [002-credential-compose-wiring.md](./phase-08-mirror-mode-credentials/002-credential-compose-wiring.md) — tier `opus-med` · branch `plan/flow-claude-ai-sandbox-08-002` · commit `729eddb` · merge `9d6676454d43f07f2ca0300265b42845dc640cd6`
- [x] [003-credential-lifecycle-and-teardown.md](./phase-08-mirror-mode-credentials/003-credential-lifecycle-and-teardown.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-08-003` · commit `04551cc` · merge `9c4a1f63e8c2cae2be3209a6dbdfbc1a0e1ae9cf`
- [x] [004-mirror-mode-auth-integration-coverage.md](./phase-08-mirror-mode-credentials/004-mirror-mode-auth-integration-coverage.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-08-004` · commit `841eec9` · merge `3b6972a90789ce10c4a3ec187c1db5e93257e06c`
- [x] [005-credential-transport-documentation.md](./phase-08-mirror-mode-credentials/005-credential-transport-documentation.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-08-005` · commit `9b62275` · merge `7c0d0efee6dcac125f7faca57d51bc9d469e3307`

### Phase 09 — Copy-On-Write Overlay Ownership

- [x] [001-metacopy-overlay-ownership.md](./phase-09-config-overlay-ownership/001-metacopy-overlay-ownership.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-09-001` · commit `18186a6` · merge `ada1aa346145f283133fd0dd7b3b7b3226c933a0`
- [x] [002-sandbox-volumes-reown-verb.md](./phase-09-config-overlay-ownership/002-sandbox-volumes-reown-verb.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-09-002` · commit `4c7d047` · merge `fa572c518fd6e9130a396e652ddc2c798208485f`
- [x] [003-overlay-ownership-integration-coverage.md](./phase-09-config-overlay-ownership/003-overlay-ownership-integration-coverage.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-09-003` · commit `594d83e` · merge `caf4735bc132b4c91fc5bc8056f147ea687e56df`
- [x] [004-document-config-overlay-ownership.md](./phase-09-config-overlay-ownership/004-document-config-overlay-ownership.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-09-004` · commit `ff85a92` · merge `e0eab76b3731fe4335ec244dcd32ac312dd759e1`

### Phase 10 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-10-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/flow-claude-ai-sandbox-10-001` · commit `8186273` · merge `eb365729eaed67f5e570375e54e615f26ce07579`
