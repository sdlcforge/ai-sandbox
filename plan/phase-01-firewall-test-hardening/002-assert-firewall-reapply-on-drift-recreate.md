# Assert Firewall Re-Apply On Drift Recreate

## Purpose and scope

Extend `test/integration/drift_consent_regression_spec.sh` to check that the firewall is re-applied after a confirmed config-drift recreate of a **running** instance via a plain `start`. Today those examples only check that the container ID changed. This is a test-only edit to that one file. No standard skill applies; follow the implement-task procedure.

This task resolves project followup **Ssa5**. Close it when the task lands.

Why this matters: when drift is confirmed on a running instance, `src/index.sh`'s start/enter arm calls `reset_firewall_handshake()` and then `docker compose up -d`. The reset is gated by `should_reset_firewall_handshake()` and clears the `applied` marker on the persistent `firewall-handshake` volume. Compose then implicitly recreates `ai-sandbox`, which gets a fresh network namespace with no rules, and restarts the dependent `firewall-init` sidecar. Before this task, no spec checked that the sidecar actually re-applied the rules into the recreated namespace.

## Requirements

1. **Shared helpers.** Add two helpers to the top-level "Shared helpers" section, next to `dc_container_id()`/`dc_container_status()`. Use the file's `dc_` prefix. Each gets a short header comment in the file's existing style.
   - `dc_firewall_marker_is_current CONTAINER` returns 0 only in this case:
     - the sidecar's marker `/var/lib/ai-sandbox-firewall/applied` exists inside CONTAINER as a regular file and is not a symlink, and
     - its mtime is at or after CONTAINER's current `.State.StartedAt`.

     Otherwise it returns 1, including when StartedAt is empty or unreadable. Mirror `_boot_complete_marker_is_current()` in `src/utils.sh`:
     - Read StartedAt on the host with `docker inspect -f '{{.State.StartedAt}}'`.
     - Make one `docker exec -u root CONTAINER sh -c '...' sh <marker> <started_at>` call. It uses `root` because the marker directory is root-owned mode 700.
     - Inside that script, use `test -f "$1" && [ ! -L "$1" ]`, `stat -c %Y "$1"`, and `date -d "$2" +%s`.
     - Pass the values as positional arguments, never interpolated into the script string.
     - Add `# shellcheck disable=SC2016` with an inline reason comment, as `src/utils.sh` does.
     - Integration specs do not source `bin/ai-sandbox.sh`, so reimplement this in the spec rather than calling the `src/` function.
   - `dc_egress_probe CONTAINER URL` runs `docker exec CONTAINER curl -sS --max-time 5 -o /dev/null -w '%{http_code}' URL`. This is the same curl shape the other egress specs use, and it returns curl's own status.
2. **New examples.** Add examples in each of the four running-instance `Describe 'confirmed (default non-TTY auto-confirm)'` blocks, after the existing `It 'recreates the container (drift applied)'`. Locate the blocks by Describe and helper names, because line numbers may drift:
   - `ra` group, `'ANTHROPIC_API_KEY set to a dummy value ...'`, whose confirm hook is `ra_akey_confirm`
   - `ra` group, `'a plugin dot-dir auto-mount ...'`, whose confirm hook is `ra_plugin_confirm`
   - `ra` group, `'a ~/.config/ai-sandbox/volume-maps edit'`, whose confirm hook is `ra_vm_*`
   - `rn` group, `'against a RUNNING instance'`, whose confirm hook is `rn_confirm`

   Each block gets two new examples:
   - `It 're-applied the firewall for the recreated container (fresh sidecar marker)'`. Always on, with no network dependency. `When call dc_firewall_marker_is_current "${<group>_container_name}"`, then `The status should be success`.
   - `It 'firewall enforces default-deny egress after the recreate'`. Its first statement must be the standard guard: `Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]`. Then `When call dc_egress_probe "${<group>_container_name}" https://example.org` and `The status should not be success`. **Use `example.org`, not `example.com`.** The `rn` group's drift adds `example.com` to `network.allow` (`dc_na_write_profile_v2`), so `example.com` is reachable there by design. `example.org` is this suite's established "not allow-listed" host (`network_allow_spec.sh`), and using it in all four blocks keeps them uniform.
3. **`rn` only: drifted ruleset in force.** In the `rn` confirmed block, also add a third example: `It 'firewall allows the drifted network.allow entry (example.com now reachable)'`. It uses the same `AI_SANDBOX_SKIP_EGRESS_NET` guard, then `When call dc_egress_probe "${rn_container_name}" https://example.com`, with `The output should include '200'` and `The status should be success`. This is the direct evidence that the firewall was re-applied *with the drifted configuration*, not merely re-applied.
4. **Leave everything else alone.** Do not change existing examples, hooks, helper names, or the header comment's requirement narrative. You may add one short paragraph to the header comment naming the new firewall re-apply coverage and the followup it closes. Do not touch the declined branches, the stopped-instance `sa`/`sn` groups (they are out of scope), or the SSH-dead `sd` group. Keep to the file's naming rule: every new top-level function uses the `dc_` prefix, because ShellSpec's whole-file evaluation pass would otherwise let same-named functions clobber each other.

## Validation

