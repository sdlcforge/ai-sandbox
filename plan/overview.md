# Static-Playground Ownership Fix

## Purpose and scope

Resolve followup `XZgW`: give `--static-playground`'s `~/playground` copy-on-write overlay a way to
present the host user's uid/gid (so `0600` host files are readable and owning-uid checks pass)
without a boot-time walk. In scope: mounting the playground overlay `metacopy=on`, and making the
existing `sandbox-volumes reown` verb path-scoped, ESTALE/EIO-tolerant and playground-safe, plus
tests and docs. Out of scope: any `cont-init` chown pass (ruled out by measurement), a lazy
on-first-write trigger, a new verb, and the `~/.claude` / default read-write `~/playground` binds
(which need no fix).

Hard constraints: no boot-time recursive walk; must tolerate `ESTALE`/`EIO` from metacopy stubs
whose lower origin vanished; must never copy file data into the `playground-overlay` upper (a
non-`metacopy` chown would copy up to about 20 GB and freeze read-through).

## Current status

Planned; no phase started. Design decisions marked "(assumed)" in the design note are pending
confirmation from the user via the manager.

## Overview

Evidence and decisions: [static-playground ownership design](./notes/static-playground-ownership-design.md).

Phases (phase 1 and phase 2 touch disjoint files and can run in parallel; live playground
verification in phase 2 wants phase 1's mount change):

1. **Playground Overlay Metacopy Mount** (`phase-01-playground-metacopy-mount`)
   - 001 verify-persisted-upper-metacopy: empirically settle remount behaviour of a persisted upper
     (plain to metacopy and metacopy to plain) and mount-only cost. Writes a note.
   - 002 playground-metacopy-mount-ladder: `06-overlay-playground` mounts `metacopy=on` with
     `findmnt` verification and a safe fallback informed by 001. No chown at boot.
2. **Tolerant Scoped Reown** (`phase-02-tolerant-scoped-reown`)
   - 001 tolerant-scoped-reown-engine: `sandbox-volumes reown` walks via `find`, classifies and
     summarizes ESTALE/EIO, adds `--owner-only`, skips the playground in the no-path form, warns on
     a root-of-volume path, with unit coverage.
3. **Coverage And Documentation** (`phase-03-coverage-and-docs`)
   - 001 playground-ownership-integration-coverage: dedicated-instance integration spec.
   - 002 document-playground-reown: README; remove the "unfixed defect" statements.
4. **Documentation Updates** (`phase-04-doc-updates`)
   - 001 update-architecture-docs: reconcile `docs/architecture.md` (reown semantics changed).

Follow-on for the manager: once shipped, resolve followup `XZgW`.
