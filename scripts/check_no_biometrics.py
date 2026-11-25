#!/usr/bin/env python3
"""Fails when biometric material is tracked in git: employee or face photos, face model weights
that are not pinned data, or embeddings. Photos live only as sealed bytes in the database.
Usage: check_no_biometrics.py [--files FILE...]   (default: every tracked file)"""
import re
import subprocess
import sys

IMAGE = re.compile(r"\.(jpe?g|png|bmp|webp|heic|tiff?)$", re.I)
# Paths where an image would be an enrolment or face photo.
SENSITIVE_DIR = re.compile(r"(^|/)(enrol\w*|enroll\w*|employee[-_ ]?photos?|faces?|face[-_ ]?gallery|gallery|biometric\w*|persons?|staff[-_ ]?photos?)(/|$)", re.I)
EMBEDDING = re.compile(r"(embedding|faceprint|\.npy$|\.npz$)", re.I)
# Screenshots of the app are allowed where the project already keeps them.
ALLOWED = re.compile(r"^(docs/ui-screenshots/|evidence/|mobile-app/(web/icons|assets/|test/assets)/|assets/|mobile-app/web/)")


def bad(path: str) -> str:
    if ALLOWED.match(path) and not SENSITIVE_DIR.search(path):
        return ""
    if IMAGE.search(path) and SENSITIVE_DIR.search(path):
        return "image under an enrolment/face path"
    if EMBEDDING.search(path) and not path.startswith(("docs/", "scripts/", "backend/", "ai-workers/worker/", "ai-workers/tests/", "mobile-app/lib/", "proto/")):
        return "face embedding file"
    if path.endswith((".onnx",)) and re.search(r"(face|yunet|auraface|arcface|sface|scrfd|buffalo)", path, re.I):
        return "face model weights (install on the host and pin by sha256)"
    return ""


def main() -> int:
    if len(sys.argv) > 2 and sys.argv[1] == "--files":
        files = sys.argv[2:]
    else:
        files = subprocess.check_output(["git", "ls-files"], text=True).splitlines()
    problems = [(f, bad(f)) for f in files if bad(f)]
    for f, why in problems:
        print("BIOMETRIC: %s: %s" % (f, why))
    if problems:
        return 1
    print("ok: no biometric material tracked (%d files checked)" % len(files))
    return 0


if __name__ == "__main__":
    sys.exit(main())
