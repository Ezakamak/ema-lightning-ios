// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Mirrors `bareSuffixEnd` in text-preparation.js: Turkish inflection written without an apostrophe
/// (maillerime, podcastleri, PDFler). Only a complete chain of nominal endings that keeps vowel harmony is
/// accepted, so "AppleStore", "pineapple" or "officer" never match.
enum BareSuffix {
    private static let ending = "(?:[yn]?[ıiuüae]|n?[dt][ae]n?|n?[ıiuü]n|y?l[ae]|n?c[ae])"
    private static let pattern = JSRegex("^(?:l[ıiuü]|s[ıiuü]z|[cç][ıiuü])?(?:l[ae]r)?(?:s?[ıiuü]|[ıiuü]?[mn](?:[ıiuü]z)?)?"
        + ending + "?(?:ki(?:ler)?(?:n?[ıiae]|n?den?|n?in|yle|le)?)?(?:y?[dt][ıiuü](?:m|n|k|l[ae]r)?|y?m[ıiuü]ş|y?s[ae][mnk]?|[dt][ıiuü]r)?\\z")
    /// These stems plus an ending are other real words (geminin = "of the ship", wave); they need an apostrophe.
    private static let apostropheOnly: Set<String> = ["gemini", "wav"]
    private static let front = Set("eiöü".unicodeScalars), vowels = Set("aeıioöuü".unicodeScalars)
    private static let maximumLength = 16

    private static func string(_ s: ArraySlice<Unicode.Scalar>) -> String { String(String.UnicodeScalarView(s)) }
    private static func isUpper(_ s: String) -> Bool { s != s.trLowercased() && s == s.trUppercased() }
    private static func lastVowel(_ s: String) -> Unicode.Scalar? { s.unicodeScalars.last { vowels.contains($0) } }

    /// End index of the suffix that starts at `end`, or nil when the letters there are not a Turkish ending.
    /// `key` is the folded rule word, `word` its NFC spelling.
    static func end(_ chars: [Unicode.Scalar], start: Int, end: Int, word: String, key: String, reading: String) -> Int? {
        var stop = end
        while stop < chars.count, stop - end <= maximumLength, Unicode.Scalar.isLetter(chars[stop]) { stop += 1 }
        guard stop > end, stop - end <= maximumLength,
              !(stop < chars.count && chars[stop].isLetterOrNumberOrUnderscore),
              chars[end - 1] != "_", chars[end - 1].isLetterOrNumberOrUnderscore,
              !apostropheOnly.contains(key) else { return nil }
        let typed = string(chars[end..<stop]), suffix = typed.trLowercased()
        let length = key.unicodeScalars.count, loud = isUpper(string(chars[start..<end]))
        // Short stems collide with Turkish words (ai + le): two letters must be typed as capitals, three
        // letters as capitals unless the rule itself is an acronym (pdfler).
        if length <= 2 && !loud || length == 3 && !loud && !isUpper(word) { return nil }
        if typed != suffix && !(loud && length > 3 && isUpper(typed)) { return nil }
        guard pattern.test(suffix) else { return nil }
        let harmonic = suffix.range(of: "ki").map { String(suffix[..<$0.lowerBound]) } ?? suffix
        let found = harmonic.unicodeScalars.filter { vowels.contains($0) }
        if let first = found.first {
            let isFront = front.contains(first)
            guard found.allSatisfy({ front.contains($0) == isFront }),
                  [lastVowel(key), lastVowel(reading.trLowercased())].contains(where: { $0.map(front.contains) == isFront })
            else { return nil }
        }
        return stop
    }
}
