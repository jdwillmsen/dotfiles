#!/usr/bin/env bash
# Two real accounts in a throwaway container, made-up tokens, stub gh and claude, the real captain, change-class,
# agent-pace and agent-eval, under a real systemd. run.sh next to this file starts the container.
set -euo pipefail
[ -f /.dockerenv ] || { echo "only inside a throwaway container: this creates accounts" >&2; exit 2; }

[ -d /run/systemd/system ] || { echo "needs a booted systemd: use run.sh" >&2; exit 2; }

say() { echo "== $*"; }
fail() { echo "FAIL: $*"; exit 1; }

# A root-owned clone, as the owner makes one.
cp -r /repo /root/src
chown -R root:root /root/src
chmod -R go-w /root/src
# The clone's own history, made here: a worktree's .git points outside what is mounted.
rm -rf /root/src/.git
git -C /root/src init -q
git -C /root/src add -A
git -C /root/src -c user.name=test -c user.email=test@invalid commit -qm source

useradd -m -s /bin/bash agent
chmod 750 /home/agent
install -d -o agent -g agent -m 755 /home/agent/.t3 /home/agent/.local /home/agent/.local/bin
install -d -o agent -g agent -m 700 /home/agent/.t3/userdata
install -o agent -g agent -m 755 /root/src/home/dot_local/bin/executable_merge-captain \
    /home/agent/.local/bin/merge-captain
agent() { runuser -u agent -- env -i HOME=/home/agent PATH=/home/agent/.local/bin:/usr/bin:/bin "$@"; }

prov=/root/src/scripts/provision-captain-account.sh
refused() {
    local want="$1" from="${2:-$prov}"
    if "$from" install agent >/tmp/out 2>&1; then fail "installed despite: $want"; fi
    grep -qF "$want" /tmp/out || fail "not refused as '$want': $(cat /tmp/out)"
}
sources=(home/dot_local/bin/executable_{merge-captain,change-class,agent-pace,agent-eval}
    home/dot_config/agents/{merge-captain,lanes,change-risk}.toml
    scripts/captain-account/{mcap-call,merge-captain.service,merge-captain.timer}
    scripts/provision-captain-account.sh)

say "every source file must be root's"
for f in "${sources[@]}"; do
    chown agent "/root/src/$f"
    refused "$f is not owned by root"
    chown root "/root/src/$f"
done

say "a source others can write is refused"
chmod o+w /root/src/scripts/captain-account
refused "captain-account can be written by others"
chmod o-w /root/src/scripts/captain-account

say "a linked source is refused"
mv /root/src/home/dot_config/agents/lanes.toml /root/lanes.real
ln -s /root/lanes.real /root/src/home/dot_config/agents/lanes.toml
refused "lanes.toml is not a regular file"
rm /root/src/home/dot_config/agents/lanes.toml
mv /root/lanes.real /root/src/home/dot_config/agents/lanes.toml

say "a clone under a directory that is not root's is refused"
mkdir /srv/holder
cp -a /root/src /srv/holder/src
chown agent /srv/holder
refused "/srv/holder is not owned by root" /srv/holder/src/scripts/provision-captain-account.sh
chown root /srv/holder
chmod g+w /srv/holder
refused "/srv/holder can be written by others" /srv/holder/src/scripts/provision-captain-account.sh
rm -rf /srv/holder

[ ! -e /opt/merge-captain ] || fail "a refused install left files"
installed_paths() { { find /opt /etc/merge-captain /etc/sudoers.d /etc/systemd 2>/dev/null || true; } | sort; }
installed_paths >/tmp/before

say "an account that already exists must be fit for the captain"
useradd -r -o -u "$(id -u agent)" -s /usr/sbin/nologin -M merge-captain
refused "merge-captain shares its uid"
userdel merge-captain
useradd -r -s /bin/bash -M merge-captain
refused "merge-captain has a login shell"
userdel merge-captain
useradd -r -s /usr/sbin/nologin -M merge-captain
# shellcheck disable=SC2016  # a literal password hash
for state in '$6$abcdefgh$abcdefghijklmnopqrstuv' ''; do
    usermod -p "$state" merge-captain
    refused "merge-captain has a usable password"
