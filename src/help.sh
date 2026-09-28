# shellcheck shell=bash

function print_version() {
    local version
    version="$(get_version)" || return 1
    printf 'ai-sandbox %s\n' "$version"
}

function print_help() {
    cat <<'EOF'
ai-sandbox — run isolated, containerized AI dev environments.

Usage:
  ai-sandbox <command> [args...]         Global command
  ai-sandbox <name> [command] [args...]  Per-instance command (default: enter)
  ai-sandbox                             Enter the default sandbox instance
  ai-sandbox ls                          List all sandboxes (instances and profiles)

Global commands:
  instances ls                       List all managed sandbox instances.
  instances create <name> [options]  Create and start a new sandbox instance. Options: the Config
                                     options below, plus:
                                       --enter            Open a shell after creating.
  profiles ls                        List all available profiles.
  profiles create <name> [options]   Scaffold a new profile YAML by auto-discovering skills,
                                      hooks, and agents. Options:
                                       --mode <mode>      mirror or static (default: mirror).
                                       --output <path>    Write to <path> instead of the default location.
                                       --plugins <names>  Comma-separated plugin names to include.
  kill-local-ai [--dry-run] [-y]     List, then (after confirmation) kill host claude/plugin processes
                                      that conflict with sandboxes. --dry-run only lists.
  help, -h, --help                   Show this message.
  --version                          Print the ai-sandbox version and exit.

Per-instance commands (ai-sandbox <name> <command>):
  enter              Start the container (if needed) and open a shell. (default)
  start              Start in the background; do not attach.
  stop               Stop the container (preserved; restart with start/enter).
  delete             Remove the container (docker compose down). For a name that
                     resolves to a profile instead, removes its YAML file (e.g.
                     'ai-sandbox <profile-name> delete').
  attach             Attach a shell to an already-running container.
  detail             Show container state, built images, and runability. For
                     a name that resolves to a profile instead, prints its
                     raw YAML content.
  build              Build the image for the resolved profile composition.
  clean              Delete the container and this instance's image(s) (images
                     still used by another container are kept).
  clean --all        Also delete ALL ai-sandbox:* images, after confirmation
                     (-y skips the prompt; refuses without a TTY unless -y).
  up                 Bring up the container (docker-compose style).
  fix-ssh            Recreate the container with the current SSH_AUTH_SOCK mounted.
  user-exec <cmd>    Run <cmd> inside the container as the host user.
  root-exec <cmd>    Run <cmd> inside the container as root.
  <other>            Forwarded to docker compose (e.g. 'logs -f', 'exec').

Config options (instances create, and per-instance start/enter/up; go AFTER the
command word or the instance name, e.g. 'ai-sandbox enter --no-isolate-config'):
  --profile <name>   Compose a named profile. Repeatable.
  --mode <mode>      Override mode: mirror or static.
  --no-isolate-config  Share host ~/.config (read-write).
  --static-playground  Give ~/playground a copy-on-write overlay (writes stay in the container).
  --add-marketplace <ref>  Register a plugin marketplace (https:// or file://). Repeatable;
                     file:// paths are auto-mounted read-only into the container.
  --enable-plugin <name>  Enable a named plugin from any registered marketplace. Repeatable.
  --enable-all       Enable all plugins from the last marketplace.
  --allow-egress <host-or-ip-or-cidr>:<port>  Allow outbound traffic to an additional
                     host/IP/CIDR on the given port. Repeatable.
  --add-host <name>:<ip>  Add an /etc/hosts entry (IPv4) to the container. Repeatable.
  --allow-plugin <id>  Acknowledge an unknown plugin, MCP server or hooks block (<plugin>, mcp:<server>,
                     hooks:<user|project|local>) for the plugin safety preflight; recorded in
                     ~/.config/ai-sandbox/allowed-plugins. Repeatable.
  --clean            Start with no host ~/.claude bind-mount, no ~/.config overlay, and no
                     plugin dir mounts. Implies static mode. Container gets a fresh empty
                     ~/.claude; Claude Code is still installed.

Options (global; also accepted before the command word):
  -y, --yes          Skip confirmation prompts (stopping/recreating a container, clean --all, kill-local-ai).
  -q, --quiet        Suppress informational output and notices (errors still print).
  -v, --verbose      Show detailed progress output.
  --version          Print the ai-sandbox version and exit.

Options (detail only):
  --json             Emit machine-readable JSON.
  --test-check       Silent pre-flight gate; exits 0 if startable, 1 otherwise.

Environment:
  AI_SANDBOX_SKIP_PLUGIN_CHECK=1       Skip the plugin safety preflight entirely.
  AI_SANDBOX_CLAUDE_TOKEN_FILE=<path>  Path to file containing a claude setup-token.
  AI_SANDBOX_START_READY_TIMEOUT=<s>   Seconds start/enter/up/create wait for the container to finish
                                       initializing (default 300).

Exit codes:
  0  Success.
  1  General runtime failure (also: a declined confirmation prompt).
  2  Usage error (bad or misplaced flag, bad value or name, unknown name or sub-verb).
  3  Precondition not met (host plugin conflict, Docker daemon unavailable, missing host tool,
     confirmation required but no TTY and no -y).
  4  Reserved: the instance is not running (not emitted yet).
  5  The container failed to finish initializing (readiness timeout or halt).
  'detail --test-check' exits 0 if startable, 1 otherwise.
  user-exec, root-exec, and docker compose passthrough return the forwarded command's own status.
EOF
}
