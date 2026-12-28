import XCTest

// The runner creates a separate empty simulator. Never use personal accounts.
final class SpyderEntryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        let language = Locale.preferredLanguages.first?.split(separator: "-").first.map(String.init) ?? "ru"
        app.launchArguments = ["-spyder.wallet.language", language]
    }

    private func tap(_ id: String) {
        let item = app.buttons[id]
        XCTAssertTrue(item.waitForExistence(timeout: 12), "Missing \(id)")
        for _ in 0..<5 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.isHittable, "\(id) does not respond")
        XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(item.frame.width, 43.5)
        item.tap()
    }

    private func capture(_ name: String, waitingFor id: String) {
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 12))
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testEntryAndRecovery() {
        app.launch()
        capture("01 Welcome", waitingFor: "entry.existing")
        tap("entry.create")
        capture("02 Create", waitingFor: "entry.localCreate")
        tap("entry.localCreate")
        capture("03 Consent", waitingFor: "entry.acceptTerms")
        // Deliberately stop before accepting, generating keys or doing web auth.
        tap("entry.back")
        tap("entry.back")
        tap("entry.existing")
        capture("04 Existing identity", waitingFor: "entry.recovery")
        XCTAssertFalse(app.buttons["entry.localCreate"].exists)
        tap("entry.recovery")
        capture("05 Recovery", waitingFor: "entry.recoverWords")
        XCTAssertTrue(app.buttons["entry.keychain"].exists)
        tap("entry.recoverWords")
        capture("06 Recovery consent", waitingFor: "entry.acceptTerms")
        tap("entry.back")
        XCTAssertTrue(app.buttons["entry.recoverWords"].waitForExistence(timeout: 8))
        tap("entry.back")
        tap("entry.back")
        XCTAssertTrue(app.buttons["entry.create"].waitForExistence(timeout: 8))
    }

    func testLaunchBaseline() {
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }
}