done
userdel merge-captain
[ ! -e /opt/merge-captain ] || fail "a refused account left files"

say "install and activate"
/root/src/scripts/provision-captain-account.sh install agent
install -m 755 /root/src/scripts/check-captain-boundary.sh /tmp/check.sh
# A tiny T3 store in WAL mode, held open by the agent account as T3 holds it.
cat >/tmp/t3.py <<'PY'
import json, sqlite3, time
con = sqlite3.connect("/home/agent/.t3/userdata/statev2.sqlite")
con.execute("pragma journal_mode=wal")
con.execute("create table orchestration_v2_projection_messages"
            "(message_id, thread_id, role, created_at, payload_json)")
sent = "2026-01-01T00:00:00Z"
con.execute("insert into orchestration_v2_projection_messages values ('m1', 't', 'user', ?, ?)",
            (sent, json.dumps({"createdBy": "user", "creationSource": "web", "threadId": "t", "createdAt": sent,
                               "updatedAt": sent, "text": "approve dotfiles#1 " + "a" * 40})))
con.execute("create table orchestration_v2_projection_turn_items(type, thread_id, payload_json)")
con.execute("create table orchestration_v2_projection_runtime_requests"
            "(runtime_request_id, thread_id, resolved_at, kind, status, payload_json)")
con.commit()
print("ready", flush=True)
time.sleep(600)
PY
chmod 644 /tmp/t3.py
runuser -u agent -- python3 /tmp/t3.py >/tmp/t3.log &
for _ in $(seq 50); do grep -q ready /tmp/t3.log 2>/dev/null && break; sleep 0.2; done
ls -l /home/agent/.t3/userdata

# A file T3 leaves open to every account, next to the database.
echo not-for-the-captain >/home/agent/.t3/userdata/other.log
chmod 644 /home/agent/.t3/userdata/other.log
cap() { sudo -u merge-captain -H env PATH=/opt/merge-captain/bin:/usr/bin:/bin "$@"; }

say "the captain's account reads the T3 store, and still does after T3 tightens its folder"
reads() { cap /opt/merge-captain/bin/mcap-call status >/tmp/out 2>&1 && grep -qx 't3: readable' /tmp/out; }
chmod 755 /home/agent/.t3/userdata
reads || fail "T3 store not read: $(cat /tmp/out)"
chmod 700 /home/agent/.t3/userdata
reads || fail "T3 store not read after chmod 700: $(cat /tmp/out)"
if cap cat /home/agent/.t3/userdata/other.log >/dev/null 2>&1; then fail "captain can open files beside the store"; fi
if cap ls /home/agent/.t3/userdata >/dev/null 2>&1; then fail "captain can list the agent's T3 directory"; fi
if agent python3 -c 'import socket
socket.socket(socket.AF_UNIX).connect("/run/merge-captain-t3.sock")' 2>/dev/null; then
    fail "the agents' account can use the captain's T3 reader"
fi

runuser -u agent -- env -i HOME=/home/agent PATH=/usr/bin:/bin bash /tmp/check.sh >/tmp/check.out ||
    fail "boundary check before the switch: $(grep FAIL /tmp/check.out)"
