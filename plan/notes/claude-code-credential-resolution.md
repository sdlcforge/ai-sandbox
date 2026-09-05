# Claude Code Credential Resolution

## Purpose and scope

Answers the four research questions that phase 8 (`mirror-mode-credentials`) of the
`flow-claude-ai-sandbox` plan is blocked on: where Claude Code looks for credentials on Linux and
in what precedence, whether an environment-supplied credential is usable for a long-lived
interactive session, where a refreshed OAuth token is written and whether that write survives a
single-file bind mount, and whether a nested single-file bind mount inside an already-mounted
directory actually works under Docker Desktop.

Every claim below is backed by one of three kinds of evidence, always labelled:

- **Bundle** — the decompiled JavaScript of the shipped `claude` executable, version **2.1.261**
  (host binary `/Users/zane/.local/share/claude/versions/2.1.261`; the Linux `arm64` binary inside
  the `ai-sandbox` image, `/Users/zane/.bun/install/global/node_modules/@anthropic-ai/claude-code-linux-arm64/claude`,
  self-reports the **same** `2.1.261`, so the source reading applies to the container unchanged).
  Identifiers are minified; the quoted forms are verbatim from the bundle.
- **Container** — a command run on 2026-09-04 against throwaway Docker containers on this host
  (macOS 25.6.0, Docker Engine 29.6.1, Docker Desktop, `linux/arm64`), using scratch host
  directories under `/Users/zane/.cache/` that were deleted afterwards.
- **Repo** — a file in `ai-sandbox` or `flow`, read only.

No real login was performed, no real token was used or minted, no `ai-sandbox` instance was
created, and nothing under `~/.claude` or `~/.config` on this host was written. All throwaway
containers and scratch directories were removed; `~/.claude/.credentials.json` still does not exist
on this host (this machine is Keychain-only), which is itself the post-condition check.

Two structural findings drive most of the design consequences and are worth stating up front:

1. On Linux the credential file path is **not** digest-derived — it is exactly
   `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json`. Only the *macOS Keychain service name*
   carries the config-dir digest suffix.
2. A credential write is a **temp-file-plus-rename**, but with an in-place fallback arm on
   `EBUSY`/`EXDEV`/`EPERM`/`EEXIST` — and `rename()` over a single-file bind mount returns exactly
   `EBUSY`. That is why the nested-bind design works at all.

## 1. Which credential stores Claude Code consults on Linux, and in what precedence

### Where the file lives

**Bundle.** The secure-storage module resolves its storage directory and path with no digest
anywhere in the path:

```javascript
var N5 = "-credentials";
function A_() {                                    // storage directory
  let n = process.env.CLAUDE_SECURESTORAGE_CONFIG_DIR;
  if (n !== void 0) return (n || l(o(), ".claude")).normalize("NFC");
  return be();                                     // the config dir, below
}
function c() { let e = A_(); return { storageDir: e, storagePath: G(e, ".credentials.json") }; }
```

and the config dir itself:

```javascript
function s() { return process.env.CLAUDE_CONFIG_DIR; }
var be = rs(() => (s() ?? i(R(), ".claude")).normalize("NFC"), s);
```

So the resolution order for the *file location* is
`CLAUDE_SECURESTORAGE_CONFIG_DIR` → `CLAUDE_CONFIG_DIR` → `$HOME/.claude`, and the filename is
always the literal `.credentials.json`. The digest appears only in the Keychain service name:

```javascript
function Sx(n = "") {
  let e = process.env.CLAUDE_SECURESTORAGE_CONFIG_DIR,
      t = e !== void 0 ? !e : !process.env.CLAUDE_CONFIG_DIR,
      r = e !== void 0 ? e.normalize("NFC") : be(),
      c = t ? "" : `-${a("sha256").update(r).digest("hex").substring(0,8)}`;
  return `Claude Code${Vt().OAUTH_FILE_SUFFIX}${n}${c}`;
}
```

