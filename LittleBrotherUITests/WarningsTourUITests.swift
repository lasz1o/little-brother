import XCTest

/// Rundgang durch die Hinweis-Screens im Fixture-Modus; sichert Screenshots als Anhänge
/// (Doku und visuelle Prüfung). Hinweise werden im Fixture-Modus nur gezählt, nicht zugestellt.
final class WarningsTourUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testWarningScreens() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Hinweis-Statusknopf fehlt")
        attachScreenshot(of: app, named: "w00-karte-hinweise-aus")

        status.tap()
        XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "w01-start-sheet")

        let driving = app.buttons["Auto"].firstMatch
        if driving.waitForExistence(timeout: 3) {
            driving.tap()
        } else {
            app.staticTexts["Auto"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts["Wichtig beim Autofahren"].waitForExistence(timeout: 3) ||
            app.otherElements["Wichtig beim Autofahren"].exists)
        attachScreenshot(of: app, named: "w02-start-auto-stvo")

        let start = app.buttons["Hinweise starten"].firstMatch
        for _ in 0..<5 where !(start.exists && start.isHittable) { app.swipeUp() }
        start.tap()
        // Mögliche Primer-Schritte im Fixture-Modus bestätigen.
        for label in ["Weiter", "Fortfahren", "Erlauben"] where app.buttons[label].waitForExistence(timeout: 1) {
            attachScreenshot(of: app, named: "w03-primer-\(label.lowercased())")
            app.buttons[label].tap()
        }
        _ = status.waitForExistence(timeout: 5)
        sleep(2)
        attachScreenshot(of: app, named: "w04-karte-sitzung-aktiv")

        status.tap()
        if app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5) {
            attachScreenshot(of: app, named: "w05-sitzung-details")
            let done = app.buttons["Fertig"].firstMatch
            if done.exists { done.tap() } else { app.swipeDown() }
        }

        tab("Mehr", in: app).tap()
        let warningsRow = app.buttons["Hinweise"].firstMatch
        if warningsRow.waitForExistence(timeout: 5) {
            warningsRow.tap()
        } else {
            app.staticTexts["Hinweise"].firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["Hinweise"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "w06-einstellungen")
        app.swipeUp()
        attachScreenshot(of: app, named: "w07-einstellungen-mitte")
        app.swipeUp()
        attachScreenshot(of: app, named: "w08-einstellungen-unten")

        let diagnostics = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Diagnose'")).firstMatch
        for _ in 0..<4 where !(diagnostics.exists && diagnostics.isHittable) { app.swipeUp() }
        if diagnostics.exists {
            diagnostics.tap()
            sleep(1)
            attachScreenshot(of: app, named: "w09-diagnose")
        }
    }
}
