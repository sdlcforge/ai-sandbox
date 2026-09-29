# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2288,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly; SC2288: fixture strings embed quotes

Describe 'plugin pre-flight (src/utils.sh)'
  Include "$PWD/bin/ai-sandbox.sh"

  setup() {
    export ORIG_HOME="$HOME"
    export HOME="$(mktemp -d)"
    mkdir -p "$HOME/.claude/plugins"
  }
  cleanup() {
    rm -rf "$HOME"
    export HOME="$ORIG_HOME"
  }
  Before 'setup'
  After 'cleanup'

  Describe 'list_installed_plugins()'
    It 'returns nothing when manifest is missing'
      When call list_installed_plugins
      The output should equal ''
      The status should be success
    End

    It 'extracts plugin names without @marketplace suffix'
      cat > "$HOME/.claude/plugins/installed_plugins.json" <<'JSON'
{"version":2,"plugins":{"claude-mem@thedotmack":[{}],"github@claude-plugins-official":[{}],"code-simplifier@claude-plugins-official":[{}]}}
JSON
      When call list_installed_plugins
      The output should include 'claude-mem'
      The output should include 'github'
      The output should include 'code-simplifier'
      The output should not include '@'
    End

    It 'deduplicates and sorts output'
      cat > "$HOME/.claude/plugins/installed_plugins.json" <<'JSON'
{"version":2,"plugins":{"zebra@a":[{}],"alpha@b":[{}]}}
JSON
      result=$(list_installed_plugins)
      When call echo "$result"
      The line 1 of output should equal 'alpha'
      The line 2 of output should equal 'zebra'
    End
  End

  Describe '_classify_host_ai_processes()'
    # Runs the classifier over fixture "PID COMMAND" lines with a fake HOME
    # (/home/u) and installed plugins
    # {github, flow} and one out-of-~/.claude installPath.
    classify() {
      printf '%s\n' "$1" | _classify_host_ai_processes \
        "/home/u/.claude/plugins" "$(printf 'github\nflow')" "/opt/local-plugin" 99999 99998
    }

    Describe 'claude processes'
    Parameters
      'claude'
      '/usr/local/bin/claude --agent flow-manager'
      'node /Users/u/.npm-global/bin/claude'
    End
    It "classifies '$1' as a claude process"
      When call classify "100 $1"
      The output should equal "claude 100 $1"
    End
    End

    Describe 'plugin workers'
    Parameters
      "node /home/u/.claude/plugins/cache/thedotmack/claude-mem/1.0.0/worker.js"
      "bun /home/u/.claude/plugins/cache/x/y/server.ts"
      "python3 /home/u/.claude/plugins/cache/foo/hooks/h.py"
      "bun run /home/u/.claude/plugins/cache/x/y/server.ts"
      "deno run /home/u/.claude/plugins/cache/x/y/server.ts"
      "node -r ts-node/register /home/u/.claude/plugins/cache/x/y/w.js"
      "node --require ./pre.js /home/u/.claude/plugins/cache/x/y/w.js"
      "node --import tsx /home/u/.claude/plugins/cache/x/y/w.js"
      "node --loader ts-node/esm /home/u/.claude/plugins/cache/x/y/w.js"
      "python3 -X utf8 /home/u/.claude/plugins/cache/foo/hooks/h.py"
      "zsh -o pipefail /home/u/.claude/plugins/cache/foo/hooks/h.sh"
      "/opt/local-plugin/bin/server --port 1"
      "/home/u/.claude/plugins/cache/sdlcforge/flow/1.0.0/bin/flow-mcp serve"
      "/usr/local/bin/github --stdio"
    End
    It "classifies '$1' as a plugin worker"
      When call classify "101 $1"
      The output should equal "worker 101 $1"
    End
    End

    Describe 'unrelated processes'
    Parameters
      "bash /Users/u/playground/sdlcforge/flow/worktrees/x/run.sh"
      "bash -c 'cd /Users/u/playground/sdlcforge/flow && make'"
      "/bin/zsh -l /Users/u/flow/x"
      "bun test /Users/u/playground/flow/test"
      "bun run /Users/u/playground/flow/build.ts"
      "node -r ts-node/register /Users/u/playground/flow/x.js"
      "zsh -o pipefail /Users/u/playground/flow/x.sh"
      "vim /tmp/claude"
      "grep claude notes.txt"
      "env CURSOR_WORKSPACE_LABEL=github-toolkit foo"
    End
    It "does not match '$1'"
      When call classify "102 $1"
      The output should equal ''
    End
    End

    It 'excludes the given self and parent PIDs'
      When call classify "$(printf '99999 claude\n99998 claude\n7 claude')"
      The output should equal 'claude 7 claude'
    End
  End

  Describe 'list_installed_plugin_paths()'
    It 'returns nothing when manifest is missing'
      When call list_installed_plugin_paths
      The output should equal ''
    End

    It 'extracts unique installPath values'
      cat > "$HOME/.claude/plugins/installed_plugins.json" <<'JSON'
{"version":2,"plugins":{"a@m":[{"installPath":"/opt/x"},{"installPath":"/opt/y"}],"b@m":[{"installPath":"/opt/x"}],"c@m":[{}]}}
JSON
      When call list_installed_plugin_paths
      The line 1 of output should equal '/opt/x'
      The line 2 of output should equal '/opt/y'
      The lines of output should equal 2
    End
  End

  Describe 'plugin_preflight_applies()'
    Parameters
      start   mirror success
      enter   mirror success
      up      mirror success
      create  mirror success
      fix-ssh mirror success
      start   static failure
      create  static failure
      fix-ssh static failure
      stop    mirror failure
      delete  mirror failure
      clean   mirror failure
      detail  mirror failure
      build   mirror failure
      attach  mirror failure
    End
    It "is $3 for '$1' in $2 mode"
      When call plugin_preflight_applies "$1" "$2"
      The status should be "$3"
    End
  End

  Describe 'check_plugin_safety() decision matrix'
    # Fixture rows use the classifier's tab-separated format:
    # <id> <class> <caps> <paths> <source>. Stubs replace the classifier, the
    # host-process gatherer and the staged-home probe.
    ROW_SAFE=$'skill-pack\tsafe\t-\t-\tuser'
    ROW_ALLOWED=$'flow\tallowed\thooks,mcp\t-\tuser'
    ROW_UNKNOWN=$'stateful\tunknown\thooks\t/h/.stateful\tuser'
    ROW_DENIED=$'claude-mem\tdenied\t-\t/h/.claude-mem\tuser'
    ROW_OTHER_MKT=$'claude-mem\tunknown\tmcp\t/h/.claude-mem\tuser'

    home_differs_from_canonical_system_home() { return 1; }
    classify_loaded_ai_extensions() {
      [ -z "${FIXTURE_WARN:-}" ] || printf '%s\n' "${FIXTURE_WARN}" >&2
      printf '%s\n' "${FIXTURE_ROWS}"
    }
    gather_plugin_conflicts() {
      echo "gatherer called" >> "${GATHER_LOG}"
      _PLUGIN_CONFLICTS_CLAUDE="${FIXTURE_CLAUDE:-}"
      _PLUGIN_CONFLICTS_WORKERS="${FIXTURE_WORKERS:-}"
    }

    ps_setup() {
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK XDG_CONFIG_HOME QUIET_REQUESTED
      EFFECTIVE_MODE=mirror
      QUIET=1
      CLI_ALLOW_PLUGIN=()
      FIXTURE_ROWS=""
      FIXTURE_WARN=""
      FIXTURE_CLAUDE=""
      FIXTURE_WORKERS=""
      GATHER_LOG="${HOME}/gather.log"
      : > "${GATHER_LOG}"
    }
    Before 'ps_setup'

    RISK='A plugin that keeps a database or other lock-dependent state under a path shared with the host can corrupt it when the host and the sandbox both write to it.'

    It 'passes silently when everything is safe, even with a host claude present, without gathering'
      FIXTURE_ROWS="${ROW_SAFE}"$'\n'"${ROW_ALLOWED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should eq ''
      The contents of file "${GATHER_LOG}" should eq ''
    End

    It 'warns that the scan was incomplete for a malformed settings file, and still succeeds'
      FIXTURE_WARN="Warning: plugin-safety: could not parse ${HOME}/.claude/settings.json; skipping"
      FIXTURE_ROWS=""
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "could not parse ${HOME}/.claude/settings.json; skipping"
      The error should include 'plugin scan was incomplete'
      The error should include 'including denylisted ones'
    End

    It 'prints the scan-incomplete line alongside other flagged items without refusing'
      FIXTURE_WARN="Warning: plugin-safety: could not parse ${HOME}/proj/.claude/settings.local.json; skipping"
      FIXTURE_ROWS="${ROW_UNKNOWN}"
      When call check_plugin_safety
      The status should be success
      The error should include 'plugin scan was incomplete'
      The error should include 'stateful'
    End

    It 'does not add the scan-incomplete line for a non-settings parse warning'
      FIXTURE_WARN="Warning: plugin-safety: could not parse ${HOME}/p/d/.claude-plugin/plugin.json; skipping"
      FIXTURE_ROWS="${ROW_SAFE}"
      When call check_plugin_safety
      The status should be success
      The error should include 'plugin.json; skipping'
      The error should not include 'plugin scan was incomplete'
    End

    It 'lists safe and allowed items under -v'
      QUIET=0
      FIXTURE_ROWS="${ROW_SAFE}"$'\n'"${ROW_ALLOWED}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include 'skill-pack, flow'
    End

    It 'warns (and proceeds) for an unknown item that is not acknowledged'
      FIXTURE_ROWS="${ROW_SAFE}"$'\n'"${ROW_UNKNOWN}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "${RISK}"
      The error should include 'stateful'
      The error should include '/h/.stateful'
      The error should include 'skill-pack'
      The error should include '--allow-plugin <id>'
      The error should include "${HOME}/.config/ai-sandbox/allowed-plugins"
      The error should not include '--force'
    End

    It 'does not warn for an unknown item acknowledged through the store'
      mkdir -p "${HOME}/.config/ai-sandbox"
      printf '# note\nstateful\n' > "${HOME}/.config/ai-sandbox/allowed-plugins"
      FIXTURE_ROWS="${ROW_UNKNOWN}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should eq ''
    End

    It 'does not warn for an unknown item acknowledged through CLI_ALLOW_PLUGIN, and records the id'
      CLI_ALLOW_PLUGIN=(stateful)
      FIXTURE_ROWS="${ROW_UNKNOWN}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "Recorded acknowledgement for 'stateful'"
      The error should not include 'Warning'
      The contents of file "${HOME}/.config/ai-sandbox/allowed-plugins" should include 'stateful'
    End

    Describe 'bound acknowledgements'
      BOUND_ROW=$'stateful\tunknown\thooks\t/h/.stateful\tuser\tstateful@mk'
      store_file() { printf '%s' "${HOME}/.config/ai-sandbox/allowed-plugins"; }
      write_store() { mkdir -p "${HOME}/.config/ai-sandbox"; printf '%s\n' "$1" > "$(store_file)"; }

      It 'suppresses the warning for a bound line with identical id, key and capabilities'
        write_store 'stateful stateful@mk hooks'
        FIXTURE_ROWS="${BOUND_ROW}"
        When call check_plugin_safety
        The status should be success
        The error should eq ''
      End

      It 'warns again when the capabilities changed'
        write_store 'stateful stateful@mk hooks'
        FIXTURE_ROWS=$'stateful\tunknown\thooks,bin\t/h/.stateful\tuser\tstateful@mk'
        When call check_plugin_safety
        The status should be success
        The error should include 'stateful'
        The error should include "${RISK}"
      End

      It 'warns again when the marketplace changed'
        write_store 'stateful stateful@mk hooks'
        FIXTURE_ROWS=$'stateful\tunknown\thooks\t/h/.stateful\tuser\tstateful@other'
        When call check_plugin_safety
        The status should be success
        The error should include "${RISK}"
      End

      It 'still suppresses through a legacy bare line'
        write_store 'stateful'
        FIXTURE_ROWS="${BOUND_ROW}"
        When call check_plugin_safety
        The status should be success
        The error should eq ''
      End

      It 'matches a bound line against a five-column row with key = id'
        write_store 'stateful stateful hooks'
        FIXTURE_ROWS="${ROW_UNKNOWN}"
        When call check_plugin_safety
        The status should be success
        The error should eq ''
      End

      It 'records a bound line for --allow-plugin, and a second run does not re-append it'
        CLI_ALLOW_PLUGIN=(stateful)
        FIXTURE_ROWS="${BOUND_ROW}"
        check_plugin_safety 2>/dev/null
        check_plugin_safety 2>/dev/null
        When call cat "$(store_file)"
        The output should eq 'stateful stateful@mk hooks'
      End

      It 'warns and continues for --allow-plugin of an id that is not loaded'
        CLI_ALLOW_PLUGIN=(ghost)
        FIXTURE_ROWS="${ROW_SAFE}"
        When call check_plugin_safety
        The status should be success
        The error should include "'ghost' is not currently loaded; acknowledgement not recorded"
        The path "$(store_file)" should not be exist
      End

      It 'continues and returns 0 when the store cannot be written'
        : > "${HOME}/blocker"
        export XDG_CONFIG_HOME="${HOME}/blocker"
        CLI_ALLOW_PLUGIN=(stateful)
        FIXTURE_ROWS="${BOUND_ROW}"
        When call check_plugin_safety
        The status should be success
        The error should include 'could not write the acknowledgement store'
        The error should not include 'Recorded acknowledgement'
      End

      It 'returns 0 under an || guard when the store cannot be written'
        : > "${HOME}/blocker"
        export XDG_CONFIG_HOME="${HOME}/blocker"
        CLI_ALLOW_PLUGIN=(stateful)
        FIXTURE_ROWS="${BOUND_ROW}"
        guarded() { check_plugin_safety || exit 9; echo reached; }
        When call guarded
        The output should eq 'reached'
        The error should include 'could not write the acknowledgement store'
      End

      It 'does not lift a refusal for an acknowledged denied item'
        write_store 'claude-mem claude-mem@thedotmack -'
        FIXTURE_ROWS=$'claude-mem\tdenied\t-\t/h/.claude-mem\tuser\tclaude-mem@thedotmack'
        FIXTURE_CLAUDE="4242 claude"
        When call check_plugin_safety
        The status should be failure
        The error should include 'ERROR'
      End
    End

    Describe '--allow-plugin for a denied item'
      DENIED_ROW=$'claude-mem\tdenied\t-\t/h/.claude-mem\tuser\tclaude-mem@thedotmack'

      It 'says the acknowledgement does not apply, writes no store entry, and still refuses'
        CLI_ALLOW_PLUGIN=(claude-mem)
        FIXTURE_ROWS="${DENIED_ROW}"
        FIXTURE_CLAUDE="4242 claude"
        When call check_plugin_safety
        The status should be failure
        The error should include "does not apply: 'claude-mem' is a denied item"
        The error should include 'ERROR'
        The error should not include 'Recorded acknowledgement'
        The error should not include 'is not currently loaded'
        The path "${HOME}/.config/ai-sandbox/allowed-plugins" should not be exist
      End

      It 'does not print the recorded message on the warn-only path either (no live writer)'
        CLI_ALLOW_PLUGIN=(claude-mem)
        FIXTURE_ROWS="${DENIED_ROW}"
        FIXTURE_CLAUDE=""
        When call check_plugin_safety
        The status should be success
        The error should include "does not apply: 'claude-mem' is a denied item"
        The error should not include 'Recorded acknowledgement'
        The path "${HOME}/.config/ai-sandbox/allowed-plugins" should not be exist
      End

      It 'still records an unknown item acknowledged in the same invocation'
        CLI_ALLOW_PLUGIN=(claude-mem stateful)
        FIXTURE_ROWS="${DENIED_ROW}"$'\n'$'stateful\tunknown\thooks\t/h/.stateful\tuser\tstateful@mk'
        FIXTURE_CLAUDE=""
        When call check_plugin_safety
        The status should be success
        The error should include "does not apply: 'claude-mem'"
        The error should include "Recorded acknowledgement for 'stateful'"
        The contents of file "${HOME}/.config/ai-sandbox/allowed-plugins" should eq 'stateful stateful@mk hooks'
      End
    End

    Describe 'notice when --allow-plugin cannot be recorded'
      It 'prints the notice when AI_SANDBOX_SKIP_PLUGIN_CHECK=1 skips the check'
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
        CLI_ALLOW_PLUGIN=(stateful)
        When call check_plugin_safety
        The status should be success
        The error should include 'acknowledgement not recorded'
        The error should include 'AI_SANDBOX_SKIP_PLUGIN_CHECK=1'
      End

      It 'prints the notice on the staged-HOME skip'
        home_differs_from_canonical_system_home() { return 0; }
        CLI_ALLOW_PLUGIN=(stateful)
        When call check_plugin_safety
        The status should be success
        The error should include 'acknowledgement not recorded'
        The error should include 'canonical system home'
      End

      It 'is silent under QUIET_REQUESTED=1 on both early returns'
        QUIET_REQUESTED=1
        CLI_ALLOW_PLUGIN=(stateful)
        early() {
          AI_SANDBOX_SKIP_PLUGIN_CHECK=1 check_plugin_safety
          home_differs_from_canonical_system_home() { return 0; }
          check_plugin_safety
        }
        When call early
        The status should be success
        The error should eq ''
      End

      It 'is silent on an early return when no --allow-plugin was given'
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
        When call check_plugin_safety
        The status should be success
        The error should eq ''
      End
    End

    It 'refuses a denied item with a host claude, naming the item and the PID'
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include 'claude-mem'
      The error should include '4242'
      The error should include 'ai-sandbox kill-local-ai'
      The error should not include '--force'
    End

    It 'refuses a denied item when only a matching worker is live'
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_WORKERS="5555 /opt/claude-mem/claude-mem"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include '5555'
    End

    It 'refuses a denied item when only a marketplace-checkout worker is live'
      FIXTURE_ROWS="${ROW_DENIED}"
      mkdir -p "${HOME}/.claude/plugins/marketplaces/thedotmack/plugin/scripts"
      FIXTURE_WORKERS="5555 bun ${HOME}/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include '5555'
    End

    It 'counts a host claude that is neither this shell nor its parent as a live writer'
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="$$ /usr/local/bin/claude"$'\n'"${PPID} /usr/local/bin/claude"$'\n'"7777 /usr/local/bin/claude"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include '7777'
    End

    It 'warns but proceeds for a denied item with only an unrelated worker'
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_WORKERS="6666 /opt/other/other"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "${RISK}"
      The error should include 'claude-mem'
      The error should include 'corrupt'
    End

    It 'ignores a matching worker that is this shell or its parent'
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_WORKERS="$$ /opt/claude-mem/claude-mem"$'\n'"${PPID} /opt/claude-mem/claude-mem"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include 'claude-mem'
    End

    It 'warns but proceeds for a denied item with no live writer'
      FIXTURE_ROWS="${ROW_DENIED}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include '/h/.claude-mem'
      The error should include "${RISK}"
    End

    It 'still refuses an acknowledged denied item with a host claude'
      mkdir -p "${HOME}/.config/ai-sandbox"
      printf 'claude-mem\n' > "${HOME}/.config/ai-sandbox/allowed-plugins"
      CLI_ALLOW_PLUGIN=(claude-mem)
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include '4242'
    End

    It 'does not refuse a claude-mem plugin from another marketplace (classified unknown)'
      FIXTURE_ROWS="${ROW_OTHER_MKT}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "${RISK}"
      The contents of file "${GATHER_LOG}" should eq ''
    End

    It 'still refuses a denied item with a live writer when mktemp fails'
      mktemp() { return 1; }
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be failure
      The output should eq ''
      The error should include 'ERROR'
      The error should include '4242'
    End

    It 'still prints unknown-item warnings when mktemp fails'
      mktemp() { return 1; }
      FIXTURE_ROWS="${ROW_UNKNOWN}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include "${RISK}"
      The error should include 'stateful'
    End

    It 'skips with only the qecho line under AI_SANDBOX_SKIP_PLUGIN_CHECK=1, even with a denied item and a live writer'
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      QUIET=0
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include 'Skipping'
      The error should not include 'claude-mem'
      The contents of file "${GATHER_LOG}" should eq ''
    End

    It 'skips silently under AI_SANDBOX_SKIP_PLUGIN_CHECK=1 when quiet'
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should eq ''
    End

    It 'calls the home check with the plugin-preflight label'
      home_differs_from_canonical_system_home() { echo "label=$1" >&2; return 1; }
      FIXTURE_ROWS="${ROW_SAFE}"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include 'label=plugin-preflight'
    End

    It 'skips without classifying or gathering when HOME differs from the canonical home'
      QUIET=0
      home_differs_from_canonical_system_home() { return 0; }
      classify_loaded_ai_extensions() { echo "classifier called" >&2; }
      FIXTURE_ROWS="${ROW_DENIED}"
      FIXTURE_CLAUDE="4242 claude"
      When call check_plugin_safety
      The status should be success
      The output should eq ''
      The error should include 'Skipping'
      The error should not include 'classifier called'
      The contents of file "${GATHER_LOG}" should eq ''
    End
  End

  Describe 'plugin_safety_would_refuse()'
    home_differs_from_canonical_system_home() { return 1; }
    classify_loaded_ai_extensions() { printf '%s\n' "${FIXTURE_ROWS}"; }
    gather_plugin_conflicts() {
      _PLUGIN_CONFLICTS_CLAUDE="${FIXTURE_CLAUDE:-}"
      _PLUGIN_CONFLICTS_WORKERS="${FIXTURE_WORKERS:-}"
    }
    Before 'FIXTURE_CLAUDE=""; FIXTURE_WORKERS=""'

    It 'is true for a denied item with a live claude, and prints nothing'
      FIXTURE_ROWS=$'claude-mem\tdenied\t-\t-\tuser'
      FIXTURE_CLAUDE="4242 claude"
      When call plugin_safety_would_refuse
      The status should be success
      The output should eq ''
      The error should eq ''
    End

    It 'is false for a denied item with no writer'
      FIXTURE_ROWS=$'claude-mem\tdenied\t-\t-\tuser'
      When call plugin_safety_would_refuse
      The status should be failure
    End

    It 'is false for unknown items even with a live claude'
      FIXTURE_ROWS=$'stateful\tunknown\thooks\t-\tuser'
      FIXTURE_CLAUDE="4242 claude"
      When call plugin_safety_would_refuse
      The status should be failure
    End
  End

  Describe 'generate_volume_override()'
    It 'emits an empty volumes list when nothing matches'
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should include 'services:'
      The contents of file "$HOME/override.yaml" should include 'ai-sandbox:'
      The contents of file "$HOME/override.yaml" should include 'volumes: []'
    End

    It 'mounts ~/.<plugin-name> dirs that exist on the host'
      cat > "$HOME/.claude/plugins/installed_plugins.json" <<'JSON'
{"version":2,"plugins":{"claude-mem@thedotmack":[{}],"github@claude-plugins-official":[{}]}}
JSON
      mkdir -p "$HOME/.claude-mem"
      # no ~/.github dir — should not be mounted
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should include ".claude-mem:${HOME}/.claude-mem"
      The contents of file "$HOME/override.yaml" should not include '.github:'
    End

    It "expands env vars like HOME in user volume-maps entries"
      mkdir -p "$HOME/.config/ai-sandbox"
      cat > "$HOME/.config/ai-sandbox/volume-maps" <<'EOF'
