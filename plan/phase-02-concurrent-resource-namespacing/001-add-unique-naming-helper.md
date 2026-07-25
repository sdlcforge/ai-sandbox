# Add Unique Per-Run Instance-Naming Helper

## Purpose and scope

Generalize the integration suite's existing, already-precedented named-instance
pattern into a shared, reusable helper that derives a sandbox instance name
unique *per test run* (not just per spec file). Today's precedent —
`named_instance_enter_spec.sh`'s `enter-test`, `clean_container_spec.sh`'s
`credtest`, and the `docker_proxy_*_spec.sh` files' `docker-td-*` names,
each provisioned via `instances create <name> [options]` — are each unique
*per spec file*, but every one is still a fixed literal: two *concurrent*
`make test.integration` invocations (two worktrees, or a live session
running the suite alongside itself) still collide on the exact same literal
name. This task builds the generalized, per-run-unique helper; it does not
roll the helper out to any spec itself — that is phase 3's job (see
`../phase-03-spec-rollout-and-followup-closure/`), which consumes this
helper directly rather than inventing its own scheme.

Scope is limited to the helper function itself (and any small file it lives
in) and its own documentation. No `src/` file, no `docker/` compose file,
and no existing spec's instance-creation call is touched by this task.

No dedicated implementation-standard doc applies (bash CLI, no bash entry in
the technology-standards registry); use the generic `developer.md` role doc
and this project's own shellcheck/style conventions (`CLAUDE.md`), including
macOS-first bash 3.2 compatibility for any new host-side shell code.

## Requirements

1. **Add a `unique_instance_name` helper function** that, given a short label
   describing the spec/purpose (e.g. `docker-td-delete`, `enter-test`),
   echoes a sandbox instance name that is unique for this specific test-run
   process, not just unique within one spec file. Derive the uniqueness from
   this shellspec process's own PID (`$$`) combined with a per-run monotonic
   counter (a global variable incremented on each call), so that: (a) two
   concurrent `make test.integration` invocations (different PIDs) never
   produce the same name for the same label, and (b) a single spec file or
   run that needs more than one unique name (e.g.
   `docker_proxy_teardown_spec.sh`'s four named instances) gets distinct
   names from repeated calls within the same run.
2. **Respect the existing name-validation constraints** the generated name
   must satisfy, since it will be passed straight to
   `./bin/ai-sandbox.sh instances create <name> ...`:
   - `src/options.sh`'s `validate_sandbox_name()`: must match
     `^[a-z0-9][a-z0-9_-]*$` — lowercase letters/digits/hyphens/underscores
     only, starting with a lowercase letter or digit.
   - `src/create.sh`'s `do_create()`: total length must not exceed 40
     characters.
   The helper must not silently hand back a name that would fail either
   check — either sanitize/truncate the input to fit (truncate the *label*
   portion, not the uniqueness suffix, since the suffix is what guarantees
   the per-run-uniqueness property) or fail loudly (nonzero exit, message to
   stderr, no output on stdout) if the label itself contains characters
   `validate_sandbox_name()` would reject (e.g. uppercase). Do not attempt to
   silently lowercase/rewrite an invalid label — every existing caller
   already supplies a valid, already-lowercase literal (`docker-td-delete`,
   `enter-test`, etc.), so a caller passing something else is a caller bug
   worth surfacing, not smoothing over.
3. **Placement.** Prefer adding the function directly to `test/spec_helper.sh`
   (already auto-loaded by ShellSpec for every spec — see the existing
   `container_exec()` helper there — so no per-spec `Include` wiring is
   needed). If, by the time this task runs, phase 1's
   `test/integration/support/` directory already exists (created by that
   phase's home-staging-fixture task, landing independently and possibly
   concurrently with this one), placing the helper at
   `test/integration/support/unique-instance-name.sh` and sourcing it from
   `test/spec_helper.sh` is equally acceptable. Either location is fine; the
   load-bearing property is that the function is available to every
   integration spec without each spec adding its own explicit `Include`.
4. **Document the convention** in a comment block directly above the
   function: what problem it solves (per-run, not just per-file,
   uniqueness), the exact uniqueness derivation (PID + counter), the naming
   constraints it enforces, and a usage example (e.g.
   `unique_instance_name docker-td-delete`). This comment is the reference
   phase 3's rollout tasks will read rather than re-deriving the design.

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`); if the
  function lives in a new extensionless-or-otherwise-ambiguous file, give it
  a `# shellcheck shell=bash` directive per this project's existing
  convention (see `docker/rootfs/etc/cont-init.d/` precedent).
- Manual/ad-hoc verification (no Docker required — this is pure bash):
  - Source the file containing the helper directly and call it twice in the
    same shell with the same label; confirm the two results differ (the
    per-run counter axis).
  - Run a short loop that invokes the helper (via a fresh `bash -c '...'`
    subprocess, or by forking) from two different PIDs with the same label;
    confirm the two results differ (the per-PID axis).
  - Also source `src/options.sh` directly and, for a representative sample
    of generated names (including one built from a maximally-long label, to
    exercise the 40-character truncation path), call
    `validate_sandbox_name()` on each and confirm none of them exit
    nonzero, and confirm every generated name's length is `<= 40`.
  - Confirm a label containing an invalid character (e.g. an uppercase
    letter) makes the helper fail loudly (nonzero exit, no stdout) rather
    than silently emitting an unusable name.
- No `make test.integration` run is required for this task — it does not
  touch any spec's actual instance-creation call, so there is nothing new
  for the live Docker suite to exercise yet (phase 3 covers that once the
  helper is actually rolled out).

## Assumptions

- Phase 3's rollout tasks (not this task) are responsible for actually
  replacing any spec's existing hardcoded name (`enter-test`, `credtest`,
  `docker-td-*`, or the shared default/unnamed instance) with a call to this
  helper. Landing the helper without any consumer yet is expected and
  correct for this task.
- This task does not need to coordinate with phase 1: the helper's
  correctness does not depend on `$HOME` staging or `--test-check`
  mount-awareness in any way.

## References

- [Investigation findings §4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home) — the existing named-instance precedent this task generalizes, and the concurrent-run collision hazard it closes.
- `test/integration/named_instance_enter_spec.sh`, `test/integration/clean_container_spec.sh`, `test/integration/docker_proxy_teardown_spec.sh` — the existing per-spec-file-unique naming precedent.
- `test/spec_helper.sh` — the existing auto-loaded integration-test helper file.
- `src/options.sh`'s `validate_sandbox_name()` and `src/create.sh`'s `do_create()` — the two naming constraints this helper must satisfy.

## Metadata

architectural_impact: false
