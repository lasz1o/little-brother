import XCTest

/// Live Activity der Unterwegs-Sitzung im Fixture-Modus. Die Activity läuft über das echte
/// ActivityKit des Simulators; gerendert wird sie von der Widget-Extension in der Sprache des
/// Simulators (nicht der per Launch-Argument festgelegten App-Sprache), daher prüfen die Tests
/// deutsche und englische Texte.
final class LiveActivityUITests: XCTestCase {
    @MainActor
    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    override func setUp() {
        continueAfterFailure = false
    }

    /// Activity in der Dynamic Island (kompakt/minimal/erweitert); nur ihre Kennung ist sichtbar.
    @MainActor
    private var islandActivity: XCUIElement {
        springboard.otherElements
            .matching(NSPredicate(format: "identifier CONTAINS 'WidgetRenderer-Activities' AND identifier CONTAINS 'activity:'"))
            .firstMatch
    }

    /// Knopf „Beenden“ der Activity auf dem Sperrbildschirm (VoiceOver-Label).
    @MainActor
    private var lockScreenEndButton: XCUIElement {
        springboard.buttons
            .matching(NSPredicate(format: "label IN %@", ["Unterwegs-Hinweise beenden", "Stop Alerts on the Go"]))
            .firstMatch
    }

    @MainActor
    func testLiveActivityShowsTheSessionAndEndsIt() throws {
        try XCTSkipUnless(hasDynamicIsland, "Dieses Gerät hat keine Dynamic Island.")
        let app = launchFixtureApp()
        completeOnboarding(app)
        let status = startSession(in: app)

        status.tap()
        let row = app.descendants(matching: .any)["warningSession.liveActivity"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Zeile „Live-Aktivität“ fehlt")
        let rowText = row.label + " " + ((row.value as? String) ?? "")
        if rowText.contains("In den iOS-Einstellungen aus") {
            throw XCTSkip("Live Activities sind in den Einstellungen des Simulators ausgeschaltet.")
        }
        XCTAssertTrue(rowText.contains("Auf dem Sperrbildschirm"), "Unerwarteter Status: \(rowText)")
        attachScreenshot(of: app, named: "la00-sitzungsdetails")
        tapDoneButton(in: app)

        // Dynamic Island: kompakt auf dem Home-Bildschirm, erweitert nach langem Drücken.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(islandActivity.waitForExistence(timeout: 10), "Keine Live Activity in der Dynamic Island")
        sleep(1)
        attachScreen(named: "la01-dynamic-island-kompakt")
        islandActivity.press(forDuration: 1.2)
        sleep(2)
        attachScreen(named: "la02-dynamic-island-erweitert")
        XCUIDevice.shared.press(.home)

        // Sperrbildschirm (private Sperrtaste des Simulators); danach „Beenden“ über den Intent.
        let lock = NSSelectorFromString("pressLockButton")
        guard XCUIDevice.shared.responds(to: lock) else {
            throw XCTSkip("Sperrbildschirm im Simulator nicht steuerbar.")
        }
        XCUIDevice.shared.perform(lock)
        sleep(2)
        XCUIDevice.shared.press(.home)
        // Beim ersten Mal fragt iOS auf dem Sperrbildschirm, ob die App Live Activities zeigen darf.
        for label in ["Erlauben", "Allow"] where springboard.buttons[label].waitForExistence(timeout: 3) {
            springboard.buttons[label].tap()
        }
        XCTAssertTrue(lockScreenEndButton.waitForExistence(timeout: 10), "Live Activity fehlt auf dem Sperrbildschirm")
        sleep(1)
        attachScreen(named: "la03-sperrbildschirm")

        // Statusanzeige, keine Kamera-Anzeige: keine Entfernungsangaben auf dem Sperrbildschirm.
        let content = springboard.otherElements["activity-content-view"].firstMatch
        XCTAssertTrue(content.exists, "Inhalt der Live Activity nicht gefunden")
        let distances = content.descendants(matching: .any)
            .matching(NSPredicate(format: "label MATCHES %@", ".*[0-9] ?(m|km)( .*)?"))
        XCTAssertEqual(distances.count, 0, "Entfernung in der Live Activity")

        lockScreenEndButton.tap()
        XCTAssertTrue(
            lockScreenEndButton.waitForNonExistence(timeout: 15),
            "„Beenden“ hat die Live Activity nicht entfernt"
        )
        attachScreen(named: "la04-sperrbildschirm-beendet")

        // Die Sitzung ist auch in der App beendet.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let inactive = NSPredicate(format: "value == %@", "Hinweise")
        expectation(for: inactive, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(islandActivity.exists)
    }

    /// Wird die App ohne Gelegenheit zum Aufräumen beendet (hier: hart durch den Test), bleibt die
    /// Activity stehen. Der nächste Start ohne laufende Sitzung entfernt sie.
    @MainActor
    func testOrphanedLiveActivityIsRemovedOnRelaunch() throws {
        try XCTSkipUnless(hasDynamicIsland, "Dieses Gerät hat keine Dynamic Island.")
        let app = launchFixtureApp()
        completeOnboarding(app)
        _ = startSession(in: app)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(islandActivity.waitForExistence(timeout: 10), "Keine Live Activity in der Dynamic Island")

        app.terminate()
        sleep(2)
        XCTAssertTrue(islandActivity.exists, "Activity sollte nach hartem Beenden zunächst stehen bleiben")
        attachScreen(named: "la05-verwaiste-activity")

        // Fixture-Modus startet ohne gespeicherte Sitzung.
        app.launch()
        XCTAssertTrue(app.buttons["warningStatusButton"].waitForExistence(timeout: 20)
            || app.buttons["onboarding.next"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(islandActivity.waitForNonExistence(timeout: 10), "Verwaiste Activity wurde nicht entfernt")
        attachScreen(named: "la06-nach-neustart-aufgeraeumt")
    }

    /// Startet eine Unterwegs-Sitzung (Standard „Zu Fuß“) und wartet, bis sie läuft.
    @MainActor
    private func startSession(in app: XCUIApplication) -> XCUIElement {
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Hinweis-Statusknopf fehlt")
        status.tap()
        XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5), "Start-Sheet öffnet nicht")
        let start = app.buttons["warningSession.start"].firstMatch
        for _ in 0..<5 where !(start.exists && start.isHittable) { app.swipeUp() }
        XCTAssertTrue(start.waitForExistence(timeout: 5), "Startknopf fehlt")
        start.tap()
        let running = NSPredicate(format: "value BEGINSWITH %@", "Hinweise an")
        expectation(for: running, evaluatedWith: status)
        waitForExpectations(timeout: 15)
        return status
    }

    @MainActor
    private func attachScreen(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
