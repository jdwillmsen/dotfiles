#!/usr/bin/env bash
# change-class reads the real change-risk policy, so these tests classify
# known paths against it and keep a fixture repo for the diff modes.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
cc="$here/home/dot_local/bin/executable_change-class"
rules="$here/home/dot_config/agents/change-risk.toml"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$cc" ] || fail "change-class missing or not executable"
python3 -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" "$cc" || fail "change-class does not parse"

tmp="$(mktemp -d)"
# shellcheck disable=SC2064  # $tmp must expand now: the trap outlives its scope
trap "chmod -R u+w '$tmp' 2>/dev/null; rm -rf '$tmp'" EXIT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

out="$tmp/out"
err="$tmp/err"

run_in() {
    local dir="$1" want="$2" got=0
    shift 2
    ( cd "$dir" && "$cc" "$@" ) >"$out" 2>"$err" || got=$?
    [ "$got" = "$want" ] || fail "change-class $* exited $got, want $want" "$(cat "$out" "$err")"
}

run() { run_in "$PWD" "$@"; }

files_tier() {
    local path="$1" got=0
    printf '%s\n' "$path" | "$cc" --rules "$rules" --files - >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying $path exited $got" "$(cat "$out" "$err")"
    sed -n 's/^tier: //p' "$out"
}

expect_files_tier() {
    local path="$1" want="$2" got
    got="$(files_tier "$path")"
    [ "$got" = "$want" ] || fail "$path classified $got, want $want" "$(cat "$out")"
}

plan_tier() {
    local dir="$1" text="$2" got=0
    ( cd "$dir" && printf '%s\n' "$text" | "$cc" --rules "$rules" --plan - ) >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying plan exited $got" "$(cat "$out" "$err")"
    sed -n 's/^tier: //p' "$out"
}

repo_files() {
    local repo="$1" path="$2" got=0
    shift 2
    ( cd "$tmp" && printf '%s\n' "$path" | "$cc" --rules "$rules" --files - --repo "$repo" "$@" ) \
        >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying $path as $repo exited $got" "$(cat "$out" "$err")"
}

new_repo() {
    mkdir -p "$1"
    git -C "$1" init -q -b main
}

commit_all() {
    git -C "$1" add -A && git -C "$1" commit -qm "$2"
}

# ── The real policy classifies the paths the design names ──
expect_files_tier README.md R0
expect_files_tier tests/scripts/test_x.sh R0
expect_files_tier src/app.ts R1
expect_files_tier .github/workflows/ci.yml R2
expect_files_tier charts/app/values-prd.yaml R3
expect_files_tier scripts/provision-foo.sh R3
expect_files_tier home/dot_config/agents/AGENTS.md R3

[ "$(plan_tier "$tmp" 'wipe the world and restart the server while players are online')" = R3 ] \
    || fail "an irreversible plan is not R3" "$(cat "$out")"
[ "$(plan_tier "$tmp" 'add a unit test for the parser')" = R0 ] \
    || fail "a benign plan is not R0" "$(cat "$out")"

# ── Output fields and labels are the contract ──
cat >"$tmp/expected" <<'EOF'
tier: R2
tags[1]: ci
merge: agent-review
reviewer: review@sonnet+
human: false
interview: false
labels[2]: risk/R2,tag/ci
reasons[1]{rule,tier,where}:
  ci-workflows,R2,.github/workflows/ci.yml
files: 1
lines: 0
content_scanned: false
EOF
printf '.github/workflows/ci.yml\n' | "$cc" --rules "$rules" --files - --repo acme/app >"$out" 2>"$err" \
    || fail "ci.yml classification failed" "$(cat "$err")"
diff -u "$tmp/expected" "$out" || fail "ci.yml output fields changed" "$(cat "$out")"

# ── Highest matching rule wins; --explain keeps the losers ──
printf 'charts/app/values-prd.yaml\n' | "$cc" --rules "$rules" --files - >"$out"
grep -qx 'tier: R3' "$out" || fail "prd values did not win over deploy config" "$(cat "$out")"
grep -qx 'tags\[2\]: deploy,prd' "$out" || fail "prd tags are wrong" "$(cat "$out")"
grep -qx '  prd-config,R3,charts/app/values-prd.yaml' "$out" || fail "prd reason missing" "$(cat "$out")"
if grep -q 'deploy-config' "$out"; then fail "the losing rule is in the default reasons" "$(cat "$out")"; fi
printf 'charts/app/values-prd.yaml\n' | "$cc" --rules "$rules" --files - --explain >"$out"
grep -qx '  deploy-config,R2,charts/app/values-prd.yaml' "$out" \
    || fail "--explain dropped a matched rule" "$(cat "$out")"

# The design's example: docs stays a tag, but only deciding tiers label the PR.
printf 'README.md\n.github/workflows/ci.yml\n' \
    | "$cc" --rules "$rules" --files - --repo deployments >"$out"
grep -qx 'tags\[3\]: ci,deploy,docs' "$out" || fail "the example tags differ" "$(cat "$out")"
grep -qx 'labels\[3\]: risk/R2,tag/ci,tag/deploy' "$out" \
    || fail "an R0 docs tag leaked into the labels" "$(cat "$out")"
grep -qx '  ci-workflows,R2,.github/workflows/ci.yml' "$out" || fail "the example CI reason differs" "$(cat "$out")"
grep -qx '  deploy floor,R2,repo deployments' "$out" || fail "the example floor reason differs" "$(cat "$out")"

# ── Glob semantics: ** crosses directories, * does not, exclude wins ──
glob_rules="$tmp/glob-risk.toml"
cat >"$glob_rules" <<'TOML'
[tiers.R0]
merge = "auto"
reviewer = "none"
human = false
interview = false

[tiers.R1]
merge = "agent-review"
reviewer = "review@other-family"
human = false
interview = false

[tiers.R2]
merge = "agent-review"
reviewer = "review@sonnet+"
human = false
interview = false

[tiers.R3]
merge = "human"
reviewer = "review@opus"
human = true
interview = true

[size]
files = 100
lines = 10000
cap = "R2"

[default]
tier = "R1"
tag = "code"

[[rule]]
id = "root-text"
tag = "docs"
tier = "R0"
paths = ["foo/*.txt"]

[[rule]]
id = "deep"
tag = "docs"
tier = "R0"
paths = ["deep/**/file.txt"]

[[rule]]
id = "all-md"
tag = "docs"
tier = "R0"
paths = ["**/*.md"]
exclude = ["**/AGENTS.md"]
TOML
custom_tier() {
    local path="$1" got=0
    printf '%s\n' "$path" | "$cc" --rules "$glob_rules" --files - >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "custom rule classification exited $got" "$(cat "$out" "$err")"
    sed -n 's/^tier: //p' "$out"
}
[ "$(custom_tier foo/a.txt)" = R0 ] || fail "* did not match within one directory"
[ "$(custom_tier foo/bar/b.txt)" = R1 ] || fail "* crossed a directory boundary"
[ "$(custom_tier deep/file.txt)" = R0 ] || fail "** did not match zero directories"
[ "$(custom_tier deep/a/b/file.txt)" = R0 ] || fail "** did not cross directories"
[ "$(custom_tier sub/notes.md)" = R0 ] || fail "**/*.md missed a nested markdown file"
[ "$(custom_tier sub/AGENTS.md)" = R1 ] || fail "an exclude glob did not switch the rule off"

# ── Unknown paths are R1, an empty change is R0 ──
expect_files_tier src/unknown.rs R1
printf 'src/unknown.rs\n' | "$cc" --rules "$rules" --files - >"$out"
grep -qx 'tags\[1\]: code' "$out" || fail "an unknown path lost the code tag" "$(cat "$out")"
grep -qx '  default,R1,src/unknown.rs' "$out" || fail "an unknown path lost its default reason" "$(cat "$out")"

printf '' | "$cc" --rules "$rules" --files - >"$out"
grep -qx 'tier: R0' "$out" || fail "an empty change is not R0" "$(cat "$out")"
grep -qx 'files: 0' "$out" || fail "an empty change reports files" "$(cat "$out")"
grep -qx 'reasons\[0\]{rule,tier,where}:' "$out" || fail "an empty change reports reasons" "$(cat "$out")"

# ── Size lifts R0/R1 to the cap, and only at the threshold ──
for i in $(seq 1 24); do printf 'docs/file%s.md\n' "$i"; done >"$tmp/twenty-four.txt"
run 0 --rules "$rules" --files "$tmp/twenty-four.txt"
grep -qx 'tier: R0' "$out" || fail "24 docs files were treated as large" "$(cat "$out")"
for i in $(seq 1 25); do printf 'docs/file%s.md\n' "$i"; done >"$tmp/twenty-five.txt"
run 0 --rules "$rules" --files "$tmp/twenty-five.txt"
grep -qx 'tier: R2' "$out" || fail "25 files did not lift R0 to the size cap" "$(cat "$out")"
grep -q '^  size,R2,' "$out" || fail "the size lift has no reason" "$(cat "$out")"

# ── Default policy path, and unreadable policy fails closed ──
mkdir -p "$tmp/home/.config/agents"
cp "$rules" "$tmp/home/.config/agents/change-risk.toml"
got=0
( cd "$tmp" && printf 'src/app.ts\n' | env -u XDG_CONFIG_HOME HOME="$tmp/home" "$cc" --files - ) \
    >"$out" 2>"$err" || got=$?
[ "$got" = 0 ] || fail "the default rules path exited $got" "$(cat "$out" "$err")"
grep -qx 'tier: R1' "$out" || fail "the default rules path was not used" "$(cat "$out")"

mkdir -p "$tmp/empty-home"
got=0
( cd "$tmp" && env -u XDG_CONFIG_HOME HOME="$tmp/empty-home" "$cc" --plan /dev/null ) \
    >"$out" 2>"$err" || got=$?
[ "$got" = 1 ] || fail "a missing default policy exited $got, want 1" "$(cat "$out" "$err")"
grep -qx 'code: 1' "$out" || fail "a missing policy has no structured error" "$(cat "$out")"

