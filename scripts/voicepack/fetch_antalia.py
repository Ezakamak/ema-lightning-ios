#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Download the pinned Antalia-2 Mini voice pack (and, with --samples, the model card's reference WAVs) into a folder and
verify every file's size and SHA-256 against scripts/voicepack/antalia-pack.json. Same files, same pins as the app downloads.
No token or credential is used. Usage: fetch_antalia.py [--dest DIR] [--samples]"""
import argparse, hashlib, json, sys, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACK = json.loads((Path(__file__).with_name("antalia-pack.json")).read_text())

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def fetch(url, path, size, digest):
    if path.exists() and path.stat().st_size == size and sha256(path) == digest:
        return "var (doğrulandı)"
    tmp = path.with_suffix(path.suffix + ".part")
    with urllib.request.urlopen(url, timeout=120) as r, open(tmp, "wb") as out:
        while chunk := r.read(1 << 20):
            out.write(chunk)
    if tmp.stat().st_size != size or sha256(tmp) != digest:
        tmp.unlink(missing_ok=True)
        sys.exit(f"HATA: {path.name} beklenen boyut/SHA-256 ile eşleşmiyor ({url})")
    tmp.replace(path)
    return "indirildi (doğrulandı)"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default=str(ROOT / "build/antalia-pack"))
    ap.add_argument("--samples", action="store_true", help="also fetch the reference WAVs + samples.json (tests)")
    args = ap.parse_args()
    dest = Path(args.dest); dest.mkdir(parents=True, exist_ok=True)
    for f in PACK["files"]:
        print(f["name"], fetch(f'{PACK["space"]["url"]}/{f["remote"]}', dest / f["name"], f["bytes"], f["sha256"]))
    if args.samples:
        ref = dest / "reference"; ref.mkdir(exist_ok=True)
        s = PACK["reference_samples"]
        for f in [s["samples_json"], *[{**w, "remote": f'samples/{w["name"]}'} for w in s["wavs"]]]:
            print("reference/" + f["name"], fetch(f'{PACK["model_repo"]["url"]}/{f["remote"]}', ref / f["name"], f["bytes"], f["sha256"]))
    print("Tamam:", dest)

if __name__ == "__main__":
    main()
