## Answer

User decision (2026-09-28), resolving flagged question 1 in the cli-sanity planning report:

Global options should be accepted **before** the command word, and command-specific options **after** it — if that distinction is achievable without adding significant code. If enforcing the distinction adds more code than it is worth, options may be accepted anywhere.

Applies to tasks 003 (--version), 006 (-v/--verbose), 009 (README/help reconciliation) and the `--no-isolate-config` / `--static-playground` question: accept those flags before the command word if feasible without excess code (bounded prescan in src/options.sh; keep argv passthrough behavior Flow relies on intact); otherwise accept them anywhere. README/help must document the grammar actually implemented. Other planner assumptions (quiet default retained with -v and a notice level; kill-local-ai non-TTY refusal exit 3; HOME-skip for the plugin preflight) stand.
