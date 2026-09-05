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

Planning is at the phase-decomposition stage. Five phases (5–9) are registered with no tasks yet.
Two of them carry open questions that must be answered before their task breakdown can be written:
phase 8 (mirror-mode credentials) needs facts about Claude Code's own credential resolution that
cannot be read out of `ai-sandbox`'s sources, and a user decision about at-rest secrets; phase 9
(config-overlay ownership) has a verified candidate mechanism but two narrow confirmations
outstanding. Phases 5, 6, and 7 have no blocking gaps and are decomposable as soon as the plan
is re-invoked.

Work begins at phase 5, which is also the phase the `flow` side is most directly blocked on — its
resulting argv contract determines whether `flow-claude` marshals its inner command as a single
`zsh -c` string or passes a normal argv list.

## Overview

Six gaps were identified by name. They resolve into five phases; the sixth item (`TERM`
forwarding) is folded into phase 6 with signal forwarding because both are defects in the same
`docker compose exec` invocation and fixing them apart would touch the same lines twice.

Two findings from the pre-decomposition investigation change the shape of the work relative to the
incoming brief, and are recorded in
[source survey of the six gaps](./notes/source-survey-of-the-six-gaps.md) and
[config overlay uid root cause](./notes/config-overlay-uid-root-cause.md):

- The stated cause of the `~/.config` ownership defect (read-only bind mounts) is **disproved**.
  The real mechanism is that Docker Desktop's virtiofs presents bind contents with the
  *container-created* uid — root, which `ai-sandbox` requires for s6-overlay — and that overlayfs
  enforces that presented ownership where virtiofs itself does not. The obvious one-line fix does
  not work; a verified, zero-data-copy fix does.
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
Keychain extraction, the env-var transport, and the container-side writer all already exist and
work; they are gated on `CLEAN_SLATE` and their write target is, in mirror mode, a host path. The
phase's real content is choosing where the credential lands so the container is authenticated
without newly persisting a plaintext token on a host that deliberately keeps its credentials in
the Keychain. Carries an open research question and a user decision.

See [`plan/phases/mirror-mode-credentials.md`](./phases/mirror-mode-credentials.md).

### Phase 9 — copy-on-write overlay ownership

Makes the copy-on-write `~/.config` overlay present the invoking host user's uid/gid, so a `0600`
host file is both readable inside the container and passes an owning-uid check. The candidate
mechanism — mount the overlay with `metacopy=on` and `chown -R` the host uid/gid through it at
container init — is empirically verified as correct, zero-data-copy, and non-destructive to both
host read-through and container-write isolation. Two narrow confirmations and one scope decision
(whether the identically-affected `~/playground` overlay is in scope) remain.

See [`plan/phases/config-overlay-ownership.md`](./phases/config-overlay-ownership.md).

### Sequencing and parallelism

Phases 5 and 6 both touch the `user-exec` code path and are sequenced 5 → 6 to avoid two agents
rewriting the same dispatch arm; phase 5 is also the one with an external consumer waiting on its
contract. Phases 7, 8, and 9 are independent of 5, 6, and of each other — they touch
`bin/profile-installer.js` + `src/volume-override.sh`, `src/credentials.sh` + `src/index.sh`'s
compose assembly, and `docker/rootfs/etc/cont-init.d/` respectively, with `src/index.sh` as the
only shared file and disjoint regions within it. Once decomposed, 7 / 8 / 9 are parallel-eligible
with each other and with the 5 → 6 chain.
