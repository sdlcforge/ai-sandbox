# Root-cause analysis: firewall-handshake restart poisoning (followup 2ST6)

## Symptom recap

After an instance's first `stop`, every later `start` boots, serves
`user-exec` for ~60-66s, then the `ai-sandbox` container exits 1.
`/etc/cont-init.d/03-init-firewall` logs "firewall-init sidecar did not
signal completion within 60s"; the `firewall-init` sidecar's own log on that
same boot says "egress firewall applied and verified; wrote
/var/lib/ai-sandbox-firewall/applied". `delete` (which drops the
`firewall-handshake` volume) + fresh `create` is the only recovery.

## The handshake protocol (as designed, 007-nonce-based-firewall-handshake)

Two files on the shared `firewall-handshake` named volume
(`/var/lib/ai-sandbox-firewall` in both containers):

- `expected-token` — written by `ai-sandbox`'s
  `docker/rootfs/etc/cont-init.d/03-init-firewall` as its very first action,
  every boot: a fresh `/proc/sys/kernel/random/uuid`, via temp-file +
  atomic `mv`.
- `applied` (+ `applied-ipv6`) — written by the `firewall-init` sidecar
  (`docker/init-firewall-sidecar.sh`) once it has applied and verified the
  egress rules: it waits for `expected-token` to exist, reads its content,
  applies the firewall, then echoes that *same* content back into `applied`.

`03-init-firewall` polls `applied` and only accepts it once its content
equals the token *it itself* generated this boot — a content/nonce
comparison, deliberately chosen (per
`plan/plan-summary-lockdown-egress.md`'s "Key decisions") to be correct
"regardless of which container reaches its checkpoint first" within a single
boot. `docs/architecture.md`'s "Egress firewall" section makes the same
claim ("Content comparison ... is what makes the handshake race-free across
restarts").

## Where the restart case breaks it

The volume is *not* torn down by `stop` — only `delete`/`clean` remove it
(`src/index.sh`, `docker volume rm "${COMPOSE_PROJECT}_firewall-handshake"`).
So on a `stop` → `start` cycle, `expected-token` and `applied` from the
*previous* lifecycle are both still sitting on the volume the instant the
new lifecycle's two containers start.

The sidecar's wait loop (`docker/init-firewall-sidecar.sh`) only checks
*existence*, not freshness:

```sh
while [ -z "${token}" ]; do
  if [ -e "${TOKEN_FILE}" ]; then
    token="$(cat "${TOKEN_FILE}")"
    break
  fi
  ...
done
```

On a restart, `TOKEN_FILE` already exists (leftover), so this check
succeeds on the sidecar's very first poll — before this boot's
`03-init-firewall` has had any chance to overwrite it with a fresh value.
The sidecar reads the **stale, previous-lifecycle token**, applies and
verifies the firewall correctly (hence its own log claiming success), and
writes `applied` = *stale token*.

Meanwhile `03-init-firewall` — much later in `ai-sandbox`'s own
`cont-init.d` chain (it runs after `01-setup-ssh` and `02-overlay-config`,
and after s6-overlay's own bootstrap) — writes a **fresh** token to
`expected-token`, overwriting the stale value the sidecar already consumed.
`03-init-firewall`'s poll loop then compares `applied`'s content (the stale
token) against the fresh token it generated: they never match, and it times
out at `AI_SANDBOX_FIREWALL_WAIT_TIMEOUT` (default 60s) and exits 1 — the
exact reported symptom.

This is **not** the narrow "inverted race" window
`docker/init-firewall-sidecar.sh`'s own self-review comment already flags
(reading a not-yet-overwritten `TOKEN_FILE` in a tight timing window). It is
close to deterministic on every restart, because:

- `firewall-init` only needs `ai-sandbox`'s network namespace to exist
  (`network_mode: service:ai-sandbox`) to start running its script — that
  namespace exists essentially as soon as the `ai-sandbox` container is
  created, before any of its own `cont-init.d` stages run.
- `03-init-firewall` is stage 03 of `ai-sandbox`'s *own* boot — it only
  writes its fresh token after `01-setup-ssh` and `02-overlay-config` have
  already run.

So the sidecar's premature, existence-only read of the stale token is not a
rare scheduling accident on restart — it is the expected outcome given the
two containers' relative startup latency. (The 20/20 empirical validation
cited for 007 almost certainly exercised only *fresh-volume* boots, where
`expected-token` starts absent and the existence check cannot fire early.)

## Why a marker/token-clearing tweak in either in-container script cannot
   fully close this by itself

`docker/init-firewall-sidecar.sh`'s own comments record that a prior
attempt at a purely content-based, snapshot-and-wait-for-change fix
reintroduced the *opposite*, `006`-era race (a false negative / spurious
timeout, not fail-open) if the sidecar's snapshot happened to be taken
*after* `03-init-firewall` had already published its fresh token for this
boot. Any fix confined to ordering assumptions between the two independently
scheduled containers is fundamentally re-fighting the same race from a new
angle.

## Fix direction

Remove the *host-side* orchestration blind spot instead: the CLI
(`src/index.sh` / `src/utils.sh` / `src/create.sh`) is the one process that
sequences `docker compose ... up -d` for both containers, and it runs to
completion *before* either container starts. Clearing the previous
lifecycle's `expected-token`/`applied`/`applied-ipv6` files from the shared
volume there — before invoking `up -d` — removes the window entirely: by the
time either container's process starts, the volume is guaranteed to carry no
stale handshake state, so the sidecar's existence-only check cannot observe
anything until *this* lifecycle's `03-init-firewall` writes it. This is
structural (matches the project's own stated preference for
race-free-by-construction over more timing-dependent tweaks), not another
narrower timing window.

Concretely: a new best-effort helper, invoked immediately before every
`docker compose ... up -d` that (re)starts the `ai-sandbox` + `firewall-init`
pair against a `firewall-handshake` volume that may carry prior-lifecycle
state — `src/index.sh`'s `start`/`enter` arm, `src/utils.sh`'s `fix_ssh()`,
and (defensively, mirroring that call's own existing `--remove-orphans`
rationale for a possibly-interrupted prior attempt) `src/create.sh`'s
initial `up -d`. See the task document for the exact design.
