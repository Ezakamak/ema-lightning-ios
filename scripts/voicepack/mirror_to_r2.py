#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Copies the downloaded files of voices-pack.json (build/five, fetch_voices.py) to the R2 bucket behind models.ekatech.net, byte for byte. The app asks
Hugging Face first and this mirror only when that fails. Needs CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN (R2 write). Files that are there
with the right size are left alone; afterwards every file is read back from the public address and its SHA-256 compared.
Usage: mirror_to_r2.py [--check]   (--check only reads back)"""
import hashlib, json, os, sys, urllib.parse, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUCKET = "ekatech-voice-models"

def public(url, method="GET"): return urllib.request.urlopen(urllib.request.Request(url, method=method, headers={"User-Agent": "ema-voice-pack-mirror"}), timeout=600)
def is_there(url, size):
    try: return int(public(url, "HEAD").headers["Content-Length"]) == size
    except OSError: return False

wrong = 0
for pack in json.loads(Path(__file__).with_name("voices-pack.json").read_text())["packs"]:
    for f in pack["files"]:
        if "bundled" in f: continue
        url = f"{pack['fallback_url']}/{f.get('remote', f['name'])}"
        if "--check" not in sys.argv and not is_there(url, f["bytes"]):
            data = (ROOT / "build/five" / pack["folder"] / f["name"]).read_bytes()
            assert len(data) == f["bytes"] and hashlib.sha256(data).hexdigest() == f["sha256"], f["name"]
            key = urllib.parse.quote(urllib.parse.urlparse(url).path.lstrip("/"), safe="/")
            request = urllib.request.Request(f"https://api.cloudflare.com/client/v4/accounts/{os.environ['CLOUDFLARE_ACCOUNT_ID']}/r2/buckets/{BUCKET}/objects/{key}", data=data, method="PUT",
                                             headers={"Authorization": f"Bearer {os.environ['CLOUDFLARE_API_TOKEN']}", "Content-Type": "application/octet-stream"})
            urllib.request.urlopen(request, timeout=900).read()
        try: ok = hashlib.sha256(public(url).read()).hexdigest() == f["sha256"]
        except OSError as error: ok = False; print(error, file=sys.stderr)
        wrong += not ok; print("ok  " if ok else "EKSİK", url)
sys.exit(1 if wrong else 0)
