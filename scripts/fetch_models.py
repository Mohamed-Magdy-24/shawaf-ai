#!/usr/bin/env python3
"""Downloads the optional pretrained detectors into SHAWAF_MODELS_DIR (default ./models) and checks each file's SHA-256.

    python3 scripts/fetch_models.py [--dir models]

Nothing here is stored in git. Licences are listed in docs/third_party/.
"""
import argparse
import hashlib
import os
import sys
import urllib.request

BASE = "https://huggingface.co/infra-intelligence/ppe-rfdetr-small/resolve/main/"
FILES = {  # path under the models dir -> (url, sha256)
    "ppe-rfdetr-small/ppe_rfdetr_small_v1.onnx": (BASE + "ppe_rfdetr_small_v1.onnx", "bda7b9bc61290d315ad37fb272e50b0c97d37cd678b6083a77fa662f3ab45670"),
    "ppe-rfdetr-small/ppe_head_cls_v1.onnx": (BASE + "ppe_head_cls_v1.onnx", "a741e51e698a02d1611cd86bf7cbc0badc1784e0ac607791f124c5d203048c38"),
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=os.getenv("SHAWAF_MODELS_DIR") or "models")
    a = ap.parse_args()
    bad = 0
    for rel, (url, want) in FILES.items():
        dest = os.path.join(a.dir, rel)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        if not (os.path.isfile(dest) and sha256(dest) == want):
            print("downloading", rel)
            tmp = dest + ".part"
            urllib.request.urlretrieve(url, tmp)
            if sha256(tmp) != want:
                os.remove(tmp)
                print("CHECKSUM MISMATCH, file removed:", rel)
                bad += 1
                continue
            os.replace(tmp, dest)
        print("ok", rel)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
