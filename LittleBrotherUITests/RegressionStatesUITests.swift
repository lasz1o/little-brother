import XCTest

/// Regression der Sonder-, Fehler- und Berechtigungszustände. Die Zustände entstehen über
/// Startargumente des Fixture-Modus (`FixtureOptions`).
/// Jeder Test prüft hart und legt einen Screenshot je Zustand ab.
final class RegressionStatesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Start (F-01, F-02)

    /// Prüffehler beim Start: Fehleransicht mit drei Wegen; „Erneut versuchen“ führt weiter.
    @MainActor
    func testLaunchFailureOffersRecoveryAndRetrySucceeds() {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureLaunchFailure", "hashMismatch,once"])
        app.launch()
        let failure = app.descendants(matching: .any)["launch.failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 20), "Fehleransicht erscheint nicht")
        XCTAssertTrue(app.staticTexts["Kameradaten nicht verfügbar"].exists)
        XCTAssertTrue(app.buttons["launch.rebuild"].exists, "„Daten neu aufbauen“ fehlt")
        XCTAssertTrue(app.buttons["launch.copyDiagnostics"].exists, "„Diagnose kopieren“ fehlt")
        attachScreenshot(of: app, named: "s01-startfehler")

        app.buttons["launch.copyDiagnostics"].tap()
        XCTAssertTrue(app.buttons["Diagnose kopiert"].waitForExistence(timeout: 5), "Kopieren ohne Rückmeldung")

        app.buttons["launch.retry"].tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 10), "Erneuter Versuch führt nicht weiter")
    }

    /// Neueres Datenformat: „App-Update nötig“; „Daten neu aufbauen“ fragt nach und baut neu auf.
    @MainActor
    func testLaunchFailureUnsupportedVersionAndRebuild() {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureLaunchFailure", "unsupportedVersion"])
        app.launch()
        XCTAssertTrue(app.staticTexts["App-Update nötig"].waitForExistence(timeout: 20), "Titel „App-Update nötig“ fehlt")
        attachScreenshot(of: app, named: "s02-app-update")
        app.buttons["launch.rebuild"].tap()
        let confirm = app.buttons["Neu aufbauen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Bestätigung fehlt")
        attachScreenshot(of: app, named: "s02-neu-aufbauen")
        confirm.tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 10), "Neuaufbau führt nicht weiter")
    }

    // MARK: Karte (F-08, F-09, F-10)

    @MainActor
    func testOfflineBannerOnMap() {
        let app = launchFixtureApp(["-LBFixtureOffline"])
        let banner = element(containing: "Offline: Das Kartenbild kann fehlen", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "Offline-Hinweis fehlt")
        attachScreenshot(of: app, named: "s03-offline")
    }

    @MainActor
    func testQueryFailureOnMapNearbyAndDetail() throws {
        let app = launchFixtureApp(["-LBFixtureQueryFailure"])
        let retry = app.buttons["Erneut versuchen"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "Fehlerhinweis der Karte ohne „Erneut versuchen“")
        attachScreenshot(of: app, named: "s04-karte-fehler")
        retry.tap()
        XCTAssertTrue(app.buttons["Erneut versuchen"].firstMatch.waitForExistence(timeout: 10), "Fehler verschwindet ohne Daten")

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Fehler"].waitForExistence(timeout: 10), "Fehlerzustand der Umgebung fehlt")
        XCTAssertTrue(app.buttons["Erneut versuchen"].firstMatch.exists)
        attachScreenshot(of: app, named: "s04-umgebung-fehler")

        let link = try XCTUnwrap(URL(string: "littlebrother://camera/00000000-0000-4000-8000-000000000003"))
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(app.buttons["Erneut versuchen"].firstMatch.waitForExistence(timeout: 10), "Fehlerzustand des Details fehlt")
        attachScreenshot(of: app, named: "s04-detail-fehler")
    }

    @MainActor
    func testEmptyDataStatesOnMapAndNearby() {
        let app = launchFixtureApp(["-LBFixtureEmpty"])
        XCTAssertTrue(element(containing: "Keine bekannten Kameras in diesem Ausschnitt", in: app).waitForExistence(timeout: 15))
        attachScreenshot(of: app, named: "s05-karte-leer")

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Keine bekannten Kameras"].waitForExistence(timeout: 10), "Leerzustand der Umgebung fehlt")
        let widen = app.buttons["Umkreis auf 1 km erweitern"]
        XCTAssertTrue(widen.exists, "„Umkreis erweitern“ fehlt")
        XCTAssertTrue(app.buttons["Kamera fehlt? Melden"].exists, "„Kamera fehlt? Melden“ fehlt")
        attachScreenshot(of: app, named: "s05-umgebung-leer")
        widen.tap()
        XCTAssertTrue(app.staticTexts["Keine bekannten Kameras"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Umkreis auf'")).firstMatch.exists, "Bei 1 km kein Erweitern mehr")
    }

    @MainActor
    func testLocationDeniedOnMapAndNearby() {
        let app = launchFixtureApp(["-LBFixtureLocation", "denied"])
        let location = app.buttons["map.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 10))
        XCTAssertTrue(location.label.contains("Standortzugriff ausgeschaltet"), location.label)
        location.tap()
        XCTAssertTrue(app.alerts["Standortzugriff ist ausgeschaltet"].waitForExistence(timeout: 5), "Hinweis „ausgeschaltet“ fehlt")
        attachScreenshot(of: app, named: "s06-karte-verweigert")
        app.alerts.buttons["Abbrechen"].tap()

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Standortzugriff ausgeschaltet"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "Einstellungen öffnen", in: app).exists, "Weg in die Einstellungen fehlt")
        XCTAssertTrue(app.buttons["Ort suchen"].firstMatch.exists, "Alternative „Ort suchen“ fehlt")
        attachScreenshot(of: app, named: "s06-umgebung-verweigert")
    }

    /// Noch nicht gefragt: Erklärung vor der Systemfrage; Herunterwischen schließt ohne Abfrage,
    /// „Standort verwenden“ in der Umgebung erteilt (Fixture) die Erlaubnis.
    @MainActor
    func testLocationPrimerOnMapAndNearby() {
        let app = launchFixtureApp(["-LBFixtureLocation", "notDetermined"])
        let location = app.buttons["map.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 10))
        location.tap()
        let title = app.staticTexts["Standort verwenden?"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Primer der Karte fehlt")
        XCTAssertTrue(app.buttons["locationPrimer.continue"].exists, "Knopf „Weiter“ im Primer fehlt")
        XCTAssertFalse(app.buttons["locationPrimer.cancel"].exists, "Knopf „Nicht jetzt“ sollte entfernt sein")
        attachScreenshot(of: app, named: "s07-karte-primer")
        // Sheet durch Herunterwischen schließen: darf keine Systemabfrage auslösen.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Primer lässt sich nicht durch Herunterwischen schließen")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 1), "Unerwarteter Systemdialog nach Herunterwischen")

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Standort für die Umgebung"].waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "s07-umgebung-primer")
        app.buttons["Standort verwenden"].tap()
        XCTAssertTrue(
            app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10),
            "Nach der Erlaubnis zeigt die Umgebung keine Kameras"
        )
    }

    @MainActor
    func testLocationUnavailableInNearby() {
        let app = launchFixtureApp(["-LBFixtureLocation", "unavailable"])
        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.staticTexts["Standort nicht verfügbar"].waitForExistence(timeout: 20), "Zustand „nicht verfügbar“ fehlt")
        XCTAssertTrue(app.buttons["Erneut versuchen"].firstMatch.exists)
        attachScreenshot(of: app, named: "s08-umgebung-kein-fix")
    }

    // MARK: Hinweise (F-30, F-32, F-33, F-38)

    /// Stromsparmodus und Hintergrundaktualisierung aus: Passive Hinweise sind eingeschränkt, mit Gründen.
    @MainActor
    func testPassiveLimitedInLowPowerMode() {
        let app = launchFixtureApp(["-LBFixtureSystem", "lowPower,backgroundRefreshOff"])
        openWarningSettings(in: app)
        enablePassiveHints(in: app)
        XCTAssertTrue(element(containing: "Stromsparmodus", in: app).waitForExistence(timeout: 5), "Grund „Stromsparmodus“ fehlt")
        attachScreenshot(of: app, named: "s09-passiv-eingeschraenkt")
        tab("Karte", in: app).tap()
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(waitForValue(status, containing: "Passiv eingeschränkt"), "Kartenstatus: \(String(describing: status.value))")
    }

    /// Kein Standort verfügbar während der Sitzung: Status „Eingeschränkt“ mit Grund in den Details.
    @MainActor
    func testSessionLimitedWithoutLocation() {
        let app = launchFixtureApp(["-LBFixtureLocation", "unavailable"])
        startSession(in: app)
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(waitForValue(status, containing: "Eingeschränkt", timeout: 15), "Status nicht eingeschränkt: \(String(describing: status.value))")
        attachScreenshot(of: app, named: "s09-sitzung-ohne-standort")
        status.tap()
        XCTAssertTrue(app.navigationBars["Unterwegs-Hinweise"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Eingeschränkt"].firstMatch.exists, "Abschnitt „Eingeschränkt“ fehlt")
        app.buttons["warningSession.stop"].tap()
        let off = NSPredicate(format: "value == 'Hinweise'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: off, object: status)], timeout: 5), .completed, "Sitzung endet nicht")
    }

    /// Ungefährer Standort: Hinweise sind nicht möglich; die Sitzung meldet das.
    @MainActor
    func testApproximateLocationLimitsSession() {
        let app = launchFixtureApp(["-LBFixtureLocation", "approximate"])
        startSession(in: app)
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(waitForValue(status, containing: "Eingeschränkt"), "Ungefährer Standort nicht gemeldet: \(String(describing: status.value))")
        attachScreenshot(of: app, named: "s10-ungefaehr")
    }

    /// Ungefährer Standort in der Umgebung: Hinweis auf die Ungenauigkeit über der Liste;
    /// das Detail nennt keine Entfernung.
    @MainActor
    func testApproximateLocationMarksNearbyAndDetail() {
        let app = launchFixtureApp(["-LBFixtureLocation", "approximate"])
        tab("Umgebung", in: app).tap()
        let hint = app.descendants(matching: .any)["nearby.approximate"].firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 10), "Hinweis auf ungenauen Standort fehlt")
        expectKnownIssue("OFFEN-06: Unter iOS 26.5 meldet das Label-Symbol „Ortungsdienste Deaktiviert“ statt des Hinweistexts", when: isIOS26) {
            XCTAssertTrue(hint.label.contains("1,5 km"), hint.label)
        }
        attachScreenshot(of: app, named: "s10-umgebung-ungenau")
        app.buttons.matching(identifier: "nearby.row").firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Bauform"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Entfernung"].exists, "Detail nennt bei ungenauem Standort eine Entfernung")
    }

    /// Standort verweigert: Der Start führt zur Erklärung mit Weg in die Einstellungen.
    @MainActor
    func testSessionStartWithDeniedLocationExplainsSettings() {
        let app = launchFixtureApp(["-LBFixtureLocation", "denied"])
        app.buttons["warningStatusButton"].tap()
        let start = app.buttons["warningSession.start"]
        scrollTo(start, in: app)
        start.tap()
        XCTAssertTrue(element(containing: "Einstellungen öffnen", in: app).waitForExistence(timeout: 5), "Weg in die Einstellungen fehlt")
        attachScreenshot(of: app, named: "s11-start-verweigert")
        XCTAssertFalse(waitForValue(app.buttons["warningStatusButton"], containing: "Hinweise an", timeout: 1))
    }

    /// Mitteilungen verweigert: Testhinweis meldet, dass er nicht möglich ist.
    @MainActor
    func testTestHintWithNotificationsDenied() {
        let app = launchFixtureApp(["-LBFixtureNotifications", "denied"])
        openWarningSettings(in: app)
        let button = app.buttons["warnings.testHint"]
        scrollTo(button, in: app)
        button.tap()
        let result = app.staticTexts["warnings.testHintResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("nicht möglich"), result.label)
        attachScreenshot(of: app, named: "s12-testhinweis-verweigert")
    }

    // MARK: Datenstand (F-44, F-45)

    @MainActor
    func testManualUpdateCheckOutcomes() {
        let outcomes = [
            ("upToDate", "Die Kameradaten sind aktuell."),
            ("updated", "Neue Kameradaten wurden geprüft und aktiviert."),
            ("failed", "Prüfung fehlgeschlagen"),
            ("appUpdateRequired", "Für neue Kameradaten ist ein App-Update nötig."),
        ]
        for (outcome, text) in outcomes {
            let app = launchFixtureApp(["-LBFixtureUpdates", outcome])
            tab("Mehr", in: app).tap()
            app.buttons["more.dataStatus"].tap()
            let check = app.buttons["dataStatus.check"]
            scrollTo(check, in: app)
            check.tap()
            XCTAssertTrue(element(containing: text, in: app).waitForExistence(timeout: 10), "„\(outcome)“: Ergebnis „\(text)“ fehlt")
            attachScreenshot(of: app, named: "s13-update-\(outcome)")
            app.terminate()
        }
    }

    // MARK: Meldungen (F-54)

    @MainActor
    func testReportDailyLimitBlocksSending() {
        let app = launchFixtureApp(["-LBFixtureReportQuotaUsed", "10"])
        openReportForm(in: app)
        let failure = app.descendants(matching: .any)["report.failure"]
        let toPreview = app.buttons["report.toPreview"]
        scrollTo(toPreview, in: app)
        toPreview.tap()
        XCTAssertTrue(app.textViews["report.preview.text"].waitForExistence(timeout: 5), "Vorschau erscheint nicht")
        scrollTo(failure, in: app)
        XCTAssertTrue(failure.exists, "Tageslimit wird nicht angezeigt")
        XCTAssertTrue(failure.label.contains("erst morgen"), failure.label)
        let send = app.buttons["report.send"]
        scrollTo(send, in: app)
        XCTAssertFalse(send.isEnabled, "Senden trotz Tageslimit möglich")
        attachScreenshot(of: app, named: "s14-tageslimit")
    }

    /// Antwort ohne Note-ID: Fehler mit Warnung vor doppelter Meldung; der zweite Versuch gelingt.
    @MainActor
    func testReportInvalidResponseWarnsAboutDuplicates() {
        let app = launchFixtureApp(["-LBFixtureReportFailure", "invalidResponse"])
        openReportForm(in: app)
        let toPreview = app.buttons["report.toPreview"]
        scrollTo(toPreview, in: app)
        toPreview.tap()
        consent(in: app)
        let send = app.buttons["report.send"]
        scrollTo(send, in: app)
        send.tap()
        let failure = app.descendants(matching: .any)["report.failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.contains("Möglicherweise ist die Meldung trotzdem angekommen"), failure.label)
        attachScreenshot(of: app, named: "s15-antwort-unvollstaendig")
        scrollTo(send, in: app)
        send.tap()
        XCTAssertTrue(app.staticTexts["report.sent"].waitForExistence(timeout: 10), "Zweiter Versuch gelingt nicht")
    }

    @MainActor
    func testReportRateLimitedMessage() {
        let app = launchFixtureApp(["-LBFixtureReportFailure", "rateLimited"])
        openReportForm(in: app)
        let toPreview = app.buttons["report.toPreview"]
        scrollTo(toPreview, in: app)
        toPreview.tap()
        consent(in: app)
        let send = app.buttons["report.send"]
        scrollTo(send, in: app)
        send.tap()
        let failure = app.descendants(matching: .any)["report.failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.contains("zu viele Anfragen"), failure.label)
        XCTAssertFalse(failure.label.contains("Möglicherweise"), "429 ist eindeutig nicht angelegt")
        attachScreenshot(of: app, named: "s16-zu-viele-anfragen")
    }

    // MARK: Hilfen

    @MainActor
    private func startSession(in app: XCUIApplication) {
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        status.tap()
        let start = app.buttons["warningSession.start"]
        scrollTo(start, in: app)
        start.tap()
        XCTAssertFalse(start.waitForExistence(timeout: 3) && start.isHittable, "Start-Sheet schließt nicht")
    }

    @MainActor
    private func openWarningSettings(in app: XCUIApplication) {
        tab("Mehr", in: app).tap()
        app.buttons["more.warnings"].tap()
        XCTAssertTrue(app.navigationBars["Hinweise"].waitForExistence(timeout: 5))
    }

    /// „Kamera fehlt?“ aus der Umgebung bis zum Formular (Duplikatfrage mit „Nein“).
    @MainActor
    private func openReportForm(in app: XCUIApplication) {
        tab("Umgebung", in: app).tap()
        let report = app.buttons["nearby.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        report.tap()
        let no = app.buttons["report.duplicate.no"]
        XCTAssertTrue(no.waitForExistence(timeout: 10), "Duplikatfrage erscheint nicht")
        no.tap()
        let position = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Per GPS'")).firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 10), "Formular erscheint nicht")
    }

    @MainActor
    private func consent(in app: XCUIApplication) {
        let toggle = app.switches["report.consent"]
        flip(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1", "Einwilligung nicht gesetzt")
    }
}
