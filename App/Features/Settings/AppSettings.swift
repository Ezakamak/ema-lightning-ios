// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine

@MainActor
final class AppSettings: ObservableObject {
    @Published var developerMode: Bool { didSet { defaults.set(developerMode, forKey: "developerMode") } }
    @Published var appearance: Int { didSet { defaults.set(appearance, forKey: "appearance") } }
    /// The shortest way from the clipboard to the ear. On unless the user turns it off.
    @Published var readsOnPaste: Bool { didSet { defaults.set(readsOnPaste, forKey: "reading.onPaste.v1") } }
    /// Size of the text on the page, on top of the text size of the phone.
    @Published var textSize: TextSize { didSet { defaults.set(textSize.rawValue, forKey: "page.textSize.v1") } }
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        developerMode = defaults.bool(forKey: "developerMode")
        appearance = defaults.integer(forKey: "appearance")
        readsOnPaste = defaults.object(forKey: "reading.onPaste.v1") as? Bool ?? true
        textSize = TextSize(rawValue: defaults.integer(forKey: "page.textSize.v1")) ?? .standard
    }
}

enum TextSize: Int, CaseIterable, Identifiable {
    case small = -1, standard, large, larger, largest
    var id: Self { self }
    var scale: CGFloat { switch self { case .small: return 0.85; case .standard: return 1; case .large: return 1.2; case .larger: return 1.45; case .largest: return 1.8 } }
    var title: String { switch self { case .small: return "Küçük"; case .standard: return "Standart"; case .large: return "Büyük"; case .larger: return "Daha büyük"; case .largest: return "En büyük" } }
    var next: TextSize? { TextSize(rawValue: rawValue + 1) }
    var previous: TextSize? { TextSize(rawValue: rawValue - 1) }
}
