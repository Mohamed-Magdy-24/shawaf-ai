#!/usr/bin/env python3
"""No-biometrics guard — the governed person-registry policy.

History: this guard used to encode a blanket ban: no biometric
material tracked in git, ever. The person-identity feature
(PERSON_IDENTITY_AND_REPORTS, owner-directed 2026-12-09) reverses the
blanket ban NARROWLY, and the guard now encodes the new policy:

- Face identification is allowed ONLY inside the governed person
  registry: manual enrollment by an operator, embeddings sealed with
  AES-256-GCM at rest in the backend, site-scoped, audit-logged, and
  matched only against the enrolled registry. On the worker that path
  is ``ai-workers/worker/persons/``; on the backend it is the
  person-registry code under ``backend/``.
- The legacy employee gallery predates the registry: the shared
  engine ``ai-workers/worker/face_engine.py`` and its existing wiring
  (``worker/identity.py``, ``worker/control.py``,
  ``worker/pipeline.py``) are grandfathered where they already are.
  They must not spread to new files.
- Biometric MATERIAL still never enters git, governed path or not:
  enrolment/face photos live only as sealed bytes in the database,
  embedding stores are never files, and face model weights are
  installed on the host and pinned by sha256 — never committed.
- Whole-body appearance (``worker/appearance.py``) remains the
  anonymous cross-camera dedup mechanism and is untouched.

Two checks enforce this:

1. Path rules (unchanged): images under enrolment/face paths,
   embedding-shaped files outside code trees, and face model weights
   anywhere are violations.
2. Content rule (new): source files (``.py``/``.go``/``.dart``)
   outside the governed paths must not contain face-identification
   markers — the face-model names or the face-embedding identifiers
   of the governed contract. Identification code appearing anywhere
   else fails the guard.

Usage: check_no_biometrics.py [--files FILE...]   (default: every tracked file)
"""
import re
import subprocess
import sys
from pathlib import Path

IMAGE = re.compile(r"\.(jpe?g|png|bmp|webp|heic|tiff?)$", re.I)
# Paths where an image would be an enrolment or face photo.
SENSITIVE_DIR = re.compile(r"(^|/)(enrol\w*|enroll\w*|employee[-_ ]?photos?|faces?|face[-_ ]?gallery|gallery|biometric\w*|persons?|staff[-_ ]?photos?)(/|$)", re.I)
EMBEDDING = re.compile(r"(embedding|faceprint|\.npy$|\.npz$)", re.I)
# Screenshots of the app are allowed where the project already keeps them.
ALLOWED = re.compile(r"^(docs/ui-screenshots/|evidence/|mobile-app/(web/icons|assets/|test/assets)/|assets/|mobile-app/web/)")

# --- the governed registry path (policy check 2) ---------------------------
# Face-identification CONTENT is allowed only in these files/prefixes:
# the registry package, the shared engine, its grandfathered legacy
# wiring, the backend (which stores the sealed embeddings), and this
# guard's own tree (scripts/ and the worker tests name the markers to
# test for them).
GOVERNED_FILES = {
    "ai-workers/worker/face_engine.py",
    "ai-workers/worker/identity.py",
    "ai-workers/worker/control.py",
    "ai-workers/worker/pipeline.py",
}
GOVERNED_PREFIXES = ("ai-workers/worker/persons/", "ai-workers/tests/", "backend/", "scripts/")
SOURCE_SUFFIXES = (".py", ".go", ".dart")
# Markers that only appear in code performing face identification.
FACE_MARKER = re.compile(
    r"auraface|arcface|scrfd|yunet|sface|face_embedding|faceembedder|face_engine|recognize_face|identify_face",
    re.I,
)


def _governed(path: str) -> bool:
    return path in GOVERNED_FILES or path.startswith(GOVERNED_PREFIXES)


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


def bad_content(path: str) -> str:
    """Face-identification code outside the governed registry path."""
    if _governed(path) or not path.endswith(SOURCE_SUFFIXES):
        return ""
    try:
        text = Path(path).read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return ""  # named but not readable here (e.g. --files dry runs): path rules still apply
    if FACE_MARKER.search(text):
        return "face identification outside the governed registry path (worker/persons/ + sealed backend embeddings only)"
    return ""


def main() -> int:
    if len(sys.argv) > 2 and sys.argv[1] == "--files":
        files = sys.argv[2:]
    else:
        files = subprocess.check_output(["git", "ls-files"], text=True).splitlines()
    problems = []
    for f in files:
        why = bad(f) or bad_content(f)
        if why:
            problems.append((f, why))
    for f, why in problems:
        print("BIOMETRIC: %s: %s" % (f, why))
    if problems:
        return 1
    print("ok: no biometric material tracked (%d files checked)" % len(files))
    return 0


if __name__ == "__main__":
    sys.exit(main())
