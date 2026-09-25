#!/usr/bin/env node
'use strict';

// profile-installer.js — the boundary between profile YAML and the bash launcher.
//
// Given one or more profile names, this script:
//   1. resolves each name through the discovery order,
//   2. composes the profiles per the merge rules,
//   3. validates paths / required_env / capability fragments,
//   4. computes a deterministic composition hash, and
//   5. writes three sentinel-delimited output blocks to stdout for bash to consume.
//
// Canonical references:
//   docs/ai-sandbox-profiles-spec.md  ("The profile-installer.js Node script")
//   plan/phase-02-foundation/002-profile-installer.md
//
// This script runs in the HOST Node environment, never inside the container.
// It uses only Node built-ins plus js-yaml.
//
// ---------------------------------------------------------------------------
// Output-block sentinels (CONTRACT — Task 004 parses these exactly).
// Define them once here; downstream parsers must match these strings byte-for-byte.
// ---------------------------------------------------------------------------
const SENTINEL = {
  envBegin: '### PROFILE_ENV ###',
  envEnd: '### END_PROFILE_ENV ###',
  pathsBegin: '### PROFILE_PATHS ###',
  pathsEnd: '### END_PROFILE_PATHS ###',
  skillsBegin: '### PROFILE_PATHS_SKILLS ###',
  hooksBegin: '### PROFILE_PATHS_HOOKS ###',
  agentsBegin: '### PROFILE_PATHS_AGENTS ###',
  jsonBegin: '### PROFILE_JSON ###',
  jsonEnd: '### END_PROFILE_JSON ###',
};

// ---------------------------------------------------------------------------
// Composition-hash recipe (CONTRACT — src/index.sh sources PROFILE_COMPOSITION_HASH
// from this script's output and MUST NOT recompute the hash).
//
//   input  = orderedDedupedProfileNames.join(':')
//            + ':'
//            + sortedCapabilities.join(':')
//   hash   = sha256(input) hex, first 8 chars
//
// The hash input contains NO wall-clock time and NO absolute paths, so it is
// stable across runs and machines. Capabilities are part of the input because
// the same profile names with different capability sets must yield different
// images (and therefore different tags).
// ---------------------------------------------------------------------------
const HASH_LENGTH = 8;

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
// js-yaml v4: yaml.load() uses DEFAULT_SCHEMA and does NOT construct arbitrary
// types — there is no unsafe object-tag execution (that was removed from the v4
// API). This is the safe loader for our simple data-only profile YAML.
const yaml = require('js-yaml');

const SCRIPT_DIR = __dirname;
const REPO_ROOT = path.resolve(SCRIPT_DIR, '..');

// Recognized top-level keys. Anything else triggers a warning (not an error).
const KNOWN_KEYS = new Set([
  'metadata',
  'mode',
  'capabilities',
  'packages',
  'setup_script',
  'plugins',
  'marketplaces',
  'enable_all_plugins',
  'skills',
  'hooks',
  'agents',
  'mounts',
  'required_env',
  'optional_env',
  'network',
]);

const STRING_LIST_FIELDS = ['packages', 'plugins', 'marketplaces', 'capabilities', 'required_env', 'optional_env'];
const OBJECT_LIST_FIELDS = ['skills', 'hooks', 'agents'];
// mounts is a distinct field class from OBJECT_LIST_FIELDS: entries have an
// optional dst (defaulting to the resolved src), a read_only flag, an
// optional flag, and their own existence rule (missing src is a hard error
// unless optional: true) — see docs/ai-sandbox-profiles-spec.md's "mounts
// (list of objects)" section. Keeping it out of OBJECT_LIST_FIELDS is also
// what keeps it out of validateAndDetectLocal()'s local-detection loop below,
// per the spec's "mounts does not participate in local detection" decision.
const MOUNT_LIST_FIELDS = ['mounts'];
const MOUNT_ENTRY_KEYS = ['src', 'dst', 'read_only', 'optional'];
const SCALAR_FIELDS = ['mode', 'setup_script'];

