# shellcheck shell=bash
# shellcheck disable=SC2015,SC2016,SC2034  # `A && B || fail` exits; fixtures are unexpanded; the parts read these
# Harness for the test_merge_captain_*_script.sh files (sourced, not executed).
# merge-captain acts on GitHub, so every dependency is a stub: gh, change-class,
# agent-pace, agent-eval, claude and opencode all live under a temp dir and log
# what they were asked. Nothing here touches the network or a real repository.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_merge-captain"
shipped_cfg="$here/home/dot_config/agents/merge-captain.toml"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

# Credential-shaped fixtures are joined at runtime so no secret scanner matches this file.
GP="gh""p_"
SK="s""k-"

[ -x "$tool" ] || fail "merge-captain missing or not executable"
python3 -I -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" "$tool" || fail "merge-captain does not parse"
head -1 "$tool" | grep -qx '#!/usr/bin/python3 -IE' || fail "merge-captain needs the isolated system python3 shebang"
[ -x /usr/bin/python3 ] || fail "the shebang's interpreter is missing"

tmp="$(mktemp -d)"
# One exit trap for every file, so none can replace the check that finish ran. A file that starts the stub API or
# makes a directory outside $tmp names it in API_PID or SHM.
FINISHED=""
API_PID=""
SHM=""
on_exit() {
    local rc=$?
    if [ -n "$API_PID" ]; then kill "$API_PID" 2>/dev/null || true; fi
    if [ -n "$SHM" ]; then rm -rf "$SHM"; fi
    chmod -R u+w "$tmp" 2>/dev/null || true
    rm -rf "$tmp"
    if [ "$rc" = 0 ] && [ -z "$FINISHED" ]; then
        echo "FAIL: ${0##*/} ended without calling finish"
        exit 1
    fi
}
trap on_exit EXIT
bin="$tmp/bin"
S="$tmp/stub"
STATE="$tmp/state"
CFG="$tmp/merge-captain.toml"
out="$tmp/out"
err="$tmp/err"
TOKDIR="$tmp/tokens"
NOW="2026-10-23T20:00:00Z"
mkdir -p "$bin" "$tmp/home" "$tmp/scratch" "$tmp/runtime" "$S"
export STUB_DIR="$S"

# ── Stubs ──
cat >"$bin/gh" <<'PY'
#!/usr/bin/env python3
import hashlib, json, os, sys, time
S = os.environ["STUB_DIR"]
SELF = "captain-bot"
args = sys.argv[1:]
stdin = sys.stdin.read() if "--body-file" in args or "--input" in args else ""
BEARER = "Authorization: Bearer "
# A JWT on the command line is logged as its hash, like a token in the environment.
shown = [BEARER + hashlib.sha256(a[len(BEARER):].encode()).hexdigest() if a.startswith(BEARER) else a for a in args]
with open(f"{S}/gh.log", "a") as f:
    f.write(" ".join(shown) + "\n")
with open(f"{S}/gh.calls", "a") as f:
    # A hash, so no stub file ever holds a token and a grep for the real one over the temp dir stays meaningful.
    sha = hashlib.sha256(os.environ["GH_TOKEN"].encode()).hexdigest() if "GH_TOKEN" in os.environ else None
    f.write(json.dumps({"argv": shown, "stdin": stdin, "token": "GH_TOKEN" in os.environ, "gh_token_sha": sha,
                        "path": os.environ.get("PATH")}) + "\n")


def rd(name, default=None):
    p = f"{S}/{name}"
    return open(p).read() if os.path.exists(p) else default


def jload(name, default):
    t = rd(name)
    return json.loads(t) if t else default


def flag(name):
    return args[args.index(name) + 1] if name in args else None


def say(o):
    print(json.dumps(o))
    sys.exit(0)


def fail(msg, rc=1):
    print(msg, file=sys.stderr)
    sys.exit(rc)


def save_pr(n, pr):
    with open(f"{S}/pr_{n}.json", "w") as f:
        json.dump(pr, f)


def app_reviews(n):
    """The App's reviews that reached GitHub for this pull request, as its API lists them."""
    posted = [json.loads(line) for line in open(f"{S}/reviews_posted.jsonl")] if os.path.exists(f"{S}/reviews_posted.jsonl") else []
    gone = {json.loads(line)["review"] for line in open(f"{S}/dismissed.jsonl")} if os.path.exists(f"{S}/dismissed.jsonl") else set()
    return [{"id": r["id"], "user": {"login": "merge-captain-approver[bot]"}, "commit_id": r["fields"]["commit_id"],
             "state": "DISMISSED" if str(r["id"]) in gone else "APPROVED"} for r in posted if r["pr"] == n and r["landed"]]


if rd("gh_down") is not None:
    fail("gh: dial tcp: lookup api.github.com: no such host")
head2 = args[:2]


# The lease branch: commits are kept by sha, and a branch moves only as a fast-forward without force. A ref outside
# refs/heads gets no such check from GitHub, so the stub answers for the branch paths alone.
def lease_commit(message, tree, parents):
    commits = jload("lease_commits.json", {})
    sha = f"{0xfeed000 + len(commits):040x}"
    commits[sha] = {"message": message, "tree": tree, "parents": parents}
    with open(f"{S}/lease_commits.json", "w") as f:
        json.dump(commits, f)
    return sha


def move_lease(sha):
    with open(f"{S}/lease_ref", "w") as f:
        f.write(sha)


leased = args[:1] == ["api"] and any(a.startswith("repos/acme/lease/") or "merge-captain/lease" in a or
                                     a.endswith(("/git/commits", "/git/refs", "/commits/HEAD")) for a in args)
if leased:
    method = args[2] if args[1] == "-X" else "GET"
    path = args[3] if args[1] == "-X" else args[1]
    body = json.loads(stdin) if stdin else {}
    if rd("lease_down") is not None:
        fail("gh: Server Error (HTTP 500)")
    if method == "GET" and path.endswith("/git/ref/heads/merge-captain/lease"):
        if rd("lease_ref") is None:
            fail("gh: Not Found (HTTP 404)")
        say({"object": {"sha": rd("lease_ref")}})
    if method == "GET" and path.endswith("/commits/HEAD"):
        say({"commit": {"tree": {"sha": "7" * 40}}})
    if method == "GET" and "/git/commits/" in path:
        c = jload("lease_commits.json", {})[path.rsplit("/", 1)[1]]
        say({"message": c["message"], "tree": {"sha": c["tree"]}})
    if method == "POST" and path.endswith("/git/commits"):
        say({"sha": lease_commit(body["message"], body["tree"], body["parents"])})
    if (method == "POST" and path.endswith("/git/refs")) or (
            method == "PATCH" and path.endswith("/git/refs/heads/merge-captain/lease")):
        # lease_steal: another host writes just before this update lands.
        if rd("lease_steal") is not None:
            os.remove(f"{S}/lease_steal")
            other = json.dumps({"holder": "devbox2", "expires": "2026-10-23T20:45:00Z", "pinned": False})
            move_lease(lease_commit(other, "7" * 40, [rd("lease_ref")] if rd("lease_ref") else []))
        if method == "POST":
            if body["ref"] != "refs/heads/merge-captain/lease" or rd("lease_ref") is not None:
                fail("gh: Reference already exists (HTTP 422)")
        else:
            if body["force"] is not False:
                fail("stub gh: a forced lease update")
            if jload("lease_commits.json", {})[body["sha"]]["parents"] != [rd("lease_ref")]:
                fail("gh: Update is not a fast forward (HTTP 422)")
        move_lease(body["sha"])
        say({})
    fail("stub gh: unhandled lease call: " + " ".join(args))
