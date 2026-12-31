// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import EMANativeCore

final class SharedGroupTests: XCTestCase {
    private let app = "net.example.app.627Y9N4Q6P"
    private func names(_ bundle: String?, _ groups: [String] = []) -> [String] { SharedGroup.candidates("group." + app, bundleIdentifier: bundle, resignedGroups: groups) }

    func testARegularCopyKnowsOnlyItsOwnGroup() {
        for bundle in [app, app + ".speechprovider", app + ".tests", "com.other.app", nil] { XCTAssertEqual(names(bundle), ["group." + app], bundle ?? "-") }
    }
    func testACopySignedAgainLooksForTheGroupOfItsTeam() {
        let regular = "group." + app, new = regular + ".ABCDE12345"
        XCTAssertEqual(names(app + ".ABCDE12345"), [regular, new]); XCTAssertEqual(names(app + ".ABCDE12345.speechprovider"), [regular, new])
        XCTAssertEqual(names(app + ".ABCDE12345", [new, "group.somebody.else"]), [regular, new], "each name once, and no strange group")
        XCTAssertEqual(names("com.other.app", [new]), [regular, new])
    }
}
