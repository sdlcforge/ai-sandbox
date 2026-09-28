# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

Describe 'bin/profile-installer.js'
  # SHELLSPEC_PROJECT_ROOT is the dir containing .shellspec (the repo root).
  installer="${SHELLSPEC_PROJECT_ROOT}/bin/profile-installer.js"

  run_installer() {
    node "$installer" "$@"
  }

  Describe 'single bundled profile'
    It 'loads base and emits an env block'
      When run run_installer base
      The status should be success
      The output should include 'PROFILE_ENV'
      The output should include 'PROFILE_IMAGE_TAG=profile-'
      The output should include 'PROFILE_COMPOSITION_HASH='
    End
  End

  Describe 'composition'
    It 'composes base + mirror to PROFILE_MODE=mirror'
      When run run_installer base mirror
      The status should be success
      The output should include 'PROFILE_MODE=mirror'
    End

    It 'composes base + docker to PROFILE_CAPABILITIES=docker'
      When run run_installer base docker
      The status should be success
      The output should include 'PROFILE_CAPABILITIES=docker'
    End

    It 'composes base + web-search to PROFILE_CAPABILITIES=web-search'
      When run run_installer base web-search
      The status should be success
      The output should include 'PROFILE_CAPABILITIES=web-search'
    End

    It 'emits web-search in the JSON capabilities list with no schema errors'
      validate_web_search_json() {
        node "$installer" --output json base web-search \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.capabilities.includes('web-search')));
          "
      }
      When call validate_web_search_json
      The status should be success
      The output should equal 'true'
    End

    It 'composes base + host-access to PROFILE_CAPABILITIES=host-access'
      When run run_installer base host-access
      The status should be success
      The output should include 'PROFILE_CAPABILITIES=host-access'
    End

    It 'emits host-access in the JSON capabilities list with no schema errors'
      validate_host_access_json() {
        node "$installer" --output json base host-access \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.capabilities.includes('host-access')));
          "
      }
      When call validate_host_access_json
      The status should be success
      The output should equal 'true'
    End

    It 'composes base + lan-access to PROFILE_CAPABILITIES=lan-access'
      When run run_installer base lan-access
      The status should be success
      The output should include 'PROFILE_CAPABILITIES=lan-access'
    End

    It 'emits lan-access in the JSON capabilities list with no schema errors'
      validate_lan_access_json() {
        node "$installer" --output json base lan-access \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.capabilities.includes('lan-access')));
          "
      }
      When call validate_lan_access_json
      The status should be success
      The output should equal 'true'
    End

    It 'errors on conflicting mode scalars (mirror + static)'
      When run run_installer mirror static
      The status should be failure
      The stderr should include 'scalar conflict'
      The stderr should include 'mode'
    End
  End

  Describe 'discovery errors'
    It 'exits nonzero for a missing profile name'
      When run run_installer no-such-profile
      The status should be failure
      The stderr should include 'not found'
    End

    It 'exits nonzero for a name containing a path separator'
      When run run_installer bad/name
      The status should be failure
      The stderr should include 'path separator'
    End
  End

  Describe '--mode override'
    It 'applies even when no composed profile sets mode'
      When run run_installer --output env --mode static base
      The status should be success
      The output should include 'PROFILE_MODE=static'
    End
  End

  Describe 'JSON output'
    It 'emits a single-line JSON block that parses'
      validate_json() {
        node "$installer" --output json base docker \
          | node -e "JSON.parse(require('fs').readFileSync(0,'utf8')); process.stdout.write('JSON_OK')"
      }
      When call validate_json
      The status should be success
      The output should equal 'JSON_OK'
    End
  End

  Describe 'composition-hash stability'
    It 'produces the same hash across runs for the same composition'
      hash_twice() {
        h1=$(node "$installer" --output env base docker | grep PROFILE_COMPOSITION_HASH)
        h2=$(node "$installer" --output env base docker | grep PROFILE_COMPOSITION_HASH)
        [ "$h1" = "$h2" ] && printf '%s' "$h1"
      }
      When call hash_twice
      The status should be success
      The output should include 'PROFILE_COMPOSITION_HASH='
    End

    It 'produces a distinct hash when web-search is added to a composition'
      hash_differs() {
        h1=$(node "$installer" --output env base | grep PROFILE_COMPOSITION_HASH)
        h2=$(node "$installer" --output env base web-search | grep PROFILE_COMPOSITION_HASH)
        [ "$h1" != "$h2" ] && printf 'DISTINCT'
      }
      When call hash_differs
      The status should be success
      The output should equal 'DISTINCT'
    End
  End

  Describe 'marketplaces field'
    # Run installer from test/fixtures so fixture profiles are found via ./profiles/.
    fixtures="${SHELLSPEC_PROJECT_ROOT}/test/fixtures"

    It 'parses and emits a https:// marketplace entry in JSON output'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mp-https
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"marketplaces"'
      The output should include 'registry.example.com'
    End

    It 'accepts a file:// marketplace entry'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mp-file
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"marketplaces"'
      The output should include 'file://'
    End

    It 'rejects a marketplace entry that does not start with https:// or file://'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mp-bad
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'must start with https:// or file://'
    End

    It 'defaults marketplaces to [] when absent from the profile'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json eap-absent
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"marketplaces":[]'
    End

    It 'unions marketplaces from two profiles with no duplicates'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mp-two-entries mp-two-entries-b
      }
      When call run_from_fixtures
      The status should be success
      The output should include 'registry-a.example.com'
      The output should include 'registry-b.example.com'
    End

    It 'deduplicates identical marketplace entries across profiles'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mp-two-entries mp-dup \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            const count = d.marketplaces.filter(m => m === 'https://registry-a.example.com/plugins').length;
            process.stdout.write(String(count));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal '1'
    End
  End

  Describe 'network.allow field'
    # Run installer from test/fixtures so fixture profiles are found via ./profiles/.
    fixtures="${SHELLSPEC_PROJECT_ROOT}/test/fixtures"

    It 'parses and emits network.allow entries (hostname and CIDR) in JSON output as network_allow'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json na-single
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"network_allow"'
      The output should include 'api.example.com'
      The output should include '10.0.0.0/8'
    End

    It 'defaults network_allow to [] when the profile has no network.allow'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json eap-absent
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"network_allow":[]'
    End

    It 'derives AI_SANDBOX_NETWORK_ALLOW from network.allow-bearing PROFILE_JSON via the same jq filter src/index.sh uses'
      # Mirrors src/index.sh's extraction:
      #   AI_SANDBOX_NETWORK_ALLOW="$(printf '%s\n' "${PROFILE_JSON}" \
      #     | jq -r '(.network_allow // []) | join("|")')"
      # src/index.sh itself runs top-level (after the __SOURCED__ short-circuit
      # test harnesses use), so this test exercises the identical jq filter
      # against the real profile-installer.js JSON output rather than trying
      # to source the whole CLI pipeline.
      derive_network_allow() {
        cd "$fixtures" && node "$installer" --output json na-single \
          | jq -r '(.network_allow // []) | join("|")'
      }
      When call derive_network_allow
      The status should be success
      The output should equal 'api.example.com|10.0.0.0/8'
    End
  End

  Describe 'enable_all_plugins field'
    fixtures="${SHELLSPEC_PROJECT_ROOT}/test/fixtures"

    It 'ORs enable_all_plugins: true from one profile into a two-profile composition'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json eap-true eap-false \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.enable_all_plugins));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal 'true'
    End

    It 'ORs enable_all_plugins: false from both profiles to false'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json eap-false eap-absent \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.enable_all_plugins));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal 'false'
    End

    It 'defaults enable_all_plugins to false when absent from the profile'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json eap-absent \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.enable_all_plugins));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal 'false'
    End
  End

  Describe 'mounts field'
    # Run installer from test/fixtures so fixture profiles are found via
    # ./profiles/, and mounts-declaring fixture profiles resolve their
    # relative `src` against test/fixtures/profiles/mnt-data/seed.txt (a
    # small, always-present fixture file).
    fixtures="${SHELLSPEC_PROJECT_ROOT}/test/fixtures"

    It 'emits an identity mount (no dst) at the resolved absolute src, read_only false'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-identity \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            const m = d.mounts[0];
            process.stdout.write(String(d.mounts.length === 1 && m.src === m.dst && m.read_only === false));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal 'true'
    End

    It 'honors an explicit dst and read_only: true'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-dst-ro
      }
      When call run_from_fixtures
      The status should be success
      The output should include '"dst":"/opt/seed-data"'
      The output should include '"read_only":true'
    End

    It 'exits nonzero naming the missing src and the declaring profile when src does not exist'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-missing
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'mnt-missing'
      The stderr should include 'mounts src not found'
    End

    It 'warns and drops an optional: true entry whose src does not exist, and still succeeds'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-optional-missing
      }
      When run run_from_fixtures
      The status should be success
      The stderr should include 'optional, skipping'
      The output should include '"mounts":[]'
    End

    It 'carries the optional-missing-src drop in dropped_mounts (followup fism), naming the declaring profile and leaving mounts unchanged'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-optional-missing
      }
      When run run_from_fixtures
      The status should be success
      The stderr should include 'optional, skipping'
      The output should include '"mounts":[]'
      The output should include '"dropped_mounts":['
      The output should include '"profile":"mnt-optional-missing"'
      The output should include '"reason":"optional-src-missing"'
    End

    It 'unions mounts declared by two composed profiles, one entry per profile'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-two-a mnt-two-b \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.mounts.length));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal '2'
    End

    It 'preserves first-occurrence (composition) order across composed profiles'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-two-a mnt-two-b \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(d.mounts.map((m) => m.dst).join(','));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal '/opt/mnt-a,/opt/mnt-b'
    End

    It 'deduplicates an identical mounts entry (same src, dst, read_only) declared by two profiles, silently'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-dup-a mnt-dup-b \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            process.stdout.write(String(d.mounts.length));
          "
      }
      When run run_from_fixtures
      The status should be success
      The output should equal '1'
      The stderr should equal ''
    End

    It 'keeps the leftmost profile entry and warns when two profiles claim the same dst with differing read_only'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-conflict-a mnt-conflict-b
      }
      When run run_from_fixtures
      The status should be success
      The stderr should include 'mnt-conflict-a'
      The stderr should include 'mnt-conflict-b'
      The output should include '"read_only":false'
    End

    It 'carries the differing cross-profile collision in dropped_mounts (followup fism), naming the losing profile, the reason, and the winner, and leaving mounts unchanged'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-conflict-a mnt-conflict-b
      }
      When run run_from_fixtures
      The status should be success
      The stderr should include 'mnt-conflict-b'
      The output should include '"mounts":[{"src":'
      The output should include '"read_only":false}]'
      The output should include '"dropped_mounts":['
      The output should include '"profile":"mnt-conflict-b"'
      The output should include '"reason":"destination-collision"'
      The output should include '"winner":{"profile":"mnt-conflict-a"'
    End

    It 'does not record a dropped_mounts entry for an identical duplicate (same src, dst, read_only) across two profiles'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-dup-a mnt-dup-b
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dropped_mounts":[]'
    End

    It 'expands a leading ~/ in src against the host home directory'
      expand_home() {
        cd "$fixtures" && HOME="${fixtures}/mnt-home" node "$installer" --output json mnt-home-expansion
      }
      When call expand_home
      The status should be success
      The output should include 'mnt-home/existing-mount-target.txt'
      The output should include '"dst":"/opt/from-home"'
    End

    It 'does not set PROFILE_LOCAL=true for a mounts src outside the profile directory and outside XDG_CONFIG_HOME/ai-sandbox'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output env mnt-outside-local
      }
      When call run_from_fixtures
      The status should be success
      The output should include 'PROFILE_LOCAL=false'
    End

    It 'rejects a dst under a reserved ai-sandbox-internal prefix'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-prefix
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
      The stderr should include '/run/ai-sandbox/x'
    End

    # /var/run is a symlink to /run in the container's base image, and Linux
    # mount(2) resolves a bind-mount target through symlinks in every path
    # component -- so the alias form claims the reserved destination just as
    # effectively as the literal one (empirically confirmed against a live
    # container, phase-07/007).
    It 'rejects a dst that reaches a reserved prefix through a base-image symlink'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-prefix-alias
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
      The stderr should include '/var/run/ai-sandbox/x'
      The stderr should include 'resolves it to "/run/ai-sandbox/x"'
    End

    It 'rejects a dst that is exactly the symlink-alias form of a reserved prefix'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-alias-exact
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
      The stderr should include 'resolves it to "/run/ai-sandbox"'
    End

    It 'still allows an alias-form dst that resolves to a non-reserved path, and emits it as declared'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-alias-nonreserved-ok
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dst":"/var/run/myapp"'
    End

    It 'rejects a dst that is exactly HOME/.claude (after HOME expansion)'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-home-claude
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'allows a strict subpath of HOME/.claude (only the exact destination is reserved)'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-subpath-ok
      }
      When run run_from_fixtures
      The status should be success
      The output should include '.claude/plugins/x'
    End

    It 'rejects a dst of "/", a strict ancestor of every reserved destination'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-root
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst of "/run", a strict ancestor of the reserved "/run/ai-sandbox"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-run
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst of "/var/run", which resolves via alias to "/run", a strict ancestor of the reserved "/run/ai-sandbox"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-var-run
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
      The stderr should include 'resolves it to "/run"'
    End

    It 'rejects a dst of "/var", a strict ancestor of the reserved "/var/lib/ai-sandbox-rw"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-var
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst of "/var/lib", a strict ancestor of the reserved "/var/lib/ai-sandbox-rw"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-var-lib
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst of "/mnt", a strict ancestor of the reserved "/mnt/ai-sandbox"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-reserved-ancestor-mnt
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst of HOME, a strict ancestor of the reserved HOME/.claude'
      run_from_fixtures() {
        cd "$fixtures" && HOME="${fixtures}/mnt-home" node "$installer" --output json mnt-reserved-ancestor-home
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'rejects a dst that is the parent directory of HOME, also a strict ancestor of the reserved HOME/.claude'
      run_from_fixtures() {
        cd "$fixtures" && HOME="${fixtures}/mnt-home" node "$installer" --output json mnt-reserved-ancestor-home-parent
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'reserved destination'
    End

    It 'allows a dst of "/run/myapp", a sibling (not ancestor) of the reserved "/run/ai-sandbox"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-ancestor-ok-run-myapp
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dst":"/run/myapp"'
    End

    It 'allows a dst of "/var/lib/myapp", a sibling (not ancestor) of the reserved "/var/lib/ai-sandbox-rw"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-ancestor-ok-var-lib-myapp
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dst":"/var/lib/myapp"'
    End

    It 'allows a dst of "/mnt/data", a sibling (not ancestor) of the reserved "/mnt/ai-sandbox"'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-ancestor-ok-mnt-data
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dst":"/mnt/data"'
    End

    It 'allows a dst of "/var/lock", whose alias-resolved form "/run/lock" is not a strict ancestor of any reserved destination'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-ancestor-ok-var-lock
      }
      When run run_from_fixtures
      The status should be success
      The output should include '"dst":"/var/lock"'
    End

    It 'allows a dst of HOME/projects, a sibling (not ancestor) of the reserved HOME/.claude'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-ancestor-ok-home-projects \
          | node -e "
            const d = JSON.parse(require('fs').readFileSync(0,'utf8'));
            const os = require('os');
            const expected = os.homedir() + '/projects';
            process.stdout.write(String(d.mounts.some((m) => m.dst === expected)));
          "
      }
      When call run_from_fixtures
      The status should be success
      The output should equal 'true'
    End

    It 'rejects a dst containing a colon'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-bad-char-dst
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'forbidden character'
    End

    It 'rejects a src containing a pipe'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-bad-char-src
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'forbidden character'
    End

    It 'rejects a relative dst'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-relative-dst
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'dst must be absolute'
    End

    It 'rejects a mounts entry with no src field'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-missing-src-field
      }
      When run run_from_fixtures
      The status should be failure
      The stderr should include 'string "src" field'
    End

    It 'warns (but does not fail) on an unknown key inside a mounts entry'
      run_from_fixtures() {
        cd "$fixtures" && node "$installer" --output json mnt-unknown-key
      }
      When run run_from_fixtures
      The status should be success
      The stderr should include 'unknown key "bogus"'
      The output should include '"mounts"'
    End
  End

  Describe 'ancestor-derivation regression: reservedDestinationBelowAncestor() tracks allReservedDestinations()'
    # The 13 "rejects a dst of <ancestor>" examples above each pin one of
    # today's concrete reserved-prefix ancestors (/run, /var/lib, ${HOME},
    # ...). They prove today's fix rejects today's specific ancestor set, but
    # none of them would fail if a future edit accidentally hard-coded or
    # forked reservedDestinationBelowAncestor()'s own ancestor list instead of
    # deriving it from allReservedDestinations() (bin/profile-installer.js) --
    # the exact property the surrounding comments there claim. Proving that
    # property black-box (via the CLI only) isn't possible: there is no CLI
    # surface for injecting a new reserved prefix. Instead, load the real
    # module's internals directly (profile-installer.js has no module.exports
    # and unconditionally calls main() at EOF, so it must be loaded via
    # Node's Module machinery with that trailing call stripped, not a plain
    # `require`), inject one synthetic extra reserved destination into the
    # loaded copy's RESERVED_MOUNT_PREFIXES source text, and confirm
    # reservedDestinationBelowAncestor() recognizes the synthetic
    # destination's strict ancestor -- something only genuine derivation from
    # allReservedDestinations() (not a hard-coded/forked list, which could
    # never have heard of the synthetic destination) can produce. Negative
    # control confirmed by hand: forking reservedDestinationBelowAncestor()'s
    # loop onto a hard-coded snapshot of today's RESERVED_MOUNT_PREFIXES
    # makes this example fail (the synthetic ancestor comes back
    # unrecognized), so a future fork/hard-code regresses this test rather
    # than only being caught by manual review.
    probe_ancestor_derivation() {
      INSTALLER_PATH="$installer" node <<'NODE_EOF'
const fs = require('fs');
const path = require('path');
const Module = require('module');

const file = path.resolve(process.env.INSTALLER_PATH);
let src = fs.readFileSync(file, 'utf8');

// Loading the file as-is would run its CLI (main() is invoked
// unconditionally at EOF); strip that call so loading it only defines
// functions in module scope.
src = src.replace(/\nmain\(\);\s*$/, '\n');

// Inject one synthetic reserved destination that appears nowhere else in
// the source, so any pass below can only be explained by genuine
// derivation from the (now-extended) allReservedDestinations() output, not
// by a coincidental match against a real reserved path.
const marker = '/zz-ancestor-derivation-test-marker';
const injected = `${marker}/child`;
const needle = "'/var/lib/ai-sandbox-firewall',\n];";
if (!src.includes(needle)) {
  console.log('PROBE-ERROR: RESERVED_MOUNT_PREFIXES literal shape changed; update the injection needle');
  process.exit(1);
}
src = src.replace(needle, `'/var/lib/ai-sandbox-firewall',\n  '${injected}',\n];`);

src += '\nmodule.exports = { allReservedDestinations, reservedDestinationBelowAncestor };\n';

const m = new Module(file, module);
m.filename = file;
m.paths = Module._nodeModulePaths(path.dirname(file));
m._compile(src, file);

const { allReservedDestinations, reservedDestinationBelowAncestor } = m.exports;

const results = [
  ['injected destination present in allReservedDestinations()', allReservedDestinations().includes(injected)],
  ['strict ancestor of the injected destination is recognized', reservedDestinationBelowAncestor(marker) === injected],
  ['an unrelated sibling path is not recognized as an ancestor', reservedDestinationBelowAncestor(`${marker}-sibling`) === null],
  ['the injected destination itself is not treated as its own ancestor', reservedDestinationBelowAncestor(injected) === null],
];

const failed = results.filter(([, ok]) => !ok).map(([label]) => label);
if (failed.length > 0) {
  console.log(`PROBE-FAIL: ${failed.join('; ')}`);
  process.exit(1);
}
console.log('PROBE-OK');
NODE_EOF
    }

    It 'recognizes a strict ancestor of a synthetic reserved destination injected at load time, with no matching edit to reservedDestinationBelowAncestor()'
      When call probe_ancestor_derivation
      The status should be success
      The output should equal 'PROBE-OK'
    End
  End
End
