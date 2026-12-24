#!/usr/bin/env python3
"""Run tests/scripts in a bounded pool, optionally as one shard of several.

Each file gets its own HOME and temp directories, and its output is held until
it finishes, so files can neither collide nor interleave.
"""

import argparse
import concurrent.futures
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

# Rough seconds, used only to balance shards and to start slow files first. An
# unlisted or stale entry costs balance, never coverage.
WEIGHTS = {
    "test_merge_captain_approval_script.sh": 80,
    "test_merge_captain_approver_script.sh": 80,
    "test_merge_captain_gates_script.sh": 75,
    "test_merge_captain_rollout_script.sh": 60,
    "test_merge_captain_tokens_script.sh": 50,
    "test_agent_browser_script.sh": 45,
    "test_agent_pace_script.sh": 43,
    "test_agent_propose_script.sh": 42,
    "test_agent_report_script.sh": 26,
    "test_change_class_script.sh": 24,
    "test_agent_audit_script.sh": 23,
    "test_agent_label_script.sh": 23,
    "test_shell_script_coverage.sh": 20,
    "test_guard_delivery_state_script.sh": 17,
    "test_agent_eval_script.sh": 16,
    "test_agent_metrics_script.sh": 12,
    "test_agent_notify_script.sh": 11,
}
DEFAULT_WEIGHT = 2
TIMEOUT_S = 900

running = set()
running_lock = threading.Lock()


def discover(root):
    """Every test file, or an error naming whatever would be silently left out."""
    files, strays = [], []
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root)
        if path.is_dir() or rel.parts[0] == "fixtures":
            continue
        if len(rel.parts) == 1 and rel.name.startswith("test_") and rel.suffix == ".sh":
            files.append(rel.name)
        else:
            strays.append(str(rel))
    if strays:
        sys.exit(f"ERROR: nothing would run these files under {root}: {', '.join(strays)}\n"
                 "Name a test test_*.sh directly in that directory; put data under fixtures/.")
    if not files:
        sys.exit(f"ERROR: no test files found under {root}")
    return files


def weight(name):
    return WEIGHTS.get(name, DEFAULT_WEIGHT)


def shard_of(files, index, count):
    """Heaviest first onto the lightest shard: deterministic, and every file lands on exactly one."""
    shards = [[] for _ in range(count)]
    loads = [0] * count
    for name in sorted(files, key=lambda n: (-weight(n), n)):
        i = loads.index(min(loads))
        shards[i].append(name)
        loads[i] += weight(name)
    return shards[index - 1]


def kill_group(pid):
    try:
        os.killpg(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def run_one(root, name, scratch):
    # Short names: tests bind unix sockets below these, and the path limit is about 108 bytes.
    base = Path(tempfile.mkdtemp(dir=scratch))
    env = dict(os.environ)
    for var, sub in (("HOME", "h"), ("TMPDIR", "t"), ("RUNNER_TEMP", "r"),
                     ("XDG_RUNTIME_DIR", "x"), ("TMUX_TMPDIR", "m")):
        directory = base / sub
        directory.mkdir(mode=0o700)
        env[var] = str(directory)
    env.pop("TMUX", None)
    log = base / "log"
    start = time.monotonic()
    with log.open("wb") as sink:
        proc = subprocess.Popen(["bash", str(root / name)], env=env, stdin=subprocess.DEVNULL,
                                stdout=sink, stderr=subprocess.STDOUT, start_new_session=True)
        with running_lock:
            running.add(proc.pid)
        try:
            status = proc.wait(timeout=TIMEOUT_S)
        except subprocess.TimeoutExpired:
            kill_group(proc.pid)
            proc.wait()
            status = f"timed out after {TIMEOUT_S}s"
        finally:
            kill_group(proc.pid)
            with running_lock:
                running.discard(proc.pid)
    seconds = time.monotonic() - start
    output = log.read_text(errors="replace")
    shutil.rmtree(base, ignore_errors=True)
    return name, status, seconds, output


def report(root, name, status, seconds, output):
    path = f"{root}/{name}"
    body = output if output.endswith("\n") or not output else output + "\n"
    if status == 0:
        print(f"::group::PASS {path} ({seconds:.1f}s)\n{body}::endgroup::", flush=True)
    else:
        why = f"exit {status}" if isinstance(status, int) else status
        print(f"===== FAIL {path} ({why}, {seconds:.1f}s) =====\n{body}===== end {path} =====\n"
              f"::error file={path}::{name} failed ({why})", flush=True)


def interrupted(signum, _frame):
    with running_lock:
        for pid in running:
            kill_group(pid)
    os._exit(128 + signum)


def run(args):
    root = args.dir
    files = discover(root)
    index, count = args.shard
    mine = shard_of(files, index, count)
    if not os.environ.get("CHEZMOI_AGE_KEY"):
        # The private HOME would otherwise hide a developer's on-disk identity.
        key = Path.home() / ".config/chezmoi/key.txt"
        if key.is_file():
            os.environ["CHEZMOI_AGE_KEY"] = key.read_text()
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, interrupted)

    print(f"shard {index}/{count}: {len(mine)} of {len(files)} files, {args.jobs} at a time", flush=True)
    failed, done = [], []
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="st.", dir="/tmp", ignore_cleanup_errors=True) as scratch:
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            for future in concurrent.futures.as_completed([pool.submit(run_one, root, n, scratch) for n in mine]):
                name, status, seconds, output = future.result()
                report(root, name, status, seconds, output)
                done.append((seconds, name))
                if status != 0:
                    failed.append(name)

    print("\nseconds  file")
    for seconds, name in sorted(done, reverse=True):
        print(f"{seconds:7.1f}  {name}")
    print(f"{len(done)} files in {time.monotonic() - started:.0f}s, {len(failed)} failed")
    if args.manifest:
        args.manifest.write_text("".join(f"{name}\n" for _, name in sorted(done, key=lambda d: d[1])))
    for name in sorted(failed):
        print(f"FAILED: {root}/{name}")
    return 1 if failed or len(done) != len(mine) else 0


def verify(args):
    """Check that the shards' manifests together name every file exactly once."""
    files = discover(args.dir)
    ran = [line for manifest in args.verify for line in manifest.read_text().splitlines()]
    missing = sorted(set(files) - set(ran))
    extra = sorted(set(ran) - set(files))
    twice = sorted({name for name in ran if ran.count(name) > 1})
    for label, names in (("never ran", missing), ("ran but not found", extra), ("ran more than once", twice)):
        for name in names:
            print(f"ERROR: {label}: {name}")
    if missing or extra or twice:
        return 1
    print(f"all {len(files)} test files ran exactly once")
    return 0


def shard_arg(text):
    index, _, count = text.partition("/")
    if not (index.isdigit() and count.isdigit() and 1 <= int(index) <= int(count)):
        raise argparse.ArgumentTypeError("expected I/N with 1 <= I <= N")
    return int(index), int(count)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dir", type=Path, default=Path("tests/scripts"))
    parser.add_argument("--shard", type=shard_arg, default=(1, 1), metavar="I/N")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 1)
    parser.add_argument("--manifest", type=Path, help="write the names of the files that ran")
    parser.add_argument("--verify", type=Path, nargs="+", metavar="MANIFEST")
    args = parser.parse_args()
    return verify(args) if args.verify else run(args)


if __name__ == "__main__":
    sys.exit(main())
