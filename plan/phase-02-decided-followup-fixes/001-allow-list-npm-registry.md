# Allow-List Npm Registry

## Purpose and scope

This task fixes followup **AK1Z**. When the claude binary is missing at container start, `docker/rootfs/etc/cont-init.d/05-install-claude` falls back to `bun install -g @anthropic-ai/claude-code`. Under the default-deny egress firewall the registry host is not allow-listed, so that fallback now fails silently (it is caught and logged as a warning). The decision (2026-09-23, final) is to allow-list the registry, not just document the failure. Add `registry.npmjs.org`, and bun's own registry host if it turns out to be different, to the default egress allow-list, after verifying which hosts the install actually contacts.

In scope:

- `docker/init-firewall.sh`: a new unconditional entry.
- `test/integration/container_spec.sh`: reachability coverage.
- The user-facing wording of the default allow-list in `README.md` ("Network access" intro paragraph only) and in `docs/ai-sandbox-profiles-spec.md`. Two places in the spec: the `network.allow` table row's "Extends the default (GitHub + Anthropic)" phrase, and the `web-search` "Absence" paragraph's list.
- `docs/architecture.md`: the "Rule shape" paragraph in the egress-firewall section.

Out of scope:

- `05-install-claude`'s own logic.
- Any CIDR validation (RbKz is doc-only and belongs to task 004).
- The README "Security caveat" subsection. Task 004 owns it.

## Requirements

1. **Verify the hosts empirically first.** Inside a container on the current image, with egress unrestricted (for example, a scratch `docker run` with no firewall, or the `web-search` capability), run the real fallback command as the host user: `bun install -g @anthropic-ai/claude-code`, with a clean bun cache and `HOME` set as `05-install-claude` sets it. Record every distinct hostname it contacts. Use a method that observes actual connections, such as `strace -f -e trace=connect`, a DNS query log, or bun's verbose output, and do not rely only on documentation. Specifically check:
   - whether bun resolves the registry from any `bunfig.toml` or `.npmrc` in the image or the mirrored home (reading a config file must not add a host to the list);
   - whether the package's install pulls platform-specific optional dependencies or runs a postinstall step that downloads from a different host.

   Record the findings in the task doc's Status section.
