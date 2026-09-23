# Close Raw-Exec Boot Window

## Purpose and scope

This task closes the raw-`docker exec` part of the boot-window race recorded in `docs/next-steps.md` ("Boot-window race between `enter`/`docker exec` and the firewall handshake"). It is a security fix. During a normal, *successful* boot, the ai-sandbox container's network namespace has no egress restriction at all until the firewall-init sidecar's `docker/init-firewall.sh` runs its last two IPv4 lines. Anyone who runs `docker exec` straight into the container during that time, without going through the `ai-sandbox` launcher, gets unrestricted egress. The launcher cannot close this, because a raw `docker exec` never goes through the launcher. The only fix is to shrink the time during which the namespace's OUTPUT chain is open. No standard skill covers this work, and it is new, security-sensitive iptables-ordering work, so the `## Procedure` below applies.

The user asked for this fix on 2026-09-23, after reviewing this plan.

**The window, as it stands today.** The window has four segments. Line numbers refer to the files at plan-authoring time.

- **W1: container start until the sidecar starts.** `docker/docker-compose.yaml`'s `firewall-init` service uses `network_mode: "service:ai-sandbox"`. Compose therefore starts it only after the ai-sandbox container, and its network namespace, already exist. The ai-sandbox container can be exec'd into as soon as its own PID 1 (s6-svscan) is up. Nothing inside the sidecar can act during this segment.
- **W2: sidecar start until the token is read.** `docker/init-firewall-sidecar.sh` lines 105-120 poll for the `expected-token` file that `03-init-firewall` writes. They do not touch the namespace. `03-init-firewall` writes that file only after s6-overlay's bootstrap, `01-setup-ssh`, and `02-overlay-config` have run. At planning time it reached stage 03 about 190 ms after the container's `StartedAt`.
- **W3: the script's flush until its last line.** `docker/init-firewall.sh` line 9 runs `iptables -F`. After that, every `ACCEPT` rule is appended with `-A` to a chain whose policy is Docker's default `ACCEPT` and which has no catch-all. The `LOG` and `DROP` catch-all is added only at lines 564-565. The comment at lines 546-558 explains why: an early `-P OUTPUT DROP` policy would block the script's own DNS lookups when it is re-run. IPv6 behaves the same way: `ip6tables` stays at its default `ACCEPT` until lines 604-617.
- **W4: a re-run against a live container. This segment is not limited to boot.** `docker compose up -d` restarts the one-shot `firewall-init` service on *every* invocation. That includes an idempotent `ai-sandbox <name> start` or `enter` against an instance that is already running; see the header of `test/integration/firewall_handshake_idempotent_start_spec.sh` and the "Closing the restart gap" paragraph in `docs/architecture.md`. In that case the token is still present, so the restarted sidecar immediately re-runs `init-firewall.sh`. Its `iptables -F` removes the live catch-all and reopens W3 against a running session that may have a live agent in it. Procedure step 1 must confirm this empirically. If it holds, every routine `enter` reopens the firewall briefly, so W4 is at least as serious as the boot window.

**Planning-time measurements.** These were taken on 2026-09-23 with Docker Desktop 29.6.1 and image `ai-sandbox:profile-49a9dbc1-homeddb6abe4`. Re-measure them; do not rely on these numbers.

