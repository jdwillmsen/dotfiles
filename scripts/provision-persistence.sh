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
watch_bin=$ROOT/usr/local/lib/devbox/oomd-watch-agents
runtime_dir=/run/user/$target_uid
as_user() { runuser -u "$TARGET_USER" -- env XDG_RUNTIME_DIR="$runtime_dir" "$@"; }

step "Keeping user@$target_uid.service out of systemd-oomd's reach"
# The distro has oomd watch this whole cgroup, so its own init.scope is a kill
# candidate, and losing that takes down every service and agent at once. Linger
# only starts the manager at boot, hence Restart=. The 50- prefix must sort
# after the distro's 10-oomd-user-service-defaults.conf to win.
mkdir -p "$units/system/user@$target_uid.service.d"
cat >"$units/system/user@$target_uid.service.d/50-oom-recovery.conf" <<'EOF'
[Service]
Restart=always
ManagedOOMMemoryPressure=auto
EOF

step "Capping everything $TARGET_USER runs"
# Backstop for what runs outside the agents slice. There is deliberately no
# MemoryHigh: it would throttle here forever instead of reaching the kill.
# The swap cap stands in for a smaller swapfile without needing a swapoff.
mkdir -p "$units/system/user-$target_uid.slice.d"
cat >"$units/system/user-$target_uid.slice.d/50-oom-containment.conf" <<'EOF'
[Slice]
MemoryMax=90%
MemorySwapMax=6G
EOF

step "Containing agents to their own slice"
# T3 Code puts each agent in its own scope under this slice and sets a
# MemoryHigh below its MemoryMax. Once swap is full that throttles without ever
# invoking the kernel OOM killer, so oomd has to watch the slice and kill one
# scope.
mkdir -p "$units/user/app-t3code-agents.slice.d"
cat >"$units/user/app-t3code-agents.slice.d/50-oom-containment.conf" <<'EOF'
[Slice]
MemorySwapMax=4G
ManagedOOMMemoryPressure=kill
EOF

step "Keeping oomd's watch on the agents slice"
# A daemon-reload can silently drop oomd's watch while the unit still reports
# ManagedOOMMemoryPressure=kill; setting the property again restores it.
mkdir -p "$(dirname "$watch_bin")"
cat >"$watch_bin" <<'EOF'
#!/bin/sh
slice=app-t3code-agents.slice
systemctl --user is-active --quiet "$slice" || exit 0
# Matched on the whole path: another user's slice has the same name.
cgroup=$(systemctl --user show "$slice" -p ControlGroup --value)
oomctl | grep -q "Path: $cgroup\$" && exit 0
echo "systemd-oomd is not watching $slice, re-arming"
exec systemctl --user set-property --runtime "$slice" ManagedOOMMemoryPressure=kill
EOF
chmod 755 "$watch_bin"
cat >"$units/system/oomd-watch-agents.service" <<EOF
[Unit]
Description=Re-arm systemd-oomd's watch on the agents slice

[Service]
Type=oneshot
User=$TARGET_USER
Environment=XDG_RUNTIME_DIR=$runtime_dir
ExecStart=/usr/local/lib/devbox/oomd-watch-agents
LogLevelMax=notice
EOF
cat >"$units/system/oomd-watch-agents.timer" <<'EOF'
[Unit]
Description=Check every minute that systemd-oomd still watches the agents slice

[Timer]
OnActiveSec=5s
OnUnitActiveSec=1min
AccuracySec=5s

[Install]
WantedBy=timers.target
EOF

step "Loading the new settings"
systemctl daemon-reload
if [ -e "$ROOT$runtime_dir/systemd/private" ]; then
    as_user systemctl --user daemon-reload
fi
systemctl enable --now oomd-watch-agents.timer
systemctl show "user@$target_uid.service" -p Restart -p ManagedOOMMemoryPressure
systemctl show "user-$target_uid.slice" -p MemoryMax -p MemorySwapMax

step "Done"
echo "systemd --user, and anything under it (a detached tmux server), now"
echo "survives the last SSH session closing. See docs/persistence.md."
