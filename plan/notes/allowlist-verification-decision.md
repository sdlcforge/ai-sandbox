# Allowlist Verification Decision

## Purpose and scope

Holds the open user decision for followup rmXZ item (1a): how, if at all, `flow@sdlcforge` should be verified before its allowlist entry is honoured. The manager records the user's answer under [Answer](#answer) before re-invocation.

## Context

`PLUGIN_SAFETY_ALLOWLIST` in `src/plugin-safety.sh` honours `github@claude-plugins-official` and `security-guidance@claude-plugins-official` only when `known_marketplaces.json` records `claude-plugins-official` as the GitHub repo `anthropics/claude-plugins-official`. `flow@sdlcforge` is honoured on the key string alone, so any marketplace a user names `sdlcforge` gets the allowlist.

On the planning host, the `sdlcforge` marketplace is recorded as a **local directory source**, `{"source": "directory", "path": "<home>/.local/share/sdlcforge-flow-source"}`, not a GitHub repo. A directory source has no fixed identity to verify against. Suppression is the only effect: an unverified entry falls back to capability classification, and Flow has hooks and MCP, so it becomes `unknown` and warns on every mirror-mode start until acknowledged with `--allow-plugin flow`.

## Question

How should `flow@sdlcforge` be verified?

- **(a) Keep key-only allowlisting (recommended).** Document in the rationale comment that `sdlcforge` is commonly a directory source with no verifiable identity, and that this entry is suppression-only. No behaviour change.
- **(b) Verify when possible.** Honour the entry when `known_marketplaces.json` records `sdlcforge` as a specific GitHub repo, or as any directory source. This is weak: it only rejects a `sdlcforge` marketplace recorded from some other GitHub or git URL. Supply the canonical GitHub repo, e.g. `<org>/<repo>`.
- **(c) Verify strictly.** Honour the entry only for a specific GitHub repo. Directory-sourced installs, including the planning host's, then warn until acknowledged.

## Answer

(a) Keep key-only allowlisting for flow@sdlcforge and document it.
