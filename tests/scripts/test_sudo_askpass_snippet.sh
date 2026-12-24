#!/usr/bin/env bash
# Runs the sudo snippet from the shared agent rules as written, with stubs for
# sudo and mktemp, to show the password file never outlives the shell.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
rules="$here/home/dot_config/agents/AGENTS.md"

fail() { echo "FAIL: $1"; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat >"$tmp/bin/sudo" <<'STUB'
#!/usr/bin/env bash
case "$SUDO_MODE" in
    use) [ "$("$SUDO_ASKPASS")" = hunter2 ] || exit 9 ;;
    refuse) exit 1 ;;
    hang) : >"$STARTED"; exec sleep 30 ;;
esac
STUB
chmod +x "$tmp/bin/sudo"

awk '/^  ```bash$/{f=1;next} f && /^  ```$/{exit} f' "$rules" >"$tmp/snippet"
grep -q 'sudo -k -A' "$tmp/snippet" || fail "snippet not found"
sed -i "s|<path the card returned>|$tmp/card|; s|<cmd>|true|" "$tmp/snippet"

prepare() {
    rm -rf "$tmp/work" "$tmp/started"; mkdir "$tmp/work"
    echo hunter2 >"$tmp/card"
}
clean() {
    [ ! -e "$tmp/card" ] || fail "$1: password file left behind"
    [ -z "$(ls -A "$tmp/work")" ] || fail "$1: askpass helper left behind"
}
run() {
    env PATH="$tmp/bin:$PATH" TMPDIR="$tmp/work" SUDO_MODE="$1" STARTED="$tmp/started" \
        "${SHELL_UNDER_TEST:-bash}" -euC "$tmp/snippet"
}

shells=(bash)
command -v zsh >/dev/null 2>&1 && shells+=(zsh)
for SHELL_UNDER_TEST in "${shells[@]}"; do
    prepare; run use || fail "sudo could not read the password"; clean use
    prepare; if run refuse; then fail "sudo's failure was lost"; fi; clean refuse

    for broken in mktemp chmod; do
        printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/$broken"; chmod +x "$tmp/bin/$broken"
        prepare; if run use 2>/dev/null; then fail "$broken failure was lost"; fi; clean "$broken fails"
        rm "$tmp/bin/$broken"
    done

    for sig in HUP INT TERM; do
        prepare
        # Its own process group, so the signal reaches the shell and its children
        # the way an ended tool call does.
        set -m
        run hang &
        pid=$!
        set +m
        for _ in $(seq 100); do [ -e "$tmp/started" ] && break; sleep 0.05; done
        [ -e "$tmp/started" ] || fail "sudo never started"
        kill -"$sig" -- "-$pid"
        wait "$pid" 2>/dev/null || true
        for _ in $(seq 100); do kill -0 -- "-$pid" 2>/dev/null || break; sleep 0.05; done
        clean "SIG$sig"
    done
done

echo "PASS"