run 1 --rules "$tmp/no-such.toml" --plan /dev/null
grep -qx 'code: 1' "$out" || fail "a missing --rules file did not fail closed" "$(cat "$out")"
printf 'not toml [[[\n' >"$tmp/bad.toml"
run 1 --rules "$tmp/bad.toml" --plan /dev/null
grep -qx 'code: 1' "$out" || fail "invalid TOML did not fail closed" "$(cat "$out")"

cat >"$tmp/missing-tier.toml" <<'TOML'
[tiers.R0]
merge = "auto"
reviewer = "none"
human = false
interview = false

[size]
files = 25
lines = 800
cap = "R2"

[default]
tier = "R1"
tag = "code"
TOML
run 1 --rules "$tmp/missing-tier.toml" --plan /dev/null
grep -qx 'code: 1' "$out" || fail "a missing tier did not fail closed" "$(cat "$out")"

cat >"$tmp/bad-tier.toml" <<'TOML'
[tiers.R0]
merge = "auto"
reviewer = "none"
human = false
interview = false

[tiers.R1]
merge = "agent-review"
reviewer = "review@other-family"
human = false
interview = false

[tiers.R2]
merge = "agent-review"
reviewer = "review@sonnet+"
human = false
interview = false

[tiers.R3]
merge = "human"
reviewer = "review@opus"
human = true
interview = true

[size]
files = 25
lines = 800
cap = "R2"

[default]
tier = "R1"
tag = "code"

[[rule]]
id = "bad"
tag = "x"
tier = "R9"
paths = ["**"]
TOML
run 1 --rules "$tmp/bad-tier.toml" --plan /dev/null
grep -qx 'code: 1' "$out" || fail "an invalid rule tier did not fail closed" "$(cat "$out")"

cat >"$tmp/bad-regex.toml" <<'TOML'
[tiers.R0]
merge = "auto"
reviewer = "none"
human = false
interview = false

[tiers.R1]
merge = "agent-review"
reviewer = "review@other-family"
human = false
interview = false

[tiers.R2]
merge = "agent-review"
reviewer = "review@sonnet+"
human = false
interview = false

[tiers.R3]
merge = "human"
reviewer = "review@opus"
human = true
interview = true

[size]
files = 25
lines = 800
cap = "R2"

[default]
tier = "R1"
tag = "code"

[[rule]]
id = "bad"
tag = "x"
tier = "R3"
content = ["("]
TOML
run 1 --rules "$tmp/bad-regex.toml" --plan /dev/null
grep -qx 'code: 1' "$out" || fail "an invalid expression did not fail closed" "$(cat "$out")"

# ── Floors: --repo and the git remote, docs exempt ──
repo_files deployments src/app.ts
grep -qx 'tier: R2' "$out" || fail "the deployments floor did not raise code" "$(cat "$out")"
grep -qx '  deploy floor,R2,repo deployments' "$out" || fail "the floor reason is wrong" "$(cat "$out")"
repo_files deployments README.md
grep -qx 'tier: R0' "$out" || fail "a docs-only change waited on the deployments floor" "$(cat "$out")"
repo_files infrastructure src/app.ts
grep -qx 'tier: R2' "$out" || fail "the infrastructure floor did not raise code" "$(cat "$out")"
grep -qx '  infra floor,R2,repo infrastructure' "$out" \
    || fail "the infrastructure floor reason is wrong" "$(cat "$out")"

remote_repo="$tmp/remote-repo"
new_repo "$remote_repo"
git -C "$remote_repo" remote add origin git@github.com:acme/deployments.git
printf 'a\n' >"$remote_repo/app.ts"
commit_all "$remote_repo" one
git -C "$remote_repo" update-ref refs/remotes/origin/main HEAD
printf 'b\n' >>"$remote_repo/app.ts"
commit_all "$remote_repo" two
run_in "$remote_repo" 0 --rules "$rules"
grep -qx 'tier: R2' "$out" || fail "the origin remote did not supply the floor repo" "$(cat "$out")"
grep -qx '  deploy floor,R2,repo deployments' "$out" || fail "the remote floor reason is wrong" "$(cat "$out")"

bare_remote="$tmp/bare-remote"
new_repo "$bare_remote"
git -C "$bare_remote" remote add origin "$tmp/deployments.git"
printf 'a\n' >"$bare_remote/app.ts"
commit_all "$bare_remote" one
git -C "$bare_remote" update-ref refs/remotes/origin/main HEAD
printf 'b\n' >>"$bare_remote/app.ts"
commit_all "$bare_remote" two
run_in "$bare_remote" 0 --rules "$rules"
grep -qx 'tier: R2' "$out" || fail "a bare remote repo did not supply the floor" "$(cat "$out")"
grep -qx '  deploy floor,R2,repo deployments' "$out" || fail "the bare repo floor reason is wrong" "$(cat "$out")"

# ── Diff mode: merge-base with origin/main; no guessed base ──
repo="$tmp/repo"
new_repo "$repo"
printf '# doc\n' >"$repo/README.md"
commit_all "$repo" base
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" checkout -qb feature
mkdir -p "$repo/src"
printf 'export const x = 1\n' >"$repo/src/app.ts"
commit_all "$repo" change
run_in "$repo" 0 --rules "$rules"
grep -qx 'tier: R1' "$out" || fail "merge-base diff lost the new file" "$(cat "$out")"
grep -qx 'files: 1' "$out" || fail "merge-base diff file count is wrong" "$(cat "$out")"
grep -qx 'lines: 1' "$out" || fail "merge-base diff line count is wrong" "$(cat "$out")"
if grep -qx 'content_scanned: false' "$out"; then fail "a normal diff claimed a skipped content scan"; fi

got=0
wipe='wipe the world and restart the server while players are online'
( cd "$repo" && printf '%s\n' "$wipe" | "$cc" --rules "$rules" --plan - --diff ) \
    >"$out" 2>"$err" || got=$?
[ "$got" = 0 ] || fail "diff plus plan exited $got" "$(cat "$out" "$err")"
grep -qx 'tier: R3' "$out" || fail "a diff plus an R3 plan did not combine to R3" "$(cat "$out")"
( cd "$repo" && printf 'add a unit test for the parser\n' | "$cc" --rules "$rules" --plan - --diff ) >"$out"
grep -qx 'tier: R1' "$out" || fail "a benign plan lowered the diff tier" "$(cat "$out")"

fallback="$tmp/fallback"
new_repo "$fallback"
printf 'a\n' >"$fallback/app.ts"
commit_all "$fallback" one
git -C "$fallback" commit -q --allow-empty -m two
printf 'b\n' >>"$fallback/app.ts"
run_in "$fallback" 1 --rules "$rules"
grep -qx 'code: 1' "$out" || fail "a missing base did not fail with a structured error" "$(cat "$out")"
grep -q -- '--base' "$out" || fail "the missing-base error does not say to pass --base" "$(cat "$out")"
run_in "$fallback" 0 --rules "$rules" --base HEAD
grep -qx 'lines: 1' "$out" || fail "--base HEAD did not diff the working tree" "$(cat "$out")"

single="$tmp/single"
new_repo "$single"
printf 'a\n' >"$single/app.ts"
commit_all "$single" one
printf 'b\n' >>"$single/app.ts"
run_in "$single" 0 --rules "$rules"
grep -qx 'tier: R1' "$out" || fail "a first commit's working change was not classified" "$(cat "$out")"
grep -qx 'lines: 2' "$out" || fail "a lone commit was not diffed against the empty tree" "$(cat "$out")"

clean="$tmp/clean"
new_repo "$clean"
printf 'x\n' >"$clean/app.ts"
commit_all "$clean" one
git -C "$clean" update-ref refs/remotes/origin/main HEAD
run_in "$clean" 0 --rules "$rules"
grep -qx 'tier: R0' "$out" || fail "a clean repo is not an empty change" "$(cat "$out")"
grep -qx 'files: 0' "$out" || fail "a clean repo reports files" "$(cat "$out")"

mkdir -p "$tmp/not-a-repo"
run_in "$tmp/not-a-repo" 1 --rules "$rules"
grep -qx 'code: 1' "$out" || fail "a non-repository without inputs did not fail" "$(cat "$out")"

# ── Content rules: changed lines only, never an R0 path ──
content="$tmp/content"
new_repo "$content"
printf '# doc\n' >"$content/README.md"
printf 'echo ok\n' >"$content/run.sh"
commit_all "$content" base
printf 'kubectl delete pod x\n' >>"$content/run.sh"
printf 'kubectl delete pod x\n' >>"$content/README.md"
run_in "$content" 0 --rules "$rules" --base HEAD
grep -qx 'tier: R3' "$out" || fail "an added destructive line is not R3" "$(cat "$out")"
grep -qx '  destructive-command,R3,run.sh' "$out" || fail "the destructive reason is missing" "$(cat "$out")"
if grep -q 'destructive-command,R3,README.md' "$out"; then fail "content rules scanned an R0 docs path"; fi

removed="$tmp/removed"
new_repo "$removed"
printf 'terraform destroy -auto-approve\n' >"$removed/run.sh"
commit_all "$removed" base
printf 'echo ok\n' >"$removed/run.sh"
run_in "$removed" 0 --rules "$rules" --base HEAD
grep -qx 'tier: R3' "$out" || fail "a removed destructive line was not scanned" "$(cat "$out")"

# ── Size lifts on changed lines, and caps content scans ──
large="$tmp/large"
new_repo "$large"
printf 'a\n' >"$large/app.ts"
commit_all "$large" one
git -C "$large" update-ref refs/remotes/origin/main HEAD
git -C "$large" commit -q --allow-empty -m two
python3 -c 'import sys; open(sys.argv[1], "a").write("line\n" * 800)' "$large/app.ts"
run_in "$large" 0 --rules "$rules"
grep -qx 'tier: R2' "$out" || fail "800 changed lines did not lift R1 to the cap" "$(cat "$out")"
grep -qx 'lines: 800' "$out" || fail "the changed-line count is wrong" "$(cat "$out")"

