#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Offline consistency check: the Antalia pack pinned in App/Infrastructure/VoicePack.swift must carry exactly the revision,
remote paths, sizes and SHA-256 values of scripts/voicepack/antalia-pack.json, and every bundled file the app needs for it
(engine, worker, frontend, licence texts) must exist. Exit code != 0 on any difference."""
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
pack = json.loads((Path(__file__).with_name("antalia-pack.json")).read_text())
swift = (ROOT / "App/Infrastructure/VoicePack.swift").read_text()
block = swift[swift.index("static let antalia2Mini"):]
block = block[:block.index("consentLines")] if "consentLines" in block else block
errors = []
if pack["primary_url"] not in block or pack["fallback_url"] not in block:
    errors.append("remoteFolder revision/URL differs from antalia-pack.json")
found = {m.group(1): (int(m.group(2).replace("_", "")), m.group(3), m.group(4))
         for m in re.finditer(r'VoicePackFile\(name: "([^"]+)", bytes: ([0-9_]+), sha256: "([0-9a-f]{64})"(?:, remotePath: "([^"]+)")?\)', block)}
# regex group 4 is optional; rebuild remote path map
remote = {m.group(1): m.group(4) for m in re.finditer(r'VoicePackFile\(name: "([^"]+)", bytes: ([0-9_]+), sha256: "([0-9a-f]{64})"(?:, remotePath: "([^"]+)")?\)', block)}
want = {f["name"]: f for f in pack["files"]}
if set(found) != set(want):
    errors.append(f"file name sets differ: swift={sorted(found)} json={sorted(want)}")
for name, f in want.items():
    if name in found:
        size, digest, _ = found[name]
        if size != f["bytes"]: errors.append(f"{name}: size {size} != {f['bytes']}")
        if digest != f["sha256"]: errors.append(f"{name}: sha256 differs")
        if (remote[name] or name) != f["remote"]: errors.append(f"{name}: remote path {remote[name]!r} != {f['remote']!r}")
for rel in ["App/Resources/EMA/alt/antalia-engine.js", "App/Resources/EMA/alt/antalia-frontend.js", "App/Resources/EMA/alt/antalia-pipeline.js",
            "App/Resources/EMA/alt/antalia-worker.js", "App/Resources/EMA/licenses/antalia-mini-LICENSE",
            "App/Resources/EMA/licenses/antalia-mini-NOTICE.md", "App/Resources/EMA/licenses/antalia-mini-model-card.md"]:
    if not (ROOT / rel).is_file(): errors.append(f"missing bundled file {rel}")
total = sum(f["bytes"] for f in pack["files"])
print(f"Antalia paketi: {len(want)} dosya, {total} bayt ({total/1e6:.1f} MB)")
if errors:
    print("\n".join("HATA: " + e for e in errors)); sys.exit(1)
print("VoicePack.swift antalia-pack.json ile eşleşiyor.")
