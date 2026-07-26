# Key Image Tag To Mirrored Home

## Purpose and scope

Extend the Docker image tag/build-staleness derivation so it accounts for
the effective mirrored home (`$HOME`, later exported verbatim as
`HOST_HOME`), not just the profile composition hash. Today
`profile_image_suffix()` (`src/utils.sh:833-835`) derives the tag suffix
solely from `PROFILE_COMPOSITION_HASH`; `docker/Dockerfile.base` bakes the
build-time `HOST_HOME` into the image's own Linux user (`useradd -d
"$HOST_HOME"`, `docker/scripts/create-user.sh:32`) and `WORKDIR` (line 102),
so two builds with the same profile composition but a different `HOST_HOME`
currently collide on the exact same tag — whichever builds second silently
overwrites the image the other depends on. This task closes that gap so a
staged-HOME test build (landing in this same phase, task 002) can never
collide with the image cache normal interactive `ai-sandbox` usage relies
on. This is the first task in the phase and a hard prerequisite for tasks
002-004: no staged-HOME build should run against the current, home-blind
tagging scheme.

Scope is limited to the image-tag/staleness derivation and its direct
consumers; it does not touch the fixture mechanism (task 002) or
`--test-check` (task 003).

No dedicated implementation-standard doc applies (bash CLI, no bash entry in
the technology-standards registry); use the generic `developer.md` role
doc and this project's own shellcheck/style conventions (`CLAUDE.md`).

## Requirements

1. Extend `profile_image_suffix()` (`src/utils.sh:833-835`) so its output
   incorporates a value derived from the effective mirrored home. Read
   `$HOME` directly (not `$HOST_HOME`): at the call site that assembles
   `AI_SANDBOX_IMAGE_TAG` (`src/index.sh:315`, `AI_SANDBOX_IMAGE_TAG="ai-sandbox:$(profile_image_suffix)"`),
   `HOST_HOME` has not yet been exported (`export HOST_HOME=${HOME}` happens
   later, `src/index.sh:546`) — but `$HOME` is already correct in the
   process environment at that point, including under a staged-HOME test
   invocation that exports `HOME` before invoking `ai-sandbox`.
   - Derive a short, stable, portable (macOS + Linux) hash/digest of the
     resolved `$HOME` path (e.g. via `shasum`, already broadly available on
     both platforms; confirm availability rather than assuming) and append
     it to the existing `profile-<hash>` suffix (e.g.
     `profile-<composition-hash>-home<home-hash>`). Keep the format stable
     and deterministic for a given `$HOME` value.
   - Apply the home-derived component unconditionally (including for the
     real, unstaged host `$HOME`) rather than only when `$HOME` diverges
     from some reference value. This keeps the fix self-contained in
     `profile_image_suffix()` with no dependency on task 003's
     canonical-home detection, and avoids re-deriving "is this the real
     home" logic in two places. Note in the task report that this changes
     the default interactive image tag (a one-time rebuild for existing
     users on upgrade) — this is an accepted, explicitly-scoped trade-off,
     not a regression to avoid.
2. Verify (do not assume) that keying the tag alone is sufficient: trace
   every consumer of `AI_SANDBOX_IMAGE_TAG` / `profile_image_suffix()` /
   `variant_image_tag()` — `src/index.sh:315-316`, `src/utils.sh:787`
   (`running_config_matches()`'s image-label comparison), `src/utils.sh:861`
   and `:922` (`is_build_stale()`, `ensure_image()`), `src/utils.sh:932`
   (`do_build`'s image removal), and `docker/docker-compose.yaml:3,211`
   (`image: ${AI_SANDBOX_IMAGE_TAG:-ai-sandbox:full}`) — and confirm each
   already resolves correctly once the tag itself is home-aware (they all
   read the single `AI_SANDBOX_IMAGE_TAG`/`profile_image_suffix()` source of
   truth, so no additional per-call-site change should be needed). If any
   consumer needs an independent change, make it and note why in the task
   report.
3. `is_build_stale()` (`src/utils.sh:859-919`) itself does not need to
   inspect `$HOME`/`HOST_HOME` directly as long as requirement 1 makes a
   differing home resolve to a non-existent tag (triggering `ensure_image()`
   `src/utils.sh:921-928` to build fresh rather than reusing another home's
   image). Confirm this holds; do not add redundant home-comparison logic
   inside `is_build_stale()` unless requirement 2's trace turns up a gap.
4. Update the doc comment above `profile_image_suffix()` (currently states
   "Reads PROFILE_COMPOSITION_HASH from caller scope ... The hash is owned
   by profile-installer.js — do NOT recompute it here") to describe the
   added home-derived component and its rationale, and update
   `docs/architecture.md`'s "Per-variant image tagging" (line ~104) and
   "Image tagging by composition hash" (under "Status as both human and
   machine interface" / "Profile system", line ~959) sections to mention
   that the tag also varies with the effective mirrored home, alongside
   profile composition.
5. Run `make build` after editing `src/utils.sh` and/or `src/index.sh` (the
   rollup output `bin/ai-sandbox.sh` must reflect the change; never edit it
   directly).

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`); if any
  new `shellcheck disable` is added, include an inline reason comment.
