# Classify And Sanitize Reown Stderr In One Bounded Pass

## Purpose and scope

Fixes findings dkna, UvoJ and cRXO from this plan's `plan/findings.yaml`. The work targets the plan branch `plan/static-playground-uid-fix` and lands through the ordinary per-task loop. Scope is `_reown_walk` in `docker/rootfs/usr/local/bin/sandbox-volumes` and `test/unit/sandbox_volumes_reown_spec.sh`.

## Requirements

1. A stderr line counts as a vanished-origin skip only when its trailing message is exactly `Stale file handle` or `Input/output error`, optionally followed by ` (os error N)`, at end of line (e.g. ERE `: (Stale file handle|Input/output error)( \(os error [0-9]+\))?$`). Every other non-empty line, including continuation lines from names with embedded newlines, counts as an other error.
2. Classification runs in the C locale and handles arbitrary bytes, including invalid UTF-8, as text: no "Binary file matches", no silently dropped lines.
3. Each echoed sample line is sanitized with an allowlist: every byte outside printable ASCII becomes `?` (or is removed), including C0, DEL, raw 0x80-0xFF and UTF-8 C1 sequences. It is cut to at most 300 chars before sanitizing. Each line is printed on its own with a fixed prefix, so a filename cannot produce a line that begins `sandbox-volumes:`. The cap of 5 lines plus the "... and N more" line stays.
4. No stderr capture survives an interrupted run. Preferred: stream find's stderr through a single-pass reducer (for example `LC_ALL=C awk` that counts skipped/other and keeps the first 5 other lines), with no temp file and O(1) storage, taking find's status from PIPESTATUS. If a temp file is kept, a trap removes it on RETURN, INT and TERM, and the trap is cleared after use so it does not leak into the caller.
5. The summary line format and the existing exit-0 behaviour for per-entry failures are unchanged. The existing 22 examples in `test/unit/sandbox_volumes_reown_spec.sh` still pass, with assertions updated only where the sample-line prefix changes.

## Validation

1. New unit example: stubbed find stderr containing `chown: changing ownership of 'Input/output error/x': Permission denied` counts as 1 other error and 0 skipped, and appears in the sample.
2. New unit example: a name with an embedded newline (`x': Stale file handle` newline `y': Permission denied` style) never lowers the other-error count below the number of real non-tolerated failures, and no output line starts with `sandbox-volumes:` apart from the tool's own summary and warn lines.
3. New unit example: sample input containing 0xC2 0x9B, raw 0x9B and ESC produces output with no bytes outside printable ASCII plus newline (check with `LC_ALL=C grep -c '[^[:print:]]'` == 0 per line).
4. New unit example: invalid-UTF-8 bytes in a stderr line are still counted, and there is no "Binary file" text in the output.
5. If a temp file is kept: a unit example checks no `$TMPDIR` file remains after the walk, and the trap is cleared. If streaming: grep shows `_reown_walk` no longer calls mktemp.
6. `make lint` and `make test.unit` pass as separate invocations.

## References

- dkna: finding in this plan's `plan/findings.yaml` (errno match unanchored).
- UvoJ: finding in this plan's `plan/findings.yaml` (C1/newline bytes in the error sample).
- cRXO: finding in this plan's `plan/findings.yaml` (temp file leak and unbounded capture).
- `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`

## Status

Outcome: succeeded (2026-09-29). `_reown_walk` now streams find stderr through a single `LC_ALL=C awk` reducer (exact trailing-errno skip match, first 5 other lines cut to 300 bytes and allowlisted to printable ASCII, fixed two-space prefix); no temp file, find status from PIPESTATUS. Added 7 examples (29 total in the spec). Validation: reown spec 29/0 on bash 5.3 and /bin/bash 3.2; `make lint` pass; `make test.unit` 1175 examples, 0 failures.

Files: `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`.