With `n = N5`, a default launch yields the service name `Claude Code-credentials` — the exact
string `ai-sandbox`'s `src/credentials.sh` already reads (**Repo**) — and a launch with
`CLAUDE_CONFIG_DIR` set yields `Claude Code-credentials-<8 hex>` instead. This is a macOS-only
concern; it does not affect the Linux file path.

**Container.** `strace -f -e trace=openat` over a real Linux `claude` 2.1.261 run with
`HOME=/tmp/fakehome` and `CLAUDE_CONFIG_DIR=/tmp/cfgA`:

```text
111 openat(AT_FDCWD, "/tmp/cfgA/.credentials.json", O_RDONLY|O_NOCTTY|O_LARGEFILE) = 9
107 openat(AT_FDCWD, "/tmp/cfgA/.credentials.json", O_RDONLY|O_NOCTTY|O_LARGEFILE) = 11
```

`$HOME/.claude/.credentials.json` was never opened. `CLAUDE_CONFIG_DIR` fully relocates the
credential file, with no fallback to `~/.claude` and no digest-suffixed filename.

On Linux the combined store is still `keychain-with-plaintext-fallback`
(`function yn(){ if(O) return O; return v(E,_) }`, **Bundle**) — there is no platform switch. The
Keychain leg simply shells out to `security`, which is absent on Linux, so every read returns
`null` and every write returns `{success:false}` and falls through to the plaintext leg. That is
why `.credentials.json` is effectively the only store on Linux, and why every successful write
carries the bundle's own `"Warning: Storing credentials in plaintext."`.

### Precedence between stores

**Bundle.** The auth-token source resolver is a straight first-hit-wins ladder:

```javascript
function Gl() {
  if (uo()) { if (Sg()) return { source: "apiKeyHelper", hasToken: !0 }; return { source: "none", hasToken: !1 }; }
  if (u0() && !fZe())                 return { source: "ANTHROPIC_AUTH_TOKEN", hasToken: !0 };
  if (a.CLAUDE_CODE_OAUTH_TOKEN)      return { source: "CLAUDE_CODE_OAUTH_TOKEN", hasToken: !0 };
  if (gx()) { ... return { source: "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR" | "CCR_OAUTH_TOKEN_FILE", hasToken: !0 }; }
  if (Sg() && !vr())                  return { source: "apiKeyHelper", hasToken: !0 };
  if (Zc())                           return { source: "profile", hasToken: !0 };
  let r = Yt();
  if (lx(r?.scopes) && r?.accessToken) return { source: "claude.ai", hasToken: !0 };
  return { source: "none", hasToken: !1 };
}
```

(`uo()` is the Bedrock/Vertex/third-party-provider gate; `Zc()` is the `~/.config/anthropic`
profile gate; `Yt()` is the resolved stored credential.) The stored `.credentials.json`
(`source: "claude.ai"`) is **last**.

`ANTHROPIC_API_KEY` resolves on a separate axis (`Gg()`), and in **interactive** mode it is gated
on a recorded approval — `t && ee().customApiKeyResponses?.approved?.includes(dq(t))` — whereas
the print/headless branch (`if (Ie(!1)) { ... if (t) return { key: t, source: "ANTHROPIC_API_KEY" } }`)
takes it with no prompt.

**Container.** Empirical confirmation, running the real Linux `claude` 2.1.261 against a local
HTTP sink (`ANTHROPIC_BASE_URL=http://127.0.0.1:8899`) that logs the credential headers and
returns 401. `${CLAUDE_CONFIG_DIR}/.credentials.json` always held `FILE-TOKEN-AAA`:

| case | environment (`-p` headless) | header the sink observed |
| --- | --- | --- |
| 1 | none | `authorization: Bearer FILE-TOKEN-AAA` |
| 2 | `CLAUDE_CODE_OAUTH_TOKEN=ENV-OAUTH-BBB` | `authorization: Bearer ENV-OAUTH-BBB` |
| 3 | `CLAUDE_CODE_OAUTH_TOKEN` + `ANTHROPIC_API_KEY` | `x-api-key: sk-ant-api03-ENVKEY-CCC` |
| 4 | `ANTHROPIC_API_KEY=sk-ant-api03-ENVKEY-CCC` | `x-api-key: sk-ant-api03-ENVKEY-CCC` |
| 5 | `ANTHROPIC_AUTH_TOKEN=ENV-AUTHTOK-DDD` | `authorization: Bearer ENV-AUTHTOK-DDD` |