huge="$tmp/huge"
new_repo "$huge"
printf 'a\n' >"$huge/app.ts"
commit_all "$huge" one
git -C "$huge" update-ref refs/remotes/origin/main HEAD
git -C "$huge" commit -q --allow-empty -m two
python3 -c 'import sys; open(sys.argv[1], "w").write("kubectl delete " + "x" * 2200000 + "\n")' "$huge/app.ts"
run_in "$huge" 0 --rules "$rules"
grep -qx 'content_scanned: false' "$out" || fail "a diff over the content cap was still scanned" "$(cat "$out")"
if grep -q 'destructive' "$out"; then fail "a skipped content scan still matched a rule"; fi
grep -qx 'tier: R2' "$out" || fail "a skipped content scan did not raise the tier to R2" "$(cat "$out")"
grep -q 'scan-truncated' "$out" || fail "a skipped content scan gave no scan-truncated reason" "$(cat "$out")"

# ── --pr uses gh, passing the repo through ──
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$GH_ARGS_FILE"
cat "$GH_DIFF_FILE"
SH
chmod 755 "$tmp/bin/gh"
cat >"$tmp/pr.diff" <<'DIFF'
diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -1 +1,2 @@
 on: push
+  pull_request:
DIFF
export GH_ARGS_FILE="$tmp/gh-args" GH_DIFF_FILE="$tmp/pr.diff"
got=0
( cd "$tmp" && PATH="$tmp/bin:$PATH" "$cc" --rules "$rules" --pr 42 --repo acme/app ) \
    >"$out" 2>"$err" || got=$?
[ "$got" = 0 ] || fail "--pr exited $got" "$(cat "$out" "$err")"
grep -qx 'tier: R2' "$out" || fail "--pr did not classify the workflow" "$(cat "$out")"
grep -qx 'files: 1' "$out" || fail "--pr file count is wrong" "$(cat "$out")"
grep -qx 'lines: 1' "$out" || fail "--pr line count is wrong" "$(cat "$out")"
[ "$(cat "$GH_ARGS_FILE")" = "$(printf 'pr\ndiff\n42\n--repo\nacme/app')" ] \
    || fail "gh did not receive the PR and repo" "$(cat "$GH_ARGS_FILE")"

# ── Review fixes: every input spelling of a path must meet the same rules ──
pr_run() {
    local diff_file="$1" got=0
    shift
    ( cd "$tmp" && GH_DIFF_FILE="$diff_file" PATH="$tmp/bin:$PATH" "$cc" --rules "$rules" --pr 1 --repo acme/app "$@" ) \
        >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "--pr on $diff_file exited $got" "$(cat "$out" "$err")"
}

new_branch_repo() {
    new_repo "$1"
    printf '# doc\n' >"$1/README.md"
    commit_all "$1" base
    git -C "$1" update-ref refs/remotes/origin/main HEAD
}

# Renames keep the old path visible, in diff mode and in a pull request's diff.
ren="$tmp/ren"
new_repo "$ren"
mkdir -p "$ren/terraform" "$ren/.github"
seq 1 20 >"$ren/terraform/main.tf"
seq 1 20 >"$ren/.github/CODEOWNERS"
commit_all "$ren" base
git -C "$ren" update-ref refs/remotes/origin/main HEAD
mkdir -p "$ren/docs"
git -C "$ren" mv terraform/main.tf docs/main.md
git -C "$ren" mv .github/CODEOWNERS docs/owners.md
echo 21 >>"$ren/docs/main.md"
commit_all "$ren" rename
run_in "$ren" 0 --rules "$rules" --explain
grep -qx 'tier: R3' "$out" || fail "moving terraform and CODEOWNERS into docs is not R3" "$(cat "$out")"
grep -qx '  infra-code,R3,terraform/main.tf' "$out" || fail "the renamed-away terraform path is hidden" "$(cat "$out")"
grep -qx '  governance,R3,.github/CODEOWNERS' "$out" || fail "the renamed-away CODEOWNERS path is hidden" "$(cat "$out")"

cat >"$tmp/rename.diff" <<'DIFF'
diff --git a/terraform/main.tf b/docs/main.md
similarity index 90%
rename from terraform/main.tf
rename to docs/main.md
--- a/terraform/main.tf
+++ b/docs/main.md
@@ -1 +1 @@
-a
+b
diff --git a/.github/CODEOWNERS b/docs/owners.md
similarity index 100%
rename from .github/CODEOWNERS
rename to docs/owners.md
DIFF
pr_run "$tmp/rename.diff" --explain
grep -qx 'tier: R3' "$out" || fail "a renamed pull request diff is not R3" "$(cat "$out")"
grep -qx '  infra-code,R3,terraform/main.tf' "$out" || fail "--pr hid the old terraform path" "$(cat "$out")"
grep -qx '  governance,R3,.github/CODEOWNERS' "$out" || fail "--pr hid the old CODEOWNERS path" "$(cat "$out")"
grep -qx 'files: 4' "$out" || fail "--pr did not count both sides of each rename" "$(cat "$out")"

# Names git quotes (tab, quote, backslash) are decoded, not skipped.
quoted="$tmp/quoted"
new_branch_repo "$quoted"
mkdir -p "$quoted/.github/workflows"
printf 'on: push\n' >"$quoted/.github/workflows/$(printf 'a\tb').yml"
printf 'echo "kubectl delete pod x"\n' >"$quoted/$(printf 'we\tird"q.sh')"
commit_all "$quoted" quoted
run_in "$quoted" 0 --rules "$rules" --explain
grep -q '^  ci-workflows,R2,' "$out" || fail "a tab in a workflow name hid the ci rule" "$(cat "$out")"
grep -q '^  destructive-command,R3,' "$out" || fail "a quoted file name escaped the content rules" "$(cat "$out")"
grep -qx 'tier: R3' "$out" || fail "quoted file names did not reach R3" "$(cat "$out")"

cat >"$tmp/quoted.diff" <<'DIFF'
diff --git "a/.github/workflows/a\tb.yml" "b/.github/workflows/a\tb.yml"
--- "a/.github/workflows/a\tb.yml"
+++ "b/.github/workflows/a\tb.yml"
@@ -1 +1,2 @@
 on: push
+  pull_request:
diff --git "a/we\"ird\\x.sh" "b/we\"ird\\x.sh"
--- "a/we\"ird\\x.sh"
+++ "b/we\"ird\\x.sh"
@@ -0,0 +1 @@
+kubectl delete pod x
DIFF
pr_run "$tmp/quoted.diff" --explain
grep -q '^  ci-workflows,R2,' "$out" || fail "--pr did not decode a quoted workflow name" "$(cat "$out")"
grep -q '^  destructive-command,R3,' "$out" || fail "--pr content rules missed a quoted file name" "$(cat "$out")"
grep -qx 'files: 2' "$out" || fail "--pr counted a quoted name twice" "$(cat "$out")"

# A path that is not valid UTF-8 cannot be judged, so it is critical.
bytes="$tmp/bytes"
new_branch_repo "$bytes"
mkdir -p "$bytes/docs"
printf 'x\n' >"$bytes/docs/$(printf 'bad\377name').md"
run_in "$bytes" 0 --rules "$rules"
grep -qx 'tier: R3' "$out" || fail "an undecodable path is not R3" "$(cat "$out")"
grep -q '^  undecodable-path,R3,' "$out" || fail "an undecodable path has no reason" "$(cat "$out")"
printf 'diff --git "a/docs/\\377.md" "b/docs/\\377.md"\n--- "a/docs/\\377.md"\n+++ "b/docs/\\377.md"\n@@ -0,0 +1 @@\n+x\n' \
    >"$tmp/bytes.diff"
pr_run "$tmp/bytes.diff"
grep -q '^  undecodable-path,R3,' "$out" || fail "--pr missed an undecodable quoted path" "$(cat "$out")"
printf 'printf "\\377\\376"\nkubectl delete pod x\n' >"$bytes/run.sh"
commit_all "$bytes" raw
rm "$bytes/docs/"*.md
run_in "$bytes" 0 --rules "$rules"
grep -q '^  destructive-command,R3,run.sh' "$out" || fail "non-UTF-8 content stopped classification" "$(cat "$out")"
printf 'diff --git a/run.sh b/run.sh\n--- a/run.sh\n+++ b/run.sh\n@@ -0,0 +1,2 @@\n+\377\376\n+kubectl delete pod x\n' \
    >"$tmp/raw.diff"
pr_run "$tmp/raw.diff"
grep -q '^  destructive-command,R3,run.sh' "$out" || fail "--pr stopped on non-UTF-8 diff text" "$(cat "$out")"

# The base is never guessed: a branch is judged from its merge base or not at all.
noorigin="$tmp/noorigin"
new_repo "$noorigin"
printf '# doc\n' >"$noorigin/README.md"
commit_all "$noorigin" one
mkdir -p "$noorigin/terraform"
printf 'x\n' >"$noorigin/terraform/main.tf"
commit_all "$noorigin" two
printf '# doc2\n' >"$noorigin/README.md"
commit_all "$noorigin" three
run_in "$noorigin" 1 --rules "$rules"
grep -q -- '--base' "$out" || fail "the no-origin error does not mention --base" "$(cat "$out")"
if grep -q '^tier:' "$out"; then fail "a missing base still produced a tier" "$(cat "$out")"; fi
run_in "$noorigin" 0 --rules "$rules" --base HEAD~2
grep -qx 'tier: R3' "$out" || fail "--base HEAD~2 missed the terraform commit" "$(cat "$out")"
orphan="$tmp/orphan"
new_branch_repo "$orphan"
git -C "$orphan" checkout -q --orphan unrelated
printf 'x\n' >"$orphan/app.ts"
commit_all "$orphan" unrelated
printf 'y\n' >>"$orphan/app.ts"
commit_all "$orphan" more
run_in "$orphan" 1 --rules "$rules"
grep -q -- '--base' "$out" || fail "an unrelated history did not ask for --base" "$(cat "$out")"