if args[:3] == ["api", "-X", "POST"] and "/pulls/" in args[3] and args[3].endswith("/reviews"):
    n = args[3].split("/")[4]
    if os.environ.get("GH_TOKEN") != rd("realtokens/inst_token"):
        fail("HTTP 401: Bad credentials")
    fields = dict(a.split("=", 1) for a in args[4:] if "=" in a)
    if rd("review_wrong_commit") is not None:
        fields["commit_id"] = "f" * 40
    ledger = [json.loads(line)["status"] if "status" in json.loads(line) else None
              for line in open(os.environ["MERGE_CAPTAIN_STATE"] + "/approvals.jsonl")] if os.path.exists(
        os.environ["MERGE_CAPTAIN_STATE"] + "/approvals.jsonl") else []
    k = len(open(f"{S}/reviews_posted.jsonl").readlines()) + 1 if os.path.exists(f"{S}/reviews_posted.jsonl") else 1
    with open(f"{S}/reviews_posted.jsonl", "a") as f:
        f.write(json.dumps({"pr": n, "fields": fields, "id": k, "ledger_at_post": ledger,
                            "landed": rd("review_drop") is None and rd("review_fail") is None,
                            "token_sha": hashlib.sha256(os.environ["GH_TOKEN"].encode()).hexdigest()}) + "\n")
    if rd("review_fail") is not None:
        fail("HTTP 422: Unprocessable: refused for " + os.environ["GH_TOKEN"])
    pr = jload(f"pr_{n}.json", {})
    if rd("review_drop") is None and rd("review_noeffect") is None and fields["commit_id"] == pr.get("headRefOid"):
        pr.update(reviewDecision="APPROVED", mergeStateStatus="CLEAN")
        save_pr(n, pr)
    if rd("pause_after_review") is not None:
        open(os.path.join(os.environ["MERGE_CAPTAIN_STATE"], "PAUSED"), "w").write("stub\n")
    if rd("review_garbage") is not None or rd("review_drop") is not None:
        print("not json")
        sys.exit(0)
    say({"id": k, "state": "APPROVED", "commit_id": fields["commit_id"]})
if args[:3] == ["api", "-X", "PUT"] and args[3].endswith("/dismissals"):
    n = args[3].split("/")[4]
    if os.environ.get("GH_TOKEN") != rd("realtokens/inst_token"):
        fail("HTTP 401: Bad credentials")
    with open(f"{S}/dismissed.jsonl", "a") as f:
        f.write(json.dumps({"pr": n, "review": args[3].split("/")[6]}) + "\n")
    if rd("dismiss_fail") is not None:
        fail("HTTP 403")
    pr = jload(f"pr_{n}.json", {})
    pr.update(reviewDecision="REVIEW_REQUIRED", mergeStateStatus="BLOCKED")
    save_pr(n, pr)
    say({"id": int(args[3].split("/")[6]), "state": "DISMISSED"})
if head2 == ["pr", "list"]:
    repo = flag("--repo")
    if rd("list_fail_" + repo.replace("/", "_")) is not None:
        fail("HTTP 502: Bad Gateway")
    say([jload(f"pr_{n}.json", {}) for n in jload("list_" + repo.replace("/", "_") + ".json", [])])
if head2 == ["pr", "view"]:
    n = args[2]
    pr = jload(f"pr_{n}.json", None)
    if pr is None:
        fail("Could not resolve to a PullRequest")
    if flag("--json").startswith("headRefOid,state"):
        if rd("sleep_after_review") is not None and os.path.exists(f"{S}/reviews_posted.jsonl"):
            time.sleep(15)
        # unlabel_at_N: from the k-th head read on, the chat approval label is gone, as if a person removed it.
        k = rd(f"unlabel_at_{n}")
        if k:
            reads = int(rd(f"head_reads_{n}", "0")) + 1
            open(f"{S}/head_reads_{n}", "w").write(str(reads))
            if reads >= int(k):
                pr = dict(pr, labels=[x for x in pr.get("labels", []) if x.get("name") != "approved/owner-chat"])
        # raise_after_review_N: someone adds risk/R3 while the review runs.
        if rd(f"raise_after_review_{n}") and os.path.exists(f"{S}/claude.calls"):
            pr = dict(pr, labels=[*pr.get("labels", []), {"name": "risk/R3"}])
        seq = rd(f"head_seq_{n}")
        if seq:
            lines = seq.split()
            pr = dict(pr, headRefOid=lines[0])
            with open(f"{S}/head_seq_{n}", "w") as f:
                f.write("\n".join(lines[1:]) if len(lines) > 1 else "")
            if len(lines) == 1:
                pr = dict(pr, headRefOid=lines[0])
    say(pr)
if head2 == ["pr", "diff"]:
    n = args[2]
    if rd("pause_on_diff") is not None:
        open(os.path.join(os.environ["MERGE_CAPTAIN_STATE"], "PAUSED"), "w").write("stub\n")
    sys.stdout.write(rd(f"diff_{n}.txt", "diff --git a/x b/x\n+x\n"))
    sys.exit(0)
if head2 == ["pr", "checks"]:
    t = rd("required.json")
    if t is None:
        fail("no required checks reported on the 'main' branch")
    print(t)
    sys.exit(0)
if head2 == ["pr", "comment"]:
    n = args[2]
    if rd("comment_fail") is not None:
        fail("HTTP 403")
    pr = jload(f"pr_{n}.json", {})
    pr.setdefault("comments", []).append({"author": {"login": SELF}, "body": stdin, "createdAt": "2026-10-23T19:59:00Z"})
    save_pr(n, pr)
    with open(f"{S}/posted_{n}.txt", "a") as f:
        f.write(stdin + "\n=====\n")
    sys.exit(0)
