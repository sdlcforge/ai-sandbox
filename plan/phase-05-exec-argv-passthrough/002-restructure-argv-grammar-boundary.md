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
