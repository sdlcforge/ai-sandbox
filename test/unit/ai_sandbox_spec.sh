# shellcheck shell=bash
# shellcheck disable=SC2034,SC2155,SC2317,SC2329 # ShellSpec DSL invokes functions indirectly and checks variables via framework assertions
#                                         ^ 'docker()' doesn't think 'docker()' calls are called

Describe 'ai-sandbox.sh'
  Include "$PWD/bin/ai-sandbox.sh"

  Describe 'check_docker()'
    It 'succeeds and prints confirmed when docker is running'
      QUIET=0
      docker() { if [ "$1" = "info" ]; then return 0; fi; }
      When call check_docker
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'confirmed.'
      The status should be success
    End

    It 'fails and prints message arg when docker is not running'
      QUIET=0
      docker() { if [ "$1" = "info" ]; then return 1; fi; }
      When call check_docker "starting..."
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'starting...'
      The status should be failure
    End

    It 'fails and prints default message when docker is not running and no arg'
      QUIET=0
      docker() { if [ "$1" = "info" ]; then return 1; fi; }
      When call check_docker ""
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'NOT running.'
      The status should be failure
    End

    It 'prints nothing when QUIET=1 (quiet mode)'
      QUIET=1
      docker() { if [ "$1" = "info" ]; then return 0; fi; }
      When call check_docker
      The output should eq ''
      The status should be success
    End
  End

  Describe 'download_tool()'
    setup() {
      export TOOL_CACHE_DIR="$(mktemp -d)"
    }
    cleanup() {
      rm -rf "$TOOL_CACHE_DIR"
    }
    Before 'setup'
    After 'cleanup'

    It 'downloads when file does not exist'
      QUIET=0
      # Use the last positional arg (rather than a fixed "$6") for the
      # destination path: QUIET=0 here routes download_tool() through its
      # "curl -f -SL ... -o <dest>" (5-arg) branch rather than the default
      # "curl --progress-bar ... -o <dest>" (6-arg) branch, so a fixed index
      # would be wrong for one of the two branches.
      curl() { touch "${!#}"; return 0; }
      When call download_tool "https://example.com/tool.tar.gz" "tool.tar.gz"
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'Downloading tool.tar.gz'
      The status should be success
    End

    It 'skips when file already exists'
      QUIET=0
      touch "${TOOL_CACHE_DIR}/tool.tar.gz"
      When call download_tool "https://example.com/tool.tar.gz" "tool.tar.gz"
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'already exists'
      The status should be success
    End
  End

  Describe 'resolve_and_download_tools()'
    # Followup C35w: a bare `curl ... | jq ...` pipe's `$?` reflects only
    # jq's exit status (jq exits 0 on the empty stdin a failed curl
    # produces), so a curl failure used to be silently swallowed rather than
    # triggering the `|| <fallback-to-cache>` branch. curl/jq are mocked
    # here to simulate that failure (e.g. a GitHub API rate-limit); the real
    # download_tool is stubbed out to keep this test network-free.
    setup() {
      export TOOL_CACHE_DIR="$(mktemp -d)"
      export HOST_HOME="$(mktemp -d)"
      export HOST_ARCH="arm64"
      touch "${HOST_HOME}/.claude.json"
      download_tool() { :; }
      curl() { return 22; }
      jq() { return 0; }
    }
    cleanup() {
      rm -rf "${TOOL_CACHE_DIR}" "${HOST_HOME}"
    }
    Before 'setup'
    After 'cleanup'

    It 'falls back to the cached version on curl failure, even when the caller has not set pipefail'
      touch "${TOOL_CACHE_DIR}/bun-install-1.2.3.sh"
      touch "${TOOL_CACHE_DIR}/git-delta_9.9.9_${HOST_ARCH}.deb"
      touch "${TOOL_CACHE_DIR}/go9.9.9.linux-${HOST_ARCH}.tar.gz" # upstream go versions already carry the "go" prefix
      touch "${TOOL_CACHE_DIR}/nvm-install-9.9.9.sh"
      touch "${TOOL_CACHE_DIR}/zsh-in-docker-9.9.9.sh"
      touch "${TOOL_CACHE_DIR}/golangci-lint-install-9.9.9.sh"
      touch "${TOOL_CACHE_DIR}/s6-overlay-noarch-9.9.9.tar.xz"
      # Simulate a caller that hasn't already enabled pipefail (index.sh
      # does, but this proves resolve_and_download_tools() no longer
      # depends on that -- see its own pipefail scoping).
      set +o pipefail
      When call resolve_and_download_tools
      The status should be success
      The variable BUN_VERSION should eq '1.2.3'
      The variable GIT_DELTA_VERSION should eq '9.9.9'
      The variable GO_VERSION should eq 'go9.9.9'
      The variable NVM_VERSION should eq '9.9.9'
      The variable ZSH_IN_DOCKER_VERSION should eq '9.9.9'
      The variable GOLANGCI_LINT_VERSION should eq '9.9.9'
      The variable S6_OVERLAY_VERSION should eq '9.9.9'
    End

    It 'fails closed with a clear error when curl fails and no cached fallback exists'
      set +o pipefail
      When call resolve_and_download_tools
      The status should be failure
      The stderr should include 'could not resolve'
      The stderr should include 'BUN_VERSION'
    End
  End

  Describe 'profile_image_suffix()'
    # The suffix now folds in a digest of $HOME (task phase-01/001) so two
    # builds with the same profile composition but a different effective
    # mirrored home never collide on the same image tag. Tests below pin
    # HOME to fixed values so the home-hash component is deterministic
    # without depending on the real invoking user's $HOME.
    setup() {
      export HOME='/tmp/ai-sandbox-test-home-a'
    }
    Before 'setup'

    It 'returns profile-<hash>-home<hash> when PROFILE_COMPOSITION_HASH is set'
      PROFILE_COMPOSITION_HASH=a1b2c3d4
      When call profile_image_suffix
      The output should match pattern 'profile-a1b2c3d4-home????????'
    End

    It 'returns profile-default-home<hash> when PROFILE_COMPOSITION_HASH is unset'
      unset PROFILE_COMPOSITION_HASH
      When call profile_image_suffix
      The output should match pattern 'profile-default-home????????'
    End

    It 'returns profile-default-home<hash> when PROFILE_COMPOSITION_HASH is empty'
      PROFILE_COMPOSITION_HASH=
      When call profile_image_suffix
      The output should match pattern 'profile-default-home????????'
    End

    It 'produces the same suffix for the same HOME and PROFILE_COMPOSITION_HASH'
      PROFILE_COMPOSITION_HASH=a1b2c3d4
      first="$(profile_image_suffix)"
      second="$(profile_image_suffix)"
      When call test "${first}" = "${second}"
      The status should be success
    End

    It 'produces a different suffix for a different HOME with the same PROFILE_COMPOSITION_HASH'
      PROFILE_COMPOSITION_HASH=a1b2c3d4
      first="$(profile_image_suffix)"
      HOME='/tmp/ai-sandbox-test-home-b'
      second="$(profile_image_suffix)"
      When call test "${first}" != "${second}"
      The status should be success
    End
  End

  Describe 'variant_image_tag()'
    setup() {
      export HOME='/tmp/ai-sandbox-test-home-a'
    }
    Before 'setup'

    It 'returns ai-sandbox:profile-<hash>-home<hash> when PROFILE_COMPOSITION_HASH is set'
      PROFILE_COMPOSITION_HASH=a1b2c3d4
      When call variant_image_tag
      The output should match pattern 'ai-sandbox:profile-a1b2c3d4-home????????'
    End

    It 'returns ai-sandbox:profile-default-home<hash> when PROFILE_COMPOSITION_HASH is unset'
      unset PROFILE_COMPOSITION_HASH
      When call variant_image_tag
      The output should match pattern 'ai-sandbox:profile-default-home????????'
    End
  End

  Describe 'profile_has_capability()'
    It 'returns success when the capability is present'
      PROFILE_CAPABILITIES="docker chromium"
      When call profile_has_capability docker
      The status should be success
    End

    It 'returns failure when the capability is absent'
      PROFILE_CAPABILITIES="chromium"
      When call profile_has_capability docker
      The status should be failure
    End

    It 'matches whole tokens, not substrings'
      PROFILE_CAPABILITIES="dockerized"
      When call profile_has_capability docker
      The status should be failure
    End

    It 'returns failure when no capabilities are set'
      PROFILE_CAPABILITIES=""
      When call profile_has_capability docker
      The status should be failure
    End
  End

  Describe 'is_docker_proxy_label_true()'
    # Unit coverage for the authoritative-label fallback this task adds to
    # src/index.sh's EFFECTIVE_PROXY computation (phase-01/003). See the
    # 'command dispatch: dropped custom profile' Describe block below for the
    # end-to-end regression coverage of the actual EFFECTIVE_PROXY fallback
    # behavior this function backs.
    It 'returns success when the persisted label is "true"'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo "true"; return 0; fi
      }
      When call is_docker_proxy_label_true
      The status should be success
    End

    It 'returns failure when the persisted label is "false"'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo "false"; return 0; fi
      }
      When call is_docker_proxy_label_true
      The status should be failure
    End

    It 'returns failure when the label is absent (empty output, e.g. pre-label container)'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo ""; return 0; fi
      }
      When call is_docker_proxy_label_true
      The status should be failure
    End

    It 'returns failure when no container exists (inspect fails) -- naturally scopes the fallback off of create'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call is_docker_proxy_label_true
      The status should be failure
    End
  End

  Describe 'netmask_to_prefix()'
    It 'converts a /24 netmask'
      When call netmask_to_prefix 255.255.255.0
      The output should eq '24'
      The status should be success
    End

    It 'converts a /16 netmask'
      When call netmask_to_prefix 255.255.0.0
      The output should eq '16'
      The status should be success
    End

    It 'converts a /8 netmask'
      When call netmask_to_prefix 255.0.0.0
      The output should eq '8'
      The status should be success
    End

    It 'converts a /32 netmask'
      When call netmask_to_prefix 255.255.255.255
      The output should eq '32'
      The status should be success
    End

    It 'fails on a netmask with the wrong octet count'
      When call netmask_to_prefix 255.255.255
      The status should be failure
      The output should eq ''
    End

    It 'fails on a netmask with a non-numeric octet'
      When call netmask_to_prefix 255.255.abc.0
      The status should be failure
      The output should eq ''
    End

    It 'fails on a netmask with an out-of-range octet'
      When call netmask_to_prefix 255.255.256.0
      The status should be failure
      The output should eq ''
    End

    It 'fails cleanly (no bash arithmetic error) on a leading-zero octet'
      # A leading-zero numeral (e.g. "008") would be parsed as octal by bash
      # arithmetic ($(( ))) and abort with "value too great for base" if not
      # rejected before reaching it -- see is_octet(). Assert both a clean
      # failure status and that no such error leaks to stderr.
      When call netmask_to_prefix 255.255.008.0
      The status should be failure
      The output should eq ''
      The stderr should eq ''
    End
  End

  Describe 'network_address()'
    It 'derives the network address for a /24 netmask'
      When call network_address 192.168.1.42 255.255.255.0
      The output should eq '192.168.1.0'
      The status should be success
    End

    It 'derives the network address for a /16 netmask'
      When call network_address 10.20.30.40 255.255.0.0
      The output should eq '10.20.0.0'
      The status should be success
    End

    It 'fails on a malformed IP address'
      When call network_address '1.2.3' 255.255.255.0
      The status should be failure
      The output should eq ''
    End

    It 'fails on a malformed netmask'
      When call network_address 192.168.1.42 'not-a-mask'
      The status should be failure
      The output should eq ''
    End

    It 'fails cleanly (no bash arithmetic error) on a leading-zero IP octet'
      When call network_address 192.168.008.42 255.255.255.0
      The status should be failure
      The output should eq ''
      The stderr should eq ''
    End
  End

  Describe 'compute_lan_cidr()'
    It 'returns the LAN CIDR when route/ipconfig detection succeeds'
      uname() { printf 'Darwin\n'; }
      route() { printf '  interface: en0\n'; }
      ipconfig() {
        case "$1" in
          getifaddr) printf '192.168.1.42\n' ;;
          getoption) printf '255.255.255.0\n' ;;
        esac
      }
      When call compute_lan_cidr
      The output should eq '192.168.1.0/24'
      The status should be success
    End

    It 'fails soft (empty output, warning, success status) when there is no default route'
      uname() { printf 'Darwin\n'; }
      route() { return 1; }
      ipconfig() { return 1; }
      When call compute_lan_cidr
      The output should eq ''
      The stderr should include "could not determine the host's default-route interface"
      The status should be success
    End

    It 'fails soft when ipconfig cannot resolve the interface (e.g. VPN-only interface)'
      uname() { printf 'Darwin\n'; }
      route() { printf '  interface: utun3\n'; }
      ipconfig() { return 1; }
      When call compute_lan_cidr
      The output should eq ''
      The stderr should include 'could not determine IP address/subnet mask'
      The status should be success
    End

    It 'fails soft on an unrecognized subnet mask'
      uname() { printf 'Darwin\n'; }
      route() { printf '  interface: en0\n'; }
      ipconfig() {
        case "$1" in
          getifaddr) printf '192.168.1.42\n' ;;
          getoption) printf 'not-a-mask\n' ;;
        esac
      }
      When call compute_lan_cidr
      The output should eq ''
      The stderr should include 'unrecognized subnet mask'
      The status should be success
    End

    It 'fails soft with a platform-specific warning on non-macOS hosts'
      uname() { printf 'Linux\n'; }
      When call compute_lan_cidr
      The output should eq ''
      The stderr should include 'macOS-only'
      The status should be success
    End
  End

  Describe 'is_valid_ipv4_literal()'
    # Direct pure-function coverage for the predicate --add-host's ip part
    # relies on (src/utils.sh) -- see is_valid_add_host_spec()/is_valid_egress_host()
    # below for the higher-level specs that reuse this.
    It 'accepts a well-formed dotted-quad IPv4 literal'
      When call is_valid_ipv4_literal 192.168.1.1
      The status should be success
    End

    It 'accepts the all-zeros boundary literal'
      When call is_valid_ipv4_literal 0.0.0.0
      The status should be success
    End

    It 'accepts the all-255s boundary literal'
      When call is_valid_ipv4_literal 255.255.255.255
      The status should be success
    End

    It 'rejects a hostname'
      When call is_valid_ipv4_literal api.example.com
      The status should be failure
    End

    It 'rejects a CIDR (IPv4 literal with a /prefix suffix)'
      When call is_valid_ipv4_literal 10.0.0.0/8
      The status should be failure
    End

    It 'rejects an out-of-range octet'
      When call is_valid_ipv4_literal 999.1.1.1
      The status should be failure
    End

    It 'rejects a wrong-octet-count address'
      When call is_valid_ipv4_literal 1.2.3
      The status should be failure
    End

    It 'rejects a trailing-dot address (bash read -a would silently drop the empty trailing field)'
      When call is_valid_ipv4_literal 1.2.3.4.
      The status should be failure
    End

    It 'rejects a non-numeric octet'
      When call is_valid_ipv4_literal 1.2.3.abc
      The status should be failure
    End
  End

  Describe 'is_valid_add_host_spec()'
    # Direct pure-function coverage for the --add-host spec wrapper
    # (src/utils.sh), which is the single source of truth reused by both
    # src/options.sh's --add-host parser and restore_saved_config()'s
    # defense-in-depth re-validation (task 003).
    It 'accepts a well-formed name:ip spec'
      When call is_valid_add_host_spec myhost:192.168.65.254
      The status should be success
    End

    It 'accepts a hostname with dots and hyphens (not the reserved name)'
      When call is_valid_add_host_spec my-host.example.com:10.0.0.5
      The status should be success
    End

    It 'rejects the reserved name host.docker.internal (phase-01-review-fixes/001: collides with the base compose file''s static host-gateway entry)'
      When call is_valid_add_host_spec host.docker.internal:10.0.0.5
      The status should be failure
    End

    It 'rejects the reserved name host.docker.internal case-insensitively'
      When call is_valid_add_host_spec Host.Docker.Internal:10.0.0.5
      The status should be failure
    End

    It 'rejects a spec with no colon'
      When call is_valid_add_host_spec myhost192.168.65.254
      The status should be failure
    End

    It 'rejects a spec with more than one colon'
      When call is_valid_add_host_spec myhost:192.168.65.254:extra
      The status should be failure
    End

    It 'rejects when the ip part is a hostname, not an IPv4 literal'
      When call is_valid_add_host_spec myhost:api.example.com
      The status should be failure
    End

    It 'rejects when the ip part is a CIDR, not a bare IPv4 literal'
      When call is_valid_add_host_spec myhost:10.0.0.0/8
      The status should be failure
    End

    It 'rejects when the ip part has a malformed (out-of-range) octet'
      When call is_valid_add_host_spec myhost:999.1.1.1
      The status should be failure
    End

    It 'rejects when the name part is not a valid hostname (disallowed character)'
      When call is_valid_add_host_spec 'bad host!:192.168.65.254'
      The status should be failure
    End
  End

  Describe 'is_reserved_add_host_name()'
    # Direct pure-function coverage for the reserved-name guard
    # (src/utils.sh, phase-01-review-fixes/001) shared by
    # is_valid_add_host_spec() (restore-path re-validation) and
    # src/options.sh's --add-host parser (parse-time rejection).
    It 'matches the reserved name exactly'
      When call is_reserved_add_host_name host.docker.internal
      The status should be success
    End

    It 'matches the reserved name case-insensitively'
      When call is_reserved_add_host_name HOST.DOCKER.INTERNAL
      The status should be success
    End

    It 'does not match an unrelated hostname'
      When call is_reserved_add_host_name myhost
      The status should be failure
    End

    It 'does not match a hostname that merely contains the reserved name as a substring'
      When call is_reserved_add_host_name not-host.docker.internal
      The status should be failure
    End
  End

  Describe 'notice()'
    It 'prints to stderr by default (quiet by default, not by request)'
      QUIET=1
      QUIET_REQUESTED=
      When call notice 'hello'
      The output should eq ''
      The error should eq 'hello'
    End

    It 'prints nothing under an explicit -q'
      QUIET=1
      QUIET_REQUESTED=1
      When call notice 'hello'
      The output should eq ''
      The error should eq ''
    End

    It 'prints to stderr under -v'
      QUIET=0
      QUIET_REQUESTED=0
      When call notice 'hello'
      The output should eq ''
      The error should eq 'hello'
    End
  End

  Describe 'ensure_image()'
    setup() {
      export TOOL_CACHE_DIR="$(mktemp -d)"
      export AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-test"
      export COMPOSE_PROJECT="ai-sandbox-flow-rook"
      # do_build() (called on the missing-image path below) now computes a
      # build-inputs content hash via compute_build_inputs_hash(), which
      # reads PROJECT_ROOT/docker -- set it here so that call doesn't trip
      # `set -u` on an unset PROJECT_ROOT (followup hioY).
      export PROJECT_ROOT="$(mktemp -d)"
      mkdir -p "${PROJECT_ROOT}/docker"
      unset PROFILE_COMPOSITION_HASH
    }
    cleanup() {
      rm -rf "$TOOL_CACHE_DIR" "$PROJECT_ROOT"
    }
    Before 'setup'
    After 'cleanup'

    It 'calls build when image not found'
      QUIET=0
      built=false
      docker() {
        case "$1" in
          image)
            # 'image inspect <tag>' → return failure (image missing)
            [ "$2" = "inspect" ] && return 1
            # 'image rm -f <tag>' → succeed silently
            [ "$2" = "rm" ] && return 0
            ;;
          compose)
            shift
            # do_build() now emits '-p "${COMPOSE_PROJECT}"' before
            # ${COMPOSE_FILES} (regression: missing -p flag) -- skip it too.
            [ "$1" = "-p" ] && { shift; shift; }
            while [ "$1" = "-f" ]; do shift; shift; done
            [ "$1" = "build" ] && built=true
            ;;
        esac
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      SSH_AUTH_SOCK="/tmp/ssh"
      When call ensure_image
      # notice()/qecho() write to stderr, not stdout (followup DfUj).
      The error should include 'Image not found, building ai-sandbox:profile-test'
      The error should include 'several minutes'
      The variable built should eq true
    End

    It 'emits the build notice on stderr and nothing on stdout by default (QUIET=1, no -q)'
      QUIET=1
      QUIET_REQUESTED=
      docker() {
        case "$1" in
          image)
            [ "$2" = "inspect" ] && return 1
            [ "$2" = "rm" ] && return 0
            ;;
        esac
        return 0
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      SSH_AUTH_SOCK="/tmp/ssh"
      When call ensure_image
      The output should eq ''
      The error should include 'several minutes'
      The error should include 'ai-sandbox:profile-test'
    End

    It 'emits nothing at all under an explicit -q'
      QUIET=1
      QUIET_REQUESTED=1
      docker() {
        case "$1" in
          image)
            [ "$2" = "inspect" ] && return 1
            [ "$2" = "rm" ] && return 0
            ;;
        esac
        return 0
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      SSH_AUTH_SOCK="/tmp/ssh"
      When call ensure_image
      The output should eq ''
      The error should eq ''
    End

    It 'emits the rebuild notice on stderr by default when build inputs are stale'
      QUIET=1
      QUIET_REQUESTED=
      docker() {
        case "$1" in
          image)
            [ "$2" = "inspect" ] && return 0
            [ "$2" = "rm" ] && return 0
            ;;
        esac
        return 0
      }
      is_build_stale() { return 0; }
      COMPOSE_FILES="-f docker-compose.yaml"
      SSH_AUTH_SOCK="/tmp/ssh"
      When call ensure_image
      The output should eq ''
      The error should include 'Build inputs changed'
    End

    It 'does nothing when image exists and is fresh'
      docker() {
        case "$1" in
          image)
            [ "$2" = "inspect" ] && return 0
            ;;
        esac
      }
      is_build_stale() { return 1; }
      COMPOSE_FILES="-f docker-compose.yaml"
      When call ensure_image
      The output should eq ''
    End
  End

  Describe 'do_build()'
    setup() {
      export PROJECT_ROOT="$(mktemp -d)"
      mkdir -p "${PROJECT_ROOT}/docker"
      printf 'FROM scratch\n' > "${PROJECT_ROOT}/docker/Dockerfile"
    }
    cleanup() {
      rm -rf "$PROJECT_ROOT"
    }
    Before 'setup'
    After 'cleanup'

    It 'scopes the build to the current compose project (regression: missing -p flag)'
      # Without -p "${COMPOSE_PROJECT}", build resolves against Compose's
      # default project-name derivation instead of the named instance's
      # actual project scope -- the same class of bug the start_shell()
      # regression test above already caught and fixed for exec.
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      SSH_AUTH_SOCK="/tmp/ssh"
      docker() {
        case "$1" in
          image) [ "$2" = "rm" ] && return 0 ;;
          compose) printf '%s\n' "$*" ;;
        esac
      }
      When call do_build
      The output should include 'compose -p ai-sandbox-flow-rook -f docker-compose.yaml build'
    End

    # followup hioY: docker/docker-compose.yaml's `build.labels` block reads
    # BUILD_INPUTS_HASH from the environment to bake ai.sandbox.build-inputs-hash
    # onto the built image. do_build() must export a fresh, non-empty value
    # before invoking `docker compose build` on every call, since is_build_stale()
    # compares against exactly this value on the next check.
    It 'exports a non-empty BUILD_INPUTS_HASH before invoking the build'
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      SSH_AUTH_SOCK="/tmp/ssh"
      unset BUILD_INPUTS_HASH
      docker() {
        case "$1" in
          image) [ "$2" = "rm" ] && return 0 ;;
          compose) printf '%s\n' "${BUILD_INPUTS_HASH}" ;;
        esac
      }
      When call do_build
      The output should not eq ''
    End
  End

  Describe 'do_clean_images()'
    It 'prints nothing when QUIET=1 (regression: inverted QUIET check)'
      QUIET=1
      docker() {
        case "$1" in
          image) [ "$2" = "rm" ] && return 0 ;;
        esac
      }
      When call do_clean_images ai-sandbox:latest
      The output should eq ''
    End

    It 'prints the deleted-images listing when QUIET=0 (verbose)'
      QUIET=0
      docker() {
        case "$1" in
          image) [ "$2" = "rm" ] && return 0 ;;
        esac
      }
      When call do_clean_images ai-sandbox:latest
      The output should include 'deleted images:'
      The output should include 'ai-sandbox:latest'
    End

    It 'removes exactly the passed images and never consults docker images'
      QUIET=1
      DOCKER_LOG="${SHELLSPEC_TMPBASE}/clean_images_docker.log"
      : > "${DOCKER_LOG}"
      docker() {
        case "$1" in
          images) printf 'ai-sandbox:a\nai-sandbox:b\nai-sandbox:late\n'; echo "images-called" >> "${DOCKER_LOG}" ;;
          image) [ "$2" = "rm" ] && { shift 3; printf 'rm %s\n' "$*" >> "${DOCKER_LOG}"; return 0; } ;;
        esac
      }
      When call do_clean_images ai-sandbox:a ai-sandbox:b
      The status should be success
      The contents of file "${DOCKER_LOG}" should eq 'rm ai-sandbox:a ai-sandbox:b'
    End

    It 'skips arguments outside the ai-sandbox repository'
      QUIET=1
      DOCKER_LOG="${SHELLSPEC_TMPBASE}/clean_images_docker2.log"
      : > "${DOCKER_LOG}"
      docker() {
        case "$1" in
          image) [ "$2" = "rm" ] && { shift 3; printf 'rm %s\n' "$*" >> "${DOCKER_LOG}"; return 0; } ;;
        esac
      }
      When call do_clean_images ubuntu:latest ai-sandbox:a
      The contents of file "${DOCKER_LOG}" should eq 'rm ai-sandbox:a'
    End

    It 'is a no-op with zero arguments (no image rm at all)'
      QUIET=0
      DOCKER_LOG="${SHELLSPEC_TMPBASE}/clean_images_docker3.log"
      : > "${DOCKER_LOG}"
      docker() { echo "called $*" >> "${DOCKER_LOG}"; return 0; }
      When call do_clean_images
      The status should be success
      The output should eq ''
      The contents of file "${DOCKER_LOG}" should eq ''
    End
  End

  Describe 'do_clean_instance_images()'
    # Stateful docker stub: DOCKER_LOG records `image rm` args; images in
    # EXISTING_IMAGES exist; USERS_<sanitized image> maps an image to the
    # container names still referencing it via `docker ps -a --filter ancestor=`.
    setup_clean_stub() {
      DOCKER_LOG="${SHELLSPEC_TMPBASE}/clean_docker.log"
      : > "${DOCKER_LOG}"
      EXISTING_IMAGES=" ai-sandbox:mine ai-sandbox:old ai-sandbox:other "
      docker() {
        case "$1" in
          image)
            case "$2" in
              inspect) case "${EXISTING_IMAGES}" in *" $3 "*) return 0 ;; *) return 1 ;; esac ;;
              rm) shift 3; printf '%s\n' "$*" >> "${DOCKER_LOG}"; return 0 ;;
            esac ;;
          ps)
            case "$*" in
              *ancestor=ai-sandbox:old*) printf 'ai-sandbox-other\n' ;;
            esac ;;
        esac
        return 0
      }
    }
    BeforeEach 'setup_clean_stub'

    It 'removes the instance tag and its container image, and nothing else'
      QUIET=1
      When call do_clean_instance_images ai-sandbox:old-unused ai-sandbox:mine
      The status should be success
      The contents of file "${SHELLSPEC_TMPBASE}/clean_docker.log" should eq 'ai-sandbox:mine'
    End

    It 'removes both distinct images (container image and current tag)'
      QUIET=1
      EXISTING_IMAGES=" ai-sandbox:mine ai-sandbox:prev "
      When call do_clean_instance_images ai-sandbox:prev ai-sandbox:mine ai-sandbox:mine
      The contents of file "${SHELLSPEC_TMPBASE}/clean_docker.log" should eq 'ai-sandbox:prev ai-sandbox:mine'
    End

    It 'keeps an image another container references and reports it on stderr'
      QUIET=1
      When call do_clean_instance_images ai-sandbox:old ai-sandbox:mine
      The stderr should include 'Kept image ai-sandbox:old (in use by ai-sandbox-other).'
      The contents of file "${SHELLSPEC_TMPBASE}/clean_docker.log" should eq 'ai-sandbox:mine'
    End

    It 'removes nothing when every image is in use or absent'
      QUIET=1
      When call do_clean_instance_images ai-sandbox:old '' ai-sandbox:gone
      The stderr should include 'Kept image ai-sandbox:old'
      The contents of file "${SHELLSPEC_TMPBASE}/clean_docker.log" should eq ''
    End

    It 'skips an image outside the ai-sandbox repository'
      QUIET=1
      EXISTING_IMAGES=" ai-sandbox:mine ubuntu:24.04 "
      When call do_clean_instance_images ubuntu:24.04 ai-sandbox:mine
      The status should be success
      The contents of file "${SHELLSPEC_TMPBASE}/clean_docker.log" should eq 'ai-sandbox:mine'
    End

    It 'lists removed images under QUIET=0 and prints nothing on stdout under QUIET=1'
      QUIET=0
      When call do_clean_instance_images ai-sandbox:mine
      The output should include 'deleted images:'
      The output should include 'ai-sandbox:mine'
    End

    It 'prints nothing on stdout when QUIET=1'
      QUIET=1
      When call do_clean_instance_images ai-sandbox:mine
      The output should eq ''
    End
  End

  Describe 'confirm_clean_all_images() and clean --all'
    docker() {
      case "$1" in
        images) printf 'ai-sandbox:a\nai-sandbox:b\n' ;;
      esac
      return 0
    }

    It 'refuses with exit 3 and a hint when there is no TTY and no -y'
      AUTO_YES=false
      stdin_is_tty() { return 1; }
      When run confirm_clean_all_images
      The status should eq 3
      The stderr should include 'ai-sandbox:a'
      The stderr should include 'Re-run with -y'
    End

    It 'proceeds with -y and lists the images'
      AUTO_YES=true
      When call confirm_clean_all_images
      The status should be success
      The stderr should include 'ai-sandbox:b'
    End

    It 'proceeds on a TTY when the prompt is answered y, recording the listed images'
      AUTO_YES=false
      stdin_is_tty() { return 0; }
      Data 'y'
      When call confirm_clean_all_images
      The status should be success
      The stderr should include 'Delete these 2 images?'
      The variable CLEAN_ALL_IMAGES should eq "$(printf 'ai-sandbox:a\nai-sandbox:b')"
    End

    It 'aborts with status 1 and "Aborted." when the prompt is answered n'
      AUTO_YES=false
      stdin_is_tty() { return 0; }
      Data 'n'
      When call confirm_clean_all_images
      The status should eq 1
      The stderr should include 'Aborted.'
    End

    It 'parses --all with clean'
      When call parse_options clean --all
      The variable CMD should eq clean
      The variable CLEAN_ALL should eq true
    End

    It 'leaves CLEAN_ALL false without --all'
      When call parse_options clean
      The variable CLEAN_ALL should eq false
    End

    It 'exempts --version from the --all-only-with-clean check (version wins, exit 0)'
      docker() { if [ "$1" = "ps" ]; then echo "ai-sandbox-stub"; fi; return 0; }
      When run parse_options mybox detail --all --version
      The status should be success
    End

    It 'rejects --all with another verb (exit 2)'
      When run parse_options mybox stop --all
      The status should eq 2
      The stderr should include '--all is only valid with the'
    End
  End

  Describe 'sandbox_container_name()'
    It 'returns ai-sandbox-<name> for the current SANDBOX_NAME'
      SANDBOX_NAME=mybox
      When call sandbox_container_name
      The output should eq 'ai-sandbox-mybox'
    End

    It 'returns ai-sandbox- when SANDBOX_NAME is empty'
      SANDBOX_NAME=
      When call sandbox_container_name
      The output should eq 'ai-sandbox-'
    End
  End

  Describe 'get_version()'
    # get_version reads "<dir of its defining script>/../package.json". Assigning
    # BASH_SOURCE in an example has no effect, so each example copies src/utils.sh
    # into <fixture>/bin/ and calls get_version from a fresh bash that sources it.
    run_fixture_get_version() {
      bash -c 'source "$1" && get_version' _ "$1/bin/utils.sh"
    }

    It 'returns the version field from package.json'
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir "$fixture_dir/bin"
      cp "$PWD/src/utils.sh" "$fixture_dir/bin/utils.sh"
      cat > "$fixture_dir/package.json" <<'FIXTURE'
{
  "name": "test-package",
  "version": "2.5.3",
  "description": "test"
}
FIXTURE
      When call run_fixture_get_version "$fixture_dir"
      The output should eq '2.5.3'
    End

    It 'returns only the top-level version when nested "version" keys surround it'
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir "$fixture_dir/bin"
      cp "$PWD/src/utils.sh" "$fixture_dir/bin/utils.sh"
      cat > "$fixture_dir/package.json" <<'FIXTURE'
{
  "name": "test-package",
  "config": {
    "version": "9.9.9"
  },
  "version": "2.5.3",
  "engines": {
    "version": "8.8.8"
  }
}
FIXTURE
      When call run_fixture_get_version "$fixture_dir"
      The output should eq '2.5.3'
    End

    It 'returns an error when package.json does not exist'
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir "$fixture_dir/bin"
      cp "$PWD/src/utils.sh" "$fixture_dir/bin/utils.sh"
      When run run_fixture_get_version "$fixture_dir"
      The status should be failure
      The stderr should include 'package.json not found'
    End

    It 'returns an error when package.json has no version field'
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir "$fixture_dir/bin"
      cp "$PWD/src/utils.sh" "$fixture_dir/bin/utils.sh"
      cat > "$fixture_dir/package.json" <<'FIXTURE'
{
  "name": "test-package",
  "description": "test"
}
FIXTURE
      When run run_fixture_get_version "$fixture_dir"
      The status should be failure
      The stderr should include 'version field not found'
    End
  End

  Describe 'term_forward_args()'
    # Backs the `-e TERM=...` forwarding shared by all four exec-shaped verbs:
    # user-exec/root-exec (src/index.sh's dispatch arm) and enter/attach (via
    # start_shell() below).
    It 'sets TERM_FORWARD_ARGS to -e TERM=<value> when TERM is set'
      export TERM=xterm-256color
      When call term_forward_args
      The status should be success
      The variable "TERM_FORWARD_ARGS[*]" should eq '-e TERM=xterm-256color'
    End

    It 'leaves TERM_FORWARD_ARGS empty when TERM is unset (degrades silently to the Docker default)'
      unset TERM
      When call term_forward_args
      The status should be success
      The value "${#TERM_FORWARD_ARGS[@]}" should eq 0
    End

    It 'leaves TERM_FORWARD_ARGS empty when TERM is set but empty'
      TERM=
      When call term_forward_args
      The status should be success
      The value "${#TERM_FORWARD_ARGS[@]}" should eq 0
    End
  End

  Describe 'exec signal forwarding (host side, phase-06 task 004)'
    # Host half of the user-exec/root-exec signal transport: the pid-file
    # token, the in-container delivery exec, the pid-file cleanup, the
    # re-wait loop that recovers the child's real exit status across a
    # trap-interrupted `wait`, and the pre-shim-image fallback. The
    # end-to-end command-line shape is asserted separately, against the real
    # built script, in the "command dispatch: exec/passthrough branches"
    # Describe below. See plan/notes/exec-signal-forwarding-design.md for the
    # empirical basis of each mechanic.
    setup() {
      EXEC_WORK_DIR="$(mktemp -d)"
      EXEC_LOG="${EXEC_WORK_DIR}/docker_calls.log"
      : > "${EXEC_LOG}"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      SANDBOX_NAME="flow-rook"
      HOST_USER="testuser"
      # Pinned so assertions can name the exact token; the real one comes
      # from new_exec_pid_file(), covered on its own below.
      _exec_pid_file="/run/ai-sandbox/exec-pids/1234-1700000000-4242"
      _exec_child=''
      _exec_sig_fired=0
      _exec_pending_sig=''
      _exec_channel_used=0
      # No ambient -e TERM= flag between `exec -u <user>` and the pid-file
      # flag, so the ordering assertions below stay deterministic.
      unset TERM
    }
    cleanup() {
      rm -rf "${EXEC_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    Describe 'new_exec_pid_file()'
      It 'emits a per-invocation token on the shim tmpfs, in a quoting-safe charset'
        # <host-pid>-<epoch>-<RANDOM>: all digits, so the whole path stays a
        # single space-free argv word for the in-container signal helper and
        # the shim's prune loop.
        When call new_exec_pid_file
        The output should match pattern '/run/ai-sandbox/exec-pids/[0-9]*-[0-9]*-[0-9]*'
        The output should not include ' '
      End
    End

    Describe 'exec_shim_label_state()'
      It 'returns 0 when the image carries the current shim protocol version'
        docker() { if [ "$1" = "inspect" ]; then echo "2"; return 0; fi; }
        When call exec_shim_label_state
        The status should eq 0
      End

      It 'returns 1 for a pre-shim image (label absent from an existing container)'
        docker() { if [ "$1" = "inspect" ]; then echo "<no value>"; return 0; fi; }
        When call exec_shim_label_state
        The status should eq 1
      End

      It 'returns 1 for an image carrying the older, unhardened shim protocol'
        # A "1" image writes a bare pid, which the verifying delivery helper
        # refuses. Treating it as un-shimmed routes it through the documented
        # rebuild-and-degrade path instead of turning every forwarded signal
        # into a tampering warning the user cannot act on.
        docker() { if [ "$1" = "inspect" ]; then echo "1"; return 0; fi; }
        When call exec_shim_label_state
        The status should eq 1
      End

      It 'returns 2 when the inspect itself fails (no such container)'
        docker() { return 1; }
        When call exec_shim_label_state
        The status should eq 2
      End
    End

    Describe 'forward_exec_signal()'
      It 'defers a signal that lands before the child exists instead of swallowing it'
        # The window between trap installation and the backgrounded launch;
        # launch_exec() replays _exec_pending_sig as soon as it has a pid.
        docker() { printf '%s\n' "$*" >> "${EXEC_LOG}"; }
        When call forward_exec_signal TERM
        The status should be success
        The variable _exec_pending_sig should eq 'TERM'
        The variable _exec_channel_used should eq 0
        The contents of file "${EXEC_LOG}" should eq ''
      End

      It 'delivers the signal to the recorded process group over one root compose exec'
        _exec_child=4242
        docker() { printf '%s\n' "$*" >> "${EXEC_LOG}"; }
        When call forward_exec_signal INT
        The status should be success
        The variable _exec_sig_fired should eq 1
        The variable _exec_channel_used should eq 1
        The contents of file "${EXEC_LOG}" should include 'compose -p ai-sandbox-flow-rook -f docker-compose.yaml exec -T -u root ai-sandbox sh -c'
        # Process-group delivery (kill -<sig> -<pid>) with a bare-pid
        # fallback: signalling only the recorded shell would leave its forked
        # children running, reparented to pid 1 -- the orphan this exists to
        # eliminate.
        # shellcheck disable=SC2016 # asserting the literal helper text, which the in-container /bin/sh expands -- not this shell
        The contents of file "${EXEC_LOG}" should include 'kill -"$sig" "-$p"'
        The contents of file "${EXEC_LOG}" should include '/run/ai-sandbox/exec-pids/1234-1700000000-4242 INT 100'
      End

      It 'sends the helper a record-verifying body, not a bare pid read'
        # The delivery helper runs as root against a file in a 1777
        # directory, so the pid file is untrusted input: it must be a plain
        # regular file, carrying `<pid> <start-time>` for a still-running
        # process instance owned by the pid file's own owner. Asserted on the
        # literal text because the verification happens inside the container,
        # where no unit test can observe it.
        _exec_child=4242
        docker() { printf '%s\n' "$*" >> "${EXEC_LOG}"; }
        When call forward_exec_signal INT
        The status should be success
        # shellcheck disable=SC2016 # asserting the literal helper text, which the in-container /bin/sh expands -- not this shell
        The contents of file "${EXEC_LOG}" should include 'if [ -L "$f" ]; then exit 6; fi'
        # shellcheck disable=SC2016 # ditto
        The contents of file "${EXEC_LOG}" should include 'read -r p t < "$f"'
        # `kill -<sig> -1` means "every process I can signal": a forged pid
        # of 1 would turn one forwarded Ctrl-C into a container-wide kill.
        # shellcheck disable=SC2016 # ditto
        The contents of file "${EXEC_LOG}" should include '[ "$p" -gt 1 ] || exit 3'
        # shellcheck disable=SC2016 # ditto
        The contents of file "${EXEC_LOG}" should include '[ "${20}" = "$t" ] || exit 3'
        # shellcheck disable=SC2016 # ditto
        The contents of file "${EXEC_LOG}" should include '[ "$u" = "$o" ] || exit 3'
      End

      It 'warns when the in-container process never recorded a pid in time (helper exit 5)'
        _exec_child=4242
        docker() { return 5; }
        When call forward_exec_signal TERM
        The status should be success
        The stderr should include 'TERM could not be delivered'
      End

      It 'warns distinctly when the pid file failed verification (helper exit 3)'
        # Exit 3 is the symptom of an overwritten or otherwise unverifiable
        # record -- exactly what tampering looks like. Silently treating it
        # like the benign "not written yet" race is what made a defeated
        # signal indistinguishable from a delivered one.
        _exec_child=4242
        docker() { return 3; }
        When call forward_exec_signal TERM
        The status should be success
        The stderr should include 'TERM was not delivered'
        The stderr should include 'failed verification'
        The stderr should include 'tampering'
        The stderr should not include 'did not record a pid in time'
      End

      It 'warns distinctly when the pid-file path is not a regular file (helper exit 6)'
        _exec_child=4242
        docker() { return 6; }
        When call forward_exec_signal TERM
        The status should be success
        The stderr should include 'TERM was not delivered'
        The stderr should include 'not a regular file'
        The stderr should include '/run/ai-sandbox/exec-pids/1234-1700000000-4242'
      End

      It 'stays silent when there was simply nothing alive left to signal (helper exit 4)'
        # A legitimate "the process already exited" outcome, not a failure --
        # the one non-zero code that must NOT produce a warning.
        _exec_child=4242
        docker() { return 4; }
        When call forward_exec_signal TERM
        The status should be success
        The stderr should eq ''
      End
    End

    Describe 'cleanup_exec_pid_file()'
      It 'skips the round trip entirely when no signal channel was ever opened'
        # An unconditional cleanup exec would tax every user-exec ~72ms to
        # delete four bytes; the shim's own prune and the per-container tmpfs
        # bound the leftovers instead.
        docker() { printf '%s\n' "$*" >> "${EXEC_LOG}"; }
        When call cleanup_exec_pid_file
        The status should be success
        The contents of file "${EXEC_LOG}" should eq ''
      End

      It 'removes the pid file as root once a signal was actually forwarded'
        _exec_channel_used=1
        docker() { printf '%s\n' "$*" >> "${EXEC_LOG}"; }
        When call cleanup_exec_pid_file
        The status should be success
        The contents of file "${EXEC_LOG}" should include 'exec -T -u root ai-sandbox rm -f /run/ai-sandbox/exec-pids/1234-1700000000-4242'
      End
    End

    Describe 'supervise_exec()'
      # `wait` and `kill` are shadowed by shell functions here to make the
      # trap-interruption sequence deterministic: the real behavior (a
      # trap-interrupted wait returns 128+sig WITHOUT reaping the child, so a
      # second wait on the same pid yields its real status) is timing-
      # dependent and was verified empirically against a live container in
      # plan/notes/exec-signal-forwarding-design.md.
      It 'returns the client status directly when no trap interrupted the wait'
        _exec_child=4242
        WAIT_CALLS=0
        wait() { WAIT_CALLS=$((WAIT_CALLS + 1)); return 7; }
        When call supervise_exec
        The status should eq 7
        The variable WAIT_CALLS should eq 1
      End

      It 're-waits after a trap-interrupted wait so the real status, not 128+sig, propagates'
        _exec_child=4242
        WAIT_CALLS=0
        wait() {
          WAIT_CALLS=$((WAIT_CALLS + 1))
          if [ "${WAIT_CALLS}" -eq 1 ]; then
            _exec_sig_fired=1
            return 130
          fi
          return 42
        }
        kill() { return 0; }
        When call supervise_exec
        The status should eq 42
        The variable WAIT_CALLS should eq 2
      End

      It 'stops re-waiting once the client is gone, so a reaped-pid wait cannot corrupt the status'
        # Re-waiting an already-reaped pid makes bash print "not a child of
        # this shell" and return 127, silently overwriting the real code.
        _exec_child=4242
        WAIT_CALLS=0
        wait() { WAIT_CALLS=$((WAIT_CALLS + 1)); _exec_sig_fired=1; return 143; }
        kill() { return 1; }
        When call supervise_exec
        The status should eq 143
        The variable WAIT_CALLS should eq 1
      End
    End

    Describe 'forward_exec()'
      It 'runs the command through the shim and propagates its exit status'
        docker() {
          case "$1" in
            inspect) echo 2 ;;
            compose) printf '%s\n' "$*" >> "${EXEC_LOG}"; return 7 ;;
          esac
        }
        When run forward_exec testuser echo hi
        The status should eq 7
        The stderr should eq ''
        The contents of file "${EXEC_LOG}" should include 'ai-sandbox /usr/local/bin/sandbox-exec-shim echo hi'
      End

      It 'falls back to a direct exec when a 126/127 came from a shim the container does not have'
        # The OCI runtime fails the exec before the shim runs, so no pid file
        # exists and re-running is safe -- the command never started. The
        # backstop asks with a [ -L ]-guarded probe script rather than a bare
        # `test -e`, which as root would follow a planted symlink.
        docker() {
          case "$1" in
            inspect) echo 2 ;;
            compose)
              printf '%s\n' "$*" >> "${EXEC_LOG}"
              case "$*" in
                *sandbox-exec-shim*) return 127 ;;
                *'[ ! -e '*) return 1 ;;
              esac
              return 0
              ;;
          esac
        }
        When run forward_exec testuser echo hi
        The status should be success
        The stderr should include 'image built before the exec signal shim'
        The contents of file "${EXEC_LOG}" should include 'exec -u testuser ai-sandbox echo hi'
      End

      It 'does not mistake a genuine 127 from the forwarded command for a missing shim'
        # 127 is a legitimate user outcome in the exit-status matrix. The
        # discriminator is the pid file: a command that really ran always
        # left one behind.
        docker() {
          case "$1" in
            inspect) echo 2 ;;
            compose)
              printf '%s\n' "$*" >> "${EXEC_LOG}"
              case "$*" in
                *sandbox-exec-shim*) return 127 ;;
                *'[ ! -e '*) return 0 ;;
              esac
              return 0
              ;;
          esac
        }
        When run forward_exec testuser no-such-command
        The status should eq 127
        The stderr should eq ''
        The contents of file "${EXEC_LOG}" should not include 'ai-sandbox no-such-command'
      End

      It 'refuses to re-run the command when the pid-file path is not a regular file'
        # Probe exit 2. A symlink planted at the path would make a bare
        # `test -e` answer about some other file entirely -- reporting
        # "absent" for a command that DID run, and silently executing it a
        # second time. "Not a regular file" is its own answer, and the safe
        # response is to say so and re-run nothing.
        docker() {
          case "$1" in
            inspect) echo 2 ;;
            compose)
              printf '%s\n' "$*" >> "${EXEC_LOG}"
              case "$*" in
                *sandbox-exec-shim*) return 127 ;;
                *'[ ! -e '*) return 2 ;;
              esac
              return 0
              ;;
          esac
        }
        When run forward_exec testuser echo hi
        The status should eq 127
        The stderr should include 'not a regular file'
        The stderr should include 'the command was not re-run'
        The stderr should not include 'image built before the exec signal shim'
        The contents of file "${EXEC_LOG}" should not include 'exec -u testuser ai-sandbox echo hi'
      End

      It 'skips the shim, the pid token, and the traps entirely for a pre-shim image'
        # Installing traps that cannot deliver would be worse than doing
        # nothing: they would swallow the SIGTERM that currently aborts the
        # wrapper, turning a clean abort into a hang.
        docker() {
          case "$1" in
            inspect) echo "<no value>" ;;
            compose) printf '%s\n' "$*" >> "${EXEC_LOG}" ;;
          esac
        }
        When run forward_exec testuser echo hi
        The status should be success
        The stderr should include 'image built before the exec signal shim'
        The contents of file "${EXEC_LOG}" should include 'exec -u testuser ai-sandbox echo hi'
        The contents of file "${EXEC_LOG}" should not include 'sandbox-exec-shim'
        The contents of file "${EXEC_LOG}" should not include 'AI_SANDBOX_EXEC_PID_FILE'
      End

      It 'runs unshimmed but stays quiet when the container itself is missing'
        # A rebuild-the-image warning here would only talk over the real
        # "service is not running" error the exec is about to report.
        docker() {
          case "$1" in
            inspect) return 1 ;;
            compose) printf '%s\n' "$*" >> "${EXEC_LOG}" ;;
          esac
        }
        When run forward_exec testuser echo hi
        The status should be success
        The stderr should eq ''
        The contents of file "${EXEC_LOG}" should include 'exec -u testuser ai-sandbox echo hi'
        The contents of file "${EXEC_LOG}" should not include 'sandbox-exec-shim'
      End
    End
  End

  Describe 'start_shell()'
    It 'scopes the exec to the current compose project (regression: missing -p flag)'
      # Without -p "${COMPOSE_PROJECT}", exec resolves against the wrong
      # default compose project scope for named instances and fails with
      # `service "ai-sandbox" is not running`.
      #
      # unset TERM: this assertion is about -p scoping, not TERM forwarding,
      # so it must not depend on whatever TERM the invoking shell happens to
      # have -- otherwise an ambient TERM (e.g. from an interactive terminal
      # running the suite) would insert an unexpected `-e TERM=...` between
      # `exec -u testuser` and `ai-sandbox`, breaking this substring match.
      unset TERM
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      HOST_USER="testuser"
      START_DIR="/nonexistent"
      docker() { printf '%s\n' "$*"; }
      When call start_shell
      The output should include 'compose -p ai-sandbox-flow-rook -f docker-compose.yaml exec -u testuser ai-sandbox'
    End

    It 'forwards the callers TERM when set (regression: TERM forwarding, phase-06 task 002 -- backs enter/attach)'
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      HOST_USER="testuser"
      START_DIR="/nonexistent"
      export TERM=xterm-256color
      docker() { printf '%s\n' "$*"; }
      When call start_shell
      The output should include 'exec -u testuser -e TERM=xterm-256color ai-sandbox'
    End

    It 'omits -e TERM when the caller has no TERM set (regression: TERM forwarding, phase-06 task 002 -- backs enter/attach)'
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      HOST_USER="testuser"
      START_DIR="/nonexistent"
      unset TERM
      docker() { printf '%s\n' "$*"; }
      When call start_shell
      The output should include 'exec -u testuser ai-sandbox'
      The output should not include '-e TERM='
    End
  End

  Describe 'run_enter_shell_if_requested()'
    It 'propagates a start_shell failure when CMD is enter (regression: enter always exited 0)'
      CMD=enter
      # shellcheck disable=SC2317 # invoked indirectly by run_enter_shell_if_requested
      start_shell() { return 3; }
      When call run_enter_shell_if_requested
      The status should eq 3
    End

    It 'succeeds when start_shell succeeds and CMD is enter'
      CMD=enter
      # shellcheck disable=SC2317 # invoked indirectly by run_enter_shell_if_requested
      start_shell() { return 0; }
      When call run_enter_shell_if_requested
      The status should be success
    End

    It 'is a no-op success when CMD is start (start_shell not invoked)'
      CMD=start
      called=false
      # shellcheck disable=SC2317 # invoked indirectly by run_enter_shell_if_requested
      start_shell() { called=true; return 3; }
      When call run_enter_shell_if_requested
      The status should be success
      The variable called should eq false
    End
  End

  Describe 'should_restore_config()'
    # Regression coverage for the orphaned docker-socket-proxy sidecar bug:
    # src/index.sh's restore call site previously gated restore_saved_config()
    # to only CMD=start/enter, so every other per-instance command (delete,
    # clean, stop, build, fix-ssh, ...) ran with whatever --profile flags
    # (usually none) this invocation passed rather than the instance's
    # persisted composition -- silently dropping the docker capability (and
    # therefore the proxy sidecar/network) from that invocation's compose-file
    # assembly. should_restore_config() must return true for every CMD value
    # reachable at that call site except "create".
    It 'returns true for CMD=start'
      When call should_restore_config start
      The status should be success
    End

    It 'returns true for CMD=enter'
      When call should_restore_config enter
      The status should be success
    End

    It 'returns true for CMD=attach'
      When call should_restore_config attach
      The status should be success
    End

    It 'returns true for CMD=fix-ssh'
      When call should_restore_config fix-ssh
      The status should be success
    End

    It 'returns true for CMD=build'
      When call should_restore_config build
      The status should be success
    End

    It 'returns true for CMD=user-exec'
      When call should_restore_config user-exec
      The status should be success
    End

    It 'returns true for CMD=root-exec'
      When call should_restore_config root-exec
      The status should be success
    End

    It 'returns true for CMD=detail'
      When call should_restore_config detail
      The status should be success
    End

    It 'returns true for CMD=stop'
      When call should_restore_config stop
      The status should be success
    End

    It 'returns true for CMD=delete'
      When call should_restore_config delete
      The status should be success
    End

    It 'returns true for CMD=clean'
      When call should_restore_config clean
      The status should be success
    End

    It 'returns true for CMD=up'
      When call should_restore_config up
      The status should be success
    End

    It 'returns true for an arbitrary word forwarded to the docker-compose passthrough branch (e.g. CMD=logs)'
      When call should_restore_config logs
      The status should be success
    End

    It 'returns false for CMD=create (fresh state, nothing to restore)'
      When call should_restore_config create
      The status should be failure
    End
  End

  Describe 'should_force_proxy_label_fallback()'
    # Regression coverage for phase-01/004 (scoping task 003's EFFECTIVE_PROXY
    # label fallback down to only the teardown/preserve commands where the
    # orphaned-sidecar bug actually manifests) as refined by phase-01/005
    # (gating on CONFIG_FLAGS_PROVIDED in addition to CMD). The third phase-1
    # gate review found task 003's fallback applied unconditionally to every
    # per-instance CMD, including start/enter, which meant an explicit,
    # user-confirmed --profile change removing the docker capability was
    # silently reverted -- violating docs/architecture.md's "Matches"
    # subsection ("explicit invocation always wins" invariant). The fourth
    # phase-1 gate review then found task 004's CMD-only gating was itself
    # the wrong axis: whether an invocation is "explicit" is decided by
    # CONFIG_FLAGS_PROVIDED, not by which CMD was typed -- a bare start/enter
    # with no --profile this run (CONFIG_FLAGS_PROVIDED=false) is a
    # restore/resume, not an explicit override, and must still get the
    # fallback if the persisted profile has drifted; conversely an explicit
    # `fix-ssh --profile <non-docker>` (CONFIG_FLAGS_PROVIDED=true) must be
    # allowed to actually drop the capability.
    #
    # stop/delete/clean apply the fallback unconditionally, regardless of
    # CONFIG_FLAGS_PROVIDED. fix-ssh/start/enter/up apply it only when
    # CONFIG_FLAGS_PROVIDED is not "true". Every other CMD never applies it,
    # regardless of CONFIG_FLAGS_PROVIDED.
    It 'returns true for CMD=stop regardless of CONFIG_FLAGS_PROVIDED (unset)'
      When call should_force_proxy_label_fallback stop
      The status should be success
    End

    It 'returns true for CMD=stop with CONFIG_FLAGS_PROVIDED=true'
      When call should_force_proxy_label_fallback stop true
      The status should be success
    End

    It 'returns true for CMD=stop with CONFIG_FLAGS_PROVIDED=false'
      When call should_force_proxy_label_fallback stop false
      The status should be success
    End

    It 'returns true for CMD=delete regardless of CONFIG_FLAGS_PROVIDED (unset)'
      When call should_force_proxy_label_fallback delete
      The status should be success
    End

    It 'returns true for CMD=delete with CONFIG_FLAGS_PROVIDED=true'
      When call should_force_proxy_label_fallback delete true
      The status should be success
    End

    It 'returns true for CMD=clean regardless of CONFIG_FLAGS_PROVIDED (unset)'
      When call should_force_proxy_label_fallback clean
      The status should be success
    End

    It 'returns true for CMD=clean with CONFIG_FLAGS_PROVIDED=true'
      When call should_force_proxy_label_fallback clean true
      The status should be success
    End

    It 'returns true for CMD=fix-ssh when CONFIG_FLAGS_PROVIDED is unset (bare restore/resume)'
      When call should_force_proxy_label_fallback fix-ssh
      The status should be success
    End

    It 'returns true for CMD=fix-ssh with CONFIG_FLAGS_PROVIDED=false'
      When call should_force_proxy_label_fallback fix-ssh false
      The status should be success
    End

    It 'returns false for CMD=fix-ssh with CONFIG_FLAGS_PROVIDED=true (explicit --profile must take effect)'
      When call should_force_proxy_label_fallback fix-ssh true
      The status should be failure
    End

    It 'returns true for CMD=start when CONFIG_FLAGS_PROVIDED is unset (bare restore/resume, e.g. profile drift)'
      When call should_force_proxy_label_fallback start
      The status should be success
    End

    It 'returns true for CMD=start with CONFIG_FLAGS_PROVIDED=false'
      When call should_force_proxy_label_fallback start false
      The status should be success
    End

    It 'returns false for CMD=start with CONFIG_FLAGS_PROVIDED=true (explicit profile change must take effect)'
      When call should_force_proxy_label_fallback start true
      The status should be failure
    End

    It 'returns true for CMD=enter when CONFIG_FLAGS_PROVIDED is unset (bare restore/resume)'
      When call should_force_proxy_label_fallback enter
      The status should be success
    End

    It 'returns false for CMD=enter with CONFIG_FLAGS_PROVIDED=true (explicit profile change must take effect)'
      When call should_force_proxy_label_fallback enter true
      The status should be failure
    End

    It 'returns true for CMD=up when CONFIG_FLAGS_PROVIDED is unset (bare restore/resume)'
      When call should_force_proxy_label_fallback up
      The status should be success
    End

    It 'returns false for CMD=up with CONFIG_FLAGS_PROVIDED=true'
      When call should_force_proxy_label_fallback up true
      The status should be failure
    End

    It 'returns false for CMD=create (no prior container to read a label from) regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback create
      The status should be failure
    End

    It 'returns false for CMD=create with CONFIG_FLAGS_PROVIDED=false'
      When call should_force_proxy_label_fallback create false
      The status should be failure
    End

    It 'returns false for CMD=detail (do_status() never consumes EFFECTIVE_PROXY) regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback detail
      The status should be failure
    End

    It 'returns false for CMD=build regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback build false
      The status should be failure
    End

    It 'returns false for CMD=user-exec regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback user-exec
      The status should be failure
    End

    It 'returns false for CMD=root-exec regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback root-exec
      The status should be failure
    End

    It 'returns false for CMD=attach regardless of CONFIG_FLAGS_PROVIDED'
      When call should_force_proxy_label_fallback attach
      The status should be failure
    End
  End

  Describe 'restore_saved_config()'
    # Helper: base64-encode a config-input JSON payload exactly as
    # src/index.sh's assembly block does, for use as the mocked
    # `ai.sandbox.config` label value below.
    encode_config() {
      printf '%s' "$1" | base64 | tr -d '\n'
    }

    It 'restores all eight config-input dimensions from a mocked ai.sandbox.config label (full round trip)'
      # Direct regression test for the design note's restore-side requirement:
      # a sandbox created with a full set of config-changing flags records the
      # complete input record in the single ai.sandbox.config label; a bare
      # `enter` must reconstruct every one of the eight dimensions from it
      # (allow_egress is the eighth, added alongside the original seven).
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(encode_config '{"version":1,"profiles":["base","docker"],"mode":"static","no_isolate_config":true,"clean_slate":true,"marketplaces":["https://registry.example.com/plugins"],"plugins":["claude-mem"],"enable_all_plugins":true,"allow_egress":["1.2.3.4:443"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "PROFILES[*]" should eq 'base docker'
      The variable MODE_OVERRIDE should eq static
      The variable NO_ISOLATE_CONFIG should eq true
      The variable CLEAN_SLATE should eq true
      The variable "CLI_MARKETPLACES[*]" should eq 'https://registry.example.com/plugins'
      The variable "CLI_PLUGINS[*]" should eq 'claude-mem'
      The variable CLI_ENABLE_ALL should eq true
      The variable "CLI_ALLOW_EGRESS[*]" should eq '1.2.3.4:443'
    End

    It 'restores CLI_ALLOW_EGRESS from a mocked ai.sandbox.config label'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(encode_config '{"version":1,"allow_egress":["1.2.3.4:443","10.0.0.0/8:8080","api.example.com:443"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ALLOW_EGRESS[*]" should eq '1.2.3.4:443 10.0.0.0/8:8080 api.example.com:443'
    End

    It 'drops a restored --allow-egress spec that fails validation, keeping well-formed entries (mirrors --allow-egress parse-time validation)'
      # src/options.sh's --allow-egress parser rejects a spec that doesn't
      # validate (see the parse_options() --allow-egress tests above). A
      # restored value arrives via a persisted docker label rather than this
      # run's CLI args, so it must be independently re-validated rather than
      # trusted verbatim.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(encode_config '{"version":1,"allow_egress":["1.2.3.4:70000","10.0.0.0/8:8080"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ALLOW_EGRESS[*]" should eq '10.0.0.0/8:8080'
      The stderr should include 'dropping restored --allow-egress spec'
      The stderr should include '1.2.3.4:70000'
    End

    It 'drops all restored marketplaces when a literal | in an entry corrupts the join/split round-trip (followup YjnD)'
      # The join('|')/`IFS='|' read -ra` round-trip used to rehydrate
      # list-valued fields is not count-preserving: an entry that itself
      # contains a literal '|' collapses into extra split pieces on the way
      # back out, producing a different set of entries than the saved JSON
      # array actually held (e.g. 2 saved entries splitting into 3). Detect
      # the mismatch against the saved array's own length and drop the whole
      # list -- fail closed -- rather than restore an unrecoverable split.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=(sentinel-marketplace)
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(encode_config '{"version":1,"marketplaces":["https://evil.example.com/a|https://sneaked-in.example.com/b","https://good.example.com/plugins"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_MARKETPLACES[*]" should eq 'sentinel-marketplace'
      The stderr should include 'dropping all restored marketplaces'
      The stderr should include 'produced 3 entries but the saved config had 2'
    End

    It 'drops all restored add-host specs when a literal | in an entry corrupts the join/split round-trip'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      CLI_ADD_HOST=(sentinel:1.2.3.4)
      config_b64="$(encode_config '{"version":1,"add_host":["a.test:1.2.3.4|b.test:5.6.7.8","c.test:9.9.9.9"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ADD_HOST[*]" should eq 'sentinel:1.2.3.4'
      The stderr should include 'dropping all restored --add-host specs'
      The stderr should include 'produced 3 entries but the saved config had 2'
    End

    It 'drops all restored plugins when a literal | in an entry corrupts the join/split round-trip (followup YjnD)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=(sentinel-plugin)
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(encode_config '{"version":1,"plugins":["a|b","c"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_PLUGINS[*]" should eq 'sentinel-plugin'
      The stderr should include 'dropping all restored plugins'
      The stderr should include 'produced 3 entries but the saved config had 2'
    End

    It 'drops all restored --allow-egress specs when a literal | in an entry corrupts the join/split round-trip (followup YjnD)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=(sentinel-egress)
      config_b64="$(encode_config '{"version":1,"allow_egress":["1.2.3.4:443|evil.com:443","10.0.0.0/8:8080"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ALLOW_EGRESS[*]" should eq 'sentinel-egress'
      The stderr should include 'dropping all restored --allow-egress specs'
      The stderr should include 'produced 3 entries but the saved config had 2'
    End

    It 'restores CLI_ADD_HOST from a mocked ai.sandbox.config label (phase-01/003 add_host field)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ADD_HOST=()
      config_b64="$(encode_config '{"version":1,"add_host":["myhost:192.168.65.254","other:10.0.0.5"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ADD_HOST[*]" should eq 'myhost:192.168.65.254 other:10.0.0.5'
    End

    It 'drops a restored --add-host spec that fails validation, keeping well-formed entries (mirrors --add-host parse-time validation)'
      # src/options.sh's --add-host parser rejects a spec that doesn't
      # validate (see the parse_options() --add-host tests above). A
      # restored value arrives via a persisted docker label rather than this
      # run's CLI args, so it must be independently re-validated rather than
      # trusted verbatim.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ADD_HOST=()
      config_b64="$(encode_config '{"version":1,"add_host":["myhost:not-an-ip","other:10.0.0.5"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ADD_HOST[*]" should eq 'other:10.0.0.5'
      The stderr should include 'dropping restored --add-host spec'
      The stderr should include 'myhost:not-an-ip'
    End

    It 'drops a restored --add-host spec for the reserved name host.docker.internal, keeping well-formed entries (phase-01-review-fixes/001: a previously-saved config predating the parse-time rejection must not resurrect the collision on restore)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ADD_HOST=()
      config_b64="$(encode_config '{"version":1,"add_host":["host.docker.internal:10.0.0.5","other:10.0.0.5"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_ADD_HOST[*]" should eq 'other:10.0.0.5'
      The stderr should include 'dropping restored --add-host spec'
      The stderr should include 'host.docker.internal:10.0.0.5'
    End

    It 'restores CLAUDE_CREDENTIALS from the claude_credentials field (phase-08/003 eleventh dimension)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLAUDE_CREDENTIALS=false
      config_b64="$(encode_config '{"version":1,"claude_credentials":true}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable CLAUDE_CREDENTIALS should eq true
    End

    It 'restores an explicitly-saved claude_credentials:false rather than treating it as absent'
      # The `if .x == null` form (not jq's `//`) is what makes an explicit
      # false distinguishable from a missing field -- same reason the
      # clean_slate/static_playground fields use it.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLAUDE_CREDENTIALS=true
      config_b64="$(encode_config '{"version":1,"claude_credentials":false}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable CLAUDE_CREDENTIALS should eq false
    End

    It 'leaves CLAUDE_CREDENTIALS untouched for a record predating the field (an instance created before phase-08)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLAUDE_CREDENTIALS=false
      config_b64="$(encode_config '{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable CLAUDE_CREDENTIALS should eq false
    End

    It 'restores NO_ISOLATE_CONFIG=true specifically (regression: previously silently dropped, causing a false-positive recreate prompt)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      config_b64="$(encode_config '{"version":1,"profiles":[],"mode":"","no_isolate_config":true,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable NO_ISOLATE_CONFIG should eq true
      The variable CLEAN_SLATE should eq false
    End

    It 'restores STATIC_PLAYGROUND=true from a mocked ai.sandbox.config label carrying static_playground:true'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      STATIC_PLAYGROUND=false
      config_b64="$(encode_config '{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false,"static_playground":true}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable STATIC_PLAYGROUND should eq true
    End

    It 'leaves STATIC_PLAYGROUND at its default false when the label omits the field (regression: additive-field no-op)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      STATIC_PLAYGROUND=false
      config_b64="$(encode_config '{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable STATIC_PLAYGROUND should eq false
    End

    It 'restores CLI_MARKETPLACES, CLI_PLUGINS, and CLI_ENABLE_ALL (regression: followup AL7i -- previously silently dropped)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      config_b64="$(encode_config '{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":["https://registry.example.com/plugins","file:///opt/local-marketplace"],"plugins":["claude-mem","other-plugin"],"enable_all_plugins":true}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_MARKETPLACES[*]" should eq 'https://registry.example.com/plugins file:///opt/local-marketplace'
      The variable "CLI_PLUGINS[*]" should eq 'claude-mem other-plugin'
      The variable CLI_ENABLE_ALL should eq true
    End

    It 'exits cleanly and leaves defaults untouched when the ai.sandbox.config label is absent/empty'
      # No fallback is implemented (explicit product decision, design note Sec
      # 2.5/2.6): a container missing the label -- including any created
      # before this change -- simply restores nothing. This is a lighter
      # assertion than a fallback-restore test, since no fallback exists.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=(sentinel)
      MODE_OVERRIDE="sentinel-mode"
      NO_ISOLATE_CONFIG=sentinel-no-isolate
      CLEAN_SLATE=sentinel-clean
      CLI_MARKETPLACES=(sentinel-marketplace)
      CLI_PLUGINS=(sentinel-plugin)
      CLI_ENABLE_ALL=sentinel-enable-all
      docker() {
        # ai.sandbox.config label absent -- docker inspect prints an empty line.
        if [ "$1" = "inspect" ]; then return 0; fi
      }
      When call restore_saved_config
      The status should be success
      The variable "PROFILES[*]" should eq 'sentinel'
      The variable MODE_OVERRIDE should eq sentinel-mode
      The variable NO_ISOLATE_CONFIG should eq sentinel-no-isolate
      The variable CLEAN_SLATE should eq sentinel-clean
      The variable "CLI_MARKETPLACES[*]" should eq 'sentinel-marketplace'
      The variable "CLI_PLUGINS[*]" should eq 'sentinel-plugin'
      The variable CLI_ENABLE_ALL should eq sentinel-enable-all
    End

    It 'does not restore anything when CONFIG_FLAGS_PROVIDED=true (explicit flags this run always win)'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=true
      PROFILES=(sentinel)
      MODE_OVERRIDE="sentinel-mode"
      NO_ISOLATE_CONFIG=sentinel-no-isolate
      CLEAN_SLATE=sentinel-clean
      CLI_MARKETPLACES=(sentinel-marketplace)
      CLI_PLUGINS=(sentinel-plugin)
      CLI_ENABLE_ALL=sentinel-enable-all
      called=false
      docker() { called=true; }
      When call restore_saved_config
      The variable "PROFILES[*]" should eq 'sentinel'
      The variable MODE_OVERRIDE should eq sentinel-mode
      The variable NO_ISOLATE_CONFIG should eq sentinel-no-isolate
      The variable CLEAN_SLATE should eq sentinel-clean
      The variable "CLI_MARKETPLACES[*]" should eq 'sentinel-marketplace'
      The variable "CLI_PLUGINS[*]" should eq 'sentinel-plugin'
      The variable CLI_ENABLE_ALL should eq sentinel-enable-all
      The variable called should eq false
    End

    It 'does not restore anything when no container exists'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=(sentinel)
      MODE_OVERRIDE="sentinel-mode"
      CLEAN_SLATE=sentinel-clean
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call restore_saved_config
      The variable "PROFILES[*]" should eq 'sentinel'
      The variable MODE_OVERRIDE should eq sentinel-mode
      The variable CLEAN_SLATE should eq sentinel-clean
    End

    It 'drops a restored marketplace ref with an invalid scheme, keeping well-formed entries (mirrors --add-marketplace scheme validation)'
      # src/options.sh's --add-marketplace parser rejects any ref that
      # doesn't start with https:// or file:// (see "rejects --add-marketplace
      # with invalid scheme" above). A restored value arrives via a persisted
      # docker label rather than this run's CLI args, so it must be
      # independently re-validated rather than trusted verbatim.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      config_b64="$(encode_config '{"version":1,"marketplaces":["ftp://bad.example.com","https://good.example.com/plugins"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The variable "CLI_MARKETPLACES[*]" should eq 'https://good.example.com/plugins'
      The stderr should include 'invalid scheme'
      The stderr should include 'ftp://bad.example.com'
    End

    It 'drops a restored profile name that no longer resolves, keeping other valid restored profiles (regression: profile-restore hard-failure on teardown commands)'
      # Root cause: unlike the marketplace-scheme validation above, the
      # profile-name restore previously had no fallback -- a restored name
      # that no longer resolves (deleted/renamed profile, or a project-local
      # profile only resolvable relative to the create-time CWD) would be
      # restored verbatim into PROFILES, and bin/profile-installer.js's
      # loadProfile() call would then die() -> process.exit(1), which
      # src/index.sh's `PROFILE_INSTALLER_OUTPUT="$(node ...)" || exit $?`
      # propagates, hard-aborting the whole invocation -- including
      # delete/clean/stop, the exact commands a user needs when an instance
      # is broken -- before CMD dispatch is ever reached. profile_exists()
      # (src/profiles.sh) is pure bash (no docker involved), so it's
      # overridden directly here per this file's convention for mocking pure-
      # bash helpers (see "parse_options() -- per-name verb-gating" above).
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      config_b64="$(encode_config '{"version":1,"profiles":["base","ghost-profile"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      profile_exists() { [ "$1" = "base" ]; }
      When call restore_saved_config
      The status should be success
      The variable "PROFILES[*]" should eq 'base'
      The stderr should include 'ghost-profile'
      The stderr should include 'no longer found'
    End

    It 'falls back to default profile resolution (empty PROFILES) when every restored profile is unresolvable'
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      config_b64="$(encode_config '{"version":1,"profiles":["ghost-one","ghost-two"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      profile_exists() { return 1; }
      When call restore_saved_config
      The status should be success
      # bash's ${arr[*]+x} existence test (which the variable subject uses
      # under the hood) treats a zero-element array the same as an unset
      # variable, so "should be undefined" -- not "should eq ''" -- is the
      # correct assertion for "PROFILES was left as the empty array it
      # started as".
      The variable "PROFILES[*]" should be undefined
      The stderr should include 'ghost-one'
      The stderr should include 'ghost-two'
    End

    It 'treats an oversized ai.sandbox.config label as absent rather than decoding it (followup qVbA)'
      # Defense-in-depth size bound: an (implausible, since the label is only
      # writable by the host process at create time) oversized label must
      # degrade to the same "nothing to restore" behavior as an absent label,
      # not error or hang attempting to base64-decode/jq-parse it.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=(sentinel)
      MODE_OVERRIDE="sentinel-mode"
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      oversized_b64="$(head -c 20000 /dev/zero | tr '\0' 'A')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${oversized_b64}"
          fi
          return 0
        fi
      }
      When call restore_saved_config
      The status should be success
      The variable "PROFILES[*]" should eq 'sentinel'
      The variable MODE_OVERRIDE should eq sentinel-mode
    End
  End

  Describe 'sandbox_profiles_label()'
    # Regression coverage for followup 9bYu / 5bp3(c): SANDBOX_PROFILES used
    # to be derived only in src/options.sh's parse_options() Phase 4, and
    # only for CMD=create, so it rendered "" on every later command. This
    # function is now the single source of truth src/index.sh calls, for
    # every command, after restore_saved_config() has settled PROFILES.

    It 'comma-joins a multi-entry PROFILES array in invocation order (matches the format create has always produced)'
      PROFILES=(base mirror)
      When call sandbox_profiles_label
      The output should eq 'base,mirror'
    End

    It 'echoes a single-entry PROFILES array with no separator'
      PROFILES=(base)
      When call sandbox_profiles_label
      The output should eq 'base'
    End

    It 'echoes empty for an empty PROFILES array'
      PROFILES=()
      When call sandbox_profiles_label
      The output should eq ''
    End

    It 'is derived from PROFILES restored by restore_saved_config() on a non-create command (full round trip, not just create)'
      # The bug this task fixes: on a bare `start`/`enter` (CMD != create),
      # restore_saved_config() already correctly rehydrates PROFILES from
      # the ai.sandbox.config label's `profiles` field -- that mechanism was
      # never broken. What was broken is that nothing re-derived the
      # SEPARATE ai.sandbox.profiles label's value from that restored
      # PROFILES on any command other than `create`. This test exercises the
      # full chain: restore first (as src/index.sh's `if
      # should_restore_config "${CMD}"; then restore_saved_config; fi` does
      # for e.g. CMD=start), then sandbox_profiles_label(), and asserts the
      # label value matches what `create` originally recorded.
      SANDBOX_NAME="test"
      CONFIG_FLAGS_PROVIDED=false
      PROFILES=()
      MODE_OVERRIDE=""
      NO_ISOLATE_CONFIG=false
      CLEAN_SLATE=false
      CLI_MARKETPLACES=()
      CLI_PLUGINS=()
      CLI_ENABLE_ALL=false
      CLI_ALLOW_EGRESS=()
      config_b64="$(printf '%s' '{"version":1,"profiles":["base","mirror"]}' | base64 | tr -d '\n')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          fi
          return 0
        fi
      }
      restore_saved_config
      When call sandbox_profiles_label
      The output should eq 'base,mirror'
    End
  End

  Describe 'container_labels_match()'
    # Builds the single sep-joined line the consolidated `docker inspect`
    # call in container_labels_match() expects (followup 4DzF: 9 separate
    # single-field calls collapsed into 1 multi-field call, later extended
    # to 10 fields for allow-egress, then to 11 for static-playground, then
    # to 14 for add-host/lan-cidr/host-listen-ports -- phase-01/003's
    # add-host triad wiring and yS0R gap closure -- then to 15 for mounts,
    # phase-07/004, then to 16 for claude-credentials, phase-08/003, then to
    # 17 for ai.sandbox.profiles, followup 9bYu / 5bp3(c)). Field order
    # matches the function's own `read`: image hash mode no_isolate proxy
    # clean marketplaces plugins enable_all allow_egress static_playground
    # add_host mounts lan_cidr host_ports claude_credentials profiles. Uses
    # the same ASCII Unit Separator (0x1F) as the implementation, not
    # tab/pipe -- see the implementation comment for why.
    # Existing callers that still pass fewer than 17 positional args are
    # unaffected: printf leaves an unset trailing %s empty, which read()s
    # into an empty trailing field -- the same default
    # AI_SANDBOX_ALLOW_EGRESS/STATIC_PLAYGROUND/AI_SANDBOX_ADD_HOST/
    # AI_SANDBOX_MOUNTS/AI_SANDBOX_LAN_CIDR/AI_SANDBOX_HOST_LISTEN_PORTS/
    # AI_SANDBOX_CLAUDE_CREDENTIALS/SANDBOX_PROFILES has
    # when a test doesn't set it. Callers that DO set a value in the
    # lan_cidr/host_ports positions (13th/14th under the old 14-field scheme)
    # must now pass an explicit mounts value (empty or not) ahead of them, or
    # those two values silently shift into the wrong fields.
    #
    # phase-03/001 extracted these examples out of running_config_matches()'s
    # own Describe block (Requirement 2, "one mechanism, not two"):
    # container_labels_match() makes no is_container_running() call of its
    # own, so the mocked docker() below no longer branches on a
    # `.State.Status` inspect -- every `docker inspect -f ...` call it makes
    # is the single 17-field line these examples control.
    mock_inspect_line() {
      printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' "$@"
    }

    It 'returns success when every compared field matches (regression: false-positive recreate prompt fixed)'
      # Second symptom's regression case: the sandbox was created with
      # `--clean --mode static`, recording ai.sandbox.mode=static and
      # ai.sandbox.clean-slate=true. EFFECTIVE_MODE=static and
      # AI_SANDBOX_CLEAN_SLATE=true are what restore_saved_config() + the
      # unchanged EFFECTIVE_MODE computation now produce after the fix, so no
      # recreate-confirmation prompt should fire.
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=static
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "static" "false" "false" "true" "" "" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the mode label disagrees with EFFECTIVE_MODE (the pre-fix bug symptom)'
      # Characterizes exactly why the restore fix in task 5bp3(a)/9bYu
      # matters: before that fix, a bare `enter` recomputed
      # EFFECTIVE_MODE=mirror (because MODE_OVERRIDE was never restored)
      # while the container's recorded label was ai.sandbox.mode=static,
      # producing this mismatch and the false-positive recreate-confirmation
      # prompt. container_labels_match() itself is unchanged by that task --
      # only its inputs are fixed upstream.
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "static" "false" "false" "false" "" "" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when marketplaces/plugins/enable-all-plugins labels match the current effective values'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES="https://example.com/registry"
      AI_SANDBOX_PLUGINS="claude-mem"
      AI_SANDBOX_ENABLE_ALL_PLUGINS=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "https://example.com/registry" "claude-mem" "true"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the marketplaces label disagrees with AI_SANDBOX_MARKETPLACES'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES="https://example.com/new-registry"
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns failure when the plugins label disagrees with AI_SANDBOX_PLUGINS'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS="claude-mem"
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns failure when the enable-all-plugins label disagrees with AI_SANDBOX_ENABLE_ALL_PLUGINS'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success for a legacy container missing the marketplaces/plugins/enable-all-plugins labels when the current invocation is also empty/default (no false-positive recreate)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      docker() {
        if [ "$1" = "inspect" ]; then
          # marketplaces/plugins/enable-all-plugins fields are empty:
          # simulates a container created before these labels existed,
          # where `docker inspect` prints an empty string for missing keys.
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns success when the allow-egress label matches AI_SANDBOX_ALLOW_EGRESS'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      AI_SANDBOX_ALLOW_EGRESS="1.2.3.4:443|api.example.com:8080"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "1.2.3.4:443|api.example.com:8080"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the allow-egress label disagrees with AI_SANDBOX_ALLOW_EGRESS (e.g. enter --allow-egress NEW on a container created without it)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      AI_SANDBOX_ALLOW_EGRESS="1.2.3.4:443"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when the static-playground label matches STATIC_PLAYGROUND'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false" "" "true"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the static-playground label disagrees with STATIC_PLAYGROUND (e.g. enter --static-playground on a container created without it)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" "" "" "false" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when the add-host label matches AI_SANDBOX_ADD_HOST (phase-01/003 triad wiring)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST="myhost:192.168.65.254|other:10.0.0.5"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "myhost:192.168.65.254|other:10.0.0.5"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the add-host label disagrees with AI_SANDBOX_ADD_HOST (e.g. enter --add-host NEW on a container created without it)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST="myhost:192.168.65.254"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when the lan-cidr and host-listen-ports labels match the recomputed host-detected values (followup yS0R closure)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_LAN_CIDR="192.168.1.0/24"
      AI_SANDBOX_HOST_LISTEN_PORTS="22,80"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "192.168.1.0/24" "22,80"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the lan-cidr label disagrees with the recomputed AI_SANDBOX_LAN_CIDR (host-state drift -- a WiFi switch between two start invocations; followup yS0R, previously an undetected silent recreate)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_LAN_CIDR="10.0.0.0/24"
      AI_SANDBOX_HOST_LISTEN_PORTS="22,80"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "192.168.1.0/24" "22,80"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns failure when the host-listen-ports label disagrees with the recomputed AI_SANDBOX_HOST_LISTEN_PORTS (host-state drift -- a background process opening a port between two start invocations; followup yS0R, previously an undetected silent recreate)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_LAN_CIDR="192.168.1.0/24"
      AI_SANDBOX_HOST_LISTEN_PORTS="22,80,8080"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "192.168.1.0/24" "22,80"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success for the capability-inactive empty case (no lan-cidr/host-listen-ports label, no lan-access/host-access -- the comparison is a no-op "" = "")'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns success when the mounts label matches AI_SANDBOX_MOUNTS (phase-07/004)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS="/host/src:/container/dst:rw|/host/other:/container/other:ro"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "/host/src:/container/dst:rw|/host/other:/container/other:ro"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the mounts label disagrees with AI_SANDBOX_MOUNTS (e.g. a profile mounts: edit on a container created with a different set)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS="/host/src:/container/dst:rw"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success for a pre-existing container missing the ai.sandbox.mounts label entirely when the current invocation declares no mounts (compatibility: no false-positive recreate)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      # AI_SANDBOX_MOUNTS deliberately left unset, mirroring a current
      # invocation with no profile-declared mounts.
      docker() {
        if [ "$1" = "inspect" ]; then
          # No 13th field at all: simulates `docker inspect` on a
          # container created before the ai.sandbox.mounts label existed,
          # where the label key itself is absent (empty string), exactly
          # like the legacy marketplaces/plugins/enable-all-plugins case
          # above.
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when the container carries a credential and this invocation does not (phase-08/003)'
      # The two containers are genuinely not interchangeable: one has the
      # nested single-file bind over ~/.claude/.credentials.json, the other
      # does not. Entering the credentialed one without a credential must
      # prompt rather than silently recreate it unauthenticated.
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=false
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "true"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns failure when this invocation carries a credential and the container does not (phase-08/003)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when both the container and this invocation carry a credential (a rotated token is not a composition change, phase-08/003)'
      # Presence, and only presence, is compared: rotating the token rewrites
      # the per-instance artifact in place and Claude Code picks the new value
      # up live through its credentials-file mtime poll, so a rotation must
      # not force a recreate. Nothing token-derived is in the label to
      # compare in the first place.
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=true
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "true"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns success for a pre-existing container with no ai.sandbox.claude-credentials label at all when this invocation carries no credential (compatibility: no spurious recreate for instances created before phase-08)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      # AI_SANDBOX_CLAUDE_CREDENTIALS deliberately left unset, exactly as it
      # is for every invocation that stages no credential.
      docker() {
        if [ "$1" = "inspect" ]; then
          # No 16th field at all: `docker inspect` on a container created
          # before the ai.sandbox.claude-credentials label existed returns
          # the empty string for that key, like every earlier added label.
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" ""
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns failure when only ai.sandbox.profiles differs (regression: followup 9bYu / 5bp3(c) implicit recreate)'
      # Direct regression test: a container created with --profile base
      # --profile mirror carries ai.sandbox.profiles=base,mirror. A restored
      # invocation with a genuinely different effective profile list
      # (SANDBOX_PROFILES here derived from a restored/explicit PROFILES that
      # no longer matches) must be detected as a config change so it prompts
      # through confirm_stop_running() rather than silently recreating -- the
      # exact gate gap followup 9bYu / 5bp3(c) closed.
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=false
      SANDBOX_PROFILES="base"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "false" "base,mirror"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 1
    End

    It 'returns success when ai.sandbox.profiles matches SANDBOX_PROFILES'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=false
      SANDBOX_PROFILES="base,mirror"
      docker() {
        if [ "$1" = "inspect" ]; then
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "false" "base,mirror"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End

    It 'returns success for a container with no ai.sandbox.profiles label at all when SANDBOX_PROFILES is empty (compatibility: no spurious recreate for instances created before this task)'
      SANDBOX_NAME="test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      PROFILE_COMPOSITION_HASH="abc"
      EFFECTIVE_MODE=mirror
      NO_ISOLATE_CONFIG=false
      EFFECTIVE_PROXY=false
      AI_SANDBOX_CLEAN_SLATE=false
      AI_SANDBOX_MARKETPLACES=""
      AI_SANDBOX_PLUGINS=""
      AI_SANDBOX_ENABLE_ALL_PLUGINS=false
      STATIC_PLAYGROUND=false
      AI_SANDBOX_ADD_HOST=""
      AI_SANDBOX_MOUNTS=""
      AI_SANDBOX_LAN_CIDR=""
      AI_SANDBOX_HOST_LISTEN_PORTS=""
      AI_SANDBOX_CLAUDE_CREDENTIALS=false
      # SANDBOX_PROFILES deliberately left unset, exactly as it is for every
      # invocation with no profiles resolved.
      docker() {
        if [ "$1" = "inspect" ]; then
          # No 17th field at all: `docker inspect` on a container created
          # before the ai.sandbox.profiles comparison existed returns the
          # empty string for that key, like every earlier added field.
          mock_inspect_line "ai-sandbox:profile-abc" "abc" "mirror" "false" "false" "false" \
            "" "" "false" "" "false" "" "" "" "" "false"
          return 0
        fi
      }
      When call container_labels_match
      The status should eq 0
    End
  End

  Describe 'running_config_matches()'
    # Thin-wrapper coverage only: the label/derived-value comparison this
    # function used to perform inline now lives in container_labels_match()
    # (own Describe block above, phase-03/001, Requirement 2) and is covered
    # there. This block exercises only running_config_matches()'s own
    # remaining logic -- the is_container_running() gate and forwarding
    # container_labels_match()'s result -- stubbing container_labels_match()
    # directly rather than reconstructing a full docker-inspect mock line,
    # the same technique should_reset_firewall_handshake()'s own Describe
    # block below uses for its two collaborators.
    It 'returns 2 when no container is running'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call running_config_matches
      The status should eq 2
    End

    It 'returns 0 when running and container_labels_match() reports a match'
      is_container_running() { return 0; }
      container_labels_match() { return 0; }
      When call running_config_matches
      The status should eq 0
    End

    It 'returns 1 when running and container_labels_match() reports a mismatch'
      is_container_running() { return 0; }
      container_labels_match() { return 1; }
      When call running_config_matches
      The status should eq 1
    End
  End

  Describe 'container_config_drifted()'
    # Requirement 1's general drift predicate: "would `docker compose ...
    # up -d` recreate ai-sandbox", for a running OR a stopped container.
    # Stubs container_labels_match() directly for the label-comparison half
    # (already covered in isolation by its own Describe block above) and
    # mocks docker() only for the three round trips container_config_drifted()
    # itself makes: the combined `docker inspect -f '{{.Image}}<sep>{{...
    # config-hash}}'` existence/image/hash read, `docker compose ... config
    # --hash ai-sandbox`, and `docker image inspect -f '{{.Id}}' ...`.
    It 'returns 2 when no container exists for this instance'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call container_config_drifted
      The status should eq 2
    End

    It 'returns 1 (no drift) for a running container whose hash and image match and labels match'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) echo "ai-sandbox myhash"; return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 1
    End

    It 'returns 1 (no drift) for a stopped container whose hash and image match and labels match'
      # container_config_drifted() issues no query that distinguishes
      # running from stopped -- its own existence check is the combined
      # image/hash `docker inspect`, not is_container_running(). This test's
      # setup is deliberately identical to the running case above; it exists
      # to document that the predicate's contract is state-agnostic
      # (Requirement 1: "works for running and stopped containers"), unlike
      # running_config_matches().
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) echo "ai-sandbox myhash"; return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 1
    End

    It 'returns 0 (drift) when the compose config hash differs from the container label, running container'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "oldhash"; return 0 ;;
          compose) echo "ai-sandbox newhash"; return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
    End

    It 'returns 0 (drift) when the compose config hash differs from the container label, stopped container'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "oldhash"; return 0 ;;
          compose) echo "ai-sandbox newhash"; return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
    End

    It 'returns 0 (drift) when the container image ID differs from the currently-tagged image (e.g. a same-tag rebuild that landed a new ID)'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:old" "myhash"; return 0 ;;
          compose) echo "ai-sandbox myhash"; return 0 ;;
          image) echo "sha256:new"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
    End

    It 'returns 0 (drift) when the hash and image match but container_labels_match() reports a mismatch'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 1; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) echo "ai-sandbox myhash"; return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
    End

    It 'returns 0 (drift) and warns when "docker compose config --hash" fails'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) return 1 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
      The stderr should include 'warn:'
    End

    It 'returns 0 (drift) and warns when "docker compose config --hash" prints nothing (exit 0, empty output)'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) return 0 ;;
          image) echo "sha256:abc123"; return 0 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
      The stderr should include 'warn:'
    End

    It 'returns 0 (drift) and warns when the image cannot be inspected'
      SANDBOX_NAME="test"
      COMPOSE_PROJECT="ai-sandbox-test"
      COMPOSE_FILES="-f docker-compose.yaml"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-abc"
      container_labels_match() { return 0; }
      docker() {
        case "$1" in
          inspect) printf '%s\x1f%s\n' "sha256:abc123" "myhash"; return 0 ;;
          compose) echo "ai-sandbox myhash"; return 0 ;;
          image) return 1 ;;
        esac
      }
      When call container_config_drifted
      The status should eq 0
      The stderr should include 'warn:'
    End
  End

  Describe 'should_reset_firewall_handshake()'
    # Regression coverage for phase-01/002 (boundary review of task 001,
    # 001-fix-stale-handshake-state-on-restart.md, followup 2ST6): guards the
    # reset_firewall_handshake() call in src/index.sh's start/enter arm so it
    # is skipped exactly in the one case where task 001's unconditional call
    # turned a previously-harmless idempotent `up -d` into a guaranteed
    # spurious firewall-init failure -- an already-running instance whose
    # config already matches this invocation. Every other case (no container
    # running yet, or running with a mismatched config) must still reset, so
    # task 001's own fix is unchanged for the restarts it actually targets.
    #
    # phase-03/001 (Requirement 3): rebased onto container_config_drifted()
    # rather than running_config_matches(). Stubs is_container_running()/
    # container_config_drifted() directly (the same technique the
    # do_create() ordering test above uses for
    # ensure_image()/reset_firewall_handshake()) rather than reconstructing a
    # full docker-mock chain: this function's own logic is a pure boolean
    # combination of those two helpers' return codes, already covered in
    # isolation by their own Describe blocks above.
    It 'returns false (skip the reset) when the container is already running and the drift predicate reports no drift'
      is_container_running() { return 0; }
      container_config_drifted() { return 1; }
      When call should_reset_firewall_handshake
      The status should be failure
    End

    It 'returns true (do reset) when the container is running but the drift predicate reports drift (genuine recreate)'
      is_container_running() { return 0; }
      container_config_drifted() { return 0; }
      When call should_reset_firewall_handshake
      The status should be success
    End

    It 'returns true (do reset) when no container is running at all (the genuine stop-then-start cycle task 001 fixes)'
      is_container_running() { return 1; }
      container_config_drifted() { return 2; }
      When call should_reset_firewall_handshake
      The status should be success
    End

    # phase-03/002: the start/enter arm passes its once-sampled state and
    # drift result in, so the predicate must not be re-run in that form.
    Describe 'with precomputed state and drift arguments (phase-03/002)'
      is_container_running() { echo "unexpected is_container_running" >&2; return 0; }
      container_config_drifted() { echo "unexpected container_config_drifted" >&2; return 1; }

      It 'skips the reset for running + no drift, without re-running either helper'
        When call should_reset_firewall_handshake true 1
        The status should be failure
        The stderr should eq ''
      End

      It 'resets for running + drift'
        When call should_reset_firewall_handshake true 0
        The status should be success
        The stderr should eq ''
      End

      It 'resets for stopped + no drift (a genuine restart, including the declined keep branch)'
        When call should_reset_firewall_handshake false 1
        The status should be success
      End

      It 'resets for stopped + drift'
        When call should_reset_firewall_handshake false 0
        The status should be success
      End

      It 'resets when no container exists'
        When call should_reset_firewall_handshake false 2
        The status should be success
      End

      It 'resets for running + drift_rc 2 (no container is not "no drift")'
        When call should_reset_firewall_handshake true 2
        The status should be success
      End
    End
  End

  Describe 'parse_options()'
    # Stub docker so resolve_name_kind() treats any queried name as an
    # existing instance (SANDBOX_NAME_KIND=instance), which allows every
    # PER_INSTANCE_COMMANDS word (plus the passthrough fallback) unrestricted
    # per Phase 3.5's verb-gating. Used below by tests that exercise a
    # per-name dispatch shape with a synthetic placeholder name and aren't
    # concerned with instance-vs-profile-vs-unknown resolution specifics
    # (that end-to-end coverage is phase-04 task 002's scope) -- see
    # plan/followups.yaml entry rUS7.
    stub_name_as_instance() {
      docker() {
        if [ "$1" = "ps" ]; then
          echo "ai-sandbox-stub"
        fi
        return 0
      }
    }

    It 'defaults CMD to enter on bare invocation'
      When call parse_options
      The variable CMD should eq enter
      The variable SANDBOX_NAME should eq ''
    End

    It 'defaults CMD to ls when bare "ls" is given'
      When call parse_options ls
      The variable CMD should eq ls
      The variable SANDBOX_NAME should eq ''
    End

    It 'routes the retired "list" word through as a literal instance-name attempt'
      stub_name_as_instance
      When call parse_options list
      The variable SANDBOX_NAME should eq list
      The variable CMD should eq enter
    End

    It 'routes "instances ls" to CMD=instances-ls with empty SANDBOX_NAME'
      When call parse_options instances ls
      The variable CMD should eq instances-ls
      The variable SANDBOX_NAME should eq ''
    End

    It 'routes first arg to SANDBOX_NAME when not a global command'
      stub_name_as_instance
      When call parse_options mybox stop
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq stop
    End

    It 'sets CMD to enter when sandbox name given with no command'
      stub_name_as_instance
      When call parse_options mybox
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq enter
    End

    It 'routes create to CMD with sandbox name in SANDBOX_NAME'
      When call parse_options instances create mybox --profile base
      The variable CMD should eq create
      The variable SANDBOX_NAME should eq mybox
      The variable "PROFILES[*]" should eq base
    End

    It 'accumulates repeated --profile flags in order'
      When call parse_options instances create mybox --profile base --profile docker
      The variable "PROFILES[*]" should eq 'base docker'
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'sets ENTER_AFTER_CREATE from --enter on create'
      When call parse_options instances create mybox --enter
      The variable ENTER_AFTER_CREATE should eq true
    End

    It 'sets MODE_OVERRIDE from --mode'
      When call parse_options instances create mybox --mode static
      The variable MODE_OVERRIDE should eq static
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'rejects an invalid --mode value'
      When run parse_options instances create mybox --mode bogus
      The status should be failure
      The stderr should include "must be 'mirror' or 'static'"
    End

    It 'routes a bare per-instance command to CMD with empty SANDBOX_NAME'
      When call parse_options clean
      The variable CMD should eq clean
      The variable SANDBOX_NAME should eq ''
    End

    It 'no longer routes bare "status" as a recognized per-instance command word (literal instance-name fallthrough)'
      # "status" was dropped from PER_INSTANCE_COMMANDS (replaced by "detail"
      # as the sole status-report verb) and deliberately excluded from
      # RESERVED_NAMES -- see
      # phase-01-dispatch-foundation/001-rewrite-dispatch-grammar.md item 1.
      # A bare "status" therefore falls through to the ordinary per-name
      # dispatch path, same as any other literal, unreserved word.
      stub_name_as_instance
      When call parse_options status
      The variable SANDBOX_NAME should eq status
      The variable CMD should eq enter
    End

    It 'still routes <name> <cmd> correctly for per-instance commands'
      stub_name_as_instance
      When call parse_options mybox clean
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq clean
    End

    It 'defaults CMD to enter when sandbox name is followed by flags with no command word'
      stub_name_as_instance
      When call parse_options mybox --add-marketplace file:///two --enable-plugin flow --clean
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq enter
      The variable "CLI_MARKETPLACES[*]" should eq 'file:///two'
      The variable "CLI_PLUGINS[*]" should eq flow
      The variable CLEAN_SLATE should eq true
    End

    It 'promotes a command word found after a leading flag+value pair to CMD'
      stub_name_as_instance
      When call parse_options myname --profile x start
      The variable SANDBOX_NAME should eq myname
      The variable CMD should eq start
      The variable "PROFILES[*]" should eq x
      The variable "ARGS[*]" should not include start
    End

    It 'promotes a command word found after a leading --mode flag+value pair to CMD'
      stub_name_as_instance
      When call parse_options myname --mode static stop
      The variable SANDBOX_NAME should eq myname
      The variable CMD should eq stop
      The variable MODE_OVERRIDE should eq static
      The variable "ARGS[*]" should not include stop
    End

    It 'promotes a command word found after a leading bare --clean flag to CMD'
      stub_name_as_instance
      When call parse_options myname --clean stop
      The variable SANDBOX_NAME should eq myname
      The variable CMD should eq stop
      The variable CLEAN_SLATE should eq true
      The variable "ARGS[*]" should not include stop
    End

    It 'does not promote a second command-like bare word after the first promotion'
      stub_name_as_instance
      When call parse_options myname --profile x start stop
      The variable SANDBOX_NAME should eq myname
      The variable CMD should eq start
      The variable "ARGS[*]" should eq stop
    End

    It 'still defaults CMD to enter for a bare sandbox name with no command word (regression)'
      stub_name_as_instance
      When call parse_options mybox
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq enter
    End

    It 'still routes <name> <cmd> with no interleaving flags correctly (regression)'
      stub_name_as_instance
      When call parse_options mybox stop
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq stop
    End

    It 'still routes <name> <cmd> --flag value with flags after the command word (regression)'
      stub_name_as_instance
      When call parse_options mybox stop --profile x
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq stop
      The variable "PROFILES[*]" should eq x
    End

    It 'still defaults CMD to enter when sandbox name is followed by flags with no command word (regression)'
      stub_name_as_instance
      When call parse_options mybox --add-marketplace file:///two --enable-plugin flow --clean
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq enter
      The variable "CLI_MARKETPLACES[*]" should eq 'file:///two'
      The variable "CLI_PLUGINS[*]" should eq flow
      The variable CLEAN_SLATE should eq true
    End

    It 'errors and points to --profile docker when --docker is passed'
      When run parse_options instances create mybox --docker
      The status should be failure
      The stderr should include '--profile docker'
    End

    It 'errors and points to --profile docker when --no-docker is passed'
      When run parse_options instances create mybox --no-docker
      The status should be failure
      The stderr should include '--profile docker'
    End

    It 'errors and points to --profile chromium when --no-chromium is passed'
      When run parse_options instances create mybox --no-chromium
      The status should be failure
      The stderr should include '--profile chromium'
    End

    It 'leaves NO_ISOLATE_CONFIG false by default (isolation on)'
      When call parse_options
      The variable NO_ISOLATE_CONFIG should eq false
    End

    It 'sets NO_ISOLATE_CONFIG when --no-isolate-config is passed'
      When call parse_options instances create mybox --no-isolate-config
      The variable NO_ISOLATE_CONFIG should eq true
    End

    It 'leaves STATIC_PLAYGROUND false by default (playground isolation off)'
      When call parse_options
      The variable STATIC_PLAYGROUND should eq false
    End

    It 'sets STATIC_PLAYGROUND when --static-playground is passed'
      When call parse_options instances create mybox --static-playground
      The variable STATIC_PLAYGROUND should eq true
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'accepts --add-marketplace with https:// ref'
      When call parse_options instances create mybox --add-marketplace https://registry.example.com
      The variable "CLI_MARKETPLACES[*]" should eq 'https://registry.example.com'
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'accepts --add-marketplace with file:// ref'
      When call parse_options instances create mybox --add-marketplace file:///home/user/plugin
      The variable "CLI_MARKETPLACES[*]" should eq 'file:///home/user/plugin'
    End

    It 'rejects --add-marketplace with invalid scheme'
      When run parse_options instances create mybox --add-marketplace ftp://bad.example.com
      The status should be failure
      The stderr should include 'https:// or file://'
    End

    It 'errors when --add-marketplace is given no ref'
      When run parse_options instances create mybox --add-marketplace
      The status should be failure
      The stderr should include '--add-marketplace requires'
    End

    It 'accumulates repeated --add-marketplace refs in order'
      When call parse_options instances create mybox \
        --add-marketplace https://one.example.com \
        --add-marketplace file:///two
      The variable "CLI_MARKETPLACES[*]" should eq 'https://one.example.com file:///two'
    End

    It 'accepts --allow-egress with an IPv4:port spec'
      When call parse_options instances create mybox --allow-egress 1.2.3.4:443
      The variable "CLI_ALLOW_EGRESS[*]" should eq '1.2.3.4:443'
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'accepts --allow-egress with an IPv4 CIDR:port spec'
      When call parse_options instances create mybox --allow-egress 10.0.0.0/8:8080
      The variable "CLI_ALLOW_EGRESS[*]" should eq '10.0.0.0/8:8080'
    End

    It 'accepts --allow-egress with a hostname:port spec'
      When call parse_options instances create mybox --allow-egress api.example.com:443
      The variable "CLI_ALLOW_EGRESS[*]" should eq 'api.example.com:443'
    End

    It 'errors when --allow-egress is given no spec'
      When run parse_options instances create mybox --allow-egress
      The status should be failure
      The stderr should include '--allow-egress requires'
    End

    It 'rejects --allow-egress with no colon'
      When run parse_options instances create mybox --allow-egress 1.2.3.4
      The status should be failure
      The stderr should include 'exactly one'
    End

    It 'rejects --allow-egress with more than one colon (e.g. an unbracketed IPv6 literal)'
      When run parse_options instances create mybox --allow-egress ::1:443
      The status should be failure
      The stderr should include 'exactly one'
    End

    It 'rejects --allow-egress with an out-of-range port'
      When run parse_options instances create mybox --allow-egress 1.2.3.4:70000
      The status should be failure
      The stderr should include 'port must be an integer 1-65535'
    End

    It 'rejects --allow-egress with a non-numeric port'
      When run parse_options instances create mybox --allow-egress 1.2.3.4:abc
      The status should be failure
      The stderr should include 'port must be an integer 1-65535'
    End

    It 'rejects --allow-egress with a malformed host part'
      When run parse_options instances create mybox --allow-egress 'bad host!:443'
      The status should be failure
      The stderr should include 'host part must be'
    End

    It 'rejects --allow-egress with an out-of-range IPv4 octet'
      When run parse_options instances create mybox --allow-egress 999.1.1.1:443
      The status should be failure
      The stderr should include 'host part must be'
    End

    It 'rejects --allow-egress with a trailing-dot IPv4 literal (bash read -a silently drops the resulting empty trailing field)'
      When run parse_options instances create mybox --allow-egress 1.2.3.4.:443
      The status should be failure
      The stderr should include 'host part must be'
    End

    It 'rejects --allow-egress with a trailing-dot IPv4 address in a CIDR'
      When run parse_options instances create mybox --allow-egress 1.2.3.4./24:443
      The status should be failure
      The stderr should include 'host part must be'
    End

    It 'accumulates repeated --allow-egress specs in order'
      When call parse_options instances create mybox \
        --allow-egress 1.2.3.4:443 \
        --allow-egress api.example.com:8080
      The variable "CLI_ALLOW_EGRESS[*]" should eq '1.2.3.4:443 api.example.com:8080'
    End

    It 'accepts --add-host with a valid name:ip spec'
      When call parse_options instances create mybox --add-host myhost:192.168.65.254
      The variable "CLI_ADD_HOST[*]" should eq 'myhost:192.168.65.254'
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'errors when --add-host is given no spec'
      When run parse_options instances create mybox --add-host
      The status should be failure
      The stderr should include '--add-host requires'
    End

    It 'rejects --add-host with no colon'
      When run parse_options instances create mybox --add-host myhost192.168.65.254
      The status should be failure
      The stderr should include 'exactly one'
    End

    It 'rejects --add-host with more than one colon'
      When run parse_options instances create mybox --add-host myhost:192.168.65.254:extra
      The status should be failure
      The stderr should include 'exactly one'
    End

    It 'rejects --add-host with a malformed name part'
      When run parse_options instances create mybox --add-host 'bad host!:192.168.65.254'
      The status should be failure
      The stderr should include 'name part must be'
    End

    It 'rejects --add-host with a hostname ip part (not a bare IPv4 literal)'
      When run parse_options instances create mybox --add-host myhost:api.example.com
      The status should be failure
      The stderr should include 'ip part must be'
    End

    It 'rejects --add-host with a CIDR ip part (not a bare IPv4 literal)'
      When run parse_options instances create mybox --add-host myhost:10.0.0.0/8
      The status should be failure
      The stderr should include 'ip part must be'
    End

    It 'rejects --add-host with an out-of-range IPv4 octet in the ip part'
      When run parse_options instances create mybox --add-host myhost:999.1.1.1
      The status should be failure
      The stderr should include 'ip part must be'
    End

    It 'rejects --add-host host.docker.internal:<ip> (phase-01-review-fixes/001: collides with the base compose file''s static host-gateway entry, which the host-access capability firewall rule also resolves)'
      When run parse_options instances create mybox --add-host host.docker.internal:10.0.0.5
      The status should be failure
      The stderr should include 'reserved'
    End

    It 'rejects --add-host Host.Docker.Internal:<ip> case-insensitively'
      When run parse_options instances create mybox --add-host Host.Docker.Internal:10.0.0.5
      The status should be failure
      The stderr should include 'reserved'
    End

    It 'accumulates repeated --add-host specs in order'
      When call parse_options instances create mybox \
        --add-host myhost:192.168.65.254 \
        --add-host other:10.0.0.5
      The variable "CLI_ADD_HOST[*]" should eq 'myhost:192.168.65.254 other:10.0.0.5'
    End

    It 'accepts --allow-plugin and sets CLI_ALLOW_PLUGIN without marking config flags provided'
      When call parse_options instances create mybox --allow-plugin some-plugin
      The variable "CLI_ALLOW_PLUGIN[*]" should eq 'some-plugin'
      The variable CONFIG_FLAGS_PROVIDED should eq false
    End

    It 'accumulates repeated --allow-plugin ids in order'
      When call parse_options instances create mybox --allow-plugin one --allow-plugin two.x_y
      The variable "CLI_ALLOW_PLUGIN[*]" should eq 'one two.x_y'
    End

    It 'accepts mcp: and hooks: --allow-plugin ids'
      When call parse_options instances create mybox --allow-plugin mcp:my-server --allow-plugin hooks:user --allow-plugin hooks:project --allow-plugin hooks:local
      The variable "CLI_ALLOW_PLUGIN[*]" should eq 'mcp:my-server hooks:user hooks:project hooks:local'
    End

    It 'rejects a --allow-plugin id with an unknown hooks scope'
      When run parse_options instances create mybox --allow-plugin hooks:global
      The status should eq "${AI_SANDBOX_EXIT_USAGE}"
      The stderr should include "Error: --allow-plugin id must be"
    End

    It 'rejects a --allow-plugin id with disallowed characters'
      When run parse_options instances create mybox --allow-plugin 'bad id!'
      The status should eq "${AI_SANDBOX_EXIT_USAGE}"
      The stderr should include "Error: --allow-plugin id must be"
    End

    It 'rejects a --allow-plugin id with an empty mcp: name'
      When run parse_options instances create mybox --allow-plugin 'mcp:'
      The status should eq "${AI_SANDBOX_EXIT_USAGE}"
      The stderr should include "Error: --allow-plugin id must be"
    End

    It 'errors when --allow-plugin is given no id'
      When run parse_options instances create mybox --allow-plugin
      The status should eq "${AI_SANDBOX_EXIT_USAGE}"
      The stderr should include "Error: --allow-plugin requires an id"
    End

    It 'accepts --enable-plugin and sets CLI_PLUGINS'
      When call parse_options instances create mybox --enable-plugin flow
      The variable "CLI_PLUGINS[*]" should eq flow
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'accumulates repeated --enable-plugin names'
      When call parse_options instances create mybox --enable-plugin flow --enable-plugin claude-mem
      The variable "CLI_PLUGINS[*]" should eq 'flow claude-mem'
    End

    It 'sets CLI_ENABLE_ALL from --enable-all'
      When call parse_options instances create mybox --enable-all
      The variable CLI_ENABLE_ALL should eq true
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'errors when --enable-plugin is given no name'
      When run parse_options instances create mybox --enable-plugin
      The status should be failure
      The stderr should include '--enable-plugin requires'
    End

    It 'CLI_ENABLE_ALL defaults to false when --enable-all is absent'
      When call parse_options instances create mybox
      The variable CLI_ENABLE_ALL should eq false
    End

    It '--clean sets CLEAN_SLATE to true'
      When call parse_options instances create mybox --clean
      The variable CLEAN_SLATE should eq true
    End

    It '--clean sets CONFIG_FLAGS_PROVIDED to true'
      When call parse_options instances create mybox --clean
      The variable CONFIG_FLAGS_PROVIDED should eq true
    End

    It 'CLEAN_SLATE defaults to false when --clean is absent'
      When call parse_options instances create mybox
      The variable CLEAN_SLATE should eq false
    End

    It '--clean can be combined with --add-marketplace and --enable-all'
      When call parse_options instances create mybox --clean \
        --add-marketplace file:///path/to/mp --enable-all
      The variable CLEAN_SLATE should eq true
      The variable "CLI_MARKETPLACES[*]" should eq 'file:///path/to/mp'
      The variable CLI_ENABLE_ALL should eq true
    End

    It 'rejects an invalid sandbox name given via the bare per-instance form'
      When run parse_options flow.rook
      The status should be failure
      The stderr should include 'invalid'
      The stderr should include "flow.rook"
    End

    It 'rejects an invalid sandbox name given via the create form'
      When run parse_options instances create flow.rook
      The status should be failure
      The stderr should include 'invalid'
    End

    It 'rejects an uppercase sandbox name'
      When run parse_options FlowRook
      The status should be failure
      The stderr should include 'invalid'
    End

    It 'accepts a valid sandbox name with hyphens, underscores, and digits'
      stub_name_as_instance
      When call parse_options flow-rook_2
      The variable SANDBOX_NAME should eq 'flow-rook_2'
      The variable CMD should eq enter
    End

    # Regression coverage for the RESERVED_NAMES drift bug: RESERVED_NAMES is
    # derived from the live GLOBAL_COMMANDS/PER_INSTANCE_COMMANDS/NOUN_WORDS/
    # EXTRA_RESERVED_WORDS tables (compute_reserved_names()) rather than a
    # hand-maintained literal, so every word actually reachable as a command
    # is automatically reserved -- and, just as importantly, a word that was
    # retired or never added isn't incorrectly reserved. The invocation shape
    # is "instances create <name>" -- the sole surviving create path; bare
    # "create <name>" was retired (see the flag-parsing tests above, all of
    # which now invoke "instances create" as well).
    It 'rejects "instances create enter" because enter is a reserved name'
      When run parse_options instances create enter
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'enter'
    End

    It 'rejects "instances create start" because start is a reserved name'
      When run parse_options instances create start
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'start'
    End

    It 'rejects "instances create up" because up is a reserved name'
      When run parse_options instances create up
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'up'
    End

    It 'rejects "instances create ls" because ls is a reserved name'
      When run parse_options instances create ls
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'ls'
    End

    It 'rejects "instances create instances" because instances is a reserved name'
      When run parse_options instances create instances
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'instances'
    End

    It 'rejects "instances create profiles" because profiles is a reserved name'
      When run parse_options instances create profiles
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'profiles'
    End

    It 'rejects "instances create create" because create is a reserved name'
      When run parse_options instances create create
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'create'
    End

    It 'rejects "instances create detail" because detail is a reserved name'
      When run parse_options instances create detail
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'detail'
    End

    It 'no longer rejects "instances create status" -- status was deliberately excluded from RESERVED_NAMES'
      # Cross-checked against src/options.sh: GLOBAL_COMMANDS/
      # PER_INSTANCE_COMMANDS/NOUN_WORDS/EXTRA_RESERVED_WORDS none contain
      # "status" -- see phase-01-dispatch-foundation/001-rewrite-dispatch-
      # grammar.md item 1 for why. This is the other half of the drift-bug
      # regression: proving the derived set doesn't over-reserve either.
      When call parse_options instances create status
      The variable SANDBOX_NAME should eq status
      The variable CMD should eq create
    End

    It 'no longer rejects "instances create list" -- list was retired as a command word but never re-added to RESERVED_NAMES (only "ls" is reserved)'
      When call parse_options instances create list
      The variable SANDBOX_NAME should eq list
      The variable CMD should eq create
    End

    It 'still accepts a legitimate non-reserved name via instances create'
      When call parse_options instances create mybox
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq create
    End

    It 'parses the bare "detail" word directly to CMD=detail (no normalization)'
      When call parse_options detail
      The variable CMD should eq detail
      The variable SANDBOX_NAME should eq ''
    End

    It 'parses "<name> detail" directly to CMD=detail (no normalization)'
      stub_name_as_instance
      When call parse_options myname detail
      The variable CMD should eq detail
      The variable SANDBOX_NAME should eq myname
    End

    It 'defaults QUIET=0 for CMD=detail'
      QUIET=
      When call parse_options detail
      The variable CMD should eq detail
      The variable QUIET should eq 0
    End

    It 'no longer routes bare "connect" as a recognized per-instance command word (falls through as CMD, same as any other bare word after a name)'
      # "connect" was dropped entirely (not aliased) -- it isn't in
      # PER_INSTANCE_COMMANDS. parse_options() doesn't gate the word
      # immediately following a resolved sandbox name against
      # PER_INSTANCE_COMMANDS at all; it simply assigns it to CMD (mirroring
      # the existing "<name> down" passthrough pattern exercised end-to-end
      # in the "command dispatch: exec/passthrough branches" Describe block
      # below) and leaves recognizing/rejecting it to src/index.sh's
      # dispatch chain.
      stub_name_as_instance
      When call parse_options mybox connect
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq connect
    End

    It 'still produces CMD=attach for "<name> attach" (unchanged spelling)'
      stub_name_as_instance
      When call parse_options mybox attach
      The variable SANDBOX_NAME should eq mybox
      The variable CMD should eq attach
    End
  End

  Describe 'QUIET real source-time default (regression: vDYY)'
    # Every Phase-5 example above pre-clears QUIET (`QUIET=` or `QUIET=0`)
    # before calling parse_options against this spec file's own top-level
    # `Include`d state (line 6 above). That pre-clear is exactly why those
    # examples never caught vDYY: src/utils.sh's source-time `export
    # QUIET=1` set QUIET to a non-empty value before parse_options() Phase 5
    # ever ran, so Phase 5's `[ -z "${QUIET}" ]` guard silently never fired
    # and QUIET stayed 1 for every command, including `detail`. The two
    # examples below call parse_options directly, with no pre-clear at all,
    # so they see exactly the value this spec's own `Include` produced --
    # the real source-time default, not a synthetic one.
    #
    # Resolves the name as an existing instance (see stub_name_as_instance()
    # in the 'parse_options()' Describe block above, whose scope doesn't
    # reach here -- this is the same one-line stub, inlined).
    docker() {
      if [ "$1" = "ps" ]; then echo "ai-sandbox-quiettest"; fi
      return 0
    }

    It 'detail yields QUIET=0 from the real, un-pre-cleared source-time default (fails pre-fix: source-time export QUIET=1 masks Phase 5)'
      When call parse_options quiettest detail
      The variable QUIET should eq 0
    End

    It 'a non-detail verb yields QUIET=1 from the real, un-pre-cleared source-time default'
      When call parse_options quiettest stop
      The variable QUIET should eq 1
    End

    It 'QUIET_REQUESTED is empty (not requested) from the real source-time default'
      When call parse_options quiettest stop
      The variable QUIET_REQUESTED should eq ''
    End

    # Proving the caller-environment-does-not-leak-in half of vDYY (Requirement
    # 2) needs QUIET=0 present in the environment *before* the script's own
    # source-time reset runs -- which this spec file's own `Include` (line 6)
    # already ran, once, before any example body executes. Drive the real
    # built bin/ai-sandbox.sh as an actual subprocess instead (same technique
    # as the "command dispatch" Describe blocks elsewhere in this file), so
    # QUIET=0 genuinely predates the script's own source-time line. `stop`'s
    # qecho'd "stopped (container preserved)" confirmation line is the
    # observable: it only prints when QUIET is (still) 0, so its absence
    # positively proves the caller's QUIET=0 did not survive into Phase 5.
    Describe 'an exported caller QUIET does not leak into a non-detail verb, end to end'
      setup() {
        LEAKQUIET_WORK_DIR="$(mktemp -d)"
        LEAKQUIET_MOCK_BIN="${LEAKQUIET_WORK_DIR}/mockbin"
        mkdir -p "${LEAKQUIET_MOCK_BIN}"
        cat > "${LEAKQUIET_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-leakquiettest"; exit 0 ;;
  # No running (or existing) container -- is_container_running() sees this
  # as "not running" and skips the confirm_stop_running() prompt gate.
  inspect) exit 1 ;;
  compose) exit 0 ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
        chmod +x "${LEAKQUIET_MOCK_BIN}/docker"
        export PATH="${LEAKQUIET_MOCK_BIN}:${PATH}"
        export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      }
      cleanup() {
        rm -rf "${LEAKQUIET_WORK_DIR}"
      }
      Before 'setup'
      After 'cleanup'

      It 'stop stays silent (QUIET=1) even when the caller exported QUIET=0'
        export QUIET=0
        When run script "$PWD/bin/ai-sandbox.sh" leakquiettest stop
        The status should be success
        The output should eq ''
      End
    End
  End

  Describe 'parse_options() — argv passthrough boundary (phase-05 task 002)'
    # Coverage for the restructured grammar: a real passthrough boundary after
    # a forwarding verb, a universal `--` terminator, and the bounded Phase 1
    # prescan (with its three flags relocated into the post-command scan). Same
    # docker-stubbing convention as the 'parse_options()' Describe block above
    # -- any queried name resolves as an existing instance so Phase 3.5's
    # verb-gating allows every verb.
    stub_name_as_instance() {
      docker() {
        if [ "$1" = "ps" ]; then
          echo "ai-sandbox-stub"
        fi
        return 0
      }
    }

    Describe 'a forwarding verb owns every token after itself'
      It 'forwards ai-sandbox flag names after user-exec as separate, unmodified ARGS tokens'
        stub_name_as_instance
        When call parse_options mybox user-exec claude --help -q -y --json --clean --profile x --mode static stop
        The variable CMD should eq user-exec
        The variable SANDBOX_NAME should eq mybox
        The variable "ARGS[*]" should eq 'claude --help -q -y --json --clean --profile x --mode static stop'
        # Each token stayed a separate argv element (not re-joined or merged
        # with a neighbouring flag value).
        The variable "ARGS[0]" should eq 'claude'
        The variable "ARGS[1]" should eq '--help'
        The variable "ARGS[6]" should eq '--profile'
        The variable "ARGS[7]" should eq 'x'
        The variable "ARGS[10]" should eq 'stop'
        # ...and none of them was interpreted as ai-sandbox's own.
        The variable CMD should not eq help
        The variable STATUS_JSON should eq false
        The variable CLEAN_SLATE should eq false
        The variable AUTO_YES should eq false
        The variable MODE_OVERRIDE should eq ''
        The value "${#PROFILES[@]}" should eq 0
      End

      It 'forwards the same tokens after root-exec'
        stub_name_as_instance
        When call parse_options mybox root-exec claude --help --json --profile x
        The variable CMD should eq root-exec
        The variable "ARGS[*]" should eq 'claude --help --json --profile x'
        The variable STATUS_JSON should eq false
        The value "${#PROFILES[@]}" should eq 0
      End

      # task 002 proved the full flag/command-word set survives byte-for-byte
      # through user-exec (above) but only spot-checked root-exec with a
      # 4-token subset (--help --json --profile x). Requirement 1 of this
      # task names root-exec explicitly alongside user-exec and the
      # unrecognized-verb fall-through for the FULL token set (--help, -q,
      # -y, --json, --clean, --profile x, --mode static, and a command
      # word) -- close that parity gap here rather than trusting that
      # root-exec's shared code path (same is_argv_passthrough_command()
      # check) makes the smaller subset sufficient.
      It 'forwards the full ai-sandbox flag/command-word set after root-exec as separate, unmodified ARGS tokens'
        stub_name_as_instance
        When call parse_options mybox root-exec claude --help -q -y --json --clean --profile x --mode static stop
        The variable CMD should eq root-exec
        The variable SANDBOX_NAME should eq mybox
        The variable "ARGS[*]" should eq 'claude --help -q -y --json --clean --profile x --mode static stop'
        The variable "ARGS[0]" should eq 'claude'
        The variable "ARGS[1]" should eq '--help'
        The variable "ARGS[6]" should eq '--profile'
        The variable "ARGS[7]" should eq 'x'
        The variable "ARGS[10]" should eq 'stop'
        The variable CMD should not eq help
        The variable STATUS_JSON should eq false
        The variable CLEAN_SLATE should eq false
        The variable AUTO_YES should eq false
        The variable MODE_OVERRIDE should eq ''
        The value "${#PROFILES[@]}" should eq 0
      End

      It 'forwards the same tokens through the unrecognized-verb docker compose fall-through'
        stub_name_as_instance
        When call parse_options mybox logs -f --json --clean
        The variable CMD should eq logs
        The variable "ARGS[*]" should eq '-f --json --clean'
        The variable STATUS_JSON should eq false
        The variable CLEAN_SLATE should eq false
      End

      # Same parity gap as root-exec above, for the unrecognized-verb
      # fall-through: task 002 only exercised a 3-token subset (-f --json
      # --clean) here. This is the fall-through leg of
      # is_argv_passthrough_command() (case (b): word not a
      # PER_INSTANCE_COMMANDS member at all) -- a structurally distinct
      # code path from the FORWARDING_VERBS leg user-exec/root-exec use, so
      # its own full-token-set proof matters independently.
      It 'forwards the full ai-sandbox flag/command-word set through the unrecognized-verb docker compose fall-through too'
        stub_name_as_instance
        When call parse_options mybox logs claude --help -q -y --json --clean --profile x --mode static stop
        The variable CMD should eq logs
        The variable SANDBOX_NAME should eq mybox
        The variable "ARGS[*]" should eq 'claude --help -q -y --json --clean --profile x --mode static stop'
        The variable "ARGS[0]" should eq 'claude'
        The variable "ARGS[1]" should eq '--help'
        The variable "ARGS[6]" should eq '--profile'
        The variable "ARGS[7]" should eq 'x'
        The variable "ARGS[10]" should eq 'stop'
        The variable CMD should not eq help
        The variable STATUS_JSON should eq false
        The variable CLEAN_SLATE should eq false
        The variable AUTO_YES should eq false
        The variable MODE_OVERRIDE should eq ''
        The value "${#PROFILES[@]}" should eq 0
      End

      It 'preserves a payload token containing spaces byte-for-byte'
        stub_name_as_instance
        When call parse_options mybox user-exec bash -c 'echo hi there'
        The variable "ARGS[2]" should eq 'echo hi there'
        The value "${#ARGS[@]}" should eq 3
      End

      It 'leaves ARGS empty for a forwarding verb with no trailing tokens'
        stub_name_as_instance
        When call parse_options mybox user-exec
        The variable CMD should eq user-exec
        The value "${#ARGS[@]}" should eq 0
      End

      It 'opens the boundary for the name-less forwarding form too (default instance)'
        When call parse_options user-exec claude --help
        The variable CMD should eq user-exec
        The variable SANDBOX_NAME should eq ''
        The variable "ARGS[*]" should eq 'claude --help'
      End

      It 'opens the boundary when the forwarding verb is promoted from after a leading flag pair'
        stub_name_as_instance
        When call parse_options mybox --profile x user-exec claude --json
        The variable CMD should eq user-exec
        The variable "PROFILES[*]" should eq x
        The variable "ARGS[*]" should eq 'claude --json'
        The variable STATUS_JSON should eq false
      End

      It 'no longer lets --help after a forwarding verb hijack ai-sandbox help'
        stub_name_as_instance
        When call parse_options mybox user-exec claude --help
        The variable CMD should eq user-exec
        The variable SANDBOX_NAME should eq mybox
        The variable "ARGS[*]" should eq 'claude --help'
      End

      It 'does not consume --dry-run after a forwarding verb (it belongs to the inner command)'
        stub_name_as_instance
        When call parse_options mybox user-exec myprog --dry-run
        The variable "ARGS[*]" should eq 'myprog --dry-run'
      End

      # The comprehensive full-token forwarding tests above prove -q/-y
      # survive as unmangled ARGS tokens, but (mirroring the dedicated
      # --dry-run non-consumption example just above) don't separately assert
      # that AI_SANDBOX's own QUIET/AUTO_YES globals are left untouched --
      # only that AUTO_YES stays false, which a flag genuinely defaulting to
      # false could also satisfy. Pre-seed QUIET with a non-empty sentinel
      # (0) rather than leaving it empty: parse_options' own Phase 5 default
      # ("QUIET defaults to 1 for every CMD other than detail") only fires
      # when QUIET is empty, so an empty starting value can't distinguish
      # "-q was never evaluated" from "-q was silently consumed, then
      # Phase 5 defaulted it to 1 anyway" -- both would show QUIET=1 at the
      # end. A non-empty sentinel that Phase 5 leaves alone closes that gap.
      It 'does not consume -q/-y after a forwarding verb (they belong to the inner command, not ai-sandbox)'
        stub_name_as_instance
        QUIET=0
        When call parse_options mybox user-exec myprog -q -y
        The variable QUIET should eq 0
        The variable AUTO_YES should eq false
        The variable "ARGS[*]" should eq 'myprog -q -y'
      End

      It 'treats a literal -- after a forwarding verb as opaque payload, not as ai-sandbox''s terminator'
        stub_name_as_instance
        When call parse_options mybox user-exec myprog -- --flag
        The variable "ARGS[*]" should eq 'myprog -- --flag'
        The variable "ARGS[1]" should eq '--'
      End
    End

    Describe 'the -- end-of-ai-sandbox-options terminator'
      It 'terminates the Phase 1 prescan and the Phase 3 scan alike when it precedes the name'
        stub_name_as_instance
        When call parse_options -- mybox stop --profile x
        The variable SANDBOX_NAME should eq mybox
        The variable CMD should eq stop
        The value "${#PROFILES[@]}" should eq 0
        The variable "ARGS[*]" should eq '--profile x'
      End

      It 'terminates the Phase 3 scan when it follows an explicit verb'
        stub_name_as_instance
        When call parse_options mybox stop -- --profile x --clean
        The variable CMD should eq stop
        The value "${#PROFILES[@]}" should eq 0
        The variable CLEAN_SLATE should eq false
        The variable "ARGS[*]" should eq '--profile x --clean'
      End

      It 'is consumed by ai-sandbox and never reaches ARGS itself'
        stub_name_as_instance
        When call parse_options mybox stop -- --clean
        The variable "ARGS[0]" should eq '--clean'
        The value "${#ARGS[@]}" should eq 1
      End

      It 'leaves the defaulted command intact while making the rest opaque (cmd_defaulted promotion)'
        stub_name_as_instance
        When call parse_options mybox -- --clean
        The variable SANDBOX_NAME should eq mybox
        The variable CMD should eq enter
        The variable CLEAN_SLATE should eq false
        The variable "ARGS[*]" should eq '--clean'
      End

      It 'blocks command-word promotion, since promotion is part of ai-sandbox''s own scanning'
        stub_name_as_instance
        When call parse_options mybox -- start
        The variable CMD should eq enter
        The variable "ARGS[*]" should eq 'start'
      End

      It 'blocks promotion of a verb that follows already-parsed leading flags'
        stub_name_as_instance
        When call parse_options mybox --profile x -- start --clean
        The variable CMD should eq enter
        The variable "PROFILES[*]" should eq x
        The variable CLEAN_SLATE should eq false
        The variable "ARGS[*]" should eq 'start --clean'
      End

      It 'does not consume a second -- (only the first is ai-sandbox''s)'
        stub_name_as_instance
        When call parse_options mybox -- -- --clean
        The variable "ARGS[*]" should eq '-- --clean'
      End

      It 'stops the Phase 1 prescan from consuming its own flags after it'
        stub_name_as_instance
        When call parse_options mybox stop -- --dry-run -q -y
        The variable AUTO_YES should eq false
        The variable "ARGS[*]" should eq '--dry-run -q -y'
      End
    End

    Describe 'the three relocated flags still reach every non-forwarding verb'
      # --yes|-y / --quiet|-q / --help|-h were handled ONLY in the
      # (now bounded) Phase 1 prescan before this task, so they are the phase's
      # largest back-compat regression risk: every non-forwarding verb must
      # keep them in every position they work in today.
      Parameters
        start
        enter
        attach
        fix-ssh
        build
        detail
        stop
        delete
        clean
        up
      End

      It "rejects --force after the non-forwarding verb $1 with a usage error (removed flag)"
        stub_name_as_instance
        When run parse_options mybox "$1" --force
        The status should eq "${AI_SANDBOX_EXIT_USAGE}"
        The stderr should include "Error: --force has been removed"
        The stderr should include "--allow-plugin"
      End

      It "accepts --yes and -y after the non-forwarding verb $1"
        stub_name_as_instance
        When call parse_options mybox "$1" --yes
        The variable CMD should eq "$1"
        The variable AUTO_YES should eq true
      End

      It "accepts -y after the non-forwarding verb $1"
        stub_name_as_instance
        When call parse_options mybox "$1" -y
        The variable CMD should eq "$1"
        The variable AUTO_YES should eq true
      End

      It "accepts --quiet and -q after the non-forwarding verb $1"
        stub_name_as_instance
        QUIET=
        When call parse_options mybox "$1" --quiet
        The variable CMD should eq "$1"
        The variable QUIET should eq 1
      End

      # The It title above promises "-q" coverage but only ever exercised
      # "--quiet" -- the bare short form was never actually invoked across
      # this 10-verb matrix (only the single "detail" case elsewhere in this
      # file called "-q" post-verb). Close that gap explicitly, mirroring
      # the dedicated "-y" example above.
      It "accepts -q after the non-forwarding verb $1"
        stub_name_as_instance
        QUIET=
        When call parse_options mybox "$1" -q
        The variable CMD should eq "$1"
        The variable QUIET should eq 1
      End

      It "accepts -h and --help after the non-forwarding verb $1"
        stub_name_as_instance
        When call parse_options mybox "$1" --help
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End

      # Same gap as -q above: the bare "-h" short form is not exercised
      # anywhere else in this spec file (grep confirms zero other
      # invocations), even though "-h/--help" is one of the three relocated
      # flags this task's Requirement 4 names explicitly by both spellings.
      It "accepts -h after the non-forwarding verb $1"
        stub_name_as_instance
        When call parse_options mybox "$1" -h
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End
    End

    Describe 'the three relocated flags in their other surviving positions'
      It 'rejects a bare --force before the name as an unknown pre-command option (removed flag)'
        stub_name_as_instance
        AI_SANDBOX_SKIP_PLUGIN_CHECK=
        When run parse_options --force mybox stop
        The status should eq "${AI_SANDBOX_EXIT_USAGE}"
        The stderr should include "'--force' is not one of ai-sandbox's pre-command options"
      End

      It 'still honors -y and -q before the name (Phase 1 prescan)'
        stub_name_as_instance
        QUIET=
        When call parse_options -y -q mybox delete
        The variable CMD should eq delete
        The variable AUTO_YES should eq true
        The variable QUIET should eq 1
      End

      It 'still honors --help before the name'
        When call parse_options --help
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End

      # "-h" (the short spelling) is never exercised before the name
      # anywhere else in this spec file -- only "--help" is. Same case arm
      # (`--help|-h`), but Requirement 4 names both spellings explicitly.
      It 'still honors -h before the name'
        When call parse_options -h
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End

      It 'still honors -q between the name and the verb, promoting the verb as before'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox -q -y stop
        The variable CMD should eq stop
        The variable QUIET should eq 1
        The variable AUTO_YES should eq true
      End

      It 'still honors "<name> --help" as ai-sandbox help, exactly as before'
        stub_name_as_instance
        When call parse_options mybox --help
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End

      It 'still honors "<name> -h" as ai-sandbox help, exactly as before'
        stub_name_as_instance
        When call parse_options mybox -h
        The variable CMD should eq help
        The variable SANDBOX_NAME should eq ''
      End

      It 'stops scanning at --help so a value-less flag after it is never evaluated (matches the old prescan short-circuit)'
        stub_name_as_instance
        When call parse_options mybox --help --profile
        The variable CMD should eq help
      End

      It 'sets CMD to version from --version before the name (Phase 1 prescan)'
        When call parse_options --version
        The variable CMD should eq version
        The variable SANDBOX_NAME should eq ''
      End

      It "accepts --version after the non-forwarding verb stop"
        stub_name_as_instance
        When call parse_options mybox stop --version
        The variable CMD should eq version
        The variable SANDBOX_NAME should eq ''
      End

      It 'keeps --version in ARGS when it appears in a forwarding verb context'
        stub_name_as_instance
        When call parse_options mybox user-exec foo --version
        The variable CMD should eq user-exec
        The variable "ARGS[*]" should eq 'foo --version'
      End

      It '-q actually takes effect where the QUIET default would otherwise be 0 (CMD=detail)'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox detail -q
        The variable CMD should eq detail
        The variable QUIET should eq 1
      End

      It '-v sets QUIET=0 after a non-forwarding verb'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox stop -v
        The variable QUIET should eq 0
        The variable QUIET_REQUESTED should eq 0
      End

      It '--verbose sets QUIET=0 in the Phase 1 prescan'
        stub_name_as_instance
        QUIET=
        When call parse_options -v mybox stop
        The variable CMD should eq stop
        The variable QUIET should eq 0
      End

      It '-q then -v resolves to verbose (prescan)'
        stub_name_as_instance
        QUIET=
        When call parse_options -q -v mybox stop
        The variable QUIET should eq 0
        The variable QUIET_REQUESTED should eq 0
      End

      It '-v then -q resolves to quiet (prescan)'
        stub_name_as_instance
        QUIET=
        When call parse_options -v -q mybox stop
        The variable QUIET should eq 1
        The variable QUIET_REQUESTED should eq 1
      End

      It '-q then -v resolves to verbose (after the verb)'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox stop -q --verbose
        The variable QUIET should eq 0
      End

      It '-v then -q resolves to quiet (after the verb)'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox stop --verbose -q
        The variable QUIET should eq 1
        The variable QUIET_REQUESTED should eq 1
      End

      It 'keeps -v in ARGS when it appears in a forwarding verb context'
        stub_name_as_instance
        When call parse_options mybox user-exec foo -v
        The variable CMD should eq user-exec
        The variable "ARGS[*]" should eq 'foo -v'
      End

      It 'leaves QUIET at the detail default of 0 without -q (contrast case)'
        stub_name_as_instance
        QUIET=
        When call parse_options mybox detail
        The variable CMD should eq detail
        The variable QUIET should eq 0
      End
    End

    Describe 'the bounded Phase 1 prescan'
      It 'does not scan past the first positional token for its own flags'
        stub_name_as_instance
        When call parse_options mybox user-exec --dry-run --help -q -y
        The variable CMD should eq user-exec
        The variable AUTO_YES should eq false
        The variable "ARGS[*]" should eq '--dry-run --help -q -y'
      End

      It 'fails loudly, naming the pre-command option boundary, when an unrecognized flag sits in the first operand slot'
        When run parse_options --json mybox detail
        The status should be failure
        The stderr should include "pre-command option"
        The stderr should include "--json"
      End

      It 'names the same boundary for a value-taking flag placed before the name'
        When run parse_options --profile x mybox start
        The status should be failure
        The stderr should include "pre-command option"
        The stderr should include "--profile"
      End

      It 'reports a plain invalid-name error (not the boundary error) for a leading-dash operand after --'
        When run parse_options -- --json mybox
        The status should be failure
        The stderr should include 'invalid'
        The stderr should not include 'pre-command option'
      End

      It 'still accepts a prescan flag written before the noun word'
        When call parse_options -y instances ls
        The variable CMD should eq instances-ls
        The variable AUTO_YES should eq true
      End

      It 'still accepts a prescan flag written after the created name'
        When call parse_options instances create mybox -y
        The variable CMD should eq create
        The variable SANDBOX_NAME should eq mybox
        The variable AUTO_YES should eq true
      End

      # --force was removed outright (no alias, no warning). Before the name
      # or the noun word it is an unknown pre-command option and fails like
      # any other; after the command word or the created name the exact token
      # --force is rejected with a usage error and the removal message.
      # Tokens after a forwarding verb (user-exec, logs) or after `--` stay
      # opaque and are never matched against the --force arm (see the passthrough
      # boundary check at the top of the Phase 3 loop).
      It 'rejects a bare --force before the noun word as an unknown option'
        AI_SANDBOX_SKIP_PLUGIN_CHECK=
        When run parse_options --force instances ls
        The status should eq "${AI_SANDBOX_EXIT_USAGE}"
        The stderr should include "'--force' is not one of ai-sandbox's pre-command options"
      End

      It 'rejects a bare --force after the created name with a usage error (removed flag)'
        When run parse_options instances create mybox --force
        The status should eq "${AI_SANDBOX_EXIT_USAGE}"
        The stderr should include "Error: --force has been removed"
        The stderr should include "--allow-plugin"
      End

      It 'allows -f after a forwarding verb (logs; stays opaque post-passthrough-boundary)'
        stub_name_as_instance
        When call parse_options mybox logs -f
        The variable CMD should eq logs
        The variable "ARGS[*]" should eq '-f'
        The status should be success
      End

      It 'allows --force after a forwarding verb (logs; stays opaque post-passthrough-boundary)'
        stub_name_as_instance
        When call parse_options mybox logs --force
        The variable CMD should eq logs
        The variable "ARGS[*]" should eq '--force'
        The status should be success
      End

      It 'allows --force after a forwarding verb (user-exec; stays opaque post-passthrough-boundary)'
        stub_name_as_instance
        When call parse_options mybox user-exec cmd --force
        The variable CMD should eq user-exec
        The variable "ARGS[*]" should eq 'cmd --force'
        The status should be success
      End

      It 'allows --force after the -- boundary marker (stays opaque post-boundary)'
        stub_name_as_instance
        When call parse_options mybox start -- --force
        The variable CMD should eq start
        The variable "ARGS[*]" should eq '--force'
        The status should be success
      End

      It 'no longer accepts a prescan flag interleaved into the noun grammar, and says so loudly (deliberate narrowing; see src/options.sh header)'
        # The bounded prescan stops at `instances`, and the noun grammar has
        # no command-word promotion to recover a displaced sub-verb the way
        # the per-instance shape does. Every other flag already behaved this
        # way here; these three were the only exception. Loud failure, not
        # silent swallowing, is the phase's stated preference.
        When run parse_options instances -y ls
        The status should be failure
        The stderr should include 'not a recognized command'
      End
    End
  End

  Describe 'exit-code contract (audit finding M13)'
    It 'defines the documented AI_SANDBOX_EXIT_* constants'
      The variable AI_SANDBOX_EXIT_FAILURE should eq 1
      The variable AI_SANDBOX_EXIT_USAGE should eq 2
      The variable AI_SANDBOX_EXIT_PRECONDITION should eq 3
      The variable AI_SANDBOX_EXIT_NOT_RUNNING should eq 4
      The variable AI_SANDBOX_EXIT_NOT_READY should eq 5
    End

    It 'exits AI_SANDBOX_EXIT_USAGE (2) on an unrecognized instances sub-verb, message unchanged'
      When run parse_options instances bogus
      The status should eq 2
      The stderr should include "'instances bogus' is not a recognized command"
    End

    It 'exits AI_SANDBOX_EXIT_USAGE (2) on a name that is not a known instance or profile, message unchanged'
      docker() { return 0; }
      profile_exists() { return 1; }
      When run parse_options ghostname detail
      The status should eq 2
      The stderr should include 'is not a known instance or profile'
    End

    It 'exits AI_SANDBOX_EXIT_USAGE (2) on a removed flag (--docker), message unchanged'
      When run parse_options instances create mybox --docker
      The status should eq 2
      The stderr should include '--profile docker'
    End

    It 'exits AI_SANDBOX_EXIT_USAGE (2) on an unknown pre-command flag'
      When run parse_options --bogus
      The status should eq 2
      The stderr should include "is not one of ai-sandbox's pre-command options"
    End

    It 'exits AI_SANDBOX_EXIT_NOT_READY (5) from fix_ssh() when the readiness wait fails'
      SANDBOX_NAME="test"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-test"
      SSH_AUTH_SOCK="/tmp/agent.sock"
      QUIET=1
      ssh_preflight() { return 0; }
      reset_firewall_handshake() { :; }
      docker() { return 0; }
      wait_for_container_ready() { return 1; }
      When call fix_ssh
      The status should eq 5
    End
  End

  Describe 'parse_options() — instances noun'
    # "instances ls" -> CMD=instances-ls (with empty SANDBOX_NAME) is already
    # covered by the 'routes "instances ls" to CMD=instances-ls...' It block
    # in the 'parse_options()' Describe block above (added by phase-04 task
    # 001). This block adds the previously-uncovered combined-flags
    # "instances create" shape per this task's Requirement 1 -- mirrors the
    # individual --profile/--mode flag-parsing tests above, but asserts both
    # flags threaded through together in a single end-to-end invocation.
    It 'parses "instances create <name> --profile <p> --mode <m>" end-to-end'
      When call parse_options instances create foo --profile base --mode static
      The variable CMD should eq create
      The variable SANDBOX_NAME should eq foo
      The variable "PROFILES[*]" should eq base
      The variable MODE_OVERRIDE should eq static
    End
  End

  Describe 'parse_options() — profiles noun'
    # profiles ls / profiles create <name> end-to-end parse behavior --
    # phase-01-dispatch-foundation/001 established the CMD-namespacing
    # pattern ("instances-ls"); phase-02-profiles-resource/001 applied the
    # same pattern to profiles ("profiles-ls"/"profiles-create") since bare
    # CMD="ls"/"create" are already contractually tied to
    # do_list()/do_create(). Profile deletion ("<name> delete") is NOT a
    # noun-level verb (see plan/notes/profiles-delete-ambiguity.md) -- it's
    # covered by the 'parse_options() — per-name verb-gating' Describe block
    # below instead.
    It 'routes "profiles ls" to CMD=profiles-ls with empty SANDBOX_NAME (profiles-only listing)'
      When call parse_options profiles ls
      The variable CMD should eq profiles-ls
      The variable SANDBOX_NAME should eq ''
    End

    It 'parses "profiles create <name> --mode <m>" end-to-end'
      When call parse_options profiles create bar --mode mirror
      The variable CMD should eq profiles-create
      The variable SANDBOX_NAME should eq bar
      The variable MODE_OVERRIDE should eq mirror
    End
  End

  Describe 'compute_reserved_names() — structural derivation'
    # Requirement 3 (drift-can't-happen-again guarantee): prove RESERVED_NAMES
    # is *derived from* the live command tables via compute_reserved_names()
    # at parse time, not a hand-maintained literal that happens to match
    # today's tables -- see plan/notes/current-dispatch-audit.md's "Confirmed
    # table contents" section for the original drift bug this replaces. The
    # 'rejects "instances create <word>"...' tests in the 'parse_options()'
    # Describe block above already re-assert today's known reserved words;
    # this block instead exercises the derivation mechanism itself.
    It 'echoes the union of its four input tables verbatim'
      When call compute_reserved_names 'a b' 'c d' 'e' 'f g'
      The output should eq 'a b c d e f g'
    End

    It 'parse_options() consumes whatever compute_reserved_names() returns -- injecting a synthetic word makes it reserved automatically, with no other change'
      # Overriding compute_reserved_names() itself (rather than adding
      # another known-word assertion) proves parse_options() actually calls
      # through the derivation function at parse time instead of inlining a
      # snapshot of its result -- i.e. a future addition to any underlying
      # table is automatically reserved without a second, hand-maintained edit.
      compute_reserved_names() { echo "$1 $2 $3 $4 totallynotreal"; }
      When run parse_options instances create totallynotreal
      The status should be failure
      The stderr should include 'reserved name'
      The stderr should include 'totallynotreal'
    End
  End

  Describe 'parse_options() — per-name verb-gating (resolve_name_kind())'
    # Mirrors the 'parse_options()' Describe block's stub_name_as_instance()
    # docker-mocking convention for the other two resolve_name_kind()
    # outcomes. profile_exists() is pure bash (no docker involved), so it's
    # overridden directly here per this file's convention for pure-bash
    # helpers (see the header comment on this file re: function mocking).
    stub_name_as_profile() {
      docker() { return 0; }
      profile_exists() { return 0; }
    }
    stub_name_as_unknown() {
      docker() { return 0; }
      profile_exists() { return 1; }
    }

    It 'allows CMD=detail for a name that resolves to a profile'
      stub_name_as_profile
      When call parse_options myprofile detail
      The variable CMD should eq detail
      The variable SANDBOX_NAME should eq myprofile
      The variable SANDBOX_NAME_KIND should eq profile
    End

    It 'allows CMD=delete for a name that resolves to a profile (the sole profile-deletion spelling; see plan/notes/profiles-delete-ambiguity.md)'
      stub_name_as_profile
      When call parse_options myprofile delete
      The variable CMD should eq delete
      The variable SANDBOX_NAME_KIND should eq profile
    End

    It 'rejects an instance-only verb (enter) against a name that resolves to a profile, with a distinct "is a profile, not an instance" error'
      stub_name_as_profile
      When run parse_options myprofile enter
      The status should be failure
      The stderr should include "is a profile, not an instance"
      The stderr should include 'myprofile'
    End

    It 'rejects a bare name (default CMD=enter) that resolves to a profile, since "enter" is not a profile-appropriate verb'
      stub_name_as_profile
      When run parse_options myprofile
      The status should be failure
      The stderr should include "is a profile, not an instance"
    End

    It 'rejects any verb against a name that resolves to neither an instance nor a profile ("unknown"), with a distinct error'
      stub_name_as_unknown
      When run parse_options ghostname detail
      The status should be failure
      The stderr should include 'is not a known instance or profile'
      The stderr should not include 'is a profile, not an instance'
      The stderr should not include 'reserved name'
    End

    It 'rejects a bare unresolvable name with no verb ("unknown"), same distinct error'
      stub_name_as_unknown
      When run parse_options ghostname
      The status should be failure
      The stderr should include 'is not a known instance or profile'
    End

    # Docker unreachable: instance_exists() returns 2 (docker ps failed).
    stub_docker_down_profile() {
      docker() { return 1; }
      profile_exists() { return 0; }
    }
    stub_docker_down_not_profile() {
      docker() { return 1; }
      profile_exists() { return 1; }
    }

    It 'resolves a profile name to profile with Docker unreachable, allowing detail'
      stub_docker_down_profile
      When call parse_options myprofile detail
      The variable SANDBOX_NAME_KIND should eq profile
      The variable CMD should eq detail
    End

    It 'falls back to instance with Docker unreachable when the name is not a profile'
      stub_docker_down_not_profile
      When run parse_options someinstance detail
      The status should be success
      The stderr should not include 'is not a known instance or profile'
    End

    It 'sets SANDBOX_NAME_KIND=instance with Docker unreachable when the name is not a profile'
      stub_docker_down_not_profile
      When call parse_options someinstance detail
      The variable SANDBOX_NAME_KIND should eq instance
      The variable CMD should eq detail
    End

    It 'resolve_name_kind echoes profile with Docker unreachable and a matching profile'
      stub_docker_down_profile
      When call resolve_name_kind myprofile
      The output should eq profile
    End

    It 'resolve_name_kind echoes instance with Docker unreachable and no matching profile'
      stub_docker_down_not_profile
      When call resolve_name_kind someinstance
      The output should eq instance
    End
  End

  Describe 'do_status() — Configuration: display (ai.sandbox.config label decode)'
    # Helper: base64-encode a config-input JSON payload exactly as
    # src/index.sh's assembly block does, mirroring the restore_saved_config()
    # tests' mocking style for the same label.
    encode_config() {
      printf '%s' "$1" | base64 | tr -d '\n'
    }

    setup() {
      SANDBOX_NAME="test"
      STATUS_JSON=false
      STATUS_TEST_CHECK=false
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1
    }
    Before 'setup'

    It 'renders a Configuration: section as decoded YAML when the label is present (human output)'
      # Shadow `yq` with a deterministic stand-in for the kislyuk/yq `-y .`
      # invocation so this test doesn't depend on whichever `yq` (if any --
      # kislyuk vs. mikefarah are incompatible) happens to be on the
      # test-runner's PATH; it exercises the YAML-rendering branch of
      # _render_config_section() rather than the real binary.
      yq() {
        echo "version: 1"
        echo "mode: static"
        echo 'profiles:'
        echo '- base'
      }
      config_b64="$(encode_config '{"version":1,"mode":"static","profiles":["base"]}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Configuration:'
      The output should include 'mode: static'
    End

    It 'omits the Configuration: section entirely when the label is absent (human output)'
      docker() {
        if [ "$1" = "inspect" ]; then
          # ai.sandbox.config label absent -- docker inspect prints an empty line.
          if [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should not include 'Configuration:'
    End

    It 'still renders Configuration: for a stopped container with a persisted label (docker inspect works on stopped containers)'
      # Shadow `yq` deterministically (see the analogous comment above) so
      # this test doesn't depend on the test-runner's PATH having a
      # kislyuk/yq-compatible `yq` installed.
      yq() {
        echo "version: 1"
        echo "mode: mirror"
      }
      config_b64="$(encode_config '{"version":1,"mode":"mirror"}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "exited"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Container: stopped'
      The output should include 'Configuration:'
      The output should include 'mode: mirror'
    End

    It 'includes a config key with the decoded object in --json output when the label is present'
      STATUS_JSON=true
      config_b64="$(encode_config '{"version":1,"mode":"static"}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include '"config"'
      The output should include '"mode": "static"'
    End

    It 'includes config: null in --json output when the label is absent'
      STATUS_JSON=true
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include '"config": null'
    End

    It 'falls back to pretty-printed JSON via jq when yq is unavailable or the wrong variant (human output)'
      # Shadow the `yq` command with a function that fails, simulating both
      # "not on PATH" and "wrong variant" (mikefarah/yq would similarly fail
      # or misbehave on the kislyuk-specific `-y .` invocation). `command -v`
      # resolves shell functions too, so this exercises the same
      # `command -v yq` gate the implementation uses.
      yq() { return 1; }
      config_b64="$(encode_config '{"version":1,"mode":"static"}')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${config_b64}"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Configuration:'
      The output should include '"mode": "static"'
    End

    It 'omits the Configuration: section for an oversized ai.sandbox.config label rather than erroring (followup qVbA)'
      oversized_b64="$(head -c 20000 /dev/zero | tr '\0' 'A')"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.config"* ]]; then
            echo "${oversized_b64}"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The status should be success
      The output should not include 'Configuration:'
    End
  End

  Describe 'do_status() — Mounts: display (ai.sandbox.mounts label decode, phase-07/004)'
    setup() {
      SANDBOX_NAME="test"
      STATUS_JSON=false
      STATUS_TEST_CHECK=false
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1
    }
    Before 'setup'

    It 'renders a Mounts: section listing each declared entry (human output)'
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.mounts"* ]]; then
            echo "/host/src:/container/dst:rw|/host/ro-src:/container/ro-dst:ro"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Mounts:'
      The output should include '/host/src -> /container/dst (rw)'
      The output should include '/host/ro-src -> /container/ro-dst (ro)'
    End

    It 'omits the Mounts: section entirely when the label is absent or empty (human output)'
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should not include 'Mounts:'
    End

    It 'includes a "mounts" array of {src, dst, read_only} objects in --json output when the label is present'
      STATUS_JSON=true
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.mounts"* ]]; then
            echo "/host/src:/container/dst:rw|/host/ro-src:/container/ro-dst:ro"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include '"src": "/host/src"'
      The output should include '"dst": "/container/dst"'
      The output should include '"read_only": false'
      The output should include '"src": "/host/ro-src"'
      The output should include '"read_only": true'
    End

    It 'includes an empty "mounts" array in --json output when the label is absent'
      STATUS_JSON=true
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include '"mounts": []'
    End
  End

  Describe 'do_status() — Mounts: / Dropped mounts: display (persisted mounts-state.json, followup fism)'
    # Distinct from the label-decode Describe above: this exercises the
    # *primary* mechanism -- the per-instance mounts-state.json
    # _vo_write_mounts_state() (src/volume-override.sh) persists at
    # container-create time -- which the label-decode block's four examples
    # never touch (their filesystem has no such file, so those examples
    # continue to exercise the fallback branch below, unaffected by this
    # feature).
    setup() {
      SANDBOX_NAME="test"
      STATUS_JSON=false
      STATUS_TEST_CHECK=false
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      MSTATE_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${MSTATE_WORK_DIR}/cache"
      MSTATE_DIR="${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}"
      mkdir -p "${MSTATE_DIR}"
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          elif [[ "$*" == *"ai.sandbox.mounts"* ]]; then
            echo ""
          fi
          return 0
        fi
        return 0
      }
    }
    cleanup() {
      rm -rf "${MSTATE_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'renders the effective set as "Mounts:" annotated with source, and drops as "Dropped mounts:" with reason and winner (human output)'
      cat > "${MSTATE_DIR}/mounts-state.json" <<'EOF'
{
  "effective": [
    {"src": "/host/winner", "dst": "/opt/shared", "read_only": false, "source": "volume-maps"}
  ],
  "dropped": [
    {"src": "/host/loser", "dst": "/opt/shared", "read_only": true, "source": "marketplace", "profile": null, "reason": "destination-collision", "winner": {"source": "volume-maps", "src": "/host/winner", "profile": null}},
    {"src": "/x", "dst": "/opt/y", "read_only": false, "source": "profile-mounts", "profile": "p1", "reason": "optional-src-missing", "winner": null}
  ]
}
EOF
      When call do_status
      The output should include 'Mounts:'
      The output should include '/host/winner -> /opt/shared (rw) [volume-maps]'
      The output should include 'Dropped mounts:'
      The output should include '/host/loser -> /opt/shared (ro) [marketplace]: destination-collision'
      The output should include "kept volume-maps '/host/winner'"
      The output should include '/x -> /opt/y (rw) [profile-mounts]: optional-src-missing'
      The output should not include 'unavailable for this container'
    End

    It 'omits both sections when the persisted effective and dropped sets are both empty (human output)'
      printf '{"effective":[],"dropped":[]}' > "${MSTATE_DIR}/mounts-state.json"
      When call do_status
      The output should not include 'Mounts:'
      The output should not include 'Dropped mounts:'
    End

    It 'omits "Dropped mounts:" but still renders "Mounts:" when only the dropped set is empty (human output)'
      printf '{"effective":[{"src":"/a","dst":"/b","read_only":false,"source":"dot-dir"}],"dropped":[]}' \
        > "${MSTATE_DIR}/mounts-state.json"
      When call do_status
      The output should include 'Mounts:'
      The output should include '/a -> /b (rw) [dot-dir]'
      The output should not include 'Dropped mounts:'
    End

    It 'carries the effective and dropped sets through to --json output as "mounts"/"dropped_mounts"'
      STATUS_JSON=true
      cat > "${MSTATE_DIR}/mounts-state.json" <<'EOF'
{
  "effective": [
    {"src": "/host/winner", "dst": "/opt/shared", "read_only": false, "source": "volume-maps"}
  ],
  "dropped": [
    {"src": "/host/loser", "dst": "/opt/shared", "read_only": true, "source": "marketplace", "profile": null, "reason": "destination-collision", "winner": {"source": "volume-maps", "src": "/host/winner", "profile": null}}
  ]
}
EOF
      When call do_status
      The output should include '"src": "/host/winner"'
      The output should include '"source": "volume-maps"'
      The output should include '"dropped_mounts"'
      The output should include '"reason": "destination-collision"'
      The output should include '"winner"'
    End

    It 'falls back to the declared-label listing with an unavailable-details note when no mounts-state.json exists for this container (human output, pre-existing-container compatibility)'
      docker() {
        if [ "$1" = "inspect" ]; then
          if [[ "$*" == *"ai.sandbox.mounts"* ]]; then
            echo "/host/src:/container/dst:rw"
          elif [[ "$*" == *"State.Status"* ]]; then
            echo "running"
          fi
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Mounts:'
      The output should include 'unavailable for this container'
      The output should include '/host/src -> /container/dst (rw)'
      The output should not include 'Dropped mounts:'
    End
  End

  Describe 'do_status() — host-access resolution-failure marker (phase-01/004)'
    # Helper: the marker content docker/init-firewall.sh's host-access `else`
    # branch writes (timestamp + reason), mirroring the real script's format.
    marker_content() {
      echo "2026-07-18T00:00:00Z host-access: host.docker.internal did not resolve to an IPv4 address; host-access allow-list not applied"
    }

    setup() {
      SANDBOX_NAME="test"
      STATUS_JSON=false
      STATUS_TEST_CHECK=false
      AI_SANDBOX_SKIP_PLUGIN_CHECK=1
    }
    Before 'setup'

    It 'omits the Warnings: section (human output) when there is no marker'
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "running"
          return 0
        elif [ "$1" = "exec" ]; then
          # `cat` on a missing marker file fails -- mirrors the real
          # docker-exec-into-container behavior when host-access-unresolved
          # is absent (resolution succeeded, or host-access is inactive).
          return 1
        fi
        return 0
      }
      When call do_status
      The output should not include 'Warnings:'
      The output should not include 'host-access'
    End

    It 'renders a labeled Warnings: line (human output) when the marker is present'
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "running"
          return 0
        elif [ "$1" = "exec" ]; then
          marker_content
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Warnings:'
      The output should include 'host-access: host.docker.internal did not resolve to an IPv4 address; no host ports allow-listed'
    End

    It 'reads the marker as root ("docker exec -u root"): the marker directory is chmod 700 root-owned but the container default exec user is non-root'
      # _status_gather_host_access() is invoked via command substitution
      # ($(...)), which runs it (and the mocked docker() it calls) in a
      # subshell -- a plain variable assignment inside docker() below would
      # not be visible after `When call do_status` returns, so capture the
      # invocation args to a file instead (subshell-safe), matching this
      # spec file's own "The contents of file" pattern used elsewhere (see
      # generate_volume_override() tests below).
      exec_args_file="$(mktemp)"
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "running"
          return 0
        elif [ "$1" = "exec" ]; then
          echo "$*" > "${exec_args_file}"
          marker_content
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include 'Warnings:'
      The contents of file "${exec_args_file}" should include '-u root'
    End

    It 'does not read the marker (no docker exec) when the container is not running'
      docker_exec_called=false
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "exited"
          return 0
        elif [ "$1" = "exec" ]; then
          # shellcheck disable=SC2317 # only reachable if the implementation regresses
          docker_exec_called=true
          # shellcheck disable=SC2317 # only reachable if the implementation regresses
          marker_content
          # shellcheck disable=SC2317 # only reachable if the implementation regresses
          return 0
        fi
        return 0
      }
      When call do_status
      The variable docker_exec_called should eq false
      The output should not include 'Warnings:'
    End

    It 'includes host_access.resolved: true in --json output when there is no marker'
      STATUS_JSON=true
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "running"
          return 0
        elif [ "$1" = "exec" ]; then
          return 1
        fi
        return 0
      }
      When call do_status
      The output should include '"resolved": true'
    End

    It 'includes host_access.resolved: false and a reason in --json output when the marker is present'
      STATUS_JSON=true
      docker() {
        if [ "$1" = "inspect" ]; then
          [[ "$*" == *"State.Status"* ]] && echo "running"
          return 0
        elif [ "$1" = "exec" ]; then
          marker_content
          return 0
        fi
        return 0
      }
      When call do_status
      The output should include '"resolved": false'
      The output should include '"reason"'
    End
  End

  Describe 'home_differs_from_canonical_system_home()'
    # dscl/id are invoked by absolute path (/usr/bin/dscl, /usr/bin/id --
    # phase-01/005, review finding security-002) so a test-defined
    # dscl()/id() shell function can no longer intercept them: bash never
    # performs function-name lookup for a command word that contains a
    # slash. These cases therefore exercise the real system dscl/id (always
    # present at those absolute paths on macOS, this project's target
    # platform) against the real current-user canonical home, rather than
    # mocking dscl/id output.
    real_canonical_home() {
      /usr/bin/dscl . -read "/Users/$(/usr/bin/id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}'
    }

    setup() {
      TMPDIR_HDFCSH="$(mktemp -d)"
    }
    cleanup() {
      rm -rf "${TMPDIR_HDFCSH}"
    }
    Before 'setup'
    After 'cleanup'

    It 'returns failure (same home) when HOME matches the real canonical home'
      uname() { printf 'Darwin\n'; }
      HOME="$(real_canonical_home)"
      When call home_differs_from_canonical_system_home
      The status should be failure
    End

    It 'returns success (differs) when HOME does not match the real canonical home'
      uname() { printf 'Darwin\n'; }
      HOME="${TMPDIR_HDFCSH}"
      When call home_differs_from_canonical_system_home
      The status should be success
    End

    It 'returns failure (not different) when HOME is a trailing-slash alias of the real canonical home (security-001 regression)'
      uname() { printf 'Darwin\n'; }
      HOME="$(real_canonical_home)/"
      When call home_differs_from_canonical_system_home
      The status should be failure
    End

    It 'returns failure (not different) when HOME is a symlinked alias of the real canonical home (security-001 regression)'
      uname() { printf 'Darwin\n'; }
      ln -s "$(real_canonical_home)" "${TMPDIR_HDFCSH}/home-alias"
      HOME="${TMPDIR_HDFCSH}/home-alias"
      When call home_differs_from_canonical_system_home
      The status should be failure
    End

    It 'fails soft (warning, failure status) on a non-macOS host, since dscl-based detection is macOS-only'
      uname() { printf 'Linux\n'; }
      HOME="${TMPDIR_HDFCSH}"
      When call home_differs_from_canonical_system_home
      The status should be failure
      The stderr should include 'macOS-only'
    End

    It 'uses the "test-check" warning label by default'
      uname() { printf 'Linux\n'; }
      HOME="${TMPDIR_HDFCSH}"
      When call home_differs_from_canonical_system_home
      The status should be failure
      The stderr should include 'Warning: test-check: '
    End

    It 'uses a caller-supplied warning label instead of "test-check" (still fails closed)'
      uname() { printf 'Linux\n'; }
      HOME="${TMPDIR_HDFCSH}"
      When call home_differs_from_canonical_system_home plugin-preflight
      The status should be failure
      The stderr should include 'Warning: plugin-preflight: '
      The stderr should not include 'test-check'
    End

    It 'fails soft (warning, failure status) when HOME cannot be canonicalized (nonexistent directory)'
      uname() { printf 'Darwin\n'; }
      HOME="${TMPDIR_HDFCSH}/does-not-exist"
      When call home_differs_from_canonical_system_home
      The status should be failure
      The stderr should include "could not resolve \$HOME"
    End
  End

  Describe 'do_status() — STATUS_TEST_CHECK mount-aware skip (phase-01/003)'
    # Stub out the container/image/config/host-access gather calls with a
    # no-op docker() so these tests exercise only the STATUS_TEST_CHECK
    # branch's own logic (already-covered gather behavior is exercised by
    # the Describe blocks above).
    setup() {
      SANDBOX_NAME="test"
      STATUS_JSON=false
      STATUS_TEST_CHECK=true
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK
      docker() { return 0; }
    }
    Before 'setup'

    # Simulates the refusal condition (a denylisted item plus a live host
    # `claude` process) by stubbing the classifier and gather_plugin_conflicts()
    # directly; plugin_safety_would_refuse() itself is left real.
    conflict_present() {
      classify_loaded_ai_extensions() { printf 'claude-mem\tdenied\t-\t-\tuser\n'; }
      gather_plugin_conflicts() {
        _PLUGIN_CONFLICTS_CLAUDE="1234 claude"
        _PLUGIN_CONFLICTS_WORKERS=""
      }
    }

    It 'still fails (exit 1) on a real conflict when HOME matches the canonical home -- the real-hazard path is unchanged'
      conflict_present
      home_differs_from_canonical_system_home() { return 1; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be failure
    End

    It 'skips the host-process check and succeeds when HOME demonstrably differs and EFFECTIVE_MODE is mirror'
      conflict_present
      home_differs_from_canonical_system_home() { return 0; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be success
    End

    It 'does not skip when HOME differs but EFFECTIVE_MODE is not mirror (e.g. static) -- the same conflict still fails the check'
      # static mode never mounts host identity state, so it has no host-mount
      # collision risk to begin with -- but the mount-aware skip added here
      # is deliberately gated on EFFECTIVE_MODE == mirror only (symmetry with
      # check_plugin_safety()'s own start/enter/up call site, which
      # is likewise mirror-only), so this case falls through to the existing,
      # unconditional check rather than taking a second, broader skip path.
      conflict_present
      home_differs_from_canonical_system_home() { return 0; }
      EFFECTIVE_MODE=static
      When call do_status
      The status should be failure
    End

    It 'exits 0 for a live host claude when no denied item is loaded (unknown items never refuse)'
      classify_loaded_ai_extensions() { printf 'stateful\tunknown\thooks\t-\tuser\n'; }
      gather_plugin_conflicts() { _PLUGIN_CONFLICTS_CLAUDE="1234 claude"; _PLUGIN_CONFLICTS_WORKERS=""; }
      home_differs_from_canonical_system_home() { return 1; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be success
      The output should eq ''
    End

    It 'exits 0 for a denied item with no live writer'
      classify_loaded_ai_extensions() { printf 'claude-mem\tdenied\t-\t-\tuser\n'; }
      gather_plugin_conflicts() { _PLUGIN_CONFLICTS_CLAUDE=""; _PLUGIN_CONFLICTS_WORKERS=""; }
      home_differs_from_canonical_system_home() { return 1; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be success
    End

    It 'exits 1 for a denied item with a matching worker only'
      classify_loaded_ai_extensions() { printf 'claude-mem\tdenied\t-\t-\tuser\n'; }
      gather_plugin_conflicts() { _PLUGIN_CONFLICTS_CLAUDE=""; _PLUGIN_CONFLICTS_WORKERS="5555 /opt/claude-mem/claude-mem"; }
      home_differs_from_canonical_system_home() { return 1; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be failure
    End

    It 'exits 0 under AI_SANDBOX_SKIP_PLUGIN_CHECK=1 even with a denied item and a live writer'
      conflict_present
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      home_differs_from_canonical_system_home() { return 1; }
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be success
    End

    It 'falls back to the existing unconditional check on a non-macOS host, even though HOME differs (exercises the real helper, not a stub)'
      conflict_present
      uname() { printf 'Linux\n'; }
      HOME=/tmp/ai-sandbox-test-home
      EFFECTIVE_MODE=mirror
      When call do_status
      The status should be failure
      The stderr should include 'macOS-only'
    End
  End

  Describe 'generate_volume_override() clean-slate mode' unit
    setup() {
      export TMPDIR_VO="$(mktemp -d)"
      export HOME="${TMPDIR_VO}"
      export OUT="${TMPDIR_VO}/compose-override.yaml"
      unset AI_SANDBOX_MARKETPLACES
      unset AI_SANDBOX_CLEAN_SLATE
    }
    cleanup() {
      rm -rf "${TMPDIR_VO}"
    }
    Before 'setup'
    After 'cleanup'

    It 'skips plugin dir mounts when AI_SANDBOX_CLEAN_SLATE=true'
      mkdir -p "${HOME}/.myplugin"
      mkdir -p "${HOME}/.claude/plugins"
      printf '{"plugins":{"myplugin@test":{}}}' \
        > "${HOME}/.claude/plugins/installed_plugins.json"
      export AI_SANDBOX_CLEAN_SLATE=true
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should not include '.myplugin'
      The status should be success
    End

    It 'still mounts file:// marketplace paths when AI_SANDBOX_CLEAN_SLATE=true'
      export AI_SANDBOX_CLEAN_SLATE=true
      export AI_SANDBOX_MARKETPLACES="file:///srv/marketplace"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include '/srv/marketplace:/srv/marketplace:ro'
      The status should be success
    End

    It 'mounts plugin dirs when AI_SANDBOX_CLEAN_SLATE is false (default behavior)'
      mkdir -p "${HOME}/.myplugin"
      mkdir -p "${HOME}/.claude/plugins"
      printf '{"plugins":{"myplugin@test":{}}}' \
        > "${HOME}/.claude/plugins/installed_plugins.json"
      export AI_SANDBOX_CLEAN_SLATE=false
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include '.myplugin'
      The status should be success
    End

    It 'produces empty volumes list when clean and no marketplaces'
      export AI_SANDBOX_CLEAN_SLATE=true
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include 'volumes: []'
      The status should be success
    End
  End

  Describe 'generate_volume_override() file:// marketplace mounts' unit
    setup() {
      export TMPDIR_MP="$(mktemp -d)"
      export HOME="${TMPDIR_MP}"
      export OUT="${TMPDIR_MP}/compose-override.yaml"
      unset AI_SANDBOX_CLEAN_SLATE
    }
    cleanup() {
      rm -rf "${TMPDIR_MP}"
    }
    Before 'setup'
    After 'cleanup'

    It 'adds a read-only bind mount for a file:// marketplace entry'
      export AI_SANDBOX_MARKETPLACES="file:///srv/my-marketplace"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include '/srv/my-marketplace:/srv/my-marketplace:ro'
      The status should be success
    End

    It 'does not add a mount for https:// marketplace entries'
      export AI_SANDBOX_MARKETPLACES="https://registry.example.com"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should not include 'registry.example.com'
      The status should be success
    End

    It 'handles multiple entries when pipe-separated'
      export AI_SANDBOX_MARKETPLACES="file:///srv/mp1|https://remote.example.com|file:///srv/mp2"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include '/srv/mp1:/srv/mp1:ro'
      The contents of file "${OUT}" should include '/srv/mp2:/srv/mp2:ro'
      The contents of file "${OUT}" should not include 'remote.example.com'
      The status should be success
    End

    It 'mounts the parent directory when marketplace path is a .json file at the project root'
      mkdir -p "${HOME}/project"
      touch "${HOME}/project/marketplace.json"
      export AI_SANDBOX_MARKETPLACES="file://${HOME}/project/marketplace.json"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "${HOME}/project:${HOME}/project:ro"
      The contents of file "${OUT}" should not include 'marketplace.json'
      The status should be success
    End

    It 'mounts the project root when marketplace.json is inside .claude-plugin/'
      mkdir -p "${HOME}/project/.claude-plugin"
      touch "${HOME}/project/.claude-plugin/marketplace.json"
      export AI_SANDBOX_MARKETPLACES="file://${HOME}/project/.claude-plugin/marketplace.json"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "${HOME}/project:${HOME}/project:ro"
      The contents of file "${OUT}" should not include '.claude-plugin'
      The status should be success
    End

    It 'mounts the directory as-is when marketplace path is not a file'
      export AI_SANDBOX_MARKETPLACES="file:///srv/my-dir-marketplace"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include '/srv/my-dir-marketplace:/srv/my-dir-marketplace:ro'
      The status should be success
    End

    It 'does not add a redundant read-only mount for a path already under HOME/playground'
      mkdir -p "${HOME}/playground/my-repo"
      export AI_SANDBOX_MARKETPLACES="file://${HOME}/playground/my-repo"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should not include "${HOME}/playground/my-repo:${HOME}/playground/my-repo:ro"
      The status should be success
    End
  End

  Describe 'generate_volume_override() volume-maps skip-guard' unit
    # Task 003 fix: the ${HOME}/playground skip-guard previously only
    # covered the file:// marketplace block above -- the user_maps loop
    # (~/.config/ai-sandbox/volume-maps entries) had no such guard, so an
    # entry resolving under ${HOME}/playground would double-mount and, with
    # --static-playground active, get silently shadowed by the overlay mount
    # applied afterward. This exact case was previously untested even for
    # the marketplace path (see the design note); the marketplace half is
    # now covered by the "does not add a redundant read-only mount..."
    # example above, so this block adds the volume-maps half.
    setup() {
      export TMPDIR_VM="$(mktemp -d)"
      export HOME="${TMPDIR_VM}"
      export OUT="${TMPDIR_VM}/compose-override.yaml"
      mkdir -p "${HOME}/.config/ai-sandbox"
      unset AI_SANDBOX_MARKETPLACES
      unset AI_SANDBOX_CLEAN_SLATE
    }
    cleanup() {
      rm -rf "${TMPDIR_VM}"
    }
    Before 'setup'
    After 'cleanup'

    It 'does not add a mount for a volume-maps entry that resolves under HOME/playground'
      # shellcheck disable=SC2016 # literal $HOME written to the volume-maps
      # file on purpose -- generate_volume_override()'s own eval expands it
      # against the test's HOME at read time, mirroring real user input.
      printf '%s\n' '$HOME/playground/my-repo' > "${HOME}/.config/ai-sandbox/volume-maps"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should not include "${HOME}/playground/my-repo:${HOME}/playground/my-repo"
      The status should be success
    End

    It 'adds a mount for a volume-maps entry outside HOME/playground'
      # shellcheck disable=SC2016 # literal $HOME written to the volume-maps
      # file on purpose -- generate_volume_override()'s own eval expands it
      # against the test's HOME at read time, mirroring real user input.
      printf '%s\n' '$HOME/other-dir' > "${HOME}/.config/ai-sandbox/volume-maps"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "${HOME}/other-dir:${HOME}/other-dir"
      The status should be success
    End
  End

  Describe 'generate_volume_override() profile mounts: (AI_SANDBOX_MOUNTS, phase-07/003)' unit
    # AI_SANDBOX_MOUNTS is set directly here rather than produced via
    # bin/profile-installer.js, exactly as this block's sibling above sets
    # AI_SANDBOX_MARKETPLACES directly -- task 003's task doc calls this out
    # explicitly as the intended coupling: these tests exercise
    # generate_volume_override()'s consumption of the already-resolved
    # '|'-joined "<src>:<dst>:<mode>" transport
    # (docs/ai-sandbox-profiles-spec.md, "Transport from the installer to
    # bash"), independent of task 002's JSON parsing.
    setup() {
      export TMPDIR_MT="$(mktemp -d)"
      export HOME="${TMPDIR_MT}"
      export OUT="${TMPDIR_MT}/compose-override.yaml"
      unset AI_SANDBOX_MARKETPLACES
      unset AI_SANDBOX_CLEAN_SLATE
      unset AI_SANDBOX_MOUNTS
    }
    cleanup() {
      rm -rf "${TMPDIR_MT}"
    }
    Before 'setup'
    After 'cleanup'

    It 'adds a read-write bind mount for a declared mounts: entry (default/rw mode)'
      export AI_SANDBOX_MOUNTS="/host/data:/opt/data:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:/opt/data'"
      The status should be success
    End

    It 'adds a read-only bind mount for a declared mounts: entry with mode ro'
      export AI_SANDBOX_MOUNTS="/host/data:/opt/data:ro"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:/opt/data:ro'"
      The status should be success
    End

    It 'handles multiple pipe-separated declared mount entries'
      export AI_SANDBOX_MOUNTS="/host/a:/opt/a:rw|/host/b:/opt/b:ro"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/a:/opt/a'"
      The contents of file "${OUT}" should include "'/host/b:/opt/b:ro'"
      The status should be success
    End

    It 'skips (with a warning) a declared mount whose destination resolves under HOME/playground'
      mkdir -p "${HOME}/playground"
      export AI_SANDBOX_MOUNTS="/host/data:${HOME}/playground/sub:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should not include "${HOME}/playground/sub"
      # shellcheck disable=SC2016 # literal '${HOME}/playground' text in the
      # warning message this assertion matches -- must not expand here.
      The stderr should include '${HOME}/playground'
      The status should be success
    End

    It 'emits a declared mount as a single-quoted YAML scalar, doubling an embedded single quote (task 001 quoting fix)'
      export AI_SANDBOX_MOUNTS="/host/da'ta:/opt/dst:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "da''ta:/opt/dst"
      The status should be success
    End

    It 'emits a declared mount destination containing a literal space and # without truncating it (task 001 latent-defect fix)'
      # An unquoted ' #' would start a YAML comment mid-scalar and truncate
      # the entry -- the exact pre-existing defect task 001 flagged and this
      # task fixes by single-quoting every emitted volumes: entry.
      export AI_SANDBOX_MOUNTS="/host/data:/opt/we ird # not-a-comment:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:/opt/we ird # not-a-comment'"
      The status should be success
    End
  End

  Describe 'generate_volume_override() cross-source dedup and precedence (phase-07/003)' unit
    # Task 001's empirical finding (carried into this task's doc): a
    # same-destination collision does not fail at container create through
    # the Compose path -- Compose silently merges same-target `volumes:`
    # entries before the container is created, last-wins. This block
    # reproduces that pre-existing defect against the *unfixed* shape (a
    # volume-maps entry colliding with a file:// marketplace auto-mount) and
    # confirms generate_volume_override()'s destination-keyed precedence
    # rule (volume-maps > profile mounts: > dot-dir auto-mount > file://
    # marketplace auto-mount, docs/ai-sandbox-profiles-spec.md "Precedence")
    # now resolves it deterministically, with a warning rather than a silent
    # drop, whenever the losing entry differs from the winner.
    setup() {
      export TMPDIR_XD="$(mktemp -d)"
      export HOME="${TMPDIR_XD}"
      export OUT="${TMPDIR_XD}/compose-override.yaml"
      mkdir -p "${HOME}/.config/ai-sandbox"
      unset AI_SANDBOX_MARKETPLACES
      unset AI_SANDBOX_CLEAN_SLATE
      unset AI_SANDBOX_MOUNTS
      unset EFFECTIVE_MODE
      unset NO_ISOLATE_CONFIG
    }
    cleanup() {
      rm -rf "${TMPDIR_XD}"
    }
    Before 'setup'
    After 'cleanup'

    It 'volume-maps beats a colliding file:// marketplace auto-mount at the same destination (regression: pre-existing silent read-write-to-read-only downgrade, phase-07/001 empirical finding)'
      printf '%s\n' '/host/rw-data:/opt/shared' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MARKETPLACES="file:///opt/shared"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/rw-data:/opt/shared'"
      The contents of file "${OUT}" should not include "/opt/shared:/opt/shared:ro"
      The stderr should include 'already claimed'
      The stderr should include 'volume-maps'
      The status should be success
    End

    It 'a declared mounts: entry outranks a colliding ~/.<plugin> dot-dir auto-mount (explicit beats inferred)'
      mkdir -p "${HOME}/.myplugin" "${HOME}/.claude/plugins"
      printf '{"plugins":{"myplugin@test":{}}}' > "${HOME}/.claude/plugins/installed_plugins.json"
      export AI_SANDBOX_MOUNTS="/host/declared:${HOME}/.myplugin:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/declared:${HOME}/.myplugin'"
      The contents of file "${OUT}" should not include "'${HOME}/.myplugin:${HOME}/.myplugin'"
      The stderr should include 'already claimed'
      The status should be success
    End

    It 'a ~/.<plugin> dot-dir auto-mount outranks a colliding file:// marketplace auto-mount (never silently downgrades write access)'
      mkdir -p "${HOME}/.myplugin" "${HOME}/.claude/plugins"
      printf '{"plugins":{"myplugin@test":{}}}' > "${HOME}/.claude/plugins/installed_plugins.json"
      export AI_SANDBOX_MARKETPLACES="file://${HOME}/.myplugin"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'${HOME}/.myplugin:${HOME}/.myplugin'"
      The contents of file "${OUT}" should not include "${HOME}/.myplugin:${HOME}/.myplugin:ro"
      The stderr should include 'already claimed'
      The status should be success
    End

    It 'silently drops an identical duplicate across two sources (same source path and mode) -- no warning'
      printf '%s\n' '/host/data:/opt/data' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/data:/opt/data:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:/opt/data'"
      The stderr should eq ''
      The status should be success
    End

    It 'nested destinations are not a collision -- both a parent and a child mount survive'
      printf '%s\n' '/host/parent:/opt/parent' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/child:/opt/parent/child:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/parent:/opt/parent'"
      The contents of file "${OUT}" should include "'/host/child:/opt/parent/child'"
      The stderr should eq ''
      The status should be success
    End

    It 'dedup keys on the normalized destination -- a trailing-slash duplicate still collides and yields the higher-precedence winner'
      printf '%s\n' '/host/data:/opt/data/' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/other:/opt/data:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:/opt/data/'"
      The contents of file "${OUT}" should not include "/host/other:/opt/data"
      The stderr should include 'already claimed'
      The status should be success
    End

    It 'warns naming both sources when dropping a differing duplicate at the same destination'
      printf '%s\n' '/host/data-A:/opt/data' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/data-B:/opt/data:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data-A:/opt/data'"
      The stderr should include '/host/data-A'
      The stderr should include '/host/data-B'
    End

    It 'dedup keys resolve the container base image''s /var/run -> /run alias -- a collision through the symlink is caught, not silently stacked (followup vZba)'
      printf '%s\n' '/host/actual:/var/run/myapp' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/other:/run/myapp:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/actual:/var/run/myapp'"
      The contents of file "${OUT}" should not include "/host/other:/run/myapp"
      The stderr should include 'already claimed'
      The stderr should include '/host/actual'
      The stderr should include '/host/other'
      The status should be success
    End

    It 'dedup keys resolve the container base image''s /var/lock -> /run/lock alias -- a collision through the symlink is caught (followup vZba)'
      printf '%s\n' '/host/actual:/run/lock/myapp' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/other:/var/lock/myapp:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/actual:/run/lock/myapp'"
      The contents of file "${OUT}" should not include "/host/other:/var/lock/myapp"
      The stderr should include 'already claimed'
      The status should be success
    End

    It 'warns (does not skip) a surviving mount under HOME/.config when the config overlay is active (mirror mode, default)'
      export AI_SANDBOX_MOUNTS="/host/data:${HOME}/.config/foo:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:${HOME}/.config/foo'"
      # shellcheck disable=SC2016 # literal '${HOME}/.config' text in the
      # warning message this assertion matches -- must not expand here.
      The stderr should include '${HOME}/.config'
      The stderr should include '--no-isolate-config'
      The status should be success
    End

    It 'does not warn about the HOME/.config overlay shadow when --no-isolate-config is active'
      export NO_ISOLATE_CONFIG=true
      export AI_SANDBOX_MOUNTS="/host/data:${HOME}/.config/foo:rw"
      When call generate_volume_override "${OUT}"
      The contents of file "${OUT}" should include "'/host/data:${HOME}/.config/foo'"
      The stderr should eq ''
      The status should be success
    End
  End

  Describe '_vo_write_mounts_state() (followup fism)'
    # Exercises the persistence mechanism generate_volume_override() feeds
    # (via the _VO_WIN_*/_VO_DROP_* globals it populates) independent of
    # src/status.sh's rendering, which has its own Describe block above.
    setup() {
      export TMPDIR_MS="$(mktemp -d)"
      export HOME="${TMPDIR_MS}"
      export OUT="${TMPDIR_MS}/compose-override.yaml"
      export STATE_OUT="${TMPDIR_MS}/mounts-state.json"
      mkdir -p "${HOME}/.config/ai-sandbox"
      unset AI_SANDBOX_MARKETPLACES
      unset AI_SANDBOX_CLEAN_SLATE
      unset AI_SANDBOX_MOUNTS
      unset PROFILE_JSON
      unset EFFECTIVE_MODE
      unset NO_ISOLATE_CONFIG
    }
    cleanup() {
      rm -rf "${TMPDIR_MS}"
    }
    Before 'setup'
    After 'cleanup'

    It 'records the winner in "effective" with its source token, for a plain (uncontested) volume-maps entry'
      printf '%s\n' '/host/data:/opt/data' > "${HOME}/.config/ai-sandbox/volume-maps"
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"src": "/host/data"'
      The contents of file "${STATE_OUT}" should include '"source": "volume-maps"'
      The contents of file "${STATE_OUT}" should include '"dropped": []'
    End

    It 'records a differing cross-source collision under "dropped" with reason destination-collision and the winner'
      printf '%s\n' '/host/rw-data:/opt/shared' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MARKETPLACES="file:///opt/shared"
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"src": "/opt/shared"'
      The contents of file "${STATE_OUT}" should include '"reason": "destination-collision"'
      The contents of file "${STATE_OUT}" should include '"source": "marketplace"'
      The contents of file "${STATE_OUT}" should include '"winner": {'
      The contents of file "${STATE_OUT}" should include '"src": "/host/rw-data"'
    End

    It 'does not record an identical duplicate under "dropped" (no information lost)'
      printf '%s\n' '/host/data:/opt/data' > "${HOME}/.config/ai-sandbox/volume-maps"
      export AI_SANDBOX_MOUNTS="/host/data:/opt/data:rw"
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"dropped": []'
    End

    It 'records a profile mounts: entry skipped under HOME/playground with reason playground-reserved (no winner)'
      mkdir -p "${HOME}/playground"
      export AI_SANDBOX_MOUNTS="/host/data:${HOME}/playground/sub:rw"
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"reason": "playground-reserved"'
      The contents of file "${STATE_OUT}" should include '"source": "profile-mounts"'
      The contents of file "${STATE_OUT}" should include '"winner": null'
    End

    It 'merges profile-layer drops from PROFILE_JSON.dropped_mounts, normalized to source "profile-mounts"'
      export PROFILE_JSON='{"dropped_mounts":[{"src":"/x","dst":"/opt/y","read_only":false,"profile":"p1","reason":"optional-src-missing"}]}'
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"reason": "optional-src-missing"'
      The contents of file "${STATE_OUT}" should include '"profile": "p1"'
      The contents of file "${STATE_OUT}" should include '"source": "profile-mounts"'
    End

    It 'produces an empty "effective" array and an empty "dropped" array when nothing was mounted or dropped'
      generate_volume_override "${OUT}" 2>/dev/null
      When call _vo_write_mounts_state "${STATE_OUT}"
      The status should be success
      The contents of file "${STATE_OUT}" should include '"effective": []'
      The contents of file "${STATE_OUT}" should include '"dropped": []'
    End
  End

  Describe 'compute_build_inputs_hash()'
    setup() {
      export PROJECT_ROOT="$(mktemp -d)"
      mkdir -p "${PROJECT_ROOT}/docker"
      unset PROFILE_INPUT_FILES
      unset PROFILE_ASSEMBLED_DOCKERFILE
    }
    cleanup() {
      rm -rf "$PROJECT_ROOT"
    }
    Before 'setup'
    After 'cleanup'

    It 'is unaffected by touching a docker/ file without changing its content (regression: followup hioY)'
      printf 'FROM scratch\n' > "${PROJECT_ROOT}/docker/Dockerfile"
      before_hash="$(compute_build_inputs_hash)"
      # Bump the mtime far into the future without touching the content -- a
      # cache-hit rebuild's own effect on the filesystem, roughly. The mtime
      # comparison this replaces would have flagged this as stale forever;
      # the content hash must not move.
      touch -d '2099-01-01T00:00:00Z' "${PROJECT_ROOT}/docker/Dockerfile"
      When call compute_build_inputs_hash
      The output should eq "${before_hash}"
    End

    It 'changes when a docker/ file content actually changes'
      printf 'FROM scratch\n' > "${PROJECT_ROOT}/docker/Dockerfile"
      before_hash="$(compute_build_inputs_hash)"
      printf 'FROM debian\n' > "${PROJECT_ROOT}/docker/Dockerfile"
      When call compute_build_inputs_hash
      The output should not eq "${before_hash}"
    End

    It 'changes when a PROFILE_INPUT_FILES entry content changes'
      input_file="${PROJECT_ROOT}/profile-input.yaml"
      printf 'name: original\n' > "${input_file}"
      PROFILE_INPUT_FILES="${input_file}"
      before_hash="$(compute_build_inputs_hash)"
      printf 'name: changed\n' > "${input_file}"
      When call compute_build_inputs_hash
      The output should not eq "${before_hash}"
    End

    It 'is deterministic across repeated calls with unchanged inputs'
      printf 'FROM scratch\n' > "${PROJECT_ROOT}/docker/Dockerfile"
      before_hash="$(compute_build_inputs_hash)"
      When call compute_build_inputs_hash
      The output should eq "${before_hash}"
    End
  End

  Describe 'is_build_stale()'
    setup() {
      export PROJECT_ROOT="$(mktemp -d)"
      mkdir -p "${PROJECT_ROOT}/docker"
      export AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-test"
      unset PROFILE_COMPOSITION_HASH
      unset PROFILE_INPUT_FILES
      unset PROFILE_ASSEMBLED_DOCKERFILE
    }
    cleanup() {
      rm -rf "$PROJECT_ROOT"
    }
    Before 'setup'
    After 'cleanup'

    It 'returns stale when image does not exist'
      docker() {
        case "$1 $2" in
          "image inspect") return 1 ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End

    It 'returns fresh when the stored build-inputs-hash label matches the current hash'
      touch "${PROJECT_ROOT}/docker/Dockerfile"
      expected_hash="$(compute_build_inputs_hash)"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"build-inputs-hash"* ]]; then
              echo "${expected_hash}"
            else
              return 0  # bare existence check
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be failure
    End

    It 'returns stale when a docker/ file changed since the stored build-inputs-hash label was written'
      touch "${PROJECT_ROOT}/docker/Dockerfile"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"build-inputs-hash"* ]]; then
              echo "0000000000000000000000000000000000000000000000000000000000000000"
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End

    # Regression for followup hioY: a fully cache-hit BuildKit rebuild never
    # bumps the image's own `.Created` timestamp, so the old mtime-vs-.Created
    # comparison kept reporting "stale" forever once any tracked file's mtime
    # crossed the original build's `.Created` value. The hash comparison must
    # stay "fresh" here even though the docker/ file's mtime is now far newer
    # than any plausible `.Created` value -- is_build_stale() no longer reads
    # `.Created` at all.
    It "is self-healing regardless of file mtimes once the build-inputs hash matches (regression: perpetual rebuild, followup hioY)"
      touch "${PROJECT_ROOT}/docker/Dockerfile"
      expected_hash="$(compute_build_inputs_hash)"
      touch -d '2099-01-01T00:00:00Z' "${PROJECT_ROOT}/docker/Dockerfile"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"build-inputs-hash"* ]]; then
              echo "${expected_hash}"
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be failure
    End

    It 'returns stale (exactly once, to backfill) when the image has no build-inputs-hash label (pre-upgrade image)'
      touch "${PROJECT_ROOT}/docker/Dockerfile"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"build-inputs-hash"* ]]; then
              echo ""  # no label -- image built before this fix
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End

    It 'returns stale when profile hash in image label differs from current'
      PROFILE_COMPOSITION_HASH=newHash8
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"profile-hash"* ]]; then
              echo "oldHash8"
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End

    It 'returns fresh when profile hash matches and build-inputs hash matches'
      touch "${PROJECT_ROOT}/docker/Dockerfile"
      PROFILE_COMPOSITION_HASH=a1b2c3d4
      expected_hash="$(compute_build_inputs_hash)"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"profile-hash"* ]]; then
              echo "a1b2c3d4"
            elif [[ "$*" == *"build-inputs-hash"* ]]; then
              echo "${expected_hash}"
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be failure
    End

    It 'returns stale when a PROFILE_INPUT_FILES entry changed since the stored build-inputs-hash label was written'
      input_file="${PROJECT_ROOT}/profile-input.yaml"
      printf 'name: original\n' > "${input_file}"
      PROFILE_INPUT_FILES="${input_file}"
      docker() {
        case "$1 $2" in
          "image inspect")
            if [[ "$*" == *"build-inputs-hash"* ]]; then
              echo "0000000000000000000000000000000000000000000000000000000000000000"
            else
              return 0
            fi
            ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End

    # phase-01/001: is_build_stale() itself does not inspect $HOME/HOST_HOME --
    # a tag that encodes a different home is simply a tag no image exists
    # under yet, so the existing "image does not exist" path (docker image
    # inspect fails) already covers it. This case pins that behavior
    # explicitly against a home-suffixed tag rather than relying on the
    # generic missing-image case above to stand in for it.
    It 'returns stale (missing image) when the tag encodes a different home'
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:profile-test-homedeadbeef"
      docker() {
        case "$1 $2" in
          "image inspect") return 1 ;;
        esac
      }
      When call is_build_stale
      The status should be success
    End
  End

  Describe 'assemble-dockerfile.sh (docker/scripts)'
    # Regression for the false-positive rebuild bug: assemble-dockerfile.sh
    # used to unconditionally overwrite OUTPUT_PATH on every run (`cat ... >
    # "${OUTPUT_PATH}"`), bumping its mtime even when the assembled content
    # was byte-identical to what was already on disk. is_build_stale()
    # treats an assembled Dockerfile newer than the image as a rebuild
    # trigger, so every command after the first falsely reported "Build
    # inputs changed" and rebuilt. Assert the script now leaves the output
    # file's inode untouched (i.e. skips the replace) on a second run with
    # unchanged inputs, and does replace it when inputs actually change.
    ASSEMBLE_SCRIPT="$PWD/docker/scripts/assemble-dockerfile.sh"

    # Prints the inode number of a single, already-known file path (not a
    # glob), so SC2012's "use find instead of ls" concern about
    # non-alphanumeric filename handling in a listing doesn't apply here.
    # shellcheck disable=SC2012 # single known path, not a directory listing
    file_inode() {
      ls -i "$1" | awk '{print $1}'
    }

    setup() {
      export OUT_DIR="$(mktemp -d)"
      export OUT_FILE="${OUT_DIR}/Dockerfile.test"
    }
    cleanup() {
      rm -rf "${OUT_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'leaves the output file inode unchanged on a second run with identical inputs'
      # First run happens outside `When` (only one Evaluation is allowed per
      # Example); the assertion below exercises the second, idempotent run.
      "${ASSEMBLE_SCRIPT}" "" "${OUT_FILE}" > /dev/null
      first_inode="$(file_inode "${OUT_FILE}")"
      export first_inode

      When run script "${ASSEMBLE_SCRIPT}" "" "${OUT_FILE}"
      The status should be success
      The output should include 'Assembled Dockerfile written to:'
      second_inode="$(file_inode "${OUT_FILE}")"
      The variable first_inode should eq "${second_inode}"
    End

    It 'still replaces the output file when inputs change (e.g. a different --hash)'
      "${ASSEMBLE_SCRIPT}" --hash aaaa1111 "" "${OUT_FILE}" > /dev/null

      When run script "${ASSEMBLE_SCRIPT}" --hash bbbb2222 "" "${OUT_FILE}"
      The status should be success
      The output should include 'Assembled Dockerfile written to:'
      The contents of file "${OUT_FILE}" should include 'bbbb2222'
      The contents of file "${OUT_FILE}" should not include 'aaaa1111'
    End
  End

  Describe 'ssh_socket_is_live()'
    # A real AF_UNIX socket special file is required for the `[ -S ]` cases --
    # a bare path string can't fake the filesystem type `test -S` inspects.
    # `s.close()` immediately after `bind()` leaves the socket file behind
    # (UNIX domain sockets are filesystem entries; closing the fd does not
    # unlink the path) without needing a backgrounded listener process --
    # ssh-add is mocked as a shell function below and never actually
    # connects, so nothing needs to be listening on it.
    setup() {
      SOCKLIVE_DIR="$(mktemp -d)"
      SOCKLIVE_SOCK="${SOCKLIVE_DIR}/agent.sock"
      python3 -c "
import socket
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${SOCKLIVE_SOCK}')
s.close()
"
      SOCKLIVE_REGULAR_FILE="${SOCKLIVE_DIR}/not-a-socket"
      : > "${SOCKLIVE_REGULAR_FILE}"
    }
    cleanup() { rm -rf "${SOCKLIVE_DIR}"; }
    Before 'setup'
    After 'cleanup'

    It 'returns 1 for an empty path'
      When call ssh_socket_is_live ""
      The status should be failure
      The output should eq ''
      The stderr should eq ''
    End

    It 'returns 1 for a path that does not exist'
      When call ssh_socket_is_live "${SOCKLIVE_DIR}/does-not-exist"
      The status should be failure
    End

    It 'returns 1 for a regular file'
      When call ssh_socket_is_live "${SOCKLIVE_REGULAR_FILE}"
      The status should be failure
    End

    It 'returns 1 for a socket whose ssh-add -l exits 2 (cannot contact agent)'
      ssh-add() { return 2; }
      When call ssh_socket_is_live "${SOCKLIVE_SOCK}"
      The status should be failure
    End

    It 'returns 0 for a socket whose ssh-add -l exits 0 (identities present)'
      ssh-add() { return 0; }
      When call ssh_socket_is_live "${SOCKLIVE_SOCK}"
      The status should be success
    End

    It 'returns 0 for a socket whose ssh-add -l exits 1 (reachable, no identities)'
      ssh-add() { return 1; }
      When call ssh_socket_is_live "${SOCKLIVE_SOCK}"
      The status should be success
    End
  End

  Describe '_ssh_mount_is_fresh()'
    setup() { SANDBOX_NAME="test"; export SSH_AUTH_SOCK="/tmp/agent.sock"; }
    Before 'setup'

    It 'returns 0 when the label matches the current SSH_AUTH_SOCK'
      docker() {
        if [ "$1" = "inspect" ]; then echo "/tmp/agent.sock"; return 0; fi
      }
      When call _ssh_mount_is_fresh
      The status should eq 0
    End

    It 'returns 1 when the label disagrees with SSH_AUTH_SOCK'
      export SSH_AUTH_SOCK="/tmp/new.sock"
      docker() {
        if [ "$1" = "inspect" ]; then echo "/tmp/old.sock"; return 0; fi
      }
      When call _ssh_mount_is_fresh
      The status should eq 1
    End

    It 'returns 2 when docker inspect fails (no container)'
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call _ssh_mount_is_fresh
      The status should eq 2
    End

    It 'returns 2 when the label is empty'
      docker() {
        if [ "$1" = "inspect" ]; then echo ""; return 0; fi
      }
      When call _ssh_mount_is_fresh
      The status should eq 2
    End
  End

  Describe 'warn_if_ssh_mount_stale()'
    setup() { SANDBOX_NAME="test"; }
    Before 'setup'

    It 'warns to stderr when the mount is stale'
      export SSH_AUTH_SOCK="/tmp/new.sock"
      docker() {
        if [ "$1" = "inspect" ]; then echo "/tmp/old.sock"; return 0; fi
      }
      When call warn_if_ssh_mount_stale
      The stderr should include 'SSH_AUTH_SOCK has changed'
      The stderr should include 'fix-ssh'
      The status should be success
    End

    It 'is silent when the mount is fresh'
      export SSH_AUTH_SOCK="/tmp/agent.sock"
      docker() {
        if [ "$1" = "inspect" ]; then echo "/tmp/agent.sock"; return 0; fi
      }
      When call warn_if_ssh_mount_stale
      The output should eq ''
      The stderr should eq ''
    End

    It 'is silent when no container exists'
      export SSH_AUTH_SOCK="/tmp/agent.sock"
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call warn_if_ssh_mount_stale
      The output should eq ''
      The stderr should eq ''
    End
  End

  Describe 'fix_ssh()'
    It 'scopes the recreate to the current compose project (regression: missing -p flag)'
      # Without -p "${COMPOSE_PROJECT}", the recreate resolves against
      # Compose's default project-name derivation instead of the named
      # instance's actual project scope -- the same class of bug the
      # start_shell() regression test above already caught and fixed for exec.
      SANDBOX_NAME="test"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      SSH_AUTH_SOCK="/tmp/agent.sock"
      QUIET=1
      ssh_preflight() { return 0; }
      docker() {
        case "$1" in
          compose) printf '%s\n' "$*" ;;
        esac
      }
      # This test is about the compose invocation's -p scoping, not about
      # wait_for_container_ready() (followup task 005 hardens the latter to
      # need a real docker inspect/exec round trip this minimal docker()
      # stub doesn't model) -- stubbed out exactly like ssh_preflight()
      # above, consistent with this file's own convention for keeping a
      # test's docker()/other stubs scoped to what it actually exercises.
      wait_for_container_ready() { return 0; }
      When call fix_ssh
      The output should include 'compose -p ai-sandbox-flow-rook -f docker-compose.yaml up -d --force-recreate --no-deps ai-sandbox'
    End

    It 'clears stale firewall-handshake state before the force-recreate up -d (ordering regression: 2ST6)'
      # fix_ssh() force-recreates both ai-sandbox and firewall-init against
      # the same, possibly-stale firewall-handshake volume, so the restart
      # race reset_firewall_handshake() fixes (followup 2ST6) applies here
      # too. Ordering matters -- clearing after up -d would not fix
      # anything -- so this asserts the clearing docker run appears BEFORE
      # the up -d line in the recorded invocation sequence.
      # reset_firewall_handshake()'s own docker invocations are deliberately
      # silenced (>/dev/null 2>&1) at their call sites, so a docker() stub
      # printing to stdout would have that output swallowed for those calls
      # (while the real, unsuppressed `up -d` call would still show up) --
      # an inconsistent log that can't prove relative order. A CALL_LOG
      # variable side-channel (unaffected by redirection) captures every
      # invocation uniformly instead.
      SANDBOX_NAME="test"
      COMPOSE_FILES="-f docker-compose.yaml"
      COMPOSE_PROJECT="ai-sandbox-flow-rook"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:abc123"
      SSH_AUTH_SOCK="/tmp/agent.sock"
      QUIET=1
      ssh_preflight() { return 0; }
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          volume) return 0 ;;
          run) return 0 ;;
          compose) return 0 ;;
        esac
      }
      # This test is about relative call ORDER (reset before up -d), not
      # about wait_for_container_ready() (followup task 005) -- stubbed out
      # for the same reason as the sibling example above.
      wait_for_container_ready() { return 0; }
      When call fix_ssh
      The variable CALL_LOG should match pattern "*run --rm -u root*firewall-handshake*compose -p ai-sandbox-flow-rook -f docker-compose.yaml up -d --force-recreate*"
    End
  End

  Describe 'select_ssh_render_source()'
    # One example per row of plan/notes/resolved-design.md's "SSH render
    # source selection (phase 2)" table, plus the create/fix-ssh short
    # circuits and the fail-for-start vs. fall-back-for-other split named in
    # the task doc's Requirement 7. ssh_socket_is_live() is stubbed in the
    # examples that need to control its outcome -- it has its own dedicated
    # Describe block above, so re-deriving real live/dead sockets here would
    # just be redundant coverage of the same predicate.
    setup() { SANDBOX_NAME="test"; }
    Before 'setup'

    It 'renders the live socket for CMD=create, without even inspecting for a container'
      CMD="create"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { echo "select_ssh_render_source must not call docker for create" >&2; return 1; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "false"
    End

    It 'renders the live socket for CMD=fix-ssh, without even inspecting for a container'
      CMD="fix-ssh"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { echo "select_ssh_render_source must not call docker for fix-ssh" >&2; return 1; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
    End

    It 'renders the live socket when no container exists yet'
      CMD="start"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { if [ "$1" = "inspect" ]; then return 1; fi; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "false"
    End

    It 'renders the live socket when the recorded label is empty or missing'
      CMD="start"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f\n'; return 0; fi; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
    End

    It 'pins to the recorded value unconditionally for a Running container, even a dead recorded value'
      CMD="enter"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'running\x1f/tmp/recorded-dead.sock\n'; return 0; fi; }
      ssh_socket_is_live() { echo "must not be called for a running container" >&2; return 1; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/recorded-dead.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "false"
    End

    It 'pins to the recorded value for a Stopped container whose recorded socket is live'
      CMD="start"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f/tmp/recorded.sock\n'; return 0; fi; }
      ssh_socket_is_live() { [ "$1" = "/tmp/recorded.sock" ]; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/recorded.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "false"
    End

    It 'falls back to the live socket and flags SSH_RECORDED_SOCK_DEAD for a Stopped container with a dead recorded socket and a live SSH_AUTH_SOCK'
      CMD="start"
      SSH_AUTH_SOCK="/tmp/live.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f/tmp/recorded-dead.sock\n'; return 0; fi; }
      ssh_socket_is_live() { [ "$1" = "/tmp/live.sock" ]; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "true"
    End

    It 'fails closed for CMD=start when both the recorded and live sockets are dead'
      CMD="start"
      SSH_AUTH_SOCK="/tmp/live-dead.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f/tmp/recorded-dead.sock\n'; return 0; fi; }
      ssh_socket_is_live() { return 1; }
      When call select_ssh_render_source
      The status should equal 1
      The stderr should include 'Host SSH agent is not reachable'
      The stderr should include 'verify SSH_AUTH_SOCK points at a live socket'
    End

    It 'fails closed for CMD=enter when both the recorded and live sockets are dead'
      CMD="enter"
      SSH_AUTH_SOCK="/tmp/live-dead.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f/tmp/recorded-dead.sock\n'; return 0; fi; }
      ssh_socket_is_live() { return 1; }
      When call select_ssh_render_source
      The status should equal 1
      The stderr should include 'Host SSH agent is not reachable'
    End

    It 'falls back to the live socket WITHOUT failing for a non-start/enter command when both sockets are dead'
      CMD="stop"
      SSH_AUTH_SOCK="/tmp/live-dead.sock"
      docker() { if [ "$1" = "inspect" ]; then printf 'exited\x1f/tmp/recorded-dead.sock\n'; return 0; fi; }
      ssh_socket_is_live() { return 1; }
      When call select_ssh_render_source
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live-dead.sock"
      The variable SSH_RECORDED_SOCK_DEAD should eq "true"
      The stderr should eq ''
    End
  End

  Describe 'adopt_ssh_source_for_recreate()'
    It 'adopts the live socket when it is live'
      SSH_AUTH_SOCK="/tmp/live.sock"
      AI_SANDBOX_SSH_AUTH_SOCK_HOST="/tmp/recorded.sock"
      ssh_socket_is_live() { [ "$1" = "/tmp/live.sock" ]; }
      When call adopt_ssh_source_for_recreate
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live.sock"
    End

    It 'falls back to the already-pinned recorded socket when the live socket is dead but the recorded one is live'
      SSH_AUTH_SOCK="/tmp/live-dead.sock"
      AI_SANDBOX_SSH_AUTH_SOCK_HOST="/tmp/recorded.sock"
      ssh_socket_is_live() { [ "$1" = "/tmp/recorded.sock" ]; }
      When call adopt_ssh_source_for_recreate
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/recorded.sock"
    End

    It 'falls back to the live value unchanged when neither the live nor the recorded socket is live'
      SSH_AUTH_SOCK="/tmp/live-dead.sock"
      AI_SANDBOX_SSH_AUTH_SOCK_HOST="/tmp/recorded-dead.sock"
      ssh_socket_is_live() { return 1; }
      When call adopt_ssh_source_for_recreate
      The status should be success
      The variable AI_SANDBOX_SSH_AUTH_SOCK_HOST should eq "/tmp/live-dead.sock"
    End
  End

  Describe 'start_consent_gate() (phase-03/002)'
    # confirm_stop_running() is stubbed to record the prompt reason (and the
    # optional decline text) it was handed and to answer per $answer, so
    # these examples exercise the gate's own branching without a TTY.
    # adopt_ssh_source_for_recreate() is stubbed to a flag so the examples
    # can assert it runs only on a confirmed recreate.
    setup() {
      SANDBOX_NAME=box
      SSH_RECORDED_SOCK_DEAD=false
      adopted=false
      prompted=""
      decline_text=""
      answer=yes
      START_UP_MODE="unset"
    }
    Before 'setup'
    confirm_stop_running() {
      prompted="$1"
      decline_text="${2:-}"
      [ "${answer}" = "yes" ]
    }
    adopt_ssh_source_for_recreate() { adopted=true; }
    docker() {
      if [ "$1" = "inspect" ]; then echo "/tmp/recorded-dead.sock"; return 0; fi
      return 1
    }

    It 'does not prompt when there is no drift (running)'
      When call start_consent_gate true 1
      The status should be success
      The variable START_UP_MODE should eq plain
      The variable prompted should eq ''
      The variable adopted should eq false
    End

    It 'does not prompt when there is no drift (stopped)'
      When call start_consent_gate false 1
      The status should be success
      The variable START_UP_MODE should eq plain
      The variable prompted should eq ''
    End

    It 'does not prompt when no container exists'
      When call start_consent_gate false 2
      The status should be success
      The variable START_UP_MODE should eq plain
      The variable prompted should eq ''
    End

    It 'keeps the running prompt text and recreates (adopting the SSH source) when confirmed'
      When call start_consent_gate true 0
      The status should be success
      The variable prompted should eq 'stop the running sandbox and recreate it with the requested options'
      The variable START_UP_MODE should eq recreate
      The variable adopted should eq true
    End

    It 'aborts with status 1 when a running drifted container is declined'
      answer=no
      When call start_consent_gate true 0
      The status should eq 1
      The variable adopted should eq false
    End

    It 'uses a stopped-state prompt that does not claim the sandbox is running'
      When call start_consent_gate false 0
      The status should be success
      The variable prompted should eq 'recreate the stopped sandbox with the changed configuration (anything changed inside the container outside mounted volumes will be lost)'
      The variable prompted should not include 'running'
      The variable START_UP_MODE should eq recreate
      The variable adopted should eq true
      The stderr should eq ''
    End

    It 'starts a declined stopped container as-is (keep) without aborting or adopting'
      answer=no
      When call start_consent_gate false 0
      The status should be success
      The variable START_UP_MODE should eq keep
      The variable adopted should eq false
      The variable decline_text should eq 'Not recreating.'
    End

    It 'explains a dead recorded SSH socket before the stopped-state prompt'
      SSH_RECORDED_SOCK_DEAD=true
      When call start_consent_gate false 0
      The status should be success
      The stderr should include 'SSH agent socket this sandbox was created with (/tmp/recorded-dead.sock) is gone'
      The stderr should include "'ai-sandbox box fix-ssh' does this non-interactively"
      The variable START_UP_MODE should eq recreate
      The variable adopted should eq true
    End

    It 'aborts with status 1 (no keep) when a stopped container with a dead recorded SSH socket is declined'
      SSH_RECORDED_SOCK_DEAD=true
      answer=no
      When call start_consent_gate false 0
      The status should eq 1
      The stderr should include 'is gone'
      The stderr should include "Run 'ai-sandbox box fix-ssh', or re-run with --yes"
      The variable START_UP_MODE should not eq keep
      The variable adopted should eq false
    End

    # phase-03/004: declining a stopped recreate that would drop a sidecar-
    # bearing capability (the persisted container's ai.sandbox.docker-proxy
    # label is true, but this invocation's EFFECTIVE_PROXY would resolve it
    # away) must abort instead of falling through to `keep` -- a keep start
    # (`up -d --no-recreate --remove-orphans`) would tear down the
    # docker-socket-proxy sidecar the unchanged container still expects.
    # is_docker_proxy_label_true() is stubbed directly per example (bypassing
    # the Describe-level docker() stub above, which is scoped to the SSH
    # label lookup) so each example controls the persisted-label result
    # independently of EFFECTIVE_PROXY.
    It 'aborts with status 1 (no keep) when a stopped sidecar-dropping recreate is declined'
      EFFECTIVE_PROXY=false
      answer=no
      is_docker_proxy_label_true() { return 0; }
      When call start_consent_gate false 0
      The status should eq 1
      The stderr should include 'Declining this recreate will leave the sandbox unable to start'
      The stderr should include 'docker-socket-proxy sidecar this stopped instance currently depends on'
      The stderr should include "cannot be started without recreating it, because doing so would drop a capability"
      The stderr should include "Re-run with --yes (or answer 'y') to recreate it with the dropped capability"
      The variable START_UP_MODE should not eq keep
      The variable adopted should eq false
    End

    It 'keeps (no abort) a declined stopped recreate when there is no persisted sidecar to drop'
      EFFECTIVE_PROXY=false
      answer=no
      is_docker_proxy_label_true() { return 1; }
      When call start_consent_gate false 0
      The status should be success
      The variable START_UP_MODE should eq keep
      The variable adopted should eq false
    End

    It 'keeps (no abort) a declined stopped recreate when this invocation would not drop the capability'
      EFFECTIVE_PROXY=true
      answer=no
      is_docker_proxy_label_true() { return 0; }
      When call start_consent_gate false 0
      The status should be success
      The variable START_UP_MODE should eq keep
      The variable adopted should eq false
    End

    It 'still recreates (adopting the SSH source) when a sidecar-dropping stopped recreate is confirmed'
      EFFECTIVE_PROXY=false
      answer=yes
      is_docker_proxy_label_true() { return 0; }
      When call start_consent_gate false 0
      The status should be success
      The stderr should include 'Declining this recreate will leave the sandbox unable to start'
      The variable START_UP_MODE should eq recreate
      The variable adopted should eq true
    End

    It 'lets the existing dead-socket abort take priority when both conditions apply'
      SSH_RECORDED_SOCK_DEAD=true
      EFFECTIVE_PROXY=false
      answer=no
      is_docker_proxy_label_true() { return 0; }
      When call start_consent_gate false 0
      The status should eq 1
      The stderr should include 'SSH agent socket this sandbox was created with (/tmp/recorded-dead.sock) is gone'
      The stderr should include 'Declining this recreate will leave the sandbox unable to start'
      The stderr should include "Run 'ai-sandbox box fix-ssh', or re-run with --yes"
      The variable START_UP_MODE should not eq keep
      The variable adopted should eq false
    End
  End

  Describe 'start_compose_up() (phase-03/002)'
    setup() {
      SANDBOX_NAME=box
      COMPOSE_PROJECT=ai-sandbox-box
      COMPOSE_FILES="-f a.yaml"
      MOUNTS_STATE_FILE=/tmp/mounts-state.json
      compose_args=""
      wrote_state=false
    }
    Before 'setup'
    docker() { compose_args="$*"; return 0; }
    _vo_write_mounts_state() { wrote_state="$1"; }

    It 'runs up -d --remove-orphans and writes the mounts state on the plain branch'
      When call start_compose_up plain
      The status should be success
      The variable compose_args should eq 'compose -p ai-sandbox-box -f a.yaml up -d --remove-orphans'
      The variable wrote_state should eq /tmp/mounts-state.json
    End

    It 'runs up -d --remove-orphans and writes the mounts state on the recreate branch'
      When call start_compose_up recreate
      The status should be success
      The variable compose_args should eq 'compose -p ai-sandbox-box -f a.yaml up -d --remove-orphans'
      The variable wrote_state should eq /tmp/mounts-state.json
    End

    It 'runs up -d --no-recreate, prints the not-applied notice, and skips the mounts-state write on the keep (declined) branch'
      When call start_compose_up keep
      The status should be success
      The variable compose_args should eq 'compose -p ai-sandbox-box -f a.yaml up -d --no-recreate --remove-orphans'
      The variable wrote_state should eq false
      The stderr should include 'configuration changes were NOT applied'
      The stderr should include "sandbox 'box' was started as it was created"
    End

    It 'prints the not-applied notice even under --quiet'
      QUIET=1
      When call start_compose_up keep
      The status should be success
      The stderr should include 'NOT applied'
    End
  End

  Describe 'confirm_stop_running() optional decline text (phase-03/002)'
    # The interactive (TTY) decline path itself is covered by the task's
    # manual pty check; here, only that the optional second argument leaves
    # the AUTO_YES auto-confirm behaviour unchanged.
    It 'still auto-confirms silently under AUTO_YES when a decline text is supplied'
      AUTO_YES=true
      When call confirm_stop_running "do a thing" "Not recreating."
      The status should be success
      The stderr should eq ''
    End
  End

  Describe 'profiles_create()'
    # Renamed/rewritten from new_profile() (phase-02-profiles-resource task
    # 001, "Build Profiles Module"): the auto-discovery scaffolding logic is
    # unchanged in substance, but the name-input mechanism changed from the
    # --name flag to a positional <name> argument (symmetric with
    # `instances create <name>`). See src/profiles.sh.
    setup() {
      export TMPDIR_CP="$(mktemp -d)"
      export HOME="${TMPDIR_CP}"
    }
    cleanup() {
      rm -rf "${TMPDIR_CP}"
    }
    Before 'setup'
    After 'cleanup'

    It 'writes the profile file and prints success'
      output_file="${TMPDIR_CP}/test-profile.yaml"
      # Docker is stubbed unreachable so the instance-collision check
      # (instance_exists(), which shells out to `docker ps -a`) resolves
      # deterministically to "no such instance" without depending on a real
      # docker daemon being available/running.
      docker() { return 1; }
      When call profiles_create t --output "${output_file}"
      The output should include 'Created profile:'
      The path "${output_file}" should be exist
      The status should be success
    End

    It 'discovers and records real skills/hooks/agents entries in the written YAML (regression: bgCr/QyPz -- _cp_entries_to_json() nameref bash-3.2 incompatibility)'
      # The example above only exercises the empty-discovery case, which is
      # exactly how the `local -n` nameref bug in _cp_entries_to_json()
      # (bash 4.3+ only, throws under macOS system bash 3.2) went unnoticed:
      # an empty array still produces a (correct) empty JSON array either
      # way. Populate real discoverable files here so a profile that
      # actually has skills/hooks/agents entries is covered too.
      mkdir -p "${TMPDIR_CP}/.claude/skills" "${TMPDIR_CP}/.claude/hooks" "${TMPDIR_CP}/.claude/agents"
      touch "${TMPDIR_CP}/.claude/skills/my-skill.md"
      touch "${TMPDIR_CP}/.claude/hooks/my-hook.sh"
      touch "${TMPDIR_CP}/.claude/agents/my-agent.md"
      output_file="${TMPDIR_CP}/populated-profile.yaml"
      docker() { return 1; }
      When call profiles_create populated --output "${output_file}"
      The output should include 'Created profile:'
      The status should be success
      The contents of file "${output_file}" should include 'my-skill.md'
      The contents of file "${output_file}" should include 'my-hook.sh'
      The contents of file "${output_file}" should include 'my-agent.md'
    End

    It 'errors when the name is missing'
      When run profiles_create "" --output /tmp/nope.yaml
      The status should eq 2
      The stderr should include 'a profile name is required'
    End

    It 'exits 2 on an unknown option'
      When run profiles_create t --bogus
      The status should eq 2
      The stderr should include "unknown option '--bogus'"
    End

    It 'errors when the name contains a path separator'
      When run profiles_create bad/name --output /tmp/nope.yaml
      The status should eq 2
      The stderr should include "no '/' allowed"
    End
  End

  Describe 'profiles_create() — name-collision checks'
    # Requirement 4: a create-collision check must reject a name colliding
    # with an existing instance, an existing profile, or a reserved word
    # (reserved-word coverage already lives in the 'parse_options()' Describe
    # block's "rejects ... because ... is a reserved name" tests -- not
    # duplicated here). This block covers profiles_create()'s own two
    # collision checks directly, including the profiles-create/existing-
    # instance cross-kind case.
    setup() {
      export TMPDIR_PC="$(mktemp -d)"
      export HOME="${TMPDIR_PC}"
    }
    cleanup() {
      rm -rf "${TMPDIR_PC}"
    }
    Before 'setup'
    After 'cleanup'

    It 'rejects "profiles create <name>" when <name> collides with an existing instance (cross-kind)'
      docker() { if [ "$1" = "ps" ]; then echo "ai-sandbox-existing"; fi; return 0; }
      When run profiles_create existing --output "${TMPDIR_PC}/nope.yaml"
      The status should be failure
      The stderr should include 'already exists as a sandbox instance'
    End

    It 'rejects "profiles create <name>" when <name> collides with an existing profile (same-kind)'
      docker() { return 1; }
      profile_exists() { return 0; }
      When run profiles_create existing --output "${TMPDIR_PC}/nope.yaml"
      The status should be failure
      The stderr should include 'already exists. Choose a different name'
    End
  End

  Describe 'do_create() — name validation (usage errors)'
    It 'exits 2 when the name is longer than 40 characters'
      SANDBOX_NAME="$(printf 'a%.0s' $(seq 1 41))"
      When run do_create
      The status should eq 2
      The stderr should include 'exceeds 40 characters'
    End

    It 'exits 2 when the name has invalid characters'
      SANDBOX_NAME="bad name"
      When run do_create
      The status should eq 2
      The stderr should include 'is invalid'
    End
  End

  Describe 'do_create() — name-collision checks'
    # Symmetric coverage for the "instances create" side of Requirement 4:
    # do_create()'s own two collision checks (src/create.sh), including the
    # instances-create/existing-profile cross-kind case. Both examples return
    # before do_create() reaches ensure_image()/docker compose, so no real
    # image build or container is touched.
    It 'rejects "instances create <name>" when <name> collides with an existing instance (same-kind)'
      SANDBOX_NAME="existing"
      docker() { if [ "$1" = "ps" ]; then echo "ai-sandbox-existing"; fi; return 0; }
      When run do_create
      The status should be failure
      The stderr should include 'already exists'
      The stderr should include "ai-sandbox existing start"
    End

    It 'rejects "instances create <name>" when <name> collides with an existing profile (cross-kind)'
      SANDBOX_NAME="existing"
      docker() { return 1; }
      profile_exists() { return 0; }
      When run do_create
      The status should be failure
      The stderr should include 'already exists as a profile'
    End
  End

  Describe 'do_create() — provisioning failure'
    # Regression coverage for followup 1C2m: do_create() is invoked as
    # `do_create || exit $?` in index.sh, and bash's documented `set -e`
    # exception for a compound command (a function call) used as the left
    # operand of `||` suppresses errexit for do_create()'s entire body, so an
    # unguarded failing command inside it (e.g. `docker compose ... up -d`
    # failing on a concurrent-creation name conflict) would otherwise be
    # silently swallowed and do_create() would still report success. No
    # instance/profile collision is found here, so the collision checks
    # (steps 1-2) pass through and the failure below is reached.
    It 'fails and does not print success when "docker compose up -d" fails'
      SANDBOX_NAME="newbox"
      COMPOSE_PROJECT="ai-sandbox-newbox"
      COMPOSE_FILES="-f docker-compose.yaml"
      docker() {
        case "$1" in
          ps) return 1 ;;      # no existing instance/profile collision
          compose) return 1 ;; # simulate 'up -d' failure (e.g. name conflict)
          *) return 0 ;;
        esac
      }
      profile_exists() { return 1; }
      ensure_image() { return 0; }
      When run do_create
      The status should be failure
      The stderr should include 'docker compose up -d failed'
      The output should not include 'created and started'
    End
  End

  Describe 'do_create() — clears stale firewall-handshake state before starting containers (regression: 2ST6)'
    # Defensive call site (see reset_firewall_handshake()'s own header
    # comment, src/utils.sh): a genuine create gets a fresh volume with
    # nothing to clear, but this guards against a volume left over from an
    # interrupted prior create attempt for the same name. Ordering matters
    # -- must run after ensure_image() (task doc Requirement 2) and before
    # `up -d` -- so this asserts the exact call sequence via a shared log.
    It 'calls reset_firewall_handshake after ensure_image and before up -d'
      SANDBOX_NAME="newbox"
      COMPOSE_PROJECT="ai-sandbox-newbox"
      COMPOSE_FILES="-f docker-compose.yaml"
      ENTER_AFTER_CREATE=false
      CALL_LOG=""
      docker() {
        case "$1" in
          ps) return 1 ;;
          compose) CALL_LOG="${CALL_LOG}compose " ;;
          *) return 0 ;;
        esac
      }
      profile_exists() { return 1; }
      ensure_image() { CALL_LOG="${CALL_LOG}ensure_image "; return 0; }
      reset_firewall_handshake() { CALL_LOG="${CALL_LOG}reset "; return 0; }
      # This test is about call ORDER (ensure_image, then reset, then
      # compose up), not about wait_for_container_ready() (followup task
      # 005) -- stubbed out for the same reason as the fix_ssh() examples
      # above.
      wait_for_container_ready() { return 0; }
      When call do_create
      The variable CALL_LOG should eq 'ensure_image reset compose '
    End
  End

  Describe 'profiles_delete()'
    # Deletion is exclusively "ai-sandbox <name> delete" (resolved via
    # resolve_name_kind()'s per-name dispatch path, see the 'parse_options()
    # — per-name verb-gating' Describe block above for the CMD=delete
    # parse-level coverage), never a "profiles delete <name>" noun-level
    # command -- see plan/notes/profiles-delete-ambiguity.md. This block
    # covers profiles_delete() itself (src/profiles.sh), including the
    # bundled/read-only refusal from profiles-resource task 002 Requirement 3.
    setup() {
      export PD_WORK_DIR="$(mktemp -d)"
      export PD_ORIG_PWD="${PWD}"
      export XDG_CONFIG_HOME="${PD_WORK_DIR}/xdg-config"
      mkdir -p "${PD_WORK_DIR}/cwd"
      cd "${PD_WORK_DIR}/cwd" || exit
    }
    cleanup() {
      cd "${PD_ORIG_PWD}" || exit
      rm -rf "${PD_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'refuses to delete a bundled profile, naming the bundled path'
      # No project-local (isolated empty cwd) or user-global (isolated
      # XDG_CONFIG_HOME) "base.yaml" shadows the real bundled profile, so
      # this deterministically resolves to the bundled copy shipped in this
      # repo's own profiles/ directory.
      When run profiles_delete base
      The status should be failure
      The stderr should include 'bundled profile'
      The stderr should include 'cannot be deleted'
      The stderr should include 'profiles/base.yaml'
    End

    It 'deletes a user-global profile and confirms removal'
      mkdir -p "${XDG_CONFIG_HOME}/ai-sandbox/profiles"
      target="${XDG_CONFIG_HOME}/ai-sandbox/profiles/testdel.yaml"
      echo 'mode: mirror' > "${target}"
      When call profiles_delete testdel
      The output should include 'Deleted profile:'
      The path "${target}" should not be exist
    End
  End

  Describe 'cleanup_stale_container()'
    It 'returns 0 when no container exists'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then return 1; fi
      }
      When call cleanup_stale_container
      The status should be success
    End

    It 'is a no-op when container is running'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo "running"; return 0; fi
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      When call cleanup_stale_container
      The output should eq ''
      The status should be success
    End

    It 'is a no-op when container is exited (stopped via compose stop)'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo "exited"; return 0; fi
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      When call cleanup_stale_container
      The output should eq ''
      The status should be success
    End

    It 'is a no-op when container is paused'
      SANDBOX_NAME="test"
      docker() {
        if [ "$1" = "inspect" ]; then echo "paused"; return 0; fi
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      When call cleanup_stale_container
      The output should eq ''
      The status should be success
    End

    It 'calls compose down when container is in dead state'
      SANDBOX_NAME="test"
      QUIET=0
      downed=false
      docker() {
        case "$1" in
          inspect) echo "dead"; return 0 ;;
          compose)
            shift
            # skip -p <project> flag added by cleanup_stale_container
            if [ "$1" = "-p" ]; then shift; shift; fi
            while [ "$1" = "-f" ]; do shift; shift; done
            if [ "$1" = "down" ]; then downed=true; fi
            ;;
        esac
      }
      COMPOSE_FILES="-f docker-compose.yaml"
      When call cleanup_stale_container
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'Cleaning up stale container'
      The variable downed should eq true
    End

    It 'falls back to docker rm -f when compose down fails'
      SANDBOX_NAME="test"
      QUIET=0
      removed=false
      docker() {
        case "$1" in
          inspect) echo "dead"; return 0 ;;
          compose)
            shift
            # skip -p <project> flag added by cleanup_stale_container
            if [ "$1" = "-p" ]; then shift; shift; fi
            while [ "$1" = "-f" ]; do shift; shift; done
            if [ "$1" = "down" ]; then return 1; fi
            ;;
          rm) export removed=true ;;
        esac
      }
      export COMPOSE_FILES="-f docker-compose.yaml"
      When call cleanup_stale_container
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include 'Cleaning up stale container'
      The variable removed should eq true
    End
  End

  Describe 'reset_firewall_handshake()'
    # Regression coverage for followup 2ST6
    # (plan/phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md):
    # clears the previous lifecycle's expected-token/applied/applied-ipv6
    # files from the firewall-handshake named volume before either container
    # of the ai-sandbox/firewall-init pair starts, closing the stale-token
    # restart race (see plan/notes/root-cause-analysis.md).
    # reset_firewall_handshake()'s own docker invocations are deliberately
    # silenced (>/dev/null 2>&1, best-effort plumbing) at their call sites,
    # so a docker() stub that logs via printf/echo to stdout would have its
    # output swallowed by that same redirection and assert vacuously. Every
    # example below instead records invocations into a CALL_LOG variable --
    # a plain variable assignment inside the stub, which redirection does
    # not touch -- mirroring the CALL_LOG technique used by the do_create()
    # ordering regression test below.
    It 'is a no-op (no docker run invocation) when the volume does not exist'
      COMPOSE_PROJECT="ai-sandbox-test"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$1 "
        case "$1" in
          volume) return 1 ;;
          run) return 0 ;;
        esac
      }
      When call reset_firewall_handshake
      The status should be success
      The variable CALL_LOG should eq 'volume '
    End

    It 'does not create the volume as a side effect of checking it'
      COMPOSE_PROJECT="ai-sandbox-test"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          volume) return 1 ;;
        esac
      }
      When call reset_firewall_handshake
      The status should be success
      The variable CALL_LOG should eq 'volume inspect ai-sandbox-test_firewall-handshake ## '
    End

    It 'issues the clearing docker run with -u root, the volume mount, and the four target files when the volume exists'
      COMPOSE_PROJECT="ai-sandbox-test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:abc123"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          volume) return 0 ;;
          run) return 0 ;;
        esac
      }
      When call reset_firewall_handshake
      The status should be success
      The variable CALL_LOG should include 'volume inspect ai-sandbox-test_firewall-handshake'
      The variable CALL_LOG should include 'run --rm -u root --entrypoint sh -v ai-sandbox-test_firewall-handshake:/var/lib/ai-sandbox-firewall ai-sandbox:abc123'
      # shellcheck disable=SC2016 # these are literal expected substrings of the throwaway container's own sh -c script, not expressions to expand here
      The variable CALL_LOG should include '"$1/expected-token"'
      # shellcheck disable=SC2016
      The variable CALL_LOG should include '"$1/applied"'
      # shellcheck disable=SC2016
      The variable CALL_LOG should include '"$1/applied-ipv6"'
      # shellcheck disable=SC2016 # the cont-init-chain completion marker (followup fFSX, docker/rootfs/etc/cont-init.d/12-mark-boot-complete)
      The variable CALL_LOG should include '"$1/boot-complete"'
    End

    It 'derives the mounted marker directory from AI_SANDBOX_FIREWALL_MARKER_DIR when set'
      COMPOSE_PROJECT="ai-sandbox-test"
      AI_SANDBOX_IMAGE_TAG="ai-sandbox:abc123"
      AI_SANDBOX_FIREWALL_MARKER_DIR="/custom/marker/dir"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          volume) return 0 ;;
          run) return 0 ;;
        esac
      }
      When call reset_firewall_handshake
      The variable CALL_LOG should include '-v ai-sandbox-test_firewall-handshake:/custom/marker/dir'
    End

    It 'does not abort and warns on stderr when the docker run step fails (best-effort)'
      COMPOSE_PROJECT="ai-sandbox-test"
      SANDBOX_NAME="test"
      docker() {
        case "$1" in
          volume) return 0 ;;
          run) return 1 ;;
        esac
      }
      When call reset_firewall_handshake
      The status should be success
      The stderr should include 'warn:'
    End
  End

  Describe 'wait_for_container_ready() (followup fFSX)'
    # Blocks every up-d launcher path (start/enter, create, fix-ssh) until
    # THIS boot's cont-init.d chain has finished, by polling
    # docker/rootfs/etc/cont-init.d/12-mark-boot-complete's marker on the
    # firewall-handshake volume via a root `docker exec`. sleep() is stubbed
    # to a no-op in every example below so the (fast, deterministic) polling
    # loop runs to completion without actually waiting in real time; a
    # side-channel counter/CALL_LOG variable (same technique
    # reset_firewall_handshake()'s own tests above use) proves how many
    # times the loop actually iterated.
    #
    # As of followup task 005 (security-001 hardening), every example whose
    # `docker()` mock lets the marker be seen as present must also stub
    # `docker inspect -f '{{.State.StartedAt}}'` and the `_boot_complete_
    # marker_is_current()` combined existence+freshness exec (`docker exec
    # ... sh -c ...`) or the wait will never see a "fresh" marker and will
    # poll out the full timeout instead of returning success. Followup HgH0
    # folded the marker's `test -f` and its freshness check into that single
    # `sh -c` exec (previously two separate `docker exec` calls per
    # iteration -- a bare `test -f` plus a distinguishable-by-$5 freshness
    # exec); `$5` is always `sh` now, since there is no longer a standalone
    # `test -f` exec to distinguish it from.
    It 'returns success immediately when the marker is already present and fresh (idempotent start/enter)'
      SANDBOX_NAME="test"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          inspect) printf '2024-01-15T10:30:00.000000000Z\n' ;;
          exec)
            case "$5" in
              sh) return 0 ;;  # marker present and mtime at/after StartedAt: fresh
            esac
            ;;
        esac
      }
      sleep() { CALL_LOG="${CALL_LOG}SLEEP ## "; }
      When call wait_for_container_ready
      The status should be success
      The variable CALL_LOG should include 'exec -u root ai-sandbox-test sh -c'
      The variable CALL_LOG should include '/var/lib/ai-sandbox-firewall/boot-complete'
      # The `docker inspect` StartedAt call itself is invoked via `$(...)`
      # command substitution (wait_for_container_ready()'s own `started_at=
      # "$(docker inspect ...)"`), which forks a subshell -- this mock's
      # CALL_LOG append is therefore invisible back in the parent shell for
      # that one call (a bash subshell-visibility artifact of this mocking
      # technique, not a production behavior difference: a real `docker`
      # subprocess's stdout is captured by `$(...)` exactly the same either
      # way). Asserting the StartedAt value shows up as an argument to the
      # single existence+freshness exec below is the observable proxy for
      # "inspect ran and its output was plumbed through".
      The variable CALL_LOG should include '2024-01-15T10:30:00.000000000Z'
      The variable CALL_LOG should include 'stat -c %Y'
      The variable CALL_LOG should not include 'SLEEP'
    End

    It 'derives the polled marker path from AI_SANDBOX_FIREWALL_MARKER_DIR when set'
      SANDBOX_NAME="test"
      AI_SANDBOX_FIREWALL_MARKER_DIR="/custom/marker/dir"
      CALL_LOG=""
      docker() {
        CALL_LOG="${CALL_LOG}$* ## "
        case "$1" in
          inspect) printf '2024-01-15T10:30:00.000000000Z\n' ;;
          exec)
            case "$5" in
              sh) return 0 ;;
            esac
            ;;
        esac
      }
      When call wait_for_container_ready
      The status should be success
      The variable CALL_LOG should include 'ai-sandbox-test sh -c'
      The variable CALL_LOG should include '/custom/marker/dir/boot-complete'
      The variable CALL_LOG should include 'stat -c %Y'
    End

    It 'treats a marker mtime before this boot'"'"'s StartedAt as not-yet-present and keeps polling instead of returning success (security-001, followup task 005)'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=2
      sleep_calls=0
      sleep() { sleep_calls=$((sleep_calls + 1)); }
      docker() {
        case "$1" in
          inspect)
            case "$3" in
              *StartedAt*) printf '2024-01-15T10:30:00.000000000Z\n' ;;
              *Status*) printf 'running\n' ;;
            esac
            ;;
          exec)
            case "$5" in
              # The single combined existence+freshness exec (followup HgH0)
              # always reports "not current" -- indistinguishable, by
              # design, from the marker being absent outright: a marker
              # present throughout the wait but whose mtime is always before
              # StartedAt must poll exactly like a still-missing marker.
              sh) return 1 ;;
            esac
            ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      The stderr should include 'timed out after 2s'
      The stderr should not include 'stopped while it was still initializing'
      The variable sleep_calls should eq 2
    End

    It 'accepts the marker only once a fresh one appears, after previously-stale polls (unit substitute for the security-001 Compose-recreate reproduction: red-then-green against the pre-fix code, which would instead return success on the very first, still-stale check)'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=10
      sleep_calls=0
      sleep() { sleep_calls=$((sleep_calls + 1)); }
      attempt=0
      docker() {
        case "$1" in
          inspect)
            case "$3" in
              *StartedAt*) printf '2024-01-15T10:30:00.000000000Z\n' ;;
              *Status*) printf 'running\n' ;;
            esac
            ;;
          exec)
            case "$5" in
              # Simulates the security-001 scenario: a Compose recreate
              # running_config_matches() does not detect leaves the
              # PREVIOUS boot's marker on the volume (present immediately
              # and throughout), but its mtime only catches up to this
              # (new) boot's StartedAt on the third combined
              # existence+freshness check (followup HgH0) -- once this
              # boot's own 12-mark-boot-complete has actually run.
              sh)
                attempt=$((attempt + 1))
                [ "${attempt}" -ge 3 ]
                ;;
            esac
            ;;
        esac
      }
      When call wait_for_container_ready
      The status should be success
      The variable sleep_calls should eq 2
      The variable attempt should eq 3
    End

    It 'returns failure immediately, naming the likely cause, when the container stops mid-wait'
      SANDBOX_NAME="test"
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) return 1 ;;
        esac
      }
      sleep() { :; }
      When call wait_for_container_ready
      The status should be failure
      The stderr should include "sandbox 'test' stopped while it was still initializing"
      The stderr should include 'egress firewall could not be confirmed'
      The stderr should include 'docker logs ai-sandbox-test'
    End

    It 'keeps polling (does not report "stopped") while the container is still running'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=2
      sleep_calls=0
      sleep() { sleep_calls=$((sleep_calls + 1)); }
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) printf 'running\n' ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      The stderr should not include 'stopped while it was still initializing'
      The stderr should include 'timed out after 2s'
      The variable sleep_calls should eq 2
    End

    It 'is overridable via AI_SANDBOX_START_READY_TIMEOUT and names the override in the timeout error'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=1
      sleep() { :; }
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) printf 'running\n' ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      The stderr should include 'timed out after 1s'
      The stderr should include 'AI_SANDBOX_START_READY_TIMEOUT=<seconds>'
    End

    It 'defaults the timeout to 300s when AI_SANDBOX_START_READY_TIMEOUT is unset'
      SANDBOX_NAME="test"
      unset AI_SANDBOX_START_READY_TIMEOUT
      sleep_calls=0
      sleep() { sleep_calls=$((sleep_calls + 1)); }
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) printf 'running\n' ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      The stderr should include 'timed out after 300s'
      The variable sleep_calls should eq 300
    End

    It 'emits a progress line once the wait has run for about a second, when not QUIET'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=2
      QUIET=0
      sleep() { :; }
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) printf 'running\n' ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      # qecho() writes to stderr, not stdout (followup DfUj).
      The error should include "Waiting for 'test' to finish initializing"
      The stderr should include 'timed out after 2s'
    End

    It 'stays silent (no progress line) under QUIET=1 while waiting'
      SANDBOX_NAME="test"
      AI_SANDBOX_START_READY_TIMEOUT=2
      QUIET=1
      sleep() { :; }
      docker() {
        case "$1" in
          exec) return 1 ;;
          inspect) printf 'running\n' ;;
        esac
      }
      When call wait_for_container_ready
      The status should be failure
      The output should not include 'Waiting for'
      The stderr should include 'timed out after 2s'
    End
  End

  Describe 'list_instances()'
    It 'emits rows for managed containers'
      docker() {
        if [ "$1" = "ps" ]; then
          printf 'foo\trunning\tbase,docker\n'
          printf 'bar\texited\tbase\n'
          return 0
        fi
      }
      When call list_instances
      The output should include 'foo'
      The output should include 'bar'
      The status should be success
    End

    It 'emits nothing when no managed containers exist'
      docker() { return 0; }
      When call list_instances
      The output should eq ''
      The status should be success
    End

    It 'passes a presence-only ai.sandbox.instance filter, excluding the firewall-init sidecar (regression: followup 5bp3(b))'
      # docker/scripts/assemble-dockerfile.sh bakes LABEL
      # ai.sandbox.managed="true" directly into the image, so every
      # container started from it -- including the firewall-init sidecar,
      # which declares no labels: block of its own -- carries
      # ai.sandbox.managed=true and matches the first --filter alone.
      # ai.sandbox.instance is set only by the ai-sandbox service's own
      # compose labels: block, so it's the second --filter (presence-only,
      # no "=value") that actually excludes the sidecar's row. Asserting on
      # the argv passed to docker, rather than trying to emulate Docker's own
      # filter semantics in this stub, keeps the test tied to the fix.
      #
      # Logged to a file, not a variable: list_instances() pipes docker's
      # output through `| sort`, which runs the left side of the pipe (and
      # therefore this docker() stub) in a subshell, so a plain variable
      # assignment inside it would not survive back to this example.
      LIST_CALL_LOG="$(mktemp)"
      docker() {
        printf '%s\n' "$*" >> "${LIST_CALL_LOG}"
        if [ "$1" = "ps" ]; then
          printf 'foo\trunning\tbase\n'
          return 0
        fi
      }
      When call list_instances
      The status should be success
      The output should include 'foo'
      The contents of file "${LIST_CALL_LOG}" should include '--filter label=ai.sandbox.managed=true'
      The contents of file "${LIST_CALL_LOG}" should include '--filter label=ai.sandbox.instance'
      rm -f "${LIST_CALL_LOG}"
    End
  End

  Describe 'ensure_clean_slate_credentials()'
    # Silence informational output — qecho is defined in the rollup but we
    # override it here to keep test output clean.
    qecho() { :; }

    KEYCHAIN_CREDS='{"claudeAiOauth":{"accessToken":"keychain-tok","refreshToken":"keychain-ref","expiresAt":9999999999000}}'
    FILE_CREDS='{"claudeAiOauth":{"accessToken":"file-tok","refreshToken":"file-ref","expiresAt":9999999999000}}'

    setup() {
      CREDS_HOME="$(mktemp -d)"
      mkdir -p "${CREDS_HOME}/.claude"
      ORIG_HOME="${HOME}"
      HOME="${CREDS_HOME}"
      unset AI_SANDBOX_CREDENTIALS_JSON_B64
    }
    cleanup() {
      rm -rf "${CREDS_HOME}"
      HOME="${ORIG_HOME}"
      unset AI_SANDBOX_CREDENTIALS_JSON_B64
    }
    Before 'setup'
    After 'cleanup'

    # Helper: call ensure_clean_slate_credentials and decode the access token from
    # the exported env var to prove which credential source was used.
    decode_access_token() {
      ensure_clean_slate_credentials
      printf '%s' "${AI_SANDBOX_CREDENTIALS_JSON_B64}" | base64 -d \
        | jq -r '.claudeAiOauth.accessToken'
    }

    Describe 'on macOS'
      uname() { printf 'Darwin\n'; }

      Describe 'when Keychain has valid credentials'
        setup_keychain() {
          _hex_creds=$(printf '%s' "${KEYCHAIN_CREDS}" | xxd -p | tr -d '\n')
          # shellcheck disable=SC2317 # called indirectly by ensure_clean_slate_credentials
          security() { printf '%s' "${_hex_creds}"; return 0; }
        }
        Before 'setup_keychain'

        It 'exports AI_SANDBOX_CREDENTIALS_JSON_B64'
          When call ensure_clean_slate_credentials
          The status should be success
          The variable AI_SANDBOX_CREDENTIALS_JSON_B64 should be present
        End

        It 'uses Keychain credentials even when a credentials file also exists'
          printf '%s' "${FILE_CREDS}" > "${HOME}/.claude/.credentials.json"
          When call decode_access_token
          The output should eq 'keychain-tok'
          The status should be success
        End
      End

      Describe 'when Keychain is unavailable but credentials file exists (fallback)'
        setup_file_fallback() {
          # shellcheck disable=SC2317
          security() { return 1; }
          printf '%s' "${FILE_CREDS}" > "${HOME}/.claude/.credentials.json"
        }
        Before 'setup_file_fallback'

        It 'exports AI_SANDBOX_CREDENTIALS_JSON_B64 from the file'
          When call ensure_clean_slate_credentials
          The status should be success
          The variable AI_SANDBOX_CREDENTIALS_JSON_B64 should be present
        End

        It 'uses the file credentials'
          When call decode_access_token
          The output should eq 'file-tok'
          The status should be success
        End
      End

      Describe 'when neither Keychain nor credentials file is available'
        setup_none() {
          # shellcheck disable=SC2317
          security() { return 1; }
        }
        Before 'setup_none'

        It 'returns success with a warning on stderr'
          When call ensure_clean_slate_credentials
          The status should be success
          The stderr should include 'warn:'
        End

        It 'does not export AI_SANDBOX_CREDENTIALS_JSON_B64'
          When call ensure_clean_slate_credentials
          The stderr should include 'warn:'
          The variable AI_SANDBOX_CREDENTIALS_JSON_B64 should be undefined
        End
      End
    End

    Describe 'on Linux'
      uname() { printf 'Linux\n'; }

      It 'exports AI_SANDBOX_CREDENTIALS_JSON_B64 from the credentials file'
        printf '%s' "${FILE_CREDS}" > "${HOME}/.claude/.credentials.json"
        When call ensure_clean_slate_credentials
        The status should be success
        The variable AI_SANDBOX_CREDENTIALS_JSON_B64 should be present
      End

      It 'emits a warning when the credentials file is missing'
        When call ensure_clean_slate_credentials
        The status should be success
        The stderr should include 'warn:'
      End

      It 'does not export AI_SANDBOX_CREDENTIALS_JSON_B64 when file is missing'
        When call ensure_clean_slate_credentials
        The stderr should include 'warn:'
        The variable AI_SANDBOX_CREDENTIALS_JSON_B64 should be undefined
      End
    End
  End

  Describe 'command dispatch: exec/passthrough branches with empty ARGS (regression: unbound variable under set -u)'
    # The user-exec/root-exec/generic-passthrough branches live in src/index.sh's
    # top-level command-dispatch chain, which only runs when the script is
    # executed as a process -- `Include`-based sourcing (used by every other
    # example in this file) short-circuits at `${__SOURCED__:+return}` before
    # reaching it. So these run the real built bin/ai-sandbox.sh via `When run
    # script`, invoked by path (not `bash bin/ai-sandbox.sh`) so its own
    # `#!/bin/bash` shebang resolves to the system bash -- 3.2 on macOS, the
    # version whose `set -u` throws "unbound variable" on `"${ARGS[@]}"` when
    # ARGS has zero elements. `docker` is stubbed on PATH; every other tool
    # invoked along the way (node profile-installer.js, jq, assemble-dockerfile.sh,
    # git) is real and side-effect-free (no network, no containers).
    setup() {
      DISPATCH_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${DISPATCH_WORK_DIR}/cache"
      DISPATCH_MOCK_BIN="${DISPATCH_WORK_DIR}/mockbin"
      mkdir -p "${DISPATCH_MOCK_BIN}"
      DISPATCH_DOCKER_LOG="${DISPATCH_WORK_DIR}/docker_calls.log"
      : > "${DISPATCH_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG
      cat > "${DISPATCH_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  # exec_shim_label_state() (src/utils.sh) reads the image's
  # ai.sandbox.exec-shim label -- whose value is the shim's protocol version
  # -- to decide whether the exec signal shim can be relied on. Report it
  # from DISPATCH_EXEC_SHIM_LABEL so the default here is
  # the normal (shim-capable) path, and the stale-container example below can
  # blank it to exercise the pre-shim-image fallback. Every other inspect
  # keeps the original "no such container" answer.
  inspect)
    if [[ "$*" == *"ai.sandbox.exec-shim"* ]]; then
      printf '%s\n' "${DISPATCH_EXEC_SHIM_LABEL}"
      exit 0
    fi
    exit 1
    ;;
  # resolve_name_kind()'s instance_exists() check queries `docker ps -a
  # --filter name=^ai-sandbox-<name>$ --format {{.Names}}`; echo the
  # matching container name so "dispatchtest" resolves as SANDBOX_NAME_KIND=
  # instance and Phase 3.5's verb-gating doesn't reject it (see
  # plan/followups.yaml entry rUS7).
  ps) echo "ai-sandbox-dispatchtest"; exit 0 ;;
  # The shimmed exec's own exit status, so the end-to-end status-propagation
  # example below can pin a non-zero code through index.sh's `set -e`.
  compose)
    if [[ "$*" == *"sandbox-exec-shim"* ]]; then exit "${DISPATCH_SHIM_EXEC_STATUS:-0}"; fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${DISPATCH_MOCK_BIN}/docker"
      export PATH="${DISPATCH_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      export DISPATCH_EXEC_SHIM_LABEL=2
      export DISPATCH_SHIM_EXEC_STATUS=0
      # Exported-but-empty, not `unset`: bash 3.2 (the shebang the dispatched
      # script actually execs under) defaults an absent $TERM to "dumb" at
      # shell start-up (verified empirically against /bin/bash), so a
      # genuinely absent $TERM can never survive the exec boundary into the
      # dispatched script anyway. Pinning it here keeps every example in this
      # Describe deterministic regardless of the invoking shell's own TERM
      # (e.g. an ambient `-e TERM=...` would otherwise land between `exec -u
      # ...` and `ai-sandbox` and break substring assertions that don't
      # expect it); the TERM-forwarding examples below override it per-case.
      export TERM=
    }
    cleanup() {
      rm -rf "${DISPATCH_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'dispatches the generic passthrough branch without an unbound-variable error when no extra ARGS are given (regression: bare "<name> down")'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest down
      The status should be success
      The output should eq ''
      The stderr should not include 'unbound variable'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
    End

    It 'dispatches user-exec without an unbound-variable error when no trailing command args are given'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec
      The status should be success
      The output should eq ''
      The stderr should not include 'unbound variable'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'exec -u'
    End

    It 'dispatches root-exec without an unbound-variable error when no trailing command args are given'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest root-exec
      The status should be success
      The output should eq ''
      The stderr should not include 'unbound variable'
      The contents of file "${DISPATCH_DOCKER_LOG}" should match pattern "*exec -u root -e AI_SANDBOX_EXEC_PID_FILE=* ai-sandbox /usr/local/bin/sandbox-exec-shim*"
    End

    # The two examples below still prove the original property -- the caller's
    # trailing ARGS reach the exec'd command line byte-for-byte, with nothing
    # consumed or reordered by ai-sandbox -- but now assert it *after* the
    # signal shim token, which phase-06 task 004 interposes between the
    # `ai-sandbox` service name and the caller's argv. The pid-file token
    # rides `-e` rather than an argv slot precisely so this stays true.
    It 'still forwards trailing ARGS to user-exec unchanged, immediately after the shim token (regression: the empty-array guard must not break the non-empty case)'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec echo hi
      The status should be success
      The output should eq ''
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'exec -u'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'ai-sandbox /usr/local/bin/sandbox-exec-shim echo hi'
    End

    It 'still forwards trailing ARGS to root-exec unchanged, immediately after the shim token (regression: the empty-array guard must not break the non-empty case)'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest root-exec echo hi
      The status should be success
      The output should eq ''
      The contents of file "${DISPATCH_DOCKER_LOG}" should match pattern "*exec -u root -e AI_SANDBOX_EXEC_PID_FILE=* ai-sandbox /usr/local/bin/sandbox-exec-shim echo hi*"
    End

    It 'passes the per-invocation pid-file token as an -e flag ahead of the service name (phase-06 task 004)'
      # The token must land on the tmpfs the shim writes into
      # (/run/ai-sandbox/exec-pids, docker/docker-compose.yaml) and must
      # precede `ai-sandbox`, exactly like the -e TERM flag task 002 added.
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec echo hi
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should match pattern "*exec -u * -e AI_SANDBOX_EXEC_PID_FILE=/run/ai-sandbox/exec-pids/* ai-sandbox *"
    End

    It 'propagates the forwarded commands exit status out of the wrapper (phase-06 task 004)'
      # End-to-end guard on the `set -e` interaction: forward_exec() now sits
      # between index.sh and the compose exec, waits on a backgrounded client,
      # and returns its status -- the wrapper must exit with that code, not 0
      # and not 128+sig.
      export DISPATCH_SHIM_EXEC_STATUS=7
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec some-command
      The status should eq 7
      The stderr should not include 'unbound variable'
    End

    It 'falls back to a direct exec with a warning when the container predates the exec shim (phase-06 task 004)'
      # A pre-shim image carries no ai.sandbox.exec-shim label. Forwarding is
      # impossible there, so the command must still run -- unshimmed, and
      # without the signal traps, which could not deliver anything and would
      # instead swallow the SIGTERM that currently aborts the wrapper.
      export DISPATCH_EXEC_SHIM_LABEL=
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec echo hi
      The status should be success
      The stderr should include 'image built before the exec signal shim'
      The stderr should include "Run 'ai-sandbox dispatchtest build'"
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'ai-sandbox echo hi'
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include 'sandbox-exec-shim'
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include 'AI_SANDBOX_EXEC_PID_FILE'
    End

    It 'forwards the callers TERM into user-exec when set (regression: TERM forwarding, phase-06 task 002)'
      export TERM=xterm-256color
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'exec -u'
      The contents of file "${DISPATCH_DOCKER_LOG}" should match pattern "*-e TERM=xterm-256color -e AI_SANDBOX_EXEC_PID_FILE=* ai-sandbox *"
    End

    It 'omits -e TERM from user-exec when the caller has no TERM (regression: TERM forwarding, phase-06 task 002)'
      # Exported-but-empty, not `unset` -- bash 3.2 (the shebang this script
      # actually execs under) defaults an absent $TERM to "dumb" at shell
      # start-up (verified empirically against /bin/bash), so a genuinely
      # absent $TERM can never survive the exec boundary into the dispatched
      # script; empty-string $TERM is the reachable "no TERM" case the
      # term_forward_args() helper actually degrades for.
      export TERM=
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest user-exec
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'exec -u'
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include '-e TERM='
    End

    It 'forwards the callers TERM into root-exec when set (regression: TERM forwarding, phase-06 task 002)'
      export TERM=xterm-256color
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest root-exec
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should match pattern "*exec -u root -e TERM=xterm-256color -e AI_SANDBOX_EXEC_PID_FILE=* ai-sandbox *"
    End

    It 'omits -e TERM from root-exec when the caller has no TERM (regression: TERM forwarding, phase-06 task 002)'
      # See the user-exec TERM-unset example above for why this uses an
      # exported-but-empty $TERM rather than `unset`.
      export TERM=
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest root-exec
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'exec -u root -e AI_SANDBOX_EXEC_PID_FILE='
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include '-e TERM='
    End

    It 'forwards the unrecognized verb word itself as the docker compose subcommand (regression: CMD dropped from the fall-through arm)'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest logs -f
      The status should be success
      The output should eq ''
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'logs -f'
    End
  End

  Describe 'plugin safety preflight sees profile-declared plugins through the real index.sh path (followup Z07k)'
    # check_plugin_safety runs in src/index.sh before the AI_SANDBOX_* exports, so
    # this runs the real built script (`When run script`) with a profile that
    # declares the bare name `claude-mem`, which must resolve to the denylisted
    # key claude-mem@thedotmack and classify `denied`. The preflight is skipped
    # under a non-canonical $HOME (macOS), so $HOME is left real; `ps` is stubbed
    # so the live-writer set is deterministic, and `docker` is stubbed so no
    # container work happens. If the host already loads claude-mem itself the
    # example cannot tell the two paths apart, so it skips.
    host_loads_claude_mem() {
      grep -qs '"claude-mem@' "${HOME}/.claude/settings.json" "${HOME}/.claude/settings.local.json" "${HOME}/.claude/plugins/installed_plugins.json"
    }
    setup() {
      PSF_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${PSF_WORK_DIR}/cache"
      export XDG_CONFIG_HOME="${PSF_WORK_DIR}/config"
      mkdir -p "${XDG_CONFIG_HOME}/ai-sandbox/profiles" "${PSF_WORK_DIR}/mockbin"
      cat > "${XDG_CONFIG_HOME}/ai-sandbox/profiles/psftest.yaml" <<'PROFILE'
metadata:
  name: psftest
  version: "1.0.0"
  description: "declares a bare denylisted plugin name"
plugins:
  - claude-mem
PROFILE
      cat > "${PSF_WORK_DIR}/mockbin/docker" <<'MOCK_DOCKER'
#!/bin/bash
case "$1" in
  inspect) exit 1 ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      cat > "${PSF_WORK_DIR}/mockbin/ps" <<'MOCK_PS'
#!/bin/bash
[ -z "${PSF_FAKE_CLAUDE:-}" ] || printf '%s\n' "${PSF_FAKE_CLAUDE}"
exit 0
MOCK_PS
      chmod +x "${PSF_WORK_DIR}/mockbin/docker" "${PSF_WORK_DIR}/mockbin/ps"
      export PATH="${PSF_WORK_DIR}/mockbin:${PATH}"
      unset AI_SANDBOX_SKIP_PLUGIN_CHECK AI_SANDBOX_PLUGINS
      export PSF_FAKE_CLAUDE=""
      export TERM=
    }
    cleanup() {
      rm -rf "${PSF_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'flags the profile-declared bare claude-mem as denied (warning) when no host writer is live'
      Skip if 'the host already loads claude-mem' host_loads_claude_mem
      When run script "$PWD/bin/ai-sandbox.sh" instances create psfbox --profile psftest
      The stderr should include 'Flagged items:'
      The stderr should include 'claude-mem (denied)'
      The stderr should not include 'ERROR: a denylisted plugin is loaded'
      # Past the preflight the stubbed docker never becomes ready; all that matters
      # here is that the run was not refused (exit 3).
      The status should not eq 3
    End

    It 'refuses (exit 3) a profile-declared bare claude-mem when a host claude is live'
      Skip if 'the host already loads claude-mem' host_loads_claude_mem
      export PSF_FAKE_CLAUDE="4242 claude"
      When run script "$PWD/bin/ai-sandbox.sh" instances create psfbox --profile psftest
      The status should eq 3
      The stderr should include 'ERROR: a denylisted plugin is loaded and a host process is a live writer'
      The stderr should include 'claude-mem (denied)'
    End
  End

  Describe 'command dispatch: teardown commands survive an unresolvable restored profile (regression: profile-restore hard-failure on teardown commands)'
    # End-to-end regression coverage for task doc requirement 1
    # (plan/phase-01-fix-orphaned-sidecar-teardown/002-fix-review-regressions.md):
    # the graceful-degradation fix lives in restore_saved_config()'s runtime
    # call to profile_exists()/PROFILE_JSON assembly, which only fully
    # exercises end to end when the real bin/profile-installer.js gets
    # invoked with the (now-filtered) PROFILES array -- so this runs the real
    # built script via `When run script`, same convention and rationale as
    # the "command dispatch: exec/passthrough branches" Describe block above.
    # `docker inspect ... ai.sandbox.config` is mocked to return a persisted
    # config recording a profile name ("ghost-profile") that does not exist
    # anywhere under this repo's real profiles/ tree -- simulating a profile
    # that was valid at `create` time but has since been deleted/renamed.
    # Without the fix, bin/profile-installer.js's loadProfile() would die()
    # on "ghost-profile" and src/index.sh's `|| exit $?` would abort before
    # CMD dispatch, so `delete` would never reach `docker compose ... down`.
    setup() {
      DISPATCH_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${DISPATCH_WORK_DIR}/cache"
      DISPATCH_MOCK_BIN="${DISPATCH_WORK_DIR}/mockbin"
      mkdir -p "${DISPATCH_MOCK_BIN}"
      DISPATCH_DOCKER_LOG="${DISPATCH_WORK_DIR}/docker_calls.log"
      : > "${DISPATCH_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG
      # Persisted ai.sandbox.config label: profiles=["ghost-profile"], a name
      # that does not resolve to any file under ./profiles,
      # ${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/profiles, or this repo's
      # bundled profiles/ dir.
      config_json='{"version":1,"profiles":["ghost-profile"],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}'
      config_b64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      export DISPATCH_CONFIG_B64="${config_b64}"
      cat > "${DISPATCH_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-dispatchtest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"State.Status"* ]]; then
      # Reported as exited (not running) so delete/stop/clean skip the
      # interactive confirm_stop_running() prompt.
      echo "exited"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${DISPATCH_MOCK_BIN}/docker"
      export PATH="${DISPATCH_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
    }
    cleanup() {
      rm -rf "${DISPATCH_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'lets delete (no --profile flag) succeed with a warning instead of hard-aborting on an unresolvable restored profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest delete
      The status should be success
      The stderr should include "dropping restored profile 'ghost-profile'"
      # No stdout confirmation-text assertion here: QUIET defaults to 1 for
      # delete/stop/clean/fix-ssh (src/options.sh parse_options() Phase 5),
      # so the qecho'd "deleted."/"stopped"/"confirmed."/SSH_AUTH_SOCK lines
      # legitimately never print under this scenario. The regression this
      # Describe block protects (profile-restore hard-failure aborting
      # teardown commands before CMD dispatch) is instead caught by "The
      # status should be success" above (a hard-abort would exit non-zero)
      # and the docker-invocation-log assertions below (a hard-abort would
      # never reach `docker compose ... down/stop`).
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' down'
    End

    It 'lets stop (no --profile flag) succeed with a warning instead of hard-aborting on an unresolvable restored profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest stop
      The status should be success
      The stderr should include "dropping restored profile 'ghost-profile'"
      # See the "lets delete ..." example above for why there is no stdout
      # confirmation-text assertion here (QUIET defaults to 1 for this verb).
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' stop'
    End

    It 'lets clean (no --profile flag) succeed with a warning instead of hard-aborting on an unresolvable restored profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest clean
      The status should be success
      # See the "lets delete ..." example above for why there is no stdout
      # confirmation-text assertion here (QUIET defaults to 1 for this verb).
      The stderr should include "dropping restored profile 'ghost-profile'"
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' down'
    End
  End

  Describe 'command dispatch: dropped custom profile that provided the docker capability does not orphan the sidecar (regression: EFFECTIVE_PROXY label fallback, phase-01/003)'
    # End-to-end regression coverage for task doc requirement 1
    # (plan/phase-01-fix-orphaned-sidecar-teardown/003-fix-capability-loss-on-profile-drop.md).
    # Same setup as the "teardown commands survive an unresolvable restored
    # profile" Describe block above (restore_saved_config() drops
    # "ghost-profile", falling back to the default [base, mirror]
    # composition, which has no docker capability), but here the container's
    # persisted ai.sandbox.docker-proxy label is also mocked as "true" --
    # recording that the instance *was* created with the docker capability
    # via that now-unresolvable profile. Without this task's fix,
    # EFFECTIVE_PROXY silently recomputes to false and COMPOSE_FILES omits
    # docker-compose.proxy.yaml, leaving the docker-socket-proxy sidecar
    # orphaned (delete/clean) or left running (stop) -- the same bug class
    # task 001 fixed, reintroduced in this narrower scenario.
    setup() {
      DISPATCH_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${DISPATCH_WORK_DIR}/cache"
      DISPATCH_MOCK_BIN="${DISPATCH_WORK_DIR}/mockbin"
      mkdir -p "${DISPATCH_MOCK_BIN}"
      DISPATCH_DOCKER_LOG="${DISPATCH_WORK_DIR}/docker_calls.log"
      : > "${DISPATCH_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG
      # Persisted ai.sandbox.config label: profiles=["ghost-profile"], a name
      # that does not resolve to any file under ./profiles,
      # ${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/profiles, or this repo's
      # bundled profiles/ dir -- so it gets dropped, and PROFILES falls back
      # to the default [base, mirror] composition (no docker capability).
      config_json='{"version":1,"profiles":["ghost-profile"],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}'
      config_b64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      export DISPATCH_CONFIG_B64="${config_b64}"
      cat > "${DISPATCH_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-dispatchtest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"docker-proxy"* ]]; then
      # Instance was created with the docker capability (via the
      # now-dropped "ghost-profile"); the label persists independent of
      # whether that profile still resolves.
      echo "true"
    elif [[ "$*" == *"State.Status"* ]]; then
      # Reported as exited (not running) so delete/stop/clean skip the
      # interactive confirm_stop_running() prompt.
      echo "exited"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${DISPATCH_MOCK_BIN}/docker"
      export PATH="${DISPATCH_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
    }
    cleanup() {
      rm -rf "${DISPATCH_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'includes docker-compose.proxy.yaml in the down call for delete (no --profile flag) despite the dropped profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest delete
      The status should be success
      The stderr should include "dropping restored profile 'ghost-profile'"
      # No stdout confirmation-text assertion here: QUIET defaults to 1 for
      # delete/stop/clean (src/options.sh parse_options() Phase 5), so the
      # qecho'd "deleted."/"stopped"/"confirmed." lines legitimately never
      # print under this scenario. This test's regression (dropped profile
      # silently losing the docker capability and orphaning the sidecar) is
      # caught below by asserting docker-compose.proxy.yaml is present in
      # the actual docker-invocation log.
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'docker-compose.proxy.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' down'
    End

    It 'includes docker-compose.proxy.yaml in the stop call for stop (no --profile flag) despite the dropped profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest stop
      The status should be success
      The stderr should include "dropping restored profile 'ghost-profile'"
      # See the "includes docker-compose.proxy.yaml ... for delete" example
      # above for why there is no stdout confirmation-text assertion here.
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'docker-compose.proxy.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' stop'
    End

    It 'includes docker-compose.proxy.yaml in the down call for clean (no --profile flag) despite the dropped profile'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest clean
      The status should be success
      # See the "includes docker-compose.proxy.yaml ... for delete" example
      # above for why there is no stdout confirmation-text assertion here.
      The stderr should include "dropping restored profile 'ghost-profile'"
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'compose -p ai-sandbox-dispatchtest'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'docker-compose.proxy.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include ' down'
    End
  End

  Describe 'command dispatch: fix-ssh on a clean-slate instance preserves credentials across --force-recreate (regression: fix-ssh clean-slate credential loss)'
    # End-to-end regression coverage for task doc requirement 2
    # (plan/phase-01-fix-orphaned-sidecar-teardown/002-fix-review-regressions.md):
    # the fix lives in src/index.sh's credential-snapshot CMD guard (inline
    # top-level script logic, not a function), so -- same rationale as the
    # other end-to-end Describe blocks in this file -- this runs the real
    # built bin/ai-sandbox.sh via `When run script`.
    #
    # `docker inspect ... ai.sandbox.config` is mocked to return a persisted
    # config recording clean_slate=true (as `create --clean` would save), so
    # restore_saved_config() sets CLEAN_SLATE=true for a bare `fix-ssh` (no
    # --clean flag this run) exactly as should_restore_config()'s broadened
    # trigger (task 001) intends. `security` is shadowed to always fail so
    # the test never touches the real host Keychain; ensure_clean_slate_
    # credentials() then falls back to a fake ~/.claude/.credentials.json
    # planted under a throwaway HOME. `ssh_preflight()`'s SSH_AUTH_SOCK check
    # needs a real, live-but-protocol-silent UNIX socket (a plain `-S` file
    # test isn't enough: ssh-add -l against a dead/unbound socket path exits
    # 2, which fix_ssh() treats as fatal) -- a background Python listener
    # provides one without speaking the ssh-agent protocol (ssh-add exits 1,
    # "communication with agent failed", which ssh_preflight() tolerates).
    #
    # Without the fix, AI_SANDBOX_CREDENTIALS_JSON_B64 is never populated for
    # fix-ssh, so COMPOSE_FILES omits docker-compose.claude-auth.yaml (and,
    # since CLEAN_SLATE=true also skips docker-compose.mirror-claude.yaml),
    # leaving --force-recreate with no credential source at all.
    setup() {
      DISPATCH_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${DISPATCH_WORK_DIR}/cache"
      DISPATCH_MOCK_BIN="${DISPATCH_WORK_DIR}/mockbin"
      mkdir -p "${DISPATCH_MOCK_BIN}"
      DISPATCH_DOCKER_LOG="${DISPATCH_WORK_DIR}/docker_calls.log"
      : > "${DISPATCH_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG
      config_json='{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":true,"marketplaces":[],"plugins":[],"enable_all_plugins":false}'
      config_b64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      export DISPATCH_CONFIG_B64="${config_b64}"
      cat > "${DISPATCH_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-dispatchtest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"StartedAt"* ]]; then
      # wait_for_container_ready()'s freshness check (followup task 005,
      # security-001) needs a non-empty StartedAt to pass its
      # `[ -n "${started_at}" ]` guard; the paired freshness `docker exec
      # ... sh -c ...` call falls through to this mock's catch-all
      # (`*) exit 0` below), so any non-empty value here reads as "fresh".
      echo "2024-01-01T00:00:00.000000000Z"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${DISPATCH_MOCK_BIN}/docker"
      # Shadow `security` so the test never reads the real host Keychain.
      cat > "${DISPATCH_MOCK_BIN}/security" <<'MOCK_SECURITY'
#!/bin/bash
exit 1
MOCK_SECURITY
      chmod +x "${DISPATCH_MOCK_BIN}/security"
      export PATH="${DISPATCH_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1

      DISPATCH_FAKE_HOME="${DISPATCH_WORK_DIR}/home"
      mkdir -p "${DISPATCH_FAKE_HOME}/.claude"
      printf '%s' '{"claudeAiOauth":{"accessToken":"file-tok","refreshToken":"file-ref","expiresAt":9999999999000}}' \
        > "${DISPATCH_FAKE_HOME}/.claude/.credentials.json"
      export HOME="${DISPATCH_FAKE_HOME}"

      DISPATCH_SSH_SOCK="${DISPATCH_WORK_DIR}/agent.sock"
      python3 -c "
import socket, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${DISPATCH_SSH_SOCK}')
s.listen(1)
time.sleep(30)
" &
      DISPATCH_SSH_LISTENER_PID=$!
      # Give the listener a moment to bind before the script under test runs.
      sleep 0.3
      export SSH_AUTH_SOCK="${DISPATCH_SSH_SOCK}"
    }
    cleanup() {
      kill "${DISPATCH_SSH_LISTENER_PID}" 2>/dev/null || true
      rm -rf "${DISPATCH_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'includes docker-compose.claude-auth.yaml in the force-recreate compose call so credentials survive'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest fix-ssh
      The status should be success
      # No stdout confirmation-text assertion here: QUIET defaults to 1 for
      # fix-ssh (src/options.sh parse_options() Phase 5), so the qecho'd
      # "Container recreated with SSH_AUTH_SOCK=..." line legitimately never
      # prints under this scenario. This test's regression (credentials
      # lost across --force-recreate on a clean-slate instance) is instead
      # caught below by asserting docker-compose.claude-auth.yaml and
      # --force-recreate both appear in the actual docker-invocation log.
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'docker-compose.claude-auth.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'force-recreate'
    End

    # Clean-slate's compose arm is EXACTLY today's behavior and must stay
    # that way now that mirror mode has gained a credential overlay of its
    # own: claude-auth.yaml when AI_SANDBOX_CREDENTIALS_JSON_B64 is set, and
    # neither of the other two ~/.claude-related files, ever. Asserted
    # explicitly so it cannot regress silently.
    # Deliberately no stdout assertion here -- see the note in the mirror-mode
    # credential dispatch block below.
    It 'assembles clean-slate credentials WITHOUT mirror-claude.yaml or claude-credentials.yaml'
      When run script "$PWD/bin/ai-sandbox.sh" dispatchtest fix-ssh
      The status should be success
      The contents of file "${DISPATCH_DOCKER_LOG}" should include 'docker-compose.claude-auth.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include 'docker-compose.mirror-claude.yaml'
      The contents of file "${DISPATCH_DOCKER_LOG}" should not include 'docker-compose.claude-credentials.yaml'
      # Clean-slate mode never pre-creates a mount point either: the whole
      # mirror-mode credential path is skipped.
      The path "${DISPATCH_FAKE_HOME}/.claude/.credentials.json" should be file
      The path "${XDG_CACHE_HOME}/ai-sandbox/dispatchtest/claude-credentials-mountpoint.created" should not be exist
    End
  End

  # -------------------------------------------------------------------------
  # Mirror-mode Claude credential intake (src/claude-credentials.sh).
  #
  # Every token string in this section is a FAKE, structurally-valid-looking
  # value. Nothing here reads the host Keychain, the host's ~/.claude, or any
  # real credential: src/claude-credentials.sh has no code path that could,
  # which is half of what these examples exist to pin down.
  # -------------------------------------------------------------------------

  # A fake, correctly-shaped `claude setup-token` value.
  FAKE_SETUP_TOKEN='sk-ant-oat01-FAKEUNITTEST-00000000000000000000'

  # Portable inode / permission-bit readers. Named cred_* rather than file_*
  # so they don't collide with the assemble-dockerfile block's own,
  # Describe-scoped file_inode() above. The inode reader follows that block's
  # `ls -i` idiom (portable across BSD and GNU); the mode reader has no
  # portable non-stat form, so it tries BSD stat first and falls back to GNU.
  #
  # Prints the inode number of a single, already-known file path (not a glob),
  # so SC2012's "use find instead of ls" concern does not apply here.
  # shellcheck disable=SC2012 # single known path, not a directory listing
  cred_file_inode() {
    ls -i "$1" | awk '{print $1}'
  }
  cred_file_mode() {
    stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"
  }

  Describe 'claude_credentials_artifact_path()'
    setup() {
      CRED_ORIG_XDG="${XDG_CACHE_HOME:-}"
      CRED_ORIG_NAME="${SANDBOX_NAME:-}"
    }
    cleanup() {
      XDG_CACHE_HOME="${CRED_ORIG_XDG}"
      SANDBOX_NAME="${CRED_ORIG_NAME}"
    }
    Before 'setup'
    After 'cleanup'

    It 'derives the path from XDG_CACHE_HOME and SANDBOX_NAME alone'
      XDG_CACHE_HOME='/tmp/xdg'
      SANDBOX_NAME='myinstance'
      When call claude_credentials_artifact_path
      The output should eq '/tmp/xdg/ai-sandbox/myinstance/claude-credentials.json'
      The status should be success
    End

    It 'falls back to the HOME-relative .cache directory when XDG_CACHE_HOME is unset'
      unset XDG_CACHE_HOME
      HOME='/tmp/fakehome'
      SANDBOX_NAME='myinstance'
      When call claude_credentials_artifact_path
      The output should eq '/tmp/fakehome/.cache/ai-sandbox/myinstance/claude-credentials.json'
      The status should be success
    End

    It 'lands in the same per-instance directory src/index.sh uses for the generated compose file'
      # Guards the coupling requirement 5 states: tasks 002/003 recompute this
      # path from SANDBOX_NAME alone, and it must be the directory
      # docker-compose.generated.yaml already lives in -- including for the
      # anonymous instance, where SANDBOX_NAME is empty and the existing
      # expression yields a doubled separator.
      XDG_CACHE_HOME='/tmp/xdg'
      SANDBOX_NAME=''
      generated_dir() {
        dirname "${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/${SANDBOX_NAME}/docker-compose.generated.yaml"
      }
      compare_dirs() {
        [ "$(dirname "$(claude_credentials_artifact_path)")" = "$(generated_dir)" ] \
          && echo same || echo different
      }
      When call compare_dirs
      The output should eq 'same'
    End
  End

  Describe 'instance_cache_dir()'
    setup() {
      ICD_ORIG_XDG="${XDG_CACHE_HOME:-}"
      ICD_ORIG_NAME="${SANDBOX_NAME:-}"
    }
    cleanup() {
      XDG_CACHE_HOME="${ICD_ORIG_XDG}"
      SANDBOX_NAME="${ICD_ORIG_NAME}"
    }
    Before 'setup'
    After 'cleanup'

    It 'derives the path from XDG_CACHE_HOME and SANDBOX_NAME alone'
      XDG_CACHE_HOME='/tmp/xdg'
      SANDBOX_NAME='myinstance'
      When call instance_cache_dir
      The output should eq '/tmp/xdg/ai-sandbox/myinstance'
      The status should be success
    End

    It 'collapses to the shared cache root for the anonymous (unnamed) instance'
      # Documents the hazard remove_instance_cache_dir() guards against: an
      # unguarded `rm -rf` of this path for the anonymous instance would
      # delete the whole ai-sandbox cache root, not just one instance's data.
      # (Trailing slash from the empty SANDBOX_NAME segment -- harmless for
      # `rm -rf`, which is the only real consumer of this exact string.)
      XDG_CACHE_HOME='/tmp/xdg'
      SANDBOX_NAME=''
      When call instance_cache_dir
      The output should eq '/tmp/xdg/ai-sandbox/'
      The status should be success
    End
  End

  Describe 'remove_instance_cache_dir() (regression: followup 5bp3(a))'
    setup() {
      RICD_ORIG_XDG="${XDG_CACHE_HOME:-}"
      RICD_ORIG_NAME="${SANDBOX_NAME:-}"
      RICD_CACHE_ROOT="$(mktemp -d)"
      XDG_CACHE_HOME="${RICD_CACHE_ROOT}"
    }
    cleanup() {
      rm -rf "${RICD_CACHE_ROOT}"
      XDG_CACHE_HOME="${RICD_ORIG_XDG}"
      SANDBOX_NAME="${RICD_ORIG_NAME}"
    }
    Before 'setup'
    After 'cleanup'

    It 'removes the named instance''s per-instance cache directory'
      SANDBOX_NAME='myinstance'
      mkdir -p "${RICD_CACHE_ROOT}/ai-sandbox/myinstance"
      printf 'x' > "${RICD_CACHE_ROOT}/ai-sandbox/myinstance/docker-compose.generated.yaml"
      When call remove_instance_cache_dir
      The status should be success
      The path "${RICD_CACHE_ROOT}/ai-sandbox/myinstance" should not be exist
    End

    It 'does not touch a sibling instance''s cache directory'
      SANDBOX_NAME='myinstance'
      mkdir -p "${RICD_CACHE_ROOT}/ai-sandbox/myinstance"
      mkdir -p "${RICD_CACHE_ROOT}/ai-sandbox/other-instance"
      printf 'x' > "${RICD_CACHE_ROOT}/ai-sandbox/other-instance/docker-compose.generated.yaml"
      When call remove_instance_cache_dir
      The status should be success
      The path "${RICD_CACHE_ROOT}/ai-sandbox/other-instance" should be exist
    End

    It 'is a no-op for the anonymous (unnamed) instance, preserving the shared cache root'
      SANDBOX_NAME=''
      mkdir -p "${RICD_CACHE_ROOT}/ai-sandbox/other-instance"
      printf 'x' > "${RICD_CACHE_ROOT}/ai-sandbox/some-tool-cache-file"
      When call remove_instance_cache_dir
      The status should be success
      The path "${RICD_CACHE_ROOT}/ai-sandbox" should be exist
      The path "${RICD_CACHE_ROOT}/ai-sandbox/other-instance" should be exist
      The path "${RICD_CACHE_ROOT}/ai-sandbox/some-tool-cache-file" should be exist
    End

    It 'succeeds when the directory does not exist'
      SANDBOX_NAME='never-created'
      When call remove_instance_cache_dir
      The status should be success
    End
  End

  Describe 'validate_claude_token_file()'
    setup() {
      TOKV_DIR="$(mktemp -d)"
    }
    cleanup() {
      rm -rf "${TOKV_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'accepts a single-line setup-token value'
      printf '%s\n' "${FAKE_SETUP_TOKEN}" > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be success
      The output should eq ''
    End

    It 'accepts a value with no trailing newline'
      printf '%s' "${FAKE_SETUP_TOKEN}" > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be success
    End

    It 'accepts surrounding whitespace and extra blank lines'
      printf '  %s  \n\n' "${FAKE_SETUP_TOKEN}" > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be success
    End

    It 'rejects a path that does not exist'
      When call validate_claude_token_file "${TOKV_DIR}/nope"
      The status should be failure
      The output should eq 'missing'
    End

    It 'rejects a directory'
      When call validate_claude_token_file "${TOKV_DIR}"
      The status should be failure
      The output should eq 'not-a-file'
    End

    It 'rejects an unreadable file'
      printf '%s\n' "${FAKE_SETUP_TOKEN}" > "${TOKV_DIR}/tok"
      chmod 000 "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'unreadable'
    End

    It 'rejects an empty file'
      : > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'empty'
    End

    It 'rejects a whitespace-only file'
      printf '   \n\t\n' > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'empty'
    End

    It 'rejects more than one non-blank line'
      printf '%s\n%s\n' "${FAKE_SETUP_TOKEN}" "${FAKE_SETUP_TOKEN}" > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'multiline'
    End

    It 'rejects a value too short to be a token'
      printf 'sk-ant-x\n' > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'too-short'
    End

    It 'rejects an implausibly long value'
      # 5000 'a's behind the prefix -- e.g. a whole file handed in by mistake.
      { printf 'sk-ant-'; awk 'BEGIN{ for (i=0;i<5000;i++) printf "a" }'; printf '\n'; } \
        > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'too-long'
    End

    It 'rejects a value that is not token-shaped'
      printf 'this-is-definitely-not-a-token\n' > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'bad-shape'
    End

    It 'rejects a full claudeAiOauth object (requirement 3: no refreshToken can ever be carried in)'
      printf '%s\n' '{"claudeAiOauth":{"accessToken":"sk-ant-oat01-x","refreshToken":"FAKE-REFRESH-TOKEN"}}' \
        > "${TOKV_DIR}/tok"
      When call validate_claude_token_file "${TOKV_DIR}/tok"
      The status should be failure
      The output should eq 'bad-shape'
    End
  End

  Describe 'ensure_mirror_mode_credentials()'
    qecho() { :; }

    setup() {
      CRED_WORK_DIR="$(mktemp -d)"
      CRED_ORIG_XDG="${XDG_CACHE_HOME:-}"
      CRED_ORIG_NAME="${SANDBOX_NAME:-}"
      export XDG_CACHE_HOME="${CRED_WORK_DIR}/cache"
      export SANDBOX_NAME='credtest'
      CRED_TOKEN_FILE="${CRED_WORK_DIR}/token"
      ( umask 077; printf '%s\n' "${FAKE_SETUP_TOKEN}" > "${CRED_TOKEN_FILE}" )
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    cleanup() {
      rm -rf "${CRED_WORK_DIR}"
      XDG_CACHE_HOME="${CRED_ORIG_XDG}"
      SANDBOX_NAME="${CRED_ORIG_NAME}"
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    Describe 'with no input at all (the overwhelmingly common existing-user case)'
      It 'succeeds silently, writes nothing, and exports nothing'
        no_input_result() {
          ensure_mirror_mode_credentials || return 1
          printf 'artifact=%s cachedir=%s exported=%s\n' \
            "$([ -e "$(claude_credentials_artifact_path)" ] && echo yes || echo no)" \
            "$([ -d "${XDG_CACHE_HOME}" ] && echo yes || echo no)" \
            "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-none}"
        }
        When call no_input_result
        The status should be success
        The output should eq 'artifact=no cachedir=no exported=none'
        The stderr should eq ''
      End
    End

    Describe 'with a usable token file'
      It 'writes the artifact and exports its path'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        When call ensure_mirror_mode_credentials
        The status should be success
        The stderr should eq ''
        The variable AI_SANDBOX_CLAUDE_CREDENTIALS_FILE should be present
      End

      It 'creates the artifact at mode 0600'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_mode() {
          ensure_mirror_mode_credentials || return 1
          cred_file_mode "$(claude_credentials_artifact_path)"
        }
        When call artifact_mode
        The output should eq '600'
        The status should be success
      End

      It 'creates the enclosing per-instance cache directory at 0700, not at the ambient umask default'
        # The 0600 on the artifact is only half the story: the directory it
        # sits in holds nothing but a plaintext credential, and at a typical
        # 0755 ambient default any other local user could traverse in and
        # stat its name, size, and mtime.
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        cred_dir_mode() {
          ensure_mirror_mode_credentials || return 1
          cred_file_mode "$(dirname "$(claude_credentials_artifact_path)")"
        }
        When call cred_dir_mode
        The output should eq '700'
        The status should be success
      End

      It 'emits a claudeAiOauth wrapper carrying the token and the user:inference scope'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_summary() {
          ensure_mirror_mode_credentials || return 1
          jq -r '[.claudeAiOauth.accessToken, (.claudeAiOauth.scopes | join(","))] | join(" ")' \
            "$(claude_credentials_artifact_path)"
        }
        When call artifact_summary
        The output should eq "${FAKE_SETUP_TOKEN} user:inference"
        The status should be success
      End

      It 'never emits a refreshToken (requirement 3), and uses null rather than the empty string'
        # `""` is not equivalent to null here: Claude Code's own Q0()/Z0()
        # treat refreshToken === "" as "this credential is logged out", while
        # null is what the proven CLAUDE_CODE_OAUTH_TOKEN route produces.
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_refresh_token() {
          ensure_mirror_mode_credentials || return 1
          jq -r '.claudeAiOauth.refreshToken | type' "$(claude_credentials_artifact_path)"
        }
        When call artifact_refresh_token
        The output should eq 'null'
        The status should be success
      End

      It 'sets expiresAt in the future so no proactive refresh fires'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_expiry_is_future() {
          ensure_mirror_mode_credentials || return 1
          jq --argjson now "$(( $(date +%s) * 1000 ))" \
            -r 'if .claudeAiOauth.expiresAt > $now then "future" else "past" end' \
            "$(claude_credentials_artifact_path)"
        }
        When call artifact_expiry_is_future
        The output should eq 'future'
        The status should be success
      End

      It 'trims surrounding whitespace from the token value'
        printf '  %s  \n' "${FAKE_SETUP_TOKEN}" > "${CRED_TOKEN_FILE}"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_token() {
          ensure_mirror_mode_credentials || return 1
          jq -r '.claudeAiOauth.accessToken' "$(claude_credentials_artifact_path)"
        }
        When call artifact_token
        The output should eq "${FAKE_SETUP_TOKEN}"
        The status should be success
      End

      It 'strips a CR from a CRLF-terminated token file rather than carrying it into the token'
        # accessToken is emitted verbatim as an `Authorization: Bearer ...`
        # header value, so a surviving CR or LF would be a control character
        # in an HTTP header. Byte-exact equality is the assertion that matters
        # here, not merely "starts with".
        printf '%s\r\n' "${FAKE_SETUP_TOKEN}" > "${CRED_TOKEN_FILE}"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_token_length_and_value() {
          ensure_mirror_mode_credentials || return 1
          _tok="$(jq -r '.claudeAiOauth.accessToken' "$(claude_credentials_artifact_path)")"
          printf '%s|%s\n' "${#_tok}" "${_tok}"
        }
        When call artifact_token_length_and_value
        The output should eq "${#FAKE_SETUP_TOKEN}|${FAKE_SETUP_TOKEN}"
        The status should be success
      End

      It 'emits a clean token when the file has several trailing blank lines'
        printf '%s\n\n\n' "${FAKE_SETUP_TOKEN}" > "${CRED_TOKEN_FILE}"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        artifact_token_exact() {
          ensure_mirror_mode_credentials || return 1
          _tok="$(jq -r '.claudeAiOauth.accessToken' "$(claude_credentials_artifact_path)")"
          printf '%s|%s\n' "${#_tok}" "${_tok}"
        }
        When call artifact_token_exact
        The output should eq "${#FAKE_SETUP_TOKEN}|${FAKE_SETUP_TOKEN}"
        The status should be success
      End

      It 'rewrites the artifact IN PLACE: a second write leaves the inode unchanged'
        # The load-bearing transport constraint. A host-side rename-replace of
        # this file while a container holds it as a nested bind source leaves
        # the container path permanently ENOENT, so this must never become
        # mktemp + mv.
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        inode_stable_across_writes() {
          ensure_mirror_mode_credentials || return 1
          _first_inode="$(cred_file_inode "$(claude_credentials_artifact_path)")"
          printf '%s\n' 'sk-ant-oat01-FAKESECONDWRITE-000000000000' > "${CRED_TOKEN_FILE}"
          ensure_mirror_mode_credentials || return 1
          _second_inode="$(cred_file_inode "$(claude_credentials_artifact_path)")"
          if [ "${_first_inode}" = "${_second_inode}" ]; then
            printf 'inode-stable content=%s\n' \
              "$(jq -r '.claudeAiOauth.accessToken' "$(claude_credentials_artifact_path)")"
          else
            printf 'inode-changed %s -> %s\n' "${_first_inode}" "${_second_inode}"
          fi
        }
        When call inode_stable_across_writes
        The output should eq 'inode-stable content=sk-ant-oat01-FAKESECONDWRITE-000000000000'
        The status should be success
      End

      It 'keeps mode 0600 across the in-place rewrite'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_TOKEN_FILE}"
        mode_after_two_writes() {
          ensure_mirror_mode_credentials || return 1
          ensure_mirror_mode_credentials || return 1
          cred_file_mode "$(claude_credentials_artifact_path)"
        }
        When call mode_after_two_writes
        The output should eq '600'
        The status should be success
      End
    End

    Describe 'with an input present but unusable (fail closed)'
      It 'fails with a non-zero status and names the variable and the fault'
        : > "${CRED_WORK_DIR}/empty-token"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_WORK_DIR}/empty-token"
        When call ensure_mirror_mode_credentials
        The status should be failure
        The stderr should include 'AI_SANDBOX_CLAUDE_TOKEN_FILE'
        The stderr should include 'is unusable'
        The stderr should include 'file is empty'
      End

      It 'states that it will not fall back to another credential source'
        printf 'not-a-token\n' > "${CRED_WORK_DIR}/bad-token"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_WORK_DIR}/bad-token"
        When call ensure_mirror_mode_credentials
        The status should be failure
        The stderr should include 'will not fall back'
      End

      It 'writes no artifact when the input is rejected'
        printf 'not-a-token\n' > "${CRED_WORK_DIR}/bad-token"
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_WORK_DIR}/bad-token"
        rejected_leaves_nothing() {
          ensure_mirror_mode_credentials 2>/dev/null && return 1
          printf 'artifact=%s exported=%s\n' \
            "$([ -e "$(claude_credentials_artifact_path)" ] && echo yes || echo no)" \
            "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-none}"
        }
        When call rejected_leaves_nothing
        The output should eq 'artifact=no exported=none'
        The status should be success
      End

      It 'fails when the token file path does not exist'
        export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CRED_WORK_DIR}/does-not-exist"
        When call ensure_mirror_mode_credentials
        The status should be failure
        The stderr should include 'no such file'
      End
    End
  End

  Describe 'warn_claude_token_ignored_under_clean_slate()'
    setup() {
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
    }
    cleanup() {
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
    }
    Before 'setup'
    After 'cleanup'

    It 'warns, without failing, when a token was supplied alongside --clean'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE='/tmp/some-token-file'
      When call warn_claude_token_ignored_under_clean_slate
      The status should be success
      The stderr should include 'warn:'
      The stderr should include 'IGNORED'
      The stderr should include 'clean-slate'
    End

    It 'is silent when no token was supplied (the normal --clean case)'
      When call warn_claude_token_ignored_under_clean_slate
      The status should be success
      The stderr should eq ''
      The output should eq ''
    End
  End

  Describe 'command dispatch: a token supplied alongside --clean is warned about, not silently dropped'
    # End-to-end coverage of the src/index.sh intake call site's CLEAN_SLATE
    # arm: the gate itself is inline top-level script logic, not a function,
    # so -- same rationale as the other end-to-end Describe blocks in this
    # file -- this runs the real built bin/ai-sandbox.sh via `When run script`.
    #
    # Mirrors the fix-ssh clean-slate block above (same docker/security mocks,
    # same persisted clean_slate=true config, same SSH listener) because
    # fix-ssh is the cheapest of the five intake commands to drive end to end.
    # What this adds on top: AI_SANDBOX_CLAUDE_TOKEN_FILE is set, so the run
    # must warn, must NOT write a per-instance credential artifact, and must
    # still assemble clean-slate's own credential overlay exactly as before.
    setup() {
      CLEANTOK_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${CLEANTOK_WORK_DIR}/cache"
      CLEANTOK_MOCK_BIN="${CLEANTOK_WORK_DIR}/mockbin"
      mkdir -p "${CLEANTOK_MOCK_BIN}"
      CLEANTOK_DOCKER_LOG="${CLEANTOK_WORK_DIR}/docker_calls.log"
      : > "${CLEANTOK_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG="${CLEANTOK_DOCKER_LOG}"
      config_json='{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":true,"marketplaces":[],"plugins":[],"enable_all_plugins":false}'
      export DISPATCH_CONFIG_B64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      cat > "${CLEANTOK_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-cleantoktest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"StartedAt"* ]]; then
      # See DISPATCH mock's identical branch above (followup task 005,
      # security-001): wait_for_container_ready()'s freshness check needs a
      # non-empty StartedAt, and the paired freshness exec falls through to
      # this mock's `*) exit 0` catch-all, so any non-empty value works.
      echo "2024-01-01T00:00:00.000000000Z"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${CLEANTOK_MOCK_BIN}/docker"
      # Shadow `security` so the test never reads the real host Keychain.
      cat > "${CLEANTOK_MOCK_BIN}/security" <<'MOCK_SECURITY'
#!/bin/bash
exit 1
MOCK_SECURITY
      chmod +x "${CLEANTOK_MOCK_BIN}/security"
      export PATH="${CLEANTOK_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1

      CLEANTOK_FAKE_HOME="${CLEANTOK_WORK_DIR}/home"
      mkdir -p "${CLEANTOK_FAKE_HOME}/.claude"
      printf '%s' '{"claudeAiOauth":{"accessToken":"file-tok","refreshToken":"file-ref","expiresAt":9999999999000}}' \
        > "${CLEANTOK_FAKE_HOME}/.claude/.credentials.json"
      export HOME="${CLEANTOK_FAKE_HOME}"

      CLEANTOK_TOKEN_FILE="${CLEANTOK_WORK_DIR}/token"
      ( umask 077; printf '%s\n' 'sk-ant-oat01-FAKECLEANSLATE-0000000000000' > "${CLEANTOK_TOKEN_FILE}" )
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${CLEANTOK_TOKEN_FILE}"

      CLEANTOK_SSH_SOCK="${CLEANTOK_WORK_DIR}/agent.sock"
      python3 -c "
import socket, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${CLEANTOK_SSH_SOCK}')
s.listen(1)
time.sleep(30)
" &
      CLEANTOK_SSH_LISTENER_PID=$!
      sleep 0.3
      export SSH_AUTH_SOCK="${CLEANTOK_SSH_SOCK}"
    }
    cleanup() {
      kill "${CLEANTOK_SSH_LISTENER_PID}" 2>/dev/null || true
      rm -rf "${CLEANTOK_WORK_DIR}"
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
    }
    Before 'setup'
    After 'cleanup'

    # Deliberately asserts only on stderr, the recorded docker argv, and host
    # filesystem state -- never on the script's stdout. The per-instance
    # informational lines all go through qecho(), which is silenced because
    # this verb (fix-ssh) is not `detail`, so parse_options() Phase 5
    # (src/options.sh) defaults QUIET to 1 -- a stdout assertion here would
    # therefore be testing the logging default rather than the behavior
    # under test. (The pre-existing dispatch blocks above do assert on
    # qecho output and currently fail for exactly that reason; that is a
    # separate, pre-existing issue.)
    It 'warns that the token is ignored, writes no artifact, and leaves clean-slate mode unchanged'
      When run script "$PWD/bin/ai-sandbox.sh" cleantoktest fix-ssh
      The status should be success
      The stderr should include 'AI_SANDBOX_CLAUDE_TOKEN_FILE is set'
      The stderr should include 'IGNORED'
      # Clean-slate's own credential overlay is still assembled, unchanged.
      The contents of file "${CLEANTOK_DOCKER_LOG}" should include 'docker-compose.claude-auth.yaml'
      # ...and no mirror-mode credential artifact was staged.
      The path "${XDG_CACHE_HOME}/ai-sandbox/cleantoktest/claude-credentials.json" should not be exist
    End
  End

  # -------------------------------------------------------------------------
  # Mirror-mode credential compose wiring: the nested single-file bind's host
  # mount point, and the COMPOSE_FILES gating that carries it.
  #
  # Every example below stages its own throwaway HOME. Nothing here reads,
  # writes, or even stats the real ~/.claude -- which is the point, since the
  # code under test creates files in $HOME/.claude by design.
  # -------------------------------------------------------------------------

  Describe 'ensure_claude_credentials_mount_point()'
    qecho() { :; }

    setup() {
      MP_WORK_DIR="$(mktemp -d)"
      MP_ORIG_HOME="${HOME}"
      MP_ORIG_XDG="${XDG_CACHE_HOME:-}"
      MP_ORIG_NAME="${SANDBOX_NAME:-}"
      export HOME="${MP_WORK_DIR}/home"
      mkdir -p "${HOME}"
      export XDG_CACHE_HOME="${MP_WORK_DIR}/cache"
      export SANDBOX_NAME='mptest'
      # The per-instance cache dir is created by
      # ensure_mirror_mode_credentials() before this function ever runs, so
      # stage it here the same way rather than making the function responsible
      # for a directory it does not own.
      mkdir -p "${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}"
      export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE="${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}/claude-credentials.json"
      ( umask 077; printf '%s' '{"claudeAiOauth":{}}' > "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE}" )
    }
    cleanup() {
      rm -rf "${MP_WORK_DIR}"
      export HOME="${MP_ORIG_HOME}"
      XDG_CACHE_HOME="${MP_ORIG_XDG}"
      SANDBOX_NAME="${MP_ORIG_NAME}"
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    Describe 'when the mount point is absent'
      It 'creates it empty at mode 0600'
        created_state() {
          ensure_claude_credentials_mount_point || return 1
          printf 'mode=%s size=%s\n' \
            "$(cred_file_mode "${HOME}/.claude/.credentials.json")" \
            "$(wc -c < "${HOME}/.claude/.credentials.json" | tr -d ' ')"
        }
        When call created_state
        The output should eq 'mode=600 size=0'
        The status should be success
      End

      It 'creates ~/.claude itself at mode 0700 when it does not exist'
        claude_dir_mode() {
          ensure_claude_credentials_mount_point || return 1
          cred_file_mode "${HOME}/.claude"
        }
        When call claude_dir_mode
        The output should eq '700'
        The status should be success
      End

      It 'records the marker naming the created path and the created directory'
        marker_contents() {
          ensure_claude_credentials_mount_point || return 1
          cat "$(claude_credentials_mount_point_marker_path)"
        }
        When call marker_contents
        The line 1 of output should eq "mountpoint=${HOME}/.claude/.credentials.json"
        The line 2 of output should eq 'claude_dir_created=true'
        The status should be success
      End

      It 'records claude_dir_created=false when ~/.claude already existed'
        mkdir -p "${HOME}/.claude"
        marker_dir_flag() {
          ensure_claude_credentials_mount_point || return 1
          grep '^claude_dir_created=' "$(claude_credentials_mount_point_marker_path)"
        }
        When call marker_dir_flag
        The output should eq 'claude_dir_created=false'
        The status should be success
      End

      It 'puts the marker in the same per-instance directory as the artifact'
        When call claude_credentials_mount_point_marker_path
        The output should eq "${XDG_CACHE_HOME}/ai-sandbox/mptest/claude-credentials-mountpoint.created"
        The status should be success
      End
    End

    Describe 'when the path is taken between the existence check and the write (TOCTOU)'
      # The window between "does the mount point exist?" and the `>` that
      # creates it is not reachable from outside, so these two examples enter
      # it deliberately, by shadowing the first command the write subshell
      # runs (`umask`). That couples them to the write's shape on purpose:
      # the whole point is to stand inside the window a plain
      # check-then-truncate would have been vulnerable in. ~/.claude is
      # pre-created in both so the earlier `( umask 077; mkdir -p ... )` arm
      # -- which would otherwise trip the shadow first -- is skipped.

      It 'refuses to write through a symlink planted in the window'
        # Without `set -o noclobber` the redirection would follow the link and
        # truncate whatever it points at -- a file this function never checked
        # and has no authority over.
        mkdir -p "${HOME}/.claude"
        MP_LINK_TARGET="${MP_WORK_DIR}/host-secret"
        printf '%s' 'REAL-HOST-CREDENTIAL' > "${MP_LINK_TARGET}"
        umask() {
          command umask "$@"
          if [ ! -L "${HOME}/.claude/.credentials.json" ]; then
            ln -s "${MP_LINK_TARGET}" "${HOME}/.claude/.credentials.json"
          fi
        }
        raced_symlink() {
          ensure_claude_credentials_mount_point || return 1
          printf 'target=%s link=%s marker=%s\n' \
            "$(cat "${MP_LINK_TARGET}")" \
            "$([ -L "${HOME}/.claude/.credentials.json" ] && echo yes || echo no)" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call raced_symlink
        # The link is left exactly as found, its target untouched, and no
        # marker is written -- this run did not create the path, so it may
        # never claim the authority to remove it.
        The output should eq 'target=REAL-HOST-CREDENTIAL link=yes marker=no'
        The status should be success
      End

      It 'refuses to truncate a real file planted in the window'
        mkdir -p "${HOME}/.claude"
        umask() {
          command umask "$@"
          if [ ! -e "${HOME}/.claude/.credentials.json" ]; then
            printf '%s' '{"claudeAiOauth":{"accessToken":"HOST-LOGIN-MID-CREATE"}}' \
              > "${HOME}/.claude/.credentials.json"
          fi
        }
        raced_file() {
          ensure_claude_credentials_mount_point || return 1
          printf 'content=%s marker=%s\n' \
            "$(cat "${HOME}/.claude/.credentials.json")" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call raced_file
        The output should eq 'content={"claudeAiOauth":{"accessToken":"HOST-LOGIN-MID-CREATE"}} marker=no'
        The status should be success
      End
    End

    Describe 'when the mount-point write fails after ~/.claude was just created'
      # The partial-failure shape: the marker that authorizes teardown to
      # remove ~/.claude is only written once the mount-point file exists, so
      # a bare `return 1` here would strand an empty, ai-sandbox-created
      # ~/.claude on the host that nothing is ever allowed to clean up --
      # exactly the unconsented-host-state defect this function exists for.
      # `mkdir` is shadowed to leave the directory it creates unwritable,
      # which is what makes the write below it fail.
      It 'rolls the directory back rather than leaving it orphaned and untracked'
        mkdir() { command mkdir "$@" && command chmod 500 "${HOME}/.claude"; }
        rollback_state() {
          ensure_claude_credentials_mount_point && return 1
          printf 'claudedir=%s marker=%s\n' \
            "$([ -e "${HOME}/.claude" ] && echo yes || echo no)" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call rollback_state
        The output should eq 'claudedir=no marker=no'
        The status should be success
        The stderr should include 'could not create the Claude credential mount point'
      End

      It 'leaves a pre-existing ~/.claude alone -- it only ever rolls back what it created itself'
        mkdir -p "${HOME}/.claude"
        chmod 500 "${HOME}/.claude"
        preexisting_dir_kept() {
          ensure_claude_credentials_mount_point && return 1
          printf 'claudedir=%s\n' "$([ -e "${HOME}/.claude" ] && echo yes || echo no)"
        }
        When call preexisting_dir_kept
        The output should eq 'claudedir=yes'
        The status should be success
        The stderr should include 'could not create the Claude credential mount point'
      End
    End

    Describe 'when a host file is already there (a real user credential)'
      # The single most important rule on this path: an existing host file is
      # never truncated, rewritten, chmod'ed, or removed, and ai-sandbox never
      # claims -- via the marker -- the authority to delete it later.
      It 'leaves its content, mode, and inode exactly as found and writes no marker'
        mkdir -p "${HOME}/.claude"
        printf '%s' '{"claudeAiOauth":{"accessToken":"PRE-EXISTING-HOST-VALUE"}}' \
          > "${HOME}/.claude/.credentials.json"
        chmod 644 "${HOME}/.claude/.credentials.json"
        existing_untouched() {
          _before_inode="$(cred_file_inode "${HOME}/.claude/.credentials.json")"
          ensure_claude_credentials_mount_point || return 1
          _after_inode="$(cred_file_inode "${HOME}/.claude/.credentials.json")"
          printf 'content=%s mode=%s inode=%s marker=%s\n' \
            "$(cat "${HOME}/.claude/.credentials.json")" \
            "$(cred_file_mode "${HOME}/.claude/.credentials.json")" \
            "$([ "${_before_inode}" = "${_after_inode}" ] && echo same || echo changed)" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call existing_untouched
        The output should eq 'content={"claudeAiOauth":{"accessToken":"PRE-EXISTING-HOST-VALUE"}} mode=644 inode=same marker=no'
        The status should be success
      End

      It 'leaves an existing empty mount point alone and claims no ownership of it'
        # The concurrent-instance case: a second instance finds the mount
        # point another one pre-created. It must not write its own marker, or
        # two instances would each believe they may remove the same file.
        mkdir -p "${HOME}/.claude"
        ( umask 077; : > "${HOME}/.claude/.credentials.json" )
        second_instance() {
          ensure_claude_credentials_mount_point || return 1
          printf 'exists=%s marker=%s\n' \
            "$([ -e "${HOME}/.claude/.credentials.json" ] && echo yes || echo no)" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call second_instance
        The output should eq 'exists=yes marker=no'
        The status should be success
      End
    End

    Describe 'when no credential was staged (no container is being started)'
      It 'creates nothing at all -- not the mount point, not ~/.claude, not the marker'
        unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
        no_host_state() {
          ensure_claude_credentials_mount_point || return 1
          printf 'claudedir=%s mountpoint=%s marker=%s\n' \
            "$([ -e "${HOME}/.claude" ] && echo yes || echo no)" \
            "$([ -e "${HOME}/.claude/.credentials.json" ] && echo yes || echo no)" \
            "$([ -e "$(claude_credentials_mount_point_marker_path)" ] && echo yes || echo no)"
        }
        When call no_host_state
        The output should eq 'claudedir=no mountpoint=no marker=no'
        The status should be success
        The stderr should eq ''
      End
    End
  End

  Describe 'warn_anthropic_api_key_precedence()'
    setup() {
      WARNKEY_ORIG_KEY="${ANTHROPIC_API_KEY:-}"
      unset ANTHROPIC_API_KEY
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    cleanup() {
      if [ -n "${WARNKEY_ORIG_KEY}" ]; then export ANTHROPIC_API_KEY="${WARNKEY_ORIG_KEY}"; else unset ANTHROPIC_API_KEY; fi
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    It 'warns when a staged credential and a host ANTHROPIC_API_KEY are both present'
      export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE='/tmp/fake-artifact.json'
      export ANTHROPIC_API_KEY='fake-key-not-a-real-credential'
      When call warn_anthropic_api_key_precedence
      The status should be success
      The stderr should include 'ANTHROPIC_API_KEY'
      The stderr should include 'OUTRANKS'
      The output should eq ''
    End

    It 'is silent when no credential was staged'
      export ANTHROPIC_API_KEY='fake-key-not-a-real-credential'
      When call warn_anthropic_api_key_precedence
      The status should be success
      The stderr should eq ''
    End

    It 'is silent when ANTHROPIC_API_KEY is unset'
      export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE='/tmp/fake-artifact.json'
      When call warn_anthropic_api_key_precedence
      The status should be success
      The stderr should eq ''
    End

    It 'is silent when ANTHROPIC_API_KEY is set but empty'
      export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE='/tmp/fake-artifact.json'
      export ANTHROPIC_API_KEY=''
      When call warn_anthropic_api_key_precedence
      The status should be success
      The stderr should eq ''
    End
  End

  Describe 'resolve_claude_credentials_dimension()'
    setup() {
      DIM_WORK_DIR="$(mktemp -d)"
      DIM_ORIG_HOME="${HOME}"
      DIM_ORIG_XDG="${XDG_CACHE_HOME:-}"
      DIM_ORIG_NAME="${SANDBOX_NAME:-}"
      export HOME="${DIM_WORK_DIR}/home"
      mkdir -p "${HOME}"
      export XDG_CACHE_HOME="${DIM_WORK_DIR}/cache"
      export SANDBOX_NAME='dimtest'
      mkdir -p "${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}"
      DIM_ARTIFACT="${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}/claude-credentials.json"
      CLEAN_SLATE=false
      CLAUDE_CREDENTIALS=false
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
    }
    cleanup() {
      rm -rf "${DIM_WORK_DIR}"
      export HOME="${DIM_ORIG_HOME}"
      XDG_CACHE_HOME="${DIM_ORIG_XDG}"
      SANDBOX_NAME="${DIM_ORIG_NAME}"
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
    }
    Before 'setup'
    After 'cleanup'

    stage_artifact() {
      ( umask 077; printf '%s' '{"claudeAiOauth":{}}' > "${DIM_ARTIFACT}" )
    }

    It 'is true when a token file is supplied to this run'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${DIM_WORK_DIR}/token"
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq true
      The status should be success
    End

    It 'is false under --clean, whose credential path is a different mechanism entirely'
      CLEAN_SLATE=true
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${DIM_WORK_DIR}/token"
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq false
    End

    It 'is false for a command that starts no container, even with a token in the environment'
      # AI_SANDBOX_CLAUDE_TOKEN_FILE may be exported globally by the caller,
      # so `detail`/`stop`/`delete` must not record a dimension for a
      # container they never create.
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${DIM_WORK_DIR}/token"
      When call resolve_claude_credentials_dimension detail
      The variable CLAUDE_CREDENTIALS should eq false
    End

    It 'honors a restored true when the per-instance artifact is still there, and remembers the path'
      # The flagless-invocation case: `ai-sandbox <name> enter` with no
      # environment at all reproduces the instance's actual composition.
      CLAUDE_CREDENTIALS=true
      stage_artifact
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq true
      The variable CLAUDE_CREDENTIALS_RESTORED_FILE should eq "${DIM_ARTIFACT}"
      The variable CLAUDE_CREDENTIALS_ARTIFACT_MISSING should eq false
    End

    It 'refuses a restored true whose artifact is gone (a cleared cache), so no bind of a nonexistent path is ever emitted'
      # Docker creates a DIRECTORY at a missing bind source, which would mount
      # a directory over the container's credential path.
      CLAUDE_CREDENTIALS=true
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq false
      The variable CLAUDE_CREDENTIALS_RESTORED_FILE should eq ''
      The variable CLAUDE_CREDENTIALS_ARTIFACT_MISSING should eq true
    End

    It 'refuses a restored true whose artifact is present but empty'
      CLAUDE_CREDENTIALS=true
      : > "${DIM_ARTIFACT}"
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq false
      The variable CLAUDE_CREDENTIALS_ARTIFACT_MISSING should eq true
    End

    It 'is false when nothing was restored and nothing was supplied (the overwhelmingly common case)'
      stage_artifact
      When call resolve_claude_credentials_dimension enter
      The variable CLAUDE_CREDENTIALS should eq false
      The variable CLAUDE_CREDENTIALS_ARTIFACT_MISSING should eq false
    End

    It 'says nothing on any path -- it runs on every invocation'
      CLAUDE_CREDENTIALS=true
      When call resolve_claude_credentials_dimension delete
      The output should eq ''
      The stderr should eq ''
    End
  End

  Describe 'adopt_restored_claude_credentials()'
    qecho() { :; }

    setup() {
      ADOPT_ORIG_NAME="${SANDBOX_NAME:-}"
      SANDBOX_NAME='adopttest'
      CLAUDE_CREDENTIALS_RESTORED_FILE=''
      CLAUDE_CREDENTIALS_ARTIFACT_MISSING=false
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    cleanup() {
      SANDBOX_NAME="${ADOPT_ORIG_NAME}"
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    It 'points AI_SANDBOX_CLAUDE_CREDENTIALS_FILE at the surviving artifact'
      CLAUDE_CREDENTIALS_RESTORED_FILE='/tmp/xdg/ai-sandbox/adopttest/claude-credentials.json'
      When call adopt_restored_claude_credentials
      The variable AI_SANDBOX_CLAUDE_CREDENTIALS_FILE should eq '/tmp/xdg/ai-sandbox/adopttest/claude-credentials.json'
      The status should be success
      The stderr should eq ''
    End

    It 'leaves a credential staged by this run alone -- a supplied token always wins over a restored one'
      export AI_SANDBOX_CLAUDE_CREDENTIALS_FILE='/tmp/fresh/claude-credentials.json'
      CLAUDE_CREDENTIALS_RESTORED_FILE='/tmp/stale/claude-credentials.json'
      When call adopt_restored_claude_credentials
      The variable AI_SANDBOX_CLAUDE_CREDENTIALS_FILE should eq '/tmp/fresh/claude-credentials.json'
      The stderr should eq ''
    End

    It 'says once, on stderr, that the container will start unauthenticated when the restored artifact is gone'
      # On stderr rather than through qecho: this call site only runs for
      # verbs that actually start a container, none of which is `detail`, so
      # parse_options() Phase 5 (src/options.sh) defaults QUIET to 1 there,
      # and this is the one thing the user cannot otherwise discover until
      # `claude` says "Not logged in" inside the container.
      CLAUDE_CREDENTIALS_ARTIFACT_MISSING=true
      adopt_then_report() {
        adopt_restored_claude_credentials || return 1
        printf 'file=%s\n' "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-none}"
      }
      When call adopt_then_report
      The status should be success
      The output should eq 'file=none'
      The stderr should include 'UNAUTHENTICATED'
      The stderr should include 'adopttest'
    End

    It 'does nothing at all when no credential dimension is in play'
      adopt_then_report() {
        adopt_restored_claude_credentials || return 1
        printf 'file=%s\n' "${AI_SANDBOX_CLAUDE_CREDENTIALS_FILE:-none}"
      }
      When call adopt_then_report
      The status should be success
      The output should eq 'file=none'
      The stderr should eq ''
    End
  End

  Describe 'other_credentialed_instances_running()'
    setup() {
      OCI_ORIG_NAME="${SANDBOX_NAME:-}"
      SANDBOX_NAME='self'
    }
    cleanup() {
      SANDBOX_NAME="${OCI_ORIG_NAME}"
    }
    Before 'setup'
    After 'cleanup'

    It 'is false when no managed container is running with a credential'
      docker() { if [ "$1" = "ps" ]; then printf ''; return 0; fi; }
      When call other_credentialed_instances_running
      The status should be failure
    End

    It 'is false when the only such container is this instance itself'
      # delete/clean run this AFTER `compose down`, but a container that is
      # slow to go away (or a `down` that failed) must not make an instance
      # block its own teardown.
      docker() { if [ "$1" = "ps" ]; then echo 'ai-sandbox-self'; return 0; fi; }
      When call other_credentialed_instances_running
      The status should be failure
    End

    It 'is true when another instance is running with a credential'
      docker() {
        if [ "$1" = "ps" ]; then printf '%s\n' 'ai-sandbox-self' 'ai-sandbox-other'; return 0; fi
      }
      When call other_credentialed_instances_running
      The status should be success
    End

    It 'asks docker only about managed containers that carry a credential'
      # A running instance with no credential binds nothing over the shared
      # mount point and so has no stake in it; narrowing the filter is what
      # keeps a busy multi-instance host from never cleaning up.
      # The query is recorded to a file, not to stderr: the call site
      # redirects the docker invocation's own stderr to /dev/null.
      OCI_QUERY_LOG="$(mktemp)"
      docker() {
        if [ "$1" = "ps" ]; then printf '%s\n' "$*" > "${OCI_QUERY_LOG}"; printf ''; return 0; fi
      }
      seen_query() {
        other_credentialed_instances_running || true
        cat "${OCI_QUERY_LOG}"
        rm -f "${OCI_QUERY_LOG}"
      }
      When call seen_query
      The status should be success
      The output should include 'label=ai.sandbox.managed=true'
      The output should include 'label=ai.sandbox.claude-credentials=true'
    End

    It 'fails closed when the docker query itself fails -- an unlinked live bind is worse than a leftover empty file'
      docker() { if [ "$1" = "ps" ]; then return 1; fi; }
      When call other_credentialed_instances_running
      The status should be success
    End
  End

  Describe 'remove_claude_credentials_state() / remove_claude_credentials_mount_point()'
    qecho() { :; }

    setup() {
      TD_WORK_DIR="$(mktemp -d)"
      TD_ORIG_HOME="${HOME}"
      TD_ORIG_XDG="${XDG_CACHE_HOME:-}"
      TD_ORIG_NAME="${SANDBOX_NAME:-}"
      export HOME="${TD_WORK_DIR}/home"
      mkdir -p "${HOME}/.claude"
      export XDG_CACHE_HOME="${TD_WORK_DIR}/cache"
      export SANDBOX_NAME='tdtest'
      TD_INSTANCE_DIR="${XDG_CACHE_HOME}/ai-sandbox/${SANDBOX_NAME}"
      mkdir -p "${TD_INSTANCE_DIR}"
      TD_ARTIFACT="${TD_INSTANCE_DIR}/claude-credentials.json"
      TD_MARKER="${TD_INSTANCE_DIR}/claude-credentials-mountpoint.created"
      TD_MOUNT_POINT="${HOME}/.claude/.credentials.json"
      ( umask 077; printf '%s' '{"claudeAiOauth":{}}' > "${TD_ARTIFACT}" )
      # The other per-instance file in this directory. Removing the whole
      # directory is explicitly out of scope, so it must survive teardown.
      printf '%s\n' 'services: {}' > "${TD_INSTANCE_DIR}/docker-compose.generated.yaml"
    }
    cleanup() {
      rm -rf "${TD_WORK_DIR}"
      export HOME="${TD_ORIG_HOME}"
      XDG_CACHE_HOME="${TD_ORIG_XDG}"
      SANDBOX_NAME="${TD_ORIG_NAME}"
    }
    Before 'setup'
    After 'cleanup'

    # No other instance is running unless an example says otherwise.
    docker() { if [ "$1" = "ps" ]; then printf ''; return 0; fi; }

    stage_mount_point() {
      ( umask 077; : > "${TD_MOUNT_POINT}" )
      ( umask 077; printf 'mountpoint=%s\nclaude_dir_created=%s\n' "${TD_MOUNT_POINT}" "${1:-false}" > "${TD_MARKER}" )
    }

    exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

    It 'removes the per-instance artifact and marker, and the empty mount point this instance created'
      stage_mount_point
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'artifact=%s marker=%s mountpoint=%s generated=%s\n' \
          "$(exists "${TD_ARTIFACT}")" "$(exists "${TD_MARKER}")" \
          "$(exists "${TD_MOUNT_POINT}")" "$(exists "${TD_INSTANCE_DIR}/docker-compose.generated.yaml")"
      }
      When call teardown_state
      The output should eq 'artifact=no marker=no mountpoint=no generated=yes'
      The status should be success
    End

    It 'never removes a mount point that has content -- the marker says ai-sandbox created it, not that its content is disposable'
      # The case this gate exists for: between creation and teardown the user
      # ran `claude` on the host, which writes a real credential to that exact
      # (machine-default) path.
      stage_mount_point
      printf '%s' '{"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-SINCE"}}' > "${TD_MOUNT_POINT}"
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'mountpoint=%s content=%s artifact=%s\n' \
          "$(exists "${TD_MOUNT_POINT}")" "$(cat "${TD_MOUNT_POINT}")" "$(exists "${TD_ARTIFACT}")"
      }
      When call teardown_state
      The output should eq 'mountpoint=yes content={"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-SINCE"}} artifact=no'
    End

    It 'never removes a mount point that gained content DURING the teardown -- gate (c) is re-tested at the unlink'
      # Gate (c) first runs above gate (d), which is a `docker ps` round trip
      # -- wide enough to lose a real credential in. Writing from the `docker`
      # stub is exactly that race: a host-side `claude login` landing after
      # the emptiness check but before the removal.
      stage_mount_point
      docker() {
        if [ "$1" = "ps" ]; then
          printf '%s' '{"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-MID-TEARDOWN"}}' \
            > "${TD_MOUNT_POINT}"
          printf ''
          return 0
        fi
      }
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'mountpoint=%s content=%s artifact=%s marker=%s\n' \
          "$(exists "${TD_MOUNT_POINT}")" "$(cat "${TD_MOUNT_POINT}")" \
          "$(exists "${TD_ARTIFACT}")" "$(exists "${TD_MARKER}")"
      }
      When call teardown_state
      The output should eq 'mountpoint=yes content={"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-MID-TEARDOWN"}} artifact=no marker=no'
      The stderr should include 'between this teardown'
    End

    It 'never unlinks a symlink that replaced the mount point DURING the teardown -- gate (b) is re-tested too'
      stage_mount_point
      TD_RACE_TARGET="${TD_WORK_DIR}/race-target"
      printf '%s' 'REAL' > "${TD_RACE_TARGET}"
      docker() {
        if [ "$1" = "ps" ]; then
          rm -f "${TD_MOUNT_POINT}"
          ln -s "${TD_RACE_TARGET}" "${TD_MOUNT_POINT}"
          printf ''
          return 0
        fi
      }
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'link=%s target=%s\n' \
          "$([ -L "${TD_MOUNT_POINT}" ] && echo yes || echo no)" "$(exists "${TD_RACE_TARGET}")"
      }
      When call teardown_state
      The output should eq 'link=yes target=yes'
      The stderr should include 'between this teardown'
    End

    It 'never removes a mount point no marker claims -- a file ai-sandbox found already there is user state'
      ( umask 077; : > "${TD_MOUNT_POINT}" )
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'mountpoint=%s marker=%s artifact=%s\n' \
          "$(exists "${TD_MOUNT_POINT}")" "$(exists "${TD_MARKER}")" "$(exists "${TD_ARTIFACT}")"
      }
      When call teardown_state
      The output should eq 'mountpoint=yes marker=no artifact=no'
    End

    It 'leaves the mount point alone while another instance is running with a credential (the cross-instance gate)'
      stage_mount_point
      docker() {
        if [ "$1" = "ps" ]; then printf '%s\n' 'ai-sandbox-other'; return 0; fi
      }
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'mountpoint=%s artifact=%s marker=%s\n' \
          "$(exists "${TD_MOUNT_POINT}")" "$(exists "${TD_ARTIFACT}")" "$(exists "${TD_MARKER}")"
      }
      When call teardown_state
      # The instance's own state still goes; only the shared host path stays,
      # as a zero-length 0600 file the next instance reuses.
      The output should eq 'mountpoint=yes artifact=no marker=no'
      # Said out loud: this is the one outcome that leaves ai-sandbox-created
      # host state behind permanently.
      The stderr should include 'left the empty Claude credential mount point'
    End

    It 'reads the mount-point path from the marker rather than re-deriving it from the current HOME'
      # A teardown running under a different HOME than the run that created
      # the file would otherwise target the wrong path -- and, worse, could
      # remove a path this instance never created.
      TD_OTHER_HOME="${TD_WORK_DIR}/other-home"
      mkdir -p "${TD_OTHER_HOME}/.claude"
      ( umask 077; : > "${TD_OTHER_HOME}/.claude/.credentials.json" )
      ( umask 077; printf 'mountpoint=%s\nclaude_dir_created=false\n' \
          "${TD_OTHER_HOME}/.claude/.credentials.json" > "${TD_MARKER}" )
      # A decoy at the path a HOME-derived teardown would have picked.
      ( umask 077; : > "${TD_MOUNT_POINT}" )
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'marked=%s decoy=%s\n' \
          "$(exists "${TD_OTHER_HOME}/.claude/.credentials.json")" "$(exists "${TD_MOUNT_POINT}")"
      }
      When call teardown_state
      The output should eq 'marked=no decoy=yes'
    End

    It 'ignores a marker whose mountpoint is not an absolute path -- a corrupt marker authorizes nothing'
      ( umask 077; : > "${TD_MOUNT_POINT}" )
      ( umask 077; printf 'mountpoint=%s\nclaude_dir_created=false\n' 'relative/path' > "${TD_MARKER}" )
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'mountpoint=%s marker=%s\n' "$(exists "${TD_MOUNT_POINT}")" "$(exists "${TD_MARKER}")"
      }
      When call teardown_state
      The output should eq 'mountpoint=yes marker=no'
      The status should be success
    End

    It 'tolerates a marker with no trailing newline and ignores unknown keys'
      ( umask 077; : > "${TD_MOUNT_POINT}" )
      ( umask 077; printf 'future_field=whatever\nmountpoint=%s\nclaude_dir_created=false' "${TD_MOUNT_POINT}" > "${TD_MARKER}" )
      teardown_state() {
        remove_claude_credentials_state || return 1
        exists "${TD_MOUNT_POINT}"
      }
      When call teardown_state
      The output should eq 'no'
    End

    It 'never follows a symlink standing where the mount point was'
      stage_mount_point
      rm -f "${TD_MOUNT_POINT}"
      TD_LINK_TARGET="${TD_WORK_DIR}/real-secret"
      printf '%s' 'REAL' > "${TD_LINK_TARGET}"
      ln -s "${TD_LINK_TARGET}" "${TD_MOUNT_POINT}"
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'link=%s target=%s\n' \
          "$([ -L "${TD_MOUNT_POINT}" ] && echo yes || echo no)" "$(exists "${TD_LINK_TARGET}")"
      }
      When call teardown_state
      The output should eq 'link=yes target=yes'
    End

    It 'removes the ~/.claude directory it created, but only when nothing else is in it'
      rm -rf "${HOME}/.claude"
      mkdir -p "${HOME}/.claude"
      stage_mount_point true
      teardown_state() {
        remove_claude_credentials_state || return 1
        exists "${HOME}/.claude"
      }
      When call teardown_state
      The output should eq 'no'
    End

    It 'keeps a ~/.claude that holds anything else, even when the marker says ai-sandbox created it'
      stage_mount_point true
      printf '%s' '{}' > "${HOME}/.claude/.claude.json"
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'dir=%s other=%s mountpoint=%s\n' \
          "$(exists "${HOME}/.claude")" "$(exists "${HOME}/.claude/.claude.json")" \
          "$(exists "${TD_MOUNT_POINT}")"
      }
      When call teardown_state
      The output should eq 'dir=yes other=yes mountpoint=no'
    End

    It 'keeps ~/.claude when the marker says ai-sandbox did not create it'
      stage_mount_point false
      teardown_state() {
        remove_claude_credentials_state || return 1
        printf 'dir=%s mountpoint=%s\n' "$(exists "${HOME}/.claude")" "$(exists "${TD_MOUNT_POINT}")"
      }
      When call teardown_state
      The output should eq 'dir=yes mountpoint=no'
    End

    It 'is a no-op with no error when this instance has no credential state at all'
      rm -f "${TD_ARTIFACT}"
      When call remove_claude_credentials_state
      The status should be success
      The stderr should eq ''
    End
  End

  Describe 'command dispatch: mirror-mode credential compose wiring'
    # End-to-end coverage of src/index.sh's regated CLEAN_SLATE either/or.
    # The gate is inline top-level script logic, not a function, so -- same
    # rationale as the other end-to-end Describe blocks in this file -- this
    # runs the real built bin/ai-sandbox.sh via `When run script`.
    #
    # Same shape as the clean-slate fix-ssh block above (docker/security
    # mocks, staged HOME, SSH listener), with clean_slate=false in the
    # persisted config so the run takes the mirror-mode path. fix-ssh is the
    # cheapest of the five intake commands to drive end to end.
    #
    # Assertions are on stderr, the recorded docker argv, and host filesystem
    # state only -- never on stdout, whose per-instance informational lines
    # all go through qecho() and are silenced because fix-ssh is not `detail`,
    # so parse_options() Phase 5 (src/options.sh) defaults QUIET to 1.
    setup() {
      MIRRORCRED_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${MIRRORCRED_WORK_DIR}/cache"
      MIRRORCRED_MOCK_BIN="${MIRRORCRED_WORK_DIR}/mockbin"
      mkdir -p "${MIRRORCRED_MOCK_BIN}"
      MIRRORCRED_DOCKER_LOG="${MIRRORCRED_WORK_DIR}/docker_calls.log"
      : > "${MIRRORCRED_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG="${MIRRORCRED_DOCKER_LOG}"
      config_json='{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false}'
      export DISPATCH_CONFIG_B64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      cat > "${MIRRORCRED_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-mirrorcredtest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"StartedAt"* ]]; then
      # See DISPATCH mock's identical branch above (followup task 005,
      # security-001): wait_for_container_ready()'s freshness check needs a
      # non-empty StartedAt, and the paired freshness exec falls through to
      # this mock's `*) exit 0` catch-all, so any non-empty value works.
      echo "2024-01-01T00:00:00.000000000Z"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${MIRRORCRED_MOCK_BIN}/docker"
      # Shadow `security` so the test never reads the real host Keychain.
      cat > "${MIRRORCRED_MOCK_BIN}/security" <<'MOCK_SECURITY'
#!/bin/bash
exit 1
MOCK_SECURITY
      chmod +x "${MIRRORCRED_MOCK_BIN}/security"
      export PATH="${MIRRORCRED_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1

      # A staged HOME with NO ~/.claude at all -- the Keychain-only host that
      # the stray-0644-file hazard is about.
      MIRRORCRED_FAKE_HOME="${MIRRORCRED_WORK_DIR}/home"
      mkdir -p "${MIRRORCRED_FAKE_HOME}"
      export HOME="${MIRRORCRED_FAKE_HOME}"

      MIRRORCRED_TOKEN_FILE="${MIRRORCRED_WORK_DIR}/token"
      ( umask 077; printf '%s\n' 'sk-ant-oat01-FAKEMIRRORWIRING-000000000000' > "${MIRRORCRED_TOKEN_FILE}" )
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
      unset ANTHROPIC_API_KEY

      MIRRORCRED_SSH_SOCK="${MIRRORCRED_WORK_DIR}/agent.sock"
      python3 -c "
import socket, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${MIRRORCRED_SSH_SOCK}')
s.listen(1)
time.sleep(30)
" &
      MIRRORCRED_SSH_LISTENER_PID=$!
      sleep 0.3
      export SSH_AUTH_SOCK="${MIRRORCRED_SSH_SOCK}"
    }
    cleanup() {
      kill "${MIRRORCRED_SSH_LISTENER_PID}" 2>/dev/null || true
      rm -rf "${MIRRORCRED_WORK_DIR}"
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    It 'stacks claude-credentials.yaml on top of mirror-claude.yaml when a credential is supplied'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${MIRRORCRED_TOKEN_FILE}"
      When run script "$PWD/bin/ai-sandbox.sh" mirrorcredtest fix-ssh
      The status should be success
      # The either/or is no longer an either/or: BOTH are present.
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should include 'docker-compose.mirror-claude.yaml'
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should include 'docker-compose.claude-credentials.yaml'
      # Clean-slate's own overlay is never applied on this path.
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should not include 'docker-compose.claude-auth.yaml'
      # ...and the credential fragment is listed after the directory bind.
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should match pattern '*mirror-claude.yaml*claude-credentials.yaml*'
      # The artifact and the pre-created mount point both exist.
      The path "${XDG_CACHE_HOME}/ai-sandbox/mirrorcredtest/claude-credentials.json" should be file
      The path "${MIRRORCRED_FAKE_HOME}/.claude/.credentials.json" should be file
      The path "${XDG_CACHE_HOME}/ai-sandbox/mirrorcredtest/claude-credentials-mountpoint.created" should be file
    End

    It 'never puts the token into the compose invocation (requirement 6: no argv/env/label exposure)'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${MIRRORCRED_TOKEN_FILE}"
      When run script "$PWD/bin/ai-sandbox.sh" mirrorcredtest fix-ssh
      The status should be success
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should not include 'sk-ant-'
      The stderr should not include 'sk-ant-'
    End

    It 'warns when the host ANTHROPIC_API_KEY would outrank the staged credential'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${MIRRORCRED_TOKEN_FILE}"
      export ANTHROPIC_API_KEY='fake-key-not-a-real-credential'
      When run script "$PWD/bin/ai-sandbox.sh" mirrorcredtest fix-ssh
      The status should be success
      The stderr should include 'OUTRANKS'
    End

    It 'leaves the compose list and the host ~/.claude exactly as before when no credential is supplied'
      When run script "$PWD/bin/ai-sandbox.sh" mirrorcredtest fix-ssh
      The status should be success
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should include 'docker-compose.mirror-claude.yaml'
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should not include 'docker-compose.claude-credentials.yaml'
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should not include 'docker-compose.claude-auth.yaml'
      # No credential means no new host state anywhere: no artifact, no
      # marker, and -- the stray-file check in miniature -- ~/.claude is not
      # even created.
      The path "${XDG_CACHE_HOME}/ai-sandbox/mirrorcredtest/claude-credentials.json" should not be exist
      The path "${XDG_CACHE_HOME}/ai-sandbox/mirrorcredtest/claude-credentials-mountpoint.created" should not be exist
      The path "${MIRRORCRED_FAKE_HOME}/.claude" should not be exist
    End

    It 'never removes or rewrites a pre-existing host credential file'
      mkdir -p "${MIRRORCRED_FAKE_HOME}/.claude"
      printf '%s' '{"claudeAiOauth":{"accessToken":"PRE-EXISTING-HOST-VALUE"}}' \
        > "${MIRRORCRED_FAKE_HOME}/.claude/.credentials.json"
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${MIRRORCRED_TOKEN_FILE}"
      When run script "$PWD/bin/ai-sandbox.sh" mirrorcredtest fix-ssh
      The status should be success
      The contents of file "${MIRRORCRED_FAKE_HOME}/.claude/.credentials.json" should eq '{"claudeAiOauth":{"accessToken":"PRE-EXISTING-HOST-VALUE"}}'
      # ai-sandbox did not create it, so it claims no authority to remove it.
      The path "${XDG_CACHE_HOME}/ai-sandbox/mirrorcredtest/claude-credentials-mountpoint.created" should not be exist
      # The bind still applies -- the container gets this instance's artifact.
      The contents of file "${MIRRORCRED_DOCKER_LOG}" should include 'docker-compose.claude-credentials.yaml'
    End
  End

  Describe 'command dispatch: credential lifecycle and teardown (phase-08/003)'
    # End-to-end coverage of the three lifecycle pieces that are inline
    # top-level script logic rather than functions: the eleventh config-input
    # dimension's round trip, the compose gate that refuses to bind a vanished
    # artifact, and the delete/clean/stop teardown arms.
    #
    # Same shape as the compose-wiring block above (docker/security mocks,
    # staged HOME, SSH listener), plus an env log the mocked `docker` writes
    # on every invocation: the config record and the presence label are
    # exported into compose's environment rather than passed on argv, so the
    # docker argv log cannot see them.
    setup() {
      LIFECYCLE_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${LIFECYCLE_WORK_DIR}/cache"
      LIFECYCLE_MOCK_BIN="${LIFECYCLE_WORK_DIR}/mockbin"
      mkdir -p "${LIFECYCLE_MOCK_BIN}"
      LIFECYCLE_DOCKER_LOG="${LIFECYCLE_WORK_DIR}/docker_calls.log"
      : > "${LIFECYCLE_DOCKER_LOG}"
      export DISPATCH_DOCKER_LOG="${LIFECYCLE_DOCKER_LOG}"
      LIFECYCLE_ENV_LOG="${LIFECYCLE_WORK_DIR}/docker_env.log"
      : > "${LIFECYCLE_ENV_LOG}"
      export LIFECYCLE_ENV_LOG
      # No other instance is running unless an example says otherwise.
      export LIFECYCLE_OTHER_INSTANCES=''
      # A container created WITH a mirror-mode credential: the eleventh field
      # is what a flagless invocation rehydrates.
      config_json='{"version":1,"profiles":[],"mode":"","no_isolate_config":false,"clean_slate":false,"marketplaces":[],"plugins":[],"enable_all_plugins":false,"claude_credentials":true}'
      export DISPATCH_CONFIG_B64="$(printf '%s' "${config_json}" | base64 | tr -d '\n')"
      cat > "${LIFECYCLE_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
printf '%s\n' "$*" >> "${DISPATCH_DOCKER_LOG}"
{
  printf 'AI_SANDBOX_CLAUDE_CREDENTIALS=%s\n' "${AI_SANDBOX_CLAUDE_CREDENTIALS:-unset}"
  # Decoded here rather than in the assertion: the config record reaches
  # compose base64-encoded in the environment, and what matters about it is
  # that it carries a boolean and no token.
  printf 'CONFIG_JSON=%s\n' "$(printf '%s' "${AI_SANDBOX_CONFIG_B64:-}" | base64 -d 2>/dev/null)"
} >> "${LIFECYCLE_ENV_LOG}"
case "$1" in
  info) exit 0 ;;
  ps)
    if [[ "$*" == *"ai.sandbox.claude-credentials=true"* ]]; then
      # The teardown cross-instance gate's own query.
      printf '%s' "${LIFECYCLE_OTHER_INSTANCES}"
    else
      echo "ai-sandbox-lifecycletest"
    fi
    exit 0
    ;;
  inspect)
    if [[ "$*" == *"ai.sandbox.config"* ]]; then
      echo "${DISPATCH_CONFIG_B64}"
    elif [[ "$*" == *"State.Status"* ]]; then
      # Reported as exited so delete/stop/clean skip confirm_stop_running().
      echo "exited"
    elif [[ "$*" == *"StartedAt"* ]]; then
      # See DISPATCH mock's identical branch (test/unit/ai_sandbox_spec.sh,
      # `fix-ssh` end-to-end dispatch block above, followup task 005,
      # security-001): wait_for_container_ready()'s freshness check needs a
      # non-empty StartedAt, and the paired freshness exec falls through to
      # this mock's `*) exit 0` catch-all, so any non-empty value works.
      echo "2024-01-01T00:00:00.000000000Z"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${LIFECYCLE_MOCK_BIN}/docker"
      cat > "${LIFECYCLE_MOCK_BIN}/security" <<'MOCK_SECURITY'
#!/bin/bash
exit 1
MOCK_SECURITY
      chmod +x "${LIFECYCLE_MOCK_BIN}/security"
      export PATH="${LIFECYCLE_MOCK_BIN}:${PATH}"
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1

      LIFECYCLE_FAKE_HOME="${LIFECYCLE_WORK_DIR}/home"
      mkdir -p "${LIFECYCLE_FAKE_HOME}/.claude"
      export HOME="${LIFECYCLE_FAKE_HOME}"

      LIFECYCLE_INSTANCE_DIR="${XDG_CACHE_HOME}/ai-sandbox/lifecycletest"
      LIFECYCLE_ARTIFACT="${LIFECYCLE_INSTANCE_DIR}/claude-credentials.json"
      LIFECYCLE_MARKER="${LIFECYCLE_INSTANCE_DIR}/claude-credentials-mountpoint.created"
      LIFECYCLE_MOUNT_POINT="${LIFECYCLE_FAKE_HOME}/.claude/.credentials.json"

      # A syntactically-valid but entirely fabricated token string: it
      # authenticates nothing and exists only to get past
      # validate_claude_token_file()'s shape check. Same convention as the
      # compose-wiring block above.
      LIFECYCLE_TOKEN_FILE="${LIFECYCLE_WORK_DIR}/token"
      ( umask 077; printf '%s\n' 'sk-ant-oat01-NOT-A-REAL-TOKEN-000000000' > "${LIFECYCLE_TOKEN_FILE}" )
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
      unset ANTHROPIC_API_KEY

      LIFECYCLE_SSH_SOCK="${LIFECYCLE_WORK_DIR}/agent.sock"
      python3 -c "
import socket, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${LIFECYCLE_SSH_SOCK}')
s.listen(1)
time.sleep(30)
" &
      LIFECYCLE_SSH_LISTENER_PID=$!
      sleep 0.3
      export SSH_AUTH_SOCK="${LIFECYCLE_SSH_SOCK}"
    }
    cleanup() {
      kill "${LIFECYCLE_SSH_LISTENER_PID}" 2>/dev/null || true
      rm -rf "${LIFECYCLE_WORK_DIR}"
      unset AI_SANDBOX_CLAUDE_TOKEN_FILE
      unset AI_SANDBOX_CLAUDE_CREDENTIALS_FILE
    }
    Before 'setup'
    After 'cleanup'

    # The state a previous credentialed run of this instance would have left.
    stage_prior_run_state() {
      mkdir -p "${LIFECYCLE_INSTANCE_DIR}"
      ( umask 077; printf '%s' '{"claudeAiOauth":{"accessToken":"FAKE-PRIOR-RUN-VALUE"}}' > "${LIFECYCLE_ARTIFACT}" )
      ( umask 077; : > "${LIFECYCLE_MOUNT_POINT}" )
      ( umask 077; printf 'mountpoint=%s\nclaude_dir_created=false\n' "${LIFECYCLE_MOUNT_POINT}" > "${LIFECYCLE_MARKER}" )
    }

    It 'records the credential dimension as a boolean in the config record, with no token anywhere near it'
      export AI_SANDBOX_CLAUDE_TOKEN_FILE="${LIFECYCLE_TOKEN_FILE}"
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest fix-ssh
      The status should be success
      The contents of file "${LIFECYCLE_ENV_LOG}" should include '"claude_credentials": true'
      The contents of file "${LIFECYCLE_ENV_LOG}" should include 'AI_SANDBOX_CLAUDE_CREDENTIALS=true'
      # The record is base64 but not secret -- `detail` renders it decoded
      # straight back to the user -- so it must never carry the token.
      The contents of file "${LIFECYCLE_ENV_LOG}" should not include 'sk-ant-'
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should not include 'sk-ant-'
    End

    It 'reproduces the instance composition on a flagless invocation, from the restored dimension and the surviving artifact'
      # The whole point of persisting the dimension: no token in the
      # environment at all, and the credential fragment still applies -- so
      # running_config_matches() sees the same presence value the container
      # was created with and nothing prompts a recreate.
      stage_prior_run_state
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest fix-ssh
      The status should be success
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should include 'docker-compose.claude-credentials.yaml'
      The contents of file "${LIFECYCLE_ENV_LOG}" should include 'AI_SANDBOX_CLAUDE_CREDENTIALS=true'
      The contents of file "${LIFECYCLE_ENV_LOG}" should include '"claude_credentials": true'
      The stderr should not include 'UNAUTHENTICATED'
    End

    It 'refuses to bind a vanished artifact and says the container will start unauthenticated'
      # Docker would create a DIRECTORY at a missing bind source. The restored
      # dimension is not enough on its own; the artifact has to be there.
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest fix-ssh
      The status should be success
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should include 'docker-compose.mirror-claude.yaml'
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should not include 'docker-compose.claude-credentials.yaml'
      The contents of file "${LIFECYCLE_ENV_LOG}" should include 'AI_SANDBOX_CLAUDE_CREDENTIALS=false'
      The contents of file "${LIFECYCLE_ENV_LOG}" should include '"claude_credentials": false'
      The stderr should include 'UNAUTHENTICATED'
    End

    It 'delete removes the artifact, the marker, and the empty mount point it created'
      stage_prior_run_state
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest delete
      The status should be success
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should include ' down'
      The path "${LIFECYCLE_ARTIFACT}" should not be exist
      The path "${LIFECYCLE_MARKER}" should not be exist
      The path "${LIFECYCLE_MOUNT_POINT}" should not be exist
      # Followup 5bp3(a): the per-instance cache directory (and the
      # docker-compose.generated.yaml this very invocation regenerates near
      # the top of src/index.sh, before dispatch) is now removed too --
      # closing the gap the phase-08/003 task doc's own Assumptions had left
      # open (see remove_instance_cache_dir(), src/utils.sh).
      The path "${LIFECYCLE_INSTANCE_DIR}" should not be exist
    End

    It 'clean removes the same credential state as delete'
      stage_prior_run_state
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest clean
      The status should be success
      The path "${LIFECYCLE_ARTIFACT}" should not be exist
      The path "${LIFECYCLE_MARKER}" should not be exist
      The path "${LIFECYCLE_MOUNT_POINT}" should not be exist
      # Followup 5bp3(a) -- see the `delete` example above.
      The path "${LIFECYCLE_INSTANCE_DIR}" should not be exist
      # The mock docker's `ps` always reports a container using the image, so
      # the instance-scoped image step keeps it and says so on stderr.
      The stderr should include 'Kept image'
    End

    It 'delete leaves a mount point that has content, even though the marker names it'
      stage_prior_run_state
      printf '%s' '{"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-SINCE"}}' > "${LIFECYCLE_MOUNT_POINT}"
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest delete
      The status should be success
      The contents of file "${LIFECYCLE_MOUNT_POINT}" should eq '{"claudeAiOauth":{"accessToken":"REAL-HOST-LOGIN-SINCE"}}'
      The path "${LIFECYCLE_ARTIFACT}" should not be exist
    End

    It 'delete leaves the shared mount point alone while another credentialed instance is running'
      stage_prior_run_state
      export LIFECYCLE_OTHER_INSTANCES='ai-sandbox-otherinstance'
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest delete
      The status should be success
      # The empty 0600 file stays, and the next instance to start reuses it.
      The path "${LIFECYCLE_MOUNT_POINT}" should be file
      The path "${LIFECYCLE_ARTIFACT}" should not be exist
      The path "${LIFECYCLE_MARKER}" should not be exist
      The stderr should include 'left the empty Claude credential mount point'
    End

    It 'stop removes nothing -- the same container is started again through the same bind'
      stage_prior_run_state
      When run script "$PWD/bin/ai-sandbox.sh" lifecycletest stop
      The status should be success
      The contents of file "${LIFECYCLE_DOCKER_LOG}" should include ' stop'
      The path "${LIFECYCLE_ARTIFACT}" should be file
      The path "${LIFECYCLE_MARKER}" should be file
      The path "${LIFECYCLE_MOUNT_POINT}" should be file
    End
  End

  Describe 'command dispatch: --allow-plugin notice when preflight does not apply'
    # When --allow-plugin is provided on a verb or in a mode where the plugin
    # preflight does not run (stop, detail, static mode), src/index.sh emits a
    # "not recorded" notice. These examples run the built script end to end
    # (docker mocked) so they exercise the real notice, not a copy of it.
    setup() {
      NOTICE_WORK_DIR="$(mktemp -d)"
      export XDG_CACHE_HOME="${NOTICE_WORK_DIR}/cache"
      NOTICE_MOCK_BIN="${NOTICE_WORK_DIR}/mockbin"
      mkdir -p "${NOTICE_MOCK_BIN}"
      cat > "${NOTICE_MOCK_BIN}/docker" <<'MOCK_DOCKER'
#!/bin/bash
case "$1" in
  info) exit 0 ;;
  ps) echo "ai-sandbox-noticetest"; exit 0 ;;
  inspect)
    if [[ "$*" == *"State.Status"* ]]; then
      echo "exited"
    elif [[ "$*" == *"StartedAt"* ]]; then
      echo "2024-01-01T00:00:00.000000000Z"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
MOCK_DOCKER
      chmod +x "${NOTICE_MOCK_BIN}/docker"
      printf '#!/bin/bash\nexit 1\n' > "${NOTICE_MOCK_BIN}/security"
      chmod +x "${NOTICE_MOCK_BIN}/security"
      export PATH="${NOTICE_MOCK_BIN}:${PATH}"
      # Skip the real preflight so the mirror-mode example never inspects the
      # host; the skip path prints a different ("Note: ... acknowledgement not
      # recorded") message, so assertions target the index.sh notice's own text.
      export AI_SANDBOX_SKIP_PLUGIN_CHECK=1
      NOTICE_FAKE_HOME="${NOTICE_WORK_DIR}/home"
      mkdir -p "${NOTICE_FAKE_HOME}/.claude"
      export HOME="${NOTICE_FAKE_HOME}"
      NOTICE_SSH_SOCK="${NOTICE_WORK_DIR}/agent.sock"
      python3 -c "
import socket, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind('${NOTICE_SSH_SOCK}')
s.listen(1)
time.sleep(30)
" &
      NOTICE_SSH_LISTENER_PID=$!
      sleep 0.3
      export SSH_AUTH_SOCK="${NOTICE_SSH_SOCK}"
    }
    cleanup() {
      kill "${NOTICE_SSH_LISTENER_PID}" 2>/dev/null || true
      rm -rf "${NOTICE_WORK_DIR}"
    }
    Before 'setup'
    After 'cleanup'

    It 'notice appears for non-preflight verb (stop) with --allow-plugin IDs'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest stop --allow-plugin test-plugin
      The status should be success
      The stderr should include 'Notice: --allow-plugin test-plugin not recorded'
      The stderr should include "does not run for 'stop' in mirror mode"
    End

    It 'notice appears for non-preflight verb (detail) with --allow-plugin IDs'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest detail --allow-plugin test-plugin
      The stdout should include 'Sandbox: noticetest'
      The stderr should include 'Notice: --allow-plugin test-plugin not recorded'
      The stderr should include "does not run for 'detail' in mirror mode"
    End

    It 'notice appears in static mode (--clean) with --allow-plugin IDs'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest fix-ssh --clean --allow-plugin test-plugin
      The stderr should include 'Notice: --allow-plugin test-plugin not recorded'
      The stderr should include "does not run for 'fix-ssh' in static mode"
    End

    It 'notice does not appear when --allow-plugin is absent'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest stop
      The status should be success
      The stderr should not include 'Notice: --allow-plugin'
    End

    It 'notice is suppressed under explicit quiet (-q)'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest stop -q --allow-plugin test-plugin
      The status should be success
      The stderr should not include 'not recorded'
    End

    It 'notice does not appear on a preflight verb (fix-ssh) in mirror mode'
      When run script "$PWD/bin/ai-sandbox.sh" noticetest fix-ssh --allow-plugin test-plugin
      The status should be success
      The stderr should not include 'Notice: --allow-plugin'
      The stderr should not include 'does not run for'
    End
  End

  Describe 'require_tools / require_compose_v2 host-tool preflight'
    # PATH is narrowed to a scratch dir holding stub executables, so `command -v`
    # sees exactly the tools each example puts there. The helpers `exit` on
    # failure, so they are wrapped in subshells.
    rt_setup() {
      RT_DIR="$(mktemp -d)"
      RT_SAVED_PATH="${PATH}"
    }
    rt_cleanup() {
      PATH="${RT_SAVED_PATH}"
      rm -rf "${RT_DIR}"
    }
    rt_stub() {
      local t
      for t in "$@"; do
        printf '#!/bin/sh\nexit 0\n' > "${RT_DIR}/${t}"
        chmod +x "${RT_DIR}/${t}"
      done
    }
    rt_run() { ( PATH="${RT_DIR}"; require_tools "$@" ); }
    Before 'rt_setup'
    After 'rt_cleanup'

    It 'is silent and succeeds when every tool is present, even under -v'
      rt_stub docker jq node
      QUIET=0
      When call rt_run docker jq node
      The status should be success
      The output should eq ''
      The error should eq ''
    End

    It 'reports a missing docker with the Docker Desktop hint and exit 3'
      rt_stub jq node
      When call rt_run docker jq node
      The status should eq 3
      The output should eq ''
      The error should include "'docker'"
      The error should include 'Docker Desktop'
    End

    It 'reports a missing jq with the brew hint and exit 3'
      rt_stub docker node
      When call rt_run docker jq node
      The status should eq 3
      The output should eq ''
      The error should include "'jq'"
      The error should include 'brew install jq'
    End

    It 'reports a missing node with the Node.js hint and exit 3'
      rt_stub docker jq
      When call rt_run docker jq node
      The status should eq 3
      The output should eq ''
      The error should include "'node'"
      The error should include 'Node.js'
    End

    It 'reports only the first missing tool'
      When call rt_run docker jq
      The status should eq 3
      The output should eq ''
      The error should include "'docker'"
      The error should not include "'jq'"
    End

    It 'require_compose_v2 is silent and succeeds when docker compose version works'
      docker() { [ "$1" = "compose" ] && [ "$2" = "version" ]; }
      When call require_compose_v2
      The status should be success
      The output should eq ''
      The error should eq ''
    End

    It 'require_compose_v2 gives its own message and exit 3 when compose is missing'
      docker() { return 1; }
      rt_compose() ( require_compose_v2 )
      When call rt_compose
      The status should eq 3
      The output should eq ''
      The error should include 'Compose v2'
      The error should not include 'required tool'
    End

    It 'end-to-end: ls with no docker on PATH exits 3, not 127, and prints no Instances: header'
      rt_e2e() { env PATH=/usr/bin:/bin "$PWD/bin/ai-sandbox.sh" ls; }
      # Only meaningful when docker is not in /usr/bin:/bin on this host.
      if [ -x /usr/bin/docker ] || [ -x /bin/docker ]; then Skip 'docker present in /usr/bin or /bin'; fi
      When call rt_e2e
      The status should eq 3
      The output should eq ''
      The error should include "'docker'"
    End

    # A failing docker stub (every subcommand exits 1) fronts the real PATH so
    # node/jq resolve; nothing real is touched. Verbs that start/build
    # containers must fail on the Compose v2 check (exit 3); exec-class verbs
    # must not even run it (they fail later, at the daemon check, not with exit 3).
    rt_e2e_verb() {
      printf '#!/bin/sh\nexit 1\n' > "${RT_DIR}/docker"
      chmod +x "${RT_DIR}/docker"
      env PATH="${RT_DIR}:${RT_SAVED_PATH}" "$PWD/bin/ai-sandbox.sh" "$@"
    }
    It 'end-to-end: a container-starting verb fails the Compose v2 check with exit 3'
      When call rt_e2e_verb mybox start
      The status should eq 3
      The output should eq ''
      The error should include 'Compose v2'
    End

    It 'end-to-end: an exec verb skips the Compose v2 check'
      When call rt_e2e_verb mybox user-exec true
      The status should not eq 3
      The output should eq ''
      The error should not include 'Compose v2'
    End

    It 'end-to-end: help still works with no docker/jq/node on PATH'
      rt_e2e_help() { env PATH=/usr/bin:/bin "$PWD/bin/ai-sandbox.sh" help; }
      When call rt_e2e_help
      The status should be success
      The output should include 'Usage'
    End
  End
End