// Destinations ai-sandbox's own plumbing owns (SSH-agent socket / exec-pid
// tmpfs, overlay lower/upper/work storage, firewall handshake volume). A
// declared mount claiming one of these, or a strict subpath of one, would
// silently replace container-internal machinery because ${GENERATED_COMPOSE}
// is appended to COMPOSE_FILES after every base/overlay file (see
// docs/ai-sandbox-profiles-spec.md's "Reserved and skipped destinations").
//
// A declared mount that is a strict ANCESTOR of one of these (or of one of
// the two host-identity destinations below) is also rejected as an exact
// destination — never its other descendants. Docker applies nested binds
// parent before child, so a profile mounting e.g. "/run" would get its host
// directory bound first, and ai-sandbox's own reserved child mountpoints
// (such as /run/ai-sandbox/ssh-auth.sock) would then be created *inside*
// that host-controlled directory — a persistent, host-visible foothold in
// the reserved namespace. The rejected-ancestor set is derived from this
// list (see reservedDestinationBelowAncestor()), not hard-coded, so a future
// reserved prefix automatically brings its own ancestors with it.
const RESERVED_MOUNT_PREFIXES = [
  '/run/ai-sandbox',
  '/mnt/ai-sandbox',
  '/var/lib/ai-sandbox-rw',
  '/var/lib/ai-sandbox-overlay',
  '/var/lib/ai-sandbox-firewall',
];
// The two host-identity mounts are reserved only as exact destinations —
// a strict subpath (e.g. ${HOME}/.claude/plugins/x) nests normally and is a
// legitimate thing to want, per the same spec section. They are hoisted into
// homeReservedExactDestinations() below (rather than left inline in
// isReservedContainerPath()) so the at-or-under check and the ancestor check
// share one list and cannot drift apart.

// Directory symlinks the container's base image ships (docker/Dockerfile.base:
// FROM ubuntu:latest, plus the standard Debian/Ubuntu base-files FHS layout),
// as <link, target> pairs. Linux mount(2) resolves a bind-mount target through
// symlinks in *every* path component including the last, so a `dst` that is not
// textually under a reserved prefix can still land squarely on one: a mount
// declared at /var/run/ai-sandbox/x is created by runc at the real
// /run/ai-sandbox/x, stacking on top of — and shadowing — whatever ai-sandbox's
// own plumbing mounted there (the SSH-agent socket, the exec-pid tmpfs).
// Empirically confirmed against a live container in phase-07 task 007; the
// reserved-destination check below therefore compares the resolved path too,
// not only the literal one.
//
// Audited against the built image (`find / -xdev -type l` resolved to
// directories): these two are the only symlinks it ships whose target lives in
// a tree a reserved destination occupies. The rest (/bin, /sbin, /lib →
// /usr/*, /var/spool/mail → /var/mail, per-package doc and version aliases)
// point at trees no reserved destination is under and would only matter if
// RESERVED_MOUNT_PREFIXES grew into them. /var/lock aliases nothing reserved
// today; it is listed because it is the other base-files alias into /run, so
// the pair stays complete if a reserved path is ever added under /run/lock.
//
// The table must stay flat — no entry's target may sit under another entry's
// link — so that resolveContainerAliases() below needs only a single pass.
const CONTAINER_DIR_SYMLINKS = [
  ['/var/run', '/run'],
  ['/var/lock', '/run/lock'],
];

function die(message) {
  process.stderr.write(`profile-installer: ${message}\n`);
  process.exit(1);
}

function warn(message) {
  process.stderr.write(`warning: ${message}\n`);
}

function xdgConfigHome() {
  return process.env.XDG_CONFIG_HOME && process.env.XDG_CONFIG_HOME.length > 0
    ? process.env.XDG_CONFIG_HOME
    : path.join(os.homedir(), '.config');
}

function xdgCacheHome() {
  return process.env.XDG_CACHE_HOME && process.env.XDG_CACHE_HOME.length > 0
    ? process.env.XDG_CACHE_HOME
    : path.join(os.homedir(), '.cache');
}

// ---------------------------------------------------------------------------
// CLI parsing
// ---------------------------------------------------------------------------
function parseArgs(argv) {
  const opts = { mode: null, output: null, names: [] };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--mode') {
      opts.mode = argv[++i];
      if (opts.mode === undefined) die('--mode requires a value');
    } else if (arg.startsWith('--mode=')) {
      opts.mode = arg.slice('--mode='.length);
    } else if (arg === '--output') {
      opts.output = argv[++i];
      if (opts.output === undefined) die('--output requires a value');
    } else if (arg.startsWith('--output=')) {
      opts.output = arg.slice('--output='.length);
    } else if (arg === '--') {
      // remaining args are positional
      opts.names.push(...argv.slice(i + 1));
      break;
    } else if (arg.startsWith('-')) {
      die(`unknown option: ${arg}`);
    } else {
      opts.names.push(arg);
    }
  }
  if (opts.output !== null && !['env', 'paths', 'json'].includes(opts.output)) {
    die(`unknown --output value "${opts.output}" (expected one of: env, paths, json)`);
  }
  if (opts.mode !== null && !['mirror', 'static'].includes(opts.mode)) {
    die(`invalid --mode value "${opts.mode}" (expected one of: mirror, static)`);
  }
  return opts;
}

// ---------------------------------------------------------------------------
// Default-profile resolution (from config.yaml, else hardcoded [base, mirror])
// ---------------------------------------------------------------------------
function resolveDefaultProfiles() {
  const configPath = path.join(xdgConfigHome(), 'ai-sandbox', 'config.yaml');
  if (fs.existsSync(configPath)) {
    let doc;
    try {
      doc = yaml.load(fs.readFileSync(configPath, 'utf8'));
    } catch (err) {
      die(`failed to parse config "${configPath}": ${err.message}`);
    }
    if (doc && Array.isArray(doc.default_profiles) && doc.default_profiles.length > 0) {
      for (const n of doc.default_profiles) {
        if (typeof n !== 'string') {
          die(`config "${configPath}": default_profiles must be a list of strings`);
        }
      }
      return doc.default_profiles.slice();
    }
  }
  return ['base', 'mirror'];
}

