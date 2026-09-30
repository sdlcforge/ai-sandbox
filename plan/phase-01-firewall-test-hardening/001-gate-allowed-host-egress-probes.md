# Gate Allowed-Host Egress Probes

## Purpose and scope

Add the `AI_SANDBOX_SKIP_EGRESS_NET` opt-out to the three network-dependent allowed-host egress probes in `test/integration/container_spec.sh`. The disallowed-host probes in the same file already have it. This is a test-only edit to that one file. No standard skill applies; follow the implement-task procedure.

This task resolves project followup **Qp8z**. Close it when the task lands.

## Requirements

1. In `test/integration/container_spec.sh`, inside `Describe 'Firewall rules'`, add the following line as the first statement of each of the three `It` blocks listed below. Locate them by example name, because line numbers may have drifted.

   ```bash
   Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]
   ```

   This is byte-for-byte the guard already used by `It 'blocks egress to a disallowed host'`. Put it before the block's explanatory comment, as that example does.
   - `It 'still allows egress to a default-allow-listed host'` (curl to `https://github.com`)
   - `It 'still allows egress to api.anthropic.com (5bMD CIDR fix)'`
   - `It 'still allows egress to proxy.golang.org (phase-01 task 003)'`
2. Change nothing else. Leave every other example alone, including the non-network marker-based checks (`'applied the firewall via the firewall-init sidecar during container init'`, `'applies an IPv6 default-deny policy (security-003)'`). The SSH probe (gated by `AI_SANDBOX_SKIP_SSH_NET`) and all existing comments also stay as they are.

## Validation

- `grep -c "Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET'" test/integration/container_spec.sh` prints `5` (previously `2`).
- `git diff --stat -- . ':!plan'` shows exactly one changed file, `test/integration/container_spec.sh`, with 3 insertions and 0 deletions.
- `make lint` passes. Run it as its own invocation, not through `make qa`.
- `shellspec --syntax-check test/integration/container_spec.sh` passes.
- `shellspec --dry-run --example '*egress*' test/integration/container_spec.sh` still lists 6 examples. The pattern also matches the unrelated `'cannot flush the firewall from inside the container (security-001 regression)'` example, and it still runs.
- Live-Docker confirmation. Required when Docker is available; otherwise report it as not run. Run `make build` first, then run with the staged HOME:
  - `HOME="$(test/integration/support/stage-home.sh)" AI_SANDBOX_SKIP_EGRESS_NET=1 shellspec --example '*egress*' test/integration/container_spec.sh`. Expect the three allowed-host examples and the two gated disallowed-host examples to be reported as skipped. The `cannot flush` example should still run and pass, and none should fail.
  - Repeat without `AI_SANDBOX_SKIP_EGRESS_NET`. Expect the three allowed-host examples to pass as before.
  - Use `--example`, never `-e`: shellspec reads `-e` as `--env`.

## Assumptions

- Both of the file's existing disallowed-host probes already carry the guard: `'blocks egress to a disallowed host'` and `'blocks egress to registry.npmjs.org when the claude binary is pre-baked (security-002)'`. This matches the state when the plan was written.
- No doc under `docs/` or `README.md` lists which examples honor `AI_SANDBOX_SKIP_EGRESS_NET`, so no doc update is needed.

## References

- `test/integration/github_egress_spec.sh`: an allowed-host probe already gated by the same guard. It is the precedent this task follows.
- Project followup Qp8z (`plan/followups.yaml`): the source item.

## Status

**Implementation outcome:** succeeded

**Date:** 2026-09-30

**Validation summary:**
- ✓ Grep count: 5 occurrences of the skip guard (previously 2, added 3)
- ✓ Git diff: Exactly one changed file with 3 insertions and 0 deletions
- ✓ `make lint`: Passed
- ✓ `shellspec --syntax-check`: Passed
- ✓ `shellspec --dry-run --example '*egress*'`: Lists 6 examples as expected
- ✓ Live-Docker with `AI_SANDBOX_SKIP_EGRESS_NET=1`: 6 examples, 0 failures, 5 skipped (3 allowed-host + 2 disallowed-host), cannot-flush example runs and warns as expected
- ✓ Live-Docker without skip flag: 6 examples, 0 failures, 3 warnings (on cannot-flush and disallowed-host tests), all 3 allowed-host tests passed successfully

**Files modified:**
- `test/integration/container_spec.sh` — Added `Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]` guard to three allowed-host egress probe examples as the first statement in each test block, matching the existing pattern used by disallowed-host probes.

**Decisions made:**
- None; the implementation followed the task requirements exactly as specified.
