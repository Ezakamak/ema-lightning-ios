// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore

/// Bridge to the Rust normalizer-tr C ABI (Native/EMANormalizerFFI). Same revision and the same
/// "fallback" ambiguity policy as the bundled normalizer.wasm. Input is copied, output is owned by
/// Rust until released with `ema_normalizer_free`, which happens before this function returns.
public enum NativeNormalizer {
    public static var isAvailable: Bool { ema_normalizer_prepare() == 0 }

    /// Matches normalizer.wasm: input the normalizer rejects is returned unchanged.
    public static func normalize(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard bytes.count <= ema_normalizer_max_input_bytes() else { return text }
        var out: UnsafeMutablePointer<UInt8>?
        var length = 0
        let status = bytes.withUnsafeBufferPointer { ema_normalize($0.baseAddress, bytes.count, &out, &length) }
        defer { ema_normalizer_free(out, length) }
        guard status == 0 else { return text }
        guard let out, length > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: out, count: length), as: UTF8.self)
    }
}