- `make test.unit` passes. Extend
  `test/unit/ai_sandbox_spec.sh`'s existing `Describe 'profile_image_suffix()'`
  block (currently lines ~74-92) with cases asserting: (a) the same `$HOME`
  and `PROFILE_COMPOSITION_HASH` always produce the same suffix; (b) two
  different `$HOME` values with the same `PROFILE_COMPOSITION_HASH` produce
  two different suffixes; (c) `variant_image_tag()`'s existing tests
  (`Describe 'variant_image_tag()'`, ~line 94) still pass with the extended
  suffix format. Also review whether `Describe 'is_build_stale()'`
  (~line 2990) needs a case confirming a stale/missing-image return for a
  tag that encodes a different home (should already pass unchanged given
  requirement 3, but confirm rather than assume).
- Manual/local check: with a real profile composition, run `ai-sandbox`
  normally (default `$HOME`) and confirm `AI_SANDBOX_IMAGE_TAG` is unchanged
  in *shape* (still `ai-sandbox:profile-...`) and that an existing cached
  image for that composition is now reported stale/missing exactly once
  (the expected one-time rebuild from requirement 1's unconditional
  suffix change) — do not leave a stray rebuilt image behind if this is
  tested against a real interactive setup; confirm the previous image tag
  is still present/removable via `docker image ls` if a manual rebuild is
  triggered during validation.
- `grep -rn "profile_image_suffix\|AI_SANDBOX_IMAGE_TAG\|variant_image_tag" src/ docker/` to confirm every call site identified in Requirement 2 was reviewed and, where changed, is consistent with the new suffix format.
- `git diff --stat` should show the two doc updates (`docs/architecture.md` plus the `profile_image_suffix()` doc comment) alongside the `src/utils.sh`/`src/index.sh` and `test/unit/ai_sandbox_spec.sh` changes, plus the regenerated `bin/ai-sandbox.sh`.

## Assumptions

- `shasum` (or an equivalent portable hashing tool already available on
  both macOS and the project's Linux CI/test targets) may be used without
  introducing a new external dependency; if unavailable, fall back to a
  simpler portable digest (e.g. `cksum`) and note the choice in the task
  report.
- Changing the default interactive image tag's exact string (still prefixed
  `ai-sandbox:profile-`, but now longer) is acceptable and not a breaking
  change for any script/doc that pattern-matches on the tag; `grep -rn
  "profile-" src/ docker/ test/` to confirm nothing does an exact-string
  match that would break.

## References