2. **Allow-list exactly the verified hosts.** Add an unconditional block to `docker/init-firewall.sh`, placed alongside section 2.5 (`proxy.golang.org`), that follows the same pattern for each verified host:
   - per-boot `getent ahostsv4 <host>`, then `awk '{print $1}' | sort -u`, then one `iptables -A OUTPUT -p tcp -d <ip> --dport 443 -j ACCEPT || true` per IP;
   - a warn-and-continue `echo` when the host does not resolve;
   - `|| true` guards consistent with that file's `set -euo pipefail` hazards.

   Do **not** hardcode a CDN CIDR, such as Cloudflare's. Those ranges are broad, shared-service ranges, which is exactly the CIDR-breadth risk the `proxy.golang.org` comment rejects. The block's header comment should explain:
   - the consumer (`05-install-claude`'s runtime fallback);
   - why the entry is unconditional;
   - why hosts are resolved per boot rather than listed as a CIDR;
   - the one-shot resolution caveat, so a CDN IP rotation after boot is not covered.

   If verification shows an additional host beyond the registry (for example, a binary-download host), allow-list it only if the fallback cannot succeed without it. Name it and give that justification in the comment.
3. **Test.** Add an example to `test/integration/container_spec.sh`, modeled on `still allows egress to proxy.golang.org`, that asserts an HTTPS request from inside the running container to `https://registry.npmjs.org/` succeeds. Add one example per additional verified host. Where practical, also add an end-to-end check that the fallback now succeeds. For example: remove or rename the claude binary in a disposable container, re-run the `05-install-claude` logic as root, and assert that the binary exists afterward. If an end-to-end check is impractical or too slow for the suite, say why in the report and do a manual run instead.
4. **Docs.** Make the default allow-list wording accurate everywhere listed in Purpose and scope, so it names the registry host or hosts. The README "Network access" intro currently says "only GitHub and the Anthropic API". It already omits `proxy.golang.org`, so fix that pre-existing omission in the same edit. In `docs/ai-sandbox-profiles-spec.md`'s `network.allow` table row, edit only the "Extends the default (…)" phrase. Task 004 adds a separate caveat paragraph *below* that table and must not collide with your edit.

## Validation

- `make lint` passes.
- `shellspec test/integration/container_spec.sh` passes, including the new registry reachability example or examples, and the existing `proxy.golang.org` and default-deny examples still pass.
- Inside a running sandbox (not `web-search`), `curl -sS --max-time 5 -o /dev/null -w '%{http_code}' https://registry.npmjs.org/` returns a 2xx or 3xx code, and a non-allow-listed host (for example `https://example.com`) is still blocked.
- The Status section records the empirical host verification, with the method and the raw evidence.
- `grep -n "only GitHub and the Anthropic API\|GitHub + Anthropic" README.md docs/ai-sandbox-profiles-spec.md` finds no stale default-allow-list wording.

## Assumptions

- bun's default registry is expected to be `https://registry.npmjs.org/`, but Requirement 1 must confirm this rather than assume it.
- Dependencies may not be installed in the worktree. Run `npm install` if the build needs it.

## References

- `plan/followups.yaml` item `AK1Z` in the main checkout.
- [Investigation findings: AK1Z allow-list precedent](../notes/investigation-findings.md#ak1z-allow-list-precedent).
- `docker/init-firewall.sh` section 2.5 (`proxy.golang.org`): the pattern to follow.
- `docker/rootfs/etc/cont-init.d/05-install-claude`: the consumer.
- `docs/architecture.md` "Egress firewall …" → "Rule shape", and "Flow-tools provisioning …" → "The `proxy.golang.org` firewall allow-list entry": the documented posture for this kind of entry.

## Checkpoint hints

- After the host verification is recorded.
- After the `init-firewall.sh` block and spec examples are green.
- After the doc wording updates.

## Status

**Outcome:** succeeded. **Date:** 2026-09-23.

**Empirical host verification (Requirement 1).** Method: a scratch
`ubuntu:latest` container (the same base image as `docker/Dockerfile.base`),
with an unrestricted non-root user, bun installed via the official
`bun.sh/install` script (matching the project's own bun-install layer), and
a clean bun cache. Ran the real fallback command as the host user with `HOME`
set the way `05-install-claude` sets it: `env HOME=<home>
<home>/.bun/bin/bun install -g @anthropic-ai/claude-code`, wrapped in
`strace -f -e trace=connect -s 300`.

Raw evidence:
- 62 `connect()` calls total. Every TCP connect's `sin_addr` fell in
  `{104.16.0.34, 104.16.1.34, 104.16.2.34, ..., 104.16.11.34}` (12 distinct
  IPv4 addresses); one UDP connect went to `8.8.8.8` (the container's own DNS
  resolver, already covered by `docker/init-firewall.sh`'s
  `DNS_RESOLVERS` baseline — not a registry host).
- `getent ahostsv4 registry.npmjs.org` in the same container resolved to
  exactly those same 12 addresses, confirming the fallback's only network
  contact is `registry.npmjs.org`.
- `getent hosts registry.npmjs.org` (the naive choice) returned only IPv6
  addresses (`2606:4700::6810:...`) despite the host having A records —
  confirms `getent ahostsv4`, not `getent hosts`, is required, the same
  finding already documented for `proxy.golang.org`/`host.docker.internal`
  elsewhere in `docker/init-firewall.sh`.
- No `bunfig.toml` or `.npmrc` exists anywhere in the image or the
  (mirrored) home directory — confirmed via `find / -xdev \( -name
  bunfig.toml -o -name .npmrc \)`, empty result — so no config file
  redirects the registry.
- `bun add` reported "Resolved, downloaded and extracted [22]" (dependency
  graph resolution) but "3 packages installed" (only the packages actually
  needed for this platform/arch). All 62 `connect()` calls landed on the
  same `registry.npmjs.org` address set with no other host contacted, so no
  platform-specific optional dependency or postinstall step pulled from a
  separate host.
- Conclusion: exactly one host needs allow-listing — `registry.npmjs.org`.
  bun's own registry is confirmed to be the default npm registry, matching
  the task doc's `## Assumptions`.

**Additional end-to-end confirmation**, done after the code change, inside
the real project image under the real default-deny firewall (see
`validation_results` in the structured report for the full command list):
removed the pre-installed `claude` binary and bun's cached
`@anthropic-ai/claude-code` package from a running `ai-sandbox` container,
re-ran `docker/rootfs/etc/cont-init.d/05-install-claude` as root, and
confirmed the `bun install` fallback succeeded (fetched from
`registry.npmjs.org`, now allow-listed) and `claude --version` worked
afterward. Not added as an automated `shellspec` example: it requires
destructively removing the shared per-suite instance's pre-installed
`claude` binary, which would either mutate `container_spec.sh`'s single
shared `BeforeAll`/`AfterAll` instance mid-suite (fragile — later examples in
that file assume `claude` stays installed) or stand up a second full
container boot purely for this one path, meaningfully lengthening the suite
for a fallback that is a rare/no-op path on every image that pre-installs
`claude` at build time (the common case). The static reachability example
added to `test/integration/container_spec.sh` plus this manual run together
cover Requirement 3.

**Files touched:**
- `docker/init-firewall.sh` — new unconditional `registry.npmjs.org`
  allow-list block (section 2.6), modeled on the `proxy.golang.org` block.
- `test/integration/container_spec.sh` — new `still allows egress to
  registry.npmjs.org (AK1Z)` example.
- `README.md` — "Network access" intro paragraph now names
  `proxy.golang.org` and `registry.npmjs.org` (also fixes the pre-existing
  `proxy.golang.org` omission); the "What's inside" Firewall bullet
  (pre-existing stale "GitHub + Anthropic" wording, caught by the
  Validation grep) generalized to avoid re-enumerating every default host
  in a one-line summary.
- `docs/ai-sandbox-profiles-spec.md` — `network.allow` table row's "Extends
  the default (…)" phrase and the `web-search` "Absence" paragraph's list
  both updated; two YAML-comment occurrences of the same stale phrase
  earlier in the file (also caught by the Validation grep, not originally
  named in Purpose and scope's two-places list) updated to match.
- `docs/architecture.md` — "Rule shape" paragraph now lists the
  `registry.npmjs.org` entry alongside `proxy.golang.org`.

**Validation summary:**
- `make lint`: passed, zero shellcheck findings across the full file set.
- `shellspec test/integration/container_spec.sh`: 33 examples, 0 failures
  (2 warnings on pre-existing, unmodified examples — stderr/stdout content
  warnings unrelated to this change, not introduced by it).
- Inside a running (non-`web-search`) sandbox instance:
  `curl -sS --max-time 5 -o /dev/null -w '%{http_code}'
  https://registry.npmjs.org/` → `200`; the same against
  `https://example.com` → connection timeout (curl exit 28, `000`), i.e.
  still blocked.
- `grep -n "only GitHub and the Anthropic API\|GitHub + Anthropic"
  README.md docs/ai-sandbox-profiles-spec.md` → no matches.

**Assumptions applied:** bun's default registry was confirmed (not assumed)
to be `registry.npmjs.org` per the empirical verification above, matching
the task doc's `## Assumptions`. `npm install` was not needed — this task
touched no JS/TS project code, only shell and docs.
