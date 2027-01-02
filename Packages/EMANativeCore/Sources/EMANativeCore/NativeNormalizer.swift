// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore

/// Bridge to the Rust normalizer-tr C ABI (Native/EMANormalizerFFI). Same revision and the same
/// "fallback" ambiguity policy as the bundled normalizer.wasm. Input is copied, output is owned by
/// Rust until released with `ema_normalizer_free`, which happens before this function returns.
public enum NativeNormalizer {
    public static var isAvailable: Bool { ema_normalizer_prepare() == 0 }

    /// Matches normalizer.wasm: input the normalizer rejects is returned unchanged.
    public static func normalize(_ text: String) -> String { run(text, ema_normalize) }

    /// Yazgı-TTS-1 front end: normalizer-tr 0.7.0, "preserve" policy (`frontend.normalize` of the model).
    /// Rejected input is returned unchanged, like `normalize`.
    public static func normalizeYazgi(_ text: String) -> String { run(text, ema_normalize_yazgi) }

    /// Seda: normalizer-tr 0.8.0, "fallback" policy (sedalib's `Synthesizer`).
    public static func normalizeSeda(_ text: String) -> String { run(text, ema_normalize_seda) }

    /// Okur: the letters its model reads (frontend-rs of okur-tts).
    public static func okurLetters(_ text: String) -> String { run(text, ema_okur_letters) }

    private static func run(_ text: String, _ call: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<Int>?) -> Int32) -> String {
        let bytes = Array(text.utf8)
        guard bytes.count <= ema_normalizer_max_input_bytes() else { return text }
        var out: UnsafeMutablePointer<UInt8>?
        var length = 0
        let status = bytes.withUnsafeBufferPointer { call($0.baseAddress, bytes.count, &out, &length) }
        defer { ema_normalizer_free(out, length) }
        guard status == 0 else { return text }
        guard let out, length > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: out, count: length), as: UTF8.self)
    }
}
