#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Capture real Flutter-rendered PNGs for a candidate workspace.

Usage:
    python verifier/capture_screenshots.py --candidate solution/workspace --out evidence/screenshots/reference
    python verifier/capture_screenshots.py --candidate initial --out evidence/screenshots/initial

Copies the candidate to a scratch package, adds the hidden fake server and
verifier/screenshots/tern_render_test.dart, runs `flutter test --update-goldens`
with the real flutter_tester engine, and copies the rasterised goldens out.
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
FLUTTER_DEFAULT = r"D:\dev\flutter_windows_3.35.5-stable\flutter"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--flutter-root", default=os.environ.get("FLUTTER_ROOT") or FLUTTER_DEFAULT)
    ap.add_argument("--scratch-root", default=os.environ.get("TERN_SCRATCH") or tempfile.gettempdir())
    args = ap.parse_args()
    cand = os.path.abspath(args.candidate)
    out = os.path.abspath(args.out)
    env = dict(os.environ)
    env["FLUTTER_ROOT"] = args.flutter_root
    env["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
    env.setdefault("PUB_CACHE", os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "Pub", "Cache"))
    flutter = os.path.join(args.flutter_root, "bin", "flutter.bat" if os.name == "nt" else "flutter")
    dart = os.path.join(args.flutter_root, "bin", "cache", "dart-sdk", "bin", "dart.exe")
    scratch = tempfile.mkdtemp(prefix="ternswap_render_", dir=args.scratch_root)
    work = os.path.join(scratch, "pkg")
    try:
        shutil.copytree(cand, work, ignore=shutil.ignore_patterns(".dart_tool", "build", ".git", ".idea", "ephemeral"))
        tests = os.path.join(work, "test")
        if os.path.isdir(tests):
            shutil.rmtree(tests)
        os.makedirs(tests)
        shutil.copy2(os.path.join(HERE, "tidebank_fake.dart"), os.path.join(tests, "tidebank_fake.dart"))
        shutil.copy2(os.path.join(HERE, "screenshots", "tern_render_test.dart"), os.path.join(tests, "tern_render_test.dart"))
        subprocess.run([dart, "pub", "get", "--offline"], cwd=work, env=env, check=True)
        p = subprocess.run([flutter, "test", "--no-pub", "--update-goldens", "test/tern_render_test.dart"], cwd=work, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        sys.stdout.write(p.stdout.decode("utf-8", "replace"))
        if p.returncode != 0:
            sys.exit(p.returncode)
        gold = os.path.join(tests, "goldens")
        os.makedirs(out, exist_ok=True)
        for name in sorted(os.listdir(gold)):
            if name.endswith(".png"):
                shutil.copy2(os.path.join(gold, name), os.path.join(out, name))
                print("saved", os.path.join(out, name))
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    main()