- `iptables v1.8.11 (nf_tables)`. `iptables-restore`, `ip6tables-restore`, and the `-legacy` variants are all present in the image.
- The container's `/etc/resolv.conf` is `nameserver 127.0.0.11` (Docker's embedded DNS). The nat table carries Docker's `DOCKER_OUTPUT` DNAT rules for 127.0.0.11, which `init-firewall.sh` deliberately leaves untouched (lines 15-29).
- With no sidecar, `docker exec <c> curl https://example.com` returned `200`. This shows W1 and W2 are fully open.
- With no optional env set (no marketplaces, `network.allow`, `--allow-egress`, or capabilities), `init-firewall.sh` ran in about 60 ms. The roughly 1-2 s that `docs/next-steps.md` cites is end to end. Most of it is sidecar container start latency, plus DNS lookups when more hosts are configured.
- **The DNS path, confirmed.** Docker's embedded resolver forwards upstream queries to the `dns:` resolvers (8.8.8.8 and 8.8.4.4) from *inside this network namespace*, so those queries go through this namespace's filter OUTPUT chain. With OUTPUT set to `-o lo ACCEPT`, `LOG`, `DROP`, the command `getent ahostsv4 registry.npmjs.org` failed (exit 2) and the LOG and DROP counters went up. Adding UDP and TCP port 53 ACCEPT rules for 8.8.8.8 and 8.8.4.4 made the same lookups succeed, while `curl https://example.com` stayed blocked. The minimum baseline that keeps the script's own DNS lookups working is therefore loopback, plus DNS to the two configured resolvers (the rules in section 4, lines 144-147), plus a catch-all. That baseline allows nothing the final ruleset does not already allow.

**In scope:**

- `docker/init-firewall.sh` and `docker/init-firewall-sidecar.sh`;
- a new integration spec, suggested name `test/integration/firewall_boot_window_spec.sh`, plus any test-only shim it needs under `test/`;
- the comments in those files that describe *when* default-deny takes effect;
- `docs/architecture.md`, egress-firewall section: the "Rule shape" paragraph and the attachment paragraph that starts "This handshake gates the `cont-init.d` chain, not attachment …";
- `docs/next-steps.md`, the boot-window entry, per Requirement 10.

**Out of scope:**

- **The launcher-path race.** `start`, `enter`, and `create --enter` attach before cont-init completes. Phase 2 task 003 (`003-block-start-until-cont-init-completes.md`, followup fFSX) owns that. Do not add any wait to `src/`.
- **Task 001's halt and ordering mechanism**, meaning what happens when the sidecar *fails*, and `docker/rootfs/etc/cont-init.d/03-init-firewall`. This task is about the window while the sidecar is still *succeeding*.
- **The nonce/token handshake protocol** between `03-init-firewall` and the sidecar. `plan/overview.md` lists it under "Must not change". The sidecar may apply the baseline *before* its token wait, but the token wait, the marker content, and the marker semantics stay as they are.
- **The allow-list contents**, meaning which GitHub, Anthropic, `proxy.golang.org`, marketplace, `network.allow`, `--allow-egress`, and capability rules exist. Only the *timing* of when default-deny takes effect is in scope.
- Granting `CAP_NET_ADMIN`, or any other capability, to the ai-sandbox container.

**Parallelism.** This task does not depend on task 001 or task 002, and it touches different code files, so it can run in parallel with them. It shares two doc files with task 001. Keep to your own parts so the merge stays clean:

- `docs/next-steps.md` boot-window entry: task 001 edits only the "Current mitigation" sentence that cites the halt. This task rewrites the rest of the entry.
- `docs/architecture.md` egress section: task 001 owns "Halting on firewall failure". This task owns "Rule shape" and the timing statements in the attachment paragraph.

## Requirements

1. **No open state once the sidecar has started.** From the moment `init-firewall-sidecar.sh` starts until the container stops, the ai-sandbox namespace's IPv4 filter OUTPUT chain must never accept a packet whose destination is outside the union of the baseline and the final allow-list. The same applies to IPv6 wherever `ip6tables` is present.
   - This must hold *by construction*: an atomic commit, or an order of operations that never passes through an open state. Making the open state short is not enough. In particular, no `iptables -F` (or `-P OUTPUT ACCEPT`) may be followed by separate commands that add the catch-all back later.
   - During a first boot, W2 and W3 may pass through states that are *more* restrictive than the final ruleset.
   - **Bound.** W2, W3, and W4 must be reduced to zero open time. W1 cannot be closed from inside the sidecar. Measure it, from the ai-sandbox container's `StartedAt` to the moment the sidecar's baseline is in place, over at least 10 boots. Report the median and the maximum, and record W1 as a documented residual per Requirement 10. **The user decided (2026-09-23, after reviewing this task) not to pursue the Procedure candidate (iv) topology change for this plan** — do not implement it, and do not escalate this specific question again; a residual is the settled outcome, not a fallback pending approval. Procedure candidate (iv) stays in this document only as the recorded rationale for why W1 is left open, not as a live option.
