// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text side of Ahenk Cep: trnorm, then EMA Lightning's own alphabet step and chunks (`site/py/ahenk_front.py` of ahenk-turkish-tts).
public enum AhenkFrontend {
    /// The letters the model reads.
    public static func modelText(_ text: String, vocab: Set<Unicode.Scalar>) -> String {
        let spoken = Frontend.unsafe.replace(AhenkNormalizer.normalize(text), with: " ")
        return Frontend.alphabet(spoken, vocab: vocab)
    }

    private static let sentenceEnd = PyRegex.make("(?<=[.!?])\\s+")
    /// Sentences of `modelText`, for chunks that are cut again.
    public static func sentences(_ modelText: String) -> [String] { sentenceEnd.split(modelText).filter { !$0.isEmpty } }
}
