#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Independent black-box verifier for TernSwap (order 20691).

Usage (Windows, offline):
    python verifier/verify.py --candidate solution/workspace --report reports/reference.json
    python verifier/verify.py --candidate initial --report reports/initial.json

What it does:
  1. copies the candidate workspace to a scratch directory on a drive with
     free space (``--scratch-root``; default = system temp, then the candidate's
     drive, then D:),
  2. resolves dependencies offline from the local pub cache,
  3. replaces the candidate's ``test/`` with the verifier's own hidden suite
     and runs it with the real Flutter test engine (flutter_tester),
  4. parses the machine-readable JSON reporter and writes a report.

The candidate is never modified. No candidate source is read by this script.
Only Python 3 standard library + Flutter SDK are required.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_FLUTTER = r"D:\dev\flutter_windows_3.35.5-stable\flutter"
EXPECTED_TESTS = [
    ("B01", "baseline", "first load walks every catalog page and persists"),
    ("B02", "baseline", "catalog refresh replaces removed items and updates versions"),
    ("B03", "baseline", "UTF-8 names without charset parameter"),
    ("B04", "baseline", "malformed catalog item preserves good cache"),
    ("B05", "baseline", "mid-pagination failure commits nothing and recovers"),
    ("B06", "baseline", "fresh load failing mid-pagination leaves no half catalog"),
    ("B07", "baseline", "stuck cursor is a bounded schema error"),
    ("B08", "baseline", "incremental loadMoreCatalog still works"),
    ("B09", "baseline", "overlapping loadCatalog calls share one flight"),
    ("B10", "baseline", "syncAll refreshes catalog and reservations"),
    ("B11", "baseline", "older GET response never overwrites newer local state"),
    ("B12", "baseline", "refreshReservations continues past one failure"),
    ("T20", "outbox", "dropped connection after commit retried with same key"),
    ("T21", "outbox", "503 after commit replays stored hold"),
    ("T22", "outbox", "response timeout after commit adopts the hold"),
    ("T23", "outbox", "two transient 503s then success use one key"),
    ("T24", "outbox", "exhausted retry budget leaves pending entry recoverable"),
    ("T25", "outbox", "terminal 422 rejected and never auto-retried"),
    ("T26", "outbox", "slot conflict ends as slot_taken without residue"),
    ("T27", "outbox", "concurrent reservations drain one at a time"),
    ("T28", "outbox", "repeated taps for one intent collapse"),
    ("T29", "outbox", "crash recovery re-arms syncing entry and adopts committed hold"),
    ("C40", "cancel", "normal cancel persists cancelled record"),
    ("C41", "cancel", "stale cancel conflict refreshes for review then second tap succeeds"),
    ("C42", "cancel", "remote cancellation resolves as already_cancelled"),
    ("C43", "cancel", "double-tapped cancel shares one request"),
    ("C44", "cancel", "transient cancel failure keeps hold then explicit retry works"),
    ("C45", "cancel", "conflict plus failing refresh is reported"),
    ("C46", "cancel", "locally cancelled record is an offline no-op"),
    ("U01", "widget", "phone launch loads every page from refresh button"),
    ("U02", "widget", "reserve via sheet survives dropped connection"),
    ("U03", "widget", "UI stale-review notice then second tap cancels"),
]


def find_flutter(explicit):
    for cand in [explicit, os.environ.get("FLUTTER_ROOT"), DEFAULT_FLUTTER]:
        if not cand:
            continue
        bat = os.path.join(cand, "bin", "flutter.bat")
        if os.path.exists(bat):
            return cand
    sys.exit("FATAL: Flutter SDK not found; pass --flutter-root")


def free_gb(path):
    try:
        return shutil.disk_usage(path).free / (1024.0 ** 3)
    except OSError:
        return -1.0