2. **Baseline before the token wait.** The sidecar puts a minimal baseline in place *before* it starts waiting for the token. For IPv4 the baseline is: loopback ACCEPT, UDP and TCP port 53 ACCEPT to each configured `dns:` resolver, and a catch-all deny. For IPv6 it is loopback ACCEPT and a catch-all deny. Building the baseline must need no DNS lookup. The resolver list is currently hardcoded in two places, `init-firewall.sh` lines 144-147 and the compose `dns:` block. Keep the two coupled: single-source the list if you can do it cheaply, and otherwise keep the existing "coupled to that config" comment accurate.
3. **Re-run safety (W4).** The sidecar may run against a namespace that already holds a completed ruleset: the idempotent `start`/`enter` restart, or any manual re-run. In that case:
   - it must not pass through an open state;
   - it must not drop the live session back to baseline-only while it rebuilds, so a live session's allow-listed traffic (GitHub, Anthropic, and so on) keeps working across an idempotent `enter`;
   - the move from the old full ruleset to the new one must be atomic, or must never be less restrictive than either ruleset and never break allow-listed traffic;
   - if your mechanism cannot avoid a short loss of allow-listed connectivity, say so, measure it, and justify it in the report. An availability dip is acceptable only if the alternatives are clearly worse. An open state is never acceptable.
4. **The DNS bootstrap still works.** Every hostname-dependent rule must still resolve and land:
   - `proxy.golang.org` (section 2.5);
   - the `DOCKER_HOST` proxy host (section 5);
   - marketplace and `network.allow` hostnames (section 6);
   - `host.docker.internal` for `host-access`;
   - `--allow-egress` hostnames (section 6.6).

   Resolution must use the same resolver path the container's traffic uses (see the rationale at lines 460-465). If you move resolution around, for example resolving everything up front, or passing hostnames through `iptables-restore`, confirm that multi-IP answers produce the same set of rules as today, with nothing silently narrowed or widened. For reference, today `iptables -A … -d <hostname>` adds one rule per resolved IPv4 address, and the `getent` blocks add one rule per `sort -u`'d address. Keep the current best-effort behavior (`|| true`, log and skip) for names that do not resolve.
5. **The final ruleset is unchanged.** For the same inputs, the final IPv4 and IPv6 filter rulesets after a successful run must match today's:
   - the same ACCEPT set;
   - the same `web-search` and `host-access` sub-chains, with the same RETURN and fall-through behavior;
   - the same `ai-sandbox-egress-DROP: ` and `ai-sandbox-egress-ipv6-DROP: ` LOG prefixes, followed by DROP as the final catch-all.

   Allowed differences: baseline rules that are already a subset of today's rules, and rule order where order has no effect on the verdict. Capture `iptables -S` and `ip6tables -S` for the whole filter table, before and after your change, under one representative env that sets all of the following, and put the diff in the report:
   - `AI_SANDBOX_MARKETPLACES` with an `https://` entry;
   - `AI_SANDBOX_NETWORK_ALLOW` with a hostname and a CIDR;
   - `AI_SANDBOX_ALLOW_EGRESS` with a hostname, an IP, and a CIDR;
   - `AI_SANDBOX_CAPABILITIES="web-search host-access lan-access"` with `AI_SANDBOX_HOST_LISTEN_PORTS` and `AI_SANDBOX_LAN_CIDR` set;
   - `DOCKER_HOST`.

   **Constraint from an existing spec:** `test/integration/allow_egress_spec.sh` (around line 150) reads `iptables -S OUTPUT` and expects the resolved `-d <ip>/32 … --dport 443` ACCEPT to be a rule in OUTPUT itself. If your mechanism moves allow-list ACCEPTs into a user-defined chain, that spec breaks. Prefer a mechanism that keeps them in OUTPUT. If you cannot, update that spec so it asserts the same property, that the resolved IP is allow-listed and the literal hostname is not, and justify the change.
