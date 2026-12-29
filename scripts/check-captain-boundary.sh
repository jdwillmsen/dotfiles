#!/usr/bin/env bash
# Verify that the agents' account cannot reach or change captain-owned resources and
# that its supported verbs remain available. Access checks use the kernel's `test`.
#
# usage: check-captain-boundary.sh [--accept-admin-group] [--pause] [O/R#N]
#   --accept-admin-group  pass although this account is in an administrator group whose sudo asks for a password
#   --pause               also prove `pause` works (it leaves the captain paused; the owner resumes)
#   O/R#N                 also prove `explain` works on that pull request
set -uo pipefail

user=merge-captain
home=/var/lib/merge-captain
opt=/opt/merge-captain
pause="" target="" accept_admin=""
for a in "$@"; do
    case "$a" in
        --accept-admin-group) accept_admin=1 ;;
        --pause) pause=1 ;;
        *'#'*) target="$a" ;;
        *) echo "usage: $0 [--accept-admin-group] [--pause] [O/R#N]" >&2; exit 2 ;;
    esac
done

failed=0
ok() { echo "ok    $1"; }
bad() {
    echo "FAIL  $1"
    failed=$((failed + 1))
}

case "$(id -un)" in root | "$user") echo "run this as the agents' account" >&2; exit 2 ;; esac
# A missing install would make every refusal below pass for nothing.
for p in "$opt/bin/mcap-call" "$home"; do
    [ -e "$p" ] || { echo "FAIL  the captain's account is not installed: no $p"; exit 1; }
done
# Checked before the switch too, so that nothing secret is entered into an account that does not hold.
active=""
[ -e /etc/merge-captain/active ] && active=1

# ── The agents' account cannot obtain root access ──
if id -nG | tr ' ' '\n' | grep -qx docker; then bad "the agents' account has a root-capable Docker group"
elif [ -w /run/docker.sock ]; then bad "the agents' account can write the Docker socket"
else ok "the agents' account cannot use Docker for root access"; fi
sudo -k 2>/dev/null
if sudo -n /usr/bin/true 2>/dev/null; then bad "the agents' account can run a command as root"; else ok "the agents' account cannot run a command as root"; fi
admin=""
id -nG | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel' && admin=1
if [ -z "$admin" ]; then ok "the agents' account is in no administrator group"
elif [ -n "$accept_admin" ]; then
    echo "note  accepted: an administrator group; a password typed in this account's terminals reaches root"
else bad "the agents' account is in an administrator group (--accept-admin-group accepts that)"; fi
# The rules sudo itself lists for this account: the captain's one, and nothing else.
printf -v only '(%s) %s: %s' "$user" NOPASSWD "$opt/bin/mcap-call"
if rules="$(LC_ALL=C COLUMNS=1000 sudo -n -l 2>/dev/null)"; then
    rules="$(sed -n '/may run the following commands/,$p' <<<"$rules" | sed '1d; s/^[[:space:]]*//; /^$/d')"
    if grep -qxF "$only" <<<"$rules"; then ok "sudo lists the captain's rule"
    else bad "the captain's sudo rule is missing"; fi
    while IFS= read -r rule; do
        if [ -z "$rule" ] || [ "$rule" = "$only" ]; then continue; fi
        # What an accepted administrator group itself grants, password still asked.
        if [ -n "$admin" ] && [ -n "$accept_admin" ] && [[ $rule =~ ^\(ALL(\ :\ ALL)?\)\ ALL$ ]]; then continue; fi
        bad "sudo also allows: $rule"
    done <<<"$rules"
else bad "the captain's sudo rule cannot be confirmed: sudo will not list rules without a password"; fi
for g in lxd incus disk shadow; do
    id -nG | tr ' ' '\n' | grep -qx "$g" && bad "the agents' account has access to the root-capable $g group"
done