if head2 == ["pr", "edit"]:
    n = args[2]
    pr = jload(f"pr_{n}.json", {})
    names = [x["name"] for x in pr.get("labels", [])]
    for i, a in enumerate(args):
        if a == "--add-label" and args[i + 1] not in names:
            names.append(args[i + 1])
        if a == "--remove-label" and args[i + 1] in names:
            names.remove(args[i + 1])
    pr["labels"] = [{"name": x} for x in names]
    save_pr(n, pr)
    sys.exit(0)
if head2 == ["pr", "merge"]:
    n = args[2]
    msg = rd("merge_fail")
    if msg:
        fail(msg)
    pr = jload(f"pr_{n}.json", {})
    counted = rd("merge_counts_reviews") is not None and any(
        r["commit_id"] == pr.get("headRefOid") and r["state"] == "APPROVED" for r in app_reviews(n))
    if pr.get("reviewDecision") == "REVIEW_REQUIRED" and not counted:
        fail("Pull request is not mergeable: the base branch policy prohibits the merge.")
    pr["state"] = "MERGED"
    # Rebase merge writes new commits, so the landed head is never the pull request's own head.
    pr["mergeCommit"] = {"oid": (rd(f"landed_{n}") or f"{0xA000 + int(n):040x}").strip()}
    pr["mergedAt"] = os.environ.get("MERGE_CAPTAIN_NOW")
    save_pr(n, pr)
    if rd("merge_then_fail") is not None:
        fail("error connecting to api.github.com")
    sys.exit(0)
if head2 == ["label", "list"]:
    say(jload("labels.json", []))
if head2 == ["label", "create"]:
    labels = jload("labels.json", [])
    labels.append({"name": args[2]})
    with open(f"{S}/labels.json", "w") as f:
        json.dump(labels, f)
    sys.exit(0)
if head2 == ["repo", "view"]:
    if args[-1] == "visibility":
        v = open(f"{S}/visibility").read().strip() if os.path.exists(f"{S}/visibility") else "PUBLIC"
        if v == "fail":
            sys.exit(1)
        say({} if v == "missing" else {"visibility": v})
    say({"defaultBranchRef": {"name": "main"}})
if args[:2] == ["api", "rate_limit"]:
    # rate_limit.json is {"core": n, "graphql": n} for every token; rate_limit_<sha256 of a token>.json overrides it
    # for the one owner whose token that is.
    tok = hashlib.sha256(os.environ.get("GH_TOKEN", "").encode()).hexdigest()
    if rd("rate_limit_bad") is not None:
        print("not json")
        sys.exit(0)
    if rd("rate_limit_raw") is not None:
        sys.stdout.write(rd("rate_limit_raw"))
        sys.exit(0)
    left = jload(f"rate_limit_{tok}.json", jload("rate_limit.json", {"core": 4000, "graphql": 4000}))
    say({"resources": {"core": {"limit": 5000, "remaining": left["core"]},
                       "graphql": {"limit": 5000, "remaining": left["graphql"]}}})
if args[:2] == ["api", "user"]:
    say({"login": SELF})
if args[:3] == ["api", "-i", "user"]:
    if rd("whoami_fail") is not None:
        fail("gh: HTTP 401: Bad credentials for " + os.environ.get("GH_TOKEN", ""))
    exp = rd("whoami_expiry")
    head = "HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n"
    if exp:
        head += "Github-Authentication-Token-Expiration: " + exp.strip() + "\r\n"
    sys.stdout.write(head + "\r\n" + json.dumps({"login": (rd("whoami_login") or "jdwillmsen").strip()}) + "\n")
    sys.exit(0)
if args[:2] == ["api", "graphql"]:
    n = [a for a in args if a.startswith("n=")][0][2:]
    if "reviewRequests" in [a for a in args if a.startswith("query=")][0]:
        if rd(f"coreq_bad_{n}") is not None:
            print("not json")
            sys.exit(0)
        say({"data": {"repository": {"pullRequest": {"reviewRequests": {
            "nodes": [{"asCodeOwner": rd(f"coreq_{n}") is not None}], "pageInfo": {"hasNextPage": False}}}}}})
    if rd(f"threads_bad_{n}") is not None:
        print("not json")
        sys.exit(0)
    k = int(rd(f"threads_{n}", "0"))
    nodes = [{"isResolved": False}] * k + [{"isResolved": True}]
    say({"data": {"repository": {"pullRequest": {"reviewThreads": {"nodes": nodes, "pageInfo": {"hasNextPage": False}}}}}})
if args[0] == "api" and "/pulls/" in args[1] and "/reviews?" in args[1]:
    if rd("reviews_list_fail") is not None:
        fail("gh: Server Error (HTTP 500)")
    say(app_reviews(args[1].split("/pulls/")[1].split("/")[0]))
if args[0] == "api" and "/pulls/" in args[1] and "/files?" in args[1]:
    n = args[1].split("/pulls/")[1].split("/")[0]
    if rd("pause_on_files") is not None:
        open(os.path.join(os.environ["MERGE_CAPTAIN_STATE"], "PAUSED"), "w").write("stub\n")
    if rd("files_fail") is not None:
        fail("gh: Server Error (HTTP 500)")
    say(jload(f"files_{n}.json", [{"filename": "src/x.py"}]))
if args[0] == "api" and "/rules/branches/" in args[1]:
    if rd("rules_fail") is not None:
        fail("gh: Server Error (HTTP 500)")
    if rd("rules_none") is not None:
        say([{"type": "required_status_checks", "parameters": {}}])
    say([{"type": "pull_request", "parameters": {"dismiss_stale_reviews_on_push": rd("no_stale") is None}}])
if args[0] == "api" and "/contents" in args[1]:
    import base64
    where = args[1].split("/contents", 1)[1].split("?")[0].strip("/")
    if rd("codeowners_err") is not None or (rd("listing_fail") is not None and where):
        fail("gh: Server Error (HTTP 500)")
    text = rd("codeowners.txt")
    at = (rd("codeowners_at") or ".github/CODEOWNERS").strip()
    folder, _, name = at.rpartition("/")
    if text is None:
        text, folder, name = None, None, None
    if where == "":
        top = [{"name": folder.split("/")[0], "type": "dir"}] if folder else ([{"name": name, "type": "file"}] if name else [])
        say(top)
    if text is not None and where == folder:
        say([{"name": name, "type": rd("codeowners_type") or "file"}])
    if text is not None and where == at:
        if rd("codeowners_404") is not None:
            fail("gh: Not Found (HTTP 404)")
        say({"type": "file", "encoding": rd("codeowners_encoding") or "base64",
             "content": base64.encodebytes(text.encode("utf-8", "surrogateescape")).decode()})
    fail("gh: Not Found (HTTP 404)")
