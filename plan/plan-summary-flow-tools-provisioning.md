# Flow Tools Provisioning

## Purpose and scope

This plan resolved followup `NbZK`: `sdlcforge/flow`'s own repo ships a
provisioning entrypoint (`make link` / `scripts/provision-flow-tools.sh`)
that puts `flow-claude` on `PATH` via `bun link` and builds/verifies the host
`flow-mcp` binary, but that fix does nothing on its own unless something
inside an ai-sandbox container actually invokes it. The plan added that
invocation as a new, conditional, idempotent, non-fatal `cont-init.d` stage,
so an interactive container session with the `flow` plugin enabled gets a
working `flow-claude` on `PATH` (and, best-effort, a built `flow-mcp` binary)
with no manual step, in either `mirror` or `static` mode.

Partway through execution the plan was amended, before any task had started,
to add a second, independent fix in the same phase: a dedicated, always-on
`docker/init-firewall.sh` allow-list entry for `proxy.golang.org`, closing
the Go-module-proxy half of a cold-Go-module-cache network-egress caveat the
original investigation had left as a documented, `web-search`-opt-in-only
gap. `sum.golang.org` and any other Go-toolchain host were deliberately left
out of scope for that fix. A second phase, added automatically by the
architectural-implications check because the change introduces a new
`cont-init.d` subsystem and firewall allow-list entry, updated
`docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and `README.md`
to describe the new stage, its ordering and non-fatal constraints, and the
new allow-list entry (and the caveat it does not close).

No other change to `docker/init-firewall.sh`'s default allow-list, no new
general network capability, and no change to how Claude Code itself
installs/enables plugins or registers marketplaces was in scope. No `git
clone` step was introduced anywhere — the investigation established that
whatever marketplace owns the `flow` plugin already has a materialized
`installLocation` on disk by the time the new stage runs, in every
currently-supported mode.

## What was done

### Phase 01 — Flow Tools Provisioning

- [001-add-flow-tools-cont-init-script.md](./phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md) — added `docker/rootfs/etc/cont-init.d/11-flow-tools-provision`, a POSIX-`sh`, never-`set -e`, always-`exit 0` `cont-init.d` stage that reads the host-mirrored `settings.json` for every enabled `flow@<marketplace>` plugin, resolves each marketplace's `installLocation` (preferring `known_marketplaces.json`, falling back to `extraKnownMarketplaces`, never the per-plugin cache path), and runs that marketplace's `scripts/provision-flow-tools.sh` as the host-mirrored user via the same `_run()`/`s6-setuidgid` helper `10-plugin-setup` uses.
- [002-add-flow-tools-provisioning-integration-test.md](./phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md) — added `test/fixtures/plugins/fake-flow-marketplace/` (plus a `fake-flow-marketplace-failing/` variant) and `test/integration/flow_tools_provision_spec.sh`, covering the enabled, idempotent-rerun, absent (`--mode static`), and non-fatal-on-failure cases for the new stage across three isolated named instances; the live `shellspec` run against real container boots could not be executed in-session (blocked by a genuine host-side `claude`/plugin-worker conflict) and remains unverified end-to-end.
- [003-add-proxy-golang-org-firewall-allow-list.md](./phase-01-flow-tools-provisioning/003-add-proxy-golang-org-firewall-allow-list.md) — added a dedicated, always-on "2.5. proxy.golang.org (Go module proxy)" block to `docker/init-firewall.sh`, resolving the host per-boot via `getent ahostsv4` (not a hardcoded CIDR, since Google publishes no narrow stable range for this host) with `|| true` guards on every fallible call, plus a reachability regression test in `test/integration/container_spec.sh` that empirically confirmed HTTP `200` from the resolved host.

### Phase 02 — Documentation Updates

- [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — added a new "Flow-tools provisioning" subsection to `docs/architecture.md`'s Key design decisions describing the `11-flow-tools-provision` stage, its non-fatal constraint, and the `proxy.golang.org` allow-list entry (framed as a deliberate third firewall posture, distinct from both the GitHub/Anthropic baseline tier and the opt-in capability tier); added a one-line cross-reference to `docs/ai-sandbox-profiles-spec.md`'s `web-search` capability entry; and added a new "Automatic dev-tooling provisioning: the `flow` plugin" subsection to `README.md`'s Plugin support section.

## Diagrams

<!-- For AI agents and non-visual readers: a left-to-right dependency graph with two subgraphs, one per phase. Phase 1 contains three completed tasks: task 1 (cont-init script) feeds into task 2 (its integration test, a hard sequential dependency); task 3 (firewall allow-list entry) has no edge to either — it is independent and was parallel-eligible with task 1. Phase 1 as a whole feeds into Phase 2's single task (doc updates), which depended on Phase 1 landing first. All four task nodes are marked done. -->
```mermaid
graph LR
  subgraph Phase_01["Phase 01 — Flow Tools Provisioning"]
    A1["001-add-flow-tools-cont-init-script"]:::done
    A2["002-add-flow-tools-provisioning-integration-test"]:::done
    A3["003-add-proxy-golang-org-firewall-allow-list"]:::done
    A1 --> A2
  end
  subgraph Phase_02["Phase 02 — Documentation Updates"]
    B1["001-update-architecture-docs"]:::done
  end
  Phase_01 --> Phase_02
  classDef done fill:#c8f7c5,stroke:#27ae60