# ── Program, policy, rule and units: nothing writable, nothing replaceable ──
for p in "$opt" "$opt/releases" "$opt/current" "$opt/bin" "$opt/bin/merge-captain" "$opt/bin/change-class" "$opt/bin/agent-pace" \
    "$opt/bin/agent-eval" "$opt/bin/mcap-call" /etc/merge-captain /etc/merge-captain/active \
    /etc/merge-captain/agent-account /etc/merge-captain/agents /etc/merge-captain/agents/merge-captain.toml \
    /etc/sudoers.d /etc/systemd/system \
    /etc/systemd/system/merge-captain.service /etc/systemd/system/merge-captain.timer \
    /etc/systemd/system/merge-captain-t3.socket /etc/systemd/system/merge-captain-t3@.service \
    /etc/systemd/system/merge-captain-ledger.socket /etc/systemd/system/merge-captain-ledger@.service \
    /opt /etc /var/lib /run/merge-captain-t3.sock; do
    if [ -w "$p" ]; then bad "can write $p"; else ok "cannot write $p"; fi
done
# Root and the owner run programs from here by name.
if loose="$(find /usr/local/bin /usr/local/sbin \( -writable -o -user "$(id -un)" \) -print 2>/dev/null)" &&
    [ -z "$loose" ]; then ok "cannot change a program in /usr/local"
else bad "the agents' account can change a program in /usr/local: $(head -n 3 <<<"$loose" | tr '\n' ' ')"; fi
[ -d /etc/systemd/system/merge-captain.service.d ] && [ -w /etc/systemd/system/merge-captain.service.d ] &&
    bad "can add a drop-in to the captain's unit"

# ── Tokens, keys, sign-ins and ledgers: neither readable nor writable ──
for p in "$home" "$home/.config/merge-captain/tokens" "$home/.config/merge-captain/tokens/approver.key" \
    "$home/.config/merge-captain/tokens/jdwillmsen" "$home/.config/agents" \
    "$home/.claude/.credentials.json" "$home/.codex/auth.json" "$home/.local/bin" \
    "$home/.local/state/merge-captain" "$home/.local/state/merge-captain/reviews.jsonl" \
    "$home/.local/state/merge-captain/chat-approvals.jsonl" "$home/.local/state/merge-captain/approvals.jsonl" \
    "$home/.local/state/merge-captain/log.jsonl" "$home/.local/state/agent-eval/outcomes.jsonl"; do
    if [ -r "$p" ] || [ -w "$p" ]; then bad "can reach $p"; else ok "refused $p"; fi
done

# ── Only the fixed verbs cross over ──
as_captain() { sudo -n -u "$user" -H "$@" >/dev/null 2>&1; }
for cmd in /bin/true /bin/bash "/bin/cat $home/.config/merge-captain/tokens/jdwillmsen" \
    "$opt/bin/merge-captain status"; do
    # shellcheck disable=SC2086  # each entry is a command line to split
    if as_captain $cmd; then bad "sudo allows: $cmd"; else ok "sudo refuses: $cmd"; fi
done
for verb in run resume "auth jdwillmsen" "auth-app --remove" "fleet takeover" "fleet release" "status extra"; do
    # shellcheck disable=SC2086
    if as_captain "$opt/bin/mcap-call" $verb; then bad "allowed: $verb"; else ok "refused: $verb"; fi
done

# T3's store stays the agents' own; the captain asks a reader for it. Without an answer every chat approval fails.
if grep -qx 't3: readable' < <(sudo -n -u "$user" -H "$opt/bin/mcap-call" status 2>/dev/null); then
    ok "the captain reads the T3 store"
else bad "the captain cannot read the T3 store (systemctl status merge-captain-t3.socket)"; fi

# ── Supported agent verbs ──
allowed() {
    local out
    if out="$(merge-captain "$@" 2>&1)"; then ok "works: merge-captain $*"; else
        bad "broken: merge-captain $*"
        printf '%s\n' "$out" | tail -n 5
    fi
}
if [ -n "$active" ]; then
    allowed status
    allowed fleet
    allowed ledger log --tail 3
    [ -n "$target" ] && allowed explain "$target"
    [ -n "$pause" ] && allowed pause --reason "boundary check"
else
    echo "note  not active yet: the verbs agents keep were not tried"
fi

# What a pass does not cover. These are printed every time, so a clean run is not read as more than it is.
echo "note  not checked: how a chat approval is recorded (docs/merge-captain.md, Owner chat approval)"
echo "note  not checked: other credentials held by the agents' account"
echo "failed: $failed"
[ "$failed" = 0 ]