6. **The sidecar's verification still means something.** Today `init-firewall-sidecar.sh` lines 128-131 treat `ai-sandbox-egress-DROP` in `iptables -S OUTPUT` as proof that the full ruleset landed. The IPv6 check at lines 141-145 works the same way. The early baseline must not satisfy that check on its own. Give the baseline catch-all a distinct LOG prefix, or no LOG rule, or change the check so it tells "baseline only" apart from "full ruleset applied". The meaning of the completion marker (`applied`: rules applied *and* verified) and of the `applied-ipv6` content must stay the same. `container_spec.sh`'s marker and IPv6 assertions must pass without changes.
7. **Failures leave the namespace closed.** If `init-firewall.sh` aborts partway (because of `set -e`), the namespace must be left at the baseline or at the previous full ruleset, never open. If the sidecar's token wait times out, the baseline stays in place. Neither replaces task 001's halt. They only make sure the namespace itself is never left wide open while the halt happens.
8. **Idempotency is preserved.** The script must still be safe to re-run, which is the concern behind the comment at lines 546-558. If you use a chain policy of `DROP`, show that a re-run's own DNS lookups still succeed. Rewrite that comment so it describes the new mechanism.
9. **Regression coverage, red then green.** Add a deterministic spec, for example `test/integration/firewall_boot_window_spec.sh`, that fails on today's code and passes on yours. Record the red run in the report. At minimum it must include:
   - **A hold-point probe (W2).** Pin the sidecar in its token wait so the test has a deterministic hold point. One way:
     1. Run the ai-sandbox image with `docker run` on a user-defined network with `--dns 8.8.8.8 --dns 8.8.4.4`, so the embedded-DNS path matches compose, and a long `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT`.
     2. Run the sidecar entrypoint (`--network container:<c> --cap-add NET_ADMIN --user root --entrypoint /usr/local/bin/init-firewall-sidecar.sh`) with a marker directory that never receives a token.
     3. While the sidecar is held, assert that `docker exec <c> curl --max-time 5 https://example.com` fails, and that DNS still resolves.

     On today's code the curl succeeds, which is the red run.
   - **A check of every intermediate state (W3 and W4).** Run the sidecar or `init-firewall.sh` under a test-only instrumentation that records the OUTPUT chain after every command that changes it. Assert that every recorded state is closed: an unconditional terminal DROP is reachable in OUTPUT, or the policy is DROP, and no rule accepts traffic beyond the baseline plus the final allow-list. Two possible instrumentations:
     - a `PATH`-prepended shim for `iptables`, `ip6tables`, and `*-restore`, mounted into the test container;
     - an observer running `nft monitor` in the same namespace.

     Do not bake a shim into the image. Run the check twice: once on a fresh namespace (first boot), and once on a namespace that already holds the full ruleset (re-run, W4). On today's code the states right after `iptables -F` are open, which is the red run.
   - **Normal boot unchanged.** This is covered by the existing specs in Validation.

   An end-to-end timing race, such as firing `docker exec` probes in a loop from the moment the container starts, is optional. It is not deterministic, so it cannot be the regression guard. If you run one, report its result as supporting evidence.