```

<!-- For AI agents and non-visual readers: a same-day (2026-07-25) timeline of the four task merge commits, ordered by merge time: 001-add-flow-tools-cont-init-script merged first (16:00:38), 003-add-proxy-golang-org-firewall-allow-list merged next (16:03:51, confirming it landed in parallel with/shortly after task 1 rather than depending on it), 002-add-flow-tools-provisioning-integration-test merged after that (16:11:58, consistent with its dependency on task 1), and 001-update-architecture-docs (Phase 2) merged last, roughly 49 minutes later (17:00:24), after Phase 1 had fully landed. -->
```mermaid
gantt
    title Flow Tools Provisioning — Merge Timeline (2026-07-25)
    dateFormat  HH:mm:ss
    axisFormat  %H:%M
    section Phase 1 — Flow Tools Provisioning
    001-add-flow-tools-cont-init-script              :done, 16:00:38, 1m
    003-add-proxy-golang-org-firewall-allow-list      :done, 16:03:51, 1m
    002-add-flow-tools-provisioning-integration-test  :done, 16:11:58, 1m
    section Phase 2 — Documentation Updates
    001-update-architecture-docs                      :done, 17:00:24, 1m
```

## Git landmarks

| Task | Branch | Commit | Merge |
|------|--------|--------|-------|
| [001-add-flow-tools-cont-init-script.md](./phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md) | — | `5940f30` | `cea9b8e` |
| [002-add-flow-tools-provisioning-integration-test.md](./phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md) | — | `026dfbd` | `b316ee5` |
| [003-add-proxy-golang-org-firewall-allow-list.md](./phase-01-flow-tools-provisioning/003-add-proxy-golang-org-firewall-allow-list.md) | — | `2fdf4a0` | `b9eed69` |
| [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) | — | `2e0c76b` | `9eb92c3` |

All four commit and merge hashes above resolved via `git rev-parse` in this
worktree. All four recorded branch names
(`phase-01-task-01-add-flow-tools-cont-init-scrip`,
`phase-01-task-02-add-flow-tools-provisioning-in`,
`phase-01-task-03-add-proxy-golang-org-firewall`,
`phase-02-task-01-update-architecture-docs`) no longer resolve — each was
deleted after its merge, per this project's normal per-task branch cleanup
(confirmed routine via `git branch -a`, not a data-integrity gap).

## Follow-ups

The following items were recorded in `plan/followups.yaml` tagged
`plan/phase:flow-tools-provisioning` (that file uses a tag-based schema
rather than `## Todos`/`### Follow-ups`/`### Blockers` markdown headings; no
item under this tag represents an open blocker — all four tasks are done and
merged):

- **`Fg3l`** — `make lint`'s shellcheck coverage does not actually reach
  `docker/rootfs/etc/cont-init.d/*` (new file or any pre-existing sibling):
  `make/15-dynamic-resources.mk`'s `SDLC_ALL_SHELL_FILES` glob only matches
  `*.sh`, and `cont-init.d` scripts are extension-less by s6-overlay
  convention. Pre-existing gap affecting all `cont-init.d` scripts equally,
  not introduced by this task; a fix would live in generated Makefile
  fragments. Candidate follow-up: extend the glob to also match
  extension-less files under `docker/rootfs/etc/cont-init.d/`.
