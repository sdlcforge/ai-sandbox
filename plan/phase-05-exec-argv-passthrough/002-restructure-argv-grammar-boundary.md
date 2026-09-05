# Restructure Option Parsing Around An Argv Passthrough Boundary

## Purpose and scope

The core of the phase, entirely within `parse_options()` in `src/options.sh`. Today, Phase 1 (a
prescan, lines ~212-245) and Phase 3 (a flat scan, lines ~444-645) each independently re-scan every
argv token for `ai-sandbox`'s own flag names, including tokens that belong only to a forwarding
verb's own command (`user-exec`, `root-exec`, the unrecognized-verb `docker compose` fall-through).
A literal `--` does not stop this scan today. Confirmed empirically
(`plan/notes/user-exec-interactive-verification.md` Q4): as separate argv tokens, `--help` hijacks
ai-sandbox's own help, `--profile x` exits 1, `--json`/`--mode static` are silently swallowed — even
when those tokens were clearly meant for the *inner* command.

This task makes the passthrough boundary real: once a forwarding verb has been resolved as this
invocation's command, **every remaining token is opaque passthrough** — copied byte-for-byte into
`ARGS` for the inner command — and is never flag-scanned again by any later stage.

**This is a hard, user-approved breaking change with no deprecation period** (see
[cli-grammar-breaking-change-decision.md](../notes/cli-grammar-breaking-change-decision.md)): e.g.
`ai-sandbox <name> user-exec <cmd> --profile x` currently applies `--profile` to `ai-sandbox`
itself; after this change that token belongs to `<cmd>`. Ship the corrected grammar outright — no
warning path, no compatibility flag.

## Requirements

### Bound the Phase 1 prescan, and relocate four flags out of it

Bound the Phase 1 prescan so it stops at the first token that is not one of its own recognized
flags — concretely, the first positional token, which for a per-instance invocation is `<name>`.

`--force`, `--yes`/`-y`, `--quiet`/`-q`, and `--help`/`-h` are handled **only** in the Phase 1
prescan today and do not appear in the Phase 3 flag set (per
[source-survey-of-the-six-gaps.md](../notes/source-survey-of-the-six-gaps.md)). Once the prescan
stops at the first non-flag token, invocations like `ai-sandbox mybox delete --force`,
`ai-sandbox mybox stop -q`, and `ai-sandbox mybox --help` would lose their handler unless these four
flags are **also** accepted in the post-command scan for non-forwarding verbs. This is a named,
non-obvious sub-deliverable, not an edge case to discover later: **every non-forwarding verb must
keep its current flag surface**, including these four flags in every position they work today. This
is the largest single source of back-compat regression risk in the phase — test it explicitly (see
Validation).

In particular, `--help` must no longer short-circuit to `CMD=help` when it appears *after* a
forwarding verb (it must become part of that verb's opaque payload instead), while
`ai-sandbox --help` and `ai-sandbox mybox --help` continue to work exactly as today.

### Establish the passthrough boundary

Once Phase 2's verb resolution (unchanged — see below) determines this invocation's command is a
forwarding verb, every token remaining after that verb goes into `ARGS` **byte-for-byte**, and the
Phase 3 flat scan (lines ~444-645) must never see any of them. Consult the forwarding-verb table
from task 001 rather than re-testing verb names inline.

### Make `--` a genuine, universal end-of-`ai-sandbox`-options terminator

A literal `--` must terminate `ai-sandbox`'s own option scanning across **both** the Phase 1 prescan
and the Phase 3 flat scan — not merely break the Phase 1 loop as it may today. Define and test its
interaction with `cmd_defaulted` promotion (e.g. `ai-sandbox mybox -- --clean`, where `CMD` defaults
to `enter`): the defaulted command must still resolve correctly, and everything after `--` must be
treated as opaque exactly as it would be after an explicit forwarding verb.

### Preserve verb resolution and `cmd_defaulted` promotion

Phase 2's verb resolution logic and the `cmd_defaulted` promotion mechanism are unchanged by this
task — only the option-scanning boundary around them changes.

### Loud failure, not silent swallowing

Any boundary violation (a case the implementation cannot cleanly classify) must error loudly with a
message naming the boundary that was violated — never silently drop or misinterpret a token.

### Unrecognized-verb fall-through stays unconditional

Preserve today's behavior: an unrecognized verb continues to fall through unconditionally to
`docker compose <word>` (not gated on a known-subcommand allowlist). This is the conservative,
non-scope-expanding choice; a misspelled verb (e.g. `stpo` for `stop`) will now fail inside
`docker compose` rather than at the `ai-sandbox` boundary, which is an accepted, named tradeoff of
this design, not a defect to fix here.

## Validation

**Hard back-compat contract — these existing assertions in `test/unit/ai_sandbox_spec.sh` must pass
UNMODIFIED** (from [source-survey-of-the-six-gaps.md](../notes/source-survey-of-the-six-gaps.md)):
line 1994 (`mybox stop --profile x`), line 1945 (`myname --profile x start`), line 1972
(`myname --profile x start stop`), lines 1935/2002 (`mybox --add-marketplace file:///two
--enable-plugin flow --clean`), line 1896 (`instances create mybox --mode static`). **Editing a
pre-existing assertion to accommodate the new grammar is a halt-and-report condition, not a fix** —
if one of these appears to require editing, stop and report rather than changing the assertion.

- Explicitly test the four relocated flags (`--force`, `-y`/`--yes`, `-q`/`--quiet`, `-h`/`--help`)
  in every position they must keep working: before the command word, and for every non-forwarding
  verb.
- Explicitly test `--` in every position (before a verb, after a verb, interacting with
  `cmd_defaulted` promotion) and confirm it universally terminates `ai-sandbox`'s own scanning in
  both phases.
- Confirm a forwarding verb's trailing tokens reach `ARGS` unmodified, byte-for-byte, including
  tokens that look like `ai-sandbox`'s own flags (`--help`, `-q`, `-y`, `--json`, `--clean`,
  `--profile x`, `--mode static`).