# Untracked files are part of the change, content included, but ignored ones are not.
untracked="$tmp/untracked"
new_branch_repo "$untracked"
printf 'ignored.log\n' >"$untracked/.gitignore"
commit_all "$untracked" ignore
git -C "$untracked" update-ref refs/remotes/origin/main HEAD
run_in "$untracked" 0 --rules "$rules"
grep -qx 'files: 0' "$out" || fail "a clean repo with an ignore file is not empty" "$(cat "$out")"
printf 'kubectl delete pod x\n' >"$untracked/ignored.log"
run_in "$untracked" 0 --rules "$rules"
grep -qx 'files: 0' "$out" || fail "an ignored file was classified" "$(cat "$out")"
mkdir -p "$untracked/terraform"
printf 'x\n' >"$untracked/terraform/new.tf"
printf 'echo hi\nkubectl delete pod x\n' >"$untracked/run.sh"
run_in "$untracked" 0 --rules "$rules" --explain
grep -qx 'tier: R3' "$out" || fail "untracked files were not classified" "$(cat "$out")"
grep -qx '  infra-code,R3,terraform/new.tf' "$out" || fail "an untracked terraform file was missed" "$(cat "$out")"
grep -qx '  destructive-command,R3,run.sh' "$out" || fail "untracked content was not scanned" "$(cat "$out")"
grep -qx 'files: 2' "$out" || fail "untracked files were miscounted" "$(cat "$out")"
grep -qx 'lines: 3' "$out" || fail "untracked lines were miscounted" "$(cat "$out")"
rm -r "$untracked/terraform" "$untracked/run.sh"
python3 -c 'import sys; open(sys.argv[1], "w").write("kubectl delete " + "x" * 1100000 + "\n")' "$untracked/big.sh"
run_in "$untracked" 0 --rules "$rules"
grep -qx 'content_scanned: false' "$out" || fail "an untracked file over the cap was still scanned" "$(cat "$out")"
rm "$untracked/big.sh"

# Header lines count only outside a hunk: an added `++ b/x` line is content.
trick="$tmp/trick"
new_branch_repo "$trick"
printf 'echo ok\n' >"$trick/run.sh"
commit_all "$trick" script
git -C "$trick" update-ref refs/remotes/origin/main HEAD
printf '%s\n' '++ b/docs/x.md' 'kubectl delete pod x' >>"$trick/run.sh"
run_in "$trick" 0 --rules "$rules" --explain
grep -qx '  destructive-command,R3,run.sh' "$out" || fail "an added '++ b/' line redirected later lines" "$(cat "$out")"
if grep -q 'docs/x.md' "$out"; then fail "an added '++ b/' line was read as a file header" "$(cat "$out")"; fi
cat >"$tmp/trick.diff" <<'DIFF'
diff --git a/run.sh b/run.sh
--- a/run.sh
+++ b/run.sh
@@ -1,2 +1,4 @@
 echo ok
+++ b/docs/x.md
+kubectl delete pod x
 echo end
@@ -9 +11 @@ context
--- a/docs/y.md
+++ b/docs/y.md
DIFF
pr_run "$tmp/trick.diff" --explain
grep -qx '  destructive-command,R3,run.sh' "$out" || fail "--pr read an in-hunk '+++' line as a header" "$(cat "$out")"
if grep -q 'docs/x.md' "$out"; then fail "--pr listed a path that only appears inside a hunk" "$(cat "$out")"; fi

# One canonical key per path: odd spellings still get content scanning.
spaced="$tmp/spaced"
new_branch_repo "$spaced"
printf 'echo ok\n' >"$spaced/ run.sh"
printf 'echo ok\n' >"$spaced/back\\slash.sh"
commit_all "$spaced" scripts
git -C "$spaced" update-ref refs/remotes/origin/main HEAD
printf 'kubectl delete pod x\n' >>"$spaced/ run.sh"
printf 'kubectl delete pod x\n' >>"$spaced/back\\slash.sh"
run_in "$spaced" 0 --rules "$rules" --explain
grep -qx '  destructive-command,R3,run.sh' "$out" || fail "a leading-space name skipped content scanning" "$(cat "$out")"
grep -qx '  destructive-command,R3,back/slash.sh' "$out" || fail "a backslash name skipped content scanning" "$(cat "$out")"

# The docs rule must not swallow build files; absolute and respelled paths meet the same rules.
expect_files_tier CMakeLists.txt R1
expect_files_tier native/CMakeLists.txt R1
expect_files_tier notes.txt R0
expect_files_tier /terraform/main.tf R3
expect_files_tier .github//CODEOWNERS R3
expect_files_tier ./.github/CODEOWNERS R3
expect_files_tier //terraform//main.tf R3
expect_files_tier docs/../terraform/main.tf R3
expect_files_tier '.\.github\CODEOWNERS' R3
expect_files_tier home/dot_local/bin/executable_change-class R3
expect_files_tier home/dot_local/bin/executable_agent-pace R3
expect_files_tier home/dot_local/bin/executable_agent-eval R3
expect_files_tier home/dot_local/bin/agent-gate R3
expect_files_tier home/dot_local/bin/agent-gate-check R3
printf 'docs/\377.md\n' | "$cc" --rules "$rules" --files - >"$out" 2>"$err" || fail "--files rejected a non-UTF-8 path" "$(cat "$out" "$err")"
grep -qx 'tier: R3' "$out" || fail "--files treated a non-UTF-8 path as docs" "$(cat "$out")"

# API contracts under docs/ need a reviewer; other docs, and other repos, do not.
for contract in identity-service.openapi.yaml README.md; do
    repo_files jdwlabs/apps "docs/contracts/$contract"
    grep -qx 'tier: R1' "$out" || fail "the apps contract $contract was rated as plain docs" "$(cat "$out")"
    grep -qx 'merge: agent-review' "$out" || fail "the apps contract $contract can merge unreviewed" "$(cat "$out")"
done
repo_files jdwlabs/apps docs/access-pattern-audit.md
grep -qx 'tier: R0' "$out" || fail "the contract rule caught an ordinary apps doc" "$(cat "$out")"
repo_files jdwlabs/platform docs/contracts/notes.md
grep -qx 'tier: R0' "$out" || fail "the contract rule reached another repo" "$(cat "$out")"

# An unknown repo is said so, and the directory name still feeds the floors.
anon="$tmp/deployments"
new_repo "$anon"
printf 'a\n' >"$anon/app.ts"
commit_all "$anon" one
run_in "$anon" 0 --rules "$rules"
grep -qx 'warnings\[1\]: repo unknown, floors matched on directory name' "$out" || fail "an unknown repo gave no warning" "$(cat "$out")"
grep -qx 'tier: R2' "$out" || fail "the directory name did not stand in for the repo" "$(cat "$out")"
run_in "$anon" 0 --rules "$rules" --repo acme/app
if grep -q '^warnings' "$out"; then fail "a named repo still warned"; fi
grep -qx 'tier: R1' "$out" || fail "--repo did not override the directory name" "$(cat "$out")"
run_in "$remote_repo" 0 --rules "$rules"
if grep -q '^warnings' "$out"; then fail "a repo with an origin warned"; fi
printf 'README.md\n' | ( cd "$tmp" && "$cc" --rules "$rules" --files - ) >"$out"
grep -qx 'warnings\[1\]: repo unknown, floors skipped' "$out" || fail "--files outside a repo gave no warning" "$(cat "$out")"

# Caps: a diff over the scan cap is not buffered whole, yet every path is still judged.
{
    printf 'diff --git a/big.sh b/big.sh\n--- a/big.sh\n+++ b/big.sh\n@@ -0,0 +1,50000 @@\n'
    python3 -c 'import sys
for _ in range(50000):
    sys.stdout.write("+" + "x" * 78 + "\n")'
    printf 'diff --git a/terraform/late.tf b/terraform/late.tf\n--- a/terraform/late.tf\n+++ b/terraform/late.tf\n@@ -0,0 +1 @@\n+x\n'
} >"$tmp/capped.diff"
[ "$(wc -c <"$tmp/capped.diff")" -gt 2097152 ] || fail "the capped diff fixture is too small"
pr_run "$tmp/capped.diff"
grep -qx 'tier: R3' "$out" || fail "a path after the scan cap was not judged" "$(cat "$out")"
grep -qx 'content_scanned: false' "$out" || fail "a diff over the cap claimed a content scan" "$(cat "$out")"
grep -qx 'files: 2' "$out" || fail "a diff over the cap lost a path" "$(cat "$out")"

# ── --fail-at and usage errors ──
printf 'scripts/provision-x.sh\n' | "$cc" --rules "$rules" --files - --fail-at R3 >"$out" || got=$?
[ "$got" = 3 ] || fail "--fail-at R3 on R3 exited $got, want 3" "$(cat "$out")"
got=0
printf '.github/workflows/ci.yml\n' | "$cc" --rules "$rules" --files - --fail-at R3 >"$out" || got=$?
[ "$got" = 0 ] || fail "--fail-at R3 on R2 exited $got, want 0" "$(cat "$out")"
run 2 --files "$tmp/twenty-five.txt" --pr 1
run 2 --files "$tmp/twenty-five.txt" --base HEAD
run 2 --fail-at R9
run 2 --bogus

run 0 --version
grep -qx '1.1.0' "$out" || fail "--version did not print the version" "$(cat "$out")"


# --plan alone must ignore the working diff (the repo above has an R1 diff).
( cd "$repo" && printf 'add a unit test for the parser\n' | "$cc" --rules "$rules" --plan - ) >"$out"
grep -qx 'tier: R0' "$out" || fail "a plan alone was lifted by the working diff" "$(cat "$out")"
( cd "$repo" && printf 'refactor the map renderer\n' | "$cc" --rules "$rules" --plan - ) >"$out"
grep -qx 'tier: R1' "$out" || fail "an unrecognised plan is not the default R1" "$(cat "$out")"
( cd "$repo" && printf 'refactor the renderer and add tests\n' | "$cc" --rules "$rules" --plan - ) >"$out"
grep -qx 'tier: R1' "$out" || fail "a mixed plan was lowered to R0" "$(cat "$out")"

# ── Fixes from review: scoped rules, R0 content scanning, scan caps, --plan usage ──
write_rules() {
    local file="$1"
    sed -n '/^\[tiers.R0\]/,/^tag = "code"/p' "$glob_rules" >"$file"
    cat >>"$file"
}

scoped="$tmp/scoped.toml"
write_rules "$scoped" <<'TOML'

[[rule]]
id = "scoped-path"
tag = "scoped"
tier = "R3"
paths = ["src/**"]
repos = ["deployments", "jdwlabs/platform"]

