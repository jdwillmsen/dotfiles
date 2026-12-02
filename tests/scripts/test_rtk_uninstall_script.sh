#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
script="$here/home/run_once_41-uninstall-rtk.sh"
shellcheck -s bash "$script"
fail() { echo "FAIL: $*"; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# Stub bodies are sh source, so the $* and $0 in them expand when the stub runs
# (hence the SC2016 disables at the call sites).
stub() { printf '#!/bin/sh\n%s\n' "$2" >"$tmp/$1"; chmod +x "$tmp/$1"; }
for t in bash grep sh; do ln -s "$(command -v "$t")" "$tmp/$t"; done

# No rtk on PATH: nothing to do, and no package manager is asked.
# shellcheck disable=SC2016
stub cargo 'echo "cargo $*" >>"$0.log"'
PATH="$tmp" bash "$script" >/dev/null || fail "exits non-zero with no rtk installed"
[ ! -e "$tmp/cargo.log" ] || fail "cargo called with no rtk installed"

# A cargo-installed rtk is uninstalled through cargo.
stub rtk 'exit 0'
# shellcheck disable=SC2016
stub cargo 'echo "cargo $*" >>"$0.log"; [ "$1 $2" = "install --list" ] && echo "rtk v0.42.4 (https://github.com/rtk-ai/rtk#abc1234):"; exit 0'
PATH="$tmp" bash "$script" >/dev/null || fail "exits non-zero on a cargo install"
grep -qx 'cargo uninstall rtk' "$tmp/cargo.log" || fail "cargo uninstall rtk not run"

# An rtk that neither manager owns is reported, not guessed at, and the apply goes on.
stub cargo 'exit 0'
out="$(PATH="$tmp" bash "$script")" || fail "exits non-zero on an unowned rtk"
grep -q 'remove it by hand' <<<"$out" || fail "unowned rtk not reported"
echo "PASS"
