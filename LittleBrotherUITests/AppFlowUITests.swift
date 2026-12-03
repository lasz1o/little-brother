import XCTest

/// Hauptabläufe im Fixture-Modus (synthetische Kameras in Berlin-Mitte, fester Standort).
final class AppFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testOnboardingCompletesWithoutPermissionPrompt() {
        let app = launchFixtureApp()
        XCTAssertTrue(app.staticTexts["Bekannte Kameras auf einen Blick"].waitForExistence(timeout: 20))
        attachScreenshot(of: app, named: "01-onboarding")
        completeOnboarding(app)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 2), "Unerwarteter Systemdialog")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testTabsAreReachable() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.navigationBars["Umgebung"].waitForExistence(timeout: 5))

        tab("Mehr", in: app).tap()
        XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "05-more")

        tab("Karte", in: app).tap()
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMapShowsPermanentAttribution() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        let attribution = app.buttons["map.attribution"]
        XCTAssertTrue(attribution.waitForExistence(timeout: 5))
        XCTAssertTrue(attribution.isHittable)
        XCTAssertTrue(attribution.label.contains("OpenStreetMap"))
        XCTAssertFalse(app.buttons["map.dataStatus"].exists)
        // Kurz warten, damit Marker und Kartenkacheln im Screenshot sichtbar sind.
        _ = app.buttons["map.status"].waitForExistence(timeout: 3)
        attachScreenshot(of: app, named: "02-map")

        attribution.tap()
        let copyright = linkOrButton("licenses.osmCopyright", in: app)
        if !copyright.waitForExistence(timeout: 5) {
            for _ in 0..<4 where !copyright.exists { app.swipeUp() }
        }
        XCTAssertTrue(copyright.exists, "Link zu openstreetmap.org/copyright fehlt")
        attachScreenshot(of: app, named: "02b-attribution")
    }

    @MainActor
    func testNearbyListsCamerasAndOpensDetail() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        tab("Umgebung", in: app).tap()
        let row = app.buttons.matching(identifier: "nearby.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Umgebungsliste zeigt keine Kameras")
        XCTAssertTrue(row.label.contains("Meter"), "VoiceOver-Label ohne Entfernung: \(row.label)")
        XCTAssertTrue(row.label.contains("OpenStreetMap"), "VoiceOver-Label ohne Quelle: \(row.label)")
        attachScreenshot(of: app, named: "03-nearby")

        row.tap()
        XCTAssertTrue(app.staticTexts["Bauform"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "04-detail")
        assertCameraDetailShowsLicensePlateRow(in: app, timeout: 5)
    }

    @MainActor
    func testMoreShowsSourcesAndLicenses() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        tab("Mehr", in: app).tap()
        let licenses = app.buttons["more.licenses"]
        XCTAssertTrue(licenses.waitForExistence(timeout: 5))
        licenses.tap()
        XCTAssertTrue(app.navigationBars["Quellen & Lizenzen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["© OpenStreetMap-Mitwirkende"].exists)
        let copyright = linkOrButton("licenses.osmCopyright", in: app)
        for _ in 0..<4 where !copyright.exists { app.swipeUp() }
        XCTAssertTrue(copyright.exists, "Link zu openstreetmap.org/copyright fehlt")
        attachScreenshot(of: app, named: "06-licenses")
    }

    @MainActor
    func testDeepLinkToUnknownCameraShowsErrorWithWayBack() throws {
        let app = launchFixtureApp()
        completeOnboarding(app)

        // Über das System öffnen, damit die laufende Instanz den Link erhält
        // (`XCUIApplication.open` würde die App neu starten).
        let unknown = try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000009999"))
        XCUIDevice.shared.system.open(unknown)
        XCTAssertTrue(app.staticTexts["Kamera nicht gefunden"].waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "07-deeplink-unknown")
        app.buttons["Zurück"].firstMatch.tap()
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))

        let known = try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000000001"))
        XCUIDevice.shared.system.open(known)
        assertCameraDetailShowsLicensePlateRow(in: app, timeout: 10)
    }

    /// Link beim Kaltstart: bleibt während der Einführung vorgemerkt und öffnet danach das Detail.
    @MainActor
    func testDeepLinkAtLaunchOpensAfterOnboarding() throws {
        let app = launchFixtureApp()
        let known = try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000000002"))
        app.open(known)
        completeOnboarding(app)
        assertCameraDetailShowsLicensePlateRow(in: app, timeout: 10)
    }

    @MainActor
    func testStaleDataIsMarkedOnMap() {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureStale", "-LBFixtureUpdates", "updated"])
        app.launch()
        completeOnboarding(app)
        let chip = app.buttons["map.dataStatus"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Daten veraltet"), "Datenstand-Chip: \(chip.label)")
        attachScreenshot(of: app, named: "08-stale")

        chip.tap()
        let updating = NSPredicate(format: "label CONTAINS 'Aktualisierung läuft'")
        if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: updating, object: chip)], timeout: 3) == .completed {
            attachScreenshot(of: app, named: "08b-updating")
        }
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: chip)], timeout: 5),
            .completed,
            "Veraltet-Chip verschwindet nach erfolgreichem Update nicht"
        )
    }
}
