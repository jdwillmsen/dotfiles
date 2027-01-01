#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# Existing file has a user theme + a user-overridden model; script must keep both, add statusLine.
# The model here must differ from the DEFAULTS model, or the override assertion
# passes on the default value and proves nothing.
# The modify script's only template directive sits inside a single-quoted string,
# so running it unrendered is valid bash and behaves exactly as a non-gaming role
# does; the gaming render is covered by test_gaming_role.sh.
existing='{"theme":"light","model":"haiku","cleanupPeriodDays":90}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
# Windows ships a python3 Store-stub that fails on exec; probe for a real one.
PY=python3
"$PY" -c "" >/dev/null 2>&1 || PY=python
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert d["theme"]=="light", "user theme lost"; \
 assert d["cleanupPeriodDays"]==36500, "a short transcript retention on disk survived"; \
 assert d["model"]=="haiku", "user model overwritten"; \
 assert d["statusLine"]["command"]=="claude-status", "statusLine missing"; \
 assert d["statusLine"]["refreshInterval"]==10, "refreshInterval default missing"; \
 assert "subagentStatusLine" not in d, "deprecated subagentStatusLine written"; print("PASS")'

# A machine set up before the subagent-rows mod still has the deprecated key.
# Only the claude-status value is ours to drop.
out="$(printf '%s' '{"subagentStatusLine":{"type":"command","command":"claude-status -subagents"}}' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert "subagentStatusLine" not in d, "deprecated subagentStatusLine kept"; \
 assert d["statusLine"]["command"]=="claude-status", "main statusLine lost"; print("PASS")'
out="$(printf '%s' '{"subagentStatusLine":{"type":"command","command":"my-rows"}}' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert d["subagentStatusLine"]["command"]=="my-rows", "own subagentStatusLine dropped"; print("PASS")'

# A fresh install (no existing file) takes the dotfiles model default.
out="$(printf '' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert d["model"]=="opus", "default model should be opus"; \
 assert d["env"]["MAX_MCP_OUTPUT_TOKENS"]=="50000", "MCP output budget default missing"; \
 assert d["env"]["BASH_DEFAULT_TIMEOUT_MS"]=="180000", "bash timeout default missing"; \
 assert d["env"]["CLAUDE_CODE_SUBAGENT_MODEL"]=="sonnet", "subagent model default missing"; print("PASS")'

# env merges per-key: a user-set var survives while the other default fills in.
existing='{"env":{"MAX_MCP_OUTPUT_TOKENS":"9000"}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert d["env"]["MAX_MCP_OUTPUT_TOKENS"]=="9000", "user env var overwritten"; \
 assert d["env"]["BASH_DEFAULT_TIMEOUT_MS"]=="180000", "sibling env default not merged in"; print("PASS")'

# A pre-existing statusLine dict must gain new default keys (refreshInterval)
# without losing user-set values (custom command).
existing='{"statusLine":{"type":"command","command":"my-status"}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); \
 assert d["statusLine"]["command"]=="my-status", "user statusLine command overwritten"; \
 assert d["statusLine"]["refreshInterval"]==10, "refreshInterval not merged into existing statusLine"; print("PASS")'

# enabledPlugins and skillOverrides keys the template lists override existing
# values (a `false` default must flip an on-disk `true`), while keys the
# template does not list survive untouched.
existing='{"enabledPlugins":{"ralph-loop@claude-plugins-official":true,"my-plugin@mine":true,"superpowers@claude-plugins-official":false},"skillOverrides":{"lavish":"on","my-skill":"name-only"}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); p=d["enabledPlugins"]; s=d["skillOverrides"]; \
 assert p["ralph-loop@claude-plugins-official"] is False, "listed plugin not forced off"; \
 assert p["remember@claude-plugins-official"] is False, "listed plugin missing"; \
 assert p["my-plugin@mine"] is True, "unlisted plugin lost"; \
 assert p["superpowers@claude-plugins-official"] is False, "unlisted plugin toggle overwritten"; \
 assert s["my-skill"]=="name-only", "unlisted skillOverride lost"; \
 assert s["lavish"]=="off", "listed skillOverride not enforced"; print("PASS")'

# deniedMcpServers is a union: the template's connectors are added, a server
# the user denied locally survives, re-running does not duplicate entries, and
# the formerly enforced Gmail deny is removed.
existing='{"deniedMcpServers":[{"serverName":"claude.ai Slack"},{"serverName":"claude.ai Gmail"}]}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); names=[e["serverName"] for e in d["deniedMcpServers"]]; \
 assert "claude.ai Slack" in names, "locally denied server dropped"; \
 assert "claude.ai Atlassian Rovo" in names, "template-denied server missing"; \
 assert names.count("claude.ai Atlassian Rovo")==1, "deny entries duplicated"; \
 assert "claude.ai Gmail" not in names, "removed deny entry kept"; \
 assert "claude.ai Claude Docs" in names, "template-denied server missing"; \
 assert not any("Google Drive" in n for n in names), "kept connector denied"; print("PASS")'

