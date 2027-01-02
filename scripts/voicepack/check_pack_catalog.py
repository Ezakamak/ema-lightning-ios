#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Offline consistency check: the Antalia pack pinned in App/Infrastructure/VoicePack.swift must carry exactly the revision,
remote paths, sizes and SHA-256 values of scripts/voicepack/antalia-pack.json, and every bundled file the app needs for it
(engine, worker, frontend, licence texts) must exist. Exit code != 0 on any difference."""
import hashlib, json, re, sys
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

# Yazgı-TTS-1: pinned INT8 conversion on the project's own host; no Worker, but licence texts must be bundled.
yazgi = json.loads((Path(__file__).with_name("yazgi-pack.json")).read_text())
block = swift[swift.index("static let yazgiTTS1"):]
block = block[:block.index("consentLines")]
if f'remoteFolder: URL(string: "{yazgi["primary_url"]}")' not in block or yazgi["source_revision"] not in yazgi["primary_url"]:
    errors.append("Yazgı remoteFolder differs from yazgi-pack.json or is not pinned to the source revision")
found = {m.group(1): (int(m.group(2).replace("_", "")), m.group(3)) for m in re.finditer(r'VoicePackFile\(name: "([^"]+)", bytes: ([0-9_]+), sha256: "([0-9a-f]{64})"\)', block)}
want = {f["name"]: f for f in yazgi["files"]}
if set(found) != set(want): errors.append(f"Yazgı file sets differ: swift={sorted(found)} json={sorted(want)}")
for name, f in want.items():
    if name in found and found[name] != (f["bytes"], f["sha256"]): errors.append(f"Yazgı {name}: size/sha256 differs")
for rel in ["App/Resources/EMA/licenses/yazgi-tts-1-LICENSE", "App/Resources/EMA/licenses/yazgi-tts-1-NOTICE.md", "App/Resources/EMA/licenses/yazgi-tts-1-model-card.md"]:
    if not (ROOT / rel).is_file(): errors.append(f"missing bundled file {rel}")
print(f"Yazgı paketi: {len(want)} dosya, {sum(f['bytes'] for f in want.values())} bayt")
if errors:
    print("\n".join("HATA: " + e for e in errors)); sys.exit(1)
print("VoicePack.swift yazgi-pack.json ile eşleşiyor.")

# The packs of voices-pack.json: pinned folders, exact files, a licence set each, and one shared vocoder in the two Enpe qualities.
for p in json.loads(Path(__file__).with_name("voices-pack.json").read_text())["packs"]:
    block = swift[swift.index(f"static let {p['swift']} ="):]
    block = block[:block.index("consentLines")]
    if f'remoteFolder: URL(string: "{p["primary_url"]}")' not in block or p["source_revision"] not in p["primary_url"]: errors.append(f"{p['swift']}: remoteFolder differs or is not pinned to the source revision")
    if f'fallbackFolders: [URL(string: "{p["fallback_url"]}")!]' not in block or p["source_revision"] not in p["fallback_url"]: errors.append(f"{p['swift']}: fallback differs")
    found = {m.group(1): (int(m.group(2).replace("_", "")), m.group(3), m.group(4), bool(m.group(5))) for m in
             re.finditer(r'VoicePackFile\(name: "([^"]+)", bytes: ([0-9_]+), sha256: "([0-9a-f]{64})"(?:, remotePath: "([^"]+)")?(, isBundled: true)?\)', block)}
    for f in p["files"]:
        if "bundled" in f and hashlib.sha256((ROOT / f["bundled"]).read_bytes()).hexdigest() != f["sha256"]: errors.append(f"{f['bundled']} is not the pinned file")
    if found != {f["name"]: (f["bytes"], f["sha256"], f.get("remote"), "bundled" in f) for f in p["files"]}: errors.append(f"{p['swift']}: files differ from voices-pack.json")
    if p["folder"] == "studio":
        enpe = swift[swift.index("static let enpeTurbo6"):swift.index("static let antalia2Mini")]
        if found.get("vocos_spec.onnx", (0, "-"))[1] not in enpe: errors.append("Enpe Studio and Turbo6 must share vocos_spec.onnx")
    prefix = {"studio": "enpe-ai-tts", "neo": "neo-axion-nano", "seda": "seda-tts", "ahenk": "ahenk-cep", "okur": "okur-tts"}[p["folder"]]
    for name in ["LICENSE", "NOTICE.md", "model-card.md"]:
        if not (ROOT / f"App/Resources/EMA/licenses/{prefix}-{name}").is_file(): errors.append(f"missing bundled file {prefix}-{name}")
    print(f"{p['folder']}: {len(p['files'])} dosya, {sum(f['bytes'] for f in p['files'])} bayt")
if "Neo Axion Nano — Northeasterly One" not in swift: errors.append("the attribution Neo's licence asks for is missing")
if errors:
    print("\n".join("HATA: " + e for e in errors)); sys.exit(1)
print("VoicePack.swift voices-pack.json ile eşleşiyor.")
