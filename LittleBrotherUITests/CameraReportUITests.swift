import XCTest

/// Meldungen als anonyme OSM-Note im Fixture-Modus: fester GPS-Fix (8 m), fester Kompass (135°),
/// Fake-Client mit fester Note-ID. Es geht nie eine Anfrage an OpenStreetMap.
/// Screenshots als Anhänge (Doku und visuelle Prüfung).
final class CameraReportUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// „Kamera fehlt?“ von der Karte: Duplikatfrage, Formular mit Kompass, Vorschau, erster Versuch
    /// offline (Eingaben bleiben), „Erneut versuchen“, Erfolgsanzeige.
    @MainActor
    func testReportMissingCamera() {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureReportOfflineOnce"])
        app.launch()
        completeOnboarding(app)

        let report = app.buttons["map.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 10), "Einstieg „Kamera fehlt?“ auf der Karte fehlt")
        // Erst wenn die Karte Kameras zeigt, ist sie bereit (wie im Rundgang); unter Last kann ein
        // sehr früher Tipp ins Leere gehen, daher höchstens zwei Wiederholungen.
        let cluster = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label BEGINSWITH 'Gruppe mit'"))
            .firstMatch
        XCTAssertTrue(cluster.waitForExistence(timeout: 20), "Karte zeigt keine Kameras")

        // Im Fixture-Bestand liegt eine Kamera genau am festen Standort.
        let no = app.buttons["report.duplicate.no"]
        for _ in 0..<3 {
            report.tap()
            if no.waitForExistence(timeout: 10) { break }
            attachScreenshot(of: app, named: "r00-nach-tipp")
        }
        XCTAssertTrue(no.exists, "„Ist es diese?“ erscheint nicht")
        // Am festen Standort liegen im Fixture-Bestand mehrere Kameras.
        XCTAssertTrue(app.staticTexts["Ist es eine dieser Kameras?"].exists)
        attachScreenshot(of: app, named: "r01-ist-es-diese")
        no.tap()

        let accuracy = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Per GPS, Genauigkeit ca. 8")).firstMatch
        XCTAssertTrue(accuracy.waitForExistence(timeout: 5), "Position fehlt im Formular")
        attachScreenshot(of: app, named: "r02-formular")
        tapOption("Kuppel", in: app)
        tapOption("Wand", in: app)

        let compass = app.buttons["report.compass.start"]
        scroll(to: compass, in: app)
        compass.tap()
        let capture = app.buttons["report.compass.capture"]
        scroll(to: capture, in: app)
        capture.tap()
        XCTAssertTrue(app.staticTexts["Südost (135°)"].waitForExistence(timeout: 5), "Blickrichtung nicht übernommen")

        let description = app.textFields["report.description"]
        scroll(to: description, in: app)
        description.tap()
        description.typeText("Am Eingang, blickt auf den Platz")
        attachScreen(named: "r03-formular-ausgefuellt")

        let toPreview = app.buttons["report.toPreview"]
        scroll(to: toPreview, in: app)
        toPreview.tap()

        let text = app.textViews["report.preview.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Vorschau erscheint nicht")
        XCTAssertTrue(noteText(text).contains("Fehlende Überwachungskamera (gemeldet über die App LittleBrother)."), noteText(text))
        XCTAssertTrue(noteText(text).contains("camera:type=dome, camera:mount=wall, camera:direction=135"), noteText(text))
        XCTAssertTrue(noteText(text).contains("Beschreibung: Am Eingang, blickt auf den Platz"), noteText(text))
        XCTAssertTrue(noteText(text).contains("Position per GPS, Genauigkeit ca. 8 m."), noteText(text))
        attachScreenshot(of: app, named: "r04-vorschau")

        let send = app.buttons["report.send"]
        scroll(to: send, in: app)
        XCTAssertFalse(send.isEnabled, "Senden ohne Einwilligung möglich")
        attachScreenshot(of: app, named: "r05-einwilligung")
        consent(in: app)
        XCTAssertTrue(send.isEnabled)
        send.tap()

        let failure = app.descendants(matching: .any)["report.failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10), "Offline-Fehler erscheint nicht")
        XCTAssertTrue(failure.label.contains("Keine Internetverbindung"), failure.label)
        scroll(to: send, in: app)
        XCTAssertEqual(send.label, "Erneut versuchen")
        attachScreenshot(of: app, named: "r06-offline")
        // Der Vorschautext liegt weiter oben; er muss unverändert erhalten sein.
        for _ in 0..<6 where !(text.exists && text.isHittable) { app.swipeDown() }
        XCTAssertTrue(noteText(text).contains("Am Eingang"), "Eingaben gingen verloren")
        scroll(to: send, in: app)
        send.tap()

        XCTAssertTrue(app.staticTexts["report.sent"].waitForExistence(timeout: 10), "Erfolgsanzeige fehlt")
        XCTAssertTrue(app.staticTexts["Hinweis Nr. 4711"].exists)
        XCTAssertTrue(app.links["report.sent.link"].exists || app.buttons["report.sent.link"].exists)
        attachScreenshot(of: app, named: "r07-gesendet")
        tapDoneButton(in: app, identifier: "report.done", label: "Fertig")
        XCTAssertTrue(report.waitForExistence(timeout: 5))
    }

    /// „Problem mit dieser Kamera melden“ aus den Kameradetails: „Angaben falsch“ braucht eine
    /// Beschreibung; die Note verweist auf das OSM-Objekt.
    @MainActor
    func testReportCameraProblem() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons["nearby.report"].waitForExistence(timeout: 5), "Einstieg „Kamera fehlt?“ in der Umgebung fehlt")
        let row = app.buttons.matching(identifier: "nearby.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()

        let reportProblem = app.buttons["detail.reportProblem"]
        XCTAssertTrue(app.staticTexts["Bauform"].waitForExistence(timeout: 5))
        scroll(to: reportProblem, in: app)
        attachScreenshot(of: app, named: "p01-detail")
        reportProblem.tap()

        tapOption("Die Angaben sind falsch", in: app)
        let toPreview = app.buttons["report.toPreview"]
        scroll(to: toPreview, in: app)
        XCTAssertFalse(toPreview.isEnabled, "„Angaben falsch“ ohne Beschreibung möglich")
        let description = app.textFields["report.description"]
        scroll(to: description, in: app)
        description.tap()
        description.typeText("Ist eine Kuppelkamera")
        attachScreen(named: "p02-formular")
        scroll(to: toPreview, in: app)
        toPreview.tap()

        let text = app.textViews["report.preview.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(noteText(text).contains("Angaben zu einer Überwachungskamera sind falsch (gemeldet über die App LittleBrother)."), noteText(text))
        XCTAssertTrue(noteText(text).contains("OSM-Objekt: https://www.openstreetmap.org/node/"), noteText(text))
        XCTAssertTrue(noteText(text).contains("Beschreibung: Ist eine Kuppelkamera"), noteText(text))
        attachScreenshot(of: app, named: "p03-vorschau")

        let send = app.buttons["report.send"]
        scroll(to: send, in: app)
        consent(in: app)
        send.tap()
        XCTAssertTrue(app.staticTexts["report.sent"].waitForExistence(timeout: 10), "Erfolgsanzeige fehlt")
        attachScreenshot(of: app, named: "p04-gesendet")
        tapDoneButton(in: app, identifier: "report.done", label: "Fertig")
        XCTAssertTrue(reportProblem.waitForExistence(timeout: 5))
    }

    // MARK: Hilfen

    /// Inhalt der Note-Vorschau (UITextView: Text steht im Wert, nicht im Label).
    @MainActor
    private func noteText(_ element: XCUIElement) -> String {
        element.value as? String ?? ""
    }

    /// Zeile eines Inline-Pickers im Formular.
    @MainActor
    private func tapOption(_ label: String, in app: XCUIApplication) {
        let option = app.buttons[label].firstMatch
        scroll(to: option, in: app)
        option.tap()
    }

    /// Schließt eine offene Bildschirmtastatur über „Fertig“ in der Tastaturleiste.
    /// Funktioniert mit und ohne Bildschirmtastatur.
    @MainActor
    private func dismissKeyboardIfPresent(in app: XCUIApplication) {
        let keyboardDone = app.buttons["report.keyboard.done"].firstMatch
        if app.keyboards.count > 0 {
            if keyboardDone.waitForExistence(timeout: 2), keyboardDone.isHittable {
                keyboardDone.tap()
                _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
                return
            }
            for label in ["Fertig", "Done"] {
                let button = app.toolbars.buttons[label].firstMatch
                if button.exists && button.isHittable {
                    button.tap()
                    _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
                    return
                }
            }
        } else if keyboardDone.exists && keyboardDone.isHittable {
            keyboardDone.tap()
        }
    }

    /// Wischt im Formularbereich (nie auf einer offenen Tastatur).
    @MainActor
    private func swipeForm(up: Bool, in app: XCUIApplication) {
        let height = app.frame.height
        let lowerY: CGFloat
        if app.keyboards.count > 0 {
            let keyboardTop = app.keyboards.firstMatch.frame.minY
            lowerY = max(0.28, min(0.72, (keyboardTop - 32) / max(height, 1)))
        } else {
            lowerY = 0.72
        }
        let upperY: CGFloat = min(0.24, lowerY - 0.12)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? lowerY : upperY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? upperY : lowerY))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// Listen erzeugen Zeilen erst beim Scrollen: erst Tastatur schließen, kurz warten, dann im
    /// Formularbereich nach unten und notfalls wieder nach oben scrollen, bis das Element erreichbar ist.
    @MainActor
    private func scroll(to element: XCUIElement, in app: XCUIApplication) {
        dismissKeyboardIfPresent(in: app)
        _ = element.waitForExistence(timeout: 3)
        for direction in [true, false] {
            for _ in 0..<8 where !(element.exists && element.isHittable) {
                swipeForm(up: direction, in: app)
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) nicht erreichbar")
    }

    /// Gesamter Bildschirm inkl. Systemtastatur (`app.screenshot()` blendet die Tastatur aus).
    @MainActor
    private func attachScreen(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Schalter der Einwilligung; tippt auf den Schalter selbst, nicht auf den Text.
    @MainActor
    private func consent(in app: XCUIApplication) {
        let toggle = app.switches["report.consent"]
        scroll(to: toggle, in: app)
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1", "Einwilligung nicht gesetzt")
    }
}
