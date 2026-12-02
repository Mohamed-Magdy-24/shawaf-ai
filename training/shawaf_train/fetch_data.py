"""Downloads the public datasets that have a direct link into DATA_ROOT and checks their hashes.

    DATA_ROOT=/data python -m shawaf_train.fetch_data

D-Fire, the PPE set, the hard hat set and the COCO starting weights are fetched here. CigDet comes from Mendeley (hash checked).
IEEE hair net and the Humans in the Loop mask set need a login or a form: download them by hand into DATA_ROOT
(see docs/ai/DATASET_REGISTER.md); prepare.py picks them up when the folder exists.
"""
import os
import shutil
import urllib.request
import zipfile

from shawaf_train.model import sha256_file

HF_SETS = {"ppe": "VincentGOURBIN/ppe-detection", "hardhat": "Voxel51/hard-hat-detection", "dfire": "Stevebirth/fire-ulm-dfire"}
FILES = {
    "yolox_nano.pth": ("https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.pth",
                       "cd28f55fbbc1829f99d9ac9b38a16d259a22889739c8728ea877610201feff7b"),
    "cigdet.zip": ("https://data.mendeley.com/public-files/datasets/6hyrr8typ7/files/24e3327e-155e-4565-ab44-8b45dc6445ee/file_downloaded",
                   "ef2ab181b62e93198654a333ae82b80bf3e08eafcc53e3c865340665936bae41"),
}
DFIRE_ZIP, DFIRE_ZIP_SHA = "dfire_yolo_20261016.zip", "a128a072a0b17dc538c4c6660053fa37a5c29bbf6aef1c3b93885127adf51663"


def get(root: str, name: str, url: str, sha: str) -> str:
    dest = os.path.join(root, name)
    if not (os.path.isfile(dest) and sha256_file(dest) == sha):
        # a browser User-Agent: some dataset hosts (Mendeley) answer urllib's default UA with 403
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"})
        with urllib.request.urlopen(req) as r, open(dest + ".part", "wb") as f:
            shutil.copyfileobj(r, f)
        os.replace(dest + ".part", dest)
    if sha256_file(dest) != sha:
        raise SystemExit(f"checksum mismatch for {name}")
    return dest


def main() -> None:
    from huggingface_hub import snapshot_download
    root = os.environ["DATA_ROOT"]
    os.makedirs(root, exist_ok=True)
    for name, (url, sha) in FILES.items():
        get(root, name, url, sha)
        print("ok", name)
    if not os.path.isdir(os.path.join(root, "CigDet_dataset")):
        with zipfile.ZipFile(os.path.join(root, "cigdet.zip")) as z:
            z.extractall(root)
    for name, repo in HF_SETS.items():
        snapshot_download(repo_id=repo, repo_type="dataset", local_dir=os.path.join(root, name))
        print("ok", repo)
    zpath = os.path.join(root, "dfire", DFIRE_ZIP)
    if sha256_file(zpath) != DFIRE_ZIP_SHA:
        raise SystemExit("D-Fire zip checksum mismatch")
    if not os.path.isdir(os.path.join(root, "dfire_yolo")):
        with zipfile.ZipFile(zpath) as z:
            z.extractall(root)


if __name__ == "__main__":
    main()
