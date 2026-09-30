# Overlay Unmount Confirmation

## Purpose and scope

This task resolves project followups **`SxLC`** ("Unmount confirmation FSTYPE check imprecise") and **`P8SK`** ("Dead MOUNTED guard; exact chown count in spec"). To read their full text, call `mcp__flow-mcp__followups_list` with `ids: ["SxLC", "P8SK"]`. When you finish, name both ids in this document's status/outcome note so the manager can close them.

The work covers the metacopy-verification arm of `docker/rootfs/etc/cont-init.d/06-overlay-playground` (currently about lines 90–104), its unit spec `test/unit/overlay_playground_metacopy_spec.sh`, and the two `docs/architecture.md` paragraphs that describe this check. No standard skill covers this; it is a focused shell change plus spec updates.

Out of scope: every other arm of the mount ladder, the `.metacopy-used` marker protocol, the registry row, and the `RW_PARENT` hardening logic. Only a comment is added about the hardening.

## Requirements

### Post-umount confirmation (SxLC)

Today, after the script unmounts its own overlay (the "accepted metacopy=on but findmnt does not report it" arm), it treats the target as unmounted whenever the topmost `findmnt -n -o FSTYPE --target "${TARGET}"` row is not the string `overlay`. Replace this with a fail-closed confirmation. The overlay counts as confirmed gone only when **all** of these hold:

1. `umount "${TARGET}"` exited 0. Stop discarding its status with `|| true` for the purposes of this decision. It still must never abort the script, because `set -u` is on but `set -e` is not.
2. `findmnt --target "${TARGET}"` produced a non-empty topmost row. Empty output, or a `findmnt` failure, means the state cannot be confirmed and is treated as still mounted. That closes SxLC case (a).
3. That topmost row is **not this script's overlay**. Identify this script's overlay by its options: fstype `overlay` **and** an `upperdir=${UPPER}` token (match `*,upperdir=${UPPER},*` against `",${opts},"`). The FSTYPE string alone is not enough. Because of this rule, a `:ro` base bind that is itself overlayfs-backed (for example, a Linux host whose home is on overlayfs) no longer blocks the plain fallback after a successful unmount. That closes SxLC case (b).
   - You may use one `findmnt -n --raw -o FSTYPE,OPTIONS --target ... | tail -n1` query, mirroring `sandbox-volumes`' `_overlay_is_metacopy()`, or two queries. Either way, read only the topmost row (`tail -n1`), for the stacked-mount reason documented in the script.

When the overlay is not confirmed gone, keep today's behavior:

- Warn on stderr. Keep the existing `could not unmount the playground overlay at ${TARGET}; leaving it as is` text for the umount-failed and still-ours cases. Use a distinguishable wording (still containing `could not`) for the "could not confirm" empty-`findmnt` case.
- `exit 0`.
- Do not remove the marker, and do not attempt the plain mount.

Add a short comment on that early-exit arm. It must say that this arm exits before the registry row and the `RW_PARENT` hardening, and that this degraded state is accepted:

- the compose `:ro` view stands;
- `/var/lib/ai-sandbox-rw` is already created `root:root 0700` in `docker/Dockerfile.base`, so the runtime hardening is defense in depth;
- a marker this run wrote is left in place, which fails closed.

Also update the ladder's header comment ("Unmount discipline" paragraph, about lines 60–66), which currently says TARGET "must no longer report an overlay filesystem".

### Dead guard (P8SK part 1)

Remove the always-true `if [ "${MOUNTED}" = "1" ]` wrapper around the umount. It sits inside the arm that set `MOUNTED=1`. Keep `MOUNTED=0` after the umount and keep the "at most once, never after a rejected mount" invariant. The arm's structure is what enforces that invariant, so say so in the adjacent comment. (The alternative the finding offers, commenting the guard as defensive, is acceptable only if removal would make the umount-status capture awkward. Prefer removal.)

### Unit spec (P8SK part 2, plus coverage for the new check)

In `test/unit/overlay_playground_metacopy_spec.sh`:

- **Replace the exact chown count.** In the happy-path example (`'mounts once with metacopy=on, verifies it, records the marker and never chowns'`), replace `The variable chown_call_count should eq 2` with an assertion that every logged `chown` call targets only expected non-walk paths: `${UPPER}`/`${TARGET}` (the host-user chown) and `RW_PARENT` (the `root:root` chown). Derive these paths from the spec's exported env vars. Keep the recursive-count-0 and find-count-0 assertions.
- **Make the `findmnt` mock able to answer differently after the umount.** For example, the `umount` mock can touch a state file, and `findmnt` can then return a post-umount output variable. That lets examples model the real sequence of our overlay on top, then after the umount either the base bind or still ours. The post-umount "still ours" output must carry `upperdir=${AI_SANDBOX_PLAYGROUND_OVERLAY_DIR}/upper` so it matches the script's real `UPPER`. If you switch the script to a combined `FSTYPE,OPTIONS` query, update the mock's `*FSTYPE*` dispatch to match.
- **Keep every existing example passing with unchanged intent.** Adjust mock inputs where the new rule needs them (for example, examples that simulate a failed unmount).
- **Add examples** for at least these cases:
  1. The umount succeeds and the post-umount topmost row is an `overlay` without our `upperdir` (the overlayfs-backed base bind). Expect the plain retry to run (2 mount calls), `playground overlay mounted`, and the marker removed.
  2. The umount succeeds but `findmnt` prints nothing after it. Expect no plain retry (1 mount call), exit 0, a `could not` warning, and the marker kept.
  3. The umount succeeds and the post-umount topmost row is still our overlay (with `upperdir=${UPPER}`). Expect the retry blocked.
  4. The umount fails (`UMOUNT_EXIT=1`) while `findmnt` shows a non-overlay row. Expect the retry blocked: a failed umount alone now fails closed.

