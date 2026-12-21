#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Download the pinned Enpe AI "Turbo6" voice pack into a folder and verify every file's size and SHA-256. The pins are
read from App/Infrastructure/VoicePack.swift (`enpeTurbo6`), so this script downloads exactly what the app downloads.
No token or credential is used. Usage: fetch_enpe.py [--dest DIR]"""
import argparse, hashlib, re, sys, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

def pins():
    swift = (ROOT / "App/Infrastructure/VoicePack.swift").read_text()
    block = swift[swift.index("static let enpeTurbo6"):]
    block = block[:block.index("consentLines")]
    folder = re.search(r'remoteFolder: URL\(string: "([^"]+)"\)', block).group(1)
    files = [(m.group(1), int(m.group(2).replace("_", "")), m.group(3))
             for m in re.finditer(r'VoicePackFile\(name: "([^"]+)", bytes: ([0-9_]+), sha256: "([0-9a-f]{64})"\)', block)]
    if not files: sys.exit("HATA: VoicePack.swift içinde Enpe dosyaları bulunamadı")
    return folder, files

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default=str(ROOT / "build/enpe-pack"))
    dest = Path(ap.parse_args().dest); dest.mkdir(parents=True, exist_ok=True)
    folder, files = pins()
    for name, size, digest in files:
        path = dest / name
        if path.exists() and path.stat().st_size == size and sha256(path) == digest:
            print(name, "var (doğrulandı)"); continue
        tmp = path.with_suffix(path.suffix + ".part")
        with urllib.request.urlopen(f"{folder}/{name}", timeout=300) as r, open(tmp, "wb") as out:
            while chunk := r.read(1 << 20):
                out.write(chunk)
        if tmp.stat().st_size != size or sha256(tmp) != digest:
            tmp.unlink(missing_ok=True)
            sys.exit(f"HATA: {name} beklenen boyut/SHA-256 ile eşleşmiyor")
        tmp.replace(path)
        print(name, "indirildi (doğrulandı)")
    print("Tamam:", dest)

if __name__ == "__main__":
    main()