Repeating case 3 in a real **interactive** TUI session (driven under `script -qec`) produced the
approval prompt instead, and — with the default `No (recommended)` left in place — the session fell
through to the OAuth env token:

```text
Detected a custom API key in your environment
ANTHROPIC_API_KEY: sk-ant-...ant-api03-ENVKEY-CCC
Do you want to use this API key?
  Yes
❯ No (recommended)
...
authorization: Bearer ENV-OAUTH-BBB
```

### Does `flow-claude`'s injection mechanism apply unchanged in a container?

**Repo.** `flow-claude`'s account mechanism stores long-lived `sk-ant-oat01-…` `setup-token`
values in `${XDG_CONFIG_HOME:-$HOME/.config}/flow-claude/config.json`
(`/Users/zane/playground/sdlcforge/flow/src/flow-claude/account-config.sh`) and injects the
selected one as a **bash command-prefix assignment** on the `claude` invocation
(`/Users/zane/playground/sdlcforge/flow/src/flow-claude/flow-claude.sh:661`):

```bash
CLAUDE_CONFIG_DIR="$SHADOW_CONFIG_DIR" CLAUDE_CODE_OAUTH_TOKEN="$SELECTED_OAUTH_TOKEN" \
  claude ...
```

Three properties are load-bearing and documented there: never `export` the variable (it would
reach every helper subprocess), never use `env NAME=value claude` (the token would land in `env`'s
own argv), and never wrap the invocation in a subshell. The same file also documents
`CLAUDE_SECURESTORAGE_CONFIG_DIR=""` as the purpose-built escape hatch that pins credential storage
back to the machine default when `CLAUDE_CONFIG_DIR` is redirected — which the bundle's `A_()`/`Sx()`
above confirm exactly.

The mechanism is pure process environment plus a file path, so it applies inside a container
unchanged — and was verified to (question 2). Two container-specific caveats:

- The command-prefix trick has **no analogue in a compose `environment:` block**. A compose-injected
  value is readable by anyone who can run `docker inspect`, and by every process in the container
  (**Container**): `docker inspect --format '{{range .Config.Env}}…'` and
  `tr '\0' '\n' < /proc/1/environ` both printed `CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-EXAMPLE-SECRET`.
  If an env-var route is chosen, the value should be set on the in-container `claude` invocation,
  not on the container.
- `flow-claude`'s stored account tokens live in its own `config.json`, **not** in any Keychain item,
  so `ensure_clean_slate_credentials()`'s `security find-generic-password -s "Claude Code-credentials"`
  extraction cannot see them. Multi-account mirroring, if wanted, would have to read
  `flow-claude`'s config through `account-config.sh` rather than the Keychain.

**Verdict:** on Linux the only credential store is the plaintext file at
`${CLAUDE_SECURESTORAGE_CONFIG_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}/.credentials.json` (no
digest in the path), and it is consulted **last** — behind `ANTHROPIC_AUTH_TOKEN`,
`CLAUDE_CODE_OAUTH_TOKEN`, the OAuth-token file descriptor, `apiKeyHelper`, and the
`~/.config/anthropic` profile — while `ANTHROPIC_API_KEY` overrides everything in headless mode and
requires an interactive approval prompt otherwise.

## 2. Whether an environment-supplied credential works interactively, and whether it expires

**Bundle.** The environment token is materialised as a credential object with **no refresh token
and no expiry**, shadowing the stored credential entirely:

```javascript
function Ife() {
  if (uo()) return null;
  if (a.CLAUDE_CODE_OAUTH_TOKEN)
    return { accessToken: a.CLAUDE_CODE_OAUTH_TOKEN, refreshToken: null, expiresAt: null,
             scopes: D0(), subscriptionType: a.CLAUDE_CODE_SUBSCRIPTION_TYPE || null, ... };
  ...
  let d = yn().read({ fromStoreCopy: !0 })?.claudeAiOauth;
  if (d?.accessToken) return d;
  ...
}
```

