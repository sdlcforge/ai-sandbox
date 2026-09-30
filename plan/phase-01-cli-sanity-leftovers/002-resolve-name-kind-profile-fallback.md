# Resolve Name Kind Profile Fallback

## Purpose and scope

This task makes `resolve_name_kind()` (`src/options.sh`) recognise a profile name when Docker is unreachable. Then `ai-sandbox <profile-name> detail` (or `delete`) reaches `src/index.sh`'s profile-kind short-circuit, which needs no Docker, instead of failing on the Docker preflight. It is a small bug fix with unit tests; use the standard `implement-task` flow.

Resolves followup: **`9zU3`**.

## Requirements

1. In `resolve_name_kind()`, change the `instance_rc -eq 2` branch (Docker unreachable) as follows:
   - if `profile_exists "${name}"` succeeds, echo `profile`
   - otherwise echo `instance`, as today

   Do not change the rc 0 branch (a confirmed instance still wins) or the rc 1 path (profile, else `unknown`).
2. Never return `unknown` when Docker is unreachable. The existing rationale still holds for names that are not profiles: an ordinary instance name must not be hard-rejected before the Docker preflight or auto-start logic runs.
3. Update the comment block above `resolve_name_kind()` so it describes the new rc-2 behavior:
   - `profile_exists()` is filesystem-only, so it is safe to consult without Docker
   - a matching profile resolves to `profile`
   - anything else still falls back to `instance`
4. Update the Phase 3.5 verb-gating comment in `parse_options()` that describes the Docker-unreachable case (around the "SANDBOX_NAME_KIND = "instance" here also covers the "Docker was unreachable" case" text) so it stays accurate.
5. Add unit tests to `test/unit/ai_sandbox_spec.sh`, next to the existing `Describe 'parse_options() — per-name verb-gating (resolve_name_kind())'` block. Follow its stubbing conventions: override `docker` and `profile_exists` directly. Cover at least:
   - With Docker unreachable (`docker() { return 1; }`) and `profile_exists` succeeding: `parse_options myprofile detail` sets `SANDBOX_NAME_KIND` to `profile` and `CMD` to `detail`.
   - With Docker unreachable and `profile_exists` failing: `SANDBOX_NAME_KIND` is `instance`, the existing fallback, and the call does not fail with the "not a known instance or profile" error.
   - Optionally, direct `resolve_name_kind` calls covering both outcomes.
6. Keep changes minimal. Do not touch `instance_exists()`, `profile_exists()`, or `src/index.sh`.
7. Run `make build` after editing `src/`. Never edit `bin/ai-sandbox.sh` directly.

## Validation

- `make lint` passes.
- `make test.unit` passes, run as its own invocation.
- The new examples pass in a targeted run, for example `shellspec test/unit/ai_sandbox_spec.sh --example '*Docker*unreachable*'`, with the glob adjusted to the example names you chose. Never use `-e`.
- `grep -n 'instance_rc' src/options.sh` shows that the rc-2 branch now calls `profile_exists`.
- Manual reasoning check, recorded in the task report: a Docker-down `ai-sandbox base detail` now resolves `SANDBOX_NAME_KIND=profile` and hits the profile-kind short-circuit in `src/index.sh`, before `require_tools docker`/`check_docker`. A live Docker-down run is optional and not required.
- Excluding the task document, the diff touches only `src/options.sh` and `test/unit/ai_sandbox_spec.sh`.

## Assumptions

- The create-collision checks (`profiles_create()`/`do_create()`) keep a name from being both an instance and a profile. When Docker is down, preferring `profile` over `instance` therefore cannot misclassify a real instance, except under invariant-violating pre-existing state. In that case the name is gated to `detail`/`delete` with the "is a profile, not an instance" error until Docker is back. That trade-off is accepted.
- Some existing `parse_options` examples do not stub `docker`. If the test host's Docker daemon is down, those examples now also consult the real `profile_exists()`. The bundled profiles are `base`, `chromium`, `docker`, `host-access`, `lan-access`, `mirror`, `static`, and `web-search`. If an unstubbed example uses one of those names as an instance name, it could change outcome. Check for this and, if needed, stub `docker`/`profile_exists` in that example rather than change production code. Report any such case.

## References

- [code grounding notes](../notes/code-grounding.md), "resolve_name_kind" section.
- `src/profiles.sh`, `profile_exists()`
- `src/utils.sh`, `instance_exists()`, for the rc 0/1/2 contract
- `src/index.sh`, the profile-kind short-circuit

## Status

- Outcome: succeeded (2026-09-30).
- `resolve_name_kind()` rc-2 branch now echoes `profile` when `profile_exists` succeeds, else `instance`; comments updated in `src/options.sh` (function header and Phase 3.5 note). Tests added in `test/unit/ai_sandbox_spec.sh` (5 examples, Docker unreachable).
- Validation: `make lint` passed; `make test.unit` 1196 examples, 0 failures; targeted `--example '*Docker unreachable*'` 5 examples, 0 failures; grep shows rc-2 branch calls `profile_exists`.
- Reasoning check: Docker-down `ai-sandbox base detail` resolves `SANDBOX_NAME_KIND=profile` in parse_options, before `require_tools docker`/`check_docker`, reaching the index.sh profile-kind short-circuit.
- No unstubbed existing example was affected (full unit suite passes).
