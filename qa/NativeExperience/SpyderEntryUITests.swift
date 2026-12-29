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

    private func reveal(_ item: XCUIElement, id: String) {
        XCTAssertTrue(item.waitForExistence(timeout: 12), "Missing \(id)")
        // Scroll within the form, away from the software keyboard. The
        // username field may already have scrolled into view on focus.
        let form = app.scrollViews.firstMatch
        for _ in 0..<8 {
            if item.isHittable || !form.exists { break }
            if item.frame.midY < form.frame.minY {
                form.swipeDown()
            } else {
                form.swipeUp()
            }
        }
        XCTAssertTrue(item.isHittable, "\(id) does not respond")
        XCTAssertGreaterThanOrEqual(item.frame.width, 43.5, id)
        if item.elementType == .button {
            XCTAssertGreaterThanOrEqual(item.frame.height, 43.5, id)
        }
    }

    private func tap(_ id: String) {
        // Only transitions that cannot create or restore an account.
        guard ["entry.create", "entry.localCreate", "entry.back", "entry.existing",
               "entry.recoverWords"].contains(id) else {
            XCTFail("Unexpected entry action \(id)")
            return
        }
        let item = app.buttons[id]
        reveal(item, id: id)
        XCTAssertTrue(item.isEnabled, id)
        item.tap()
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func assertNoWebSignIn() {
        // The Debug configuration has no reviewed browser methods. Check
        // both the old provider identifiers and the localized disclosure.
        let labels = [
            "Отдельный веб-аккаунт", "Separate web account", "Alohida veb-akkaunt",
            "Продолжить с Apple", "Continue with Apple", "Apple bilan davom etish",
            "Продолжить с Google", "Continue with Google", "Google bilan davom etish",
            "Продолжить с Email", "Continue with Email", "Email orqali davom etish",
            "Продолжить со Spyder ID", "Continue with Spyder ID", "Spyder ID bilan davom etish"
        ]
        let web = NSPredicate(format: "identifier BEGINSWITH %@ OR label IN %@", "entry.auth.", labels as NSArray)
        XCTAssertFalse(app.descendants(matching: .any).matching(web).firstMatch.exists)
    }

    private func inspectConsent(_ name: String) {
        reveal(app.buttons["entry.acceptTerms"], id: "entry.acceptTerms")
        XCTAssertTrue(app.buttons["entry.terms"].exists)
        XCTAssertTrue(app.buttons["entry.privacy"].exists)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        assertNoWebSignIn()
        capture(name)
        for kind in ["terms", "privacy"] {
            let identifier = "entry." + kind
            let button = app.buttons[identifier]
            reveal(button, id: identifier)
            button.tap()
            let title = app.staticTexts["legal." + kind]
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            capture(name + " " + kind)
            let done = app.buttons["legal.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: title)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
            XCTAssertTrue(app.buttons["entry.acceptTerms"].waitForExistence(timeout: 5))
        }
        // Return without accepting, generating secrets or opening a browser.
        tap("entry.back")
    }

    private func checkUsernameAndCancel() {
        tap("entry.create")
        let field = app.textFields["entry.username"]
        let next = app.buttons["entry.localCreate"]
        let preview = app.descendants(matching: .any)["entry.preview"]
        reveal(field, id: "entry.username")
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertFalse(next.isEnabled)
        assertNoWebSignIn()
        capture("02 Empty username")

        // Synthetic ASCII input only. Keep focus and extend the reserved
        // name instead of reading the clipboard or using localized menus.
        field.tap()
        field.typeText("admin")
        XCTAssertEqual(field.value as? String, "admin")
        XCTAssertFalse(next.isEnabled)
        XCTAssertFalse(preview.exists)
        XCTAssertTrue(app.staticTexts["entry.nameHint"].exists)
        capture("03 Reserved username")
        field.typeText("qa")
        XCTAssertEqual(field.value as? String, "adminqa")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        // Selectable SwiftUI text can expose its content as a value.
        XCTAssertTrue(preview.label == "adminqa.spyder" || (preview.value as? String) == "adminqa.spyder")
        XCTAssertTrue(next.isEnabled)
        reveal(next, id: "entry.localCreate")
        capture("04 Valid username")
        tap("entry.localCreate")
        inspectConsent("05 Creation consent")
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "adminqa")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        tap("entry.back")
        XCTAssertTrue(app.buttons["entry.existing"].waitForExistence(timeout: 8))
    }

    private func checkExistingIdentityAndCancel() {
        tap("entry.existing")
        let words = app.buttons["entry.recoverWords"]
        reveal(words, id: "entry.recoverWords")
        XCTAssertFalse(app.textFields["entry.username"].exists)
        XCTAssertFalse(app.buttons["entry.localCreate"].exists)
        XCTAssertTrue(app.buttons["entry.keychain"].exists)
        assertNoWebSignIn()
        capture("06 Existing identity")
        tap("entry.recoverWords")
        inspectConsent("07 Recovery consent")
        XCTAssertTrue(words.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["entry.acceptTerms"].exists)
        tap("entry.back")
        XCTAssertTrue(app.buttons["entry.create"].waitForExistence(timeout: 8))
    }

    func testEntryAndRecovery() {
        app.launch()
        reveal(app.buttons["entry.create"], id: "entry.create")
        XCTAssertTrue(app.buttons["entry.existing"].exists)
        assertNoWebSignIn()
        capture("01 Welcome")
        checkUsernameAndCancel()
        checkExistingIdentityAndCancel()
    }

    func testLaunchBaseline() {
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }
}
