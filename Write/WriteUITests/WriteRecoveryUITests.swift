// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import XCTest

@MainActor final class WriteRecoveryUITests: XCTestCase {
    func testRelaunchLaterCancelAndRecoverUntitledWork() {
        continueAfterFailure = false
        let app = testApplication()
        let words = "An interrupted paragraph"
        app.launch()
        defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let text = app.textViews["manuscriptText"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        text.typeText(words)
        // Wait for durable delivery before terminating the app.
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(text.wait(for: \.comparableValue, toEqual: "", timeout: 5))
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(text.wait(for: \.comparableValue, toEqual: words, timeout: 5))
        app.terminate()
        app.launch()
        let later = app.buttons["Later"].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.click()
        showRecovery(app)
        app.buttons["Discard…"].firstMatch.click()
        app.buttons["Cancel"].firstMatch.click()
        showRecovery(app)
        app.buttons["Recover"].firstMatch.click()
        let recovered = app.textViews.matching(NSPredicate(format: "value == %@", words)).firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 5))
        recovered.click()
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(recovered.waitForNonExistence(timeout: 5))
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(recovered.waitForExistence(timeout: 5))
    }

    private func showRecovery(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Recover Interrupted Works…"].click()
        XCTAssertTrue(app.buttons["Recover"].firstMatch.waitForExistence(timeout: 5))
    }
}
