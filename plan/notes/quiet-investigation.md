# Quiet Investigation

## Purpose and scope

Records what the planning investigation found about followups ma7T (`--quiet` leaks docker-check output to stdout) and vDYY (`QUIET` is always 1), and how the two relate. Tasks in `phase-01-quiet-wiring` cite this note. All line numbers are for the plan-branch base commit `2997f6a`.

## How QUIET is wired today

- `src/utils.sh:4` runs `export QUIET=1` when the file is sourced. `src/index.sh` sources `utils.sh` before it calls `parse_options`.
- `src/options.sh`'s `parse_options()` sets `QUIET=1` for `--quiet`/`-q` in Phase 1 (line 365) and Phase 3 (line 665). Its "Phase 5: QUIET default" block (lines 948-957) only runs when `QUIET` is empty. The help early-return (lines 399-402) uses the same guard. Phase 5 sets `QUIET=0` for `CMD=detail` when neither `--json` nor `--test-check` is given, and `QUIET=1` for everything else. The header comment (line 101) and `CLAUDE.md` ("`status` defaults to verbose (`QUIET=0`)") describe the same design.
- `QUIET` is never empty by the time Phase 5 runs, because the source-time `export QUIET=1` already set it. Phase 5 therefore never fires. Every command ends up with `QUIET=1`, and the detail branch is dead code. This confirms **vDYY**.
- The unit tests do not catch this. Each Phase-5 example (`test/unit/ai_sandbox_spec.sh` around lines 3344, 3669-3783) clears the variable with `QUIET=` before it calls `parse_options`, so the tests never see the source-time value.

I confirmed this by sourcing `src/index.sh` with `__SOURCED__=1`, stubbing `instance_exists`, and calling `parse_options` and then `check_docker`:

| argv | CMD | QUIET | `check_docker` stdout |
|---|---|---|---|
| `--quiet foo user-exec true` | user-exec | 1 | empty |
| `foo user-exec true` | user-exec | 1 | empty |
| `foo detail` | detail | **1** (intended 0) | n/a (detail skips the check) |
| `--quiet foo detail` | detail | 1 | n/a |
| `foo stop` | stop | 1 | empty |
| `foo detail --json` | detail | 1 | n/a |

## ma7T: the check_docker leak does not reproduce

- `check_docker()` (`src/utils.sh:41-53`) prints its "Checking docker is running... confirmed." line only through `qecho`. `qecho` (`src/utils.sh:6-8`) prints only when `QUIET` equals 0. Under `--quiet`, `QUIET` is always 1, both today and after the vDYY fix. So this call site cannot print under `--quiet`.
- The leak was real until commit `6a5163d` (2026-07-10, "fix: correct inverted QUIET check in qecho ..."). That commit changed `qecho`'s test from `-ne 0` to `-eq 0` and said it resolved followup **Trit**. ma7T's own text says it is Trit "removed and re-filed". The symptom list it restored (container_spec.sh sandbox-volumes status, Bun, User UID, and so on) matches Trit's July description. It does not match anything reproducible against the current source.
- Several spec comments still describe the old leak and work around it with `should include` or glob matches instead of exact-match assertions. They are stale:
  - `test/integration/web_search_spec.sh` around line 62
  - `test/integration/lan_access_spec.sh` around line 64
  - `test/integration/docker_proxy_teardown_spec.sh` around line 133
  - `test/integration/docker_proxy_start_drift_spec.sh` around line 107 (this one says "tool-cache/preflight noise", which is not the check_docker line)

**Relationship verdict (the investigation the request asked for).** The check_docker path fits neither (a) nor (b) as posed:

- **Not (a).** vDYY cannot cause a `--quiet` leak. Its only effect is to make `QUIET` *more* often 1, and `--quiet` sets `QUIET=1` explicitly anyway. Fixing vDYY changes `QUIET` only for `detail`, and `detail` skips `check_docker` entirely (`src/index.sh:115`).
- **Not (b) at this site.** `check_docker` is correctly gated. The leak it describes was already fixed by `6a5163d`.
- **A real (b)-class site exists elsewhere.** `do_clean_images()` (`src/utils.sh:1556`) still uses the pre-`6a5163d` inverted test `[ "${QUIET}" -ne 0 ]`. It therefore prints `deleted images:` and the image list to stdout *under* quiet, which today means every `clean`, and stays silent when verbose. `6a5163d` missed it. It needs its own fix no matter what happens to vDYY.

**Consequence for decomposition.** ma7T and vDYY are independent in cause. They still touch the same code (`QUIET` readers in `src/utils.sh`) and the same test and comment surface, so they sit in one phase as two tightly coupled, sequential tasks. vDYY lands first so that ma7T's end-to-end stdout audit runs against the final wiring.

## Blast radius of fixing vDYY

After the fix, only `detail` without `--json`/`--test-check` changes, from `QUIET=1` to `QUIET=0`. On the detail path, these `qecho` sites are **not** reachable:

- `check_docker` (skipped for detail)
- `download_tool`/`resolve_and_download_tools`, `ensure_image`, `cleanup_stale_container`, `wait_for_container_ready`, `fix_ssh` (not detail arms)
- `resolve_github_cidrs` (detail excluded, `src/index.sh:796`)
- mirror-mode credential intake and teardown (start/enter/create/up/fix-ssh and delete/clean only)

`src/status.sh` and `src/profiles.sh` contain no `qecho` at all. The practical output change today is therefore nil or near-nil. The fix makes the code match its documented contract rather than changing what users see. The implementing task must still check this empirically.

Other things to watch when making the change:

- **Numeric `QUIET` readers break on an empty value.** `qecho` uses `[ ${QUIET} -eq 0 ]`, `download_tool` uses `[ ${QUIET} -eq 0 ]`, and `do_clean_images` uses `[ "${QUIET}" -ne 0 ]`. Each one errors or misbehaves if `QUIET` is empty or unset before `parse_options` runs, for example in unit tests that call a function directly.
- **The new default must not come from the caller's environment.** `QUIET` is a generic name. An exported `QUIET=0` or `QUIET=yes` in the user's shell must not change ai-sandbox's behavior. The current source-time assignment prevents that, and the fix must keep preventing it.
- **One unit test uses `QUIET` as a sentinel.** The example "does not consume -q/-y after a forwarding verb" (`test/unit/ai_sandbox_spec.sh` around line 3531) sets `QUIET=0` before calling `parse_options` and asserts `QUIET` is still 0 afterwards. That only works if `parse_options` does not reset `QUIET`. A design that resets `QUIET` inside `parse_options` must rework this test so it still proves `-q` is not consumed.
- **Several comments rest on "QUIET=1 is src/utils.sh's unconditional default".** They are `src/claude-credentials.sh` around lines 551 and 796, and `test/unit/ai_sandbox_spec.sh` around lines 7204, 7644, 7994, 6411, 6429, 6438, 6513, and 6646. `test/integration/docker_proxy_dropped_profile_spec.sh` around line 67 does too. Most of them stay true in effect, because non-detail verbs still default to `QUIET=1`, but the wording needs correcting.

## Other stdout emitters audited

A grep for plain `echo`/`printf` in `src/` found only three kinds of site:

- captured return-value printers, such as `$(...)` helpers
- the interactive `xquartz.sh` flow
- the `plugin-conflicts.sh` error block, which is must-always-show error output and is left alone

`do_clean_images` is the only informational-output site gated the wrong way round. I did not run a live, end-to-end `start --quiet` stdout capture during planning, because that needs building an image and creating a container. That capture is a task requirement.
