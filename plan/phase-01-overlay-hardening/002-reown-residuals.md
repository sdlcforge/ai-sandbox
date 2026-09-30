# Reown Residuals

## Purpose and scope

This task resolves project followup **`83yl`** ("reown counts advisory under hostile names"). To read its full text, call `mcp__flow-mcp__followups_list` with `ids: ["83yl"]`. When you finish, name `83yl` in this document's status/outcome note so the manager can close it.

Scope:

- `_reown_walk()` and `cmd_reown()` in `docker/rootfs/usr/local/bin/sandbox-volumes`, plus that script's `usage()` text.
- The unit spec `test/unit/sandbox_volumes_reown_spec.sh`.
- The `reown` paragraphs of `docs/architecture.md` (section "`sandbox-volumes`: inspecting and syncing overlay state", the `reown` design points) and `README.md` (the `reown` exit-status paragraph).

No standard skill covers this.

Out of scope:

- The other verbs (`list`, `status`, `diff`, `sync`).
- The shared `reown-mount-parents.sh` library.
- The summary-line format.
- The exit-status contract. Its set of non-zero causes is unchanged; only its documentation gets more precise.

## Requirements

The finding lists four residuals plus test notes. Handle them as follows.

### 1. Reducer skip pattern and its comment

- Anchor the awk skip rule so a line counts as a vanished-origin skip only when it **starts** with a known tool prefix **and** ends with the errno text. The rule becomes, in substance, `/^(find|chown): .*: (Stale file handle|Input\/output error)( \(os error [0-9]+\))?$/`. Keep it portable across BWK awk (macOS, where the unit specs run), mawk (the Ubuntu image default) and gawk. Plain ERE alternation in parentheses is portable; do not use gawk-only features.
- Before relying on the prefixes, confirm the real wording. Check that the image's `chown` and `find` emit `chown: ` / `find: ` prefixes when run as `sudo find ... -exec chown -h ...`. The quickest check, if Docker is available, is `docker run --rm ubuntu:latest sh -c 'chown -h 0:0 /nonexistent-a; find /nonexistent-b'` (the image is `FROM ubuntu:latest`). Record what you observed in this document. If the wording differs, widen the prefix set to match; do not drop the anchor.
- Rewrite the reducer comment. It currently claims "a continuation line from a name with an embedded newline is an other error", which is inaccurate. The reducer is line-oriented, so a host filename with embedded newlines can still carry an interior line that looks like a complete `chown: ...: Stale file handle` diagnostic. The comment must say so, and must say that the skipped/other counts and the sample are therefore **advisory** under adversarial filenames. Also state what still holds: the anchor stops a bare continuation fragment from counting as a skip, and fragments of the real diagnostic still count as other errors. Verify each claim you write against the actual rule.
- Make the matching correction in `docs/architecture.md` (the "Vanished origins are skipped, not failures" bullet), including the "counts are advisory under adversarial filenames" note.

### 2. Diagnostics guard after chown (`die "reown: could not read the walk's diagnostics"`)

Keep the guard as a hard failure; do not downgrade it to a warning. This is the option the finding offers as "accept and document", and it leaves the exit contract unchanged. Document its precise consequence where the exit contract is stated:

- By the time the guard fires, the chown walk has already run.
- In the no-path form it exits 1 and the remaining volumes are not walked. The mount-parent pass has already run by then, since it precedes the volume loop.

Add a short code comment at the guard saying the same. Update `usage()`, `README.md`'s `reown` exit-status paragraph and `docs/architecture.md`'s "Exit contract and summary line" bullet together, keeping the three consistent. The existing `--help` unit examples must still pass, so keep the strings they grep for, such as `passwordless sudo being unusable` and `Exit status: 0 when the walk ran`.

### 3. `sudo -n` precondition ordering

Move the `sudo -n true` usability check from its current position (before any argument or path validation) to just before the first sudo use on each path:

- **Scoped form:** after the "no overlay volumes registered" check, `resolve_path` and the metacopy gate, immediately before `_reown_walk`.
- **No-path form:** immediately before `ai_sandbox_reown_mount_parents`, which is the first sudo use there.

