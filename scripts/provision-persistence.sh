#!/usr/bin/env bash
set -euo pipefail
# Keeps the user's systemd instance (and anything running under it — a
# detached tmux server included) alive with zero active login sessions, brings
# it back if it is killed, and contains memory exhaustion to one agent.
#
# Not a chezmoi run_ script on purpose: `loginctl enable-linger` needs root,
# and `chezmoi apply` runs unattended (CI, devcontainers, first-boot
# bootstrap) where a sudo password prompt would hang the apply. Run this once
# per machine.
#
#   sudo scripts/provision-persistence.sh
#
# Idempotent — re-running never restarts the running user manager.

TARGET_USER=${TARGET_USER:-${SUDO_USER:-}}

die() { echo "provision-persistence: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }

[ "$(id -u)" = 0 ] || die "must run as root — try: sudo $0"
[ -n "$TARGET_USER" ] || die "no target user — run via sudo, or set TARGET_USER"
command -v loginctl &>/dev/null || die "needs loginctl (systemd-logind)"
target_uid=$(id -u "$TARGET_USER") || die "no such user: $TARGET_USER"

step "Enabling linger for $TARGET_USER"
if loginctl show-user "$TARGET_USER" -p Linger 2>/dev/null | grep -q '^Linger=yes$'; then
    echo "already enabled"
else
    loginctl enable-linger "$TARGET_USER"
    echo "enabled"
fi

# ROOT exists so the tests can run this script against a scratch tree.
ROOT=${ROOT:-}
units=$ROOT/etc/systemd
runtime_dir=/run/user/$target_uid
as_user() { runuser -u "$TARGET_USER" -- env XDG_RUNTIME_DIR="$runtime_dir" "$@"; }

# Everything below is enforced by the kernel. systemd-oomd is kept out: on
# systemd 255 its kill of a multi-threaded cgroup reports failure after killing
# it, so it moves on and can take every candidate in one pass.

# The caps are sized from RAM. T3 Code sets MemoryHigh on its agents slice to
# max(RAM - 6G, RAM / 2) and the shared cap sits 512M under it. Where that is
# less than one agent's own 4G (RAM under 9 GiB), the caps would kill agents in
# normal use, so such a host gets only the manager's recovery settings.
mem_kb=$(awk '/^MemTotal:/{print $2}' "$ROOT/proc/meminfo")
high_kb=$((mem_kb - 6 * 1024 * 1024))
if [ "$high_kb" -lt $((mem_kb / 2)) ]; then high_kb=$((mem_kb / 2)); fi
agents_mb=$((high_kb / 1024 - 512))
capped=yes
if [ "$agents_mb" -lt 4096 ]; then capped=no; fi
# One agent may use 8G for a large build, but only where that still leaves the
# others 4G of the shared cap (RAM of 18.5 GiB and up).
agent_gb=4
if [ "$agents_mb" -ge 12288 ]; then agent_gb=8; fi

recovery=$units/system/user@$target_uid.service.d/50-oom-recovery.conf
user_caps=$units/system/user-$target_uid.slice.d/50-oom-containment.conf
agents_caps=$units/user/app-t3code.slice.d/50-oom-containment.conf
agent_caps=$units/user/t3code-.scope.d/50-oom-containment.conf

step "Keeping user@$target_uid.service out of systemd-oomd's reach"
# The distro has oomd watch this whole cgroup, so its own init.scope is a kill
# candidate. Linger only starts the manager at boot, hence Restart=. The 50-
# prefix must sort after the distro's 10-oomd-user-service-defaults.conf.
mkdir -p "${recovery%/*}"
cat >"$recovery" <<'EOF'
[Service]
Restart=always
ManagedOOMMemoryPressure=auto
EOF

if [ "$capped" = no ]; then
    step "Skipping the memory caps"
    echo "agents together would get ${agents_mb}M, less than one agent's 4G; only the"
    echo "manager restart applies here, with no protection from a runaway agent."
    # devbox-health reads this to tell a deliberate skip from a lost cap.
    echo '# memory caps skipped: host too small' >>"$recovery"
    rm -f "$user_caps" "$agents_caps" "$agent_caps"
else
    step "Capping everything $TARGET_USER runs"
    # Backstop for what runs outside the agents' slice. The rest of RAM is for
    # system services, the kernel and compressed swap, which no cgroup is
    # charged for. The swap cap stands in for a smaller swapfile without
    # needing a swapoff.
    mkdir -p "${user_caps%/*}"
    cat >"$user_caps" <<'EOF'
[Slice]
MemoryMax=85%
MemorySwapMax=6G
EOF

    step "Capping all agents together"
    # A throttled slice stalls without ever reaching a kill, and T3 rewrites
    # MemoryHigh, so cap its parent slice just below: the throttle is never hit.
    mkdir -p "${agents_caps%/*}"
    cat >"$agents_caps" <<EOF
[Slice]
MemoryMax=${agents_mb}M
MemorySwapMax=4G
EOF

    step "Capping each agent"
    # The kernel kills the largest process, not the culprit, so a runaway made
    # of many small processes would take its neighbours first. Its own cap keeps
    # the kill inside the agent that ran it. Applies to every t3code-*.scope.
    mkdir -p "${agent_caps%/*}"
    cat >"$agent_caps" <<EOF
[Scope]
MemoryMax=${agent_gb}G
MemorySwapMax=1G
EOF
fi

step "Loading the new settings"
systemctl daemon-reload
if [ -e "$ROOT$runtime_dir/systemd/private" ]; then
    as_user systemctl --user daemon-reload
fi
systemctl show "user@$target_uid.service" -p Restart -p ManagedOOMMemoryPressure
systemctl show "user-$target_uid.slice" -p MemoryMax -p MemorySwapMax
if [ "$capped" = yes ]; then
    echo "agents together: MemoryMax=${agents_mb}M, each agent: MemoryMax=${agent_gb}G"
fi

step "Done"
echo "systemd --user, and anything under it (a detached tmux server), now"
echo "survives the last SSH session closing. See docs/persistence.md."