Because `expiresAt` is `null` there is no local expiry check and no proactive refresh; the token is
used verbatim until the server rejects it. The 401-recovery handler then explicitly refuses to fall
back:

```javascript
p = Boolean(a.CLAUDE_CODE_OAUTH_TOKEN) && !Ym() && !a.ANTHROPIC_UNIX_SOCKET;
if (p) n("OAuth 401: keeping the user-supplied CLAUDE_CODE_OAUTH_TOKEN instead of adopting the "
       + "stored credential. Mint a fresh token with `claude setup-token` and restart with it, or "
       + "unset the variable and run /login.", { level: "error" });
```

with telemetry `oauth_401_skipped_user_env_token`. `Ym()` is `Boolean(a.CLAUDE_CODE_REMOTE_SESSION_ID)`;
only a *remote child* session takes the alternative path, which polls up to
`CLAUDE_CODE_OAUTH_401_WAIT_MS` (default 60000 for remote, `0` otherwise) for an externally
**rotated** env var — a mechanism that does not help a container whose environment is fixed at
`docker run` time.

Setting the env token also disables the credentials-file watcher outright:

```javascript
function uvt() {
  if (uo() || a.CLAUDE_CODE_OAUTH_TOKEN || a.CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR || Fc()) return !1;
  return !(lZ() && !cZ());
}
```

**Container.** A real interactive TUI session (`script -qec claude`, onboarding and folder trust
pre-seeded in `${CLAUDE_CONFIG_DIR}/.claude.json`) with `CLAUDE_CODE_OAUTH_TOKEN=ENV-OAUTH-INTERACTIVE`
started **without any login prompt** and issued every request with that bearer:

```text
REQ POST /v1/messages?beta=true
  authorization: Bearer ENV-OAUTH-INTERACTIVE
```

On the sink's 401 it retried with the *same* token nine more times and surfaced
`Please run /login · API Error: 401` — it never fell back to the `FILE-TOKEN-AAA` sitting in
`${CLAUDE_CONFIG_DIR}/.credentials.json`, exactly as the `oauth_401_skipped_user_env_token` branch
predicts. The contrasting file-only case failed differently
(`Failed to authenticate: OAuth session expired and could not be refreshed`), i.e. it *did* attempt
a refresh, because a file credential carries a `refreshToken`.

Interactive use is therefore fully supported and needs no approval prompt (unlike
`ANTHROPIC_API_KEY`), but the credential is a dead end once rejected: no refresh, no recovery, no
adoption of a stored credential, and the only remedy is restarting the process with a new value.

**Verdict:** `CLAUDE_CODE_OAUTH_TOKEN` works identically in interactive/agent and headless sessions
and skips the login prompt, but it is a one-way, non-refreshable credential — a
`claude setup-token` value (long-lived, roughly a year) is the only sane thing to put there, and a
`claudeAiOauth.accessToken` copied out of a credential store would die at its next expiry with no
in-session recovery path.

## 3. Where a refreshed OAuth token is written, and whether it survives a single-file bind mount

### The write path

**Bundle.** Refresh persists through `yn().mutate(...)` — the keychain-with-plaintext-fallback
store — writing back the whole `claudeAiOauth` object under a compare-and-swap on the posted
refresh token:

```javascript
I = await yn().mutate((G) => {
  let L = G.claudeAiOauth?.refreshToken;
  if (!(G.claudeAiOauth !== void 0 && G.claudeAiOauth !== null && (L === "" || L === t))) { E = !0; return G; }
  return { ...G, claudeAiOauth: X0(G.claudeAiOauth, _) };
}, o);
```

On Linux that lands in the plaintext leg, whose `write` is:

```javascript
async write(e) {
  let { storageDir: t, storagePath: r } = c();
  await ae().mkdir(t);
  await On(r, b(e), 384);      // 384 === 0o600
  await Y(r, 384);
  return { success: !0, warning: T };   // T = "Warning: Storing credentials in plaintext."
}
```