if args[0] == "api" and "code-scanning" in args[1]:
    n = args[1].split("refs/pull/")[1].split("/")[0]
    v = rd(f"alerts_{n}")
    if v is None:
        fail("gh: Not Found (HTTP 404)")
    if v.strip() == "500":
        fail("gh: Server Error (HTTP 500)")
    if v.strip() == "403":
        fail("gh: Advanced Security must be enabled for this repository to use code scanning. (HTTP 403)")
    say([{"number": i} for i in range(int(v))])
if args[0] == "api" and "/compare/" in args[-1]:
    # The landed range's diff; by default the pull request's own.
    if rd("compare_fail") is not None:
        fail("gh: Server Error (HTTP 500)")
    sys.stdout.write(rd("compare.txt", rd("diff_1.txt", "diff --git a/x b/x\n+x\n")))
    sys.exit(0)
if args[0] == "api" and "/commits?" in args[-1]:
    import urllib.parse
    q = dict(urllib.parse.parse_qsl(args[-1].split("?", 1)[1]))
    chain = jload("main.json", [])
    if q["sha"] not in chain:
        fail("gh: Not Found (HTTP 404)")
    i = chain.index(q["sha"])
    say([{"sha": c, "parents": [{"sha": chain[j + 1]}] if j + 1 < len(chain) else []}
         for j, c in enumerate(chain) if i <= j < i + int(q["per_page"])])
if args[0] == "api" and "/actions/" in args[-1]:
    import urllib.parse
    path, _, query = args[-1].partition("?")
    q = dict(urllib.parse.parse_qsl(query))
    parts = path.split("/")
    repo = parts[1] + "/" + parts[2]
    if rd("runs_fail") is not None:
        fail("gh: Server Error (HTTP 500)")
    runs = [r for r in jload("runs.json", []) if r["repo"] == repo]
    if parts[4] == "runs" and len(parts) == 7 and parts[6] == "jobs":
        say({"jobs": jload(f"jobs_{parts[5]}.json", [])})
    if parts[4] == "runs" and len(parts) == 8 and parts[6] == "attempts":
        a = jload(f"attempt_{parts[5]}_{parts[7]}.json", None)
        if a is None:
            fail("gh: Not Found (HTTP 404)")
        say(a)
    if parts[4] == "workflows":
        runs = [r for r in runs if str(r["workflow_id"]) == parts[5]]
    # loose_filters: answer as if the API ignored the event filter, so the captain's own check is what is tested.
    keys = ("head_sha",) if rd("loose_filters") is not None else ("head_sha", "event")
    sel = [r for r in runs if all(str(r.get(k)) == v for k, v in q.items() if k in keys)
           and ("branch" not in q or r["head_branch"] == q["branch"])]
    say({"total_count": len(sel), "workflow_runs": sorted(sel, key=lambda r: r["created_at"], reverse=True)})
fail("stub gh: unhandled: " + " ".join(args))
PY
cat >"$bin/change-class" <<'PY'
#!/usr/bin/env python3
import hashlib, os, sys
S = os.environ["STUB_DIR"]
args = sys.argv[1:]
open(f"{S}/envs.log", "a").write(os.path.basename(sys.argv[0]) + " " + " ".join(
    hashlib.sha256(v.encode()).hexdigest() for v in os.environ.values()) + "\n")
with open(f"{S}/class.log", "a") as f:
    f.write(" ".join(args) + "\n")
n = args[args.index("--pr") + 1]
p = f"{S}/class_{n}.txt"
if not os.path.exists(p):
    print("error: classifier broke\ncode: 1")
    sys.exit(1)
sys.stdout.write(open(p).read())
PY
cat >"$bin/agent-pace" <<'PY'
#!/usr/bin/env python3
import hashlib, json, os, sys
S = os.environ["STUB_DIR"]
open(f"{S}/envs.log", "a").write(os.path.basename(sys.argv[0]) + " " + " ".join(
    hashlib.sha256(v.encode()).hexdigest() for v in os.environ.values()) + "\n")
with open(f"{S}/pace.log", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
k = int(open(f"{S}/pace.n").read()) + 1 if os.path.exists(f"{S}/pace.n") else 1
open(f"{S}/pace.n", "w").write(str(k))
p = f"{S}/pace_{k}.json"
if not os.path.exists(p):
    print('{"result":"none","reason":"no lane"}')
    sys.exit(3)
body = open(p).read()
j = json.loads(body)
if j.get("assignment"):
    os.makedirs(os.environ["AGENT_EVAL_STATE"], exist_ok=True)
    with open(os.environ["AGENT_EVAL_STATE"] + "/assignments.jsonl", "a") as f:
        f.write(json.dumps({"id": j["assignment"], "lane": j["lane"], "class": "review",
                            "risk": sys.argv[sys.argv.index("--risk") + 1]}) + "\n")
sys.stdout.write(body)
rc = f"{S}/pace_{k}.rc"
sys.exit(int(open(rc).read()) if os.path.exists(rc) else 0)
PY
cat >"$bin/agent-eval" <<'PY'
#!/usr/bin/env python3
import hashlib, json, os, sys
a = sys.argv[1:]
S = os.environ["STUB_DIR"]
open(f"{S}/envs.log", "a").write(os.path.basename(sys.argv[0]) + " " + " ".join(
    hashlib.sha256(v.encode()).hexdigest() for v in os.environ.values()) + "\n")
with open(os.environ["STUB_DIR"] + "/eval.log", "a") as f:
    f.write(" ".join(a) + "\n")
if os.path.exists(os.environ["STUB_DIR"] + "/eval_fail"):
    print("error: ledger locked", file=sys.stderr)
    sys.exit(1)


def flag(name):
    return a[a.index(name) + 1] if name in a else None


state = os.environ["AGENT_EVAL_STATE"]
os.makedirs(state, exist_ok=True)
lane = None
if os.path.exists(state + "/assignments.jsonl"):
    for line in open(state + "/assignments.jsonl"):
        row = json.loads(line)
        if row["id"] == flag("--id"):
            lane = row["lane"]
with open(state + "/outcomes.jsonl", "a") as f:
    f.write(json.dumps({"id": flag("--id"), "status": flag("--status"), "class": flag("--class"),
                        "risk": flag("--risk"), "lane": lane, "source": "record"}) + "\n")
PY
cat >"$bin/claude" <<'PY'
#!/usr/bin/env python3
import hashlib, json, os, subprocess, sys, time
S = os.environ["STUB_DIR"]
open(f"{S}/envs.log", "a").write(os.path.basename(sys.argv[0]) + " " + " ".join(
    hashlib.sha256(v.encode()).hexdigest() for v in os.environ.values()) + "\n")
name = os.path.basename(sys.argv[0])
k = int(open(f"{S}/{name}.n").read()) + 1 if os.path.exists(f"{S}/{name}.n") else 1
open(f"{S}/{name}.n", "w").write(str(k))
stdin = sys.stdin.read()
open(f"{S}/{name}.stdin.{k}", "w").write(stdin)
with open(f"{S}/{name}.calls", "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "cwd": os.getcwd(), "listing": os.listdir("."),
                        "gh_token": "GH_TOKEN" in os.environ, "api_key": "SOME_API_KEY" in os.environ,
                        "provider_key": "PLATFORMCTL_JDWLABS_NVIDIA_API_KEY" in os.environ,
                        "lockdown": os.environ.get("OPENCODE_CONFIG_CONTENT", "")}) + "\n")
