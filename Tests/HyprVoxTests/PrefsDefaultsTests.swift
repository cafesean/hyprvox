@testable import HyprVox
import Foundation
import XCTest

final class PrefsDefaultsTests: XCTestCase {
    /// Switch sweep RSW-10 (2026-12-29): dictation is on from the first launch; the toggle stays in Settings.
    func testDictationIsOnByDefault() {
        Prefs.register()
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        XCTAssertEqual(registered[DictationKey.enabled] as? Bool, true)
    }
}
