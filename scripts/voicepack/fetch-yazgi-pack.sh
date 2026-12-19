#!/bin/bash
# Downloads the pinned Yazgı-TTS-1 INT8 pack (scripts/voicepack/yazgi-pack.json) and verifies every size and SHA-256.
# Used by the Linux Swift tests (YAZGI_PACK_DIR). Usage: scripts/voicepack/fetch-yazgi-pack.sh <output_dir>
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${1:?output directory}"
mkdir -p "$out"
python3 - "$out" <<'PY'
import hashlib, json, sys, urllib.request
from pathlib import Path
out = Path(sys.argv[1]); pack = json.loads(Path("scripts/voicepack/yazgi-pack.json").read_text())
for f in pack["files"]:
    target = out / f["name"]
    if not (target.is_file() and target.stat().st_size == f["bytes"] and hashlib.sha256(target.read_bytes()).hexdigest() == f["sha256"]):
        with urllib.request.urlopen(f'{pack["primary_url"]}/{f["remote"]}', timeout=120) as r: target.write_bytes(r.read())
    data = target.read_bytes()
    assert len(data) == f["bytes"] and hashlib.sha256(data).hexdigest() == f["sha256"], f"{f['name']}: size/SHA-256 mismatch"
    print(f["name"], f["bytes"], "ok")
PY
