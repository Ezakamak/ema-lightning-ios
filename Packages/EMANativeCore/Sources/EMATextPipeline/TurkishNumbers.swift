// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Python string methods the ported front ends depend on, with Python's meaning.
enum PyText {
    /// str.isspace, also what str.split, str.strip and the `\s` of `re` use.
    static func isSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value { case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true; default: return false }
    }
    static func split(_ s: String) -> [String] { s.unicodeScalars.split(whereSeparator: isSpace).map { String(String.UnicodeScalarView($0)) } }
    static func strip(_ s: String, _ drop: (Unicode.Scalar) -> Bool = isSpace) -> String { lstrip(rstrip(s, drop), drop) }
    static func lstrip(_ s: String, _ drop: (Unicode.Scalar) -> Bool = isSpace) -> String { String(String.UnicodeScalarView(s.unicodeScalars.drop(while: drop))) }
    static func rstrip(_ s: String, _ drop: (Unicode.Scalar) -> Bool = isSpace) -> String {
        var v = s.unicodeScalars
        while let last = v.last, drop(last) { v.removeLast() }
        return String(v)
    }
    static func isAlpha(_ s: Unicode.Scalar) -> Bool { Unicode.Scalar.isLetter(s) }
    static func isAlnum(_ s: Unicode.Scalar) -> Bool { Unicode.Scalar.isLetter(s) || Unicode.Scalar.isNumber(s) }
    static func isUpper(_ s: Unicode.Scalar) -> Bool { s.properties.isUppercase }
    /// str.islower / str.isupper of a word: some cased character, and none of the other case.
    static func isLowerWord(_ s: String) -> Bool { var any = false; for c in s.unicodeScalars { if c.properties.isUppercase { return false }; any = any || c.properties.isLowercase }; return any }
    static func isUpperWord(_ s: String) -> Bool { var any = false; for c in s.unicodeScalars { if c.properties.isLowercase { return false }; any = any || c.properties.isUppercase }; return any }

    /// Lower case with the Turkish i rules: I → ı, İ → i.
    static func trLower(_ text: String) -> String {
        var v = String.UnicodeScalarView()
        for s in text.unicodeScalars { v.append(s == "I" ? "ı" : s == "İ" ? "i" : s) }
        var out = String.UnicodeScalarView()
        for s in String(v).lowercased().unicodeScalars { if s == "\u{307}", out.last == "i" { continue }; out.append(s) }
        return String(out)
    }
    static func trUpper(_ text: String) -> String {
        var v = String.UnicodeScalarView()
        for s in text.unicodeScalars { v.append(s == "i" ? "İ" : s == "ı" ? "I" : s) }
        return String(v).uppercased()
    }
    static func trCapitalize(_ word: String) -> String { word.isEmpty ? word : trUpper(String(word.prefix(1))) + word.dropFirst() }
    /// At least two letters, all of them capitals.
    static func isAllCaps(_ word: String) -> Bool { let l = word.unicodeScalars.filter(isAlpha); return l.count >= 2 && l.allSatisfy(isUpper) }
    /// Decimal digits of any script as 0…9.
    static func digits(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.compactMap { c in
            c.isASCII ? c : c.properties.numericType == .decimal ? c.properties.numericValue.flatMap { Unicode.Scalar(48 + Int($0)) } : c }))
    }
    static func isDecimal(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal } }
}

/// Number readings shared by the front ends of Ahenk Cep and Neo Axion Nano. Numbers come as digit strings of any length.
enum TurkishNumbers {
    static let ones = ["sıfır", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz"]
    static let tens = ["", "on", "yirmi", "otuz", "kırk", "elli", "altmış", "yetmiş", "seksen", "doksan"]
    static let scales = [(18, "kentilyon"), (15, "katrilyon"), (12, "trilyon"), (9, "milyar"), (6, "milyon"), (3, "bin")]

    static func belowThousand(_ n: Int) -> [String] {
        var w: [String] = []
        if n >= 100 { if n >= 200 { w.append(ones[n / 100]) }; w.append("yüz") }
        if n % 100 >= 10 { w.append(tens[n % 100 / 10]) }
        if n % 10 > 0 { w.append(ones[n % 10]) }
        return w
    }
    static func trimmed(_ digits: String) -> String { String(PyText.digits(digits).drop { $0 == "0" }) }

    /// "1923" → "bin dokuz yüz yirmi üç". Up to 21 digits; longer ones digit by digit.
    static func cardinal(_ digits: String) -> String {
        let d = trimmed(digits)
        if d.isEmpty { return ones[0] }
        if d.count > 21 { return oneByOne(d) }
        var w: [String] = [], rest = Substring(d)
        for (power, name) in scales where rest.count > power {
            let n = Int(rest.dropLast(power))!
            rest = rest.suffix(power)
            if n > 0 { if !(power == 3 && n == 1) { w += belowThousand(n) }; w.append(name) }
        }
        return (w + belowThousand(Int(rest)!)).joined(separator: " ")
    }
    static func cardinal(_ n: Int) -> String { cardinal(String(n)) }
    /// "054" → "sıfır beş dört"
    static func oneByOne(_ digits: String) -> String { PyText.digits(digits).compactMap { $0.wholeNumberValue }.map { ones[$0] }.joined(separator: " ") }
    /// "05" → "sıfır beş"
    static func group(_ digits: String) -> String {
        let d = PyText.digits(digits), rest = d.drop { $0 == "0" }
        return ([String](repeating: ones[0], count: d.count - rest.count) + (rest.isEmpty ? [] : [cardinal(String(rest))])).joined(separator: " ")
    }
}
