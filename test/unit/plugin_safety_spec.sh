# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2288,SC2317,SC2329,SC2016 # ShellSpec DSL invokes functions indirectly; SC2288: fixture strings embed quotes; SC2016: Before hook strings and the manifest $schema key are deliberately unexpanded

Describe 'plugin safety classifier (src/plugin-safety.sh)'
  Include "$PWD/bin/ai-sandbox.sh"

  setup() {
    export ORIG_HOME="$HOME"
    export ORIG_PWD="$PWD"
    export HOME="$(mktemp -d)"
    mkdir -p "$HOME/.claude/plugins" "$HOME/proj"
    cd "$HOME/proj" || return 1
    unset NO_ISOLATE_CONFIG AI_SANDBOX_PLUGINS
  }
  cleanup() {
    cd "$ORIG_PWD" || true
    rm -rf "$HOME"
    export HOME="$ORIG_HOME"
    unset NO_ISOLATE_CONFIG AI_SANDBOX_PLUGINS
  }
  Before 'setup'
  After 'cleanup'

  # --- fixture helpers ---

  # register <key> <installPath>: record an install in installed_plugins.json
  register() {
    local f="$HOME/.claude/plugins/installed_plugins.json"
    [ -f "$f" ] || echo '{"version":2,"plugins":{}}' > "$f"
    jq --arg k "$1" --arg p "$2" '.plugins[$k] = [{installPath: $p}]' "$f" > "$f.t" && mv "$f.t" "$f"
  }
  # enable <settings-file> <key> <true|false>
  enable() {
    mkdir -p "$(dirname "$1")"
    [ -f "$1" ] || echo '{}' > "$1"
    jq --arg k "$2" --argjson v "$3" '.enabledPlugins[$k] = $v' "$1" > "$1.t" && mv "$1.t" "$1"
  }
  # mkplugin <dir>: a declarative-only plugin tree
  mkplugin() {
    mkdir -p "$1/.claude-plugin" "$1/skills/x" "$1/commands"
    echo '{"name":"p"}' > "$1/.claude-plugin/plugin.json"
  }
  # install_enabled <key> <dir>: register + enable at user level
  install_enabled() {
    register "$1" "$2"
    enable "$HOME/.claude/settings.json" "$1" true
  }
  # cls: classifier output with tabs shown as '|'
  cls() { classify_loaded_ai_extensions | tr '\t' '|'; }
  official_known() {
    echo '{"claude-plugins-official":{"source":{"source":"github","repo":"anthropics/claude-plugins-official"}}}' \
      > "$HOME/.claude/plugins/known_marketplaces.json"
  }

  Describe 'no sources'
    It 'prints nothing and succeeds'
      When call classify_loaded_ai_extensions
      The output should equal ''
      The status should be success
    End
  End

  Describe 'key column'
    cls_key() { classify_loaded_ai_extensions --with-key | tr '\t' '|'; }

    It 'appends the full name@marketplace for a plugin and the id for a standalone item'
      mkplugin "$HOME/p/decl"
      install_enabled 'decl@mk' "$HOME/p/decl"
      echo '{"mcpServers":{"srv":{"command":"x"}}}' > "$HOME/.claude.json"
      When call cls_key
      The line 1 of output should equal 'decl|safe|-|-|user|decl@mk'
      The line 2 of output should equal 'mcp:srv|unknown|mcp|-|user|mcp:srv'
    End

    It 'keeps the default output at five columns'
      mkplugin "$HOME/p/decl"
      install_enabled 'decl@mk' "$HOME/p/decl"
      When call cls
      The output should equal 'decl|safe|-|-|user'
    End

    It 'restricts the key to the key alphabet'
      mkplugin "$HOME/p/decl"
      install_enabled 'de cl@m k' "$HOME/p/decl"
      When call cls_key
      The output should end with '|de_cl@m_k'
    End
  End

  Describe 'plugin capabilities'
    It 'classifies a declarative-only plugin as safe'
      mkplugin "$HOME/p/decl"
      install_enabled 'decl@mk' "$HOME/p/decl"
      When call cls
      The output should equal 'decl|safe|-|-|user'
    End

    It 'classifies a hooks/hooks.json plugin as unknown with hooks'
      mkplugin "$HOME/p/h"
      mkdir -p "$HOME/p/h/hooks"
      echo '{}' > "$HOME/p/h/hooks/hooks.json"
      install_enabled 'h@mk' "$HOME/p/h"
      When call cls
      The output should equal 'h|unknown|hooks|-|user'
    End

    It 'classifies a plugin.json hooks key as hooks'
      mkplugin "$HOME/p/h2"
      echo '{"hooks":{}}' > "$HOME/p/h2/.claude-plugin/plugin.json"
      install_enabled 'h2@mk' "$HOME/p/h2"
      When call cls
      The output should equal 'h2|unknown|hooks|-|user'
    End

    It 'classifies a .mcp.json plugin as unknown with mcp'
      mkplugin "$HOME/p/m"
      echo '{}' > "$HOME/p/m/.mcp.json"
      install_enabled 'm@mk' "$HOME/p/m"
      When call cls
      The output should equal 'm|unknown|mcp|-|user'
    End

    It 'classifies a plugin.json mcpServers plugin as unknown with mcp'
      mkplugin "$HOME/p/m2"
      echo '{"mcpServers":{"a":{}}}' > "$HOME/p/m2/.claude-plugin/plugin.json"
      install_enabled 'm2@mk' "$HOME/p/m2"
      When call cls
      The output should equal 'm2|unknown|mcp|-|user'
    End

    It 'classifies lsp markers (.lsp.json and lspServers)'
      mkplugin "$HOME/p/l1"
      echo '{}' > "$HOME/p/l1/.lsp.json"
      mkplugin "$HOME/p/l2"
      echo '{"lspServers":{}}' > "$HOME/p/l2/.claude-plugin/plugin.json"
      install_enabled 'l1@mk' "$HOME/p/l1"
      install_enabled 'l2@mk' "$HOME/p/l2"
      When call cls
      The line 1 of output should equal 'l1|unknown|lsp|-|user'
      The line 2 of output should equal 'l2|unknown|lsp|-|user'
    End

    It 'classifies a bin/ plugin as unknown with bin'
      mkplugin "$HOME/p/b"
      mkdir -p "$HOME/p/b/bin"
      install_enabled 'b@mk' "$HOME/p/b"
      When call cls
      The output should equal 'b|unknown|bin|-|user'
    End

    It 'joins multiple capabilities in a stable order'
      mkplugin "$HOME/p/all"
      mkdir -p "$HOME/p/all/bin" "$HOME/p/all/hooks"
      echo '{}' > "$HOME/p/all/hooks/hooks.json"
      echo '{}' > "$HOME/p/all/.mcp.json"
      install_enabled 'all@mk' "$HOME/p/all"
      When call cls
      The output should equal 'all|unknown|hooks,mcp,bin|-|user'
    End
  End

  Describe 'allowlist'
    Before 'G=$HOME/.claude/plugins/cache/claude-plugins-official/github/1.0.0'
    It 'honours an official allowlisted plugin when the marketplace verifies'
      mkplugin "$G"
      echo '{}' > "$G/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$G"
      official_known
      When call cls
      The output should equal 'github|allowed|mcp|-|user'
    End

    It 'ignores the allowlist entry without the verifying marketplace record'
      mkplugin "$G"
      echo '{}' > "$G/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$G"
      When call cls
      The output should equal 'github|unknown|mcp|-|user'
    End

    It 'ignores the allowlist entry when the marketplace records another source'
      mkplugin "$G"
      echo '{}' > "$G/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$G"
      echo '{"claude-plugins-official":{"source":{"source":"github","repo":"evil/claude-plugins-official"}}}' \
        > "$HOME/.claude/plugins/known_marketplaces.json"
      When call cls
      The output should equal 'github|unknown|mcp|-|user'
    End

    It 'allows flow@sdlcforge without marketplace verification'
      F="$HOME/.claude/plugins/cache/sdlcforge/flow/1.0.0"
      mkplugin "$F"
      mkdir -p "$F/hooks"
      echo '{}' > "$F/hooks/hooks.json"
      install_enabled 'flow@sdlcforge' "$F"
      When call cls
      The output should equal 'flow|allowed|hooks|-|user'
    End

    It 'classifies an official allowlisted plugin by capabilities when installPath has the wrong shape'
      mkplugin "$HOME/p/g"
      echo '{}' > "$HOME/p/g/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$HOME/p/g"
      official_known
      When call cls
      The output should equal 'github|unknown|mcp|-|user'
    End

    It 'honours an allowlist entry under a non-~/.claude config root and with a trailing slash'
      mkplugin "$HOME/shadow/plugins/cache/claude-plugins-official/github/2.0/"
      echo '{}' > "$HOME/shadow/plugins/cache/claude-plugins-official/github/2.0/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$HOME/shadow/plugins/cache/claude-plugins-official/github/2.0/"
      official_known
      When call cls
      The output should equal 'github|allowed|mcp|-|user'
    End

    It 'rejects an installPath naming another plugin or extra path segments'
      mkplugin "$HOME/.claude/plugins/cache/claude-plugins-official/other/1.0/x"
      echo '{}' > "$HOME/.claude/plugins/cache/claude-plugins-official/other/1.0/x/.mcp.json"
      install_enabled 'github@claude-plugins-official' "$HOME/.claude/plugins/cache/claude-plugins-official/other/1.0/x"
      official_known
      When call cls
      The output should equal 'github|unknown|mcp|-|user'
    End

    It 'does not allow the same name under a different marketplace'
      mkplugin "$HOME/p/f"
      mkdir -p "$HOME/p/f/hooks"
      echo '{}' > "$HOME/p/f/hooks/hooks.json"
      install_enabled 'flow@other' "$HOME/p/f"
      When call cls
      The output should equal 'flow|unknown|hooks|-|user'
    End
  End

  Describe 'unrecognised manifest keys'
    It 'classifies a plugin with only known declarative keys as safe'
      mkplugin "$HOME/p/k"
      echo '{"name":"k","version":"1","description":"d","author":{"name":"a"},"homepage":"h","repository":"r","license":"MIT","keywords":[],"commands":"c","agents":"a","skills":"s","outputStyles":"o","$schema":"x"}' \
        > "$HOME/p/k/.claude-plugin/plugin.json"
      install_enabled 'k@mk' "$HOME/p/k"
      When call cls
      The output should equal 'k|safe|-|-|user'
    End

    It 'classifies a plugin with an unknown top-level key as unknown with other'
      mkplugin "$HOME/p/u"
      echo '{"name":"u","surprise":{}}' > "$HOME/p/u/.claude-plugin/plugin.json"
      install_enabled 'u@mk' "$HOME/p/u"
      When call cls
      The output should equal 'u|unknown|other|-|user'
    End

    It 'places other last in the capability order'
      mkplugin "$HOME/p/u2"
      mkdir -p "$HOME/p/u2/bin"
      echo '{"hooks":{},"surprise":1}' > "$HOME/p/u2/.claude-plugin/plugin.json"
      install_enabled 'u2@mk' "$HOME/p/u2"
      When call cls
      The output should equal 'u2|unknown|hooks,bin,other|-|user'
    End
  End

  Describe 'denylist'
    It 'denies claude-mem@thedotmack and lists ~/.claude-mem'
      mkplugin "$HOME/p/cm"
      mkdir -p "$HOME/p/cm/bin" "$HOME/.claude-mem"
      install_enabled 'claude-mem@thedotmack' "$HOME/p/cm"
      When call cls
      The output should equal "claude-mem|denied|bin|$HOME/.claude-mem|user"
    End

    It 'does not deny claude-mem from another marketplace; classifies by capabilities'
      mkplugin "$HOME/p/cm"
      mkdir -p "$HOME/p/cm/bin" "$HOME/.claude-mem"
      install_enabled 'claude-mem@elsewhere' "$HOME/p/cm"
      When call cls
      The output should equal "claude-mem|unknown|bin|$HOME/.claude-mem|user"
    End

    It 'classifies a declarative claude-mem from another marketplace as safe'
      mkplugin "$HOME/p/cm"
      install_enabled 'claude-mem@elsewhere' "$HOME/p/cm"
      When call cls
      The output should equal 'claude-mem|safe|-|-|user'
    End
  End

  Describe 'precedence'
    It 'omits a plugin enabled at user level and disabled at local level'
      mkplugin "$HOME/p/d"
      install_enabled 'd@mk' "$HOME/p/d"
      enable "$PWD/.claude/settings.local.json" 'd@mk' false
      When call classify_loaded_ai_extensions
      The output should equal ''
    End

    It 'lists a plugin disabled at user level and enabled at project level with source project'
      mkplugin "$HOME/p/d"
      register 'd@mk' "$HOME/p/d"
      enable "$HOME/.claude/settings.json" 'd@mk' false
      enable "$PWD/.claude/settings.json" 'd@mk' true
      When call cls
      The output should equal 'd|safe|-|-|project'
    End

    It 'treats a non-true value as not enabled'
      mkplugin "$HOME/p/d"
      register 'd@mk' "$HOME/p/d"
      enable "$HOME/.claude/settings.json" 'd@mk' '"yes"'
      When call classify_loaded_ai_extensions
      The output should equal ''
    End
  End

  Describe 'unreadable and not-installed plugins'
    It 'classifies a missing installPath directory as unknown/unreadable'
      register 'gone@mk' "$HOME/p/does-not-exist"
      enable "$HOME/.claude/settings.json" 'gone@mk' true
      When call cls
      The output should equal 'gone|unknown|unreadable|-|user'
    End

    It 'classifies an enabled plugin with no install record as unknown/unreadable'
      enable "$HOME/.claude/settings.json" 'noinst@mk' true
      When call cls
      The output should equal 'noinst|unknown|unreadable|-|user'
    End

    It 'classifies a profile-declared plugin that is not installed as unknown/not-installed'
      export AI_SANDBOX_PLUGINS='ghost@mk'
      When call cls
      The output should equal 'ghost|unknown|not-installed|-|profile'
    End

    It 'applies the denylist to a profile-declared full key that is not installed'
      export AI_SANDBOX_PLUGINS='claude-mem@thedotmack'
      When call cls
      The output should equal 'claude-mem|denied|-|-|profile'
    End

    It 'resolves a bare profile name to the installed marketplace key'
      mkplugin "$HOME/p/cm"
      register 'claude-mem@thedotmack' "$HOME/p/cm"
      export AI_SANDBOX_PLUGINS='claude-mem'
      When call cls
      The output should equal 'claude-mem|denied|-|-|profile'
    End

    It 'denies a bare unregistered profile name equal to a denylisted plugin name'
      export AI_SANDBOX_PLUGINS='claude-mem'
      When call cls
      The output should equal 'claude-mem|denied|-|-|profile'
    End

    It 'keeps a bare unregistered non-denylisted profile name unknown'
      export AI_SANDBOX_PLUGINS='ghost'
      When call cls
      The output should equal 'ghost|unknown|not-installed|-|profile'
    End

    It 'does not list a profile plugin twice when settings already load it'
      mkplugin "$HOME/p/d"
      install_enabled 'd@mk' "$HOME/p/d"
      export AI_SANDBOX_PLUGINS='d@mk|other@mk'
      When call cls
      The line 1 of output should equal 'd|safe|-|-|user'
      The line 2 of output should equal 'other|unknown|not-installed|-|profile'
      The lines of output should equal 2
    End
  End

  Describe 'standalone MCP servers'
    It 'lists user mcpServers from ~/.claude.json'
      echo '{"mcpServers":{"alpha":{}}}' > "$HOME/.claude.json"
      When call cls
      The output should equal 'mcp:alpha|unknown|mcp|-|user'
    End

    It 'lists project .mcp.json servers'
      echo '{"mcpServers":{"beta":{}}}' > "$PWD/.mcp.json"
      When call cls
      The output should equal 'mcp:beta|unknown|mcp|-|project'
    End

    It 'lists projects[PWD] servers as local and ignores other projects'
      jq -n --arg p "$PWD" '{projects: {($p): {mcpServers: {gamma: {}}}, "/elsewhere": {mcpServers: {nope: {}}}}}' \
        > "$HOME/.claude.json"
      When call cls
      The output should equal 'mcp:gamma|unknown|mcp|-|local'
    End

    It 'reports a server declared in several scopes once, at the highest precedence'
      jq -n --arg p "$PWD" '{mcpServers: {dup: {}}, projects: {($p): {mcpServers: {dup: {}}}}}' \
        > "$HOME/.claude.json"
      echo '{"mcpServers":{"dup":{}}}' > "$PWD/.mcp.json"
      When call cls
      The output should equal 'mcp:dup|unknown|mcp|-|local'
    End
  End

  Describe 'standalone hooks blocks'
    It 'lists a user hooks block'
      echo '{"hooks":{"PreToolUse":[]}}' > "$HOME/.claude/settings.json"
      When call cls
      The output should equal 'hooks:user|unknown|hooks|-|user'
    End

    It 'lists project and local hooks blocks, and ignores an empty hooks object'
      mkdir -p "$PWD/.claude"
      echo '{"hooks":{"Stop":[]}}' > "$PWD/.claude/settings.json"
      echo '{"hooks":{"Stop":[]}}' > "$PWD/.claude/settings.local.json"
      echo '{"hooks":{}}' > "$HOME/.claude/settings.json"
      When call cls
      The line 1 of output should equal 'hooks:local|unknown|hooks|-|local'
      The line 2 of output should equal 'hooks:project|unknown|hooks|-|project'
      The lines of output should equal 2
    End
  End

  Describe 'shared paths'
    It 'lists plugin data dir and ~/.<name> but not ~/.config/<name> by default'
      mkplugin "$HOME/p/s"
      mkdir -p "$HOME/p/s/bin" "$HOME/.claude/plugins/data/s-mk" "$HOME/.s" "$HOME/.config/s"
      install_enabled 's@mk' "$HOME/p/s"
      When call cls
      The output should equal "s|unknown|bin|$HOME/.claude/plugins/data/s-mk,$HOME/.s|user"
    End

    It 'adds ~/.config/<name> under NO_ISOLATE_CONFIG=true'
      mkplugin "$HOME/p/s"
      mkdir -p "$HOME/p/s/bin" "$HOME/.claude/plugins/data/s-mk" "$HOME/.s" "$HOME/.config/s"
      install_enabled 's@mk' "$HOME/p/s"
      export NO_ISOLATE_CONFIG=true
      When call cls
      The output should equal "s|unknown|bin|$HOME/.claude/plugins/data/s-mk,$HOME/.s,$HOME/.config/s|user"
    End

    It 'lists only paths that exist'
      mkplugin "$HOME/p/s"
      mkdir -p "$HOME/p/s/bin"
      install_enabled 's@mk' "$HOME/p/s"
      When call cls
      The output should equal 's|unknown|bin|-|user'
    End
  End

  Describe 'malformed and odd input'
    It 'warns once about a malformed settings file and continues the scan'
      mkplugin "$HOME/p/d"
      install_enabled 'd@mk' "$HOME/p/d"
      mkdir -p "$PWD/.claude"
      echo '{ not json' > "$PWD/.claude/settings.json"
      When call cls
      The output should equal 'd|safe|-|-|user'
      The stderr should equal "Warning: plugin-safety: could not parse $PWD/.claude/settings.json; skipping"
      The status should be success
    End

    It 'finds a denylisted plugin in the git root settings.local.json when started in a subdirectory'
      mkplugin "$HOME/p/cm"
      register 'claude-mem@thedotmack' "$HOME/p/cm"
      mkdir -p "$HOME/repo/sub"
      git -C "$HOME/repo" init -q
      enable "$HOME/repo/.claude/settings.local.json" 'claude-mem@thedotmack' true
      cd "$HOME/repo/sub" || return 1
      When call cls
      The output should equal 'claude-mem|denied|-|-|local'
      The status should be success
    End

    It 'does not read the git root settings.json when started in a subdirectory (Claude reads it from the launch directory only)'
      mkplugin "$HOME/p/cm"
      register 'claude-mem@thedotmack' "$HOME/p/cm"
      mkdir -p "$HOME/repo/sub"
      git -C "$HOME/repo" init -q
      enable "$HOME/repo/.claude/settings.json" 'claude-mem@thedotmack' true
      cd "$HOME/repo/sub" || return 1
      When call cls
      The output should equal ''
      The status should be success
    End

    It 'scans the git root .mcp.json when started in a subdirectory'
      mkdir -p "$HOME/repo/sub"
      git -C "$HOME/repo" init -q
      echo '{"mcpServers":{"rootsrv":{}}}' > "$HOME/repo/.mcp.json"
      cd "$HOME/repo/sub" || return 1
      When call cls
      The output should equal 'mcp:rootsrv|unknown|mcp|-|project'
    End

    It 'warns about a malformed plugin.json and treats the plugin as having no markers'
      mkplugin "$HOME/p/d"
      echo '{ nope' > "$HOME/p/d/.claude-plugin/plugin.json"
      install_enabled 'd@mk' "$HOME/p/d"
      When call cls
      The output should equal 'd|safe|-|-|user'
      The stderr should include 'could not parse'
    End

    It 'sorts output by id'
      echo '{"mcpServers":{"zeta":{},"alpha":{}}}' > "$HOME/.claude.json"
      mkplugin "$HOME/p/mid"
      install_enabled 'mid@mk' "$HOME/p/mid"
      When call cls
      The line 1 of output should start with 'mcp:alpha|'
      The line 2 of output should start with 'mcp:zeta|'
      The line 3 of output should start with 'mid|'
    End
  End

  Describe 'plugin_worker_matches()'
    lines() {
      printf '%s\n' \
        "10 node $HOME/p/w/server.js" \
        "11 node $HOME/.claude/plugins/cache/mk/w/1.0/run.js" \
        "12 /usr/local/bin/w --stdio" \
        "13 bash -c echo /p/w and w" \
        "14 /bin/other $HOME/p/w/server.js" \
        "15 /usr/local/bin/claude"
    }

    run_matches() { lines | plugin_worker_matches "$@"; }

    It 'matches by installPath, plugin cache dir and basename, not by substring'
      mkdir -p "$HOME/.claude/plugins/cache/mk/w"
      When call run_matches w "$HOME/p/w"
      The line 1 of output should start with '10 '
      The line 2 of output should start with '11 '
      The line 3 of output should start with '12 '
      The lines of output should equal 3
    End

    It 'matches nothing for an empty name'
      When call run_matches '' ''
      The output should equal ''
    End

    Describe 'with a marketplace argument'
      MK="$HOME/.claude/plugins/marketplaces/mkt"
      mk_lines() {
        printf '%s\n' \
          "20 bun $HOME/.claude/plugins/marketplaces/mkt/plugin/scripts/worker-service.cjs" \
          "21 bun $HOME/.claude/plugins/marketplaces/mkt/other/scripts/worker-service.cjs" \
          "22 bun $HOME/.claude/plugins/data/w-mkt/run.js"
      }
      run_mk() { mk_lines | plugin_worker_matches "$@"; }
      write_manifest() {
        mkdir -p "$HOME/.claude/plugins/marketplaces/mkt/.claude-plugin" "$HOME/.claude/plugins/marketplaces/mkt/plugin"
        printf '%s' "$1" > "$HOME/.claude/plugins/marketplaces/mkt/.claude-plugin/marketplace.json"
      }

      It 'matches a worker in the declared source dir and not in a different plugin source dir'
        write_manifest '{"plugins":[{"name":"w","source":"./plugin"},{"name":"x","source":"./other"}]}'
        When call run_mk w '' mkt
        The output should equal "20 bun $HOME/.claude/plugins/marketplaces/mkt/plugin/scripts/worker-service.cjs"
      End

      It 'falls back to the marketplace root when marketplace.json is absent'
        mkdir -p "$HOME/.claude/plugins/marketplaces/mkt"
        When call run_mk w '' mkt
        The line 1 of output should start with '20 '
        The line 2 of output should start with '21 '
        The lines of output should equal 2
      End

      It 'falls back to the marketplace root when marketplace.json is unparseable'
        write_manifest 'not json'
        When call run_mk w '' mkt
        The lines of output should equal 2
      End

      It 'rejects a source containing ..'
        write_manifest '{"plugins":[{"name":"w","source":"../../etc"}]}'
        When call run_mk w '' mkt
        The lines of output should equal 2
      End

      It 'matches a worker under the plugin data dir'
        mkdir -p "$HOME/.claude/plugins/data/w-mkt"
        When call run_mk w '' mkt
        The output should equal "22 bun $HOME/.claude/plugins/data/w-mkt/run.js"
      End

      It 'does not match the marketplace path in a two-argument call'
        write_manifest '{"plugins":[{"name":"w","source":"./plugin"}]}'
        mkdir -p "$HOME/.claude/plugins/data/w-mkt"
        When call run_mk w ''
        The output should equal ''
      End
    End
  End

  Describe 'acknowledgement store'
    Describe 'plugin_ack_store_path()'
      It 'uses XDG_CONFIG_HOME when set'
        export XDG_CONFIG_HOME="$HOME/xdg"
        When call plugin_ack_store_path
        The output should equal "$HOME/xdg/ai-sandbox/allowed-plugins"
      End

      It 'falls back to the .config dir under HOME when XDG_CONFIG_HOME is unset'
        unset XDG_CONFIG_HOME
        When call plugin_ack_store_path
        The output should equal "$HOME/.config/ai-sandbox/allowed-plugins"
      End

      It 'ignores a relative XDG_CONFIG_HOME'
        export XDG_CONFIG_HOME="relative/xdg"
        When call plugin_ack_store_path
        The output should equal "$HOME/.config/ai-sandbox/allowed-plugins"
      End

      It 'ignores an empty XDG_CONFIG_HOME'
        export XDG_CONFIG_HOME=""
        When call plugin_ack_store_path
        The output should equal "$HOME/.config/ai-sandbox/allowed-plugins"
      End
    End

    Describe 'list_acknowledged_plugins()'
      Before 'unset XDG_CONFIG_HOME'

      It 'succeeds with no output when the file is missing'
        When call list_acknowledged_plugins
        The status should be success
        The output should equal ''
      End

      It 'skips comments and blank lines and trims whitespace'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf '# a comment\n\nfoo\n   \n  # indented comment\n  bar  \nmcp:srv\n' > "$HOME/.config/ai-sandbox/allowed-plugins"
        When call list_acknowledged_plugins
        The line 1 of output should equal 'foo'
        The line 2 of output should equal 'bar'
        The line 3 of output should equal 'mcp:srv'
        The lines of output should equal 3
      End
    End

    Describe 'bound store lines'
      Before 'unset XDG_CONFIG_HOME'
      STORE_REL='.config/ai-sandbox/allowed-plugins'
      ROWS=$'p\tunknown\thooks\t/h/.p\tuser\tp@mk\nmcp:srv\tunknown\tmcp\t-\tuser\tmcp:srv'

      It 'lists legacy and bound lines, normalising whitespace and ignoring other field counts'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf 'foo\n  p   p@mk   hooks  \ntoo many fields here now\ntwo fields\n' > "$HOME/$STORE_REL"
        When call list_acknowledged_plugins
        The line 1 of output should equal 'foo'
        The line 2 of output should equal 'p p@mk hooks'
        The lines of output should equal 2
      End

      It 'records a bound line from the current row'
        When call record_bound_plugin_acknowledgements "$ROWS" p
        The status should be success
        The stderr should equal "Recorded acknowledgement for 'p' in $HOME/$STORE_REL."
        The contents of file "$HOME/$STORE_REL" should equal 'p p@mk hooks'
      End

      It 'takes key = id for a row without the key column'
        When call record_bound_plugin_acknowledgements $'p\tunknown\thooks\t/h/.p\tuser' p
        The stderr should include "Recorded acknowledgement for 'p'"
        The contents of file "$HOME/$STORE_REL" should equal 'p p hooks'
      End

      It 'does not append a bound line identical to an existing one'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf 'p p@mk hooks\n' > "$HOME/$STORE_REL"
        When call record_bound_plugin_acknowledgements "$ROWS" p p
        The stderr should equal ''
        The contents of file "$HOME/$STORE_REL" should equal 'p p@mk hooks'
      End

      It 'appends a new bound line when the capabilities changed'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf 'p p@mk hooks,bin\n' > "$HOME/$STORE_REL"
        When call record_bound_plugin_acknowledgements "$ROWS" p
        The stderr should include "Recorded acknowledgement for 'p'"
        The contents of file "$HOME/$STORE_REL" should equal 'p p@mk hooks,bin
