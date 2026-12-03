import XCTest

/// Regression der Abläufe mit harten Prüfungen der Wirkung (nicht nur „öffnet sich“): Filter,
/// Persistenz über Neustarts, Deep Links, Hinweisstatus im Detail, Umgebung, Sitzung, passive
/// Hinweise, Meldevarianten, Datenschutz-Reset.
final class RegressionFlowsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Filter (F-14)

    /// Alle Bauformen aus: Karte und Umgebung leer, Filter als aktiv markiert; Zurücksetzen stellt her.
    @MainActor
    func testFilterHidesCamerasAndResetRestores() {
        let app = launchFixtureApp([])
        let filter = app.buttons["map.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        XCTAssertEqual(filter.label, "Filter")
        filter.tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5))
        let reset = app.buttons["filter.reset"]
        for _ in 0..<6 where !reset.exists { app.swipeUp() }
        XCTAssertTrue(reset.exists, "„Filter zurücksetzen“ fehlt im Filter")
        XCTAssertFalse(reset.isEnabled, "Zurücksetzen ohne aktiven Filter möglich")
        for type in ["fixed", "dome", "panning", "unknown"] {
            flip(app.switches["filter.type.\(type)"], in: app)
        }
        attachScreenshot(of: app, named: "f01-filter-alles-aus")
        tapDoneButton(in: app, navigationBar: "Filter")

        XCTAssertEqual(app.buttons["map.filter"].label, "Filter, aktiv", "Aktiver Filter nicht erkennbar")
        XCTAssertTrue(element(containing: "Keine bekannten Kameras in diesem Ausschnitt", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Filter zurücksetzen"].exists, "„Filter zurücksetzen“ im Kartenhinweis fehlt")
        attachScreenshot(of: app, named: "f01-karte-gefiltert")

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Keine bekannten Kameras"].waitForExistence(timeout: 10), "Filter wirkt nicht auf die Umgebung")
        XCTAssertTrue(element(containing: "Filter der Karte ist aktiv", in: app).exists, "Hinweis auf aktiven Filter fehlt")

        tab("Karte", in: app).tap()
        app.buttons["Filter zurücksetzen"].tap()
        XCTAssertEqual(app.buttons["map.filter"].label, "Filter")
        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10), "Zurücksetzen stellt die Liste nicht her")
    }

    /// Einzelne Zone aus: Die Umgebung zeigt keine Kamera dieser Zone mehr.
    @MainActor
    func testZoneFilterRemovesZoneFromNearby() {
        let app = launchFixtureApp([])
        app.buttons["map.filter"].tap()
        flip(app.switches["filter.zone.traffic"], in: app)
        tapDoneButton(in: app, navigationBar: "Filter")
        tab("Umgebung", in: app).tap()
        let rows = app.buttons.matching(identifier: "nearby.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        let verkehr = rows.matching(NSPredicate(format: "label CONTAINS 'Verkehr'"))
        XCTAssertEqual(verkehr.count, 0, "Kameras der Zone „Verkehr“ trotz Filter sichtbar")
    }

    // MARK: Persistenz (F-03, F-14, F-26, F-37)

    /// Einführung, Filter, gewählter Ort und Hinweis-Einstellungen überstehen einen Neustart.
    @MainActor
    func testStatePersistsAcrossRelaunch() {
        var app = makeApp(["-LBFixtureMode", "-LBFixtureKeepState"])
        app.launch()
        // Ein voriger Lauf kann den Zustand hinterlassen haben: von vorn beginnen.
        if !app.buttons["onboarding.next"].waitForExistence(timeout: 20) {
            app.terminate()
            app = makeApp(["-LBFixtureMode"])
            app.launch()
            app.terminate()
            app = makeApp(["-LBFixtureMode", "-LBFixtureKeepState"])
            app.launch()
        }
        completeOnboarding(app)

        app.buttons["map.filter"].tap()
        flip(app.switches["filter.type.dome"], in: app)
        tapDoneButton(in: app, navigationBar: "Filter")

        tab("Umgebung", in: app).tap()
        app.buttons["Ort"].tap()
        app.buttons["Ort suchen"].firstMatch.tap()
        app.typeText("Dom")
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Berliner Dom'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        XCTAssertTrue(element(containing: "Berliner Dom", in: app).waitForExistence(timeout: 5))

        tab("Mehr", in: app).tap()
        app.buttons["more.warnings"].tap()
        flip(app.switches["warnings.sound"], in: app)
        XCTAssertEqual(app.switches["warnings.sound"].value as? String, "0")

        app.terminate()
        app = makeApp(["-LBFixtureMode", "-LBFixtureKeepState"])
        app.launch()
        XCTAssertTrue(tab("Karte", in: app).waitForExistence(timeout: 20), "Einführung erscheint nach Neustart erneut")
        XCTAssertFalse(app.buttons["onboarding.next"].exists)
        XCTAssertEqual(app.buttons["map.filter"].label, "Filter, aktiv", "Filter nicht gespeichert")
        tab("Umgebung", in: app).tap()
        // Der Bezugspunkt startet wieder bei „Standort“; der gespeicherte Ort erscheint unter „Ort“.
        app.buttons["Ort"].tap()
        XCTAssertTrue(element(containing: "Berliner Dom", in: app).waitForExistence(timeout: 10), "Gewählter Ort nicht gespeichert")
        tab("Mehr", in: app).tap()
        app.buttons["more.warnings"].tap()
        let sound = app.switches["warnings.sound"]
        scrollTo(sound, in: app)
        XCTAssertEqual(sound.value as? String, "0", "Hinweis-Einstellung nicht gespeichert")
        attachScreenshot(of: app, named: "f02-nach-neustart")

        // Aufräumen: Der nächste Test beginnt ohne gespeicherten Zustand.
        app.terminate()
        makeApp(["-LBFixtureMode"]).launch()
    }

    // MARK: Deep Links und Detail (F-19, F-22, F-23)

    @MainActor
    func testInvalidDeepLinkShowsNotRecognized() throws {
        let app = launchFixtureApp([])
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "littlebrother://irgendwas/123")))
        XCTAssertTrue(app.descendants(matching: .any)["link.invalid"].waitForExistence(timeout: 10), "„Link nicht erkannt“ fehlt")
        attachScreenshot(of: app, named: "f03-link-ungueltig")
    }

    /// Ausschlussgründe im Detail; die Blitzer-Nähe wird nie genannt (ADR 0001).
    @MainActor
    func testDetailHintStatusNeverDisclosesEnforcement() throws {
        let app = launchFixtureApp([])
        let cases: [(id: Int, expected: String)] = [
            (3, "ja"),
            (1, "nein"),  // Kennzeichenerfassung
            (2, "nein"),  // Verkehrsüberwachung
            (6, "nein"),  // im Datenstand gesperrt (fiktiv nahe Blitzer)
        ]
        for item in cases {
            let url = try XCTUnwrap(URL(string: String(format: "littlebrother://camera/00000000-0000-4000-8000-%012d", item.id)))
            XCUIDevice.shared.system.open(url)
            let status = app.descendants(matching: .any)["detail.hintStatus"]
            scrollTo(status, in: app)
            XCTAssertTrue(status.label.contains(item.expected), "Kamera \(item.id): \(status.label)")
            for word in ["Blitzer", "Geschwindigkeit", "Radar", "Enforcement"] {
                let leak = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", word)).firstMatch
                XCTAssertFalse(leak.exists, "Kamera \(item.id) nennt „\(word)“: \(leak.label)")
            }
            attachScreenshot(of: app, named: "f04-hinweisstatus-\(item.id)")
            tapBackButton(in: app)
        }
    }

    /// Deep Link bei offenem Sheet: Das Detail erscheint trotzdem.
    @MainActor
    func testDeepLinkWhileSheetIsOpen() throws {
        let app = launchFixtureApp([])
        app.buttons["map.filter"].tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5))
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000000003")))
        assertCameraDetailShowsLicensePlateRow(in: app, timeout: 10, message: "Detail erscheint nicht über offenem Sheet")
        attachScreenshot(of: app, named: "f05-link-bei-sheet")
    }

    // MARK: Umgebung (F-25, F-27)

    /// Liste aufsteigend nach Entfernung; größerer Umkreis zeigt mindestens so viele Kameras.
    @MainActor
    func testNearbyIsSortedAndRadiusChangesCount() {
        let app = launchFixtureApp([])
        tab("Umgebung", in: app).tap()
        let rows = app.buttons.matching(identifier: "nearby.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        let distances = (0..<min(rows.count, 6)).compactMap { meters(in: rows.element(boundBy: $0).label) }
        XCTAssertGreaterThanOrEqual(distances.count, 3, "Keine Entfernungen in den Zeilen")
        XCTAssertEqual(distances, distances.sorted(), "Umgebung nicht nach Entfernung sortiert: \(distances)")

        let slider = app.sliders["nearby.radius"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "Umkreis-Slider fehlt")
        slider.adjust(toNormalizedSliderPosition: 0.0)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'im Umkreis von 5 m'")).firstMatch.waitForExistence(timeout: 10),
            "5 m nicht übernommen"
        )
        let small = count(in: app)
        slider.adjust(toNormalizedSliderPosition: 1.0)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'im Umkreis von 1 km'")).firstMatch.waitForExistence(timeout: 10),
            "1 km nicht übernommen"
        )
        let large = count(in: app)
        XCTAssertNotNil(small)
        XCTAssertNotNil(large)
        XCTAssertGreaterThan(large ?? 0, small ?? .max, "1 km zeigt nicht mehr als 5 m")
        attachScreenshot(of: app, named: "f06-umgebung-1km")
    }

    // MARK: Hinweise (F-31, F-33, F-38, F-39)

    /// Sitzung mit Fahrrad und 500 m (über Slider): Status, Radius und Hinweiszahl stimmen; Beenden stellt „aus“ her.
    @MainActor
    func testSessionStartWithChosenModeAndRadiusThenStop() {
        let app = launchFixtureApp([])
        let status = app.buttons["warningStatusButton"]
        status.tap()
        app.buttons["Fahrrad"].tap()
        let slider = app.sliders["warningSession.radiusSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "Radius-Slider fehlt")
        slider.adjust(toNormalizedSliderPosition: 1.0)
        let start = app.buttons["warningSession.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "Start-Knopf fehlt")
        start.tap()
        XCTAssertTrue(waitForValue(status, containing: "Hinweise an"), "Sitzung startet nicht: \(String(describing: status.value))")

        status.tap()
        XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(containing: "Fahrrad", in: app).exists, "Fortbewegung nicht übernommen")
        XCTAssertTrue(app.descendants(matching: .any)["warningSession.radius"].label.contains("500 m"), "Radius nicht übernommen")
        // Am festen Fixture-Standort liegt eine Kamera: Es kommt mindestens ein Hinweis.
        let hintCount = app.descendants(matching: .any)["warningSession.hintCount"]
        let atLeastOne = NSPredicate(format: "NOT (label ENDSWITH ', 0') AND NOT (value == '0')")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: atLeastOne, object: hintCount)], timeout: 15),
            .completed,
            "Kein Hinweis in der Sitzung: \(hintCount.label)"
        )
        attachScreenshot(of: app, named: "f07-sitzung-fahrrad")
        app.buttons["warningSession.stop"].tap()
        XCTAssertTrue(waitForValue(status, containing: "Hinweise"))
        XCTAssertFalse(waitForValue(status, containing: "Hinweise an", timeout: 1), "Sitzung läuft nach „Beenden“ weiter")
    }

    @MainActor
    func testTestHintIsDelivered() {
        let app = launchFixtureApp([])
        tab("Mehr", in: app).tap()
        app.buttons["more.warnings"].tap()
        let button = app.buttons["warnings.testHint"]
        scrollTo(button, in: app)
        button.tap()
        let result = app.staticTexts["warnings.testHintResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Testhinweis gesendet.")
    }

    /// Passive Hinweise ein (Fixture erteilt „Immer“): Status, Batteriemodus, Ruhezeiten; wieder aus.
    @MainActor
    func testPassiveMonitoringOnAndOff() {
        let app = launchFixtureApp([])
        tab("Mehr", in: app).tap()
        app.buttons["more.warnings"].tap()
        enablePassiveHints(in: app)
        let passiveStatus = app.descendants(matching: .any)["warnings.passiveStatus"]
        XCTAssertTrue(app.buttons["Batteriemodus"].exists || element(containing: "Batteriemodus", in: app).exists)
        flip(app.switches["warnings.quietHours"], in: app)
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5) || element(containing: "Von", in: app).exists, "Ruhezeiten ohne Von/Bis")
        attachScreenshot(of: app, named: "f08-passiv-an")

        tab("Karte", in: app).tap()
        XCTAssertTrue(waitForValue(app.buttons["warningStatusButton"], containing: "Passiv"), "Kartenstatus zeigt passiv nicht")

        tab("Mehr", in: app).tap()
        flip(app.switches["warnings.passive"], in: app)
        XCTAssertFalse(passiveStatus.waitForExistence(timeout: 2), "Status bleibt nach dem Ausschalten")
    }

    // MARK: Meldungen (F-47, F-49, F-51)

    /// Duplikatfrage mit „Ja“: Die Kamera ist schon bekannt, es wird nichts gesendet.
    @MainActor
    func testReportDuplicateYesShowsAlreadyKnown() {
        let app = launchFixtureApp([])
        tab("Umgebung", in: app).tap()
        app.buttons["nearby.report"].tap()
        let yes = app.buttons["report.duplicate.yes"].firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "Duplikatfrage erscheint nicht")
        yes.tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.alreadyKnown"].waitForExistence(timeout: 5), "„Schon bekannt“ fehlt")
        attachScreenshot(of: app, named: "f09-schon-bekannt")
    }

    /// „Existiert nicht mehr“ braucht keine Beschreibung; die Note nennt das OSM-Objekt.
    @MainActor
    func testReportCameraRemoved() throws {
        let app = launchFixtureApp([])
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000000003")))
        let reportProblem = app.buttons["detail.reportProblem"]
        scrollTo(reportProblem, in: app)
        reportProblem.tap()
        let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Die Kamera existiert nicht mehr'")).firstMatch
        scrollTo(option, in: app)
        option.tap()
        let toPreview = app.buttons["report.toPreview"]
        scrollTo(toPreview, in: app)
        XCTAssertTrue(toPreview.isEnabled, "„Existiert nicht mehr“ verlangt eine Beschreibung")
        toPreview.tap()
        let text = app.textViews["report.preview.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let note = text.value as? String ?? ""
        XCTAssertTrue(note.contains("OSM-Objekt: https://www.openstreetmap.org/node/900002"), note)
        attachScreenshot(of: app, named: "f10-existiert-nicht-mehr")
    }

    // MARK: Datenschutz (F-58)

    /// Reset löscht Filter und gewählten Ort; danach erscheint die Einführung.
    @MainActor
    func testPrivacyResetClearsFilterAndPlace() {
        let app = launchFixtureApp([])
        app.buttons["map.filter"].tap()
        flip(app.switches["filter.type.dome"], in: app)
        tapDoneButton(in: app, navigationBar: "Filter")
        XCTAssertEqual(app.buttons["map.filter"].label, "Filter, aktiv")

        tab("Mehr", in: app).tap()
        let privacy = app.buttons["more.privacy"]
        scrollTo(privacy, in: app)
        privacy.tap()
        let reset = app.buttons["privacy.reset"]
        scrollTo(reset, in: app)
        reset.tap()
        app.buttons["Zurücksetzen"].tap()
        completeOnboarding(app)
        XCTAssertEqual(app.buttons["map.filter"].label, "Filter", "Filter nach Reset noch aktiv")
        tab("Umgebung", in: app).tap()
        app.buttons["Ort"].tap()
        XCTAssertTrue(app.staticTexts["Kein Ort gewählt"].firstMatch.waitForExistence(timeout: 5), "Ort nach Reset noch gespeichert")
    }

    // MARK: Einführung (F-04)

    @MainActor
    func testOnboardingReplayReturnsToSameTab() {
        let app = launchFixtureApp([])
        tab("Mehr", in: app).tap()
        let replay = app.buttons["more.onboarding"]
        scrollTo(replay, in: app)
        replay.tap()
        completeOnboarding(app)
        XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5), "Nach der Einführung nicht zurück in „Mehr“")
    }

    // MARK: Hilfen

    /// Entfernung aus dem VoiceOver-Label einer Zeile („290 Meter“, „1,2 Kilometer“, „ca. 290 m“) in Metern.
    private func meters(in label: String) -> Double? {
        guard let match = label.firstMatch(of: /([0-9][0-9.,]*) (Meter|Kilometer|m|km)\b/) else { return nil }
        let number = Double(match.1.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")) ?? 0
        return match.2 == "Kilometer" || match.2 == "km" ? number * 1_000 : number
    }

    /// Kopfzeile „N Kameras im Umkreis von …“.
    @MainActor
    private func count(in app: XCUIApplication) -> Int? {
        let header = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'im Umkreis von'")).firstMatch
        guard header.waitForExistence(timeout: 10) else { return nil }
        Thread.sleep(forTimeInterval: 1)
        return Int(header.label.split(separator: " ").first ?? "") ?? (header.label.hasPrefix("1 Kamera") ? 1 : nil)
    }
}