# REMOVED keys are deleted from the merged result even though the merge would
# otherwise keep them, while unknown user keys in the same section survive.
existing='{"skillOverrides":{"tdd":"off","zoom-out":"off","setup-matt-pocock-skills":"off","my-skill":"off"}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; s=json.load(sys.stdin)["skillOverrides"]; \
 assert not {"tdd","zoom-out","setup-matt-pocock-skills"} & set(s), "removed skillOverrides kept: %s" % s; \
 assert s["my-skill"]=="off", "unknown user skillOverride removed"; \
 assert s["lavish"]=="off", "enforced skillOverride lost"; print("PASS")'

# The delivery-state guard is enforced, once for the writing tools and once for the reading ones: present on a fresh
# install, added next to hooks written by hand, never duplicated, and not switched off by an
# on-disk PreToolUse list that omits it.
# shellcheck disable=SC2016  # the python source carries a literal $HOME, which the settings file keeps unexpanded
guard_check='import json,sys; d=json.load(sys.stdin); pre=d["hooks"]["PreToolUse"]; \
 want="$HOME/.claude/hooks/guard-delivery-state.sh"; \
 entries=[e for e in pre if any(h["command"].endswith("guard-delivery-state.sh") for h in e["hooks"])]; \
 assert sorted(e["matcher"] for e in entries)==["Read|Grep|Glob","Write|Edit|MultiEdit|Bash"], [e["matcher"] for e in entries]; \
 guards=[h for e in entries for h in e["hooks"] if h["command"].endswith("guard-delivery-state.sh")]; \
 assert len(guards)==2, "guard hook count %d" % len(guards); \
 assert all(g["command"]==want and g["type"]=="command" for g in guards), guards'
out="$(printf '' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$guard_check; print(\"PASS\")"

# The retired rtk hook is dropped from an on-disk list, alone in its entry or beside a hook written by hand, and the
# hand-written hook stays.
existing='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]},{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"},{"type":"command","command":"my-bash-hook"}]}]}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$guard_check; \
cmds=[h[\"command\"] for e in pre for h in e[\"hooks\"]]; \
assert \"rtk hook claude\" not in cmds, \"rtk hook kept\"; \
assert cmds.count(\"my-bash-hook\")==1, \"user hook beside rtk lost\"; \
assert all(e[\"hooks\"] for e in pre), \"empty hook entry left\"; print(\"PASS\")"
existing='{"hooks":{"PreToolUse":[{"matcher":"Task","hooks":[{"type":"command","command":"my-hook"}]}],"Stop":[{"hooks":[{"type":"command","command":"my-stop"}]}]}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$guard_check; \
assert any(h[\"command\"]==\"my-hook\" for e in pre for h in e[\"hooks\"]), \"user hook lost\"; \
assert d[\"hooks\"][\"Stop\"][0][\"hooks\"][0][\"command\"]==\"my-stop\", \"user Stop hook lost\"; print(\"PASS\")"

# A machine that already has the guard's first entry on disk gains the reading-tools entry and keeps one of each.
# shellcheck disable=SC2016  # the settings file keeps a literal $HOME
old_entry='{"hooks":{"PreToolUse":[{"matcher":"Write|Edit|MultiEdit|Bash","hooks":[{"type":"command","command":"$HOME/.claude/hooks/guard-delivery-state.sh"}]}]}}'
out="$(printf '%s' "$old_entry" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$guard_check; print(\"PASS\")"

# The Jira transition check is enforced as a PostToolUse entry: present on a fresh install, added beside an on-disk
# PostToolUse list written by hand, and never duplicated by a re-run.
# shellcheck disable=SC2016  # the python source carries a literal $HOME, which the settings file keeps unexpanded
jira_check='import json,sys; d=json.load(sys.stdin); post=d["hooks"]["PostToolUse"]; \
 entries=[e for e in post if e["matcher"]=="mcp__plugin_atlassian_atlassian__transitionJiraIssue"]; \
 assert len(entries)==1, "jira transition entries %d" % len(entries); \
 assert entries[0]["hooks"]==[{"type":"command","command":"$HOME/.claude/hooks/verify-jira-transition.sh"}], entries'
out="$(printf '' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$jira_check; print(\"PASS\")"
existing='{"hooks":{"PostToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"my-post"}]}]}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$jira_check; \
assert any(h[\"command\"]==\"my-post\" for e in post for h in e[\"hooks\"]), \"user PostToolUse hook lost\"; print(\"PASS\")"

# The shared-browser guard is its own enforced Bash entry, kept once across re-runs.
# shellcheck disable=SC2016  # the python source carries a literal $HOME, which the settings file keeps unexpanded
browser_check='import json,sys; d=json.load(sys.stdin); pre=d["hooks"]["PreToolUse"]; \
 entries=[e for e in pre if any(h["command"].endswith("guard-shared-browser.sh") for h in e["hooks"])]; \
 assert entries==[{"matcher":"Bash","hooks":[{"type":"command","command":"$HOME/.claude/hooks/guard-shared-browser.sh"}]}], entries'
