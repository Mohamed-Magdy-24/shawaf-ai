#!/usr/bin/env python3
"""Set the one project version everywhere:  python3 scripts/set_version.py 0.3.0
Updates VERSION, mobile-app/pubspec.yaml and mobile-app/lib/core/app_version.dart.
Then commit and tag it:  git tag v0.3.0  (the release workflow checks the tag matches VERSION)."""
import os, re, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
v = sys.argv[1] if len(sys.argv) > 1 else ""
if not re.fullmatch(r"\d+\.\d+\.\d+", v):
    sys.exit("usage: set_version.py MAJOR.MINOR.PATCH  (for example 0.3.0)")
open(os.path.join(root, "VERSION"), "w").write(v + "\n")
p = os.path.join(root, "mobile-app", "pubspec.yaml")
s = open(p).read()
s = re.sub(r"(?m)^version: .*$", f"version: {v}+1", s, count=1)
open(p, "w").write(s)
p = os.path.join(root, "mobile-app", "lib", "core", "app_version.dart")
s = open(p).read()
s = re.sub(r"appVersion = '[^']*'", f"appVersion = '{v}'", s)
open(p, "w").write(s)
print("version set to", v)