A small helper that both paths call is fine. The behavior on an unusable sudo is unchanged otherwise: it exits non-zero with the same message, before any `find` or escalated command. Update the "Owner and privilege" bullet in `docs/architecture.md`, which currently says "`sudo -n true` is checked first". Keep the comment explaining why owner is computed before escalation.

### 4. Printed `$name`/`$target`

The summary line, the `some paths under $target could not be reowned` warning and the `walk of $target exited` warning print `$name`/`$target` unsanitized. Pass them through a filter that replaces C0 control bytes and DEL (`\000`–`\037`, `\177`, which includes newline and ESC) with `?`.

Do **not** apply the full printable-ASCII allowlist used for sample lines. That would mangle legitimate non-ASCII (UTF-8) repo names in the stable summary line. For ordinary paths, the summary line must remain byte-for-byte identical.

### Unit-spec updates (`test/unit/sandbox_volumes_reown_spec.sh`)

- **Embedded-newline example.** Update `'counts a real failure hidden behind an embedded newline as an other error'` for the anchored rule. The unprefixed `sandbox-volumes: forged': Stale file handle` fragment is now an other error, so the expected summary changes from `1 skipped, 2 other` to `0 skipped, 3 other`. Keep its forged-prefix assertion.
- **New examples:**
  - An unprefixed line ending in `: Stale file handle` counts as an other error.
  - A `find: ...: Input/output error (os error 5)` line still counts as a skip. The existing `mixed_stderr` already covers this; keep it passing.
  - A bad `<path>` with `SUDO_USABLE=false` reports the path error, not the sudo error.
  - A non-metacopy volume with `SUDO_USABLE=false` reports the metacopy refusal, not the sudo error.
  - A `<path>` whose name contains an ESC byte yields a summary line with no raw ESC. Create a real directory under the fake registry's container path only if the script needs one to exist; `_normalize_path` does not require existence.
- **`'uses a single PLAYGROUND_VOLUME constant ...'`.** This example currently counts `"playground"` literals across the whole script and breaks on any new comment or message containing that string. Rework it so it still fails on a hard-coded volume-name comparison (for example, `[ "$name" = "playground" ]` or a `case` arm), but tolerates the string in comments and messages. For example, assert exactly one `PLAYGROUND_VOLUME="playground"` definition, and zero quoted-literal comparisons in non-comment lines.
- **`'cuts a long sample line to 300 characters'`.** This example asserts only that the tail is absent. Add a length assertion: the printed sample line is the two-space prefix plus exactly 300 characters.
- **Optional:** add an awk-variant example. Shim `awk` on `PATH` to `mawk` and to `gawk` in turn, and replay a representative mixed stderr. Guard each case with ShellSpec `Skip if` when that implementation is not installed; this macOS host has only BWK awk. If you do not add it, say so in your outcome note as an accepted residual. The image-side awk is still exercised end-to-end by the integration spec.

## Validation

- `make lint` passes.
- `shellspec test/unit/sandbox_volumes_reown_spec.sh` and `shellspec test/unit/reown_mount_parents_spec.sh` pass.
- `make test.unit` passes. Run it separately from lint.
- `grep -n "a continuation line from a" docker/rootfs/usr/local/bin/sandbox-volumes docs/architecture.md` no longer finds the inaccurate claim.
- `grep -n '\^(find|chown): ' docker/rootfs/usr/local/bin/sandbox-volumes` shows the anchored rule. Adjust the pattern if you widened the prefix set.
- In `cmd_reown`, the `sudo -n` check appears after `resolve_path`/`_overlay_is_metacopy` in the scoped branch and before `ai_sandbox_reown_mount_parents` in the no-path branch. Confirm by reading the function.
- `usage()`, `README.md` and `docs/architecture.md` state the same exit contract, including the diagnostics-guard consequence.
- Record the observed `chown`/`find` stderr prefixes (requirement 1) in this document. If Docker is unavailable, state that they are unverified.
- **Recommended, if Docker is available:** run `test/integration/playground_overlay_ownership_spec.sh` once, whole-file, with `make build && HOME="$(test/integration/support/stage-home.sh)" shellspec test/integration/playground_overlay_ownership_spec.sh`. Its cold-remount example is the only check of the anchored rule against real in-image `ESTALE`/`EIO` diagnostics. That example depends on earlier examples in the same file, so a `--example` filter cannot isolate it. The run takes several minutes. Never use `-e`, which ShellSpec 0.28.1 reads as `--env`. If you skip this run, say so in the outcome note.
- The substantive diff touches only `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`, `docs/architecture.md` and `README.md`. This check excludes this task document.

