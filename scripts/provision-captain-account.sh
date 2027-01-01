#!/usr/bin/env bash
# Gives the merge captain its own account. Run by the owner, as root, from a root-owned clone: a copy the agents'
# account can edit would let it choose what root installs.
#
#   provision-captain-account.sh install <agents' account>   account, program, config, sudo rule, units; starts nothing
#   provision-captain-account.sh update                      a new version from this clone, switched in as a whole
#   provision-captain-account.sh activate                    the captain's timer on, agents' verbs forwarded to it
#   provision-captain-account.sh deactivate                  back to the agents' account
#   provision-captain-account.sh uninstall                   remove everything install added; keeps the account
#
# Each version of the program and its policy is built in its own directory under /opt/merge-captain/releases and
# takes over by one rename of the `current` link, with the timer stopped and no run going. A failure before the
# rename leaves the previous version in place; one after it leaves the new, checked version in charge. Either way
# the timer stays off.
set -euo pipefail
umask 022

src="$(cd "$(dirname "$0")/.." && pwd -P)"
user=merge-captain
home=/var/lib/merge-captain
opt=/opt/merge-captain
etc=/etc/merge-captain
units=/etc/systemd/system
sudoers=/etc/sudoers.d/merge-captain
releases=$opt/releases
tools=(merge-captain change-class agent-pace agent-eval)
policies=(merge-captain lanes change-risk)
sockets=(merge-captain-t3.socket merge-captain-ledger.socket)
unit_files=(merge-captain.service merge-captain.timer "${sockets[@]}" merge-captain-t3@.service
    merge-captain-ledger@.service)
agent=""

die() {
    echo "error: $*" >&2
    exit 1
}

[ "$(id -u)" = 0 ] || die "run this as root"

# Root installs only what nobody else could have written or swapped: a regular file, reached through no link, with it
# and every directory above it owned by root and closed to group and others.
trusted_file() {
    local p="$1"
    if [ -L "$p" ] || [ ! -f "$p" ]; then die "$p is not a regular file"; fi
    while :; do
        [ ! -L "$p" ] || die "$p is a link"
        [ "$(stat -c %u "$p")" = 0 ] || die "$p is not owned by root; clone the repository as root first"
        [ -z "$(find "$p" -maxdepth 0 -perm /022)" ] || die "$p can be written by others"
        [ "$p" != / ] || break
        p="$(dirname "$p")"
    done
}

trusted_source() {
    local f
    for f in "${tools[@]}"; do trusted_file "$src/home/dot_local/bin/executable_$f"; done
    for f in "${policies[@]}"; do trusted_file "$src/home/dot_config/agents/$f.toml"; done
    for f in mcap-call "${unit_files[@]}"; do trusted_file "$src/scripts/captain-account/$f"; done
    trusted_file "$src/scripts/provision-captain-account.sh"
}

running_systemd() { [ -d /run/systemd/system ]; }

as_user() {
    local who="$1"
    shift
    (cd / && runuser -u "$who" -- "$@")
}

# The units name the agents' account, which each host's owner chooses at install.
rendered_unit() { sed "s/@AGENT@/$agent/g" "$src/scripts/captain-account/$1"; }

build_release() {
    local release="$1" f
    install -d -m 0755 "$release/bin" "$release/agents" "$release/units"
    for f in "${unit_files[@]}"; do
        rendered_unit "$f" >"$release/units/$f"
    done
    for f in "${tools[@]}"; do
        install -m 0755 "$src/home/dot_local/bin/executable_$f" "$release/bin/$f"
    done
    install -m 0755 "$src/scripts/captain-account/mcap-call" "$release/bin/mcap-call"
    # The captain's policy is root's, so changing what it may merge takes an update by the owner.
    for f in "${policies[@]}"; do
        install -m 0644 "$src/home/dot_config/agents/$f.toml" "$release/agents/$f.toml"
    done
    git -C "$src" -c safe.directory="$src" rev-parse HEAD >"$release/installed-commit" 2>/dev/null ||
        die "cannot read which commit this clone is at"
}