- `make build`, `make lint`, and full `make test.unit` pass.
- Report the finalized grammar in prose (the passthrough boundary rule, the `--` terminator
  semantics, and the relocated-flag list) so tasks 003, 004, and 005 can work from a settled
  contract without re-deriving it.

## References

- [Phase summary](../phases/exec-argv-passthrough.md)
- [Source survey of the six gaps](../notes/source-survey-of-the-six-gaps.md)
- [CLI grammar breaking-change decision](../notes/cli-grammar-breaking-change-decision.md)
- [user-exec interactive verification](../notes/user-exec-interactive-verification.md) (Q4: the
  flag-flat-scanning proof)

## Metadata

architectural_impact: true

## Status

Implementation outcome: **succeeded** (2026-09-05).

Affected source files:

- [`src/options.sh`](../../src/options.sh) — all parsing changes live here.
- [`test/unit/ai_sandbox_spec.sh`](../../test/unit/ai_sandbox_spec.sh) — new
  `parse_options() — argv passthrough boundary (phase-05 task 002)` describe block
  (83 new examples). **Additions only; zero pre-existing lines changed or deleted**
  (`git diff` on this file is 100% `+` lines), so the hard back-compat contract in
  `## Validation` holds by construction.

`src/index.sh` was **not** modified — the boundary is entirely a parse-time concern and
task 001's `is_forwarding_verb()` / `FORWARDING_VERBS` table was reused as-is.

### The finalized grammar (contract for tasks 003, 004, and 005)

**1. The passthrough boundary.** `ai-sandbox`'s own option scanning is left-to-right and
stops for good at the first of two boundaries, whichever comes first:

- **A forwarding verb resolving as this invocation's command.** A verb is forwarding when
  `is_argv_passthrough_command <word> "${PER_INSTANCE_COMMANDS}"` (new, `src/options.sh`)
  is true, which is exactly: (a) `<word>` is a `FORWARDING_VERBS` member (`user-exec`,
  `root-exec`), or (b) `<word>` is *not* a `PER_INSTANCE_COMMANDS` member at all, i.e. the
  unrecognized-verb `docker compose <word>` fall-through. Case (b) is the parse-time
  expression of `src/index.sh`'s trailing dispatch `else`; it stays unconditional (no
  known-subcommand allowlist), so `stpo` now fails inside `docker compose` rather than at
  the `ai-sandbox` boundary — the accepted tradeoff this task doc names.
- **A literal `--`** (see 2 below).

Past either boundary every remaining token is opaque: copied byte-for-byte into `ARGS`,
never matched against `ai-sandbox`'s own flag names, never consumed as a flag's *value*,
and never promoted to `CMD` — however it is spelled (`--help`, `-q`, `-y`, `--json`,
`--clean`, `--profile x`, `--mode static`, `stop`, …). The check is the first statement in
the Phase 3 loop body, so no `case` arm can see a post-boundary token.

The boundary opens at all three places a forwarding verb can be resolved:
`<name> <verb> …` (Phase 2 verb slot), bare `<verb> …` against the default instance
(Phase 2's no-name per-instance branch), and `<name> --profile x <verb> …` (Phase 3's
pre-existing `cmd_defaulted` command-word promotion).

**2. The `--` terminator.** A literal `--` is a genuine, universal
end-of-`ai-sandbox`-options terminator, honored in **both** the Phase 1 prescan and the
Phase 3 scan. `ai-sandbox` consumes it — it does not reach `ARGS`. After it:

- Phase 1 stops; Phase 3 treats every remaining token as opaque, including a bare word
  that would otherwise have been promoted to `CMD` (promotion is part of `ai-sandbox`'s
  own scanning).
