#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Downloads the packs of scripts/voicepack/voices-pack.json (Enpe Studio, Neo Axion Nano, Seda, Ahenk Cep, Okur) into build/five/<name> and verifies size
and SHA-256 of every file: the same files the app downloads. No token is used. Usage: fetch_voices.py [--dest DIR] [name ...]"""
import argparse, hashlib, json, sys, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

def right(path, f):
    if not path.exists() or path.stat().st_size != f["bytes"]: return False
    h = hashlib.sha256()
    with open(path, "rb") as r:
        while chunk := r.read(1 << 20): h.update(chunk)
    return h.hexdigest() == f["sha256"]

ap = argparse.ArgumentParser()
ap.add_argument("--dest", default=str(ROOT / "build/five")); ap.add_argument("names", nargs="*")
args = ap.parse_args()
for pack in json.loads(Path(__file__).with_name("voices-pack.json").read_text())["packs"]:
    if args.names and pack["folder"] not in args.names: continue
    folder = Path(args.dest) / pack["folder"]; folder.mkdir(parents=True, exist_ok=True)
    for f in pack["files"]:
        path = folder / f["name"]
        if right(path, f): print(pack["folder"], f["name"], "var"); continue
        if "bundled" in f: path.write_bytes((ROOT / f["bundled"]).read_bytes()); assert right(path, f), f["bundled"]; print(pack["folder"], f["name"], "uygulamadan"); continue
        for base in [pack["primary_url"], pack.get("fallback_url")]:
            if base is None: continue
            try:
                # The default client name of Python is refused by some hosts.
                with urllib.request.urlopen(urllib.request.Request(f"{base}/{f.get('remote', f['name'])}", headers={"User-Agent": "ema-voice-pack-fetch"}), timeout=300) as r, open(path, "wb") as out:
                    while chunk := r.read(1 << 20): out.write(chunk)
            except OSError as error: print(f"{base}: {error}", file=sys.stderr); continue
            if right(path, f): print(pack["folder"], f["name"], "indirildi"); break
        else: path.unlink(missing_ok=True); sys.exit(f"HATA: {pack['folder']}/{f['name']} indirilemedi ya da beklenen boyut/SHA-256 ile eşleşmiyor")