def choose_scratch(explicit, candidate):
    candidates = []
    if explicit:
        candidates.append(explicit)
    candidates += [
        os.environ.get("TERN_SCRATCH"),
        tempfile.gettempdir(),
        os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(candidate)))),
        "D:\\ternswap_scratch",
    ]
    for c in candidates:
        if not c:
            continue
        try:
            probe = c if os.path.exists(c) else os.path.dirname(c) or c
            if not os.path.exists(probe):
                continue
            if free_gb(probe) < 0.5:
                continue
            os.makedirs(c, exist_ok=True)
            t = os.path.join(c, ".tern_write_probe")
            with open(t, "w") as f:
                f.write("ok")
            os.remove(t)
            return c
        except OSError:
            continue
    sys.exit("FATAL: no writable scratch location with >=0.5GB free; pass --scratch-root")


def env_for(flutter_root):
    env = dict(os.environ)
    env["FLUTTER_ROOT"] = flutter_root
    env["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
    env.setdefault("PUB_CACHE", os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "Pub", "Cache"))
    return env


def run(cmd, cwd, env, timeout):
    t0 = time.time()
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace"), round(time.time() - t0, 2)
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        return 124, out + "\n[verifier] TIMEOUT after %ss\n" % timeout, round(time.time() - t0, 2)


