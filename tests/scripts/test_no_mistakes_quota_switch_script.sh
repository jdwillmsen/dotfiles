#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
trigger="$here/home/run_56-set-no-mistakes-quota-switch.sh.tmpl"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -f "$trigger" ] || fail "missing $(basename "$trigger")"
command -v chezmoi >/dev/null 2>&1 || { echo "SKIP: chezmoi not on this host"; exit 0; }

tmp="$(mktemp -d)"
# shellcheck disable=SC2064  # $tmp must expand now: the trap outlives its scope
trap "rm -rf '$tmp'" EXIT
bash_bin="$(command -v bash)"

render() {  # $1 = sandbox home, $2 = destination
    HOME="$1" chezmoi execute-template --source "$here/home" --destination "$2" <"$trigger"
}

new_home() {  # prints a sandbox home holding a config like the tool's own
    local h
    h="$(mktemp -d "$tmp/home.XXXXXX")"
    mkdir -p "$h/.no-mistakes"
    printf '# global configuration\nagent: [opencode, claude]\n\n# quota_routing:\n#   enabled: false\nci_timeout: "168h"\n' \
        >"$h/.no-mistakes/config.yaml"
    printf '%s' "$h"
}

run_trigger() {  # $1 = home, $2 = no-mistakes version, $3 = destination (default: home); sets $out
    local bin
    bin="$(mktemp -d "$tmp/bin.XXXXXX")"
    printf '#!/bin/sh\necho "no-mistakes version v%s (0000000)"\n' "$2" >"$bin/no-mistakes"
    chmod +x "$bin/no-mistakes"
    render "$1" "${3:-$1}" >"$tmp/rendered.sh"
    out="$(HOME="$1" PATH="$bin:$PATH" BASH_ENV=/dev/null "$bash_bin" "$tmp/rendered.sh" 2>&1)" ||
        fail "the script exited non-zero" "$out"
}

h="$(new_home)"
render "$h" "$h" >"$tmp/lint.sh"
shellcheck -s bash "$tmp/lint.sh" || fail "the rendered script does not pass shellcheck"

# The section is added once, every earlier line survives, and the order stays
# the configured one because the quota report cannot be read.
before="$(cat "$h/.no-mistakes/config.yaml")"
run_trigger "$h" 1.111.0
after="$(cat "$h/.no-mistakes/config.yaml")"
[ "${after#"$before"}" != "$after" ] || fail "existing lines changed" "$after"
printf '%s\n' "$after" | grep -A2 '^quota_routing:$' | tr -d '\n' |
    grep -qF 'quota_routing:  enabled: true  quota_axi_path: /bin/false' || fail "section not written" "$after"
if /bin/false; then fail "the quota report command succeeded"; fi

run_trigger "$h" 1.111.0
grep -q "leaving it alone" <<<"$out" || fail "second run did not report a no-op" "$out"
[ "$after" = "$(cat "$h/.no-mistakes/config.yaml")" ] || fail "second run rewrote the file"

# The comment an earlier version wrote is swapped for the current one, and
# nothing else in the file moves.
h="$(new_home)"
cfg="$h/.no-mistakes/config.yaml"
section='quota_routing:
  enabled: true
  quota_axi_path: /bin/false
trailing_key: kept'
printf '%s\n' '
# Added by dotfiles script 56. Enabling this also reorders the agents by quota
# at run start, which would put the paid Claude plan ahead of the free models.
# An unreadable quota report keeps the configured order and still allows the
# mid-run switch, so the report command is one that always fails.' "$section" >>"$cfg"
settings="$(grep -v '^#' "$cfg")"
run_trigger "$h" 1.111.0
if grep -q "free models" "$cfg"; then fail "the old comment is still there" "$(cat "$cfg")"; fi
[ "$(grep -c "Added by dotfiles script 56" "$cfg")" = 1 ] || fail "the comment is missing or doubled" "$(cat "$cfg")"
[ "$settings" = "$(grep -v '^#' "$cfg")" ] || fail "replacing the comment changed a setting" "$(cat "$cfg")"
before="$(cat "$cfg")"
run_trigger "$h" 1.111.0
[ "$before" = "$(cat "$cfg")" ] || fail "a second run changed the file again"

# A hand-written section, an older binary and a foreign destination are left alone.
h="$(new_home)"
printf 'quota_routing:\n  enabled: false\n' >>"$h/.no-mistakes/config.yaml"
before="$(cat "$h/.no-mistakes/config.yaml")"
run_trigger "$h" 1.111.0
[ "$before" = "$(cat "$h/.no-mistakes/config.yaml")" ] || fail "a hand-written section was changed"

h="$(new_home)"
before="$(cat "$h/.no-mistakes/config.yaml")"
run_trigger "$h" 1.98.9
grep -q "predates" <<<"$out" || fail "no diagnostic for an old binary" "$out"
run_trigger "$h" 1.111.0 "$(mktemp -d "$tmp/dest.XXXXXX")"
grep -q "not the live home" <<<"$out" || fail "a scratch apply did not announce the skip" "$out"
[ "$before" = "$(cat "$h/.no-mistakes/config.yaml")" ] || fail "a skipped run changed the config"

h="$(mktemp -d "$tmp/home.XXXXXX")"
run_trigger "$h" 1.111.0
grep -q "no-mistakes init" <<<"$out" || fail "no diagnostic without a config" "$out"

echo "PASS"
