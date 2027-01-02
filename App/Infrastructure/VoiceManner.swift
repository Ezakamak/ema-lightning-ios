// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The name of a voice together with the way it reads: "seda", "seda@whisper/sad", "kadin_1@studio". Books, recordings and the engine keep this
/// whole name, so a book that was begun in a whisper goes on in a whisper. A name without "@" is the usual reading, as it was before.
enum VoiceKey {
    static func base(_ key: String) -> String { String(key.prefix { $0 != "@" }) }
    static func manner(_ key: String) -> String { key.firstIndex(of: "@").map { String(key[key.index(after: $0)...]) } ?? "" }
    static func make(_ voice: String, _ manner: String) -> String { manner.isEmpty ? base(voice) : "\(base(voice))@\(manner)" }
}

/// One question about the way a voice reads, with the answers the model really has.
struct MannerPicker: Identifiable, Equatable {
    struct Option: Identifiable, Equatable { let id: String, title: String }
    let id: String, title: String
    /// Ids are whole manners: choosing one never leads to a combination that the model was not trained for.
    let options: [Option]
    let selected: String
}

/// Emotions and manners of the models. Names on the left are the models' own.
enum VoiceManner {
    /// Sub-pack of the Enpe voices that is asked for with "@studio".
    static let studio = "studio"
    private static let sedaEmotions = [("neutral", "Düz"), ("calm", "Sakin"), ("happy", "Neşeli"), ("sad", "Üzgün"), ("angry", "Kızgın"), ("fearful", "Korkulu"), ("disgusted", "Tiksinmiş"), ("surprised", "Şaşkın")]
    private static let sedaWhispers: Set<String> = ["neutral", "calm", "sad", "fearful"]
    private static let ahenkStyles = [("", "Doğal"), ("calm", "Sakin"), ("cheerful", "Neşeli"), ("empathetic", "Anlayışlı"), ("sad", "Üzgün"), ("angry", "Kızgın"), ("surprised", "Şaşkın")]
    private static let neoStyles = [("", "Doğal"), ("neşeli", "Neşeli"), ("enerjik", "Enerjik")]

    private static func sedaParts(_ manner: String) -> (whispers: Bool, emotion: String) {
        let p = manner.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return (p.first == "whisper", p.count > 1 ? p[1] : "")
    }
    private static func seda(_ whispers: Bool, _ emotion: String) -> String {
        if emotion.isEmpty || (whispers && !sedaWhispers.contains(emotion)) { return whispers ? "whisper" : "" }
        return "\(whispers ? "whisper" : "normal")/\(emotion)"
    }

    static func pickers(_ kind: VoicePack.Kind, _ manner: String) -> [MannerPicker] {
        switch kind {
        case .seda:
            let (whispers, emotion) = sedaParts(manner)
            return [MannerPicker(id: "speech", title: "Söyleyiş", options: [.init(id: seda(false, emotion), title: "Normal"), .init(id: seda(true, emotion), title: "Fısıltı")], selected: seda(whispers, emotion)),
                    MannerPicker(id: "emotion", title: "Duygu", options: [.init(id: seda(whispers, ""), title: "Metne göre")]
                                    + sedaEmotions.filter { !whispers || sedaWhispers.contains($0.0) }.map { .init(id: seda(whispers, $0.0), title: $0.1) }, selected: seda(whispers, emotion))]
        case .neo: return [MannerPicker(id: "speech", title: "Söyleyiş", options: neoStyles.map { .init(id: $0.0, title: $0.1) }, selected: neoStyles.contains { $0.0 == manner } ? manner : "")]
        case .ahenk: return [MannerPicker(id: "emotion", title: "Duygu", options: ahenkStyles.map { .init(id: $0.0, title: $0.1) }, selected: ahenkStyles.contains { $0.0 == manner } ? manner : "")]
        default: return []
        }
    }
    /// "fısıltı, üzgün" for a name; nil for the usual reading.
    static func words(_ kind: VoicePack.Kind, _ manner: String) -> String? {
        switch kind {
        case .seda:
            let (whispers, emotion) = sedaParts(manner), words = [whispers ? "fısıltı" : nil, sedaEmotions.first { $0.0 == emotion }?.1.trLowercasedName].compactMap { $0 }
            return words.isEmpty ? nil : words.joined(separator: ", ")
        case .neo: return manner.isEmpty ? nil : neoStyles.first { $0.0 == manner }?.1.trLowercasedName
        case .ahenk: return manner.isEmpty ? nil : ahenkStyles.first { $0.0 == manner }?.1.trLowercasedName
        case .enpeStudio: return "yüksek kalite"
        default: return nil
        }
    }
}
private extension String { var trLowercasedName: String { lowercased(with: Locale(identifier: "tr")) } }

/// How each voice was asked to read. The nine Enpe voices share one answer.
@MainActor
final class VoiceManners: ObservableObject {
    static let shared = VoiceManners()
    private static let key = "voice.manners.v1"
    private let defaults: UserDefaults
    @Published private var chosen: [String: String] { didSet { defaults.set(chosen, forKey: Self.key) } }
    init(defaults: UserDefaults = .standard) { self.defaults = defaults; chosen = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:] }

    private func group(_ voice: String) -> String { VoicePack.pack(forVoice: VoiceKey.base(voice))?.id ?? voice }
    func manner(of voice: String) -> String { chosen[group(voice)] ?? "" }
    func pickers(for voice: String, _ pack: VoicePack) -> [MannerPicker] { VoiceManner.pickers(pack.kind, manner(of: voice)) }
    func set(_ manner: String, for voice: String) { chosen[group(voice)] = manner.isEmpty ? nil : manner }
    /// The whole name of `voice` for a new reading. High quality is only asked for while it is on the device, and also when nothing else is.
    func key(for voice: String, in catalog: VoicePackCatalog) -> String {
        let base = VoiceKey.base(voice), manner = manner(of: base)
        guard VoicePack.pack(forVoice: base)?.kind == .enpe else { return VoiceKey.make(base, manner) }
        let fast = catalog.store(for: .enpeTurbo6).isInstalled, high = catalog.store(for: .enpeStudio).isInstalled
        return VoiceKey.make(base, high && (manner == VoiceManner.studio || !fast) ? VoiceManner.studio : "")
    }
}
