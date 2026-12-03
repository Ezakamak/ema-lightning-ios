// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Mirrors `readUppercaseWords` in text-preparation.js. All-capital Turkish words (ANKARA,
/// MERHABA) are given ordinary casing so the normalizer reads them as words; acronyms that are
/// not pronounceable under Turkish syllable rules (TBMM, ABD, HTML) stay capitalised and are
/// spelled out by the normalizer. This is a heuristic, documented in docs/NATIVE-ENGINE.md.
public enum UppercaseReading {
    static let vowels = Set("aeıioöuüâîû".unicodeScalars)
    static let onsets: Set<String> = ["bl","br","dr","fl","fr","gl","gr","kl","kr","pl","pr","sk","sl","sm","sn","sp","st","tr","şp","şt"]
    static let codas: Set<String> = ["ft","hç","ks","lç","lf","lk","lm","lp","ls","lt","nç","nd","nf","ng","nk","ns","nt","ps","rç","rd","rf","rg","rk","rm","rp","rs","rş","rt","sk","st","şk","şt","ym","yn","yt"]
    static let spelled: Set<String> = ["AB","ABD","AI","AK","API","BM","CEO","CFO","CTO","CPU","GPU","İTÜ","İÜ","OK","UI","UX","TV"]
    static let wordLike: Set<String> = ["YÖK","MİT","TOKİ","ODTÜ"]
    private static let roman = JSRegex("^[IVXLCDM]+$")
    private static let turkishLatin = JSRegex("^[A-ZÇĞİÖŞÜÂÎÛ]+$")
    private static let token = JSRegex("(?<![\\p{L}\\p{N}_])\\p{Lu}{2,}(?![\\p{L}\\p{N}_])")
    private static let anyWord = JSRegex("(?<![\\p{L}\\p{N}_])\\p{L}{2,}(?![\\p{L}\\p{N}_])")

    static func pronounceable(_ word: String) -> Bool {
        let chars = Array(word.unicodeScalars)
        let isVowel = chars.map { vowels.contains($0) }
        guard let first = isVowel.firstIndex(of: true), let last = isVowel.lastIndex(of: true) else { return false }
        func pair(_ a: Int) -> String { String(String.UnicodeScalarView([chars[a], chars[a + 1]])) }
        if first > 2 || (first == 2 && !onsets.contains(pair(0))) { return false }
        let tail = chars.count - 1 - last
        if tail > 2 || (tail == 2 && !codas.contains(pair(last + 1))) { return false }
        var run = 0
        for i in first...last { run = isVowel[i] ? 0 : run + 1; if run > 3 { return false } }
        return true
    }

    public static func apply(_ text: String) -> String {
        let all = anyWord.matches(text).map(\.value)
        let caps = all.filter { $0 == $0.trUppercased() && $0 != $0.trLowercased() }
        let shouted = caps.count >= 2 && caps.count * 2 >= all.count
        let utf16 = Array(text.utf16)
        return token.replace(text) { m in
            let word = m.value
            let at = m.location
            if at >= 2, utf16[at - 1] == 0x27 || utf16[at - 1] == 0x2019,
               let prev = Unicode.Scalar(utf16[at - 2]), Unicode.Scalar.isLetter(prev) {
                return word.trLowercased()
            }
            if !turkishLatin.test(word) || roman.test(word) || spelled.contains(word) { return word }
            let lower = word.trLowercased()
            let asWord = wordLike.contains(word) || (pronounceable(lower) && (word.unicodeScalars.count >= 4 || shouted))
            guard asWord, let head = word.unicodeScalars.first else { return word }
            return String(Character(head)) + String(String.UnicodeScalarView(lower.unicodeScalars.dropFirst()))
        }
    }
}
