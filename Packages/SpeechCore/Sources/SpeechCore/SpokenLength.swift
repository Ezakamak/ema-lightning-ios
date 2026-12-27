// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How long a text takes to say, counted in letters of ordinary prose. A digit is a word of its own ("7" is "yedi"), a capital in an
/// abbreviation is a syllable, and the voices pause at a comma and at the end of a sentence.
///
/// The weights come from 36 sentences spoken by EMA, Enpe AI and Antalia: with them a length is off by 8 % on average, with plain
/// character counts by 22 %. Never smaller than the number of characters.
public enum SpokenLength {
    public static func of<S: StringProtocol>(_ text: S) -> Int {
        var total = 0, before: Character = " ", index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            total += weight(of: character, before: before, after: index < text.endIndex ? text[index] : " ")
            before = character
        }
        return total
    }

    static func weight(of character: Character, before: Character, after: Character) -> Int {
        if let ascii = character.asciiValue {
            switch ascii {
            case 48...57: return 5                                             // 0…9
            case 37: return 3                                                  // %
            case 33, 44, 46, 58, 59, 63: return after.isWhitespace ? 3 : 1     // ! , . : ; ?
            case 65...90: return before.isUppercase || after.isUppercase ? 2 : 1
            default: return 1
            }
        }
        if character == "…" { return after.isWhitespace ? 3 : 1 }
        return character.isUppercase && (before.isUppercase || after.isUppercase) ? 2 : 1
    }
}