if os.path.exists(f"{S}/rev_hook"):
    subprocess.run(["bash", f"{S}/rev_hook"], check=True)
if os.path.exists(f"{S}/rev_{name}_{k}.nap"):
    time.sleep(float(open(f"{S}/rev_{name}_{k}.nap").read()))
if os.path.exists(f"{S}/rev_{name}_{k}.sleep"):
    subprocess.Popen(["sleep", "30"])
    time.sleep(30)
out = f"{S}/rev_{name}_{k}.out"
sys.stdout.write(open(out).read() if os.path.exists(out) else "")
rc = f"{S}/rev_{name}_{k}.rc"
sys.exit(int(open(rc).read()) if os.path.exists(rc) else 0)
PY
ln -s claude "$bin/opencode"
chmod +x "$bin"/gh "$bin"/change-class "$bin"/agent-pace "$bin"/agent-eval "$bin"/claude

# The captain runs codex and its sandbox with an empty environment, so these stubs carry their scratch path.
cat >"$bin/codex" <<'SH'
#!/bin/sh
cat "__S__/codex.version" 2>/dev/null || echo "codex-cli 0.180.0"
SH
# Stands in for bwrap running codex: records what it was asked for and writes the scenario's answer.
cat >"$bin/bwrap" <<'PY'
#!/usr/bin/python3
import json, os, sys, time
S = "__S__"
argv = sys.argv[1:]
binds = {argv[i + 2]: argv[i + 1] for i, a in enumerate(argv) if a in ("--bind", "--ro-bind")}
def read(dst):
    return open(binds[dst]).read()
call = {"argv": argv, "env": sorted(os.environ), "stdin": sys.stdin.read(), "binds": binds,
        "auth": json.loads(read("/srv/home/auth.json")), "catalog": json.loads(read("/srv/catalog.json")),
        "auth_mode": oct(os.stat(binds["/srv/home/auth.json"]).st_mode & 0o777)}
with open(S + "/codex.calls", "a") as f:
    f.write(json.dumps(call) + "\n")
mode = open(S + "/codex.mode").read().strip() if os.path.exists(S + "/codex.mode") else "approve"
answer = binds["/srv/out"] + "/answer"
ok = '{"verdict":"approve","findings":[]}'
def event(kind, **item):
    print(json.dumps({"type": kind, **({"item": item} if item else {})}))
if mode == "sleep":
    time.sleep(30)
event("turn.started")
if mode == "limit":
    hit = "You\u2019ve hit your usage limit. Try again at Dec 27th, 2026 4:22 AM."
    print(json.dumps({"type": "error", "message": hit}))
    print(json.dumps({"type": "turn.failed", "error": {"message": hit}}))
    sys.exit(1)
if mode == "quoted-limit":
    event("item.completed", type="agent_message", text="You've hit your usage limit.")
    sys.exit(1)
if mode == "tool":
    event("item.completed", type="command_execution", command="cat auth.json")
if mode == "badevents":
    print("not json")
changes = '{"verdict":"changes","findings":[{"severity":"high","file":"a","issue":"CODEXFINDING"}]}'
text = {"empty": "", "malformed": "Looks good to me. " + ok, "changes": changes}.get(mode, ok)
if mode == "twice":
    event("item.completed", type="agent_message", text=changes)
if mode != "silent":
    event("item.completed", type="agent_message", text=ok if mode == "mismatch" else text)
if mode == "mismatch":
    text = '{"verdict":"changes","findings":[]}'
if mode == "symlink":
    open(S + "/elsewhere", "w").write(ok)
    os.symlink(S + "/elsewhere", answer)
elif mode != "missing":
    open(answer, "w").write(text)
sys.exit(1 if mode == "exit" else 0)
PY
sed -i "s|__S__|$S|g" "$bin/codex" "$bin/bwrap"
chmod +x "$bin/codex" "$bin/bwrap"
mkdir -p "$tmp/home/.codex"
echo '{"auth_mode":"chatgpt","OPENAI_API_KEY":"api-key-fixture","tokens":{"id_token":"idt","access_token":"act","account_id":"acc","refresh_token":"refresh-fixture"}}' \
    >"$tmp/home/.codex/auth.json"

cat >"$tmp/fx.py" <<'PY'
import json, os, sys
S = os.environ["STUB_DIR"]


def sha(n):
    return f"{n:040x}"


def val(v):
    try:
        return json.loads(v)
    except ValueError:
        return v


def kvs(items):
    return dict(a.split("=", 1) for a in items)


cmd = sys.argv[1]
if cmd == "pr":
    n = int(sys.argv[2])
    kv = kvs(sys.argv[3:])
    repo = kv.pop("repo", "acme/live")
    pr = {"number": n, "title": f"feat: thing {n}", "state": "OPEN", "isDraft": False, "labels": [],
          "author": {"login": "jdwillmsen", "is_bot": False}, "baseRefName": "main",
          "headRefName": f"feat/JDW-192-thing-{n}", "headRefOid": sha(n), "updatedAt": "2026-10-23T18:00:00Z",
          "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "reviewDecision": "", "reviews": [],
          "statusCheckRollup": [{"__typename": "CheckRun", "name": "build", "status": "COMPLETED",
                                 "conclusion": "SUCCESS"}], "comments": []}
    pr.update({k: val(v) for k, v in kv.items()})
    json.dump(pr, open(f"{S}/pr_{n}.json", "w"))
    lp = f"{S}/list_{repo.replace('/', '_')}.json"
    nums = json.load(open(lp)) if os.path.exists(lp) else []
    if n not in nums:
        nums.append(n)
    json.dump(nums, open(lp, "w"))
elif cmd == "class":
    n, tier = sys.argv[2], sys.argv[3]
    kv = kvs(sys.argv[4:])
    tags = [t for t in kv.get("tags", "code").split(",") if t]
    reasons = [r.split(":") for r in kv.get("reasons", f"default:{tier}:src/x.py").split(";")]
    rows = "\n".join("  " + ",".join(r) for r in reasons)
    open(f"{S}/class_{n}.txt", "w").write(
        f"tier: {tier}\ntags[{len(tags)}]: {','.join(tags)}\nmerge: agent-review\nreviewer: review@x\nhuman: false\n"
        f"interview: false\nlabels[0]:\nreasons[{len(reasons)}]{{rule,tier,where}}:\n{rows}\nfiles: 1\nlines: 2\n")
