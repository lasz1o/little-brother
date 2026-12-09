import XCTest

/// Automatisierte Oberflächentests für den experimentellen Tab „Brillen“.
final class GlassesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFirstVisitIntroWithoutReports() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "none"])
        tab("Brillen", in: app).tap()

        XCTAssertTrue(app.staticTexts["Nur Bluetooth im Vordergrund"].waitForExistence(timeout: 5))
        // Die Liste erzeugt Zeilen erst beim Scrollen; auf kurzen Bildschirmen liegen die unteren
        // Aussagen anfangs außerhalb.
        for title in ["Getragene Brillen funken selten", "Keine Gewähr, keine Aufnahme-Erkennung", "Es wird nichts gespeichert"] {
            reach(element(containing: title, in: app), in: app)
        }

        let withoutReports = app.buttons["glasses.intro.withoutReports"]
        reach(withoutReports, in: app)
        withoutReports.tap()

        let start = app.buttons["glasses.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let stop = app.buttons["glasses.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        stop.tap()

        XCTAssertTrue(app.descendants(matching: .any)["glasses.summary"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["glasses.report"].exists, "Ohne Berichte darf kein Berichtsknopf erscheinen")
    }

    @MainActor
    func testFirstVisitIntroWithReportsShowsReportButton() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "none"])
        tab("Brillen", in: app).tap()

        let enableReports = app.buttons["glasses.intro.enableReports"]
        reach(enableReports, in: app)
        enableReports.tap()

        let start = app.buttons["glasses.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let stop = app.buttons["glasses.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        stop.tap()

        let report = app.buttons["glasses.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
    }

    @MainActor
    func testPermissionDeniedKeepsAppUsable() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "denied", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        XCTAssertTrue(app.descendants(matching: .any)["glasses.unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["glasses.openSettings"].exists)

        // Der Rest der App bleibt vollständig nutzbar.
        tab("Karte", in: app).tap()
        XCTAssertTrue(app.buttons["map.filter"].waitForExistence(timeout: 5))
        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testBluetoothPoweredOffShowsStatus() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "bluetoothOff", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        XCTAssertTrue(app.descendants(matching: .any)["glasses.unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(containing: "Bluetooth ist ausgeschaltet", in: app).exists)
        XCTAssertTrue(app.buttons["glasses.retry"].exists)
    }

    @MainActor
    func testScanEmptyAndReportPreviewAndCopy() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "none", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        let start = app.buttons["glasses.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let stop = app.buttons["glasses.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        stop.tap()

        XCTAssertTrue(element(containing: "Keine bekannte Signatur empfangen", in: app).waitForExistence(timeout: 5))

        let reportButton = app.buttons["glasses.report"]
        reach(reportButton, in: app)
        reportButton.tap()

        XCTAssertTrue(app.navigationBars["Technischer Bericht"].waitForExistence(timeout: 5))
        // Frage 1 beantworten: „Ja“ macht die feste Modellauswahl sichtbar.
        let yesButton = app.buttons["Ja"].firstMatch
        if yesButton.waitForExistence(timeout: 3) {
            yesButton.tap()
            XCTAssertTrue(app.descendants(matching: .any)["glassesReport.model"].waitForExistence(timeout: 3))
        }

        XCTAssertTrue(app.descendants(matching: .any)["glassesReport.preview"].waitForExistence(timeout: 5))

        let githubNotice = element(containing: "öffentlich und unter deinem GitHub-Konto sichtbar", in: app)
        reach(githubNotice, in: app)
        XCTAssertTrue(githubNotice.exists)

        let copyButton = app.buttons["glassesReport.copy"]
        reach(copyButton, in: app)
        copyButton.tap()
        XCTAssertTrue(app.buttons["Bericht kopiert"].waitForExistence(timeout: 3))

        dismissTopSheet(labels: ["Abbrechen"], in: app)
    }

    @MainActor
    func testScanMetaHitFiltersQuestAndOpensInfo() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "meta", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        app.buttons["glasses.start"].tap()

        let hit = app.descendants(matching: .any)["glasses.hit.meta"]
        XCTAssertTrue(hit.waitForExistence(timeout: 5), "Meta-Trefferkarte erscheint nicht")
        XCTAssertFalse(element(containing: "Quest 3", in: app).exists, "Quest 3 darf nicht angezeigt werden")
        XCTAssertTrue(element(containing: "In der Nähe", in: app).exists)

        let inspect = app.buttons["glasses.inspect"]
        reach(inspect, in: app)
        inspect.tap()

        XCTAssertTrue(app.navigationBars["Kamerabrillen erkennen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Aufnahme-LED an der Ecke"].exists)
        tapBackButton(in: app)
        stopScan(in: app)
    }

    @MainActor
    func testScanDefiniteHitShowsNearBand() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "definite", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        app.buttons["glasses.start"].tap()

        let hit = app.descendants(matching: .any)["glasses.hit.brilliantLabs"]
        XCTAssertTrue(hit.waitForExistence(timeout: 5), "Eindeutiger Treffer erscheint nicht")
        XCTAssertTrue(element(containing: "Brilliant Labs Frame", in: app).exists)
        XCTAssertTrue(element(containing: "Sehr nah", in: app).exists)

        stopScan(in: app)
    }

    @MainActor
    func testUncertainToggleRevealsHit() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "uncertain", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        app.buttons["glasses.start"].tap()
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertFalse(app.descendants(matching: .any)["glasses.hit.meta"].exists, "Unsicherer Treffer darf anfangs nicht erscheinen")

        flip(app.switches["glasses.uncertainToggle"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["glasses.hit.meta"].waitForExistence(timeout: 5), "Nach Einschalten muss der unsichere Treffer erscheinen")
        stopScan(in: app)
    }

    @MainActor
    func testMaxDurationStopsScanAutomatically() {
        let app = launchFixtureApp([
            "-LBFixtureGlasses", "none",
            "-LBFixtureGlassesSkipIntro",
            "-LBFixtureGlassesMaxSeconds", "3",
        ])
        tab("Brillen", in: app).tap()

        app.buttons["glasses.start"].tap()
        XCTAssertTrue(app.buttons["glasses.stop"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["glasses.summary"].waitForExistence(timeout: 10), "Suche endet nicht nach Höchstdauer")
        XCTAssertTrue(element(containing: "Nach 30 Minuten automatisch beendet", in: app).exists, "Endgrund „Höchstdauer“ fehlt in der Zusammenfassung")
    }

    @MainActor
    func testInfoViewAccessibleWithoutBluetooth() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "denied", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()

        let infoLink = linkOrButton("glasses.infoLink", in: app)
        reach(infoLink, in: app)
        infoLink.tap()

        XCTAssertTrue(app.navigationBars["Kamerabrillen erkennen"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPrivacyResetRestoresGlassesIntro() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "none", "-LBFixtureGlassesSkipIntro"])
        tab("Brillen", in: app).tap()
        XCTAssertTrue(app.buttons["glasses.start"].waitForExistence(timeout: 5))

        tab("Mehr", in: app).tap()
        let privacyRow = app.buttons["more.privacy"].firstMatch
        reach(privacyRow, in: app)
        privacyRow.tap()

        let reset = app.buttons["privacy.reset"]
        reach(reset, in: app)
        reset.tap()
        let confirm = app.buttons["Zurücksetzen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        completeOnboarding(app)
        tab("Brillen", in: app).tap()
        XCTAssertTrue(app.staticTexts["Nur Bluetooth im Vordergrund"].waitForExistence(timeout: 5))
        reach(app.buttons["glasses.intro.enableReports"], in: app)
    }

    /// Beendet die laufende Suche und wartet auf die Zusammenfassung. Der Knopf kann nach dem
    /// Scrollen oder der Rückkehr aus einer Unteransicht außerhalb des sichtbaren Bereichs liegen.
    @MainActor
    private func stopScan(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let stop = app.buttons["glasses.stop"]
        reach(stop, in: app, file: file, line: line)
        stop.tap()
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertTrue(
            app.descendants(matching: .any)["glasses.summary"].waitForExistence(timeout: 5),
            "Suche endet nicht nach „Suche beenden“",
            file: file,
            line: line
        )
    }
}