grep -q '^note  not active yet' /tmp/check.out || fail "the check before the switch does not say so"
grep -qx 'ok    the captain reads the T3 store' /tmp/check.out || fail "the check does not test T3 access"
say "the check fails on anything but the one sudo rule"
check() { runuser -u agent -- env -i HOME=/home/agent PATH=/usr/bin:/bin bash /tmp/check.sh "$@" >/tmp/check.out; }
unsafe() {
    if check; then fail "the check passed with $1"; fi
    grep -q "^FAIL  $2" /tmp/check.out || fail "$1: failed for another reason: $(grep FAIL /tmp/check.out)"
}
echo 'agent ALL=(root) NOPASSWD: /usr/bin/find' >/etc/sudoers.d/zz-other
unsafe "a second sudo rule" "sudo also allows"
mv /etc/sudoers.d/merge-captain /root/rule
unsafe "only another rule" "the captain's sudo rule is missing"
mv /root/rule /etc/sudoers.d/merge-captain
rm /etc/sudoers.d/zz-other
mv /etc/sudoers.d/merge-captain /root/rule
unsafe "no captain rule" "the captain's sudo rule cannot be confirmed"
mv /root/rule /etc/sudoers.d/merge-captain
usermod -aG sudo agent
unsafe "an administrator group" "the agents' account is in an administrator group"
check --accept-admin-group || fail "an accepted administrator group: $(grep FAIL /tmp/check.out)"
grep -q '^note  accepted' /tmp/check.out || fail "acceptance is not shown"
gpasswd -d agent sudo >/dev/null
systemctl stop merge-captain-t3.socket
if check; then fail "the check passed with no T3 access"; fi
grep -q '^FAIL  the captain cannot read the T3 store' /tmp/check.out || fail "T3: $(grep FAIL /tmp/check.out)"
systemctl start merge-captain-t3.socket
install -o agent -g agent -m 755 /bin/true /usr/local/bin/planted
unsafe "an agent's file in root's path" "the agents' account can change a program in /usr/local"
rm /usr/local/bin/planted
install -o root -g root -m 777 /bin/true /opt/open-tool
ln -s /opt/open-tool /usr/local/sbin/linked
unsafe "a link to a writable program" "the agents' account can change a program in /usr/local"
rm /usr/local/sbin/linked /opt/open-tool
/root/src/scripts/provision-captain-account.sh activate
home=/var/lib/merge-captain
[ "$(systemctl is-active merge-captain.timer)" = active ] || fail "activate did not start the timer"
# A timed run in the middle of a case would hold the lock.
systemctl stop merge-captain.timer

# Made-up tokens, built here so no scanner sees a credential shape in the file.
cap install -d -m 700 "$home/.config/merge-captain" "$home/.config/merge-captain/tokens"
for o in jdwillmsen jdwlabs dotablaze-tech; do
    printf 'github_pat_%s\n' "FAKEfakeFAKEfakeFAKEfake00$RANDOM" |
        cap sh -c "umask 077; cat >$home/.config/merge-captain/tokens/$o"
done

