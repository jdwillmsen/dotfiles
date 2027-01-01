#!/usr/bin/env bash
set -euo pipefail
# The trigger prefers T3CODE_HOME over $HOME/.t3, and T3 sets it in every
# session it starts, so a run from inside T3 would rewrite the live settings.
unset T3CODE_HOME
here="$(cd "$(dirname "$0")/../.." && pwd)"
trigger="$here/home/run_after_55-sync-t3-models.sh.tmpl"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -f "$trigger" ] || fail "missing $(basename "$trigger")"
command -v chezmoi >/dev/null 2>&1 || { echo "SKIP: chezmoi not on this host"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on this host"; exit 0; }

tmp="$(mktemp -d)"
# shellcheck disable=SC2064  # $tmp must expand now: the trap outlives its scope
trap "rm -rf '$tmp'" EXIT

new_home() {
    local h; h="$(mktemp -d "$tmp/home.XXXXXX")"
    mkdir -p "$h/.t3/userdata" "$h/.t3/runtime"
    printf '{"activeVersion":"%s"}\n' "${1-0.1.17}" >"$h/.t3/runtime/service-state.json"
    printf '%s\n' "$h"
}

run_trigger() {  # $1 = sandbox home, $2 = destination (default $1); sets $out and $rc
    HOME="$1" chezmoi execute-template --source "$here/home" --destination "${2:-$1}" <"$trigger" >"$tmp/rendered.sh"
    set +e
    out="$(HOME="$1" BASH_ENV=/dev/null bash "$tmp/rendered.sh" 2>&1)"
    rc=$?
    set -e
}

h="$(new_home)"
run_trigger "$h"
shellcheck -s bash "$tmp/rendered.sh" || fail "the rendered trigger does not pass shellcheck"
{ [ "$rc" -eq 0 ] && [ -z "$out" ]; } || fail "a box without T3 was not a silent success" "$out"
[ -e "$h/.t3/userdata/settings.json" ] && fail "settings were created on a box without T3"

# ── Stale choices are replaced; everything else survives ──
s="$h/.t3/userdata/settings.json"
cat >"$s" <<'JSON'
{"favorites":[{"provider":"claudeAgent","model":"claude-fable-5-1"}],
 "defaultModelSelection":{"instanceId":"codex","model":"old"},
 "fallbackModelSelection":{"instanceId":"opencode","model":"old"},
 "projectSettingsOverrides":{"p":{"defaultModelSelection":{"instanceId":"codex","model":"mine"}}},
 "keep":1,
 "providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"customModels":[{"slug":"hand"}]}}}}
JSON
run_trigger "$h"
[ "$rc" -eq 0 ] || fail "trigger failed" "$out"
jq -e '([.favorites[].model] | index("claude-mythos-5-2") and index("claude-opus-5-6") and (index("claude-fable-5-1") | not))
    and .defaultModelSelection.model == "claude-opus-5-6"
    and (.fallbackModelSelection | .instanceId != null and .instanceId != "claudeAgent" and .model != "old")
    and .textGenerationModelSelection.model == "claude-haiku-5-5"
    and .projectSettingsOverrides.p.defaultModelSelection.model == "mine"
    and .keep == 1
    and ([.providerInstances.claudeAgent.config.customModels[].slug] == ["hand","opusplan"])' "$s" >/dev/null \
    || fail "settings were not reconciled" "$(cat "$s")"

# ── Every Claude favorite can be picked ──
# T3 hides a favorite it has no model for. These are the current Claude models
# T3 lists itself; any other favorite needs a custom entry. Mythos is listed
# only for a signed-in account approved for it, never with a dummy API key.
unlisted="$(jq -r '["claude-opus-5-6","claude-sonnet-5-6","claude-haiku-5-5","claude-fable-5-2","claude-mythos-5-2"] as $listed
    | [.favorites[] | select(.provider == "claudeAgent") | .model]
      - $listed - [.providerInstances.claudeAgent.config.customModels[].slug]
    | join(" ")' "$s")"
[ -z "$unlisted" ] || fail "favorites T3 cannot show: $unlisted"

# ── A second run writes nothing ──
before="$(stat -c '%i' "$s")"
run_trigger "$h"
{ [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(stat -c '%i' "$s")" = "$before" ]; } || fail "a second run was not a no-op" "$out"

# ── A fresh settings file gets a usable Claude instance ──
h="$(new_home)"
echo '{}' >"$h/.t3/userdata/settings.json"
run_trigger "$h"
jq -e '.providerInstances.claudeAgent | .driver == "claudeAgent" and .config.customModels[0].slug == "opusplan"' \
    "$h/.t3/userdata/settings.json" >/dev/null || fail "opusplan was not seeded" "$out"

# ── Claude settings from before provider instances move into the new one ──
h="$(new_home)"
echo '{"providers":{"claudeAgent":{"enabled":true,"homePath":"/srv/claude"}}}' >"$h/.t3/userdata/settings.json"
run_trigger "$h"
jq -e '.providerInstances.claudeAgent | .enabled == true and .config.homePath == "/srv/claude"' \
    "$h/.t3/userdata/settings.json" >/dev/null || fail "older Claude settings were dropped" "$out"

h="$(new_home)"
echo '{"providers":{"claudeAgent":{"enabled":false,"homePath":"/srv/claude"}}}' >"$h/.t3/userdata/settings.json"
run_trigger "$h"
jq -e '.providerInstances.claudeAgent | .enabled == false and .config.homePath == "/srv/claude"' \
    "$h/.t3/userdata/settings.json" >/dev/null || fail "a disabled Claude provider was turned back on" "$out"

h="$(new_home)"
echo '{"providers":{"claudeAgent":{"homePath":"/srv/claude"}},"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":false}}}' \
    >"$h/.t3/userdata/settings.json"
run_trigger "$h"
jq -e '.providerInstances.claudeAgent | .enabled == false and .config.homePath == "/srv/claude"
    and .config.customModels[0].slug == "opusplan"' \
    "$h/.t3/userdata/settings.json" >/dev/null || fail "an instance without a config lost the older Claude settings" "$out"

# ── An instance that already has a config does not take older settings back ──
h="$(new_home)"
echo '{"providers":{"claudeAgent":{"homePath":"/srv/old"}},"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"homePath":"/srv/new"}}}}' \
    >"$h/.t3/userdata/settings.json"
run_trigger "$h"
jq -e '.providerInstances.claudeAgent.config.homePath == "/srv/new"' \
    "$h/.t3/userdata/settings.json" >/dev/null || fail "older Claude settings replaced the current ones" "$out"

# ── A runtime too old for custom model objects is left alone ──
h="$(new_home 0.0.38)"
echo '{}' >"$h/.t3/userdata/settings.json"
run_trigger "$h"
{ [ "$rc" -eq 0 ] && [ "$(cat "$h/.t3/userdata/settings.json")" = '{}' ]; } || fail "an old runtime was written to" "$out"

# ── A file that does not parse is left as it was ──
h="$(new_home)"
echo '{broken' >"$h/.t3/userdata/settings.json"
run_trigger "$h"
{ [ "$rc" -eq 0 ] && [ "$(cat "$h/.t3/userdata/settings.json")" = '{broken' ]; } || fail "an unparsable file was touched" "$out"

# ── An apply to another destination leaves the live home alone ──
h="$(new_home)"
echo '{}' >"$h/.t3/userdata/settings.json"
run_trigger "$h" "$tmp/elsewhere"
[ "$(cat "$h/.t3/userdata/settings.json")" = '{}' ] || fail "a foreign destination changed live settings" "$out"

echo "PASS: t3 models"