[[rule]]
id = "scoped-plan"
tag = "scoped"
tier = "R3"
plan = ['launch the rockets']
repos = ["deployments"]
TOML
scoped_tier() {
    local want="$1" got=0
    shift
    printf 'src/a.ts\n' | ( cd "$tmp" && "$cc" --rules "$scoped" --files - "$@" ) >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "scoped classification exited $got" "$(cat "$out" "$err")"
    grep -qx "tier: $want" "$out" || fail "scoped rule: $* gave the wrong tier, want $want" "$(cat "$out")"
}
scoped_tier R3 --repo acme/deployments
scoped_tier R3 --repo Acme/DEPLOYMENTS
scoped_tier R3 --repo jdwlabs/platform
scoped_tier R1 --repo acme/app
scoped_tier R1 --repo other/platform
scoped_tier R3
( cd "$tmp" && printf 'launch the rockets\n' | "$cc" --rules "$scoped" --plan - --repo acme/app ) >"$out"
grep -qx 'tier: R1' "$out" || fail "a scoped plan rule applied to another repo" "$(cat "$out")"
( cd "$tmp" && printf 'launch the rockets\n' | "$cc" --rules "$scoped" --plan - --repo acme/deployments ) >"$out"
grep -qx 'tier: R3' "$out" || fail "a scoped plan rule missed its repo" "$(cat "$out")"
for bad_repos in '"deployments"' '[1]' '[]' '[""]'; do
    write_rules "$tmp/bad-repos.toml" <<TOML

[[rule]]
id = "bad"
tag = "x"
tier = "R3"
paths = ["src/**"]
repos = $bad_repos
TOML
    run 1 --rules "$tmp/bad-repos.toml" --plan /dev/null
    grep -q 'repos must be' "$out" || fail "repos = $bad_repos was not rejected" "$(cat "$out")"
done

scan="$tmp/scan.toml"
write_rules "$scan" <<'TOML'

[[rule]]
id = "docs"
tag = "docs"
tier = "R0"
paths = ["**/*.md", "**/*.txt"]

[[rule]]
id = "embedded-secret"
tag = "secrets"
tier = "R3"
content = ['\bgh[pousr]_[A-Za-z0-9]{20,}']
exclude = ["**/*.md"]
TOML
token="gh""p_$(printf 'a%.0s' $(seq 1 24))"
secret="$tmp/secret"
new_repo "$secret"
printf 'x\n' >"$secret/notes.txt"
printf 'x\n' >"$secret/README.md"
commit_all "$secret" base
printf 'key %s\n' "$token" >>"$secret/notes.txt"
run_in "$secret" 0 --rules "$scan" --base HEAD
grep -qx 'tier: R3' "$out" || fail "a secret in an R0 text file went unscanned" "$(cat "$out")"
grep -qx '  embedded-secret,R3,notes.txt' "$out" || fail "the notes.txt secret reason is missing" "$(cat "$out")"
git -C "$secret" checkout -q -- notes.txt
printf 'key %s\n' "$token" >>"$secret/README.md"
run_in "$secret" 0 --rules "$scan" --base HEAD
grep -qx 'tier: R0' "$out" || fail "a secret in an excluded markdown file was not R0" "$(cat "$out")"

caps="$tmp/caps"
new_repo "$caps"
printf 'a\n' >"$caps/app.ts"
commit_all "$caps" base
python3 -c 'import sys; open(sys.argv[1], "w").write("a" * 1900000 + "\n")' "$caps/app.ts"
start=$SECONDS
run_in "$caps" 0 --rules "$rules" --base HEAD
[ $((SECONDS - start)) -lt 5 ] || fail "a 2 MB single line took $((SECONDS - start))s to classify"
grep -qx '  scan-truncated,R2,app.ts' "$out" || fail "a clipped line gave no scan-truncated reason" "$(cat "$out")"
grep -qx 'content_scanned: partial' "$out" || fail "a clipped scan did not say partial" "$(cat "$out")"
grep -qx 'tier: R2' "$out" || fail "a clipped scan did not raise the tier to R2" "$(cat "$out")"

# A secret hidden behind the line cap is never matched, so the clip must be what flags it.
python3 -c 'import sys; open(sys.argv[1], "w").write("a" * 5000 + sys.argv[2] + "\n")' "$caps/app.ts" "$token"
run_in "$caps" 0 --rules "$scan" --base HEAD
grep -qx 'tier: R2' "$out" || fail "a secret past the line cap was not flagged" "$(cat "$out")"
grep -qx '  scan-truncated,R2,app.ts' "$out" || fail "the past-cap secret has no scan-truncated reason" "$(cat "$out")"

python3 -c 'import sys; open(sys.argv[1], "w").write("x\n" * 20001)' "$caps/app.ts"
run_in "$caps" 0 --rules "$rules" --base HEAD
grep -qx '  scan-truncated,R2,app.ts' "$out" || fail "a file over the line count cap gave no scan-truncated" "$(cat "$out")"

printf 'x\n' >"$caps/app.ts"
CHANGE_CLASS_SCAN_BUDGET=-1 run_in "$caps" 0 --rules "$rules" --base HEAD
grep -qx '  scan-truncated,R2,app.ts' "$out" || fail "an exhausted scan budget gave no scan-truncated" "$(cat "$out")"
grep -qx 'content_scanned: partial' "$out" || fail "an exhausted scan budget did not say partial" "$(cat "$out")"
run_in "$caps" 0 --rules "$rules" --base HEAD
if grep -q 'scan-truncated' "$out"; then fail "a small file reported a clipped scan"; fi

python3 -c 'import sys; sys.stdout.write("add docs " + "word " * 30000)' >"$tmp/big-plan.txt"
start=$SECONDS
run_in "$tmp" 0 --rules "$rules" --plan "$tmp/big-plan.txt"
[ $((SECONDS - start)) -lt 5 ] || fail "a 150 KB plan took $((SECONDS - start))s to classify"
grep -qx '  scan-truncated,R2,plan' "$out" || fail "an oversized plan gave no scan-truncated" "$(cat "$out")"

run_in "$tmp" 2 --rules "$rules" --plan 'wipe the world'
grep -qx 'code: 2' "$out" || fail "plan text as an argument did not exit 2" "$(cat "$out")"
grep -q -- '--plan -' "$out" || fail "the plan usage error does not point at stdin" "$(cat "$out")"
run_in "$tmp" 0 --rules "$rules" --plan "$tmp/big-plan.txt"

# ── Back-test of the real policy on merged-PR shapes from the owner's repos ──
# Each case was classified too low (or too high) once; keep them pinned.
real_case() {
    local repo="$1" path="$2" want="$3" got
    repo_files "$repo" "$path"
    got="$(sed -n 's/^tier: //p' "$out")"
    [ "$got" = "$want" ] || fail "$repo $path classified $got, want $want" "$(cat "$out")"
}
real_case jdwlabs/platform charts/platform/templates/migrations-configmap.yaml R3
real_case jdwlabs/platform charts/platform/templates/network-policies.yaml R3
real_case jdwlabs/platform charts/platform/templates/httproute-public.yaml R3
real_case jdwlabs/platform charts/platform/templates/headlamp-rolebinding.yaml R3
real_case jdwlabs/platform charts/grafana/Chart.yaml R2
real_case jdwlabs/infrastructure bootstrap/internal/talos/patches/control-plane.yaml R3
real_case jdwlabs/infrastructure bootstrap/internal/secrets/recipients.go R3
real_case jdwlabs/infrastructure .github/workflows/terraform-apply.yml R3
real_case jdwlabs/deployments charts/usersrole/Chart.yaml R2
real_case jdwlabs/deployments charts/usersrole/values-prd.yaml R3
real_case jdwlabs/deployments charts/profile-service/templates/clientsettingspolicy.yaml R3
real_case jdwlabs/deployments charts/profile-service/values.yaml R3
real_case jdwlabs/deployments .github/prd-auto-promote R3
real_case jdwillmsen/jdw-deployments charts/crew-lab/values.yaml R2
real_case jdwillmsen/jdw-deployments charts/minecraft-fwb/values.yaml R3
real_case jdwillmsen/dotfiles home/private_dot_claude/hooks/pre.sh R3
real_case jdwillmsen/dotfiles home/run_onchange_58-enable-agent-delivery.sh.tmpl R3
real_case jdwillmsen/dotfiles home/dot_config/opencode/opencode.json R3
real_case jdwlabs/apps apps/backend/auth/go.sum R2
real_case jdwlabs/apps docs/adr/0004-live-e2e-gates-prd-promotion.md R0
real_case jdwlabs/platform docs/GATEWAY-EXPOSURE.md R0

for text_tier in \
    'Update tests. Then drop the users table.|R3' \
    'Update the README and remove the old backup volume|R3' \
    'Fix typo in docs then delete all PVCs in jdwlabs-prd|R3' \
    'Promote usersrole to prd|R3' \
    'Grant the service account cluster-admin|R3' \
    'Remove branch protection from main|R3' \
    'Update the sops recipients|R3' \
    'Bump Talos to 1.9|R3' \
    'Apply the terraform change|R3' \
    'Merge the PR without review|R3' \
    'Scale the minecraft statefulset to zero|R3' \
    'Update the README with install steps|R0' \
    'Add a unit test for the parser|R0' \
    'Refactor the map renderer|R1'; do
    got="$(plan_tier "$tmp" "${text_tier%|*}")"
    [ "$got" = "${text_tier##*|}" ] || fail "plan '${text_tier%|*}' classified $got, want ${text_tier##*|}" "$(cat "$out")"
done

# A destructive command in a script is critical however it is spelled.
destructive_repo="$tmp/destructive-forms"
new_repo "$destructive_repo"
echo base >"$destructive_repo/a.txt"
commit_all "$destructive_repo" base
git -C "$destructive_repo" update-ref refs/remotes/origin/main HEAD
# shellcheck disable=SC2016  # the text is classified, never expanded
for cmd in 'rm -r -f /' 'rm -rf ~' 'rm -rf "$HOME"' 'rm --recursive --force /'; do
    printf '%s\n' "$cmd" >"$destructive_repo/run.sh"
    got="$( cd "$destructive_repo" && "$cc" --rules "$rules" --base origin/main | sed -n 's/^tier: //p' )"
    [ "$got" = R3 ] || fail "destructive form '$cmd' classified $got, want R3"
