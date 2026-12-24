#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
unit="$here/home/dot_config/systemd/user/claude-remote-control.service"
settings="$here/home/dot_config/claude-remote-control/settings.json"

fail() {
    echo "FAIL: $1"
    exit 1
}

# Sessions start in auto mode, where the classifier stands in for prompts;
# bypass is left selectable, so neither lock may come back unnoticed.
exec_line="$(grep '^ExecStart=' "$unit")"
grep -q -- '--permission-mode auto ' <<<"$exec_line" || fail "the unit must start sessions in auto mode"
grep -q -- '--settings %h/.config/claude-remote-control/settings.json$' <<<"$exec_line" ||
    fail "the unit must pass the settings file"
jq -e '.permissions == {defaultMode: "auto"}' "$settings" >/dev/null ||
    fail "the settings file must start sessions in auto mode and lock no mode out"

# Exposing a machine is decided per machine, never by an apply.
if grep -l 'claude-remote-control' "$here"/home/run_*; then
    fail "no run script may touch remote control"
fi
if find "$here/home/dot_config/systemd" -path '*.wants/*' -name '*claude-remote-control*' | grep .; then
    fail "no managed symlink may enable remote control"
fi
grep -qxF '.config/claude-remote-control/**' "$here/home/.chezmoiignore" || fail "gaming machines must not get the settings"

echo "PASS"