# comment line should be ignored
$HOME/.extra-state

$HOME/.custom:/opt/custom
EOF
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should include "${HOME}/.extra-state:${HOME}/.extra-state"
      The contents of file "$HOME/override.yaml" should include "${HOME}/.custom:/opt/custom"
      The contents of file "$HOME/override.yaml" should not include 'comment'
    End

    It 'omits the extra_hosts key entirely when CLI_ADD_HOST is unset (nounset-safe)'
      # Deliberately do not set CLI_ADD_HOST: exercises the same call shape
      # as every other test in this Describe block, which invoke
      # generate_volume_override() directly rather than through
      # parse_options() (src/options.sh) -- confirms the function tolerates
      # running under `set -u` without CLI_ADD_HOST ever being declared.
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should not include 'extra_hosts'
    End

    It 'omits the extra_hosts key entirely when CLI_ADD_HOST is a declared-empty array'
      CLI_ADD_HOST=()
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should not include 'extra_hosts'
    End

    It 'emits an extra_hosts entry for each CLI_ADD_HOST spec'
      CLI_ADD_HOST=("myhost:192.168.65.254" "other:10.1.2.3")
      When call generate_volume_override "$HOME/override.yaml"
      The status should be success
      The contents of file "$HOME/override.yaml" should include 'extra_hosts:'
      The contents of file "$HOME/override.yaml" should include '- myhost:192.168.65.254'
      The contents of file "$HOME/override.yaml" should include '- other:10.1.2.3'
    End
  End
End