say "stub gh and claude"
cat >/usr/bin/gh <<'PY'
#!/usr/bin/python3
import json, os, sys
a = sys.argv[1:]
log = os.path.join(os.environ["HOME"], "gh.log")
open(log, "a").write(("token " if os.environ.get("GH_TOKEN") else "NOTOKEN ") + " ".join(a) + "\n")
code = os.path.exists(os.path.join(os.environ["HOME"], "code.stub"))
name = "tool.py" if code else "README.md"
pr = {"number": 1, "title": "docs: a word", "headRefOid": "a" * 40, "headRefName": "docs/x", "baseRefName": "main",
      "isDraft": False, "labels": [], "author": {"login": "jdwillmsen"}, "state": "OPEN", "mergeable": "MERGEABLE",
      "mergeStateStatus": "CLEAN", "reviewDecision": "", "updatedAt": "2020-01-01T00:00:00Z", "body": "",
      "commits": [], "comments": [], "latestReviews": [], "reviewRequests": [], "files": [{"path": name}],
      "statusCheckRollup": [{"__typename": "CheckRun", "name": "ci", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
lease = os.path.join(os.environ["HOME"], "lease.stub")
if a[0] == "api" and any("merge-captain/lease" in x or x.endswith(("/git/commits", "/git/refs", "/commits/HEAD"))
                         or "/git/commits/" in x for x in a):
    path = a[3] if a[1] == "-X" else a[1]
    body = json.loads(sys.stdin.read()) if "--input" in a else {}
    if path.endswith("/commits/HEAD"):
        print(json.dumps({"commit": {"tree": {"sha": "7" * 40}}}))
    elif path.endswith("/git/commits"):
        open(lease, "w").write(body["message"])
        print(json.dumps({"sha": "f" * 40}))
    elif "/git/commits/" in path:
        print(json.dumps({"message": open(lease).read(), "tree": {"sha": "7" * 40}}))
    elif "/git/ref/heads/" in path:
        if not os.path.exists(lease):
            print("gh: Not Found (HTTP 404)", file=sys.stderr)
            sys.exit(1)
        print(json.dumps({"object": {"sha": "f" * 40}}))
    else:
        print("{}")
elif a[:2] == ["api", "rate_limit"]:
    print(json.dumps({"resources": {"core": {"remaining": 4000}, "graphql": {"remaining": 4000}}}))
elif a[:2] == ["pr", "list"]:
    print(json.dumps([pr] if a[a.index("--repo") + 1] == "jdwillmsen/dotfiles" else []))
elif a[:2] == ["pr", "view"]:
    print(json.dumps(pr))
elif a[:2] == ["pr", "diff"]:
    print(f"diff --git a/{name} b/{name}\n--- a/{name}\n+++ b/{name}\n@@ -1 +1 @@\n-a\n+b")
elif a[:2] == ["label", "list"]:
    print("[]")
elif a[0] == "label" or a[:2] in (["pr", "edit"], ["pr", "comment"], ["pr", "merge"]):
    pass
elif a[:2] == ["repo", "view"]:
    print(json.dumps({"visibility": "PUBLIC", "defaultBranchRef": {"name": "main"}}))
elif a[:2] == ["api", "graphql"]:
    print(json.dumps({"data": {"repository": {"pullRequest": {"reviewThreads":
          {"nodes": [], "pageInfo": {"hasNextPage": False}}}}}}))
elif a[0] == "api" and "code-scanning" in a[1]:
    print("[]")
else:
    print("error: not stubbed", file=sys.stderr)
    sys.exit(1)
PY
chmod 755 /usr/bin/gh

say "explain, as the agent, through the sudo rule"
agent merge-captain explain jdwillmsen/dotfiles#1 || fail "explain"
grep -q '^NOTOKEN' "$home/gh.log" && fail "a gh call went without the owner's token: $(grep '^NOTOKEN' $home/gh.log)"
grep -q 'token pr diff' "$home/gh.log" || fail "change-class did not read the diff with the token"

say "verbs"
agent merge-captain status || fail "status"
agent merge-captain fleet >/dev/null || echo "fleet view failed (no lease stub: expected here)"
agent merge-captain ledger log --tail 3 || fail "ledger"
for v in run resume "auth jdwillmsen" "fleet takeover"; do
    # shellcheck disable=SC2086
    if agent merge-captain $v >/dev/null 2>&1; then fail "agent ran $v"; fi
done
if agent sudo -n -u merge-captain /bin/cat "$home/.config/merge-captain/tokens/jdwillmsen" >/dev/null 2>&1; then
    fail "sudo rule allows cat"
fi
if agent sudo -n -u merge-captain -H env MERGE_CAPTAIN_STATE=/tmp /opt/merge-captain/bin/mcap-call status \
    >/dev/null 2>&1; then fail "sudo rule allows env"; fi

say "boundary check, as the agent"
agent bash /tmp/check.sh --pause 'jdwillmsen/dotfiles#1' | tee /tmp/check.out || fail "boundary check"
grep -q '^note  not checked: how a chat approval' /tmp/check.out || fail "a clean check does not say what it leaves out"

say "the owner's own command finds the installed tools"
cap rm -f "$home/.local/state/merge-captain/PAUSED"
# Exactly as documented: root's sudo, and no PATH of the test's own.
(cd / && sudo -u merge-captain -H /opt/merge-captain/bin/merge-captain run --dry-run) >/tmp/owner.out 2>&1 ||
    fail "owner dry run: $(cat /tmp/owner.out)"
grep -q 'jdwillmsen/dotfiles,1,' /tmp/owner.out || fail "the dry run looked at nothing: $(cat /tmp/owner.out)"
if grep -q 'classify-failed' /tmp/owner.out; then fail "the owner's command cannot classify: $(cat /tmp/owner.out)"; fi

say "the system run, under its real unit"
cap rm -f "$home/.local/state/merge-captain/PAUSED"
: >"$home/gh.log"
unit_run() {
    systemctl start merge-captain.service ||
        fail "the unit failed: $(journalctl -u merge-captain --no-pager | tail -n 20)"
    journalctl -u merge-captain --no-pager -o cat >/tmp/run.out
}
unit_run
grep -q ',merged,' /tmp/run.out || fail "the docs change did not merge: $(cat /tmp/run.out)"

say "a chat approval is read across the accounts"
agent merge-captain approve-from-chat jdwillmsen/dotfiles#1 --thread t \
    --quote "approve dotfiles#1 $(printf 'a%.0s' $(seq 40))" || fail "approve-from-chat"

say "a code change is reviewed with the captain's own lanes and claude, then merged"
cat >/tmp/claude <<'PY'
#!/usr/bin/python3
import json, os, sys
sys.stdin.read()
open(os.path.join(os.environ["HOME"], "reviewer.cwd"), "w").write(os.getcwd() + "\n")
print(json.dumps({"result": json.dumps({"verdict": "approve", "findings": []})}))
PY
chmod 755 /tmp/claude
cap install -m 755 /tmp/claude "$home/.local/bin/claude"
cap touch "$home/code.stub"
unit_run
grep -q 'R1,merged,' /tmp/run.out || fail "the code change did not merge: $(cat /tmp/run.out)"
agent merge-captain ledger reviews | grep -q '"verdict": *"approve"' || fail "the review is not on record"

say "the ledgers are read with no way to gain privilege"
agent setpriv --no-new-privs /home/agent/.local/bin/merge-captain ledger log --tail 3 >/tmp/out 2>&1 ||
    fail "ledger under NoNewPrivileges: $(cat /tmp/out)"
[ "$(wc -l </tmp/out)" = 3 ] || fail "ledger --tail under NoNewPrivileges: $(cat /tmp/out)"
agent setpriv --no-new-privs /home/agent/.local/bin/merge-captain ledger reviews | grep -q '"verdict"' ||
    fail "reviews ledger under NoNewPrivileges"
if agent sudo -n -u merge-captain -H /opt/merge-captain/bin/mcap-call ledger log >/dev/null 2>&1; then
    fail "a second route to the ledgers is open"
fi

say "the metrics collect reads the ledgers under its real user unit"
units=/home/agent/.config/systemd/user
store=/home/agent/.local/share/agent-metrics/store
agent install -d "$units" /home/agent/.claude
agent install -m 755 /root/src/home/dot_local/bin/executable_agent-metrics /home/agent/.local/bin/agent-metrics 2>/dev/null ||
    install -o agent -g agent -m 755 /root/src/home/dot_local/bin/executable_agent-metrics /home/agent/.local/bin/agent-metrics
install -o agent -g agent -m 644 /root/src/home/dot_config/systemd/user/agent-metrics-collect.service "$units/"
runuser -u agent -- git init -q --bare /home/agent/metrics.git
runuser -u agent -- git clone -q /home/agent/metrics.git "$store" 2>/dev/null
runuser -u agent -- git -C "$store" config user.name test
runuser -u agent -- git -C "$store" config user.email test@invalid
runuser -u agent -- git -C "$store" commit -q --allow-empty -m init
runuser -u agent -- git -C "$store" push -q -u origin HEAD
loginctl enable-linger agent
uid="$(id -u agent)"
for _ in $(seq 50); do [ -S "/run/user/$uid/bus" ] && break; sleep 0.2; done
usr() { runuser -u agent -- env XDG_RUNTIME_DIR="/run/user/$uid" systemctl --user "$@"; }
usr daemon-reload
usr start agent-metrics-collect.service ||
    fail "collect: $(journalctl _UID="$uid" --no-pager | tail -n 20)"
for k in captain-log captain-reviews; do
    cat "$store/delivery/$k"/*.jsonl 2>/dev/null | grep -q dotfiles ||
        fail "no $k rows mirrored: $(journalctl _UID="$uid" --no-pager | tail -n 20)"
done

say "reviewers start in the captain's own temp directory, not in the shared one"
grep -q "^$home/.local/state/merge-captain/tmp/" "$home/reviewer.cwd" || fail "reviewer ran in $(cat "$home/reviewer.cwd")"

say "an interrupted wait says what it left"
lock="$home/.local/state/merge-captain/lock"
hold() {
    rm -f /tmp/holding
    cap flock "$lock" sh -c "touch /tmp/holding; exec sleep $1" &
    holder=$!
    for _ in $(seq 50); do [ -e /tmp/holding ] && break; sleep 0.1; done
}
for verb in update deactivate uninstall; do
    systemctl start merge-captain.timer
    hold 8
    : >/tmp/out
    setsid "$prov" "$verb" >/tmp/out 2>&1 &
    waiter=$!
    for _ in $(seq 50); do grep -q 'waiting for' /tmp/out && break; sleep 0.1; done
    grep -q 'waiting for the run lock' /tmp/out || fail "$verb does not say what it waits for: $(cat /tmp/out)"
    kill -TERM -- "-$waiter"
    wait "$waiter" && fail "$verb: an interrupted wait reported success"
    grep -q 'stopped while waiting for the run lock' /tmp/out || fail "$verb interrupted: $(cat /tmp/out)"
    grep -q "the captain's timer is stopped" /tmp/out || fail "$verb does not give the timer's state: $(cat /tmp/out)"
    if [ ! -e /etc/merge-captain/active ] || [ ! -x /opt/merge-captain/bin/merge-captain ]; then
        fail "$verb changed something"
    fi
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
done

say "deactivate lets a run finish"
hold 4
"$prov" deactivate >/tmp/out 2>&1 || fail "deactivate: $(cat /tmp/out)"
if kill -0 "$holder" 2>/dev/null; then fail "deactivate did not wait for the run"; fi
[ ! -e /etc/merge-captain/active ] || fail "still active"
"$prov" activate >/dev/null
systemctl stop merge-captain.timer

# A systemd that only records: enough to see the order an update works in.
cp /usr/bin/systemctl /root/systemctl.real
rm /usr/bin/systemctl
cat >/usr/bin/systemctl <<'SH'
#!/bin/sh
echo "$*" >>/tmp/systemctl.log
if [ "$1" = is-active ]; then
    n=$(cat /tmp/busy 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then
        echo $((n - 1)) >/tmp/busy
        readlink /opt/merge-captain/current >>/tmp/seen-while-busy
        echo activating
    else
        echo inactive
        exit 3
    fi
fi
SH
chmod 755 /usr/bin/systemctl
opt=/opt/merge-captain
version() { readlink "$opt/current"; }
contents() { (cd "$opt/current/" && find . -type f -exec sha256sum {} + | sort -k2); }

say "an update stops the timer, waits for a running run, then switches and starts the timer"
first="$(version)"
: >/tmp/systemctl.log
echo 2 >/tmp/busy
"$prov" update >/tmp/out 2>&1 || fail "update: $(cat /tmp/out)"
[ "$(head -n 1 /tmp/systemctl.log)" = "stop merge-captain.timer" ] || fail "the timer was not stopped first"
[ "$(grep -c '^is-active' /tmp/systemctl.log)" = 3 ] || fail "did not wait for the running run"
[ "$(sort -u /tmp/seen-while-busy)" = "$first" ] || fail "switched while a run was going"
[ "$(version)" != "$first" ] || fail "did not switch"
grep -qx 'start merge-captain.timer' /tmp/systemctl.log || fail "the timer was not started again"
[ "$(cat /etc/merge-captain/installed-commit)" = "$(git -C /root/src rev-parse HEAD)" ] || fail "installed commit"

say "an update waits for a run started by hand"
first="$(version)"
rm -f /tmp/holding
cap flock "$home/.local/state/merge-captain/lock" sh -c \
    'touch /tmp/holding; sleep 5; readlink /opt/merge-captain/current >/tmp/seen-under-lock' &
for _ in $(seq 50); do [ -e /tmp/holding ] && break; sleep 0.1; done
"$prov" update >/tmp/out 2>&1 || fail "update: $(cat /tmp/out)"
wait $!
[ "$(cat /tmp/seen-under-lock)" = "$first" ] || fail "switched under a run started by hand"
[ "$(version)" != "$first" ] || fail "did not switch after the run"

say "the new version is on disk before it takes over"
mkdir /root/syncs
cat >/root/syncs/sync <<'SH'
#!/bin/sh
echo "$2 $(readlink /opt/merge-captain/current)" >>/tmp/sync.log
exec /usr/bin/sync "$@"
SH
chmod 755 /root/syncs/sync
first="$(version)"
env "PATH=/root/syncs:$PATH" "$prov" update >/tmp/out 2>&1 || fail "update: $(cat /tmp/out)"
[ "$(cat /tmp/sync.log 2>/dev/null)" = "$opt/$(version) $first" ] || fail "switched without syncing the new version"

say "an interrupted or broken update leaves the previous version whole and in charge"
good="$(version)"
contents >/tmp/good
releases_before="$(find "$opt/releases" -mindepth 1 -maxdepth 1 | wc -l)"
kept() {
    [ "$(version)" = "$good" ] || fail "$1: switched to a failed version"
    [ "$(contents)" = "$(cat /tmp/good)" ] || fail "$1: the version in charge changed"
    [ "$(find "$opt/releases" -mindepth 1 -maxdepth 1 | wc -l)" = "$releases_before" ] || fail "$1: left a partial version"
    [ -z "$(find /etc/systemd/system -name '.merge-captain*')" ] || fail "$1: left a partial unit"
    if grep -q '^start' /tmp/systemctl.log; then fail "$1: started the timer"; fi
    agent merge-captain status >/dev/null || fail "$1: the previous version does not run"
}
broken() {
    : >/tmp/systemctl.log
    if env "PATH=$2:$PATH" "$prov" update >/tmp/out 2>&1; then fail "$1: update reported success"; fi
    grep -qF "$3" /tmp/out || fail "$1: failed for another reason: $(cat /tmp/out)"
    kept "$1"
}
# A newer program in the source, so a half-done update would show.
cp /root/src/home/dot_local/bin/executable_merge-captain /root/merge-captain.orig
echo '# newer' >>/root/src/home/dot_local/bin/executable_merge-captain
mkdir /root/dies /root/truncates
cat >/root/dies/install <<'SH'
#!/bin/sh
case "$*" in *lanes.toml*) echo "disk full" >&2; exit 1 ;; esac
exec /usr/bin/install "$@"
SH
cat >/root/truncates/install <<'SH'
#!/bin/sh
/usr/bin/install "$@" || exit
for last; do :; done
case "$last" in *"${CUT:-/bin/agent-pace}") truncate -s 100 "$last" ;; esac
SH
chmod 755 /root/dies/install /root/truncates/install
broken "install stops half way" /root/dies "disk full"
broken "a file is cut short" /root/truncates "agent-pace was not installed whole"
export CUT=/.merge-captain.timer.new
broken "a unit is cut short" /root/truncates "merge-captain.timer was not installed whole"
unset CUT
mv /root/src/.git /root/git.aside
broken "the clone's commit cannot be read" /usr/bin "cannot read which commit"
mv /root/git.aside /root/src/.git

risk=/root/src/home/dot_config/agents/change-risk.toml
cp "$risk" /root/risk.orig
head -c "$(($(stat -c %s /root/risk.orig) / 10))" /root/risk.orig >"$risk"
broken "the policy is cut short" /usr/bin "not switched"
sed 's#"\*\*/executable_merge-captain", ##' /root/risk.orig >"$risk"
broken "the policy no longer covers the captain" /usr/bin "does not rate the captain's own program R3"
cp /root/risk.orig "$risk"
printf 'broken = [\n' >>/root/src/home/dot_config/agents/lanes.toml
broken "a policy does not parse" /usr/bin "lanes.toml does not parse"
sed -i '$d' /root/src/home/dot_config/agents/lanes.toml

say "a failure after the switch keeps the new version and says so"
after_switch() {
    local before="$2"
    [ "$(version)" != "$before" ] || fail "$1: did not switch"
    [ -x "$opt/bin/merge-captain" ] || fail "$1: the version in charge was removed"
    grep -qF 'switched, but units or timer failed: run update again' /tmp/out || fail "$1: says $(cat /tmp/out)"
    agent merge-captain status >/dev/null || fail "$1: the version in charge does not run"
}
mkdir /root/killed /root/reload
cat >/root/killed/mv <<'SH'
#!/bin/sh
/usr/bin/mv "$@" || exit
case "$*" in *" /opt/merge-captain/current") kill -TERM "$PPID" ;; esac
SH
cat >/root/reload/systemctl <<'SH'
#!/bin/sh
[ "$1" = daemon-reload ] && exit 1
exec /usr/bin/systemctl "$@"
SH
chmod 755 /root/killed/mv /root/reload/systemctl
before="$(version)"
if env "PATH=/root/killed:$PATH" "$prov" update >/tmp/out 2>&1; then fail "killed update reported success"; fi
after_switch "killed at the rename" "$before"
before="$(version)"
: >/tmp/systemctl.log
if env "PATH=/root/reload:$PATH" "$prov" update >/tmp/out 2>&1; then fail "failed reload reported success"; fi
after_switch "daemon-reload fails" "$before"
if grep -q '^start' /tmp/systemctl.log; then fail "started the timer after a failed reload"; fi
cp /root/merge-captain.orig /root/src/home/dot_local/bin/executable_merge-captain

# The real one again, so what uninstall leaves is what a host would be left with.
rm /usr/bin/systemctl
cp /root/systemctl.real /usr/bin/systemctl

say "an unreadable T3 store fails closed"
mv /home/agent/.t3/userdata/statev2.sqlite /home/agent/.t3/store.aside
if agent merge-captain approve-from-chat jdwillmsen/dotfiles#1 --thread t \
    --quote "approve dotfiles#1 $(printf 'a%.0s' $(seq 40))" >/tmp/out 2>&1; then fail "approved with no T3"; fi
grep -q 'T3 message store cannot be read' /tmp/out || fail "not refused as unreadable: $(cat /tmp/out)"
mv /home/agent/.t3/store.aside /home/agent/.t3/userdata/statev2.sqlite

say "back to today: every installed path goes"
"$prov" deactivate
[ ! -e /etc/merge-captain/active ] || fail "still active"
"$prov" uninstall
installed_paths >/tmp/after
diff /tmp/before /tmp/after || fail "uninstall left or removed paths"
for p in "$home/.config/agents" "$home/.local/bin/agent-eval"; do
    [ ! -L "$p" ] || fail "uninstall left $p"
done
for s in /run/merge-captain-t3.sock /run/merge-captain-ledger.sock; do
    [ ! -e "$s" ] || fail "uninstall left $s listening"
done
echo PASS