### Design doc

In `docs/architecture.md`, section "`~/playground` is copy-on-write when `--static-playground` is set":

- **Mount ladder list, item 2** ("confirms the target no longer reports an `overlay` fstype"). Update it to describe the new confirmation: umount status, non-empty topmost row, and not our `upperdir`.
- **"Stacked mount at `~/playground`" paragraph** ("the options check and the post-umount fstype check alike"). Update it to match.

Keep the edits to those sentences.

## Validation

- `make lint` passes: shellcheck across `docker/` and `test/`, so it covers both files.
- `shellspec test/unit/overlay_playground_metacopy_spec.sh` passes, including the new examples.
- `make test.unit` passes. Run it separately from lint; `make qa` is not a reliable gate.
- `grep -n 'if \[ "${MOUNTED}" = "1" \]' docker/rootfs/etc/cont-init.d/06-overlay-playground` returns nothing.
- `grep -n 'should eq 2' test/unit/overlay_playground_metacopy_spec.sh` no longer matches the chown count. The `mount_call_count ... eq 2` assertions elsewhere are unrelated and stay.
- `grep -n 'upperdir=' docker/rootfs/etc/cont-init.d/06-overlay-playground` shows the new post-umount comparison.
- Manual read-through: on every path where the overlay is not confirmed gone, the script exits 0 before `rm -f "${MARKER}"` and before the plain `mount`. The umount still runs only inside the arm that set `MOUNTED=1`.
- The substantive diff touches only `docker/rootfs/etc/cont-init.d/06-overlay-playground`, `test/unit/overlay_playground_metacopy_spec.sh` and `docs/architecture.md`. This check excludes this task document.
- No integration run is required. `test/integration/static_playground_spec.sh` and `test/integration/playground_overlay_ownership_spec.sh` exercise only the happy path (metacopy confirmed), which this task does not change. If Docker is available and you want an end-to-end smoke test, run a targeted example such as `shellspec test/integration/playground_overlay_ownership_spec.sh --example '*metacopy=on*'` after `make build`. Never use `-e`, which ShellSpec 0.28.1 reads as `--env`.

## Assumptions

- Treating a non-zero `umount` exit as "not unmounted" is an intended tightening. It backstops the `upperdir` comparison in case the kernel ever renders the upper path differently from `${UPPER}`. It fails closed: the read-only host view stays, and the script exits 0.
- `findmnt` renders `upperdir=` with the same absolute path the script passed, because `${UPPER}` under `/var/lib/ai-sandbox-overlay/playground` has no special characters. If you find otherwise (for example, `--raw` escaping), compare against a `readlink -f`-resolved `${UPPER}` as well and note it here.

## References

- `docker/rootfs/etc/cont-init.d/06-overlay-playground`: the ladder, the `MARKER`/`MOUNTED`/`METACOPY_OK` flow, and the header comment on unmount discipline.
- `docker/rootfs/usr/local/bin/sandbox-volumes` `_overlay_is_metacopy()`: the existing topmost-row `FSTYPE,OPTIONS` pattern to mirror.
- `docker/rootfs/etc/cont-init.d/02-overlay-config`: the sibling ladder, for comparison only. Do not change it.
- `docker/Dockerfile.base` (around line 215): the image-baked `root:root 0700` `/var/lib/ai-sandbox-rw`.
- `docs/architecture.md` "Mount ladder and the `.metacopy-used` marker" and "Stacked mount at `~/playground`".

## Checkpoint hints

- After the script change and its comments.
- After the unit-spec mock and example updates pass.
- After the `docs/architecture.md` edits.

## Status

- Outcome: succeeded (2026-09-30). Resolves followups `SxLC` and `P8SK`; the manager can close both.
- Validation: `make lint` passed; `shellspec test/unit/overlay_playground_metacopy_spec.sh` 17 examples, 0 failures; `make test.unit` 1195 examples, 0 failures; both greps behave as required; no integration run.
- Changed: `docker/rootfs/etc/cont-init.d/06-overlay-playground`, `test/unit/overlay_playground_metacopy_spec.sh`, `docs/architecture.md`.
- Decisions: single combined `findmnt -n --raw -o FSTYPE,OPTIONS ... | tail -n1` query; `MOUNTED=0` kept with an inline `shellcheck disable=SC2034` since nothing reads it afterwards; the mock's post-umount answer is selected by the FSTYPE query (only issued post-umount), no state file needed. The `upperdir=` assumption held (no path escaping in the unit mock; not verified against real `findmnt --raw`).