elif cmd == "run":
    # One workflow run as the Actions API lists it; a later call with the same id replaces it.
    kv = kvs(sys.argv[2:])
    name = kv.get("name", "ci")
    r = {"id": int(kv["id"]), "repo": kv.get("repo", "acme/live"), "name": name, "event": kv.get("event", "push"),
         "path": ".github/workflows/" + kv.get("file", name + ".yml"), "head_sha": kv["sha"],
         "head_branch": kv.get("branch", "main"), "status": kv.get("status", "completed"),
         "conclusion": None if kv.get("status") == "in_progress" else kv.get("conclusion", "success"),
         "run_attempt": int(kv.get("attempt", 1)), "workflow_id": int(kv.get("wid", 1)),
         "created_at": kv.get("created", "2026-10-23T20:01:00Z"), "updated_at": kv.get("updated", "2026-10-23T20:05:00Z")}
    p = f"{S}/runs.json"
    runs = [x for x in (json.load(open(p)) if os.path.exists(p) else []) if x["id"] != r["id"]]
    json.dump(runs + [r], open(p, "w"))
elif cmd in ("t3", "card", "call"):
    # A fake T3 store, with the tables, columns and payload keys merge-captain reads.
    import sqlite3
    con = sqlite3.connect(f"{S}/t3.sqlite")
    con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, "
                "thread_id TEXT, run_id TEXT, node_id TEXT, role TEXT, streaming INTEGER, created_at TEXT, "
                "updated_at TEXT, payload_json TEXT, search_text TEXT)")
    con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_runtime_requests (runtime_request_id TEXT "
                "PRIMARY KEY, thread_id TEXT, node_id TEXT, provider_turn_id TEXT, kind TEXT, status TEXT, "
                "created_at TEXT, resolved_at TEXT, payload_json TEXT)")
    con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, "
                "thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT)")
    if cmd == "t3":
        mid, thread, source, by, at, text = sys.argv[2:8]
        extra = json.loads(sys.argv[8]) if len(sys.argv) > 8 else {}
        payload = {"createdBy": by, "creationSource": source, "id": mid, "threadId": thread, "role": "user",
                   "text": text, "attachments": [], "streaming": False, "createdAt": at, "updatedAt": at, **extra}
        con.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?,?,?,?,?,?,?,?,?,?)",
                    (mid, thread, None, None, "user", 0, at, at, json.dumps(payload), text))
    elif cmd == "card":
        # One question card and, unless it is still pending, its answer.
        rid, thread, at, question, answer = sys.argv[2:7]
        o = json.loads(sys.argv[7]) if len(sys.argv) > 7 else {}
        status = o.get("status", "resolved")
        q = {"id": o.get("qid", question), "header": "Merge", "question": question,
             "multiSelect": o.get("multiSelect", False),
             "options": [{"label": x, "description": ""} for x in o.get("labels", ["Approve", "Not yet"])]}
        answers = o.get("answers", {o.get("key", question): json.loads(answer) if answer[:1] == "[" else answer})
        request = {"id": rid, "kind": "user_input", "status": status}
        item = {"type": "user_input_request", "requestId": rid, "threadId": thread,
                "questions": [q] + o.get("more", [])}
        if status == "resolved":
            request["answers"] = answers
            item["questionAnswer"] = {"requestId": rid, "answers": answers,
                                      "attachmentsByQuestionId": o.get("attachments", {})}
        con.execute("INSERT INTO orchestration_v2_projection_runtime_requests VALUES (?,?,?,?,?,?,?,?,?)",
                    (rid, thread, None, None, o.get("kind", "user_input"), status, at,
                     at if status != "pending" else None, json.dumps(request)))
        con.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)",
                    (f"ti-{rid}", thread, "user_input_request", "completed", at, json.dumps(item)))
        # T3 stores the answer a second time, as a message the owner sent.
        if status == "resolved":
            text = o.get("copy", "\n\n".join(
                f"{k}\n{', '.join(v) if isinstance(v, list) else v}" for k, v in answers.items()))
            payload = {"createdBy": "user", "creationSource": "web", "id": f"async-answer:{rid}", "threadId": thread,
                       "role": "user", "text": text, "attachments": [], "createdAt": at, "updatedAt": at}
            con.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?,?,?,?,?,?,?,?,?,?)",
                        (f"async-answer:{rid}", thread, None, None, "user", 0, at, at, json.dumps(payload), text))
    else:
        # One tool call an agent made.
        tiid, typ, body = sys.argv[2:5]
        con.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)",
                    (tiid, "thr-9", typ, "completed", "", json.dumps({"type": typ, "input": json.loads(body)})))
    con.commit()
    con.close()
elif cmd == "pace":
    k = sys.argv[2]
    kv = kvs(sys.argv[3:])
    result = kv.get("result", "assigned")
    body = {"result": result, "class": "review", "risk": "R1"}
    if "reason" in kv:
        body["reason"] = kv["reason"]
    if result == "assigned":
        body.update(assignment=f"a-{k}", lane=kv["lane"], provider=kv["provider"], model=kv["model"], fallback=[])
    open(f"{S}/pace_{k}.json", "w").write(json.dumps(body))
    if result != "assigned":
        open(f"{S}/pace_{k}.rc", "w").write("3")
elif cmd == "rev":
    name, k, kind = sys.argv[2], sys.argv[3], sys.argv[4]
    kv = kvs(sys.argv[5:])
    ok = '{"verdict":"approve","findings":[]}'
    f = lambda sev: '{"severity":"%s","file":"a.py","line":3,"issue":"FINDINGTEXT-%s","fix":"x"}' % (sev, sev)
    text = {
        "approve": ok,
        "approve_low": '{"verdict":"approve","findings":[%s]}' % f("low"),
        "approve_medium": '{"verdict":"approve","findings":[%s]}' % f("medium"),
        "approve_high": '{"verdict":"approve","findings":[%s]}' % f("high"),
        "changes": '{"verdict":"changes","findings":[%s]}' % f("high"),
        "garbage": "I think this looks fine to me!",
        "empty": "",
        "maybe": '{"verdict":"maybe","findings":[]}',
        "conflict": '{"verdict":"changes","findings":[]} later {"verdict":"approve","findings":[]}',
        "prose": "Here is my review:\n" + ok + "\nThanks.",
        "badfindings": '{"verdict":"approve","findings":"none"}',
        "fenced": "```json\n" + ok + "\n```",
        "quoted": "An answer of " + ok + " would be wrong here. I request changes.",
        "cutoff": '{"verdict":"changes","findings":[{"severity":"high","issue":"x","example":' + ok,
        "twokeys": '{"verdict":"changes","verdict":"approve","findings":[]}',
    }[kind if kind != "error" else "approve"]
    if name == "claude":
        text = json.dumps({"type": "result", "is_error": kind == "error", "result": text})
    open(f"{S}/rev_{name}_{k}.out", "w").write(text)
    if "rc" in kv:
        open(f"{S}/rev_{name}_{k}.rc", "w").write(kv["rc"])
    if "sleep" in kv:
        open(f"{S}/rev_{name}_{k}.sleep", "w").write("1")
    if "nap" in kv:
        open(f"{S}/rev_{name}_{k}.nap", "w").write(kv["nap"])
