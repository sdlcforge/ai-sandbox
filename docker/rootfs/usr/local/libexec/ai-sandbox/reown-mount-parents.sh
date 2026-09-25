# shellcheck shell=bash
# Sourced (never executed directly) by:
#   - docker/rootfs/etc/cont-init.d/00-reown-mount-parents (root, at boot)
#   - docker/rootfs/usr/local/bin/sandbox-volumes's `reown` verb (host user,
#     via sudo for the chown step)
#
# Chowns root-owned intermediate parent directories Docker auto-created while
# setting up a bind mount destination nested under $HOME.
#
# When a bind mount's destination doesn't already exist on the target
# filesystem, Docker creates every missing path segment as root before any
# process -- including this container's own init -- has run as the invoking
# user. So a mount landing at, say, ${HOME}/.local/share/<something> leaves
# ${HOME}/.local and ${HOME}/.local/share as root:root drwxr-xr-x, and the
# invoking uid can't create any sibling path under them (e.g. `mkdir -p
# ${HOME}/.local/state/...` fails with "Permission denied"). This is a
# generic hazard for ANY mount landing two or more path segments below
# $HOME -- ~/.config and ~/playground sit directly under $HOME (one segment)
# so they never trigger it, but a profile `mounts:` entry, a volume-maps
# entry, or a file:// marketplace mount can land arbitrarily deep (followup
# IL38).
#
# Deliberately walks ONLY the ancestor directories strictly between $HOME and
# each mount's own target -- never the target itself, and never descends into
# it. The target already reflects the host directory's real ownership via the
# bind mount; chowning into (or below) it would fight the bind mount.
#
# `stat` (read-only, metadata on a directory entry) needs no privilege beyond
# ordinary search permission on its ancestors -- the exact permission bits
# Docker leaves on its auto-created parents (0755) -- so only the mutating
# `chown` step is ever routed through sudo, per least-privilege.
#
# $1 home directory, absolute, no trailing slash
# $2 owner to chown to (used as "$2:$2")
# $3 "true" to run the chown step via sudo (sandbox-volumes' unprivileged
#    caller); anything else (including unset/absent) chowns directly -- the
#    cont-init caller, which is already root
ai_sandbox_reown_mount_parents() {
    local home="$1" owner="$2" sudo_cmd=""
    [ "${3:-}" = "true" ] && sudo_cmd="sudo"
    local mnt parent uid
    while IFS= read -r mnt; do
        [ -n "${mnt}" ] || continue
        case "${mnt}" in
            "${home}"/*) ;;
            *) continue ;;
        esac
        parent="$(dirname "${mnt}")"
        while [ "${parent}" != "${home}" ]; do
            case "${parent}" in
                "${home}"/*) ;;
                *) break ;; # walked past $HOME's own ancestry; stop
            esac
            # Stop climbing the moment a directory is no longer root-owned:
            # everything above it was either never wrong or already fixed by
            # an earlier pass (this boot's cont-init stage, or a previous
            # `reown` run).
            uid="$(stat -c '%u' "${parent}" 2>/dev/null)" || break
            [ "${uid}" = "0" ] || break
            # shellcheck disable=SC2086 # sudo_cmd is an intentional command-prefix word-split (empty when unused)
            ${sudo_cmd} chown "${owner}:${owner}" "${parent}" 2>/dev/null || true
            parent="$(dirname "${parent}")"
        done
    done < <(findmnt -n --raw -o TARGET 2>/dev/null)
}
