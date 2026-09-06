# Decision: breaking-change tolerance for the `user-exec` argv-passthrough fix

## Question

Treating everything after a forwarding verb (e.g. `user-exec`) as opaque passthrough is a
breaking CLI grammar change: `ai-sandbox <name> user-exec <cmd> --profile x` currently applies
`--profile` to `ai-sandbox` itself; after the fix that token belongs to `<cmd>`. Is a clean hard
break acceptable, or does this need a deprecation/warning period?

## Answer

**Hard break.** Ship the corrected grammar outright, with no deprecation/warning period. The
old behavior (flat flag-scanning past the forwarding verb) is a defect — it already silently
swallows or misinterprets tokens meant for the inner command — not a feature any caller
intentionally depends on. `ai-sandbox` is pre-1.0 and co-developed alongside `flow`; the
"elegant and robust" instruction is read as license to correct the grammar rather than shim
around it.