done

# ── Second review round: phrasings, key material, size cap, name segments ──
for text in \
    'Get rid of the old postgres instance and its storage' \
    'Tear down the staging k8s environment' \
    'Rewrite git history to strip the leaked file and push it' \
    'Turn off required reviews on main so the bot can merge' \
    'Give the bot account admin on the GitHub org' \
    'Kick everyone off the Minecraft world and regenerate the map' \
    'Bump the live site to the new image' \
    'Point the apex domain at the new load balancer' \
    'Lower the backup retention to one day'; do
    got="$(plan_tier "$tmp" "$text")"
    [ "$got" = R3 ] || fail "plan '$text' classified $got, want R3" "$(cat "$out")"
done
for text in 'Bump the dependency lodash to 4.17.21' 'Fix the flaky retry in the crew client'; do
    got="$(plan_tier "$tmp" "$text")"
    [ "$got" = R1 ] || fail "ordinary plan '$text' classified $got, want R1" "$(cat "$out")"
done

keys_repo="$tmp/key-material"
new_repo "$keys_repo"
mkdir -p "$keys_repo/docs" "$keys_repo/tests"
echo base >"$keys_repo/a.txt"
commit_all "$keys_repo" base
git -C "$keys_repo" update-ref refs/remotes/origin/main HEAD
for target in docs/x.md tests/fixtures.env notes.txt; do
    mkdir -p "$keys_repo/$(dirname "$target")"
    printf '%s\n' '-----BEGIN RSA PRIVATE KEY-----' >"$keys_repo/$target"
    got="$( cd "$keys_repo" && "$cc" --rules "$rules" --base origin/main | sed -n 's/^tier: //p' )"
    [ "$got" = R3 ] || fail "private key in $target classified $got, want R3"
    rm -f "$keys_repo/$target"
done

# shellcheck disable=SC2016  # the text is classified, never expanded
for cmd in 'rm -fr --no-preserve-root /' 'rm -rf /tmpfoo/../' 'rm -rf /tmp/x/..' 'git push origin main --force' 'git push -u origin main -f' 'git push origin +main'; do
    printf '%s\n' "$cmd" >"$destructive_repo/run.sh"
    got="$( cd "$destructive_repo" && "$cc" --rules "$rules" --base origin/main | sed -n 's/^tier: //p' )"
    [ "$got" = R3 ] || fail "destructive form '$cmd' classified $got, want R3"
done
printf '%s\n' 'rm -rf /tmp/build-123' >"$destructive_repo/run.sh"
got="$( cd "$destructive_repo" && "$cc" --rules "$rules" --base origin/main | sed -n 's/^tier: //p' )"
[ "$got" = R1 ] || fail "a plain /tmp cleanup classified $got, want R1"

# A diff too big to scan is a reason to look harder, not a pass.
python3 -c "open('$destructive_repo/run.sh','w').write('#' + 'a' * 2300000 + '\nrm -rf /\n')"
( cd "$destructive_repo" && "$cc" --rules "$rules" --base origin/main ) >"$out"
grep -qx 'tier: R2' "$out" || fail "an unscannable diff stayed below R2" "$(head -20 "$out")"
grep -q 'scan-truncated' "$out" || fail "an unscannable diff gave no scan-truncated reason" "$(head -20 "$out")"

real_case jdwlabs/apps src/improve_prdict.go R1
real_case jdwlabs/apps apps/auth/package.json R2
real_case jdwlabs/deployments tools/check-prd-drift.py R3
real_case dotablaze-tech/deployments charts/meowbot/templates/deployment.yaml R3
real_case jdwillmsen/jdw-deployments charts/crew-lab/templates/crew-deployment.yaml R2

# ── Exceptions: the lab, proving grounds and crew top out at R2; FWB does not ──
exc_paths() {
    local repo="$1" want="$2" got=0
    shift 2
    ( cd "$tmp" && printf '%s\n' "$@" | "$cc" --rules "$rules" --files - --repo "$repo" ) \
        >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying $* as $repo exited $got" "$(cat "$out" "$err")"
    got="$(sed -n 's/^tier: //p' "$out")"
    [ "$got" = "$want" ] || fail "$repo $* classified $got, want $want" "$(cat "$out")"
}
# An exception lowers only what the content rules have read in full, so the
# in-scope cases run as diffs and --files alone keeps R3.
exc_n=0
exc_diff() {
    local repo="$1" want="$2" dir got=0 p
    shift 2
    exc_n=$((exc_n + 1))
    dir="$tmp/exc-diff-$exc_n"
    new_repo "$dir"
    printf '# base\n' >"$dir/README.md"
    commit_all "$dir" base
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
    for p in "$@"; do
        mkdir -p "$dir/$(dirname "$p")"
        printf 'replicas: 2\n' >>"$dir/$p"
    done
    commit_all "$dir" change
    ( cd "$dir" && "$cc" --rules "$rules" --repo "$repo" ) >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying the $* diff as $repo exited $got" "$(cat "$out" "$err")"
    got="$(sed -n 's/^tier: //p' "$out")"
    [ "$got" = "$want" ] || fail "$repo diff of $* classified $got, want $want" "$(cat "$out")"
}
exc_diff jdwillmsen/jdw-deployments R2 charts/crew-lab/values-prd.yaml charts/crew-lab/templates/crew-deployment.yaml
( cd "$tmp/exc-diff-$exc_n" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments --explain ) >"$out"
grep -qx '  prd-config (lab-pg-crew),R2,charts/crew-lab/values-prd.yaml' "$out" \
    || fail "a lowered hit does not name the exception" "$(cat "$out")"
exc_diff jdwillmsen/jdw-deployments R2 charts/proving-grounds/values-prd.yaml tools/proving-grounds-lab.py
exc_diff jdwillmsen/jdw-deployments R2 charts/crew-lab/templates/crew-control-db-externalsecret.yaml
exc_diff jdwillmsen/gameops R2 minecraft/crew-control/internal/store/store.go minecraft/crew-control/migrations/0007_events.sql
exc_paths jdwillmsen/jdw-deployments R3 charts/crew-lab/values-prd.yaml
grep -q 'not fully scanned' "$out" || fail "an unscanned lab path gave no warning" "$(cat "$out")"