# Every file whole, the policy readable, and the captain still unable to merge a change to itself unasked.
validate_release() {
    local release="$1" f rating
    for f in "${tools[@]}"; do
        cmp -s "$src/home/dot_local/bin/executable_$f" "$release/bin/$f" || die "$f was not installed whole"
    done
    cmp -s "$src/scripts/captain-account/mcap-call" "$release/bin/mcap-call" || die "mcap-call was not installed whole"
    for f in "${policies[@]}"; do
        cmp -s "$src/home/dot_config/agents/$f.toml" "$release/agents/$f.toml" || die "$f.toml was not installed whole"
        python3 -I -c 'import sys, tomllib; tomllib.load(open(sys.argv[1], "rb"))' "$release/agents/$f.toml" \
            >/dev/null 2>&1 || die "$f.toml does not parse"
    done
    for f in "${unit_files[@]}"; do
        rendered_unit "$f" | cmp -s - "$release/units/$f" || die "$f was not written whole"
    done
    rating="$(printf 'home/dot_local/bin/executable_merge-captain\n' |
        as_user "$user" "$release/bin/change-class" --rules "$release/agents/change-risk.toml" \
            --repo jdwillmsen/dotfiles --files -)" || die "the new policy cannot be applied"
    grep -qx 'tier: R3' <<<"$rating" || die "the new policy does not rate the captain's own program R3"
}

# What a root command interrupted here would leave behind, said on the way out.
waiting=""
building=""

# A run must not see a change under it: no timed one starts, and one that has started, by the timer or by hand,
# finishes first. The run lock is then held until this script is done.
hold_captain() {
    if running_systemd; then
        if [ -e "$units/merge-captain.timer" ]; then systemctl stop merge-captain.timer; fi
        while :; do
            case "$(systemctl is-active merge-captain.service)" in
                active | activating | deactivating | reloading)
                    [ -n "$waiting" ] || echo "waiting for merge-captain.service to finish its run"
                    waiting="merge-captain.service to finish its run"
                    sleep 2
                    ;;
                *) break ;;
            esac
        done
    fi
    local lock="$home/.local/state/merge-captain/lock"
    as_user "$user" mkdir -p "${lock%/*}"
    as_user "$user" touch "$lock"
    # Opened for reading only: root writes nothing inside the captain's home.
    exec 9<"$lock"
    if ! flock -n 9; then
        waiting="the run lock ($lock), held by a run or command of the captain's"
        echo "waiting for $waiting"
        flock 9
    fi
    waiting=""
}

on_exit() {
    if [ -n "$waiting" ]; then
        local state="the captain is not active"
        if [ -f "$etc/active" ]; then
            state="the captain's timer is stopped, and 'systemctl start merge-captain.timer' resumes it"
        fi
        echo "stopped while waiting for $waiting: nothing was changed; $state" >&2
        return
    fi
    [ -n "$building" ] || return 0
    local u
    rm -f "$opt/current.new"
    for u in "${unit_files[@]}"; do rm -f "$units/.$u.new"; done
    # A signal can land just after the rename, so what `current` names is never removed.
    if [ "$(readlink "$opt/current")" = "releases/${building##*/}" ]; then
        echo "switched, but units or timer failed: run $verb again" >&2
    else
        rm -rf "$building"
        echo "not switched: any previous version is still in place and the captain's timer is stopped" >&2
    fi
}

install_files() {
    trusted_source
    install -d -m 0755 "$opt" "$releases" "$etc"
    hold_captain
    building="$(mktemp -d "$releases/$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")"
    chmod 0755 "$building"
    build_release "$building"
    validate_release "$building"

    # Root never writes inside the captain's home: a link planted there would send the write anywhere. The home
    # only gets links, made by the captain's account. agent-pace asks for agent-eval by the second path.
    as_user "$user" mkdir -p "$home/.config" "$home/.local/bin"
    as_user "$user" ln -sfn "$etc/agents" "$home/.config/agents"
    as_user "$user" ln -sfn "$opt/bin/agent-eval" "$home/.local/bin/agent-eval"

    local u
    for u in "${unit_files[@]}"; do
        install -m 0644 "$building/units/$u" "$units/.$u.new"
        cmp -s "$building/units/$u" "$units/.$u.new" || die "$u was not installed whole"
    done
    # On disk before anything points at it.
    sync -f "$building"
    ln -sfn "releases/${building##*/}" "$opt/current.new"
    mv -Tf "$opt/current.new" "$opt/current"
    for u in "${unit_files[@]}"; do mv -f "$units/.$u.new" "$units/$u"; done
    # The fixed paths everything else names; they are made once and follow `current`.
    [ -L "$opt/bin" ] || ln -s current/bin "$opt/bin"
    [ -L "$etc/agents" ] || ln -s "$opt/current/agents" "$etc/agents"
    [ -L "$etc/installed-commit" ] || ln -s "$opt/current/installed-commit" "$etc/installed-commit"
    if running_systemd; then
        systemctl daemon-reload
        systemctl enable "${sockets[@]}"
        systemctl restart "${sockets[@]}"
        # Let go of the run lock first, so a run the timer starts does not find it held.
        exec 9<&-
        if [ -f "$etc/active" ]; then systemctl start merge-captain.timer; fi
    fi
    building=""
}

