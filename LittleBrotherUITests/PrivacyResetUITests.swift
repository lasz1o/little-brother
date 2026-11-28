import XCTest

/// Datenschutz-Reset wirklich ausführen: Die App muss weiterlaufen und die Einführung erneut zeigen.
final class PrivacyResetUITests: XCTestCase {
    @MainActor
    func testResetLocalSettingsKeepsAppRunningAndShowsOnboarding() {
        let app = launchFixtureApp()
        completeOnboarding(app)
        resetAndExpectOnboarding(app)
    }

    /// Live-Modus mit echtem Core Location: Der Reset öffnet den `CLMonitor`, der auf dem Gerät mit
    /// einem ungültigen Namen abstürzte (TestFlight 20261029.1).
    @MainActor
    func testResetLocalSettingsInLiveMode() {
        let app = makeApp()
        app.launch()
        // Im Live-Modus bleiben die Einstellungen des Simulators erhalten: Die Einführung kann schon erledigt sein.
        let next = app.buttons["onboarding.next"]
        let mapTab = tab("Karte", in: app)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !next.exists, !mapTab.exists {
            _ = app.wait(for: .runningForeground, timeout: 0.5)
        }
        if next.exists { completeOnboarding(app) }
        XCTAssertTrue(tab("Karte", in: app).waitForExistence(timeout: 10), "Tabs erscheinen nicht")
        resetAndExpectOnboarding(app)
    }

    @MainActor
    private func resetAndExpectOnboarding(_ app: XCUIApplication) {
        tab("Mehr", in: app).tap()
        let privacy = app.buttons["more.privacy"]
        for _ in 0..<8 where !(privacy.exists && privacy.isHittable) { app.swipeUp() }
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Datenschutz"].waitForExistence(timeout: 5))

        let reset = app.buttons["privacy.reset"]
        for _ in 0..<8 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        reset.tap()
        let confirm = app.buttons["Zurücksetzen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Bestätigung fehlt")
        confirm.tap()

        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 15), "Einführung erscheint nach dem Reset nicht")
        XCTAssertEqual(app.state, .runningForeground, "App läuft nach dem Reset nicht mehr")
        attachScreenshot(of: app, named: "reset-onboarding")
    }
}
