#!/usr/bin/env bash
set -euo pipefail
# rtk left the hook path, so the binary an earlier dotfiles version installed
# has no caller. Its history database is left for anyone who wants the numbers.
# cargo lists a git install with its source, which tells this rtk from the
# unrelated crate of the same name.
command -v rtk >/dev/null 2>&1 || exit 0
if command -v cargo >/dev/null 2>&1 && cargo install --list 2>/dev/null | grep -q '^rtk .*rtk-ai'; then
    cargo uninstall rtk || echo "rtk cargo uninstall failed"
elif command -v brew >/dev/null 2>&1 && brew list rtk >/dev/null 2>&1; then
    brew uninstall rtk || echo "rtk brew uninstall failed"
else
    echo "rtk is installed by another route — remove it by hand"
fi
