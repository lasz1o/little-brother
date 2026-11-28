import XCTest

/// Erweiterte Tests des Gesamttests (`scripts/regression.sh`): Dark Mode,
/// Querformat, Startzeit, Speicher und Kartenlast. Sie laufen nur mit `LB_EXTENDED=1` (der Gesamttest
/// setzt `TEST_RUNNER_LB_EXTENDED=1`); in `scripts/ci.sh` werden sie übersprungen, weil sie lange
/// dauern und Messwerte im Simulator nur als Trend taugen.
final class ExtendedUITests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["LB_EXTENDED"] == "1",
            "Nur im Gesamttest (scripts/regression.sh)"
        )
        continueAfterFailure = false
    }

    override func tearDown() {
        // Erscheinungsbild und Ausrichtung gelten für den ganzen Simulator: immer zurücksetzen.
        MainActor.assumeIsolated {
            XCUIDevice.shared.appearance = .light
            XCUIDevice.shared.orientation = .portrait
        }
        super.tearDown()
    }

    // MARK: - Erscheinungsbild

    /// Alle Hauptscreens im Dark Mode: Elemente vorhanden, Screenshot je Screen für die Sichtprüfung.
    @MainActor
    func testDarkModeTour() {
        XCUIDevice.shared.appearance = .dark
        let app = launchFixtureApp()
        tourAllScreens(app, prefix: "dark")
    }

    /// Querformat: Die App erlaubt Landscape; Bedienelemente bleiben erreichbar.
    @MainActor
    func testLandscapeTour() {
        let app = launchFixtureApp()
        completeOnboarding(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5), "Attribution fehlt im Querformat")
        XCTAssertTrue(app.buttons["map.attribution"].isHittable, "Attribution im Querformat verdeckt")
        XCTAssertTrue(app.buttons["map.filter"].isHittable, "Filter im Querformat verdeckt")
        XCTAssertTrue(app.buttons["warningStatusButton"].isHittable, "Hinweis-Status im Querformat verdeckt")
        attachScreenshot(of: app, named: "landscape-01-karte")

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "landscape-02-umgebung")
        app.buttons.matching(identifier: "nearby.row").firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detail.content"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "landscape-03-detail")

        tab("Mehr", in: app).tap()
        XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "landscape-04-mehr")

        // Zurück ins Hochformat: Die Karte bleibt bedienbar.
        XCUIDevice.shared.orientation = .portrait
        tab("Karte", in: app).tap()
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Leistung (Trend im Simulator; Zielwerte gelten auf dem Gerät)

    /// Kaltstart bis zum ersten Frame (XCTApplicationLaunchMetric), fünf Wiederholungen.
    @MainActor
    func testColdLaunchTime() {
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            makeApp(["-LBFixtureMode"]).launch()
        }
    }

    /// Echter Start mit Seed-Prüfung bis zur bedienbaren Oberfläche (Einführung oder Karte).
    @MainActor
    func testLiveLaunchToInteractive() {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTClockMetric()], options: options) {
            let app = makeApp()
            app.launch()
            let ready = [app.buttons["onboarding.next"], tab("Karte", in: app)]
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline, !ready.contains(where: \.exists) {
                _ = app.wait(for: .runningForeground, timeout: 0.05)
            }
            stopMeasuring()
            XCTAssertTrue(ready.contains(where: \.exists), "Start endet nicht in Einführung oder Karte")
            XCTAssertFalse(app.descendants(matching: .any)["launch.failure"].exists, "Startfehler")
            app.terminate()
        }
    }

    /// Kartenlast: dichter Bestand (4.000 Kameras), wiederholtes Verschieben und Hineinzoomen. Misst
    /// Speicher und CPU der App und prüft, dass sie danach noch bedienbar ist. Gesten über Koordinaten:
    /// Abfragen auf die Karte selbst laufen bei Tausenden Annotationen in die Zeitgrenze von XCUITest.
    @MainActor
    func testDenseMapPanAndZoom() {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureDense"])
        app.launch()
        completeOnboarding(app)
        XCTAssertTrue(app.otherElements["map.view"].waitForExistence(timeout: 10))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        func drag(_ dx: CGFloat, _ dy: CGFloat) {
            center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: dx, dy: dy)))
        }

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTMemoryMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            for round in 0..<4 {
                drag(-160, 0)
                drag(0, round.isMultiple(of: 2) ? -160 : 160)
                center.doubleTap()
                drag(160, 0)
            }
        }
        XCTAssertEqual(app.state, .runningForeground, "App nach Kartenlast beendet")
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 10), "Karte nach Last nicht bedienbar")
        attachScreenshot(of: app, named: "last-01-karte")
    }

    /// Wiederholtes Öffnen und Schließen von Sheets: kein Hängenbleiben, kein Absturz.
    @MainActor
    func testRepeatedSheetsStayResponsive() {
        let app = launchFixtureApp()
        completeOnboarding(app)
        for _ in 0..<5 {
            app.buttons["map.filter"].tap()
            XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5))
            tapDoneButton(in: app, navigationBar: "Filter")
            app.buttons["map.search"].tap()
            XCTAssertTrue(app.navigationBars["Ort suchen"].waitForExistence(timeout: 5))
            app.swipeDown(velocity: .fast)
            XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))
            app.buttons["warningStatusButton"].tap()
            XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5))
            app.swipeDown(velocity: .fast)
            XCTAssertFalse(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 2))
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Rundgang

    @MainActor
    private func tourAllScreens(_ app: XCUIApplication, prefix: String) {
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 20))
        attachScreenshot(of: app, named: "\(prefix)-01-einfuehrung")
        completeOnboarding(app)

        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))
        _ = app.buttons["map.status"].waitForExistence(timeout: 3)
        attachScreenshot(of: app, named: "\(prefix)-02-karte")

        let marker = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
            .firstMatch
        if marker.waitForExistence(timeout: 5) {
            marker.tap()
            if app.buttons["quickInfo.details"].waitForExistence(timeout: 5) {
                attachScreenshot(of: app, named: "\(prefix)-03-kurzinfo")
                app.buttons["quickInfo.details"].tap()
                XCTAssertTrue(app.descendants(matching: .any)["detail.content"].waitForExistence(timeout: 5))
                attachScreenshot(of: app, named: "\(prefix)-04-detail")
                tapBackButton(in: app)
            }
        }

        app.buttons["map.filter"].tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "\(prefix)-05-filter")
        tapDoneButton(in: app, navigationBar: "Filter")

        app.buttons["warningStatusButton"].tap()
        XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "\(prefix)-06-hinweise-start")
        app.swipeDown(velocity: .fast)

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "\(prefix)-07-umgebung")

        tab("Mehr", in: app).tap()
        XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "\(prefix)-08-mehr")
        let pages = ["more.warnings", "more.dataStatus", "more.licenses", "more.privacy", "more.legal"]
        for (index, id) in pages.enumerated() {
            let cell = app.buttons[id].firstMatch
            for _ in 0..<8 where !(cell.exists && cell.isHittable) { app.swipeUp() }
            cell.tap()
            _ = app.navigationBars.element(boundBy: 0).waitForExistence(timeout: 5)
            attachScreenshot(of: app, named: "\(prefix)-\(String(format: "%02d", 9 + index))-\(id)")
            tapBackButton(in: app)
            XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        }
    }
}
