# Docker Compose Firewall Comment

## Purpose and scope

Verify and, if needed, fix followup `ZiET` (research group 8): `docker/docker-compose.yaml`'s firewall-handshake volume comment(s) may describe a stale, pre-task-006 "consumer clears stale marker before polling" mechanism, when the actual current mechanism is a content-comparison handshake where the producer (`docker/init-firewall-sidecar.sh`) writes a fresh per-lifecycle token and `03-init-firewall` (the consumer) only ever compares content, never clears. Pure documentation/comment edit — no code or behavior changes.

**This may already be resolved.** This planning pass read `docker/docker-compose.yaml`'s two firewall-handshake-related comments (the inline `volumes:` comment on the `ai-sandbox` service and the top-level `volumes:` block comment) in full, and found both already describe the current content-comparison, producer-writes-token mechanism accurately, with no remaining "wait stage clears" language. Do your own independent verification before concluding this — the file may have changed since this planning pass, and a targeted `grep` search only catches literal phrase matches, not a subtler mischaracterization.

## Requirements

1. Read `docker/docker-compose.yaml` in full, paying particular attention to every comment mentioning `firewall-handshake`, `03-init-firewall`, or `init-firewall-sidecar.sh`.
2. Read `docker/init-firewall-sidecar.sh` in full (the producer) and `docker/rootfs/etc/cont-init.d/03-init-firewall` in full (the consumer) to confirm, directly from the current scripts, which side clears stale marker state and when. As of this planning pass: `init-firewall-sidecar.sh` (the producer) is the one that only ever writes the token-qualified marker (never clears independently of writing); `03-init-firewall` (the consumer) generates a fresh per-lifecycle token as its first action and only ever compares marker *content* against that token — it does not "clear" anything as part of its wait/poll loop. Confirm this description is still accurate against the actual scripts; do not take this task document's restatement as ground truth.
3. Compare every firewall-handshake-related comment in `docker/docker-compose.yaml` against what you confirmed in step 2. If any comment still describes the older "the wait stage clears any stale marker before polling" mechanism (or any other description inconsistent with the current producer-writes/consumer-compares invariant), rewrite it to accurately describe the current mechanism — matching the level of detail and tone of the surrounding comments (concise, one-to-a-few sentences, pointing at the relevant script(s) by path).
4. If, after this investigation, you confirm every existing comment is already accurate (as this planning pass found), make no edit and state this clearly in your final report, including which comments you checked and against which script lines.

## Validation

- If an edit was made: `git diff --stat` shows exactly one file changed, `docker/docker-compose.yaml`, and the diff is confined to comment lines (no `volumes:`, `environment:`, or other functional YAML key changed).
- If no edit was made: `git status` shows no changes, and the final report states explicitly that verification found the existing comments already accurate, with the specific lines/scripts checked.
- `grep -n -i "clears any stale\|wait stage clears" docker/docker-compose.yaml` returns no matches either way (confirming the stale phrasing, if it ever existed, is gone).
- No other file in the repository changed.

## References

- [`docker/init-firewall-sidecar.sh`](../../docker/init-firewall-sidecar.sh) — the producer script; its own header/inline comments already carry a detailed rationale for the content-comparison handshake.
- [`docker/rootfs/etc/cont-init.d/03-init-firewall`](../../docker/rootfs/etc/cont-init.d/03-init-firewall) — the consumer script.
- [`docs/architecture.md`'s "Egress firewall" section, "Handshake between the two containers" and "Closing the restart gap" subsections](../../docs/architecture.md#egress-firewall-default-deny-enforced-by-a-privilege-isolated-sidecar) — the authoritative prose description of the current handshake mechanism, useful as a cross-check.
- [`plan/notes/doc-followups-research.md`](../notes/doc-followups-research.md) — Group 8.
