# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly

Describe 'print_help() (src/help.sh)'
  Include "$PWD/bin/ai-sandbox.sh"

  # INTEGRATION CONTRACT: Flow's version probe greps `--help` output for these
  # two heading lines, byte-for-byte. Do not reword them.
  It 'contains the Flow-probed "Global commands:" heading line exactly'
    has_line() { print_help | grep -Fxq -- "$1"; }
    When call has_line 'Global commands:'
    The status should be success
  End

  It 'contains the Flow-probed "Per-instance commands" heading line exactly'
    has_line() { print_help | grep -Fxq -- "$1"; }
    When call has_line 'Per-instance commands (ai-sandbox <name> <command>):'
    The status should be success
  End

  # Parity: every long flag and short flag in a src/options.sh Phase 1 / Phase 3
  # case-arm label must appear in the help text, so a new flag without help fails
  # here. The removed-flag migration arms are excluded.
  It 'documents every long flag accepted by src/options.sh'
    missing_flags() {
      local help flag missing=""
      help="$(print_help)"
      while IFS= read -r flag; do
        case "${flag}" in
          --docker|--no-docker|--no-chromium|--force|--) continue ;;
        esac
        case "${help}" in
          *"${flag}"*) ;;
          *) missing="${missing} ${flag}" ;;
        esac
      done < <(grep -E '^[[:space:]]+-[^)]*\)[[:space:]]*$' "$PWD/src/options.sh" \
        | sed -E 's/^[[:space:]]+//; s/\)[[:space:]]*$//' \
        | tr '|' '\n' | grep -E '^--[a-z]' | sort -u)
      printf '%s' "${missing}"
    }
    When call missing_flags
    The output should eq ''
  End

  It 'documents every short flag accepted by src/options.sh'
    missing_flags() {
      local help flag missing=""
      help="$(print_help)"
      while IFS= read -r flag; do
        case "${flag}" in
          -D) continue ;;
        esac
        # Match as standalone token (not substring like -y in --yes)
        if grep -Eq -- "(^|[^-[:alnum:]])${flag}([^[:alnum:]-]|$)" <<< "${help}"; then
          :
        else
          missing="${missing} ${flag}"
        fi
      done < <(grep -E '^[[:space:]]+-[^)]*\)[[:space:]]*$' "$PWD/src/options.sh" \
        | sed -E 's/^[[:space:]]+//; s/\)[[:space:]]*$//' \
        | tr '|' '\n' | grep -E '^-[a-zA-Z]$' | sort -u)
      printf '%s' "${missing}"
    }
    When call missing_flags
    The output should eq ''
  End
End
