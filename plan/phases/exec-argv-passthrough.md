# Exec Argv Passthrough

## Purpose and scope

Phase 5 of the federated `flow-claude-ai-sandbox` plan, and the first `ai-sandbox`-side phase. It
establishes a real parsing boundary in `ai-sandbox`'s CLI so that argv belonging to a forwarded
command is never matched against `ai-sandbox`'s own flag names. It comes first because it is the
phase the `flow` side is directly blocked on: the argv contract this phase establishes decides
whether `flow-claude` marshals its inner command into a single shell-quoted `zsh -c` string or
hands over a normal argv list.

## Goals

Make the following true of `ai-sandbox`'s option parsing:

- **Forwarding verbs own nothing after themselves.** Once `user-exec`, `root-exec`, or an
  unrecognized verb that falls through to `docker compose <word>` has been recognized as this
  invocation's command, every remaining token is opaque passthrough argv. It reaches the inner
  command byte-for-byte, whatever it looks like — `--help`, `-q`, `-y`, `--json`, `--clean`,
  `--profile x`, `--mode static`, or an `ai-sandbox` command word.
- **No `--` gymnastics are required of the caller.** A literal `--` becomes a genuine,
  universally-honored end-of-`ai-sandbox`-options terminator (today it only ends one of the two
  scanning loops and provides no protection at all), but a caller using a forwarding verb never
  needs it.
- **The pre-command prescan stops at the command word.** The Phase 1 loop that today walks the
  entire argv looking for `--force`/`--yes|-y`/`--quiet|-q`/`--help|-h` — the reason
  `ai-sandbox <name> user-exec claude --help` prints `ai-sandbox`'s own help and never runs the
  container command — stops at the first token that is not one of its own flags.
- **Every non-forwarding verb keeps its current flag surface.** `mybox stop --profile x`,
  `myname --profile x start`, `myname --profile x start stop`, `instances create mybox --mode
  static`, and `detail --json` all continue to behave exactly as they do today, with their
  existing unit coverage passing unmodified.
- **Failure is loud, not silent.** Where the new grammar makes a previously-accepted invocation
  invalid, it errors with a message naming the boundary rather than silently swallowing a token —
  silent swallowing (`--json`, `--mode static`) is the specific failure mode this phase exists to
  remove.

**This is a deliberate hard break, and no deprecation shim is in scope.** Per
[the CLI-grammar breaking-change decision](../notes/cli-grammar-breaking-change-decision.md), the
corrected grammar ships outright with no deprecation or warning period. `ai-sandbox <name>
user-exec <cmd> --profile x` today applies `--profile` to `ai-sandbox`; after this phase it belongs
to `<cmd>`, and that reassignment is simply correct. The old flat flag-scanning past a forwarding
verb is a defect that already swallows or misinterprets tokens meant for the inner command, not a
behavior any caller intentionally depends on, and `ai-sandbox` is pre-1.0 and co-developed
alongside `flow`. So the phase must not spend effort on a transitional warning path, a compatibility
flag, or a grace period — but it does own announcing the change clearly in the documentation it
writes below.

The phase also owns writing the resulting grammar down as a stable, documented contract that an
automation caller can rely on, in `README.md` and `docs/architecture.md`'s command-flow section,
since the whole point is for an external consumer to depend on it.

## Inputs

- `src/options.sh` — `parse_options()`, the only file that needs to change for the parsing itself.
  Its Phase 1 loop (lines ~212–245), its Phase 2 verb resolution and `cmd_defaulted` promotion
  mechanism, and its Phase 3 flat scan (lines ~444–645) are the three regions in play.
- `src/index.sh` lines 643–647 and 698 — the three dispatch arms that consume `ARGS` as forwarded
  argv, which define exactly which verbs are "forwarding" for the purposes of the new boundary.
- `test/unit/ai_sandbox_spec.sh`'s `parse_options()` describe block (from line ~1820) — the
  existing behavioral contract that must keep passing. The back-compatible cases are enumerated in
  [source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md).
- The empirical failure evidence: `user-exec-interactive-verification.md` Q4 in the `flow` plan
  worktree, which documents both the silent-swallow and loud-hijack cases as observed behavior.
- Existing project state this phase depends on: nothing. It is the first phase and has no
  prerequisite from any other phase in this plan or in `flow`'s.

## Outputs

- A `parse_options()` whose grammar is left-to-right and boundary-respecting, with the forwarding
  verb set expressed once (a table, alongside the existing `GLOBAL_COMMANDS` /
  `PER_INSTANCE_COMMANDS` / `NOUN_WORDS` tables) rather than duplicated between the parser and the
  dispatcher.
- Unit coverage for the new boundary: each `ai-sandbox` flag name and command word surviving as a
  separate argv token through `user-exec`, `--` honored, the Phase 1 prescan bounded, and every
  pre-existing case still green.
- Integration coverage proving the end-to-end round trip against a live container, so the
  guarantee is not only a parser-level assertion.
- A documented argv contract in `README.md` (CLI reference) and `docs/architecture.md`
  (command-flow phase 1 / phase 10 descriptions), stating the boundary and the `--` terminator.
- **For the `flow` side:** a definitive answer to "can `flow-claude` pass a normal argv list to
  `ai-sandbox <name> user-exec`?" — expected to be yes, which removes the single-token `zsh -c`
  marshalling requirement from the `flow`-side design entirely. Whether the inner command still
  needs to be run under `zsh` for `PATH` reasons is a separate, unchanged question this phase does
  not touch.