`On(target, contents, 0o600)` is `Kie(target, contents, {mode, renameFn: undefined})`. With none of
`exactMode`/`flush`/`followSymlinks`/`inPlaceOnTempCreateRefused` set, the effective algorithm is:

1. stage `gW(target, contents, 0o600)` → `writeFile(`${target}.tmp.${randomBytes(4).toString("hex")}`, {flag:"wx", mode})`;
2. commit `Ri(tmp, target)` → `fs.promises.rename(tmp, target)`;
3. on a rename error whose code is in `var lv = new Set(["EXDEV","EPERM","EEXIST","EBUSY"])`, run
   the **in-place arm**: `open(target, O_WRONLY|O_CREAT|O_NOFOLLOW)`, `truncate(0)`, `writeFile`,
   `chmod`, `close`, then `unlink(tmp)`.

So the default is replace-by-rename, but there is an explicit in-place fallback keyed on exactly
the errno a bind mount produces.

### Behaviour against a single-file bind mount

**Container.** A faithful re-implementation of `Kie` (`cc-write.mjs`, Node 22) run inside a
container whose `~/.claude` was a directory bind and whose `.credentials.json` was a nested
single-file bind over a separate host file:

```text
[cc-write] target = /home/u/.claude/.credentials.json
[cc-write] staging temp = /home/u/.claude/.credentials.json.tmp.3dbe4c54
[cc-write] staged ok
[cc-write] rename() FAILED code = EBUSY - EBUSY: resource busy or locked, rename ... -> '/home/u/.claude/.credentials.json'
[cc-write] errno IS in Claude Code's fallback set {EXDEV,EPERM,EEXIST,EBUSY} -> in-place arm
[cc-write] target stat: isFile = true ino = 230589441 mode = 600
[cc-write] in-place arm SUCCEEDED
[cc-write] final: ino = 230589441 size = 58 mode = 600 renamed = false
```

The host side afterwards: the bind **source** carried the new content, and the shadowed file inside
the mirrored directory was untouched:

```text
cache/claude-credentials.json: {"claudeAiOauth":{"accessToken":"REFRESHED-BY-CONTAINER"}}
mirror/.credentials.json:      MIRROR-creds-v1
```

A plain `mv` in the same shape reproduces the errno at the shell level:
`mv: cannot move '.credentials.json.tmp.deadbeef' to '.credentials.json': Device or resource busy`.

Three consequences the plan must design around:

- **The mirrored `~/.claude` must be writable.** The staging temp is created in the *target's*
  directory, i.e. the mirrored host `~/.claude`. Repeating the experiment with the directory bind
  as `:ro` fails at step 1 with `EROFS: read-only file system, open '/home/u/.claude/.credentials.json.tmp.8b9536f9'`,
  and since `inPlaceOnTempCreateRefused` is not set for this call site the error is rethrown rather
  than falling back — the refreshed token would exist only in memory
  (`"Failed to save OAuth tokens"`).
- **A transient plaintext token file appears in the real host `~/.claude`.** The
  `.credentials.json.tmp.<8 hex>` staging file is written at mode `0600` into the mirrored
  directory and unlinked only after the in-place arm completes. It is ephemeral (verified absent
  after the run) but it is a real, if brief, plaintext token on the host — worth an explicit note
  in whatever consent/security statement the phase produces.
- **Lock files are shared with the host.** The write path takes a lock at
  `join(A_(), ".storage-write")` (`Vxn`, `proper-lockfile`, `stale: 15000`) and OAuth refresh takes
  a second at `jm(<dir>, ".oauth_refresh.lock")` (`CRn`, `stale: 60000`). Both resolve inside the
  *mirrored* `~/.claude`, so a container refresh and a concurrent host session serialise against
  each other even though they are refreshing different credential files. Harmless, but it means the
  mirrored directory needs create permission, not just write permission on one file.

### The refresh-token rotation hazard