- [Investigation findings §3](../notes/investigation-findings.md#3-image-taggingstaleness-does-not-account-for-the-effective-mirrored-home) — full file/line detail this task is based on; re-verify line numbers against the current checkout.
- `docs/architecture.md` — "Per-variant image tagging" and "Image tagging by composition hash" sections.

## Metadata

architectural_impact: true

## Status

- **Outcome**: succeeded
- **Date**: 2026-07-25
- **Validation summary**:
  - `make lint` — passed, no new shellcheck findings.
  - `make test.unit` — the suite as a whole exits non-zero (7 failures), but
    all 7 are pre-existing and unrelated to this task: verified by stashing
    this task's diff, rebuilding, and re-running the same specs against
    unmodified `HEAD` — the same 7 examples fail identically with no diff
    applied (`command dispatch: teardown commands survive an unresolvable
    restored profile`, `command dispatch: dropped custom profile...
    EFFECTIVE_PROXY label fallback`, `fix-ssh ... credential loss`). The new
    and updated `profile_image_suffix()` / `variant_image_tag()` /
    `is_build_stale()` cases (extended per this task's Validation) all pass.
  - Manual/local check — confirmed without triggering a real rebuild: sourced
    the rebuilt `bin/ai-sandbox.sh` and compared `profile_image_suffix()`'s
    output for the real host `$HOME` and an existing `PROFILE_COMPOSITION_HASH`
    against `docker image ls` output. The new tag
    (`ai-sandbox:profile-<hash>-home<home-hash>`) is absent from the
    pre-existing cached images (which only carry the old `ai-sandbox:profile-<hash>`
    form), confirming the expected one-time stale/missing result and that the
    tag shape is preserved (`ai-sandbox:profile-...`), without actually
    triggering a build or leaving a stray image.
  - `grep -rn "profile_image_suffix\|AI_SANDBOX_IMAGE_TAG\|variant_image_tag" src/ docker/`
    — every call site traced; all read the single `AI_SANDBOX_IMAGE_TAG` /
    `profile_image_suffix()` source of truth, so no additional per-call-site
    change was needed (Requirement 2 confirmed).
  - `git diff --stat` — shows `docs/architecture.md`, `src/utils.sh`, and
    `test/unit/ai_sandbox_spec.sh`; `bin/ai-sandbox.sh` is gitignored/untracked
    in this repo (confirmed via `git ls-files bin/`, `git log -- bin/ai-sandbox.sh`)
    so it never appears in `git diff --stat` regardless of `make build` — the
    Validation bullet's expectation there does not match the repo's actual
    ignore/tracking state. `make build` was run and the regenerated
    `bin/ai-sandbox.sh` was confirmed (via `grep`) to contain the updated
    `profile_image_suffix()`.
- **Affected source files**: `src/utils.sh`, `docs/architecture.md`,
  `test/unit/ai_sandbox_spec.sh` (source of truth; `bin/ai-sandbox.sh` is the
  regenerated, untracked build artifact).
- **Decisions made**:
  - Home digest: `shasum -a 256` truncated to the first 8 hex chars, with a
    `cksum`-based fallback when `shasum` is unavailable (per `## Assumptions`).
  - Applied the home component unconditionally (including the real,
    unstaged `$HOME`), per Requirement 1 — this changes the default
    interactive image tag once on upgrade, forcing a one-time rebuild; this
    is the explicitly-scoped, accepted trade-off from the task doc, not a
    regression.
  - While updating the "Per-variant image tagging" `docs/architecture.md`
    paragraph (already part of this diff), corrected a stale reference to a
    since-removed `utils.sh:variant_key` function to the actual
    `utils.sh:profile_image_suffix` (same-diff self-fix; the paragraph was
    already being edited for Requirement 4).
- **Notes for the manager**: `src/index.sh` exports a `PROFILE_IMAGE_TAG`
  variable (sourced from `bin/profile-installer.js`'s output) that is never
  actually read anywhere downstream — the real `AI_SANDBOX_IMAGE_TAG` is
  built solely from `profile_image_suffix()` reading
  `PROFILE_COMPOSITION_HASH`. This is pre-existing dead/vestigial code
  unrelated to the home-tagging collision this task fixes (it doesn't
  construct or gate the actual Docker tag), so no change was made to it, but
  it's worth a cleanup follow-up outside this task's scope.
