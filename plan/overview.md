# Overview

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
