# Scope decisions

## Question 1 (q-001)

If the root-cause research finds the recreate-on-stopped-start symptom no longer
reproduces after commit 67b5739 (2026-09-23, which stabilized the
ai.sandbox.profiles label across the lifecycle and was explicitly noted as
fixing the same root cause 5bp3(c) corroborated), should this plan shrink to
test-coverage-only, or should the plan be dropped entirely?

## Answer

Verify first, then decide. Dispatch the root-cause research agent to confirm
live whether the symptom still reproduces post-67b5739 before committing to
either path.

- If it does NOT reproduce: shrink the plan to test-coverage-only — add a
  `.Created`-unchanged assertion for a no-config-change `start`, plus a
  regression guard that a stopped instance with a genuinely different
  `--profile` still recreates — then close followup 5bp3(c) as already fixed
  by 67b5739.
- If it DOES reproduce (a different, still-live cause): proceed to a real fix
  task per the original plan scope.

## Question 2 (q-002)

Deferred pending the research agent's findings. If research confirms a
genuinely separate, still-reproducing cause outside today's
running_config_matches() drift check (e.g. a stale SSH_AUTH_SOCK or a new
plugin mount), the manager will bring the policy choice (keep-container-as-is
vs. fold-into-drift-check, and whether the same policy should apply to a
RUNNING container) back to the user before any fix task is written.

### Research findings (plan/notes/root-cause-investigation.md)

The original 5bp3(c) symptom (bare `stop` -> `start`, no config change) does
NOT reproduce on current `main` (67b5739 already fixed it, verified across
5 setups incl. profiles, volume-maps+mounts, and a running instance).

A separate, confirmed-live bug was found: several host-side inputs change
Compose's own config-hash but are NOT compared by `running_config_matches()`,
so they silently recreate the container with NO confirm prompt -- for BOTH a
stopped AND a RUNNING container, contradicting the documented "never recreate
a running, matching-config container without asking" design:
- `SSH_AUTH_SOCK` rotation (also breaks `warn_if_ssh_mount_stale` on
  start/enter, since the recreate happens before the warning can fire)
- `ANTHROPIC_API_KEY` set/changed
- plugin dot-dir auto-mounts (`~/.<plugin>` + `installed_plugins.json`)
- `~/.config/ai-sandbox/volume-maps` edits
- profile `network.allow` edits (no label of its own at all)

Recommended fix direction (researcher-verified): compare Compose's own
`docker compose config --hash` against the container's stored
`com.docker.compose.config-hash` label (plus the post-`ensure_image` image
ID), for both running and stopped containers, as the general drift signal;
additionally pin the SSH socket to its recorded `ai.sandbox.ssh-auth-sock-host`
value so a rotation triggers the documented warn+`fix-ssh` path instead of a
silent recreate. `up -d --no-recreate` / `docker compose start` is NOT
recommended as the general path (would restart `firewall-init` with a stale
`AI_SANDBOX_GITHUB_CIDRS` and ignore an explicit `--profile` against a stopped
instance) -- only as the branch taken when a user declines a recreate.

## Answer (final scope decision)

Expand this plan to fix the confirmed live bug now, in the same plan as the
5bp3(c) test-coverage closure:

1. Test coverage proving 5bp3(c) is fixed by 67b5739 (start-after-stop keeps
   container ID/`.Created`; a real config change still recreates as today).
   Close followup 5bp3(c) as already-fixed once this lands.
2. A general drift-detection fix: compare Compose's own config-hash (and
   post-`ensure_image` image ID) against the container's stored label, for
   both running and stopped containers, per the researcher's verified
   direction -- so every host-side input that actually changes the
   composition is caught, not just the ones `running_config_matches()`
   happens to enumerate today.
3. Pin the SSH socket to its recorded value so a rotated `SSH_AUTH_SOCK`
   triggers the documented warn+`fix-ssh` path instead of a silent recreate
   (running or stopped).
4. Verify `firewall-init` re-apply, `wait_for_container_ready`,
   `should_reset_firewall_handshake` (the 2ST6 handshake-reset window), and
   `--remove-orphans` semantics all still hold under the new drift signal.
5. Regression tests for each of the 5 confirmed-live inputs (SSH_AUTH_SOCK,
   ANTHROPIC_API_KEY, plugin dot-dir mount, volume-maps edit, network.allow
   edit) against both a stopped and a running container.

Side findings NOT in this plan's scope (file as new followups instead):
- "Perpetual rebuild" -- once any profile YAML is newer than the first image
  build, BuildKit's cache-hit rebuild never bumps `.Created`, so every
  `start` rebuilds; if the build cache is ever pruned the image gets a new ID
  and recreates the container. Related to, but distinct from, this plan's
  fix (an image-ID change IS a real composition change and should still
  recreate -- the actionable finding here is the perpetual-rebuild cost, not
  a false-positive drift).
- Docs mismatch: `docs/ai-sandbox-profiles-spec.md` claims `network.allow`
  carries its own `ai.sandbox.*` label; no such label exists.
- `start` with `SSH_AUTH_SOCK` unset fails hard with a raw Docker bind-mount
  error (`invalid spec: :/run/ai-sandbox/ssh-auth.sock: empty section between
  colons`) rather than a clear ai-sandbox-level error message.
