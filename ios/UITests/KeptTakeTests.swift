import XCTest

/// Owner 2027-01-01 ("nothing said is ever lost"): a take whose text could not be made is kept; History's Try again
/// turns it into text. Seeds selftest.wav as a kept take, taps Try again, and waits for its transcript.
/// KEPT_OUT: folder for the before/after screenshots (default: temp).
final class KeptTakeTests: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["KEPT_OUT"] ?? NSTemporaryDirectory() }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
    }

    func testTryAgainTurnsAKeptTakeIntoText() {
        let app = XCUIApplication(bundleIdentifier: "com.cafesean.hyprvox")
        app.launchArguments = ["-proofTab", "history", "-proofSeedKeptTake"]
        app.launch()
        let retry = app.buttons["row.retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "kept take shows Try again")
        shot("kept-before")
        retry.tap()
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'quick brown fox'")).firstMatch
        let made = text.waitForExistence(timeout: 120)
        if !made, app.alerts.firstMatch.exists {
            XCTFail("alert: " + app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        }
        shot("kept-after")
        sleep(6) // the host takes its simctl screenshot now
        XCTAssertTrue(made, "the kept take now has its text")
        XCTAssertFalse(app.buttons["row.retry"].exists, "Try again is gone once the text is made")
    }
}
