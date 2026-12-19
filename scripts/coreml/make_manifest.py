#!/usr/bin/env python3
"""Writes coreml-manifest.json next to the converted Enpe Core ML packages.

The app (EnpePackManifest in SpeechCore) reads it to detect missing, truncated or altered model files: sizes are compared on every start,
SHA-256 once per manifest. The manifest lists every file below encoder/decoder/vocos.mlpackage (relative path, size, SHA-256) and nothing else.

    python3 make_manifest.py PACK_DIR
"""
import hashlib, json, os, sys

PACKAGES = ("encoder", "decoder", "vocos")
NAME = "coreml-manifest.json"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def build(pack):
    files = []
    for name in PACKAGES:
        root = os.path.join(pack, f"{name}.mlpackage")
        if not os.path.isdir(root): raise SystemExit(f"missing package: {root}")
        for folder, _, names in os.walk(root):
            for n in sorted(names):
                if n == ".DS_Store": continue
                full = os.path.join(folder, n)
                files.append({"path": os.path.relpath(full, pack).replace(os.sep, "/"), "size": os.path.getsize(full), "sha256": sha256(full)})
    if not files: raise SystemExit("no files found")
    files.sort(key=lambda e: e["path"])
    return {"schema": 1, "files": files}


def fingerprint(manifest):
    """Same value as EnpePackManifest.fingerprint (SHA-256 over the sorted "path:size:sha256" lines)."""
    lines = "\n".join(f"{e['path']}:{e['size']}:{e['sha256']}" for e in sorted(manifest["files"], key=lambda e: e["path"]))
    return hashlib.sha256(lines.encode()).hexdigest()


def main():
    if len(sys.argv) != 2: raise SystemExit(__doc__)
    pack = sys.argv[1]
    manifest = build(pack)
    with open(os.path.join(pack, NAME), "w") as f: json.dump(manifest, f, indent=1)
    total = sum(e["size"] for e in manifest["files"])
    print(f"{NAME}: {len(manifest['files'])} files, {total / 1e6:.1f} MB, fingerprint {fingerprint(manifest)[:16]}")


if __name__ == "__main__": main()
