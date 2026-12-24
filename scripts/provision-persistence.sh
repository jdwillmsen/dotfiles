#!/usr/bin/env bash
set -euo pipefail
# Keeps the user's systemd instance (and anything running under it — a
# detached tmux server included) alive with zero active login sessions, and
# brings it back if it is killed.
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

step "Hardening user@$target_uid.service against OOM kills"
# systemd-oomd can pick the user manager's own cgroup as its victim, which
# takes down every service and agent the user runs. Linger only starts the
# manager at boot, so without Restart= it stays dead until the next login.
# Parallel builds that swap heavily can cross the distro's 50% limit, so
# trade a slower box for fewer kills. The 50- prefix must sort after the
# distro's 10-oomd-user-service-defaults.conf to win.
dropin_dir=/etc/systemd/system/user@$target_uid.service.d
mkdir -p "$dropin_dir"
cat >"$dropin_dir/50-oom-recovery.conf" <<EOF
[Service]
Restart=always
ManagedOOMMemoryPressureLimit=80%
EOF
systemctl daemon-reload
systemctl show "user@$target_uid.service" -p Restart -p DropInPaths

step "Done"
echo "systemd --user, and anything under it (a detached tmux server), now"
echo "survives the last SSH session closing. See docs/persistence.md."
