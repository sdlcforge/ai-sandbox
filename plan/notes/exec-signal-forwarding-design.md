# Exec Signal Forwarding Design

## Purpose and scope

The settled host-side and image-side mechanics for phase 6 signal forwarding, resolved empirically
against a live container on 2026-09-05. Every conclusion below is backed by a probe that was
actually executed, with its command and verbatim output recorded here. This note is the contract
[task 003](../phase-06-exec-transport-fidelity/003-container-exec-signal-shim.md) and
[task 004](../phase-06-exec-transport-fidelity/004-host-signal-trap-forwarding.md) build against;
they should not re-derive any of it, and [task 005](../phase-06-exec-transport-fidelity/005-exec-transport-integration-tests.md)
must honor the test-harness constraints in [Constraints tasks 003, 004, and 005 must honor](#constraints-tasks-003-004-and-005-must-honor).

Not restated here: that `docker exec` has no `--sig-proxy` and that delivery must happen inside the
container ([source survey](./source-survey-of-the-six-gaps.md) "Gap 2"), and the empirical baseline
for today's broken behavior (`user-exec-interactive-verification.md` Q1/Q2/Q3 in the `flow` plan
worktree).

## Test rig

Docker Engine `29.6.1` on darwin 25.6.0. Host launcher shell is macOS system bash — `bin/ai-sandbox.sh`
carries `#!/bin/bash`, i.e. `GNU bash, version 3.2.57(1)-release (arm64-apple-darwin25)` — so every
host-side mechanic below was exercised under bash 3.2 with `src/index.sh`'s own `set -euo pipefail`,
not under Homebrew bash 5.

The container is a real `ai-sandbox` image (`ai-sandbox:profile-ca449ece-homed268276c`, the mirrored
`zane`/uid 502 user, `/bin/zsh`, the real `/usr/local/bin`), run under a purpose-built compose
project (`-p sigspike`, service name `ai-sandbox`, so every probe uses the same
`docker compose -p … exec -u <user> ai-sandbox …` call shape `src/index.sh:645` uses) with
`entrypoint: []`, `command: ["sleep","infinity"]` and `init: true` to bypass the s6/firewall boot
while keeping a **reaping** PID 1 — the real image's `/init` reaps, and an early run without
`init: true` produced misleading zombie-driven results.

Interactive cases ran under a Python `pty.fork()` harness that allocates a real PTY with an explicit
window size and can inject raw bytes, a signal to the child pid, or a signal to the child's process
group at scheduled times.

## The settled contract