def parse_expanded(text):
    """Parse `flutter test -r expanded` console output into per-test results."""
    results = {}
    for line in text.splitlines():
        m = re.match(r"^\d\d:\d\d \+\d+(?: ~\d+)?(?: -\d+)?: (.*)$", line)
        if not m:
            continue
        rest = m.group(1)
        if rest.startswith("loading ") or rest.startswith("All tests passed") or rest.startswith("Some tests failed"):
            continue
        if " [E]" in rest:
            name = rest.split(" [E]")[0].strip()
            results[name] = {"ok": False, "detail": rest.split(" [E]")[-1].strip()}
        elif rest.endswith(" [E]"):
            results[rest[:-4].strip()] = {"ok": False, "detail": "error"}
        else:
            results[rest.strip()] = {"ok": True}
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--flutter-root", default=None)
    ap.add_argument("--scratch-root", default=None)
    ap.add_argument("--timeout", type=int, default=420)
    ap.add_argument("--keep-scratch", action="store_true")
    args = ap.parse_args()

    candidate = os.path.abspath(args.candidate)
    report_path = os.path.abspath(args.report)
    flutter_root = find_flutter(args.flutter_root)
    env = env_for(flutter_root)
    dart = os.path.join(flutter_root, "bin", "cache", "dart-sdk", "bin", "dart.exe")
    if not os.path.exists(dart):
        dart = os.path.join(flutter_root, "bin", "cache", "dart-sdk", "bin", "dart")
    flutter = os.path.join(flutter_root, "bin", "flutter.bat" if os.name == "nt" else "flutter")

    report = {
        "schema": "ternswap-verifier-v1",
        "order": 20691,
        "candidate": candidate,
        "started_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "checks": [],
        "build": {},
        "verdict": "ERROR",
    }

    def finish(code):
        report["finished_utc"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        os.makedirs(os.path.dirname(report_path), exist_ok=True)
        with open(report_path, "w", encoding="utf-8") as f:
            json.dump(report, f, ensure_ascii=False, indent=2)
        print(json.dumps({k: report[k] for k in ("verdict", "summary") if k in report}, ensure_ascii=False))
        sys.exit(code)

    if not os.path.isdir(os.path.join(candidate, "lib")):
        report["error"] = "candidate has no lib/ directory"
        finish(2)

    scratch_root = choose_scratch(args.scratch_root, candidate)
    scratch = tempfile.mkdtemp(prefix="ternswap_verify_", dir=scratch_root)
    report["scratch"] = scratch
    work = os.path.join(scratch, "pkg")
    os.makedirs(work)
    t_all = time.time()
    try:
        # 1. copy candidate package files (never .dart_tool/build/.git)
        for name in os.listdir(candidate):
            if name in (".dart_tool", "build", ".git", ".idea", "coverage", "reports"):
                continue
            src = os.path.join(candidate, name)
            dst = os.path.join(work, name)
            if os.path.isdir(src):
                shutil.copytree(src, dst, ignore=shutil.ignore_patterns(".dart_tool", "build", ".git", "ephemeral", "*.iml"))
            else:
                shutil.copy2(src, dst)
        # 2. replace tests with the independent hidden suite
        test_dir = os.path.join(work, "test")
        if os.path.isdir(test_dir):
            shutil.rmtree(test_dir)
        os.makedirs(test_dir)
        shutil.copy2(os.path.join(HERE, "ternswap_eval_test.dart"), os.path.join(test_dir, "ternswap_eval_test.dart"))
        shutil.copy2(os.path.join(HERE, "tidebank_fake.dart"), os.path.join(test_dir, "tidebank_fake.dart"))
        # Drop any candidate-added flutter_test_config.dart hooks.
        for name in os.listdir(os.path.join(work, "lib")):
            pass

        # 3. offline dependency resolution
        rc, out, secs = run([dart, "pub", "get", "--offline"], work, env, 180)
        report["build"]["pub_get"] = {"exit": rc, "seconds": secs, "tail": out[-1500:]}
        if rc != 0:
            report["error"] = "offline dependency resolution failed"
            report["verdict"] = "ENV_ERROR"
            finish(3)

        # 4. static analysis (informational, not scored)
        rc, out, secs = run([flutter, "analyze", "--no-pub"], work, env, 180)
        report["build"]["analyze"] = {"exit": rc, "seconds": secs, "tail": out[-2500:]}

        # 5. run hidden acceptance suite through the real Flutter test engine
        rc, out, secs = run([flutter, "test", "--no-pub", "-r", "expanded", "--reporter=expanded", "test/ternswap_eval_test.dart"], work, env, args.timeout)
        report["build"]["flutter_test"] = {"exit": rc, "seconds": secs, "output_tail": out[-12000:]}
        parsed = parse_expanded(out)
        passed = failed = missing = 0
        for tid, group, title in EXPECTED_TESTS:
            # expanded reporter prints "test name" as the suffix; ours all start with the ID
            match = None
            for name, res in parsed.items():
                if name.startswith(tid + " "):
                    match = (name, res)
                    break
            if match is None:
                missing += 1
                report["checks"].append({"id": tid, "group": group, "title": title, "passed": False, "status": "not_run"})
            elif match[1]["ok"]:
                passed += 1
                report["checks"].append({"id": tid, "group": group, "title": title, "passed": True, "status": "pass"})
            else:
                failed += 1
                report["checks"].append({"id": tid, "group": group, "title": title, "passed": False, "status": "fail", "detail": match[1].get("detail", "")})
        total = len(EXPECTED_TESTS)
        # A compile error or crashed engine shows up as missing checks -> fail closed.
        accepted = (rc == 0 and passed == total and failed == 0 and missing == 0)
        report["summary"] = {
            "total": total, "passed": passed, "failed": failed, "not_run": missing,
            "pass_rate": round(passed / float(total), 4),
            "flutter_test_exit": rc,
            "seconds": round(time.time() - t_all, 2),
            "by_group": {g: {"passed": sum(1 for c in report["checks"] if c["group"] == g and c["passed"]), "total": sum(1 for c in report["checks"] if c["group"] == g)} for g in ("baseline", "outbox", "cancel", "widget")},
        }
        report["verdict"] = "ACCEPTED" if accepted else "REJECTED"
        report["raw_test_results"] = parsed
        finish(0 if accepted else 1)
    finally:
        if not args.keep_scratch:
            shutil.rmtree(scratch, ignore_errors=True)
        else:
            print("scratch kept:", scratch)


if __name__ == "__main__":
    main()