## Assumptions

- Residual 2 is resolved by documenting the guard, not by downgrading it. The finding offers both options, and documenting keeps the exit contract and the `--help` text's list of non-zero causes intact. If the manager prefers the downgrade (warn, print counts as `?`, return 0), the exit contract text in all three places must change too.
- Residual 4 uses a C0/DEL filter rather than the printable-ASCII allowlist, so legitimate UTF-8 path names stay readable in the summary line. Raw 8-bit C1 bytes in a path are not filtered. The finding marks this residual optional and calls the escape-byte route through a resolved symlink the only realistic one; ESC is C0.
- Task 001 also edits `docs/architecture.md`, but a different section (the `~/playground` mount ladder). Keep your edits to the `reown` design-point bullets to avoid merge overlap.

## References

- `docker/rootfs/usr/local/bin/sandbox-volumes`: `usage()`, `_reown_walk()` (reducer, counts parsing, diagnostics guard, summary and warnings) and `cmd_reown()` (owner computation, sudo check, scoped and no-path branches).
- `docker/rootfs/usr/local/libexec/ai-sandbox/reown-mount-parents.sh`: `ai_sandbox_reown_mount_parents`, the first sudo use in the no-path form.
- `test/unit/sandbox_volumes_reown_spec.sh`: the `find`/`sudo`/`findmnt` mocks, `SUDO_USABLE`, `NONMETACOPY_CP`.
- `docs/architecture.md` `reown` design points ("Owner and privilege", "Vanished origins are skipped, not failures", "Exit contract and summary line").
- `README.md` "`reown [--owner-only] [<path>]`" section and its exit-status paragraph.

## Checkpoint hints

- After the reducer anchor, its comment and the spec updates that it drives.
- After the `sudo -n` reordering and its new examples.
- After the name/target sanitizing and its example.
- After the `usage()`/`README.md`/`docs/architecture.md` wording.

## Status

- Outcome: succeeded (2026-09-30). Resolves project followup `83yl`; the manager can close it.
- Observed stderr prefixes (requirement 1), via `docker run --rm ubuntu:latest`: `chown: cannot access '/nonexistent-a': No such file or directory` and `find: '/nonexistent-b': No such file or directory`. Both prefixes (`chown: `, `find: `) confirmed, so the prefix set was not widened. The anchored awk rule was also replayed under the image's mawk 1.3.4 (2 skips, 2 other on a mixed sample) and runs under BWK awk in the unit specs.
- Integration spec `test/integration/playground_overlay_ownership_spec.sh` NOT run (Docker reserved for another task; shared staged-HOME path). Deferred to the manager: its cold-remount example is the only check of the anchored rule against real in-image ESTALE/EIO diagnostics.
- Residual 2: guard kept as a hard failure and documented in `usage()`, README and architecture.md. Residual 3: `_require_sudo` helper called just before `_reown_walk` (scoped) and before `ai_sandbox_reown_mount_parents` (no-path). Residual 4: `_strip_ctl` (C0/DEL to `?`) applied to name/target in the summary and warnings.
- Optional awk-variant (mawk/gawk shim) unit example was not added: accepted residual; the image-side awk is exercised by the integration spec.
- Files: `docker/rootfs/usr/local/bin/sandbox-volumes`, `test/unit/sandbox_volumes_reown_spec.sh`, `docs/architecture.md`, `README.md`.
