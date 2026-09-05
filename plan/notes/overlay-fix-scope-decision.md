# Decision: scope of the config-overlay UID fix (`--static-playground` in or out)

## Question

The copy-on-write `~/.config` overlay's UID-loss defect also affects `--static-playground`'s
overlay (`~/playground`, potentially 19GB+, multi-repo) — same root cause, but a full recursive
`chown` there is a much larger cost than the same operation over `~/.config`. Should the fix
cover `--static-playground` now too?

## Answer

**Config only, for now.** Fix `~/.config`'s overlay in this phase (small, fast, and on the
integration's core path — mirror mode always uses it). Treat `--static-playground`'s identical
defect as a separate followup once its actual recursive-chown cost is measured empirically
(research request `overlay-ownership-fix-verification.md`, question 4, already covers this
measurement) — `--static-playground` is opt-in and not on this integration's critical path, so
its fix can be scoped and prioritized independently once the real cost is known.

**Action for the manager:** once `overlay-ownership-fix-verification.md`'s question 4 answer
lands, file a followup in `ai-sandbox`'s `plan/followups.yaml` for the `--static-playground`
overlay UID defect (referencing this decision and the measured cost) rather than letting it go
untracked.
