#!/bin/bash
# Linux x64 ONNX Runtime 1.30.0 from the same pinned NuGet package used for iOS (CI/unit tests only).
set -euo pipefail
cd "$(dirname "$0")/.."
version=1.30.0
sha256=30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2
out="${1:-build/ort-linux}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
curl --fail --silent --show-error --location -o "$work/ort.nupkg" \
  "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$version/microsoft.ml.onnxruntime.$version.nupkg"
echo "$sha256  $work/ort.nupkg" | sha256sum -c - >/dev/null
mkdir -p "$out"
unzip -q -o -j "$work/ort.nupkg" 'runtimes/linux-x64/native/libonnxruntime.so' -d "$out"
cp "$out/libonnxruntime.so" "$out/libonnxruntime.so.1"
echo "$out"
