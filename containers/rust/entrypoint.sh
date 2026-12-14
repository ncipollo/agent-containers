#!/bin/bash
# Runs as root: prepares the persistent home volume, then drops to `agent`.
set -euo pipefail

HOME_DIR=/home/agent

# First boot on a fresh volume: seed the skeleton and workspace.
if [ ! -f "$HOME_DIR/.agent-seeded" ]; then
    cp -rn /etc/skel/. "$HOME_DIR"/ 2>/dev/null || true
    mkdir -p "$HOME_DIR/work" "$HOME_DIR/.claude" "$HOME_DIR/.config" "$HOME_DIR/.cargo"
    touch "$HOME_DIR/.agent-seeded"
    chown -R agent:agent "$HOME_DIR"
fi

# Cheap ownership check on later boots; a full recursive chown would be slow
# once cargo caches accumulate.
if [ "$(stat -c %u "$HOME_DIR")" != "$(id -u agent)" ]; then
    chown -R agent:agent "$HOME_DIR"
fi

# Periodically hand freed blocks back to the host. The rootfs and home volume
# are sparse disk images; without discards, deleted files (cargo target dirs,
# sccache) keep their blocks allocated on the host forever. Needs
# CAP_SYS_ADMIN, which the launcher grants via --cap-add.
TRIM_INTERVAL="${AGENT_TRIM_INTERVAL:-300}"
if [ "$TRIM_INTERVAL" -gt 0 ] 2>/dev/null; then
    if fstrim "$HOME_DIR" >/dev/null 2>&1; then
        (
            while sleep "$TRIM_INTERVAL"; do
                fstrim / >/dev/null 2>&1 || true
                fstrim "$HOME_DIR" >/dev/null 2>&1 || true
            done
        ) </dev/null >/dev/null 2>&1 &
        disown
    else
        echo "warning: fstrim not permitted (missing CAP_SYS_ADMIN?); disk images won't shrink automatically" >&2
    fi
fi

if [ "$#" -eq 0 ]; then
    set -- claude
fi

exec setpriv --reuid=agent --regid=agent --init-groups \
    env HOME="$HOME_DIR" USER=agent LOGNAME=agent "$@"