- The *operand* grammar still applies to whatever is left, POSIX-style: `ai-sandbox --
  mybox stop --profile x` yields `SANDBOX_NAME=mybox`, `CMD=stop`, `ARGS=(--profile x)`,
  `PROFILES=()`.
- Because `--` itself starts with `-`, a `--` written immediately after `<name>` never
  reaches the verb slot: `ai-sandbox mybox -- --clean` resolves `CMD=enter` via the normal
  `cmd_defaulted` path and yields `ARGS=(--clean)` with `CLEAN_SLATE=false`. Likewise
  `ai-sandbox mybox -- start` → `CMD=enter`, `ARGS=(start)`.
- A second `--` is payload: `ai-sandbox mybox -- -- --clean` → `ARGS=(-- --clean)`. Any
  `--` after a forwarding verb is payload too: `<name> user-exec myprog -- --flag` →
  `ARGS=(myprog -- --flag)`.

**3. The bounded Phase 1 prescan and the four relocated flags.** The prescan consumes only
`--force`, `--yes`/`-y`, `--quiet`/`-q`, `--help`/`-h`, and `--`, and stops at the first
token that is none of those — for a per-instance invocation, `<name>`. Those same four
flags are now also accepted by the Phase 3 post-command scan, so they keep working:

- before the command word (`ai-sandbox --force mybox stop`);
- after every non-forwarding verb (`<name> delete --force`, `<name> stop -q`,
  `<name> build -y`, `<name> detail -q`, …) — covered by a parameterized example over all
  ten `PER_INSTANCE_COMMANDS` non-forwarding verbs;
- between the name and its verb, via promotion (`<name> --force stop`).

`--help`/`-h` inside `ai-sandbox`'s own option space resolves to `CMD=help` with
`SANDBOX_NAME`/`SANDBOX_NAME_KIND` cleared and `ARGS` emptied — byte-identical to what
`ai-sandbox --help` has always produced — and it stops scanning immediately, so
`ai-sandbox mybox --help --profile` still prints help rather than erroring on the
value-less `--profile` (matching the old prescan's short-circuit). Clearing
`SANDBOX_NAME_KIND` is what keeps `ai-sandbox <unknown-name> --help` printing help instead
of tripping Phase 3.5's verb-gating. Past the boundary, `--help` is payload:
`<name> user-exec claude --help` keeps `CMD=user-exec`, `ARGS=(claude --help)`.

**4. Loud failure.** A flag-looking token in the first operand slot (`ai-sandbox --json
mybox detail`, `ai-sandbox --profile x mybox start`) now errors naming the boundary it
violated — "`'--json'` is not one of ai-sandbox's pre-command options (--force, --yes/-y,
--quiet/-q, --help/-h, --) …" — instead of the misleading "sandbox name '--json' is
invalid" this shape produced before. Suppressed after an explicit `--`, where a
leading-dash token is an ordinary (still invalid) operand and the plain invalid-name error
is the accurate diagnosis.

**5. One deliberate narrowing, reported for tasks 003/005.** The four prescan flags are no
longer accepted *inside* the two-word noun grammar — between `instances`/`profiles` and
its sub-verb or name (`ai-sandbox instances --force ls`, `ai-sandbox instances create -y
foo`). The prescan now stops at `instances`, and the noun grammar has no promotion step to
recover a displaced sub-verb the way the per-instance shape does. Both shapes fail loudly
("not a recognized command" / "sandbox name '--force' is invalid"), never silently. Every
other flag already behaved this way there (`ai-sandbox instances --mode static ls` has
always failed); these four were the only exception. The working spellings are
`ai-sandbox --force instances ls` and `ai-sandbox instances create foo --force`, both
covered by new examples. This falls out of the required "prescan stops at the first
positional token" bound rather than being a free choice.

### Validation summary

- `make build`: passed.
- `make lint`: passed (shellcheck clean, empty report).
- `make test.unit`: **457 examples, 7 failures** — up from a 374/7 baseline measured on
  this worktree's parent commit before any edit. All 83 new examples pass; the 7 failures
  are byte-identical to the baseline and to task 001's recorded pre-existing set
  (`delete`/`stop`/`clean`/`fix-ssh` dispatch examples asserting `qecho` text suppressed by
  the `QUIET=1` default — already-documented followup `Trit`). None touches `parse_options`
  or the passthrough dispatch arms.
- Hard back-compat contract: the named assertions at spec lines 1896, 1935, 1945, 1972,
  1994, and 2002 pass **unmodified**; no pre-existing assertion required editing, so the
  halt-and-report condition never triggered.
- End-to-end smoke against the built `bin/ai-sandbox.sh` with a stubbed `docker`:
  `ai-sandbox <name> user-exec claude --help --json --profile x` produces
  `docker compose … exec -u <user> ai-sandbox claude --help --json --profile x`; and
  `ai-sandbox --help`, `<name> --help`, `<unknown-name> --help`, `<name> stop --help` all
  still print `ai-sandbox`'s own help.