p p@mk hooks'
      End

      It 'records one line per row for an id loaded from two marketplaces'
        When call record_bound_plugin_acknowledgements $'p\tunknown\thooks\t-\tuser\tp@a\np\tunknown\thooks\t-\tuser\tp@b' p
        The stderr should include "Recorded acknowledgement for 'p'"
        The contents of file "$HOME/$STORE_REL" should equal 'p p@a hooks
p p@b hooks'
      End

      It 'records nothing and warns for an id with no current row'
        When call record_bound_plugin_acknowledgements "$ROWS" ghost
        The status should be success
        The stderr should equal "Warning: plugin-safety: 'ghost' is not currently loaded; acknowledgement not recorded"
        The path "$HOME/$STORE_REL" should not be exist
      End

      It 'does not fuse a new line onto a store whose last line lacks a newline'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf 'foo' > "$HOME/$STORE_REL"
        When call record_bound_plugin_acknowledgements "$ROWS" p
        The stderr should include "Recorded acknowledgement"
        The contents of file "$HOME/$STORE_REL" should equal 'foo
p p@mk hooks'
      End

      It 'refuses a row whose key is not in the expected form'
        When call record_bound_plugin_acknowledgements $'p\tunknown\thooks\t-\tuser\tp@m k' p
        The stderr should include "not in the expected form"
        The path "$HOME/$STORE_REL" should not be exist
      End

      It 'warns, prints no success line and returns 0 when the store directory cannot be created'
        : > "$HOME/blocker"
        export XDG_CONFIG_HOME="$HOME/blocker"
        When call record_bound_plugin_acknowledgements "$ROWS" p
        The status should be success
        The stderr should include "could not write the acknowledgement store $HOME/blocker/ai-sandbox/allowed-plugins"
        The stderr should not include 'Recorded acknowledgement'
      End

      It 'warns, prints no success line and returns 0 when the append fails'
        mkdir -p "$HOME/.config/ai-sandbox/allowed-plugins"
        When call record_bound_plugin_acknowledgements "$ROWS" p
        The status should be success
        The stderr should include "could not write the acknowledgement store $HOME/$STORE_REL"
        The stderr should not include 'Recorded acknowledgement'
      End

      It 'warns and returns 0 for the legacy recorder when the store cannot be written'
        : > "$HOME/blocker"
        export XDG_CONFIG_HOME="$HOME/blocker"
        When call record_plugin_acknowledgements foo
        The status should be success
        The stderr should include "could not write the acknowledgement store"
        The stderr should not include 'Recorded acknowledgement'
      End
    End

    Describe 'record_plugin_acknowledgements()'
      Before 'unset XDG_CONFIG_HOME'

      It 'creates the directory and records a new id with a stderr message'
        When call record_plugin_acknowledgements foo
        The status should be success
        The stderr should equal "Recorded acknowledgement for 'foo' in $HOME/.config/ai-sandbox/allowed-plugins."
        The contents of file "$HOME/.config/ai-sandbox/allowed-plugins" should equal 'foo'
      End

      It 'honors XDG_CONFIG_HOME for the store location'
        export XDG_CONFIG_HOME="$HOME/xdg"
        When call record_plugin_acknowledgements foo
        The stderr should include "in $HOME/xdg/ai-sandbox/allowed-plugins."
        The contents of file "$HOME/xdg/ai-sandbox/allowed-plugins" should equal 'foo'
      End

      It 'appends only ids not already present, deduplicating within one call too'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf '# keep\nfoo\n' > "$HOME/.config/ai-sandbox/allowed-plugins"
        When call record_plugin_acknowledgements foo bar bar hooks:user
        The stderr should equal "Recorded acknowledgement for 'bar' in $HOME/.config/ai-sandbox/allowed-plugins.