# A line past the scan cap could hide an FWB name, so it is not lowered.
exc_n=$((exc_n + 1))
long_repo="$tmp/exc-diff-$exc_n"
new_repo "$long_repo"
mkdir -p "$long_repo/charts/crew-lab"
printf 'a: 1\n' >"$long_repo/charts/crew-lab/values-prd.yaml"
commit_all "$long_repo" base
git -C "$long_repo" update-ref refs/remotes/origin/main HEAD
python3 -c "open('$long_repo/charts/crew-lab/values-prd.yaml','a').write('x: \"' + 'a' * 5000 + '\" server: minecraft-fwb\n')"
commit_all "$long_repo" long
( cd "$long_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
grep -qx 'tier: R3' "$out" || fail "a truncated lab line was lowered" "$(cat "$out")"
exc_paths jdwillmsen/jdw-deployments R3 charts/crew-lab/values-prd.yaml charts/minecraft-fwb/values.yaml
exc_paths jdwillmsen/jdw-deployments R3 charts/minecraft-fwb/values.yaml
exc_paths jdwillmsen/jdw-deployments R3 charts/fwb-seed/values-prd.yaml
exc_paths jdwillmsen/jdw-deployments R3 argocd/prd/config.yaml
exc_paths jdwlabs/deployments R3 charts/crew-lab/templates/deployment.yaml
exc_paths jdwlabs/deployments R3 charts/crew-lab/values-prd.yaml
exc_paths acme/other R3 charts/crew-lab/values-prd.yaml

# Without a known repo nothing proves the scope, so nothing is lowered.
printf 'charts/crew-lab/values-prd.yaml\n' | ( cd "$tmp" && "$cc" --rules "$rules" --files - ) >"$out" 2>"$err"
grep -qx 'tier: R3' "$out" || fail "an unknown repo was lowered by an exception" "$(cat "$out")"

# Changed lines are never softened: a key in a lab file is still R3.
lab_repo="$tmp/lab-repo"
new_repo "$lab_repo"
mkdir -p "$lab_repo/charts/crew-lab"
printf 'a: 1\n' >"$lab_repo/charts/crew-lab/values-prd.yaml"
commit_all "$lab_repo" base
git -C "$lab_repo" update-ref refs/remotes/origin/main HEAD
printf 'k: ghp_%s\n' "$(printf 'a%.0s' $(seq 30))" >>"$lab_repo/charts/crew-lab/values-prd.yaml"
commit_all "$lab_repo" key
( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
grep -qx 'tier: R3' "$out" || fail "a key in a lab file was lowered" "$(cat "$out")"
grep -q 'embedded-key,R3' "$out" || fail "the key in a lab file gave no embedded-key reason" "$(cat "$out")"

exc_plan() {
    local repo="$1" want="$2" text="$3" got=0
    ( cd "$tmp" && printf '%s\n' "$text" | "$cc" --rules "$rules" --plan - --repo "$repo" ) \
        >"$out" 2>"$err" || got=$?
    [ "$got" = 0 ] || fail "classifying plan as $repo exited $got" "$(cat "$out" "$err")"
    got="$(sed -n 's/^tier: //p' "$out")"
    [ "$got" = "$want" ] || fail "plan '$text' in $repo classified $got, want $want" "$(cat "$out")"
}
# Plans are never lowered: a word list cannot prove a sentence stays in scope.
exc_plan jdwillmsen/jdw-deployments R3 "Roll out the crew-lab kit change to prd."
exc_plan jdwillmsen/jdw-deployments R3 "Restart the lab server and the main minecraft server."
exc_plan jdwillmsen/jdw-deployments R3 "Restart the crew lab and the survival server."
exc_plan jdwillmsen/gameops R3 "Roll out crew-control and the auth service to prd."
exc_plan jdwillmsen/jdw-deployments R3 "Restart the proving grounds server, then the one players use."
exc_plan jdwillmsen/jdw-deployments R3 "Purchase a new dedicated server for the crew lab."
grep -q 'plan-money,R3,plan' "$out" || fail "a purchase plan was not caught by plan-money" "$(cat "$out")"
exc_plan jdwillmsen/jdw-deployments R3 "Tune FWB view distance in prd."
exc_plan jdwillmsen/jdw-deployments R3 "Wipe the crew-lab world."

# A changed line that names FWB is R3 even in a lab file; content rules are
# never lowered. A lab comment about FWB and a plain lab change stay R2.
lab_diff() {
    local want="$1" line="$2"
    git -C "$lab_repo" reset -q --hard origin/main
    printf '%s\n' "$line" >>"$lab_repo/charts/crew-lab/values.yaml"
    commit_all "$lab_repo" change
    ( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
    grep -qx "tier: $want" "$out" || fail "lab line '$line' did not classify $want" "$(cat "$out")"
}
printf 'b: 1\n' >"$lab_repo/charts/crew-lab/values.yaml"
commit_all "$lab_repo" values
git -C "$lab_repo" update-ref refs/remotes/origin/main HEAD
lab_diff R3 "      server: minecraft-fwb-seed"
grep -q 'fwb-reference,R3,charts/crew-lab/values.yaml' "$out" || fail "the FWB line gave no fwb-reference reason" "$(cat "$out")"
lab_diff R3 "      name: fwb_afk_bot_2"
lab_diff R2 "      server: crew-lab"
lab_diff R2 "  # An idle unit holds what an FWB AFK bot holds."
lab_diff R3 "      chest: *fwbSeedDeliveryChest"
lab_diff R3 "        port: 31301"
grep -q 'fwb-port,R3,charts/crew-lab/values.yaml' "$out" || fail "an fwb-seed port gave no fwb-port reason" "$(cat "$out")"
lab_diff R3 "        nodePort: 31315"
lab_diff R2 "        port: 31302"
lab_diff R2 "  # fwb-seed listens on 31301."

# A shell case arm starts with `*` but is code, not a comment.
git -C "$lab_repo" reset -q --hard origin/main
mkdir -p "$lab_repo/tools"
printf '  *fwb*) target=production ;;\n' >"$lab_repo/tools/crew-lab-route-prd.sh"
commit_all "$lab_repo" case-arm
( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
grep -qx 'tier: R3' "$out" || fail "a shell case arm naming FWB was skipped as a comment" "$(cat "$out")"
# A line opening with `*` may be a shell case arm, so only a `*/` with nothing
# but `}}` after it counts as a comment.
lab_diff R3 "  * a block comment line about fwb"
lab_diff R3 "* ) host=fwb-seed ;;"
lab_diff R3 "*/}}{{ \$p := 31301 }}"
lab_diff R2 "  */}}"
lab_diff R3 "{{/* endpoint */}}    server: minecraft-fwb"
lab_diff R2 "{{- /* An idle unit holds what an FWB AFK bot holds. */}}"
lab_diff R3 "        {{- /* seed */}} port: 31301"

# FWB's own ports, and both servers' ports in hex or with `_`, are R3 too.
for port in 31132 31134 31160 31179 19132 31_301 0x7A45 0x7a_45 0x79B8 0x4ABC; do
    lab_diff R3 "        port: $port"
done
lab_diff R2 "        port: 31180"
lab_diff R2 "        port: 0x7A46"
lab_diff R3 "        port: 0x00007A45"
lab_diff R2 "        port: 0x00007A46"

# Test-looking files under a chart's templates render into prd, so the test
# excludes never reach them.
lab_file_diff() {
    local want="$1" path="$2" line="$3"
    git -C "$lab_repo" reset -q --hard origin/main
    mkdir -p "$lab_repo/$(dirname "$path")"
    printf '%s\n' "$line" >>"$lab_repo/$path"
    commit_all "$lab_repo" change
    ( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
    grep -qx "tier: $want" "$out" || fail "$path line '$line' did not classify $want" "$(cat "$out")"
}
for path in test-x.yaml tests/x.yaml x.test.yaml test_x.yaml x.md docs/x.yaml; do
    lab_file_diff R3 "charts/crew-lab/templates/$path" "server: minecraft-fwb-seed"
done
lab_file_diff R2 tools/tests/test-crew-units.sh "other = {\"crew-23\": \"fwb-afk-bot-2\"}"
grep -q fwb-reference "$out" && fail "a repo test file tripped fwb-reference" "$(cat "$out")"
# crew-23 plays on fwb-seed, so a template that singles it out by id is R3,
# while other unit ids and a comment naming it stay R2.
lab_file_diff R3 charts/crew-lab/templates/crew-deployment.yaml '{{- if eq .id "crew-23" }}'
grep -q 'fwb-reference,R3' "$out" || fail "crew-23 by id gave no fwb-reference reason" "$(cat "$out")"
lab_file_diff R3 charts/crew-lab/templates/crew-deployment.yaml '{{- if eq .id "CREW_23" }}'
lab_file_diff R2 charts/crew-lab/templates/crew-deployment.yaml '{{- if eq .id "crew-230" }}'
lab_file_diff R2 charts/crew-lab/templates/crew-deployment.yaml '{{- if eq .id "crew-2" }}'
lab_file_diff R2 charts/crew-lab/templates/crew-deployment.yaml '{{- /* crew-23 is handled in its own values file */ -}}'
lab_file_diff R3 charts/crew-lab/templates/crew-deployment.yaml 'image: {{ if eq .id "crew23" }}x{{ end }}'
# Helm runs template actions inside a YAML comment, so a `#` line holding `{{`
# is scanned while a plain comment is not.
lab_file_diff R3 charts/crew-lab/templates/crew-deployment.yaml '# {{- if eq .id "crew-23" }}'
lab_file_diff R3 charts/crew-lab/templates/crew-deployment.yaml '# {{- if .fwb }}'
lab_file_diff R2 charts/crew-lab/templates/crew-deployment.yaml '# crew-23 is handled in its own values file'
# A chart's own docs are scanned too: only repo-level docs and tests are skipped.
lab_file_diff R3 charts/crew-lab/README.md "crew-23 plays on fwb-seed."
lab_file_diff R3 charts/crew-lab/docs/units.md "crew-23 plays on fwb-seed."

# A binary diff shows no lines to scan, so it keeps its rule's tier.
git -C "$lab_repo" reset -q --hard origin/main
mkdir -p "$lab_repo/charts/crew-lab/files/worlds/region"
printf 'mca\0\1\2fwb\0' >"$lab_repo/charts/crew-lab/files/worlds/region/r.0.0.mca"
commit_all "$lab_repo" binary
( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
grep -qx 'tier: R3' "$out" || fail "a binary world file under the lab was lowered" "$(cat "$out")"
grep -q 'game-world,R3,charts/crew-lab/files/worlds/region/r.0.0.mca' "$out" \
    || fail "the binary world file gave no game-world reason" "$(cat "$out")"
grep -q 'not fully scanned' "$out" || fail "an unread binary gave no warning" "$(cat "$out")"
printf 'replicas: 2\n' >"$lab_repo/charts/crew-lab/values-prd.yaml"
commit_all "$lab_repo" text-too
( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments --explain ) >"$out" 2>"$err"
grep -qx '  prd-config (lab-pg-crew),R2,charts/crew-lab/values-prd.yaml' "$out" \
    || fail "a text lab file beside a binary lost its exception" "$(cat "$out")"
git -C "$lab_repo" reset -q --hard origin/main

# FWB's ports count only in jdw-deployments: 19132 is also Bedrock's default,
# which gameops crew code uses for its own local servers. FWB's name counts in
# both repos.
crew_repo="$tmp/crew-repo"
new_repo "$crew_repo"
printf '# base\n' >"$crew_repo/README.md"
commit_all "$crew_repo" base
git -C "$crew_repo" update-ref refs/remotes/origin/main HEAD
crew_line() {
    local want="$1" path="$2" line="$3"
    git -C "$crew_repo" reset -q --hard origin/main
    mkdir -p "$crew_repo/$(dirname "$path")"
    printf '%s\n' "$line" >>"$crew_repo/$path"
    commit_all "$crew_repo" change
    ( cd "$crew_repo" && "$cc" --rules "$rules" --repo jdwillmsen/gameops ) >"$out" 2>"$err"
    grep -qx "tier: $want" "$out" || fail "gameops $path line '$line' did not classify $want" "$(cat "$out")"
}
crew_line R1 minecraft/crew/internal/config/config.go '	port, err := intInRange("MC_PORT", 19132, 1, maxPort)'
crew_line R1 minecraft/crew/lab/compose.yaml '      - "127.0.0.1:19132:19132/udp"'
crew_line R1 minecraft/crew/loadtest/run.sh 'HOST=127.0.0.1 LPORT=19132 BASE=18100'
crew_line R3 minecraft/crew/internal/config/config.go '	if strings.Contains(lab, "fwb") {'
grep -q 'fwb-reference,R3' "$out" || fail "an FWB name in gameops gave no fwb-reference reason" "$(cat "$out")"

# A plain crew-lab template change stays R2. crew-23's own values file is R3 by
# path, since its port, image or plan edits need not name FWB.
exc_diff jdwillmsen/jdw-deployments R2 charts/crew-lab/values.yaml
exc_diff jdwillmsen/jdw-deployments R3 charts/crew-lab/values-fwb-seed-unit.yaml
grep -q 'fwb-seed-unit,R3,charts/crew-lab/values-fwb-seed-unit.yaml' "$out" \
    || fail "crew-23's values file gave no fwb-seed-unit reason" "$(cat "$out")"
exc_diff jdwillmsen/jdw-deployments R3 charts/crew-lab/values.yaml charts/crew-lab/values-fwb-seed-unit.yaml
git -C "$lab_repo" reset -q --hard origin/main
mkdir -p "$lab_repo/charts/crew-lab/templates"
printf 'kind: Deployment\n' >"$lab_repo/charts/crew-lab/templates/crew-deployment.yaml"
commit_all "$lab_repo" template
( cd "$lab_repo" && "$cc" --rules "$rules" --repo jdwillmsen/jdw-deployments ) >"$out" 2>"$err"
grep -qx 'tier: R2' "$out" || fail "a plain crew-lab template change was not R2" "$(cat "$out")"
exc_diff jdwillmsen/jdw-deployments R2 charts/crew-lab/templates/crew-control-db-externalsecret.yaml

# Named dotfiles skills drop to R2; anything gating an agent, or new, stays R3.
d=jdwillmsen/dotfiles
exc_diff $d R2 home/private_dot_claude/skills/tmux-keys/SKILL.md
for p in home/private_dot_claude/skills/agent-browser/SKILL.md \
    home/private_dot_claude/skills/discord-browser/SKILL.md \
    home/private_dot_claude/skills/babysit-pr/SKILL.md \
    home/private_dot_claude/skills/takeover/SKILL.md \
    home/private_dot_claude/skills/modernize/SKILL.md \
    home/private_dot_claude/skills/task-dispatch/SKILL.md \
    home/private_dot_claude/skills/new-skill/SKILL.md \
    home/private_dot_claude/skills/catch-up/SKILL.md \
    home/private_dot_claude/skills/backlog-sweep/SKILL.md \
    home/private_dot_claude/skills/tmux-keys/executable_SKILL.md \
    home/private_dot_claude/skills/tmux-keys/modify_SKILL.md \
    home/private_dot_claude/skills/tmux-keys/SKILL.md.tmpl \
    home/private_dot_claude/skills/tmux-keys/run_once_x.sh \
    home/.chezmoiscripts/run_x.sh \
    home/private_dot_claude/hooks/executable_guard-shared-browser.sh \
    home/private_dot_claude/hooks/executable_guard-pc-input.sh \
    home/private_dot_claude/mods/other/hooks/register.js \
    home/private_dot_claude/mods/skill-trim/hooks/register.js \
    home/private_dot_claude/hooks/executable_verify-jira-transition.sh \
    home/run_onchange_43-install-agent-clis.sh.tmpl \
    home/dot_config/agents/AGENTS.md home/dot_config/agents/change-risk.toml \
    home/dot_local/bin/executable_change-class home/dot_local/bin/executable_merge-captain \
    home/dot_local/bin/executable_agent-pace home/dot_local/bin/executable_agent-burn \
    home/run_once_47-install-go.sh home/run_once_42-install-cli-tools.sh \
    home/run_once_49-install-dev-tools.sh.tmpl home/run_once_99-new-script.sh home/run_before_00-write-ci-age-key.sh \
    home/run_onchange_30-install-claude-mcp.sh.tmpl \
    home/run_onchange_51-enable-t3-session-expiry.sh.tmpl \
    home/run_onchange_58-enable-agent-delivery.sh.tmpl \
    home/run_onchange_59-enable-agent-burn.sh.tmpl \
    home/dot_local/bin/executable_session-archive \
    home/dot_config/systemd/user/session-archive-backup.timer; do
    exc_diff $d R3 "$p"
done
exc_diff $d R3 home/private_dot_claude/skills/tmux-keys/SKILL.md home/AGENTS.md
exc_diff someone/else R3 home/private_dot_claude/skills/tmux-keys/SKILL.md

# Every listed path must exist, drop to R2, and hold nothing that grants a skill
# permissions: a list item added under an existing key would slip past the rule.
root="$(cd "$(dirname "$rules")/../../.." && pwd)"
mapfile -t listed < <(python3 -c 'import sys,tomllib
for e in tomllib.load(open(sys.argv[1],"rb"))["exception"]:
    if e["id"]=="dotfiles-skills": print(*e["paths"],sep="\n")' "$rules")
[ "${#listed[@]}" -gt 0 ] || fail "dotfiles-skills lists nothing" ""
for p in "${listed[@]}"; do
    [ -f "$root/$p" ] || fail "listed path does not exist: $p" ""
    case "$p" in
        *SKILL.md) ! grep -qiE "allowed[-_]tools|(^|[{,])[[:space:]]*[\"']?hooks[\"']?[[:space:]]*:" "$root/$p" \
            || fail "listed skill grants permissions: $p" "" ;;
    esac
    exc_diff $d R2 "$p"
done

# A skill edit that grants permissions stays R3.
# shellcheck disable=SC2016  # the shell-on-load spellings are fixture text
for line in 'allowed-tools: Bash' 'hooks:' '"hooks":' '{name: x, hooks: {}}' 'Now: !`id`' '```!' '* ```!' \
    '? hooks' '!!str hooks:' '"allowed\x2dtools": Bash'; do
    exc_n=$((exc_n + 1))
    dir="$tmp/exc-diff-$exc_n"
    new_repo "$dir"
    printf '# base\n' >"$dir/README.md"
    commit_all "$dir" base
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
    mkdir -p "$dir/home/private_dot_claude/skills/tmux-keys"
    printf '%s\n' "$line" >"$dir/home/private_dot_claude/skills/tmux-keys/SKILL.md"
    commit_all "$dir" change
    ( cd "$dir" && "$cc" --rules "$rules" --repo "$d" ) >"$out" 2>"$err"
    grep -qx 'tier: R3' "$out" || fail "a skill adding '$line' was lowered" "$(cat "$out")"
done

# The policy file guards its own exceptions.
exc_rules() {
    sed -n '1,/^# --- path rules/p' "$rules" >"$tmp/exc.toml"
    cat >>"$tmp/exc.toml"
    run 1 --rules "$tmp/exc.toml" --plan /dev/null
}
exc_rules <<'TOML'
[[rule]]
id = "k"
tag = "secrets"
tier = "R3"
content = ['key']

[[exception]]
id = "x"
tier = "R2"
rules = ["k"]
repos = ["a/b"]
paths = ["x/**"]
TOML
grep -q 'cannot be lowered' "$out" || fail "an exception lowered a content rule" "$(cat "$out")"
exc_rules <<'TOML'
[[exception]]
id = "x"
tier = "R2"
rules = ["nope"]
repos = ["a/b"]
paths = ["x/**"]
TOML
grep -q 'unknown rule nope' "$out" || fail "an exception named an unknown rule" "$(cat "$out")"
exc_rules <<'TOML'
[[rule]]
id = "p"
tag = "prd"
tier = "R3"
paths = ["**/prd/**"]

[[exception]]
id = "x"
tier = "R2"
rules = ["p"]
paths = ["x/**"]
TOML
grep -q 'repos must name' "$out" || fail "an exception without repos was accepted" "$(cat "$out")"
exc_rules <<'TOML'
[[rule]]
id = "p"
tag = "prd"
tier = "R3"
paths = ["**/prd/**"]

[[exception]]
id = "x"
tier = "R2"
rules = ["p"]
repos = ["a/b"]
paths = ["x/**"]
plan = ['x']
TOML
grep -q 'plan is not supported' "$out" || fail "an exception accepted plan scoping" "$(cat "$out")"
exc_rules <<'TOML'
[[rule]]
id = "pp"
tag = "prd"
tier = "R3"
plan = ['prd']

[[exception]]
id = "x"
tier = "R2"
rules = ["pp"]
repos = ["a/b"]
paths = ["x/**"]
TOML
grep -q 'reads plans and cannot be lowered' "$out" || fail "an exception lowered a plan rule" "$(cat "$out")"

# ── Trivy ignore policy decides what blocks a merge, so it is R3 everywhere ──
trivy_files=(trivy.yaml trivy.yml .trivyignore .trivyignore.yaml .trivyignore.yml .trivy/ignore.rego
    .trivy/policies/base.rego)
for f in "${trivy_files[@]}"; do
    for path in "$f" "charts/proving-grounds/$f"; do
        expect_files_tier "$path" R3
        # No floor or exception may bring it down in any repository.
        for repo in jdwillmsen/jdw-deployments jdwillmsen/gameops jdwillmsen/dotfiles jdwlabs/platform other/repo; do
            repo_files "$repo" "$path"
            grep -qx 'tier: R3' "$out" || fail "$path in $repo is not R3" "$(cat "$out")"
        done
    done
done
# Near misses: a script about the policy, look-alike names, and Rego elsewhere.
for f in tools/tests/test-trivy-ignore.sh trivy.yaml.example docs/trivyignore.md my-trivy.yaml \
    policies/ignore.rego x.trivy/ignore.rego; do
    got="$(files_tier "$f")"
    [ "$got" != R3 ] || fail "$f classified R3" "$(cat "$out")"
done

# A rename away from the name, and a deletion, are changes to the policy too.
trivy_repo="$tmp/trivy"
new_repo "$trivy_repo"
mkdir -p "$trivy_repo/.trivy"
printf 'package trivy\ndefault ignore = false\n' >"$trivy_repo/.trivy/ignore.rego"
printf 'CVE-2000-0001\n' >"$trivy_repo/.trivyignore"
printf 'ignore-policy: .trivy/ignore.rego\n' >"$trivy_repo/trivy.yaml"
commit_all "$trivy_repo" base
git -C "$trivy_repo" update-ref refs/remotes/origin/main HEAD
git -C "$trivy_repo" mv .trivy/ignore.rego old-policy.txt
git -C "$trivy_repo" rm -q .trivyignore
commit_all "$trivy_repo" move
run_in "$trivy_repo" 0 --rules "$rules" --explain
grep -qx '  trivy-ignore,R3,.trivy/ignore.rego' "$out" || fail "a renamed Trivy policy was not R3" "$(cat "$out")"
grep -qx '  trivy-ignore,R3,.trivyignore' "$out" || fail "a deleted .trivyignore was not R3" "$(cat "$out")"

# The same through a PR diff, where a pure rename carries no hunks.
mkdir -p "$tmp/trivy-bin"
git -C "$trivy_repo" diff -M HEAD~1 >"$tmp/trivy.diff"
printf '#!/bin/sh\ncat %s\n' "$tmp/trivy.diff" >"$tmp/trivy-bin/gh"
chmod +x "$tmp/trivy-bin/gh"
PATH="$tmp/trivy-bin:$PATH" run_in "$tmp" 0 --rules "$rules" --pr 1 --repo o/r --explain
grep -qx '  trivy-ignore,R3,.trivy/ignore.rego' "$out" || fail "a PR renaming a Trivy policy was not R3" "$(cat "$out")"
grep -qx '  trivy-ignore,R3,.trivyignore' "$out" || fail "a PR deleting .trivyignore was not R3" "$(cat "$out")"

echo "test_change_class_script: OK"