**Bundle.** `SU()` stores whatever refresh token the server returns, defaulting to the posted one:
`let { access_token: x, refresh_token: N = e, expires_in: G } = D`. When a refresh is rejected with
a dead-token error, the client **clears the store**:

```javascript
async function UUe(e, t) {
  Ki.add(e); i("tengu_oauth_refresh_token_marked_dead_invalid_grant", {});
  ... await yn().mutate((d) => { let p = d.claudeAiOauth;
        if (!p || p.refreshToken !== e) return d;
        return { ...d, claudeAiOauth: { ...p, refreshToken: "", accessToken: "", expiresAt: 0 } }; }, t);
}
```

If the Anthropic token endpoint rotates refresh tokens (which the existence of this dead-token
path strongly implies, though it cannot be proven without a live refresh), then handing a **copy**
of `claudeAiOauth` to a container that refreshes independently means the host's copy and the
container's copy race: whichever refreshes second gets `invalid_grant` and has its store wiped to
`{accessToken:"", refreshToken:"", expiresAt:0}` — i.e. that side is silently logged out. Any
mirror-mode design that duplicates the credential rather than sharing one file should treat this as
a first-class risk and either accept it explicitly or avoid duplicating the `refreshToken`.

**Verdict:** a refreshed token is written to `${CLAUDE_SECURESTORAGE_CONFIG_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}/.credentials.json`
at mode `0600` via temp-file-plus-rename — and because `rename()` over a bind mount returns `EBUSY`,
which is in Claude Code's own fallback set, the write transparently degrades to an in-place
truncate-and-rewrite and **does** honour a single-file bind mount, provided the containing
directory is writable.

## 4. Whether a nested single-file bind mount works under Docker Desktop

### It works, and it is precisely scoped

**Container.** Host tree `mirror/{.credentials.json,a.txt,c.txt,sub/d.txt}` plus a separate
`cache/claude-credentials.json`, mounted as:

```bash
docker run -v .../mirror:/home/u/.claude \
           -v .../cache/claude-credentials.json:/home/u/.claude/.credentials.json ...
```

Inside the container:

```text
/home/u/.claude/.credentials.json => CACHE-creds-v1     <- the nested bind source
/home/u/.claude/a.txt             => ORIGINAL-a
/home/u/.claude/c.txt             => ORIGINAL-c
/home/u/.claude/sub/d.txt         => ORIGINAL-sub

529 517 0:44 /zane/.../mirror                       /home/u/.claude                  rw,... virtiofs virtiofs0 rw,ignore_atime,no_xattr,keep_cache
530 529 0:44 /zane/.../cache/claude-credentials.json /home/u/.claude/.credentials.json rw,... virtiofs virtiofs0 rw,ignore_atime,no_xattr,keep_cache
```

Docker applies the parent bind first and the child bind on top (mount id `530`, parent `529`);
exactly one file's content differs and nothing else in the directory is affected. The host's own
`mirror/.credentials.json` stays at `MIRROR-creds-v1` throughout and is simply shadowed.

### Host-side updates: in-place works, rename-replace breaks the mount hard

**Container.** With the container running, a host-side **in-place** rewrite propagates immediately
despite `keep_cache`:

```text
HOST ino=230589092 size=23
[after in-place] CACHE-creds-v2-INPLACE   ino=230589092 size=23
```

A host-side **rename-replace** of the same path does not merely go stale — it makes the container
path disappear:

```text
HOST after rename: ino=230589197 size=23   CACHE-creds-v3-RENAMED
--- container view ---
cat: /home/u/.claude/.credentials.json: No such file or directory
mountinfo: 530 529 0:44 /zane/.../cache/claude-credentials.json//deleted /home/u/.claude/.credentials.json rw,... virtiofs
```

The bind followed the original inode; the mount root becomes `…//deleted` and the path returns
`ENOENT` inside the container for the rest of the container's life. **Any host-side writer of the
bind source must write in place (`> file`, or `open`+`truncate`+`write`), never
`mktemp && mv`.** Note that this is the opposite constraint from `account-config.sh`'s
atomic-write contract, which is deliberately `mktemp` + `mv` — a per-instance credential file
intended to be bind-mounted cannot use that pattern while a container holds it.