// ---------------------------------------------------------------------------
// Profile discovery: returns the first-matching absolute path or null.
// ---------------------------------------------------------------------------
function findProfile(name) {
  const candidates = [
    path.resolve(process.cwd(), 'profiles', `${name}.yaml`),
    path.join(xdgConfigHome(), 'ai-sandbox', 'profiles', `${name}.yaml`),
    path.join(SCRIPT_DIR, '..', 'profiles', `${name}.yaml`),
  ];
  for (const candidate of candidates) {
    if (fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
      return path.resolve(candidate);
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// Per-profile load + schema validation. Returns { name, file, dir, doc }.
// ---------------------------------------------------------------------------
function loadProfile(name) {
  if (name.includes('/') || name.includes(path.sep)) {
    die(`invalid profile name "${name}": names must not contain a path separator`);
  }
  const file = findProfile(name);
  if (!file) {
    die(
      `profile "${name}" not found in any search location ` +
        `(./profiles, ${path.join(xdgConfigHome(), 'ai-sandbox', 'profiles')}, ${path.join(REPO_ROOT, 'profiles')})`
    );
  }

  let doc;
  try {
    doc = yaml.load(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    die(`failed to parse profile "${name}" (${file}): ${err.message}`);
  }
  // An empty YAML file parses to undefined/null — treat as an empty profile.
  if (doc === undefined || doc === null) {
    doc = {};
  }
  if (typeof doc !== 'object' || Array.isArray(doc)) {
    die(`profile "${name}" (${file}): top-level YAML must be a mapping`);
  }

  validateSchema(name, file, doc);
  return { name, file, dir: path.dirname(file), doc };
}

function validateSchema(name, file, doc) {
  for (const key of Object.keys(doc)) {
    if (!KNOWN_KEYS.has(key)) {
      warn(`profile "${name}" (${file}): unknown top-level key "${key}" — ignoring`);
    }
  }
  // Type checks for recognized fields.
  for (const field of STRING_LIST_FIELDS) {
    if (doc[field] !== undefined && !isStringList(doc[field])) {
      die(`profile "${name}" (${file}): field "${field}" must be a list of strings`);
    }
  }
  // marketplaces entries must each start with https:// or file://.
  if (doc.marketplaces !== undefined) {
    for (const entry of doc.marketplaces) {
      if (!entry.startsWith('https://') && !entry.startsWith('file://')) {
        die(
          `profile "${name}" (${file}): marketplaces entry "${entry}" must start with https:// or file://`
        );
      }
    }
  }
  // enable_all_plugins must be a boolean.
  if (doc.enable_all_plugins !== undefined && typeof doc.enable_all_plugins !== 'boolean') {
    die(`profile "${name}" (${file}): field "enable_all_plugins" must be a boolean`);
  }
  for (const field of SCALAR_FIELDS) {
    if (doc[field] !== undefined && typeof doc[field] !== 'string') {
      die(`profile "${name}" (${file}): field "${field}" must be a string`);
    }
  }
  for (const field of OBJECT_LIST_FIELDS) {
    if (doc[field] !== undefined) {
      if (!Array.isArray(doc[field])) {
        die(`profile "${name}" (${file}): field "${field}" must be a list`);
      }
      for (const entry of doc[field]) {
        if (
          entry === null ||
          typeof entry !== 'object' ||
          Array.isArray(entry) ||
          typeof entry.src !== 'string' ||
          typeof entry.dst !== 'string'
        ) {
          die(`profile "${name}" (${file}): each "${field}" entry must have string "src" and "dst" fields`);
        }
      }
    }
  }
  if (doc.network !== undefined) {
    if (typeof doc.network !== 'object' || Array.isArray(doc.network) || doc.network === null) {
      die(`profile "${name}" (${file}): field "network" must be a mapping`);
    }
    if (doc.network.allow !== undefined && !isStringList(doc.network.allow)) {
      die(`profile "${name}" (${file}): field "network.allow" must be a list of strings`);
    }
  }
  for (const field of MOUNT_LIST_FIELDS) {
    if (doc[field] === undefined) continue;
    if (!Array.isArray(doc[field])) {
      die(`profile "${name}" (${file}): field "${field}" must be a list`);
    }
    for (const entry of doc[field]) {
      if (entry === null || typeof entry !== 'object' || Array.isArray(entry)) {
        die(`profile "${name}" (${file}): each "${field}" entry must be a mapping`);
      }
      if (typeof entry.src !== 'string') {
        die(`profile "${name}" (${file}): each "${field}" entry must have a string "src" field`);
      }
      if (entry.dst !== undefined && typeof entry.dst !== 'string') {
        die(`profile "${name}" (${file}): "${field}" entry (src="${entry.src}") field "dst" must be a string`);
      }
      if (entry.read_only !== undefined && typeof entry.read_only !== 'boolean') {
        die(`profile "${name}" (${file}): "${field}" entry (src="${entry.src}") field "read_only" must be a boolean`);
      }
      if (entry.optional !== undefined && typeof entry.optional !== 'boolean') {
        die(`profile "${name}" (${file}): "${field}" entry (src="${entry.src}") field "optional" must be a boolean`);
      }
      for (const key of Object.keys(entry)) {
        if (!MOUNT_ENTRY_KEYS.includes(key)) {
          warn(`profile "${name}" (${file}): unknown key "${key}" in "${field}" entry (src="${entry.src}") — ignoring`);
        }
      }
    }
  }
}

function isStringList(value) {
  return Array.isArray(value) && value.every((v) => typeof v === 'string');
}

// ---------------------------------------------------------------------------
// mounts: expansion, resolution, and per-entry validation.
//
// Bounded expansion ONLY — no eval, no other variable, no command
// substitution, no glob. A profile is a shareable artifact (unlike
// ~/.config/ai-sandbox/volume-maps, which is machine-local and user-owned),
// so inheriting volume-override.sh's eval-based parsing would be a
// code-execution hazard. See docs/ai-sandbox-profiles-spec.md's "src and dst
// resolution" section.
// ---------------------------------------------------------------------------
function expandHomeTokens(value) {
  const home = os.homedir();
  let result = value;
  if (result === '~') return home;
  if (result.startsWith('~/')) {
    result = home + result.slice(1);
  }
  result = result.split('${HOME}').join(home);
  result = result.replace(/\$HOME(?![A-Za-z0-9_])/g, home);
  return result;
}

// dst is always a container (Linux) path, regardless of the host OS the
// installer runs on, so it is normalized with POSIX semantics explicitly
// rather than via the host-path-flavored `path` import used for `src`.
function normalizeContainerPath(p) {
  let normalized = path.posix.normalize(p);
  if (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.slice(0, -1);
  }
  return normalized;
}

// ':' is the separator in Docker's short bind syntax and in the
// AI_SANDBOX_MOUNTS per-entry encoding; '|' is that same variable's entry
// separator; 0x00-0x1F (which includes the 0x1F running_config_matches()
// uses as its own field separator) are ASCII control characters. Rejecting
// them here keeps every downstream parser a plain, unambiguous split.
function validateMountToken(value, fieldLabel, name, file) {
  if (/[:|\x00-\x1F]/.test(value)) {
    die(
      `profile "${name}" (${file}): mounts entry's "${fieldLabel}" resolves to "${value}", which contains ` +
        `a forbidden character (':', '|', or an ASCII control character)`
    );
  }
}

// Rewrites the leading CONTAINER_DIR_SYMLINKS alias, if any, to the path the
// kernel actually reaches when it resolves this mount target inside the
// container. Deliberately not a realpath(): the installer runs on the host and
// has no view of the container filesystem, so it resolves exactly the aliases
// the base image is known to ship and nothing else. One pass suffices because
// the table is flat (see its comment).
function resolveContainerAliases(dst) {
  for (const [link, target] of CONTAINER_DIR_SYMLINKS) {
    if (dst === link || dst.startsWith(`${link}/`)) return target + dst.slice(link.length);
  }
  return dst;
}

// The two host-identity destinations, reserved as exact destinations only
// (see RESERVED_MOUNT_PREFIXES's comment above for why this is hoisted out
// rather than inlined separately into each of the checks below).
function homeReservedExactDestinations() {
  const home = os.homedir();
  return [`${home}/.claude`, `${home}/.config`];
}

// Every destination reserved as an exact point: RESERVED_MOUNT_PREFIXES
// (also reserved "at or under") plus the two home destinations above
// (reserved as exact only). This is the set reservedDestinationBelowAncestor()
// tests ancestry against, so the ancestor rule is always derived from — and
// never drifts from — the same list the at-or-under check uses.
function allReservedDestinations() {
  return RESERVED_MOUNT_PREFIXES.concat(homeReservedExactDestinations());
}

function isReservedContainerPath(p) {
  if (homeReservedExactDestinations().includes(p)) return true;
  return RESERVED_MOUNT_PREFIXES.some((prefix) => p === prefix || p.startsWith(`${prefix}/`));
}

// Returns the reserved destination `p` is a strict ancestor of (e.g. "/run"
// is a strict ancestor of the reserved "/run/ai-sandbox"), or null when `p`
// is not a strict ancestor of any reserved destination. "/" is treated as an
// ancestor of every reserved destination (they are all non-root absolute
// paths), since the ordinary `${anc}/` prefix test can never match against
// the root's own trailing slash.
function reservedDestinationBelowAncestor(p) {
  for (const reserved of allReservedDestinations()) {
    if (p === '/' ? reserved !== '/' : reserved.startsWith(`${p}/`)) return reserved;
  }
  return null;
}

// Returns { reserved, via, ancestor } describing how `dst` claims a reserved
// destination, or null when it claims none:
//   - `reserved` is the reserved destination claimed or whose ancestor `dst`
//     is.
//   - `via` is the path that actually matched — `dst` itself, or the path a
//     base-image symlink resolves it to.
//   - `ancestor` is true when `dst` (or its alias-resolved form) is a strict
//     ancestor of `reserved`, rather than being at or under it.
// Both the literal `dst` and its alias-resolved form are checked so the rule
// holds whether RESERVED_MOUNT_PREFIXES lists a canonical path or an alias of
// one, and whether the match is at-or-under or a strict ancestor.
function reservedMountDestination(dst) {
  if (isReservedContainerPath(dst)) return { reserved: dst, via: dst, ancestor: false };
  const literalAncestor = reservedDestinationBelowAncestor(dst);
  if (literalAncestor !== null) return { reserved: literalAncestor, via: dst, ancestor: true };

  const resolved = resolveContainerAliases(dst);
  if (resolved !== dst) {
    if (isReservedContainerPath(resolved)) return { reserved: resolved, via: resolved, ancestor: false };
    const resolvedAncestor = reservedDestinationBelowAncestor(resolved);
    if (resolvedAncestor !== null) return { reserved: resolvedAncestor, via: resolved, ancestor: true };
  }
  return null;
}

// Resolves one mount entry to its fully-expanded, fully-defaulted, validated
// form. Dies on invalid input (bad characters, non-absolute dst, reserved
// dst). Does NOT check src existence — that happens later, in validateMounts,
// on the post-composition winners only (see the dst-keyed dedup in compose()
// below for why: a losing duplicate's src is never validated for existence,
// mirroring the "leftmost wins" rule's intent that a dropped entry has no
// further effect).
function resolveMountEntry(entry, name, file, dir) {
  const resolvedSrc = path.resolve(dir, expandHomeTokens(entry.src));
  validateMountToken(resolvedSrc, 'src', name, file);

  let dst;
  if (entry.dst !== undefined) {
    dst = expandHomeTokens(entry.dst);
    if (!dst.startsWith('/')) {
      die(
        `profile "${name}" (${file}): mounts entry (src="${entry.src}") has a relative "dst" ` +
          `("${entry.dst}") — dst must be absolute after expansion`
      );
    }
  } else {
    dst = resolvedSrc;
  }
  dst = normalizeContainerPath(dst);
  validateMountToken(dst, 'dst', name, file);

  const reserved = reservedMountDestination(dst);
  if (reserved !== null) {
    const via =
      reserved.via === dst ? '' : `: the container's base image resolves it to "${reserved.via}"`;
    if (reserved.ancestor) {
      die(
        `profile "${name}" (${file}): mounts entry (src="${entry.src}") declares dst "${dst}", a ` +
          `strict ancestor of reserved destination "${reserved.reserved}"${via} — mounting there ` +
          `would place ai-sandbox's internal mountpoints inside the declared host directory, so it ` +
          `cannot be claimed by a declared mount`
      );
    }
    die(
      `profile "${name}" (${file}): mounts entry (src="${entry.src}") targets reserved destination ` +
        `"${dst}"${via}, which is managed internally by ai-sandbox and cannot be claimed by a ` +
        `declared mount`
    );
  }

  return {
    src: resolvedSrc,
    dst,
    read_only: entry.read_only === true,
    optional: entry.optional === true,
    profile: name,
  };
}

// ---------------------------------------------------------------------------
// Composition / merge
// ---------------------------------------------------------------------------
function compose(profiles) {
  const merged = {
    mode: undefined,
    setup_script: undefined,
    setup_script_profile: null, // bookkeeping: which profile set setup_script
    capabilities: [],
    packages: [],
    plugins: [],
    marketplaces: [],
    enable_all_plugins: false,
    required_env: [],
    optional_env: [],
    network_allow: [],
    skills: [],
    hooks: [],
    agents: [],
    mounts: [],
    // Profile-layer mounts drops (followup fism): entries dropped here never
    // reach AI_SANDBOX_MOUNTS/ai.sandbox.mounts at all, which is exactly the
    // "silently hidden" direction docs/ai-sandbox-profiles-spec.md's
    // "Declared mounts and mount-source precedence" section and the fism
    // task doc call out. Populated below (cross-profile collision) and in
    // validateMounts() (optional entry, missing src). Each entry mirrors the
    // survivor shape plus `profile` (the declaring profile), `reason`, and
    // -- for a collision -- `winner` ({profile, src} of the entry that was
    // kept). Never influences `mounts`, `AI_SANDBOX_MOUNTS`, or the
    // composition hash -- see renderJsonBlob()'s comment for the identity
    // boundary this must not cross.
    dropped_mounts: [],
    local: false,
  };

  // Track which profile last set each scalar, for conflict messages.
  const scalarOwner = {}; // field -> { profile, value }

  for (const p of profiles) {
    const { doc, name, dir, file } = p;

    // Scalars.
    for (const field of SCALAR_FIELDS) {
      if (doc[field] === undefined) continue;
      const value = doc[field];
      const prior = scalarOwner[field];
      if (prior && prior.value !== value) {
        die(
          `scalar conflict on field "${field}":\n` +
            `  profile "${prior.profile}" sets ${field}=${prior.value}\n` +
            `  profile "${name}" sets ${field}=${value}\n` +
            `Resolve by using only one of these profiles, or override with --mode at invocation time.`
        );
      }
      scalarOwner[field] = { profile: name, value };
    }

    // String lists (union, dedup, first-occurrence order).
    unionInto(merged.packages, doc.packages);
    unionInto(merged.plugins, doc.plugins);
    unionInto(merged.marketplaces, doc.marketplaces);
    unionInto(merged.capabilities, doc.capabilities);
    unionInto(merged.required_env, doc.required_env, p, 'required_env');
    unionInto(merged.optional_env, doc.optional_env);
    if (doc.network && doc.network.allow) {
      unionInto(merged.network_allow, doc.network.allow);
    }

    // enable_all_plugins: OR across all profiles.
    if (doc.enable_all_plugins === true) {
      merged.enable_all_plugins = true;
    }

    // Object lists (skills/hooks/agents) — resolve src relative to profile dir.
    for (const field of OBJECT_LIST_FIELDS) {
      if (doc[field] === undefined) continue;
      for (const entry of doc[field]) {
        const resolvedSrc = path.resolve(dir, entry.src);
        const pair = { src: resolvedSrc, dst: entry.dst, profile: name, profileDir: dir };
        // Dedup identical {resolvedSrc, dst}.
        const exists = merged[field].some((e) => e.src === pair.src && e.dst === pair.dst);
        if (!exists) merged[field].push(pair);
      }
    }

    // mounts — a destination-keyed list, not a {src, dst}-pair-keyed one like
    // the object-list fields above: union, deduplicated on normalized dst,
    // leftmost profile wins. An identical duplicate (same src, read_only, and
    // optional) is dropped silently; one that differs in any of them is
    // dropped with a warning naming both profiles and which entry won. See
    // docs/ai-sandbox-profiles-spec.md's "Merge rules by field type" table.
    for (const field of MOUNT_LIST_FIELDS) {
      if (doc[field] === undefined) continue;
      for (const rawEntry of doc[field]) {
        const resolved = resolveMountEntry(rawEntry, name, file, dir);
        const existing = merged[field].find((e) => e.dst === resolved.dst);
        if (!existing) {
          merged[field].push(resolved);
          continue;
        }
        const identical =
          existing.src === resolved.src &&
          existing.read_only === resolved.read_only &&
          existing.optional === resolved.optional;
        if (!identical) {
          warn(
            `profile "${resolved.profile}": mounts entry for dst "${resolved.dst}" conflicts with ` +
              `profile "${existing.profile}"'s entry for the same destination; keeping "${existing.profile}"'s ` +
              `entry (src="${existing.src}", read_only=${existing.read_only}) and dropping ` +
              `"${resolved.profile}"'s (src="${resolved.src}", read_only=${resolved.read_only}).`
          );
          merged.dropped_mounts.push({
            src: resolved.src,
            dst: resolved.dst,
            read_only: resolved.read_only,
            profile: resolved.profile,
            reason: 'destination-collision',
            winner: { profile: existing.profile, src: existing.src },
          });
        }
        // Leftmost profile's entry always wins (dropped silently above when identical).
      }
    }
  }

  merged.mode = scalarOwner.mode ? scalarOwner.mode.value : undefined;
  if (scalarOwner.setup_script) {
    merged.setup_script = scalarOwner.setup_script.value;
    merged.setup_script_profile = scalarOwner.setup_script.profile;
  }

  return merged;
}

// Track which profile first introduced each required_env name (for error msgs).
const requiredEnvOwner = {};

function unionInto(target, source, profileObj, fieldTag) {
  if (!Array.isArray(source)) return;
  for (const item of source) {
    if (!target.includes(item)) {
      target.push(item);
      if (fieldTag === 'required_env' && profileObj && !(item in requiredEnvOwner)) {
        requiredEnvOwner[item] = profileObj.name;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Validation passes that run after composition.
// ---------------------------------------------------------------------------
function validateScalarPaths(profiles) {
  // setup_script resolves relative to the profile that declared it; existence-checked.
  for (const p of profiles) {
    if (typeof p.doc.setup_script === 'string') {
      const resolved = path.resolve(p.dir, p.doc.setup_script);
      if (!fs.existsSync(resolved)) {
        die(`profile "${p.name}": setup_script not found: ${resolved}`);
      }
    }
  }
}

function validateAndDetectLocal(merged) {
  const configRoot = path.resolve(path.join(xdgConfigHome(), 'ai-sandbox'));
  let local = false;
  let localWarned = false;

  for (const field of OBJECT_LIST_FIELDS) {
    for (const entry of merged[field]) {
      if (!fs.existsSync(entry.src)) {
        die(`profile "${entry.profile}": ${field} src not found: ${entry.src}`);
      }
      const profileDir = path.resolve(entry.profileDir);
      const insideProfileDir = isInside(entry.src, profileDir);
      const insideConfig = isInside(entry.src, configRoot);
      if (!insideProfileDir && !insideConfig) {
        local = true;
        if (!localWarned) {
          warn(
            `profile "${entry.profile}" references paths outside its directory and outside\n` +
              `${configRoot}. Setting local=true. This profile may not be usable\n` +
              `on other machines.`
          );
          localWarned = true;
        }
      }
    }
  }
  merged.local = local;
}

function isInside(child, parent) {
  const rel = path.relative(parent, child);
  return rel === '' || (!rel.startsWith('..') && !path.isAbsolute(rel));
}

// A missing mounts src is a hard nonzero exit naming the path and the
// declaring profile — the same rule skills/hooks/agents already apply —
// unless the entry set optional: true, in which case it warns and the entry
// is dropped. Runs on the post-composition, already-deduplicated winners
// only: a losing duplicate from the dst-keyed merge in compose() never
// reaches here, so its src is never existence-checked (see resolveMountEntry's
// comment for why that is the intended behavior, not an oversight).
function validateMounts(merged) {
  const survivors = [];
  for (const entry of merged.mounts) {
    if (!fs.existsSync(entry.src)) {
      if (entry.optional) {
        warn(`profile "${entry.profile}": mounts src not found (optional, skipping): ${entry.src}`);
        merged.dropped_mounts.push({
          src: entry.src,
          dst: entry.dst,
          read_only: entry.read_only,
          profile: entry.profile,
          reason: 'optional-src-missing',
        });
        continue;
      }
      die(`profile "${entry.profile}": mounts src not found: ${entry.src}`);
    }
    survivors.push(entry);
  }
  merged.mounts = survivors;
}

function validateCapabilities(merged) {
  for (const cap of merged.capabilities) {
    const fragment = path.join(REPO_ROOT, 'docker', 'capabilities', `${cap}.dockerfile`);
    if (!fs.existsSync(fragment)) {
      die(`unknown capability "${cap}" — Dockerfile fragment not found: ${fragment}`);
    }
  }
}

function validateRequiredEnv(merged) {
  const missing = [];
  for (const name of merged.required_env) {
    if (!(name in process.env)) {
      const owner = requiredEnvOwner[name] || 'unknown';
      missing.push(`  ${name} (required by profile "${owner}")`);
    }
  }
  if (missing.length > 0) {
    die(`missing required environment variable(s):\n${missing.join('\n')}`);
  }
}

// ---------------------------------------------------------------------------
// Hash + tag
// ---------------------------------------------------------------------------
function computeHash(orderedNames, capabilities) {
  const sortedCaps = capabilities.slice().sort();
  const input = `${orderedNames.join(':')}:${sortedCaps.join(':')}`;
  return crypto.createHash('sha256').update(input).digest('hex').slice(0, HASH_LENGTH);
}

// ---------------------------------------------------------------------------
// Output rendering
// ---------------------------------------------------------------------------

// Shell-safe value. Bare when it is a "simple" token (so grep PROFILE_X=val and
// `eval`/source both work); single-quoted otherwise. Empty string emits as ''.
function shquote(value) {
  const s = String(value);
  if (s.length > 0 && /^[A-Za-z0-9_./:-]+$/.test(s)) {
    return s;
  }
  return `'${s.replace(/'/g, `'\\''`)}'`;
}

function renderEnvBlock(merged, hash, assembledDockerfile) {
  const sortedCaps = merged.capabilities.slice().sort();
  const lines = [];
  // PROFILE_IMAGE_TAG carries ONLY the suffix (profile-<hash>); this field is
  // informational output only — src/index.sh does not source or export it.
  // PROFILE_COMPOSITION_HASH is the bare hash and is the one src/index.sh reads.
  lines.push(`PROFILE_MODE=${shquote(merged.mode || '')}`);
  lines.push(`PROFILE_CAPABILITIES=${shquote(sortedCaps.join(' '))}`);
  lines.push(`PROFILE_LOCAL=${shquote(merged.local ? 'true' : 'false')}`);
  lines.push(`PROFILE_COMPOSITION_HASH=${shquote(hash)}`);
  lines.push(`PROFILE_IMAGE_TAG=${shquote(`profile-${hash}`)}`);
  lines.push(`PROFILE_SETUP_SCRIPT=${shquote(merged.setup_script_abs || '')}`);
  lines.push(`PROFILE_ASSEMBLED_DOCKERFILE=${shquote(assembledDockerfile)}`);
  return lines.join('\n');
}

function renderPathsBlock(merged) {
  // One "<absolute-src>\t<dst>" line per copy op, grouped into skills/hooks/agents
  // sub-sections each with its own sentinel.
  const lines = [];
  const sections = [
    [SENTINEL.skillsBegin, merged.skills],
    [SENTINEL.hooksBegin, merged.hooks],
    [SENTINEL.agentsBegin, merged.agents],
  ];
  for (const [sentinel, entries] of sections) {
    lines.push(sentinel);
    for (const e of entries) {
      lines.push(`${e.src}\t${e.dst}`);
    }
  }
  return lines.join('\n');
}

function renderJsonBlob(merged) {
  return JSON.stringify({
    packages: merged.packages,
    plugins: merged.plugins,
    marketplaces: merged.marketplaces,
    enable_all_plugins: merged.enable_all_plugins,
    capabilities: merged.capabilities.slice().sort(),
    network_allow: merged.network_allow,
    required_env: merged.required_env,
    optional_env: merged.optional_env,
    // Fully resolved and fully defaulted: src/dst are absolute, read_only is
    // always present. `optional` is deliberately NOT emitted — it is
    // consumed entirely host-side (an optional entry whose src is missing
    // has already been dropped by validateMounts, so a surviving entry is
    // indistinguishable from a required one here).
    mounts: merged.mounts.map((m) => ({ src: m.src, dst: m.dst, read_only: m.read_only })),
    // Profile-layer drops (followup fism) -- see `dropped_mounts`'s
    // definition on `merged` above. Purely additive/informational: consumed
    // host-side by src/volume-override.sh's _vo_write_mounts_state() for
    // `detail`'s "Dropped mounts:" section, never by AI_SANDBOX_MOUNTS, the
    // ai.sandbox.mounts label, or the composition hash, so its presence
    // cannot affect container identity or trigger a recreate.
    dropped_mounts: merged.dropped_mounts,
  });
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------
function main() {
  const opts = parseArgs(process.argv.slice(2));

  let names = opts.names;
  if (names.length === 0) {
    names = resolveDefaultProfiles();
  }

  // Resolve + dedup profile names (order-preserved) for the hash input.
  const orderedNames = [];
  for (const n of names) {
    if (!orderedNames.includes(n)) orderedNames.push(n);
  }

  const profiles = orderedNames.map(loadProfile);
  const merged = compose(profiles);

  // CLI --mode override wins over (and is consistent with) any profile mode.
  if (opts.mode !== null) {
    merged.mode = opts.mode;
  }

  validateScalarPaths(profiles);
  validateAndDetectLocal(merged);
  validateCapabilities(merged);
  validateRequiredEnv(merged);
  validateMounts(merged);

  // Resolve the absolute setup_script path for the env block.
  if (merged.setup_script && merged.setup_script_profile) {
    const owner = profiles.find((p) => p.name === merged.setup_script_profile);
    merged.setup_script_abs = path.resolve(owner.dir, merged.setup_script);
  } else {
    merged.setup_script_abs = '';
  }

  const hash = computeHash(orderedNames, merged.capabilities);

  // Assembled-Dockerfile cache path. Create the dir; do NOT assemble here.
  const cacheDir = path.join(xdgCacheHome(), 'ai-sandbox');
  fs.mkdirSync(cacheDir, { recursive: true });
  const assembledDockerfile = path.join(cacheDir, `Dockerfile.${hash}`);

  const out = process.stdout;

  if (opts.output === 'env') {
    out.write(`${renderEnvBlock(merged, hash, assembledDockerfile)}\n`);
    return;
  }
  if (opts.output === 'paths') {
    out.write(`${renderPathsBlock(merged)}\n`);
    return;
  }
  if (opts.output === 'json') {
    out.write(`${renderJsonBlob(merged)}\n`);
    return;
  }

  // Full output: three sentinel-delimited blocks in order.
  out.write(`${SENTINEL.envBegin}\n`);
  out.write(`${renderEnvBlock(merged, hash, assembledDockerfile)}\n`);
  out.write(`${SENTINEL.envEnd}\n`);

  out.write(`${SENTINEL.pathsBegin}\n`);
  out.write(`${renderPathsBlock(merged)}\n`);
  out.write(`${SENTINEL.pathsEnd}\n`);

  out.write(`${SENTINEL.jsonBegin}\n`);
  out.write(`${renderJsonBlob(merged)}\n`);
  out.write(`${SENTINEL.jsonEnd}\n`);
}

main();
