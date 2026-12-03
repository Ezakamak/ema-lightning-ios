#!/bin/bash
# Downloads the official Microsoft.ML.OnnxRuntime 1.30.0 NuGet package (MIT) from api.nuget.org,
# verifies its pinned SHA-256 and extracts onnxruntime.xcframework (iOS device + simulator).
# Same ONNX Runtime version as the bundled onnxruntime-web 1.30.0 (docs/DEPENDENCIES.md).
set -euo pipefail
cd "$(dirname "$0")/.."
version=1.30.0
sha256=30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2
out=Packages/EMANativeCore/Vendor
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
curl --fail --silent --show-error --location -o "$work/ort.nupkg" \
  "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$version/microsoft.ml.onnxruntime.$version.nupkg"
echo "$sha256  $work/ort.nupkg" | shasum -a 256 -c - >/dev/null || { echo "ONNX Runtime package checksum mismatch" >&2; exit 1; }
mkdir -p "$out"; rm -rf "$out/onnxruntime.xcframework"
unzip -q -o "$work/ort.nupkg" 'runtimes/ios/native/onnxruntime.xcframework.zip' -d "$work"
unzip -q "$work/runtimes/ios/native/onnxruntime.xcframework.zip" -d "$out"
# Only the iOS device and simulator slices are used; Mac Catalyst is not a supported target.
rm -rf "$out"/onnxruntime.xcframework/ios-arm64_x86_64-maccatalyst
python3 - "$out/onnxruntime.xcframework/Info.plist" <<'PY'
import plistlib, sys
path = sys.argv[1]
plist = plistlib.load(open(path, 'rb'))
plist['AvailableLibraries'] = [l for l in plist['AvailableLibraries'] if 'maccatalyst' not in l['LibraryIdentifier']]
plistlib.dump(plist, open(path, 'wb'))
PY
find "$out/onnxruntime.xcframework" -name onnxruntime -type f -exec shasum -a 256 {} \;