### End-to-end through a real Claude Code session

**Container.** Using the `ai-sandbox` image's own Linux `claude` 2.1.261, with the mirrored
directory bound at `CLAUDE_CONFIG_DIR` and the per-instance credential bound over
`${CLAUDE_CONFIG_DIR}/.credentials.json`, an interactive session authenticated from the mounted
file and then picked up a host-side in-place rewrite **mid-session**, within about two seconds and
with no restart:

```text
REQ POST /v1/messages?beta=true   authorization: Bearer MOUNT-TOKEN-ONE     (x5)
   [host rewrites the per-instance credential file in place]
REQ POST /v1/messages?beta=true   authorization: Bearer MOUNT-TOKEN-TWO     (x2)
```

This is the mtime-poll path (`xfe()` → `Km(jm(A_(), ".credentials.json")).mtimeMs !== lastCredentialsMtimeMs`
→ `Hw()` cache invalidation) working across virtiofs, and it is available only when no
`CLAUDE_CODE_OAUTH_TOKEN` is set (the `uvt()` gate in question 2). It gives the design a live
host→container credential-push channel that the env-var route does not have.

### The one real hazard: a stray host file when the bind target is absent

**Container.** On this host `~/.claude/.credentials.json` does not exist (Keychain-only), which is
exactly the case the nested bind would hit. When the target path does not exist inside the mirrored
directory, Docker creates the mount point on the host and **leaves it behind after the container
exits**:

```text
--- host mirror BEFORE ---
-rw-r--r--  11  a.txt
--- host mirror AFTER container exit ---
-rw-r--r--   0  .credentials.json     <- created by Docker, mode 644, persists
-rw-r--r--  11  a.txt
```

The file is empty, so it is not a secret leak, and Claude Code tolerates it (the plaintext store's
`read` JSON-parses and returns `null` on failure, and on macOS the Keychain leg is tried first
anyway). But it *is* new, permanent host state in `~/.claude`, at mode `0644` rather than `0600`,
created without consent — the mirror image of the concern that motivated this phase. The launcher
should either pre-create the mount point itself with known ownership and mode, or remove it on
teardown, and the plan should decide which.

**Verdict:** the nested single-file bind mount works correctly and precisely under Docker Desktop
(only that one file differs, the rest of the mirrored directory is untouched, and in-container
refresh writes land in the bind source rather than in the host's `~/.claude`), but it does **not**
survive a host-side rename-replace of the bind source — that leaves the container path permanently
`ENOENT` — and it silently creates a stray `0644` empty file in the host's `~/.claude` whenever the
mount target does not already exist there.

## Consolidated implications for the phase-8 design

- The "per-instance host-side ephemeral file, bind-mounted over the single path" shape the survey
  sketched is **viable as stated**: the nested bind works, the container's refresh writes reach the
  cache file and not the mirrored `~/.claude`, and the mirrored directory needs no special
  treatment beyond staying writable.
- Two hard constraints attach to it: the launcher (and anything else on the host that updates the
  per-instance file) must write **in place**, never `mktemp`+`mv`; and the mount point must exist
  in the mirrored `~/.claude` before the container starts, or Docker will create and leave a stray
  `0644` empty file there.
- The env-var shape is genuinely usable interactively — that objection from the survey is now
  answered — but only with a long-lived `claude setup-token` value, and with no refresh and no
  in-session recovery on 401. It also exposes the token via `docker inspect` unless it is set on
  the in-container `claude` invocation rather than on the container itself.
- A duplicated credential that carries a `refreshToken` risks logging the host out if the token
  endpoint rotates refresh tokens; the design should either accept this explicitly or strip
  `refreshToken` (accepting no refresh) rather than leave it undecided.
- The mtime-poll pickup gives a live host→container push channel for a refreshed credential; it is
  disabled the moment `CLAUDE_CODE_OAUTH_TOKEN` is set, so the file route and the env route are
  mutually exclusive in this respect and should not be combined.
