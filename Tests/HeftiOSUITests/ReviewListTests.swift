import XCTest

/// A long list of changes waiting for review folds to three on the phone's
/// Recent, so the notes under it stay on screen.
@MainActor
final class ReviewListTests: XCTestCase {
    private var app: XCUIApplication!

    override func tearDown() async throws { app?.terminate() }

    /// A vault with `count` lines each waiting for a note of its own.
    private func launch(waiting count: Int) throws {
        continueAfterFailure = false
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        let proposals = vault.appendingPathComponent(".heft/proposals")
        try FileManager.default.createDirectory(at: proposals, withIntermediateDirectories: true)
        for number in 1...count {
            try "Pack the tent.\n".write(
                to: vault.appendingPathComponent("Trip \(number).md"), atomically: true, encoding: .utf8)
            let proposal: [String: Any] = [
                "id": "trip-\(number)", "notePath": "Trip \(number).md", "agent": "Example MacBook",
                "summary": "Waiting \(number)", "createdAt": "2026-01-01T10:00:0\(number).000Z",
                "base": "Pack the tent.\n", "body": "Pack the tent.\nAnd the stove.\n", "isSyncConflict": true,
            ]
            try JSONSerialization.data(withJSONObject: proposal)
                .write(to: proposals.appendingPathComponent("trip-\(number).json"))
        }
        app = XCUIApplication()
        app.launchEnvironment["HEFT_IOS_VAULT"] = vault.path
        app.launchEnvironment["HEFT_IOS_TAB"] = "recent"
        app.launch()
        XCTAssertTrue(row(1).waitForExistence(timeout: 15))
    }

    private func row(_ number: Int) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Waiting \(number)")).firstMatch
    }

    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testALongListFoldsToThreeAndOpens() throws {
        try launch(waiting: 6)
        XCTAssertTrue(row(3).exists)
        XCTAssertFalse(row(4).exists)
        screenshot("folded")
        app.buttons["Show All 6"].tap()
        XCTAssertTrue(row(6).waitForExistence(timeout: 5))
        screenshot("open")
        app.buttons["Show Less"].tap()
        XCTAssertTrue(row(4).waitForNonExistence(timeout: 5))
    }

    func testFourAreNotFolded() throws {
        try launch(waiting: 4)
        XCTAssertTrue(row(4).exists)
        XCTAssertFalse(app.buttons["Show All 4"].exists)
    }
}
