// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The App Group under which this copy of the app is signed.
///
/// A copy from the App Store or TestFlight has the group of the entitlements file. Tools such as AltStore and SideStore sign the app again
/// for the listener's own team and add ".<team>" to the group; under the old name the app and its extension would not find their folder.
public enum SharedGroup {
    /// The names to try, the regular one first.
    static func candidates(_ regular: String, bundleIdentifier: String?, resignedGroups: [String]) -> [String] {
        var names = [regular] + resignedGroups.filter { $0.hasPrefix(regular + ".") }
        let app = regular.dropFirst("group.".count) + "."
        if let bundleIdentifier, bundleIdentifier.hasPrefix(app), let team = bundleIdentifier.dropFirst(app.count).split(separator: ".").first,
           team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            names.append("\(regular).\(team)")
        }
        return names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    #if !os(Linux)
    /// The first group this process really belongs to; the regular name if it belongs to none.
    public static func identifier(_ regular: String, in bundle: Bundle = .main) -> String {
        candidates(regular, bundleIdentifier: bundle.bundleIdentifier, resignedGroups: bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [])
            .first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil } ?? regular
    }
    #endif
}