| Item | Decision |
| --- | --- |
| Shim path | `/usr/local/bin/sandbox-exec-shim`, from `docker/rootfs/usr/local/bin/sandbox-exec-shim` |
| Shim interpreter | `#!/bin/sh` |
| Shim mode | `0755` (must be executable by `${HOST_USER}`, not just root) |
| Pid-token passing | Environment variable `AI_SANDBOX_EXEC_PID_FILE`, via `docker compose exec -e` — **not** an argv position |
| Pid directory | `/run/ai-sandbox/exec-pids` |
| tmpfs mount | `- /run/ai-sandbox/exec-pids:mode=1777` in the **base** `docker/docker-compose.yaml` |
| Token shape | `<host-pid>-<epoch-seconds>-<RANDOM>`, charset restricted to `[A-Za-z0-9._-]` |
| Pid-file record | `<pid> <start-time>` (`/proc/<pid>/stat` field 22), written under `set -C` — see [§7](#7-pid-file-integrity-invocation-binding-and-symlink-safety) |
| Pid-file lifecycle | Shim writes on start; host removes it only when it already opened a signal channel; shim opportunistically prunes dead entries once the directory exceeds 64 files |
| Signal delivery | One `docker compose exec -T -u root ai-sandbox sh -c '<helper>' …` per signal, targeting the **process group** (`kill -<sig> -<pid>`), falling back to the bare pid, and only after the record verifies ([§7](#7-pid-file-integrity-invocation-binding-and-symlink-safety)) |
| Retry policy | The bounded wait happens **inside** that one exec: 100 iterations × `sleep 0.02` ≈ 2 s, then give up with a warning |
| Signals trapped | `INT`, `TERM`, `HUP`, `QUIT` — all forwarded **unconditionally**; no TTY gate |
| Stale-container detection | Primary: image label `ai.sandbox.exec-shim` read with one `docker inspect` (~15 ms); its value is the shim's **protocol version**, currently `"2"`. Backstop: exit `126`/`127` **and** no pid file → re-run without the shim |
| Backgrounding | `exec 3<&0` then `… <&3 &`; a bare `&` is a hard failure |

Measured cost of the whole design on the happy path: **+9 ms** (`74.3 ms` → `83.2 ms` median for
`docker compose exec … zsh -c true` versus the same call through shim + background + `wait` +
traps), against an end-to-end `ai-sandbox … user-exec` baseline of ~420 ms.

## 1. Backgrounded stdin

**Resolved: `exec 3<&0` plus `cmd <&3 &` is required and is byte-for-byte equivalent to today's
foreground call. A bare `&` fails, loudly under a PTY and silently without one.**

Bash redirects an asynchronous list's stdin from `/dev/null` when job control is off. Under a PTY
that makes `docker compose exec` refuse outright:

```text
############ BG_MODE=bare (naive '&'), under a 43x137 host PTY ############
cannot attach stdin to a TTY-enabled container because stdin is not a terminal
===PTYRUN-EXIT=1 (exited)===

############ BG_MODE=fd3 (exec 3<&0; cmd <&3 &), under a 43x137 host PTY ############
in-container stdin: tty
stty size: 43 137
tty(1)=/dev/pts/0
===PTYRUN-EXIT=0 (exited)===

############ today's baseline - plain foreground compose exec under the same PTY ############
in-container stdin: tty
stty size: 43 137
tty(1)=/dev/pts/1
===PTYRUN-EXIT=0 (exited)===
```

Without a PTY the naive form is worse, because it fails **silently** — the command runs, but its
stdin is empty:

```text
### NON-tty piped stdin, bare '&' ###
read: []
### NON-tty piped stdin, fd3 ###
read: [hello-from-host]
### NON-tty piped stdin, today's baseline (foreground) ###
read: [hello-from-host]
```

Full fd and PTY fidelity is preserved through the `<&3 &` form *and* through the shim — all three
descriptors are ttys, size propagates, live `SIGWINCH` arrives, and raw-mode escape bytes round-trip:

```text
### correct fd probe, fd3 mode, under PTY ###      ### baseline foreground, under PTY ###
fd0=tty fd1=tty fd2=tty                            fd0=tty fd1=tty fd2=tty
30 100                                             30 100

### raw mode + arrow keys, through the shim ###
READY:  1b  5b  41  1b  5b  42  1b  5b  44  1b  5b  43
 033   [   A 033   [   B 033   [   D 033   [   C

### SIGWINCH, through the shim ###
[harness] resized to 50x200
initial=24 80
GOT-SIGWINCH size=50 200
final=50 200
```

Do **not** reach for `set -m` (job control) as an alternative. It would put the `docker compose exec`
client in its own process group, which breaks the terminal-ownership relationship section 3 depends on.

## 2. Exit-status fidelity under `wait`

**Resolved: a `wait` loop that re-waits whenever a trap fired, guarded by a liveness check on the
client, propagates the full matrix unchanged.**

The mechanic is visible directly in a host-side trace: the first `wait` returns `128+sig` because a
trap interrupted it (and therefore did **not** reap the child), and the second `wait` on the same pid
returns the child's real status.

```text
HOST-TRAP INT
HOST-TRAP INT forwarding
HOST-WAIT returned 130 sig_fired=1      <- trap-interrupted wait: 128+SIGINT, child not reaped
HOST-WAIT returned 0   sig_fired=0      <- second wait: the child's real status
HOST-EXIT 0
```

The full regression matrix through shim + background + `wait` + traps, on the final reference
implementation, with stdout and stderr still distinct streams:

```text
  0      exit=0    stdout=[ok|]  stderr=[]
  1      exit=1    stdout=[]     stderr=[]
  7      exit=7    stdout=[out|] stderr=[err|]
  42     exit=42   stdout=[]     stderr=[]
  255    exit=255  stdout=[]     stderr=[]
  127    exit=127  stdout=[]     stderr=[zsh:1: command not found: no-such-command-xyz|]
  130    exit=130  stdout=[]     stderr=[]
  137    exit=137  stdout=[]     stderr=[]
```

Two loop details are load-bearing and were both arrived at by fixing an observed failure:

- **Re-wait only while the client is alive.** A trap-interrupted `wait` never reaps, so a second
  `wait` is safe *and required*. But if the client is already gone the status in hand is the real
  one, and re-waiting a reaped pid makes bash print `not a child of this shell` and return `127` —
  which would corrupt the exit code. The guard is `kill -0 "${_exec_child}"` **after** testing the
  trap flag, not inside the trap handler.
- **Do not skip forwarding when the client looks dead.** A first draft guarded the trap handler
  itself with `kill -0` on the client; a whole-process-group SIGINT killed the compose client before
  the handler ran, the guard suppressed forwarding, and the in-container process was orphaned —
  reproducing exactly the defect this phase fixes:

  ```text
  HOST-TRAP INT child-already-gone
  HOST-WAIT returned 130 sig_fired=0
  --- container survivors 1.5s later ---
   1290  0  1290 Ss+  zsh -c echo READY-MARKER-SPIKE; …   <- orphan
  ```

  The handler must always forward. The narrow risk it trades against — signalling a container pid
  that was recycled in the microseconds after the command finished — is not reachable in practice:
  in-container pids increment monotonically from a pool of millions.

## 3. SIGINT under a PTY — there is no double delivery

**Resolved: forward SIGINT unconditionally. Do not gate on `[ -t 0 ]`. The premise that a terminal
Ctrl-C also reaches the host launcher is false for this transport.**

The docker CLI puts the host terminal into raw mode (`-isig`) for the duration of the exec and
restores it afterward, so the tty driver never converts `0x03` into a SIGINT for the host process
group — the byte is passed through to the container's own line discipline instead:

```text
host tty BEFORE: icanon isig
host tty DURING: -icanon -isig
pgid of wrapper=10516  pgid of docker client=10516  tty fg pgrp=10516
host tty AFTER:  icanon isig
```

(The `pgid` line also shows why the backgrounded client can set raw mode at all: with job control
off, the background job stays in the wrapper's process group, which is the terminal's foreground
group. This is the second reason not to use `set -m`.)

An in-band Ctrl-C therefore reaches the container exactly once, and the host trap does not fire at
all — the trace contains no `HOST-TRAP` line even with forwarding set to unconditional:

```text
############ in-band Ctrl-C (0x03) under PTY, SIGINT forwarding ALWAYS ############
[harness] wrote 0x03 at t=3.00s
READY-MARKER
^CGOT-SIGINT-count=1
DONE count=1
--- host trap trace ---
HOST-WAIT returned 0 sig_fired=0
HOST-EXIT 0
```

An out-of-band `kill -INT <ai-sandbox pid>` under the same PTY — the supervisor case Flow actually
needs — fires the trap, forwards once, and the container's own trap reports exactly one delivery:

```text
[harness] sent signal 2 to pid 10785 at t=3.01s
READY-MARKER
GOT-SIGINT-count=1
DONE count=1
--- host trap trace ---
HOST-TRAP INT | HOST-TRAP INT forwarding | HOST-WAIT 130 sig_fired=1 | HOST-WAIT 0 sig_fired=0
```

A TTY gate would therefore buy nothing and would break the one case that matters: `flow-claude`
supervising an interactive sandboxed session over a PTY and cancelling the current operation with
SIGINT. **There is no tradeoff to state** — both of the task's requirements (forward SIGINT when
needed; never double-deliver in the PTY case) are satisfied simultaneously by forwarding
unconditionally.

### The one case where SIGINT genuinely cannot be forwarded

Bash sets SIGINT and SIGQUIT to `SIG_IGN` for an asynchronous list when job control is off, and a
signal ignored on entry to a shell **cannot be trapped**. A supervisor that launches
`ai-sandbox … user-exec … &` from an ordinary non-interactive script therefore hands `ai-sandbox` a
process in which `trap … INT` silently does nothing:

```text
### (a) launched as a bare background job, job control OFF ###
trap -p INT  => []                                             <- trap never installed
trap -p TERM => [trap -- 'echo "TRAP-TERM-FIRED"' SIGTERM]
TRAP-TERM-FIRED
SLEPT-FULL                                                     <- SIGINT had no effect

### (b) same, but with job control enabled (set -m) ###
trap -p INT  => [trap -- 'echo "TRAP-INT-FIRED"' SIGINT]
trap -p TERM => [trap -- 'echo "TRAP-TERM-FIRED"' SIGTERM]
TRAP-TERM-FIRED
TRAP-INT-FIRED
```

This is an inherited-disposition property of the *caller's* shell, not something `ai-sandbox` can
override. SIGTERM, SIGHUP, and the PTY case are all unaffected. The decision is to **document it and
not warn**: a warning would fire on every backgrounded invocation regardless of whether anyone ever
sends SIGINT. It is documented in `docs/architecture.md` (task 004) and is a hard constraint on
task 005's harness. `[ -z "$(trap -p INT)" ]` is the detection idiom if a test needs to assert the
precondition.

## 4. The shim contract

### Path, name, interpreter, mode

`docker/rootfs/usr/local/bin/sandbox-exec-shim`, installed at `/usr/local/bin/sandbox-exec-shim`,
`#!/bin/sh`, mode `0755`. It joins the existing `chmod +x` list at `docker/Dockerfile.base:183`.
`sh` rather than `bash` because this is on the hot path of every `user-exec` and the shim needs no
bash features; measured startup difference is inside the noise (`68.5 ms` vs `71.9 ms` median for
the same `zsh -c true` through each), so the choice is about dependency surface, not speed. Mode
`0755` matters: an exec of a present-but-non-executable shim fails with **126**, not 127 (see
[stale-container fallback](#6-stale-container-fallback)).

### Pid-token passing: environment variable, not argv

`docker compose exec -e "AI_SANDBOX_EXEC_PID_FILE=<path>" … ai-sandbox /usr/local/bin/sandbox-exec-shim <caller argv…>`

The env var wins over an argv position for two reasons. It keeps `"$@"` inside the shim *exactly*
the caller's argv, with no `shift` and no chance of a first-argument collision, which is what makes
phase 5's opacity guarantee mechanical rather than careful. And it rides the same `-e` mechanism
[task 002](../phase-06-exec-transport-fidelity/002-term-forwarding.md) is already adding for `TERM`;
the two compose without interference:

```text
$ docker compose … exec -T -u zane -e TERM=xterm-256color \
    -e AI_SANDBOX_EXEC_PID_FILE=/run/ai-sandbox/exec-pids/tterm \
    ai-sandbox /usr/local/bin/sandbox-exec-shim zsh -c '…'
TERM=xterm-256color colors=256 pidfile_env=/run/ai-sandbox/exec-pids/tterm recorded=2359 self=2359
```

Note `recorded=2359 self=2359`: because the shim `exec`s, the pid it wrote **is** the final process.
Argv survives byte-exact through the shim, including ai-sandbox's own flags, `--`, and embedded
spaces:

```text
$ … sandbox-exec-shim zsh -c 'echo "--help -q -y --json --clean --profile x --mode static"'
--help -q -y --json --clean --profile x --mode static

$ … sandbox-exec-shim zsh -c 'printf "[%s]\n" "$@"' zsh --profile x -- --json 'a b'
[--profile]
[x]
[--]
[--json]
[a b]
```

### The token

Generated host-side as `"$$-$(date +%s)-${RANDOM}"`. Uniqueness per invocation is what makes
concurrent `user-exec`s independent — verified directly: two simultaneous invocations, signalling
only the first, killed only the first:

```text
  before: 2130 zsh -c echo CONC-B …| 2131 zsh -c echo CONC-A …|
  after signalling A: 2130 zsh -c echo CONC-B …|
  A out: CONC-A|A_EXIT=143|      B out: CONC-B|B_EXIT=143|
```

The charset is restricted to `[A-Za-z0-9._-]` so the path is a single, space-free, quoting-safe path
component and argv word for both the shim's prune loop and the in-container signal helper.

### tmpfs mount point and mode

`mode=0755` — the precedent in `docker/docker-compose.isolate-config.yaml:25-27` — is **not
sufficient**, confirmed directly. `mode=1777` is the answer:

```text
--- stat, as mounted ---
/run                                   755 root:root directory
/run/ai-sandbox                        755 root:root directory     <- parent Docker creates implicitly
/run/ai-sandbox/exec-pids              1777 root:root directory
/run/ai-sandbox/probe-0755             755 root:root directory

=== write as HOST_USER (zane) ===
WRITE OK   /run/ai-sandbox/exec-pids  -> 644 zane:zane
sh: cannot create /run/ai-sandbox/probe-0755/user-test: Permission denied

=== write as root ===
WRITE OK   /run/ai-sandbox/exec-pids  -> 644 root:root
WRITE OK   /run/ai-sandbox/probe-0755 -> 644 root:root
```

The implicit parent `/run/ai-sandbox` is created `0755 root:root`, which is traversable by everyone,
so nothing extra is needed there. `/run` itself is a plain image directory (`755 root:root`, no
tmpfs) in the ai-sandbox image, so the mount declaration is genuinely required — the shim cannot
just write into `/run` as `${HOST_USER}`.

**The declaration goes in the base `docker/docker-compose.yaml`, and merging is safe.** `tmpfs:`
lists **append** across merged compose files rather than replacing — verified, because a silent
replacement by the (default-on) isolate-config overlay would have disabled signal forwarding in the
default composition:

```text
$ docker compose -f base.yaml -f overlay.yaml config
    tmpfs:
      - /run/ai-sandbox/exec-pids:mode=1777
      - /run/ai-sandbox/config-overlay:mode=0755

$ … exec -T ai-sandbox sh -c 'mount | grep ai-sandbox'
tmpfs on /run/ai-sandbox/config-overlay type tmpfs (rw,…,mode=755)
tmpfs on /run/ai-sandbox/exec-pids type tmpfs (rw,…)
```

Do **not** set an explicit `size=`. The default is generous (`20G`, `5,125,582` inodes on this host)
and a full pid tmpfs would start failing shim writes; the prune below is the bound, not a quota.

`docker/Dockerfile.base` should additionally bake the directory (`mkdir -p /run/ai-sandbox/exec-pids
&& chmod 1777 …`) so the shim still records a pid if the image is ever run without the base compose
file. The tmpfs stays authoritative — it is what makes the directory volatile per container start.

### Pid-file lifecycle

The pid file cannot clean itself up: the shim `exec`s, so nothing of the shim survives to run an
exit hook. Three mechanisms, in order of how much they cost:

1. **Host removal, only when a signal channel was already opened.** The `EXIT` trap runs
   `docker compose exec -T -u root ai-sandbox rm -f "<pidfile>"` **only** if a signal was actually
   forwarded during this invocation. Making it unconditional would add a full `docker compose exec`
   round trip (median `71.8 ms`, versus `51.0 ms` for a plain `docker exec`) to every single
   `user-exec` — a ~17 % tax on the ~420 ms end-to-end call, paid to delete 4 bytes.
2. **Opportunistic prune in the shim.** Before recording, if the directory holds more than 64
   entries, sweep it: read each file, and batch-`rm` every entry whose recorded pid is not alive
   (`kill -0`) or whose content is not a plain integer. Measured at ~12 ms with 500 stale entries
   (`46.6 ms` → `58.6 ms` for the same call), and zero cost below the threshold. Verified end to end:
   `before=121` → `after=1`.
3. **Container lifetime.** The tmpfs is per-container and vanishes on recreate, so nothing survives
   a rebuild.

The sticky bit is a deliberate, documented limitation of mechanism 2: a `user-exec` shim cannot
delete a `root-exec` leftover and vice versa. Verified in both directions —

```text
=== sticky-bit cross-user delete (zane tries to remove a root-owned file) ===
rm: cannot remove '/run/ai-sandbox/exec-pids/root-test': Operation not permitted

=== prune scoping ===
after a ROOT prune:                        518 files -> 19
after a ZANE prune of zane-owned files:    319 files -> 20
```

— so each identity prunes its own and root prunes everything. That is the right trade: dropping the
sticky bit (`mode=0777`) would let any in-container process delete a *live* pid file and silently
disable signal forwarding for a running session.

Every recording failure path degrades silently and still runs the command, verified individually
(unwritable directory, non-existent parent, `0755` directory, no token at all):

```text
-- unwritable pid dir (graceful, silent) --      ran-anyway      exit=0
-- pid dir mounted 0755 (unwritable by zane) --  ran-anyway-2    exit=0
-- no token at all --                            no-token-ok     exit=0
-- no argv --                                    sandbox-exec-shim: no command given    exit=2
```

### Retry policy for a signal that arrives before the pid is written

**The bounded retry runs inside the container, in the same single `docker compose exec` that
delivers the signal.** This is the key structural decision: the pid file lives in the container, so
a host-side polling loop would cost one ~72 ms round trip per poll, whereas an in-container loop
polls at 20 ms granularity for the price of one round trip.

Bound: 100 iterations × `sleep 0.02` ≈ 2 s of polling. In practice the file is already there — the
delivery exec's own startup latency is longer than the launch exec's:

```text
run 1: elapsed=206ms rc=0 res=[SIGNALLED pid=691 attempts=1] client_exit=143
run 2: elapsed= 87ms rc=0 res=[SIGNALLED pid=711 attempts=0] client_exit=143
run 3: elapsed=117ms rc=0 res=[SIGNALLED pid=729 attempts=1] client_exit=143
run 4: elapsed= 93ms rc=0 res=[SIGNALLED pid=747 attempts=0] client_exit=143
run 5: elapsed=115ms rc=0 res=[SIGNALLED pid=767 attempts=1] client_exit=143
```

With an artificially slowed shim (pid written 1.5 s late) and SIGTERM at t=0.2 s, the loop bridges
the gap correctly — 1.65 s from signal to wrapper exit, exit `143`, no orphan. Exhaustion is bounded
and reports itself: `rc=5 elapsed=2.73s`, on which the host emits a warning and returns whatever
status the client ultimately produces. It never hangs and never hard-fails.

One further window the host must close itself: a signal arriving between trap installation and the
background launch would otherwise be swallowed. The handler records it in `_exec_pending_sig` when
`_exec_child` is still empty, and `launch_exec` replays it immediately after `_exec_child=$!`.

## 5. Delivery semantics

**Resolved: target the process group. Cost is one `docker compose exec` (~72 ms) per signal
delivered, not per invocation.**

The exec'd process is a session and process-group leader in both the TTY and non-TTY cases
(`pid == pgid == sid`), so `kill -<sig> -<pid>` against the recorded pid is always valid:

```text
=== WITHOUT tty (-T) ===                  === WITH tty ===
  PID  PPID  PGID   SID TT                  PID  PPID  PGID   SID TT
  587     0   587   587 ?                   595     0   595   595 pts/0
recorded=587                              recorded=595
```

Targeting the bare pid is not good enough, because the caller's command routinely forks — the
motivating `zsh -c '…; sleep …; …'` shape does exactly this — and killing only the shell leaves the
child running, reparented to pid 1. That is the orphan this phase exists to eliminate:

```text
--- kill -TERM <pid> only (recorded pid=604) ---
  604     0   604 Ss   zsh -c echo MARKER; sleep 300; …
  610   604   604 S    sleep 300
after kill:
  610     1   604 S    sleep 300        <- orphaned: ppid now 1

--- kill -TERM -<pid> (process group) (recorded pid=635) ---
  635     0   635 Ss   zsh -c echo MARKER; sleep 300; …
  641   635   635 S    sleep 300
after kill:
  (both gone)
```

The delivery form keeps a `|| kill -<sig> "<pid>"` fallback for the case where the recorded pid
somehow is not a group leader, and returns a distinct status when there was nothing alive to signal.

Round-trip costs, medians over 10 runs against a warm container:

| Call | Median |
| --- | --- |
| `docker exec … true` | 51.0 ms |
| `docker compose … exec -T … true` | 71.8 ms |
| `docker compose … exec -T … kill -0 1` | 72.7 ms |
| `docker compose … exec -T … test -x <shim>` (rejected pre-probe) | 70.4 ms |
| `docker inspect -f '{{index .Config.Labels …}}'` (chosen pre-check) | 14.5 ms |

Use `docker compose … exec`, not a bare `docker exec` against `sandbox_container_name()`, despite the
~20 ms difference: consistency with every other compose call in the dispatch arm is worth more than
20 ms on a path that only runs when a signal is actually delivered.

**`</dev/null` on the delivery exec is mandatory, not defensive.** Without it, the forwarding exec
attaches the caller's stdin and eats bytes destined for the real command:

```text
### does a -T forwarding exec consume bytes from a PIPE stdin? ###
  without </dev/null: host saw remainder=[BBBB]        <- AAAA was swallowed
  with    </dev/null: host saw remainder=[AAAABBBB]
```

### Which signals get forwarded, and what the target does with them

`INT`, `TERM`, `HUP`, `QUIT`, all unconditionally. The wrapper is a transport: it delivers
faithfully and the in-container process decides. Two observed consequences worth knowing before
writing assertions — under a PTY, a forwarded `SIGQUIT` did **not** end `zsh -c` (zsh survived; only
its `sleep` child died, and the command ran to completion with exit `0`), and a forwarded `SIGHUP`
produced exit `1` under a PTY and `129` without one. Neither is a defect.

## 6. Stale-container fallback

**Resolved: primary detection by image label, mandatory backstop by exit code plus pid-file absence.
Never hard-fail.**

This is the phase's biggest upgrade hazard: `user-exec` does not recreate containers, so a container
still running a pre-shim image would otherwise fail every call. Confirmed shape of that failure:

```text
=== exec a MISSING shim path (pre-shim/stale container) ===
user=zane  flags=-T  exit=127  [OCI runtime exec failed: exec failed: unable to start container
                                process: exec: "/usr/local/bin/sandbox-exec-shim": stat …: no such
                                file or directory]

=== control - a real command that itself exits 127 ===
exit=127  [zsh:1: command not found: no-such-command-xyz]

=== shim present but NOT executable ===
exit=126  [OCI runtime exec failed: … permission denied]
```

Exit code alone is ambiguous — `127` is in the regression matrix as a legitimate user outcome — and
`126` must be covered too. Two mechanisms, both cheap:

1. **Primary: an image label.** `docker/Dockerfile.base` gains `LABEL ai.sandbox.exec-shim="1"`
   alongside the rootfs copy. A container inherits its image's labels, so the host reads it with one
   `docker inspect -f '{{index .Config.Labels "ai.sandbox.exec-shim"}}' "$(sandbox_container_name)"`
   at **14.5 ms** — no container round trip, no OCI error text in the user's stderr, and no wasted
   failed exec. When the label is absent, skip the shim entirely, warn once, and run today's path.
   This label is inert to `running_config_matches()` (`src/utils.sh:821`), which compares an explicit
   list of `ai.sandbox.*` labels not including this one — so adding it does **not** trigger a
   recreate prompt.
2. **Mandatory backstop.** If the exec returns `126` or `127` **and** the pid file does not exist,
   the shim never ran, so re-running is safe (the command had no chance to take effect) — warn and
   re-run without the shim. A genuine user `126`/`127` always leaves a pid file behind, which is what
   makes the discriminator exact. Verified both ways:

   ```text
   ### stale-container fallback, end to end (shim path absent) ###
   OCI runtime exec failed: … no such file or directory
   ai-sandbox: warning: this instance is running an image built before the exec signal shim; …
   ran-anyway
     exit=7
     trace=HOST-WAIT 127 sig_fired=0|HOST-FALLBACK engaged|HOST-WAIT 7 sig_fired=0|HOST-EXIT 7

   ### a genuine user 127 must NOT be mistaken for a missing shim ###
   zsh:1: command not found: no-such-command-xyz
     exit=127
     trace=HOST-WAIT 127 sig_fired=0|HOST-EXIT 127        (no HOST-FALLBACK)
   ```

The rejected alternative was an unconditional pre-probe (`docker compose exec -T -u root ai-sandbox
test -x <shim>`) at 70.4 ms on **every** `user-exec`; the label check does the same job at a fifth of
the cost.

The backstop's one cosmetic cost: on the label-missing-but-somehow-reached path the OCI runtime's own
error text reaches the user's stderr before the warning. That is acceptable, and with the label
check in place it should never be seen in practice.

## 7. Pid-file integrity: invocation binding and symlink safety

**Added by [task 006](../phase-06-exec-transport-fidelity/006-harden-pid-file-rendezvous.md),
after the phase-boundary security review, and resolved empirically against a live container on
2026-09-05. This section is normative and supersedes the pid-file record format and the delivery /
backstop bodies shown in the task-003/004 reference implementations below, which predate it.**

### What was wrong

The rendezvous the sections above settle is a *path plus a number* in a world-writable directory
(`mode=1777`, §4), read back by a helper that always runs `-u root` (§5). Nothing bound either half
to the invocation that created it, which gave two independent gaps:

1. **No invocation binding.** Any co-resident process sharing the exec session's uid could overwrite
   an existing pid file with a number of its choosing — ordinary same-owner write permission, no
   race. The next forwarded signal then became `kill -<sig> -<attacker-chosen-pgid>` executed *by
   root*, which is a privilege escalation, not merely a misdirected signal: it reaches process
   groups the attacker could not signal itself.
2. **No symlink/TOCTOU protection.** `printf … > "${_pid_file}"` follows symlinks. Under `root-exec`
   the shim is root, so a pre-placed symlink turned the record into a root-privileged
   create-or-truncate of an attacker-chosen file. Independently, the always-root read side
   (`read` in the delivery helper, `test -e` in the 126/127 backstop) followed the same class of
   symlink into a root-privileged open of an arbitrary path.

Plus one reporting gap: the host swallowed helper exit `3`, so a delivery defeated by either gap was
indistinguishable from one that succeeded.

### The record: `<pid> <start-time>`

The shim reads its own start time — `/proc/<pid>/stat` field 22, clock ticks since boot — and writes
`<pid> <start-time>`. The field is assigned by the kernel at fork and **survives `execve`**, which is
what makes it usable here: the shim records before it `exec`s, and the value still describes the
process the caller actually ran. Verified directly, by having the exec'd command report its own
identity and compare:

```text
$ … -e AI_SANDBOX_EXEC_PID_FILE=$P sandbox-exec-shim sh -c 'cat $P; echo self=$$ …'
29 238821812
self=29
```

Parsing is `${line##*') '}` and then field 20, **not** `awk '{print $22}'`: `comm` (field 2) is
parenthesized and may itself contain spaces and `)`, and awk gets that wrong where the
last-`') '` split does not:

```text
/proc/N/stat: 10 (we (ird) sh) S 1 1 1 0 -1 … 238792174 …
  last-') ' split -> 238792174   (correct)
  awk '{print $22}' -> 1         (wrong)
```

`set --` inside a shell function replaces only that function's own positional parameters, so the
shim can split the stat line without disturbing the `"$@"` it is about to `exec` — confirmed under
dash, which is what `/bin/sh` is in this image.

### The guards, and what each one is for

Write side (the shim):

- Skip recording entirely, **loudly**, if anything already occupies the path (`-e` or `-L`). The
  host mints a fresh path per invocation, so an occupied one is never legitimate. This is the shim's
  only warning; every other recording failure stays silent and still runs the command, per §4.
- Write under `set -C` (noclobber ⇒ `O_EXCL`), which closes the window between that test and the
  write and refuses a symlink rather than following it. Verified against a live symlink, a *dangling*
  symlink, and a pre-existing regular file — all three refused, target and content untouched, while
  a fresh path still writes.
- The prune loop sweeps symlinks and non-regular entries without reading them, and reads the record
  as two fields (a single-variable `read` would take the whole `<pid> <start-time>` line and mark
  every *live* entry stale).

Read side (the delivery helper, `AI_SANDBOX_EXEC_SIGNAL_HELPER`) — in order:

| Check | Why |
| --- | --- |
| `[ -L ]`, then regular-file | As root, following a planted symlink is an arbitrary-file read |
| `<pid> <start-time>`, both numeric | A bare pid is a pre-hardening record; refuse rather than trust it |
| `pid > 1` | `kill -<sig> -1` means *every process I can signal*: a forged `1` would turn one Ctrl-C into a container-wide kill |
| `/proc/<pid>` start time equals the record | The invocation binding proper; also closes the recycled-pid window §2 listed as a residual risk |
| process uid equals the **pid file's** uid | The escalation bound (below) |

The last check is the one that actually stops gap 1, and it is worth being explicit about why the
start time alone does not: `/proc` is world-readable, so an attacker can read the start time of *any*
process and forge a perfectly well-formed `<pid> <start-time>` pair for a process it does not own.
What it cannot do is make the kernel say that process is *its own*. Since delivery is `-u root` by
settled contract (§5) — the cheap fix of delivering as the exec user was considered and is out of
scope — the helper re-imposes that privilege bound in software: a `${HOST_USER}`-owned pid file can
only ever cause a `${HOST_USER}`-owned process group to be signalled, which is exactly what that user
could have done directly. Verified both ways against a live container: a user-owned pid file naming a
root-owned process is refused and the root process survives; an untampered record still delivers.

The 126/127 backstop gets its own probe script (`AI_SANDBOX_EXEC_PID_FILE_PROBE`) for the same
reason, because its answer decides whether the caller's command is run a **second** time: a bare
root `test -e` follows a planted symlink and would report "absent" for a command that did run —
a silent double execution. Its answers are `0` regular file present / `1` absent / `2` present but
not a regular file, and `2` produces a warning and no re-run.

### Exit codes and what the operator sees

| Code | Meaning | Host behavior |
| --- | --- | --- |
| 0 | delivered | silent |
| 3 | record failed verification (malformed, forged, or start-time/uid mismatch) | **warns**, naming tampering as a possible cause |
| 4 | nothing alive left to signal | silent — a process that finished first is a normal race |
| 5 | pid file never appeared within the bound | warns (unchanged) |
| 6 | pid-file path is not a regular file | **warns**, naming the path |

3 and 6 are new warnings. Before them, a signal defeated by tampering looked exactly like one that
was delivered — which is the whole reason a `4`-style silent path is *not* acceptable for them.

### Version skew: the label carries a protocol version

`LABEL ai.sandbox.exec-shim` moves from `"1"` to `"2"`, and `AI_SANDBOX_EXEC_SHIM_LABEL_VALUE`
(`src/utils.sh`) must move with it whenever the record format changes again. This matters because
`user-exec` does not recreate containers (§6): a container still running a `"1"` image writes bare
pids, which this helper correctly refuses, and without the bump every forwarded Ctrl-C on such a
container would produce a tampering warning the user cannot act on. With it, that container takes the
already-designed pre-shim path instead — today's direct exec plus the actionable "rebuild and
restart" warning.

### Residual risks specific to this hardening

- **A same-uid attacker can still misdirect a signal within its own uid.** It can delete its own
  session's pid file (sticky bit permits the owner) and substitute a valid record for another process
  group it owns. The result is a lost forwarding channel and a signal delivered to a group the
  attacker was already entitled to signal itself — a denial of forwarding, not an escalation.
- **A residual TOCTOU remains on the read side.** The `-L`/regular-file test and the subsequent
  `read` are separate syscalls; POSIX `sh` has no `O_NOFOLLOW` open. Winning that window requires
  same-uid write access to the directory *and* precise timing against a single ~72 ms exec, and it
  buys only what the bullet above already grants.
- **Group members that changed uid.** The uid check binds the process *group leader*. A descendant
  that gained privilege (e.g. through `sudo`) is still in that group and would receive the signal.
  Unchanged from the pre-hardening behavior, and inherent to process-group delivery.
- **The helper fails closed if `stat` is missing.** Reading the pid file's owner uid needs one
  external `stat -c %u`; if it were unavailable the helper refuses (exit 3) rather than skipping the
  check. Acceptable in a fixed Ubuntu-derived image, and the integration suite exercises it.
- **Recording depends on a readable `/proc`.** If the start time cannot be read the shim records
  nothing at all rather than falling back to a bare pid — forwarding degrades to the exit-5 warning
  instead of silently reverting to the unverifiable format.

## Reference implementations

The two blocks below are the task-003/004 originals as they stood when this spike concluded. They
are retained for the rationale embedded in them; where they conflict with
[§7](#7-pid-file-integrity-invocation-binding-and-symlink-safety) — the pid-file record format, the
delivery helper body, and the backstop's `test -e` — §7 is the contract.

Both are shellcheck-clean under the version `make lint` uses (`shellcheck 0.11.0`) and were the exact
artifacts the final validation below ran against. The shim needs no Makefile change to be linted:
`SDLC_EXTLESS_SHELL_FILES` (`make/15-dynamic-resources.mk`) already picks up any extensionless file
whose first line is a `sh`/`bash`/`dash`/`ash`/`ksh` shebang, independent of the on-disk executable
bit, so `docker/rootfs/usr/local/bin/sandbox-exec-shim` enters `make lint`'s scope automatically —
which also means a shellcheck finding there will fail the build.

### `docker/rootfs/usr/local/bin/sandbox-exec-shim`

```sh
#!/bin/sh
# sandbox-exec-shim -- record this process's own pid, then exec the caller's
# argv unmodified.

PID_DIR=/run/ai-sandbox/exec-pids
PRUNE_THRESHOLD=64

if [ "$#" -eq 0 ]; then
    echo 'sandbox-exec-shim: no command given' >&2
    exit 2
fi

_pid_file="${AI_SANDBOX_EXEC_PID_FILE:-}"

case "${_pid_file}" in
    "${PID_DIR}"/?*)
        _n=0
        for _f in "${PID_DIR}"/*; do
            [ -e "${_f}" ] || break
            _n=$((_n + 1))
        done
        if [ "${_n}" -gt "${PRUNE_THRESHOLD}" ]; then
            _stale=''
            for _f in "${PID_DIR}"/*; do
                [ -f "${_f}" ] || continue
                _p=''
                read -r _p 2>/dev/null < "${_f}" || _p=''
                case "${_p}" in
                    '' | *[!0-9]*) _stale="${_stale} ${_f}" ; continue ;;
                esac
                kill -0 "${_p}" 2>/dev/null || _stale="${_stale} ${_f}"
            done
            if [ -n "${_stale}" ]; then
                # shellcheck disable=SC2086 # deliberate: _stale is a space-separated
                # path list built from PID_DIR entries, whose names the host
                # restricts to [A-Za-z0-9._-] -- no element can contain a space.
                rm -f -- ${_stale} 2>/dev/null || :
            fi
        fi
        printf '%s\n' "$$" 2>/dev/null > "${_pid_file}" || :
        ;;
    *)
        : # no token, or a path outside PID_DIR: run unrecorded rather than fail
        ;;
esac

exec "$@"
```

Note the `2>/dev/null` **before** the output redirection on the `printf`: redirections apply left to
right, so putting it after would let the shell's own "cannot create" message reach the caller's
stderr when the pid directory is unwritable.

### Host side (helpers in `src/utils.sh`, called from `src/index.sh`'s forwarding-verb arm)

```bash
AI_SANDBOX_EXEC_SHIM='/usr/local/bin/sandbox-exec-shim'
AI_SANDBOX_EXEC_PID_DIR='/run/ai-sandbox/exec-pids'
AI_SANDBOX_EXEC_SHIM_LABEL='ai.sandbox.exec-shim'
AI_SANDBOX_EXEC_SIGNAL_RETRIES=100

# In-container signal delivery, in ONE `docker compose exec` round trip:
# bounded wait for the shim's pid file, then deliver <sig> to the recorded
# process GROUP (falling back to the bare pid). Exit 0 delivered / 3 malformed
# pid file / 4 nothing alive to signal / 5 pid file never appeared in time.
# shellcheck disable=SC2016 # this body is expanded by the in-container /bin/sh, not here
AI_SANDBOX_EXEC_SIGNAL_HELPER='f=$1; sig=$2; lim=$3; i=0
while [ "$i" -lt "$lim" ]; do
  if [ -s "$f" ]; then
    read -r p < "$f" || exit 3
    case "$p" in "" | *[!0-9]*) exit 3 ;; esac
    kill -"$sig" "-$p" 2>/dev/null || kill -"$sig" "$p" 2>/dev/null || exit 4
    exit 0
  fi
  sleep 0.02
  i=$((i + 1))
done
exit 5'

_exec_pid_file=''
_exec_child=''
_exec_sig_fired=0
_exec_pending_sig=''
_exec_channel_used=0
_exec_client_lost=0

function new_exec_pid_file() {
    printf '%s/%s-%s-%s\n' "${AI_SANDBOX_EXEC_PID_DIR}" "$$" "$(date +%s)" "${RANDOM}"
}

function container_has_exec_shim() {
    local v
    v="$(docker inspect -f "{{index .Config.Labels \"${AI_SANDBOX_EXEC_SHIM_LABEL}\"}}" \
        "$(sandbox_container_name)" 2>/dev/null || true)"
    [ "${v}" = "1" ]
}

function warn_no_exec_shim() {
    echo "ai-sandbox: warning: this instance is running an image built before the exec signal shim; signals sent to ai-sandbox will not reach the in-container process. Run 'ai-sandbox ${SANDBOX_NAME} build' and restart the instance to restore signal forwarding." >&2
}

function forward_exec_signal() {
    local sig="$1" rc=0
    if [ -z "${_exec_child}" ]; then
        # Signalled between trap installation and launch: replay it once the
        # child exists rather than swallowing it.
        _exec_pending_sig="${sig}"
        return 0
    fi
    _exec_sig_fired=1
    _exec_channel_used=1
    # </dev/null is mandatory, not defensive: without it this exec attaches the
    # caller's stdin and swallows bytes destined for the real command.
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
        sh -c "${AI_SANDBOX_EXEC_SIGNAL_HELPER}" sh \
        "${_exec_pid_file}" "${sig}" "${AI_SANDBOX_EXEC_SIGNAL_RETRIES}" \
        </dev/null >/dev/null 2>&1 || rc=$?
    if [ "${rc}" -eq 5 ]; then
        echo "ai-sandbox: warning: ${sig} could not be delivered; the in-container process did not record a pid in time." >&2
    fi
}

function cleanup_exec_pid_file() {
    [ "${_exec_channel_used}" -eq 1 ] || return 0
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
        rm -f "${_exec_pid_file}" </dev/null >/dev/null 2>&1 || true
}

# Background the compose exec with stdin explicitly preserved. A bare `&` would
# get bash's job-control-off /dev/null stdin, which breaks every interactive
# user-exec ("cannot attach stdin to a TTY-enabled container") and silently
# empties piped stdin.
function launch_exec() {
    local user="$1" shim="$2"
    shift 2
    # Bash 3.2 under `set -u` throws on "${arr[@]}" for an empty array, hence
    # the "${arr[@]+"${arr[@]}"}" idiom already used at src/index.sh:645.
    local -a shim_args=()
    local -a shim_word=()
    if [ -n "${shim}" ]; then
        shim_args=(-e "AI_SANDBOX_EXEC_PID_FILE=${_exec_pid_file}")
        shim_word=("${shim}")
    fi
    exec 3<&0
    docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec \
        -u "${user}" \
        "${shim_args[@]+"${shim_args[@]}"}" \
        ai-sandbox "${shim_word[@]+"${shim_word[@]}"}" "$@" <&3 &
    _exec_child=$!
    if [ -n "${_exec_pending_sig}" ]; then
        local pending="${_exec_pending_sig}"
        _exec_pending_sig=''
        forward_exec_signal "${pending}"
    fi
}

# Wait for the backgrounded client, re-waiting across trap interruptions so the
# child's real status -- not 128+sig -- is what propagates.
function supervise_exec() {
    local status=0
    while :; do
        _exec_sig_fired=0
        status=0
        wait "${_exec_child}" || status=$?
        [ "${_exec_sig_fired}" -eq 1 ] || break
        # A trap-interrupted wait never reaps. If the client is still alive the
        # status is 128+sig and we must wait again; if it is gone (e.g. a
        # process-group signal hit it too) the status we have is the real one.
        if ! kill -0 "${_exec_child}" 2>/dev/null; then
            _exec_client_lost=1
            break
        fi
    done
    return "${status}"
}

function forward_exec() {
    local user="$1"
    shift
    local shim="${AI_SANDBOX_EXEC_SHIM}" status=0
    _exec_pid_file="$(new_exec_pid_file)"

    if ! container_has_exec_shim; then
        warn_no_exec_shim
        shim=''
    fi

    trap 'forward_exec_signal INT' INT
    trap 'forward_exec_signal TERM' TERM
    trap 'forward_exec_signal HUP' HUP
    trap 'forward_exec_signal QUIT' QUIT
    trap 'cleanup_exec_pid_file' EXIT

    launch_exec "${user}" "${shim}" "$@"
    supervise_exec || status=$?

    # Backstop for a container whose image label claims a shim it does not
    # have: the OCI runtime fails the exec with 126/127 before the shim runs,
    # so no pid file exists. A command that genuinely exits 126/127 always
    # leaves one behind.
    if [ -n "${shim}" ] && { [ "${status}" -eq 127 ] || [ "${status}" -eq 126 ]; }; then
        if ! docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} exec -T -u root ai-sandbox \
                test -e "${_exec_pid_file}" </dev/null >/dev/null 2>&1; then
            warn_no_exec_shim
            launch_exec "${user}" '' "$@"
            status=0
            supervise_exec || status=$?
        fi
    fi

    return "${status}"
}
```

`_exec_client_lost` is set but not consumed above. It is the hook for an **optional** refinement:
when a process-group signal killed the compose client out from under the `wait`, the host has lost
the channel it was observing the container process through, and can spend one more in-container
round trip confirming the process is actually gone before returning. It was measured as unnecessary
in every probe — a forwarded process-group signal always had already killed the target by the time
the wrapper returned — so it is offered as a refinement, not a requirement.

## Final validation of the whole design

Against a container built from a `Dockerfile` carrying the shim, the `chmod +x`, the baked `1777`
directory, and `LABEL ai.sandbox.exec-shim="1"`, with the base-compose `tmpfs` declaration:

```text
--- exit-status matrix ---
  0 exit=0 | 1 exit=1 | 7 exit=7 (stdout/stderr distinct) | 42 exit=42 | 255 exit=255
  127 exit=127 | 130 exit=130 | 137 exit=137

--- interactive PTY fidelity ---
fd0=tty fd1=tty fd2=tty ; stty size 30 100

--- piped stdin ---
read=[piped-payload]

--- in-band Ctrl-C under a PTY ---
^CGOT-SIGINT-count=1
FINAL-count=1

--- WITH PTY, out-of-band signals ---
  SIGINT->pid    ===PTYRUN-EXIT=130===  survivors=(none)
  SIGTERM->pid   ===PTYRUN-EXIT=143===  survivors=(none)
  SIGINT->pgrp   ===PTYRUN-EXIT=130===  survivors=(none)
  SIGTERM->pgrp  ===PTYRUN-EXIT=143===  survivors=(none)

--- WITHOUT PTY (launcher with job control on) ---
  SIGINT->pid    EXIT=130  survivors=(none)
  SIGTERM->pid   EXIT=143  survivors=(none)
  SIGINT->pgrp   EXIT=130  survivors=(none)
  SIGTERM->pgrp  EXIT=143  survivors=(none)
  SIGHUP->pid    EXIT=129  survivors=(none)
```

`survivors` is a `ps -eo pid,ppid,stat,args` grep inside the container for both the marker command
and `<defunct>`. Every one of the nine signal cases — including the three that Q3 recorded as broken
(SIGINT to the pid, SIGTERM to the pid, SIGINT to the process group) — leaves nothing behind.

## Constraints tasks 003, 004, and 005 must honor

- **003** — shim at `docker/rootfs/usr/local/bin/sandbox-exec-shim`, `#!/bin/sh`, added to the
  `chmod +x` list at `docker/Dockerfile.base:183`; `LABEL ai.sandbox.exec-shim="1"` and the baked
  `mkdir -p /run/ai-sandbox/exec-pids && chmod 1777` in the same layer;
  `- /run/ai-sandbox/exec-pids:mode=1777` under `tmpfs:` in the **base** `docker/docker-compose.yaml`,
  with no `size=`.
- **004** — `-e` flags precede the `ai-sandbox` service name (same requirement task 002 has);
  `exec 3<&0` / `<&3 &`; unconditional `INT`/`TERM`/`HUP`/`QUIT` traps with **no** TTY gate;
  process-group delivery; `</dev/null` on every forwarding exec; label pre-check plus the
  `126`/`127`-with-no-pid-file backstop; the re-wait loop guarded by `kill -0` on the client.
- **005** — three harness constraints, each of which will otherwise produce a false failure:
  1. **SIGINT cases must not launch `ai-sandbox` as a bare `&` background job** from a non-interactive
     shell. Use `set -m` in the launching shell, or a PTY. SIGTERM/SIGHUP cases are unaffected.
     `[ -z "$(trap -p INT)" ]` detects the bad precondition.
  2. **A process-group signal requires the wrapper to actually be a group leader** — again `set -m`,
     otherwise `kill -INT -<pid>` fails with ESRCH and the test silently proves nothing.
  3. **Do not assert that a forwarded SIGQUIT terminates `zsh -c`** — it does not, and a forwarded
     SIGHUP yields `1` under a PTY and `129` without one. Assert delivery and the absence of orphans,
     not a specific disposition the target chooses.
  Poll for the in-container process to disappear with a bounded timeout, as the task already
  requires; the `ps … | grep <marker>` check should also match `<defunct>` so a reaping failure is
  not mistaken for success.

## Alternative evaluated and not adopted

The shim's shape was fixed by the phase before this spike, and it stays the contract above. One
alternative was nonetheless measured, because it would remove the entire stale-container hazard, and
the manager should see the data.

**Discover the pid from `/proc/*/environ` instead of a shim-written file.** The host passes a token
with `-e AI_SANDBOX_EXEC_TOKEN=<tok>` and the in-container helper finds the process whose environment
carries it. No shim, no tmpfs, no pid file, no cleanup, and — decisively — **no rebuild required**,
so a container running any existing image would gain signal forwarding immediately and section 6
would not need to exist.

It works, but only with a constraint worth recording: the discovery exec must run **as the same user
as the target**, because Docker's default exec capability set has no `CAP_SYS_PTRACE`, so even root
cannot read another user's `environ`:

```text
$ docker exec -u root <ctr> sh -c 'tr "\0" "\n" < /proc/1726/environ'
sh: 1: cannot open /proc/1726/environ: Permission denied

$ docker exec -u root <ctr> sh -c 'grep -E "^Cap(Eff|Bnd)" /proc/self/status'
0x00000000a80425fb = cap_chown,cap_dac_override,cap_fowner,cap_fsetid,cap_kill,cap_setgid,
cap_setuid,cap_setpcap,cap_net_bind_service,cap_net_raw,cap_sys_chroot,cap_mknod,
cap_audit_write,cap_setfcap        <- no cap_sys_ptrace, no cap_dac_read_search

$ docker exec -u zane <ctr> sh -c '…scan /proc/[0-9]*/environ for the token…'
match pid=1864
  /proc scan via docker exec: median=47.9ms
```

That is a small change to the delivery user (`-u ${HOST_USER}` for `user-exec`, `-u root` for
`root-exec`, matching the launching exec either way), and no worse on latency. Its costs are an
O(processes) scan rather than an O(1) file read (mitigable with a single `grep -la` over
`/proc/[0-9]*/environ`), and having to pick the group leader out of the matches since children
inherit the token. Token exposure is unchanged — the shim design already passes its token as an
environment variable readable by any same-uid process.

**Not adopted here** because the phase settled the shim shape deliberately and tasks 003/004 are
written against it. Flagged for the manager as a possible simplification if the stale-container
risk is judged more expensive than the shim.

## Residual risks and known limits

- **`ai-sandbox … user-exec … &` cannot honor SIGINT**, for reasons entirely outside `ai-sandbox`'s
  control ([the SIG_IGN inheritance case](#the-one-case-where-sigint-genuinely-cannot-be-forwarded)).
  SIGTERM is the reliable out-of-band abort for a supervisor that launches this way.
- **A `root-exec` pid file cannot be pruned by a `user-exec` shim** (sticky bit), so a container that
  only ever runs `user-exec` accumulates root-owned leftovers until it is recreated. Bounded and
  harmless at 4 bytes each on a 20 GB tmpfs.
- **The fallback re-run assumes the failed exec had no effect.** True for `126`/`127` from the OCI
  runtime, because the process never started — but it does mean the OCI error text reaches the user's
  stderr before the warning on that path.
- **Signalling a recycled container pid** was theoretically possible in the microseconds between the
  command finishing and the trap handler running. Closed by the `<pid> <start-time>` binding in
  [§7](#7-pid-file-integrity-invocation-binding-and-symlink-safety): a recycled pid has a different
  start time, so the helper refuses instead of signalling the wrong process. The refusal is reported
  (exit 3), not silent — it is indistinguishable at the helper from deliberate tampering.
- **The pid-file rendezvous carries its own residual risks** now that it verifies rather than
  trusts; they are listed in [§7](#residual-risks-specific-to-this-hardening) rather than repeated
  here.
- **The rig bypassed s6-overlay** (`entrypoint: []`) to avoid the firewall sidecar. Nothing measured
  here depends on s6, but the in-container process's parent is pid 1 either way, and the real image's
  `/init` reaps — the `init: true` substitution reproduced that. Task 005's integration coverage is
  what exercises the real boot path.
