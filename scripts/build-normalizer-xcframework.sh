#!/bin/bash
# Headers are not shipped: the C declarations live in Packages/EMANativeCore/Sources/CEMACore/include/ema_normalizer.h.
# Builds Packages/EMANativeCore/Vendor/CEMANormalizer.xcframework from Native/EMANormalizerFFI.
# Requires macOS, Xcode and rustup. Toolchain and targets are pinned in rust-toolchain.toml;
# crate versions are pinned in Cargo.lock (normalizer-tr d0bc1bc, same revision as normalizer.wasm).
set -euo pipefail
cd "$(dirname "$0")/.."
crate=Native/EMANormalizerFFI
out=Packages/EMANativeCore/Vendor
# Use a rustup-managed toolchain (a Homebrew rust on the runner has no iOS targets).
if ! command -v rustup >/dev/null 2>&1 && [[ ! -x "$HOME/.cargo/bin/rustup" ]]; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain none
fi
export PATH="$HOME/.cargo/bin:$PATH"
rustup toolchain install 1.99.0 --profile minimal \
  -t aarch64-apple-ios -t aarch64-apple-ios-sim -t x86_64-apple-ios
export RUSTUP_TOOLCHAIN=1.99.0
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CARGO_INCREMENTAL=0
export SOURCE_DATE_EPOCH=1700000000
export RUSTFLAGS="--remap-path-prefix=$PWD=/ema --remap-path-prefix=$HOME=/home"
for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios; do
  cargo build --locked --release --lib --manifest-path "$crate/Cargo.toml" --target "$target"
done
lib=libema_normalizer_ffi.a
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/device" "$work/simulator"
cp "$crate/target/aarch64-apple-ios/release/$lib" "$work/device/$lib"
lipo -create "$crate/target/aarch64-apple-ios-sim/release/$lib" "$crate/target/x86_64-apple-ios/release/$lib" -output "$work/simulator/$lib"
rm -rf "$out/CEMANormalizer.xcframework"; mkdir -p "$out"
xcodebuild -create-xcframework \
  -library "$work/device/$lib" \
  -library "$work/simulator/$lib" \
  -output "$out/CEMANormalizer.xcframework"
lipo -info "$out"/CEMANormalizer.xcframework/*/$lib
find "$out/CEMANormalizer.xcframework" -name '*.a' -exec shasum -a 256 {} \; | sed "s#$PWD/##" > "$out/CEMANormalizer.sha256"
cat "$out/CEMANormalizer.sha256"
