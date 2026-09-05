# Decision: at-rest secret tradeoff for mirror-mode authentication

## Question

Getting a mirror-mode container authenticated requires the host Keychain credential to become
reachable to the container. Three shapes were offered, each with a different at-rest-secret
tradeoff: (a) ephemeral per-instance host-side file bind-mounted over the container's
`~/.claude/.credentials.json`; (b) environment-variable-only injection; (c) writing the host's
real `~/.claude/.credentials.json` directly.

## Answer

**(a) Ephemeral per-instance file.** A short-lived `0600` credential file under a host cache
directory (e.g. `${XDG_CACHE_HOME:-~/.cache}/ai-sandbox/<instance>/`), bind-mounted over the
container's `~/.claude/.credentials.json`. Nothing new lands in the real, mirrored `~/.claude`;
the plaintext token exists only in a per-instance cache directory that can be scoped, rotated,
and cleaned up independently of host credential state.

This decision is contingent on research request `claude-code-credential-resolution.md`
confirming a single-file bind mount survives Claude Code's actual refresh-write pattern
(in-place write vs. rename-replace) — if refresh uses rename-replace and breaks the bind, this
design needs revisiting once that research lands, but the *preference ordering* among the three
shapes stands regardless.