10. **Docs and comments.**
    - **`docker/init-firewall.sh`.** Update the header, section 4, and section 7 comments to describe the mechanism, the baseline, and **how to add a future allow-list entry correctly**. Phase 2 task 001 (`001-allow-list-npm-registry.md`) will add a block "alongside section 2.5" by following the `proxy.golang.org` pattern, so that pattern must stay simple and must be documented in the script. If your mechanism changes how an entry is added (for example, into a rendered restore file instead of a direct `iptables -A OUTPUT`), say so in the script *and* in your report, so the manager can adjust task 2/001 before it runs.
    - **`docker/init-firewall-sidecar.sh`.** Update the header and the verification comments.
    - **`docs/architecture.md`**, egress-firewall section:
      - "Rule shape" currently says the script "flushes existing rules, adds explicit `ACCEPT` entries … then ends with a logged catch-all `DROP`". Correct the timing.
      - Update the attachment paragraph so it states that default-deny is in effect from the sidecar's start, and names any W1 residual.
    - **`docs/next-steps.md`.** Rewrite the boot-window entry. **Do not delete it.**
      - The raw-`docker exec` sub-case is fixed here, so remove it from the entry.
      - Keep only the launcher-path residual: `start_shell()`/`enter` exec in right after `up -d`, before the cont-init chain completes. Phase 2 task 003 (fFSX) will remove the entry entirely when it lands, because phases run in order and that task has not landed when this one runs.
      - Adjust the heading and "Proposed solution" to match.
      - If a W1 residual remains, record it as a **separate, new** `docs/next-steps.md` entry, with the measured bound and the topology option from Procedure candidate (iv). Do not put it inside the boot-window entry, or task 2/003's removal would silently drop it.
      - Leave task 001's "Current mitigation" halt wording to task 001. If both edits land, merge them.
11. **Constraints.**
    - `make lint` passes on every new or edited shell file.
    - The ai-sandbox container gains no capability.
    - `docker/docker-compose.yaml` does not change. Candidate (iv) (the topology change that would close W1) is settled as not pursued for this plan — see Requirement 1.
    - `docker/rootfs/etc/cont-init.d/03-init-firewall` does not change.

## Validation

- `make lint` passes.
- `make build` succeeds and a fresh image builds. The new spec resolves or builds the image the same way `firewall_fail_closed_spec.sh`'s `resolve_ai_sandbox_image` does.
- `shellspec test/integration/firewall_boot_window_spec.sh` passes. The report records the same assertions failing against the pre-change code.
- These specs still pass: `container_spec.sh` (all "Firewall rules" examples, including the marker, IPv6 marker, blocked `example.com`, and allowed GitHub, Anthropic, and `proxy.golang.org` examples), `container_boot_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `firewall_fail_closed_spec.sh`, `allow_egress_spec.sh`, `network_allow_spec.sh`, `web_search_spec.sh`, `host_access_spec.sh`, `lan_access_spec.sh`, `multi_capability_spec.sh`, and `flow_tools_provision_spec.sh`.
- The report contains the before/after `iptables -S` and `ip6tables -S` diff from Requirement 5 under the representative env, and shows no change to the ACCEPT set or the catch-all.
- The report contains the W1 measurement (median and max over at least 10 boots), and the W4 confirmation from Procedure step 1 with evidence.
- A manual check: against a running instance, run `ai-sandbox <name> enter </dev/null` (idempotent) while an observer in the same namespace watches OUTPUT, for example with `nft monitor` or a tight `iptables -S` loop. No open state is observed, and `curl https://github.com` from a concurrent `docker exec` loop keeps succeeding. If it does not, the report explains the dip under Requirement 3.
- `grep -n "iptables -F\|ip6tables -F" docker/init-firewall.sh` shows no flush that is followed by separately issued rule additions before a catch-all is in place. A flush that happens inside one atomic `*-restore` commit is fine.
- `docs/next-steps.md` still has the boot-window entry, now covering only the launcher-path residual. If a W1 residual remains, it has its own separate entry.

## Metadata

architectural_impact: true

## Assumptions

