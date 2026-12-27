// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Five bars stand for a voice. EMA has the mark of the app; the others are measured on their samples: each bar is a band of tones, from
/// low to high, and says how strong the voice is there compared with the rest of its pack (`scripts/voice-marks.py`).
struct VoiceMark: View {
    let voice: ReadingVoice
    static let ema = [35, 65, 100, 65, 35]
    static let measured: [String: [Int]] = [
        "erkek_1": [100, 28, 28, 28, 100],
        "erkek_2": [64, 64, 73, 100, 82],
        "erkek_3": [82, 55, 46, 73, 73],
        "erkek_4": [91, 37, 64, 64, 91],
        "erkek_5": [46, 82, 82, 91, 28],
        "kadin_1": [73, 91, 37, 37, 64],
        "kadin_2": [28, 73, 91, 82, 55],
        "kadin_3": [55, 46, 100, 46, 37],
        "kadin_4": [37, 100, 55, 55, 46],
        "yazgi-female-01": [49, 100, 38, 38, 38],
        "yazgi-female-02": [69, 69, 90, 49, 69],
        "yazgi-female-03": [90, 59, 49, 59, 79],
        "yazgi-female-04": [59, 79, 79, 69, 100],
        "yazgi-male-01": [28, 90, 69, 90, 90],
        "yazgi-male-02": [79, 38, 59, 100, 49],
        "yazgi-male-03": [38, 49, 100, 79, 28],
        "yazgi-male-04": [100, 28, 28, 28, 59],
        "antalia_erkek": [20, 80, 80, 70, 60],
    ]
    static func bars(_ voice: ReadingVoice) -> [Int] {
        if case .downloaded(let id) = voice { return measured[id] ?? ema }
        return ema
    }
    var body: some View {
        Canvas { context, size in
            let bars = Self.bars(voice), width = size.width / 8.2, step = (size.width - width) / 4
            for (index, height) in bars.enumerated() {
                let tall = size.height * CGFloat(height) / 100
                context.fill(Path(roundedRect: CGRect(x: CGFloat(index) * step, y: (size.height - tall) / 2, width: width, height: tall), cornerRadius: width / 2), with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A voice as something to touch: its mark on a round tile. Selected is said three ways: colour, a check mark, and to screen readers.
struct VoiceTile: View {
    let voice: ReadingVoice
    var size: CGFloat = 62
    let isSelected: Bool, isSpeaking: Bool
    var body: some View {
        ZStack {
            Circle().fill(isSelected ? Palette.brandFill : Palette.tile)
            if isSpeaking { Image(systemName: "stop.fill").font(.system(size: size * 0.28)).transition(.opacity) }
            else { VoiceMark(voice: voice).frame(width: size * 0.45, height: size * 0.42) }
        }
        .foregroundStyle(isSelected ? Color.white : .primary)
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Palette.brandInk, lineWidth: isSpeaking && !isSelected ? 2 : 0))
        .overlay(alignment: .bottomTrailing) {
            if isSelected {
                Image(systemName: "checkmark").font(.system(size: size * 0.17, weight: .bold)).foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(width: size * 0.36, height: size * 0.36).background(Color.primary, in: Circle())
                    .overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2)).offset(x: 2, y: 2)
            }
        }
        .accessibilityHidden(true)
    }
}
