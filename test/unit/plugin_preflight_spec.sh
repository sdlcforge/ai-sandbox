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

  Describe 'check_host_plugin_conflicts()'
    It 'bypasses when AI_SANDBOX_SKIP_PLUGIN_CHECK=1'
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      QUIET=0
      When call check_host_plugin_conflicts
      The status should be success
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'Skipping'
    End

    It 'bypasses silently when AI_SANDBOX_SKIP_PLUGIN_CHECK=1 and QUIET=1'
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      QUIET=1
      When call check_host_plugin_conflicts
      The status should be success
      The output should eq ''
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

  Describe 'check_host_plugin_conflicts() refusal and skip'
    home_differs_from_canonical_system_home() { return 1; }
    gather_plugin_conflicts() {
      _PLUGIN_CONFLICTS_CLAUDE="4242 claude"
      _PLUGIN_CONFLICTS_WORKERS=""
    }

    It 'writes the refusal banner to stderr and nothing to stdout'
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK
      EFFECTIVE_MODE=mirror
      When call check_host_plugin_conflicts
      The status should be failure
      The output should eq ''
      The error should include 'host processes would conflict with plugins running in the VM'
      The error should include '4242'
    End

    It 'calls the home check with a non-test-check label so warnings are not mislabelled'
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK
      EFFECTIVE_MODE=mirror
      home_differs_from_canonical_system_home() { echo "label=$1" >&2; return 1; }
      When call check_host_plugin_conflicts
      The status should be failure
      The error should include 'label=plugin-preflight'
    End

    It 'skips without gathering when HOME differs from the canonical home'
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK
      EFFECTIVE_MODE=mirror
      QUIET=0
      home_differs_from_canonical_system_home() { return 0; }
      gather_plugin_conflicts() { echo "gatherer called" >&2; return 0; }
      When call check_host_plugin_conflicts
      The status should be success
      The output should eq ''
      The error should include 'Skipping'
      The error should not include 'gatherer called'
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