- `git diff --stat -- . ':!plan'` shows exactly one changed file, `test/integration/drift_consent_regression_spec.sh`, with insertions only.
- `grep -c "dc_firewall_marker_is_current" test/integration/drift_consent_regression_spec.sh` is at least 5: the definition plus 4 calls.
- `grep -c "dc_egress_probe" test/integration/drift_consent_regression_spec.sh` is at least 6: the definition plus 4 deny probes plus 1 `rn` allow probe.
- `grep -n "dc_egress_probe .*https://example.com" test/integration/drift_consent_regression_spec.sh` matches only inside the `rn` confirmed block.
- `make lint` passes. Run it as its own invocation, not through `make qa`.
- `shellspec --syntax-check test/integration/drift_consent_regression_spec.sh` passes.
- `shellspec --dry-run --example '*firewall*' test/integration/drift_consent_regression_spec.sh` lists exactly 9 examples, all new: 4 marker checks, 4 deny probes, and 1 `rn` allow probe. Before the change it lists 0. `--example` matches against the full description, parent Describe names included, and this file's top-level Describe contains "consent" and "regression". So a pattern like `'*egress*'` matches all 57 existing examples. That is why every new example title must contain the word "firewall", which no existing Describe or example title in this file contains.
- **Live-Docker run (required for acceptance).** These are real-Docker assertions and cannot be validated without a daemon. If Docker is unavailable, report `partial` with this step outstanding rather than `complete`.
  - Run `make build`, then run the whole file under the staged HOME: `HOME="$(test/integration/support/stage-home.sh)" shellspec test/integration/drift_consent_regression_spec.sh`. The file mutates HOME-resident state (`installed_plugins.json`, `volume-maps`), so never run it against the real HOME. A whole-file run is preferred because each confirmed branch runs after its declined sibling, and the `rn`/`sn` groups share a profile file.
  - Expect every existing example and every new example to pass. Record the measured runtime in the Status section.
  - Then rerun with `AI_SANDBOX_SKIP_EGRESS_NET=1` and confirm the 5 probe examples are reported as skipped while the 4 marker examples still pass. A narrower `--example '*firewall*'` run is enough for this second pass. Use `--example`, never `-e`: shellspec reads `-e` as `--env`.
- Recommended negative control (manual, not persisted). Against a running throwaway instance, back-date the marker with `docker exec -u root <ctr> touch -d '2000-01-01' /var/lib/ai-sandbox-firewall/applied`. Then check that `dc_firewall_marker_is_current` logic rejects it, either by sourcing the helper in a subshell or by running its `sh -c` body by hand. This proves the freshness check can fail. Record the result in the Status section.

## Assumptions

- A confirmed recreate's `start --quiet` returns only after `wait_for_container_ready()` in `src/utils.sh` observes this boot's `boot-complete` marker, and 03-init-firewall must accept the sidecar's `applied` marker before that. So the `applied` marker is already present when the new examples run, and no extra polling is needed.
- The sidecar writes `applied` (via `mktemp` + rename in `docker/init-firewall-sidecar.sh`) only after `ai-sandbox` has started and 03-init-firewall has written `expected-token`. Its mtime is therefore always at or after the recreated container's `StartedAt`, and both are read from the same Docker VM clock.
- `curl` is on the image's default PATH for the container's default user. `container_spec.sh`'s probes already rely on this.
- If the new marker example fails, that may be a real product bug rather than a test bug: for example, `should_reset_firewall_handshake()` mispredicting, or the sidecar not being re-run on an implicit recreate. Do not weaken the assertion to make it pass. Report the failure with the container's `docker logs` and the sidecar's exit code, then halt.

## References

- `src/index.sh`: the start/enter arm, from `container_config_drifted` through `start_compose_up`. It gives the reset-before-`up -d` ordering this test exercises.
- `src/utils.sh`: `should_reset_firewall_handshake()`, `reset_firewall_handshake()`, and `_boot_complete_marker_is_current()`, which the freshness helper mirrors.
- `test/integration/container_spec.sh`, `Describe 'Firewall rules'`: the marker path and the precedent for the gated default-deny probe.
- `test/integration/network_allow_spec.sh`: the precedent for the `example.com` allowed and `example.org` blocked pair.
- `test/integration/firewall_handshake_idempotent_start_spec.sh`: a related sidecar-lifecycle spec covering the no-drift path.
- Project followup Ssa5 (`plan/followups.yaml`): the source item.

## Status

- Outcome: succeeded (2026-09-30). Only `test/integration/drift_consent_regression_spec.sh` changed (insertions only): helpers `dc_firewall_marker_is_current`/`dc_egress_probe`, 2 examples in each of 4 running-instance confirmed blocks, plus the `rn` allow probe, plus a header paragraph.
- Validation: diff-stat, grep counts (6/7), example.com grep (rn block only), `make lint`, `--syntax-check`, and `--dry-run --example '*firewall*'` (9 examples) all pass. Live whole-file run under staged HOME: 66 examples, 0 failures, runtime ~229s. `AI_SANDBOX_SKIP_EGRESS_NET=1 --example '*firewall*'`: 5 probe examples skipped, 4 marker examples pass.
- Decision: deny-probe examples also assert `The output should eq '000'` and `The stderr should be present`, since ShellSpec otherwise warns on unchecked curl output (exit 101).
- Negative control (back-dated marker): not run; the test containers are deleted by the spec's AfterAll.