out="$(printf '' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
out="$(printf '%s' "$out" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$browser_check; print(\"PASS\")"

# The PC input guard is its own enforced entry for both shell tools, kept once across re-runs.
# shellcheck disable=SC2016  # the python source carries a literal $HOME, which the settings file keeps unexpanded
input_check='import json,sys; d=json.load(sys.stdin); pre=d["hooks"]["PreToolUse"]; \
 entries=[e for e in pre if any(h["command"].endswith("guard-pc-input.sh") for h in e["hooks"])]; \
 assert entries==[{"matcher":"Bash|PowerShell","hooks":[{"type":"command","command":"$HOME/.claude/hooks/guard-pc-input.sh","timeout":5}]}], entries'
echo "$out" | "$PY" -c "$input_check; print(\"PASS\")"

# The retired advisory hooks are dropped from an on-disk list that still carries them from an earlier apply, and the
# guards beside them stay.
# shellcheck disable=SC2016  # the settings file keeps a literal $HOME
existing='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$HOME/.claude/hooks/warn-stray-clone.sh"}]},{"matcher":"^(Agent|Task|mcp__t3-code__delegate_task)$","hooks":[{"type":"command","command":"$HOME/.claude/hooks/suggest-dispatch-lane.sh"}]}]}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c "$guard_check; \
assert any(h[\"command\"].endswith(\"guard-shared-browser.sh\") for e in pre for h in e[\"hooks\"]), \"browser guard lost\"; \
cmds=[h[\"command\"] for e in pre for h in e[\"hooks\"]]; \
assert not [c for c in cmds if c.endswith((\"warn-stray-clone.sh\", \"suggest-dispatch-lane.sh\"))], cmds; print(\"PASS\")"

# A malformed on-disk hooks value passes through instead of failing the apply.
existing='{"hooks":{"Stop":null,"PreToolUse":["oops",{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]}]}}'
out="$(printf '%s' "$existing" | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl")"
echo "$out" | "$PY" -c 'import json,sys; h=json.load(sys.stdin)["hooks"]; \
 assert h["Stop"] is None, "malformed event changed"; assert "oops" in h["PreToolUse"], "malformed entry dropped"; \
 assert not any(isinstance(e,dict) and any(x.get("command")=="rtk hook claude" for x in e["hooks"]) for e in h["PreToolUse"]), "rtk hook kept"; print("PASS")'

# The per-stream project settings switch other streams' plugins off, keep whatever else the file holds, and settle on a
# re-run. The user settings must not switch a stream plugin off: a session started in a repo or worktree reads no
# grouping-folder settings and would lose the plugin.
for pair in "dotablaze-tech:gameops@private" "jdwillmsen:dotablaze@private" "jdwlabs:dotablaze@private gameops@private"; do
    script="$here/home/projects/${pair%%:*}/dot_claude/modify_settings.json.json"
    out="$(printf '' | bash "$script")"
    out2="$(printf '%s' '{"permissions":{"allow":["Bash(ls:*)"]},"enabledPlugins":{"other@x":true}}' | bash "$script")"
    out3="$(printf '%s' "$out2" | bash "$script")"
    [ "$out2" = "$out3" ] || { echo "FAIL: project settings not idempotent"; exit 1; }
    printf '%s' "$out" | OFF="${pair##*:}" "$PY" -c 'import json,os,sys; a=json.load(sys.stdin); \
 assert a=={"enabledPlugins":{p:False for p in os.environ["OFF"].split()}}, a'
    printf '%s' "$out2" | OFF="${pair##*:}" "$PY" -c 'import json,os,sys; b=json.load(sys.stdin); \
 want={"other@x":True, **{p:False for p in os.environ["OFF"].split()}}; \
 assert b["enabledPlugins"]==want and b["permissions"]["allow"]==["Bash(ls:*)"], b; print("PASS")'
done
# A hand edit that broke a project settings file is passed through untouched rather than failing the apply.
for owner in dotablaze-tech jdwillmsen jdwlabs; do
    for broken in '{"permissions": ' '["not", "an", "object"]'; do
        out="$(printf '%s' "$broken" | bash "$here/home/projects/$owner/dot_claude/modify_settings.json.json" 2>/dev/null)" \
            || { echo "FAIL: malformed project settings failed the script"; exit 1; }
        [ "$out" = "$broken" ] || { echo "FAIL: malformed project settings were rewritten"; exit 1; }
    done
done
echo PASS
printf '' | bash "$here/home/private_dot_claude/modify_settings.json.json.tmpl" | "$PY" -c 'import json,sys; p=json.load(sys.stdin)["enabledPlugins"]; \
 assert "dotablaze@private" not in p and "gameops@private" not in p, p; print("PASS")'