- **`NvyJ`** — ShellSpec's `-E`/`--example` CLI filter flags appear
  non-functional in this project's ShellSpec 0.28.1/`.shellspec` setup (every
  pattern tried, including on an unrelated pre-existing spec file, returned
  "0 examples, 0 failures"). Worked around via line-number selectors
  (`shellspec file:line`). Pre-existing tooling quirk unrelated to this
  plan's diff; flagged in case it affects other agents' validation workflows.
- **`TCXT`** — The full-suite `container_spec.sh` run surfaced 2 pre-existing,
  out-of-scope failures in the `sandbox-volumes` `Describe` block ("reports
  clean status on an untouched overlay", "shows a diff for the drifted
  path"), caused by this worktree's/host's real `~/.config` drift, not by
  anything this plan touched. Matches already-tracked followup `Jis0`.
- **`RUNI`** — The live-Docker `shellspec test/integration/flow_tools_provision_spec.sh`
  run (all four scenarios: enabled marker-write, idempotent re-run to 2
  lines, absent-case marker absence under `--mode static`, and
  non-fatal-on-failure boot-success) has not been executed against real
  containers in this plan's execution and needs to be run in an environment
  where `./bin/ai-sandbox.sh detail --test-check` reports clean (e.g. CI, or
  a host with no other concurrently-running Flow/claude sessions) before
  task 002 can be considered fully validated end-to-end.
- **`XPaW`** — "Ratified: cont-init boot-exec trust." `11-flow-tools-provision`
  executes a resolved marketplace's `scripts/provision-flow-tools.sh` as the
  host-mirrored user, unconditionally, on every container boot. In `mirror`
  mode a once-compromised session could plant a fake `flow@<marketplace>`
  entry and get it re-executed on every subsequent boot — a materially
  broader automatic-execution window than Claude Code's own plugin-hook/MCP
  loading. The user explicitly reviewed and ratified this as an incremental
  extension of the already-accepted `mirror`-mode threat model (the container
  already bind-mounts `~/.claude` read-write and carries a broad
  host-mirrored-user NOPASSWD sudo grant), mirroring how followup `eDtU`
  ratified the `--allow-egress` CIDR-breadth tradeoff. Recorded for future
  awareness/audit; not an open action item.
- **`bmRd`** — "proxy.golang.org DNS keeps only 1st IP." The new
  `proxy.golang.org` firewall block keeps only the first line of `getent
  ahostsv4 proxy.golang.org`'s output (`head -n1`), unlike the
  `--allow-egress` block a few sections down, which resolves and allow-lists
  every distinct IP via `sort -u`. `proxy.golang.org` sits behind Google's
  infrastructure and could plausibly exhibit similar round-robin/unequal
  weighting behavior. Reliability/availability concern only (fail-closed, not
  fail-open). Candidate follow-up: resolve and allow-list every distinct A
  record the same way the `--allow-egress` block does.

No blockers were recorded for this plan.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Flow Tools Provisioning

- [x] [001-add-flow-tools-cont-init-script.md](./phase-01-flow-tools-provisioning/001-add-flow-tools-cont-init-script.md) — tier `sonnet-high` · branch `phase-01-task-01-add-flow-tools-cont-init-scrip` · commit `5940f30` · merge `cea9b8e6dc225c42901b1a28609faec3bf891d2d`
- [x] [002-add-flow-tools-provisioning-integration-test.md](./phase-01-flow-tools-provisioning/002-add-flow-tools-provisioning-integration-test.md) — tier `sonnet-med` · branch `phase-01-task-02-add-flow-tools-provisioning-in` · commit `026dfbd` · merge `b316ee58afd9d79efb2bc30616ee66042d7b138b`
- [x] [003-add-proxy-golang-org-firewall-allow-list.md](./phase-01-flow-tools-provisioning/003-add-proxy-golang-org-firewall-allow-list.md) — tier `sonnet-med` · branch `phase-01-task-03-add-proxy-golang-org-firewall` · commit `2fdf4a0` · merge `b9eed69b1c9864877747dbbaaef9e4ad703ad5a0`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `phase-02-task-01-update-architecture-docs` · commit `2e0c76b` · merge `9eb92c332c838dd766846b17acadf40ec431a65c`