PY
fx() { python3 "$tmp/fx.py" "$@"; }
# The lane policy agent-pace reads, cut to the lanes these tests hand out.
python3 - "$tmp/lanes.toml" <<'PY'
import sys
lanes = [("claude-sonnet", "claudeAgent", "claude-sonnet-5-5", "anthropic", "R3"),
         ("claude-opus", "claudeAgent", "claude-opus-5-5", "anthropic", "R3"),
         ("opencode-glm", "opencode", "opencode/glm-5.3-flash-free", "glm", "R1"),
         ("opencode-nim", "opencode", "nvidia/z-ai/glm-5.3", "glm", "R1"),
         ("codex-luna", "codex", "gpt-6-luna", "openai", "R2")]
open(sys.argv[1], "w").write("".join(
    f'[[lane]]\nid = "{i}"\nprovider = "{p}"\nmodel = "{m}"\nfamily = "{f}"\nmax_risk = "{r}"\n\n'
    for i, p, m, f, r in lanes))
PY

# ── Harness ──
cfg() {  # limit overrides as key=value; LIVE_MAX sets the live repo's ceiling
    {
        echo "[limits]"
        local kv
        for kv in "$@"; do echo "$kv"; done
        # Older cases pile many pull requests into one repository; the per-repository cap has its own cases below.
        case " $* " in *" max_prs_per_repo="*) ;; *) echo "max_prs_per_repo = 100" ;; esac
        printf '[checks]\nignore = [%s]\n' "${CHECK_IGNORE:-}"
        printf '[reviewers]\nproviders = [%s]\n' "${PROVIDERS:-\"claudeAgent\"}"
        echo '[authors]'
        echo 'allow = ["jdwillmsen", "jdwlabs-agent-bot[bot]", "renovate[bot]", "dependabot[bot]"]'
        printf '[[repo]]\nname = "acme/live"\nmode = "live"\nmax_tier = "%s"\n' "${LIVE_MAX:-R2}"
        if [ -n "${ALLOW_NO_CHECKS:-}" ]; then echo 'allow_no_checks = true'; fi
        if [ -n "${APPROVER:-}" ]; then echo 'approver = true'; fi
        if [ -n "${ROLLOUT:-}" ]; then printf 'rollout = "%s"\n' "$ROLLOUT"; fi
        if [ -n "${ROLLOUT_KEYS:-}" ]; then printf '%s\n' "$ROLLOUT_KEYS"; fi
        printf '[[repo]]\nname = "acme/dry"\nmode = "dry-run"\nmax_tier = "R2"\n'
        printf '[[repo]]\nname = "acme/off"\nmode = "off"\nmax_tier = "R2"\n'
        if [ -n "${STAGE:-}" ]; then printf '[rollback]\nstage = %s\n' "$STAGE"; fi
    } >"$CFG"
}
newcase() {
    [ -f "$S/gh.log" ] && cat "$S/gh.log" >>"$tmp/all_gh.log"
    rm -rf "$S" "$STATE" "$TOKDIR"
    mkdir -p "$S"
    : >"$S/gh.log"
    cfg "$@"
}
: >"$tmp/all_gh.log"
DEFAULT_TOKEN="${GP}testsecretvalue0000000000000"
mc_env() {  # rebuilt per call: a test may point CFG somewhere else
    # env -i drops a case's own per-call overrides, so they are carried over; nothing else of the caller's is.
    local v
    MCENV=()
    for v in $(compgen -e MERGE_CAPTAIN_; compgen -e STUB_; compgen -e no_proxy; compgen -e NO_PROXY); do MCENV+=("$v=${!v}"); done
    MCENV+=(MERGE_CAPTAIN_CONFIG="$CFG" MERGE_CAPTAIN_STATE="$STATE" MERGE_CAPTAIN_NOW="$NOW" MERGE_CAPTAIN_TOKENS="$TOKDIR"
        MERGE_CAPTAIN_T3_DB="$S/t3.sqlite"
        MERGE_CAPTAIN_GH="$bin/gh" MERGE_CAPTAIN_CLASS="$bin/change-class" MERGE_CAPTAIN_PACE="$bin/agent-pace"
        MERGE_CAPTAIN_OPENSSL="$bin/openssl" MERGE_CAPTAIN_API_URL="${APIURL:-http://127.0.0.1:9}" CLAUDECODE= CLAUDE_CODE_ENTRYPOINT=
        MERGE_CAPTAIN_EVAL="$bin/agent-eval" MERGE_CAPTAIN_CLAUDE="$bin/claude" MERGE_CAPTAIN_OPENCODE="$bin/opencode"
        MERGE_CAPTAIN_CODEX="$bin/codex" MERGE_CAPTAIN_BWRAP="$bin/bwrap"
        AGENT_PACE_LANES="$tmp/lanes.toml" STUB_DIR="$S" AGENT_EVAL_STATE="$S/evalstate" HOME="$tmp/home"
        GH_TOKEN="$DEFAULT_TOKEN" SOME_API_KEY="${SK}testtesttesttesttest" PLATFORMCTL_JDWLABS_NVIDIA_API_KEY=nv-keep-me
        TMPDIR="$tmp/scratch" XDG_RUNTIME_DIR="$tmp/runtime" PATH="/usr/bin:/bin")
    # Which machine of a fleet this call runs on; unset, the real host name is used.
    if [ -n "${MCHOST:-}" ]; then MCENV+=(MERGE_CAPTAIN_HOST="$MCHOST"); fi
}
mc() {
    rc=0
    mc_env
    env -i "${MCENV[@]}" "$tool" "$@" >"$out" 2>"$err" || rc=$?
}
want() {  # $1 expected exit code, rest = merge-captain args
    local w="$1"
    shift
    mc "$@"
    [ "$rc" = "$w" ] || fail "merge-captain $* exited $rc, want $w" "$(cat "$out" "$err")"
}
row() { grep -E "^  [^,]+,$1," "$out" | head -1 || true; }
act() { row "$1" | cut -d, -f4; }
expect() {  # PR number, action, optional reason fragment
    local r
    r="$(row "$1")"
    [ -n "$r" ] || fail "no decision for #$1" "$(cat "$out")"
    [ "$(cut -d, -f4 <<<"$r")" = "$2" ] || fail "#$1 should be $2" "$(cat "$out")"
    if [ $# -ge 3 ]; then grep -qF -- "$3" <<<"$r" || fail "#$1 reason lacks '$3'" "$r"; fi
}
writes() { grep -E '^(pr (merge|comment|edit)|label create) ' "$S/gh.log" || true; }
count() { grep -cE -- "$1" "$2" 2>/dev/null || true; }
nonempty() { [ -s "$1" ]; }
logq() {  # keys | merged-lanes | modes: a few fixed questions about log.jsonl
    python3 -I - "$STATE/log.jsonl" "$1" <<'LOGPY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
if sys.argv[2] == "keys":
    print(sorted(rows[0].keys()))
elif sys.argv[2] == "merged-lanes":
    print([r["lane"] for r in rows if r["action"] == "merged"])
elif sys.argv[2] == "modes":
    print(sorted({r["mode"] for r in rows if r["repo"]}))
LOGPY
}
approve_setup() {  # N tier: a plain PR with one approving claude review queued
    fx pr "$1"
    fx class "$1" "$2"
    fx pace 1 lane=claude-sonnet provider=claudeAgent model=claude-sonnet-5-5
    fx rev claude 1 approve
}
FIXED_CLAUDE='["-p","--model","claude-sonnet-5-5","--tools","","--strict-mcp-config","--setting-sources","project","--max-turns","1","--max-budget-usd","1.00","--no-session-persistence","--output-format","json"]'

# ── Helpers that more than one file uses ──
trailers() {  # one commit per argument: the trailer lines it carries
    python3 -I - "$@" <<'PY'
import json, sys
print(json.dumps([{"messageHeadline": "feat: x", "messageBody": "Why.\n\n" + t} for t in sys.argv[1:]]))
PY
}
SONNET_T=$'Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>\nAssisted-by: Claude Code:claude-sonnet-5-5'
LUNA_T=$'Co-Authored-By: Codex <codex@openai.com>\nAssisted-by: Codex:gpt-6-luna'
hsha() { printf 'head-%s' "$1" | sha1sum | cut -c1-40; }  # distinct heads, so short prefixes differ too
hs() { hsha "$1"; }  # the full sha: the owner's line carries all 40 characters
chat_pr() {  # N: an R3 pull request with its own head
    fx pr "$1" "headRefOid=$(hsha "$1")"
    fx class "$1" R3 tags=agent-rules reasons=agent-rules:R3:AGENTS.md
}
# t3 ID THREAD SOURCE CREATED_BY AT TEXT [extra payload json]: one user-role message in the fake T3 store.
t3() { python3 -I "$tmp/fx.py" t3 "$@"; }
chat() {  # exit code, PR, quote, optional extra args
    local w="$1" n="$2" q="$3"
    shift 3
    want "$w" approve-from-chat "acme/live#$n" --thread thr-1 --quote "$q" "$@"
}
FP="github""_pat_"
TOK_ACME="${FP}AcmeAcmeAcmeAcmeAcmeAcmeAcmeAcme"
TOK_BETA="${FP}BetaBetaBetaBetaBetaBetaBetaBeta"
TOK_NEW="${FP}NewNewNewNewNewNewNewNewNewNewNew"
TOK_CLASSIC="${GP}ClassicClassicClassicClassicClassic"
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
mktok() {  # owner token [mode]
    mkdir -p "$TOKDIR"
    chmod 700 "$TOKDIR"
    printf '%s\n' "$2" >"$TOKDIR/$1"
    chmod "${3:-600}" "$TOKDIR/$1"
}
cat >"$tmp/ptyrun.py" <<'PY'
import os, pty, select, subprocess, sys, time
mode, token, outfile = sys.argv[1:4]
argv = sys.argv[4:]
deadline = time.time() + 30
if mode == "full":
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(argv[0], argv)
    buf, sent = b"", False
    while time.time() < deadline:
        if not select.select([fd], [], [], 0.2)[0]:
            continue
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if not data:
            break
        buf += data
        if token != "-" and not sent and b"input hidden" in buf:
            os.write(fd, token.encode() + b"\n")
            sent = True
    rc = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
else:
    master, slave = pty.openpty()
    kw = {"stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE, "stderr": subprocess.PIPE}
    if mode == "stdin":
        kw["stdin"] = slave
    if mode == "stderr":
        kw["stderr"] = slave
    r = subprocess.run(argv, timeout=30, **kw)
    rc, buf = r.returncode, r.stdout + (r.stderr or b"")
open(outfile, "w").write(buf.decode(errors="replace"))
open(outfile + ".rc", "w").write(str(rc))
PY
ptyrun() {  # mode token args...: `merge-captain auth <args>` on a pty (full), or short of one; fills pty_rc and pty_out
    local mode="$1" token="$2"
    shift 2
    mc_env
    env -i "${MCENV[@]}" python3 -I "$tmp/ptyrun.py" "$mode" "$token" "$tmp/pty.out" "$tool" "$@"
    pty_rc="$(cat "$tmp/pty.out.rc")"
    pty_out="$(tr -d '\r' <"$tmp/pty.out")"
}
mode_of() { stat -c %a "$1"; }

# Called last by every file, over every gh call that file made.
finish() {
    # agent-propose picks a changed file's tests by searching each test for its name, and this library is not a test.
    grep -qF executable_merge-captain "$0" && grep -qF merge-captain.toml "$0" ||
        fail "${0##*/} must name executable_merge-captain and merge-captain.toml"
    # ── Global: nothing, in any case above, ever asked for a bypass or another merge style ──
    cat "$S/gh.log" >>"$tmp/all_gh.log"
    grep -qE -- '--admin|--squash|--delete-branch|--auto|pr merge .* -[dsm]( |$)| --merge( |$)' "$tmp/all_gh.log" &&
        fail "a gh call used a forbidden merge flag" "$(grep -E -- '--admin|--squash|--delete-branch|--auto| --merge' "$tmp/all_gh.log" | head)"
    if grep '^pr merge' "$tmp/all_gh.log" | grep -vqE '^pr merge [0-9]+ --repo [^ ]+ --rebase --match-head-commit [0-9a-f]{40}$'; then
        fail "a merge was not exactly --rebase --match-head-commit <sha>" "$(grep '^pr merge' "$tmp/all_gh.log" | sort -u)"
    fi

    # Rollout verification only observes: it never re-runs, dispatches or applies anything.
    grep -qE 'rerun|/dispatches' "$tmp/all_gh.log" && fail "a gh call re-ran or dispatched a workflow"
    FINISHED=1
    echo "${0##*/}: OK"
}
