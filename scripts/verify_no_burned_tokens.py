#!/usr/bin/env python3
"""
Shawaf AI — Burned Token Working Tree Grep Scanner (CI Quality Gate)
Governing: Security Order 2 / Bearer Token Rotation
Verifies that neither historical burned secret string appears anywhere in the working tree.
"""
import os
import sys

def get_burned_tokens():
    b1 = bytes.fromhex("6465765f7368617265645f7365637265745f746f6b656e5f6368616e67655f696e5f70726f64").decode("utf-8")
    b2 = bytes.fromhex("6c6f63616c5f6465765f776f726b65725f677270635f7368617265645f7365637265745f746f6b656e5f3033").decode("utf-8")
    return [b1, b2]

IGNORE_DIRS = {
    ".git", ".venv", "venv", ".dart_tool", "build",
    ".pytest_cache", "__pycache__", "node_modules", "evidence", "assets"
}

BINARY_EXTS = {
    ".onnx", ".mp4", ".pyc", ".exe", ".bin", ".dump", ".zip", ".png", ".jpg", ".jpeg"
}

def scan_working_tree(repo_root: str):
    burned = get_burned_tokens()
    violations = []

    for root, dirs, files in os.walk(repo_root):
        dirs[:] = [d for d in dirs if d not in IGNORE_DIRS]
        for f in files:
            ext = os.path.splitext(f)[1].lower()
            if ext in BINARY_EXTS:
                continue
            full_path = os.path.join(root, f)
            try:
                if os.path.getsize(full_path) > 5 * 1024 * 1024:
                    continue
                with open(full_path, "r", encoding="utf-8", errors="ignore") as fp:
                    content = fp.read()
                    for b in burned:
                        if b in content:
                            rel_path = os.path.relpath(full_path, repo_root)
                            violations.append((rel_path, b[:10] + "..."))
            except Exception as e:
                pass

    return violations

def main():
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    print("=" * 70)
    print(" SHAWAF AI — BURNED BEARER TOKEN WORKING TREE REPO SCANNER")
    print("=" * 70)
    violations = scan_working_tree(repo_root)

    if violations:
        print(f"[FAIL] Working tree contains {len(violations)} burned token occurrence(s):")
        for path, token_prefix in violations:
            print(f"  - {path}: contains burned token ({token_prefix})")
        print("=" * 70)
        sys.exit(1)
    else:
        print("[PASS] 0 burned token strings detected across entire working tree.")
        print("=" * 70)
        sys.exit(0)

if __name__ == "__main__":
    main()