- The configured resolvers stay at 8.8.8.8 and 8.8.4.4 (compose `dns:`), and Docker's embedded resolver keeps forwarding upstream from inside the container's network namespace, as observed at planning time. If Procedure step 2 finds a different path on the test host, the baseline must allow whatever that path actually is, and the report must say so.
- The image's iptables uses the `nf_tables` backend, which makes an `iptables-restore` commit atomic per table. Confirm this for the image you build.
- Task 001 may land before, after, or at the same time as this task. Both edit the `docs/next-steps.md` entry and the `docs/architecture.md` egress section, in different parts; see Parallelism above.
- Docker Desktop on macOS is the supported target. IPv6 egress is not routable there, so IPv6 coverage is checked through rule state, not through live probes (see `container_spec.sh`'s IPv6 rationale).

## References

- `docs/next-steps.md` "Boot-window race between `enter`/`docker exec` and the firewall handshake".
- `docs/architecture.md` "Egress firewall: default-deny, enforced by a privilege-isolated sidecar", in particular "Closing the restart gap", the attachment paragraph, and "Rule shape".
- `docker/init-firewall.sh`: the flush (line 9), the DNS resolver rules (lines 144-147), `--allow-egress` resolution (lines 446-544), the default-deny rationale and catch-all (lines 546-565), and IPv6 (lines 572-620).
- `docker/init-firewall-sidecar.sh`: the token wait (lines 105-120) and the verification (lines 128-149).
- `docker/docker-compose.yaml`: the `firewall-init` service (`network_mode: service:ai-sandbox`, `restart: "no"`, `entrypoint: []`) and the ai-sandbox `dns:` block.
- `test/integration/firewall_handshake_idempotent_start_spec.sh` header: `up -d` restarts the sidecar on every invocation (W4).
- `test/integration/allow_egress_spec.sh` (around line 150): the out-of-band `iptables -S OUTPUT` inspection technique, and the assertion Requirement 5 must keep working.
- `test/integration/firewall_fail_closed_spec.sh`: the `docker run` and `resolve_ai_sandbox_image` pattern for image-level specs.
- `plan/phase-01-fail-closed-boot-ordering/001-halt-boot-on-firewall-failure.md`: the neighboring, independent fix for the failure path.
- `plan/phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md`: owns the launcher-path residual and the final removal of the `docs/next-steps.md` entry.
- `plan/phase-02-decided-followup-fixes/001-allow-list-npm-registry.md`: a later task that adds an allow-list block and must be able to follow the pattern you document.
- iptables-restore(8): commit semantics, and `--noflush`.

## Procedure

1. **Reproduce and measure W1-W4** against a real compose boot, launched with `ai-sandbox instances create`, and against the raw `docker run` shape.
   - Confirm W1 and W2 are open: a `docker exec … curl https://example.com` issued before the sidecar has touched the namespace succeeds.
   - Measure W1, per Requirement 1.
   - Confirm W4 directly. Against a running instance, run an idempotent `ai-sandbox <name> enter </dev/null`, and use an observer in the same namespace to show that `init-firewall.sh`'s flush reopens OUTPUT.

   Record everything in the task doc's Status section.
2. **Confirm the DNS path.** Repeat the planning experiment: apply loopback-only plus catch-all, try `getent ahostsv4`, then add resolver port 53 and try again. This fixes the exact minimal baseline for this host.
3. **Investigate the candidate mechanisms.** Compare at least (i)-(iii); (iv) is recorded below for rationale only and is not to be implemented (see its entry). The candidates can be combined; for example (ii) or (iii) for the first boot and (i) for re-runs. For each one, record:
   - whether it meets Requirement 1 by construction on both a first boot and a re-run;
   - its re-run availability behavior (Requirement 3);
   - how DNS bootstrap works under it (Requirement 4);
   - whether the final ruleset is unchanged, including the `allow_egress_spec.sh` constraint (Requirement 5);
   - its effect on the sidecar verification (Requirement 6);
   - how it fails partway through (Requirement 7);
   - how simple the extension pattern is for future allow-list additions (Requirement 10).

   The candidates:

   - **(i) Build then commit atomically, with `iptables-restore` and `ip6tables-restore`.**
     - How it works: the sidecar commits the baseline in one restore call, and only when no full ruleset is present. It then resolves every hostname to IPs up front. That works under the baseline on a first boot, and under the still-live previous ruleset on a re-run, since both allow DNS to the resolvers. Finally it renders the complete filter table and commits it in one restore call.
     - Strengths: no open state on either path, and no allow-list outage on re-run.
     - Costs: the script's structure changes the most. The restore replaces the whole filter table, including INPUT and FORWARD, which are empty today; confirm that nothing else, Docker included, writes to this namespace's filter table. The `web-search` and `host-access` sub-chains must be expressed in the restore input, and the per-hostname multi-IP expansion must be reproduced exactly. A failed restore leaves the previous table in place, which is fail-closed.
   - **(ii) Early catch-all, then insert ahead of it.**
     - How it works: put the baseline plus LOG and DROP in place first, then add every ACCEPT ahead of the catch-all. That can be done with `-I OUTPUT <n>` or by keeping a running insert position. It can also be done with a dedicated allow chain jumped to from OUTPUT, but that breaks Requirement 5's `allow_egress_spec.sh` constraint unless the spec is updated.
     - Strengths: the smallest diff to the existing block structure.
     - Costs: the `iptables -F` followed by re-adding the baseline is still a sequence of separate commands, so it is not atomic unless that step goes through `*-restore`. On a re-run it removes the live allow-list until the rebuild finishes, which is a W4 availability dip. `web-search`'s RETURN rules must still fall through to the catch-all.
   - **(iii) Chain policy `DROP`.**
     - How it works: the first actions are `iptables -P OUTPUT DROP` (and the same for `ip6tables`) plus the loopback and DNS ACCEPT rules. The policy survives `-F`, so a flush can never open the chain. Because the DNS ACCEPT rules come back before any lookup, the objection in the lines 546-558 comment no longer applies.
     - Costs: a policy does not log, so keep the LOG rule. On a re-run, `-F` still removes the live allow-list until the rebuild, the same W4 dip as (ii). The policy stays in place after an aborted run, which is fail-closed and is what we want. The sidecar verification still has to tell a completed run from a partial one (Requirement 6).
   - **(iv) Change the topology to close W1 — settled as not pursued; recorded for rationale only, not a live option.** A container that holds the firewall capability, or a netns-holder container, owns the network namespace and applies at least the baseline *before* the ai-sandbox container starts. ai-sandbox then joins that namespace (`network_mode: service:<holder>`). This is the only candidate that would close W1, and it would need to contend with:
     - the `dns:` and `extra_hosts:` settings and network membership, which would move to the holder;
     - the lifetime of the namespace when the holder exits;
     - the launcher's reliance on `container_name: ai-sandbox-<name>`, labels, and `reset_firewall_handshake()`;
     - docker-socket-proxy name resolution;
     - the unchanged token handshake;
     - keeping the privileged holder out of the agent's reach.

     **Do not implement (iv).** The user reviewed this trade-off on 2026-09-23 and chose to record W1 as a measured residual rather than take on this topology change in this plan — see Requirement 1. Do not re-raise this as an escalation; the decision is settled. `docker/docker-compose.yaml` stays unchanged (Constraints, above).

   I have left the choice among (i)-(iii) to you on purpose. (i) looks strongest on paper because it is the only one that also closes W4 without an outage, but it has the largest restructuring cost and the most exact-equivalence risk. Justify the choice with measurements.
4. **Pick one mechanism, or a combination, and implement it.** Keep the change as small as the requirements allow.
5. **Write the spec. Run it red on the pre-change code, then green.** Then run every spec listed in Validation.
6. **Capture the before/after ruleset diff** (Requirement 5) and do the manual W4 check.
7. **Update the comments and docs** per Requirement 10.
8. **Report.** Include:
   - the chosen mechanism and the rejected alternatives, with reasons;
   - the W1-W4 measurements, before and after;
   - the ruleset diff;
   - the red and green evidence;
   - any W4 availability dip;
   - whether the allow-list extension pattern changed. If it did, include the exact guidance Phase 2 task 001 needs;
   - every residual window you know of, with its status.

## Checkpoint hints

- After the W1-W4 reproduction, the DNS-path confirmation, and the candidate evaluation are recorded in the task doc's Status section.
- After the mechanism is implemented in `init-firewall.sh` and `init-firewall-sidecar.sh`, with a green manual hold-point check.
- After `firewall_boot_window_spec.sh` is red, then green, and the affected specs pass.
- After the comment and doc updates.