# An account of this name that was not made here must be as closed as the one that would be: its own user id,
# nobody able to log in to it.
check_account() {
    local uid shell
    IFS=: read -r _ _ uid _ _ _ shell < <(getent passwd "$user")
    if [ "$uid" = 0 ] || [ "$(getent passwd | cut -d: -f3 | grep -cx "$uid")" != 1 ]; then
        die "$user shares its uid with another account; remove it first: userdel $user"
    fi
    case "$shell" in
        */nologin | */false) ;;
        *) die "$user has a login shell; fix it first: usermod -s /usr/sbin/nologin $user" ;;
    esac
    [ "$(passwd -S "$user" | cut -d' ' -f2)" = L ] || die "$user has a usable password; lock it first: usermod -p '!' $user"
}

cmd_install() {
    agent="${1-}"
    [ -n "$agent" ] || die "name the agents' account: install <account>"
    id "$agent" >/dev/null 2>&1 || die "no account named $agent"
    case "$agent" in "$user" | root) die "$agent cannot be the agents' account" ;; esac
    [[ $agent =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]] || die "$agent cannot be written into a unit file"
    trusted_source
    if id "$user" >/dev/null 2>&1; then
        check_account
    else
        useradd --system --create-home --home-dir "$home" --shell /usr/sbin/nologin --user-group "$user"
    fi
    chmod 0700 "$home"
    install_files
    printf '%s\n' "$agent" >"$etc/agent-account"

    local rule tmp
    rule="$agent ALL=($user) NOPASSWD: $opt/bin/mcap-call"
    tmp="$(mktemp)"
    printf '%s\n' "$rule" >"$tmp"
    visudo -cf "$tmp" >/dev/null || die "the sudo rule does not parse; nothing changed in sudo"
    install -m 0440 "$tmp" "$sudoers"
    rm -f "$tmp"

    echo "installed: $opt (the captain is not running yet)"
}

cmd_activate() {
    [ -f "$etc/agent-account" ] || die "run install first"
    : >"$etc/active"
    chmod 0644 "$etc/active"
    if running_systemd; then
        systemctl enable --now merge-captain.timer
    fi
    echo "active: the captain runs as $user"
}

cmd_deactivate() {
    if id "$user" >/dev/null 2>&1; then hold_captain; fi
    if running_systemd && [ -e "$units/merge-captain.timer" ]; then systemctl disable --now merge-captain.timer; fi
    rm -f "$etc/active"
    echo "inactive: the agents' own copy is in charge again; start its user timer"
}

cmd_uninstall() {
    cmd_deactivate
    local u
    if running_systemd; then
        for u in "${sockets[@]}"; do
            if [ -e "$units/$u" ]; then systemctl disable --now "$u"; fi
        done
    fi
    if id "$user" >/dev/null 2>&1; then
        as_user "$user" rm -f "$home/.config/agents" "$home/.local/bin/agent-eval"
    fi
    rm -f "$sudoers"
    for u in "${unit_files[@]}"; do rm -f "$units/$u"; done
    rm -rf "$opt" "$etc"
    if running_systemd; then systemctl daemon-reload; fi
    echo "removed; the account and $home are kept: userdel -r $user deletes them, ledgers and tokens included"
}

verb="${1-}"
trap on_exit EXIT
case "$verb" in
    install) cmd_install "${2-}" ;;
    update)
        if ! id "$user" >/dev/null 2>&1 || [ ! -f "$etc/agent-account" ]; then die "run install first"; fi
        agent="$(cat "$etc/agent-account")"
        check_account
        install_files
        echo "updated: $(cat "$etc/installed-commit" 2>/dev/null || echo unknown commit)"
        ;;
    activate) cmd_activate ;;
    deactivate) cmd_deactivate ;;
    uninstall) cmd_uninstall ;;
    *) die "usage: $0 install <agents' account> | update | activate | deactivate | uninstall" ;;
esac
