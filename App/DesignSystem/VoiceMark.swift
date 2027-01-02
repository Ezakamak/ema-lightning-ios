// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Five bars stand for a voice. EMA has the mark of the app; the others are measured on their samples: each bar is a band of tones, from
/// low to high, and says how strong the voice is there compared with the rest of its pack (`scripts/voice-marks.py`).
struct VoiceMark: View {
    let voice: ReadingVoice
    static let ema = [35, 65, 100, 65, 35]
    static let measured: [String: [Int]] = [
        "erkek_1": [100, 40, 40, 40, 100],
        "erkek_2": [70, 70, 78, 100, 85],
        "erkek_3": [85, 62, 55, 78, 78],
        "erkek_4": [92, 48, 70, 70, 92],
        "erkek_5": [55, 85, 85, 92, 40],
        "kadin_1": [78, 92, 48, 48, 70],
        "kadin_2": [40, 78, 92, 85, 62],
        "kadin_3": [62, 55, 100, 55, 48],
        "kadin_4": [48, 100, 62, 62, 55],
        "yazgi-female-01": [57, 100, 49, 49, 49],
        "yazgi-female-02": [74, 74, 91, 57, 74],
        "yazgi-female-03": [91, 66, 57, 66, 83],
        "yazgi-female-04": [66, 83, 83, 74, 100],
        "yazgi-male-01": [40, 91, 74, 91, 91],
        "yazgi-male-02": [83, 49, 66, 100, 57],
        "yazgi-male-03": [49, 57, 100, 83, 40],
        "yazgi-male-04": [100, 40, 40, 40, 66],
        "antalia_erkek": [40, 80, 80, 70, 70],
        "neo": [90, 60, 70, 50, 60],
        "seda": [60, 80, 80, 90, 80],
        "ahenk": [50, 80, 80, 90, 60],
        "okur": [80, 70, 80, 70, 80],
    ]
    static func bars(_ voice: ReadingVoice) -> [Int] {
        switch voice {
        case .ema: return ema
        case .downloaded(let key): return measured[VoiceKey.base(key)] ?? ema
        case .apple: return [60, 60, 60, 60, 60]    // not one of ours, not measured
        }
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
    /// Tried, but not on the device yet.
    var isWanted = false
    var body: some View {
        ZStack {
            Circle().fill(isSelected ? Palette.brandFill : Palette.tile)
            if isSpeaking { Image(systemName: "stop.fill").font(.system(size: size * 0.28)).transition(.opacity) }
            else { VoiceMark(voice: voice).frame(width: size * 0.45, height: size * 0.42) }
        }
        .foregroundStyle(isSelected ? Color.white : .primary)
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Palette.brandInk, lineWidth: (isSpeaking || isWanted) && !isSelected ? 2 : 0))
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