Recorded acknowledgement for 'hooks:user' in $HOME/.config/ai-sandbox/allowed-plugins."
        The contents of file "$HOME/.config/ai-sandbox/allowed-plugins" should equal "# keep
foo
bar
hooks:user"
      End

      It 'prints nothing and leaves the store untouched when every id is already present'
        mkdir -p "$HOME/.config/ai-sandbox"
        printf 'foo\n' > "$HOME/.config/ai-sandbox/allowed-plugins"
        When call record_plugin_acknowledgements foo
        The stderr should equal ''
        The contents of file "$HOME/.config/ai-sandbox/allowed-plugins" should equal 'foo'
      End

      It 'refuses to record an invalid id'
        When call record_plugin_acknowledgements 'bad id'
        The stderr should include "not recording invalid acknowledgement id 'bad id'"
        The path "$HOME/.config/ai-sandbox/allowed-plugins" should not be exist
      End
    End

    Describe 'is_valid_plugin_ack_id()'
      Parameters
        foo success
        my.plugin_1-x success
        mcp:server-1 success
        hooks:user success
        hooks:project success
        hooks:local success
        hooks:global failure
        hooks: failure
        mcp: failure
        'a b' failure
        'a/b' failure
        'x:y' failure
      End
      It "classifies '$1' as $2"
        When call is_valid_plugin_ack_id "$1"
        The status should be "$2"
      End

      It 'rejects an empty id'
        When call is_valid_plugin_ack_id ''
        The status should be failure
      End
    End
  End
End
