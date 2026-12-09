import XCTest

/// Wächter für die englische Oberfläche: fährt im Fixture-Modus durch alle wichtigen Screens,
/// sammelt alle sichtbaren Texte (Statictexts, Buttons, Navigationstitel, Schalter, Picker,
/// Textfelder) und schlägt fehl, wenn ein Text Umlaute/ß oder ein häufiges deutsches Wort
/// enthält. Eigennamen, OSM-Tags und Ortsnamen der Fixtures sind per Allowlist ausgenommen.
final class EnglishGuardUITests: XCTestCase {
    /// Wörter, die in der englischen UI auf nicht übersetzte deutsche Texte hindeuten.
    /// Nur Wörter, die kein englisches Wort sind („an“, „die“, „Position“, „Filter“ fehlen bewusst).
    private static let germanWords: Set<String> = [
        "und", "nicht", "oder", "mit", "bei", "für", "auf", "dem", "den", "der", "das", "ein", "eine",
        "kein", "keine", "wird", "werden", "ist", "sind", "wenn", "auch", "nur", "noch", "schon",
        "kamera", "kameras", "hinweis", "hinweise", "einstellungen", "karte", "weiter", "fertig",
        "unbekannt", "bauform", "zurück", "abbrechen", "mehr", "umgebung", "datenschutz", "standort",
        "meldung", "meldungen", "melden", "ort", "daten", "datenstand", "fehler", "sitzung", "starten",
        "beenden", "mitteilung", "mitteilungen", "ja", "nein", "aus", "genau", "immer", "erlaubt",
        "ändern", "fest", "kuppel", "schwenkbar", "wand", "mast", "decke", "blickrichtung", "montage",
        "quelle", "quellen", "lizenz", "lizenzen", "rechtliches", "über", "einführung", "zurücksetzen",
        "speicher", "aktualisierung", "verfügbar", "eingeschränkt", "aktiv", "passiv", "ruhezeit",
        "ruhezeiten", "sparsam", "ausgeglichen", "präzise", "fahrrad", "auto", "zu", "fuß", "ton",
        "entfernung", "umkreis", "kartenmitte", "suchen", "senden", "prüfen", "jetzt", "bitte",
        "diagnose", "berechtigungen", "ortungsdienste", "stromsparmodus", "hintergrundaktualisierung",
        "mitwirkende",
    ]

    /// Zulässige Tokens: Eigennamen, Abkürzungen, OSM-Tags, Ortsnamen der Fixtures.
    private static let allowedTokens: Set<String> = [
        "LittleBrother", "OpenStreetMap", "OSM", "OSMF", "ODbL", "GRDB", "Apple", "Maps", "iOS", "iPhone",
        "StVO", "DDG", "Impressum", "ALPR", "PTZ", "GPS", "HTTP", "MIT", "SQLite", "openstreetmap", "org",
        "osmfoundation", "copyright", "Alexanderplatz", "Berliner", "Dom", "Berlin", "Hamburg",
        "Hauptbahnhof", "Mitte", "Germany", "Deutschland", "camera", "type", "mount", "direction",
        "surveillance", "zone", "man_made", "man", "made",
        "Meta", "EssilorLuxottica", "Oakley", "Ray", "Ban", "Brilliant", "Labs", "Frame", "Halo",
        "Mentra", "Live", "Rokid", "Snap", "Spectacles", "Quest", "Nuance", "Bluetooth", "BLE",
        "UUID", "GitHub", "JSON", "Markdown", "dBm", "LED", "HmbBfDI", "StGB", "KUG", "DSGVO",
        "GDPR", "TDDDG", "Hey",
    ]

    /// Ganze Texte, die absichtlich deutsch sind (z. B. die OSM-Note für deutsche Freiwillige).
    private static let allowedTexts: Set<String> = []

    private var findings: [String] = []

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testEnglishScreensContainNoGerman() throws {
        let app = launchFixtureApp(["-LBFixtureGlasses", "meta"], skipOnboarding: false, language: "en")

        // Einführung (drei Seiten).
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 20), "Introduction does not appear")
        try audit(app, screen: "Introduction 1")
        next.tap()
        try audit(app, screen: "Introduction 2")
        next.tap()
        let finish = app.buttons["onboarding.finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        try audit(app, screen: "Introduction 3")
        finish.tap()

        // Karte.
        XCTAssertTrue(tab("Map", in: app).waitForExistence(timeout: 10), "Tab “Map” missing")
        let marker = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
            .firstMatch
        _ = marker.waitForExistence(timeout: 15)
        try audit(app, screen: "Map")

        // Filter.
        app.buttons["map.filter"].tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5), "Filter sheet does not open")
        try audit(app, screen: "Filter")
        app.swipeUp()
        try audit(app, screen: "Filter (bottom)")
        tapDoneButton(in: app, navigationBar: "Filter", label: "Done")

        // Kurzinfo → Details → Problem melden.
        if marker.exists {
            marker.tap()
            let details = app.buttons["quickInfo.details"]
            XCTAssertTrue(details.waitForExistence(timeout: 5), "Quick info does not appear")
            try audit(app, screen: "Quick info")
            details.tap()
            XCTAssertTrue(app.descendants(matching: .any)["detail.content"].waitForExistence(timeout: 5))
            try audit(app, screen: "Camera details")
            let reportProblem = app.buttons["detail.reportProblem"]
            for _ in 0..<6 where !(reportProblem.exists && reportProblem.isHittable) { app.swipeUp() }
            try audit(app, screen: "Camera details (bottom)")
            if reportProblem.exists {
                reportProblem.tap()
                XCTAssertTrue(app.navigationBars["Report a Problem"].waitForExistence(timeout: 5), "Problem report does not open")
                try audit(app, screen: "Report a problem")
                dismissSheet(app)
            }
            tapBackButton(in: app)
        } else {
            XCTFail("Map shows no single camera marker")
        }

        // Unterwegs-Start-Sheet (inkl. StVO-Hinweis bei „Car“).
        let status = app.buttons["warningStatusButton"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Alert status button missing")
        status.tap()
        XCTAssertTrue(app.navigationBars["Alerts on the Go"].waitForExistence(timeout: 5), "Start sheet does not open")
        try audit(app, screen: "Start alerts")
        let car = app.buttons["Car"].firstMatch
        if car.waitForExistence(timeout: 3) { car.tap() } else { app.staticTexts["Car"].firstMatch.tap() }
        app.swipeUp()
        try audit(app, screen: "Start alerts (car)")
        dismissSheet(app)

        // Kamera melden: Duplikatfrage, Formular, Vorschau.
        let report = app.buttons["map.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let no = app.buttons["report.duplicate.no"]
        XCTAssertTrue(no.waitForExistence(timeout: 15), "Duplicate check does not appear")
        try audit(app, screen: "Report camera: duplicate check")
        no.tap()
        // Das Formular ist eine lange Liste; untere Zeilen erscheinen erst nach dem Scrollen.
        XCTAssertTrue(app.staticTexts["Type"].firstMatch.waitForExistence(timeout: 15), "Report form does not appear")
        try audit(app, screen: "Report camera: form")
        let toPreview = app.buttons["report.toPreview"]
        for _ in 0..<8 where !(toPreview.exists && toPreview.isHittable) {
            app.swipeUp()
            try audit(app, screen: "Report camera: form (scrolled)")
        }
        XCTAssertTrue(toPreview.exists && toPreview.isHittable, "“Continue to Preview” not reachable")
        if toPreview.exists && toPreview.isHittable {
            toPreview.tap()
            // Der Sendeknopf liegt unter dem Falz und ist in der Liste erst nach dem Scrollen vorhanden;
            // der Vorschautext steht oben und belegt, dass die Vorschau offen ist.
            let previewText = app.textViews["report.preview.text"]
            if !previewText.waitForExistence(timeout: 10), toPreview.exists, toPreview.isHittable {
                toPreview.tap()
            }
            XCTAssertTrue(previewText.waitForExistence(timeout: 15), "Report preview does not appear")
            try audit(app, screen: "Report camera: preview")
            app.swipeUp()
            try audit(app, screen: "Report camera: preview (bottom)")
        }
        dismissSheet(app)

        // Umgebung.
        tab("Nearby", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        try audit(app, screen: "Nearby")
        app.buttons["Place"].tap()
        XCTAssertTrue(app.staticTexts["No place selected"].firstMatch.waitForExistence(timeout: 5))
        try audit(app, screen: "Nearby (no place)")
        app.buttons["Search for a Place"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Choose Reference Point"].waitForExistence(timeout: 5))
        try audit(app, screen: "Place search")
        // Die Suche schließt erst mit einer Auswahl (Fixture: feste Beispielorte, kein Netz).
        app.typeText("Dom")
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Berliner Dom'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "No search suggestion")
        try audit(app, screen: "Place search (suggestions)")
        suggestion.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        try audit(app, screen: "Nearby (place)")
        app.buttons["Location"].firstMatch.tap()

        // Brillen / Glasses.
        tab("Glasses", in: app).tap()
        XCTAssertTrue(app.staticTexts["Foreground Bluetooth Only"].waitForExistence(timeout: 5), "Glasses intro does not appear")
        try audit(app, screen: "Glasses Intro")
        let enableReports = app.buttons["glasses.intro.enableReports"]
        reach(enableReports, in: app)
        try audit(app, screen: "Glasses Intro (bottom)")
        enableReports.tap()

        let startGlasses = app.buttons["glasses.start"]
        XCTAssertTrue(startGlasses.waitForExistence(timeout: 5), "Glasses start button missing")
        try audit(app, screen: "Glasses Idle")
        startGlasses.tap()

        let hit = app.descendants(matching: .any)["glasses.hit.meta"]
        XCTAssertTrue(hit.waitForExistence(timeout: 5), "Meta hit missing")
        try audit(app, screen: "Glasses Scanning")
        app.swipeUp()
        try audit(app, screen: "Glasses Scanning (bottom)")

        let inspect = app.buttons["glasses.inspect"]
        reach(inspect, in: app)
        inspect.tap()
        XCTAssertTrue(app.navigationBars["Spotting Camera Glasses"].waitForExistence(timeout: 5), "Glasses info does not open")
        try audit(app, screen: "Glasses Info")
        app.swipeUp()
        try audit(app, screen: "Glasses Info (scrolled)")
        app.swipeUp()
        try audit(app, screen: "Glasses Info (bottom)")
        tapBackButton(in: app)

        let stopGlasses = app.buttons["glasses.stop"]
        reach(stopGlasses, in: app)
        stopGlasses.tap()
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertTrue(app.descendants(matching: .any)["glasses.summary"].waitForExistence(timeout: 5), "Glasses scan does not stop")

        let reportButton = app.buttons["glasses.report"]
        reach(reportButton, in: app)
        try audit(app, screen: "Glasses Finished")
        reportButton.tap()
        XCTAssertTrue(app.navigationBars["Technical Report"].waitForExistence(timeout: 5), "Glasses report does not open")
        try audit(app, screen: "Glasses Report")
        app.swipeUp()
        try audit(app, screen: "Glasses Report (bottom)")
        dismissSheet(app)

        // Mehr und Unterseiten.
        tab("More", in: app).tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
        try audit(app, screen: "More")

        let pages: [(cell: String, title: String)] = [
            ("more.warnings", "Alerts"),
            ("more.dataStatus", "Data Status & Storage"),
            ("more.licenses", "Sources & Licenses"),
            ("more.privacy", "Privacy"),
            ("more.legal", "About & Legal"),
        ]
        for page in pages {
            let cell = app.buttons[page.cell].firstMatch
            for _ in 0..<8 where !(cell.exists && cell.isHittable) { app.swipeUp() }
            cell.tap()
            XCTAssertTrue(app.navigationBars[page.title].waitForExistence(timeout: 5), "\(page.title) does not open")
            try audit(app, screen: page.title)
            app.swipeUp()
            try audit(app, screen: "\(page.title) (scrolled)")
            app.swipeUp()
            try audit(app, screen: "\(page.title) (bottom)")

            if page.cell == "more.warnings" {
                let diagnostics = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Diagnostics'")).firstMatch
                for _ in 0..<4 where !(diagnostics.exists && diagnostics.isHittable) { app.swipeUp() }
                XCTAssertTrue(diagnostics.exists, "Diagnostics link missing")
                diagnostics.tap()
                XCTAssertTrue(app.navigationBars["Alert Diagnostics"].waitForExistence(timeout: 5), "Diagnostics does not open")
                try audit(app, screen: "Alert Diagnostics")
                app.swipeUp()
                try audit(app, screen: "Alert Diagnostics (bottom)")
                tapBackButton(in: app)
                XCTAssertTrue(app.navigationBars["Alerts"].waitForExistence(timeout: 5))
            }
            if page.cell == "more.privacy" {
                let reset = app.buttons["privacy.reset"]
                for _ in 0..<8 where !(reset.exists && reset.isHittable) { app.swipeUp() }
                reset.tap()
                let confirm = app.buttons["Reset"]
                XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Reset confirmation missing")
                try audit(app, screen: "Privacy (reset confirmation)")
                dismissConfirmationPopover(confirmButton: confirm, cancelLabel: "Cancel", in: app)
            }
            tapBackButton(in: app)
            XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
        }

        let onboarding = app.buttons["more.onboarding"]
        for _ in 0..<8 where !(onboarding.exists && onboarding.isHittable) { app.swipeUp() }
        onboarding.tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 5))
        try audit(app, screen: "Introduction (again)")

        XCTAssertTrue(findings.isEmpty, "German text in the English UI:\n" + findings.joined(separator: "\n"))
    }

    /// Schließt das oberste Sheet und wartet, bis es weg ist; ein Tipp während des Zufahrens geht sonst verloren.
    @MainActor
    private func dismissSheet(_ app: XCUIApplication) {
        dismissTopSheet(labels: ["Cancel", "Done"], in: app)
    }

    // MARK: - Sammeln und Prüfen

    private static let collectedTypes: Set<XCUIElement.ElementType> = [
        .staticText, .button, .navigationBar, .switch, .toggle, .picker, .pickerWheel, .segmentedControl,
        .textField, .searchField, .tab, .tabBar, .link, .datePicker,
    ]

    @MainActor
    private func audit(_ app: XCUIApplication, screen: String) throws {
        var texts: [(type: String, text: String)] = []
        collect(try app.snapshot(), into: &texts)
        var seen = Set<String>()
        for item in texts where seen.insert(item.text).inserted {
            if let reason = Self.germanReason(in: item.text) {
                let finding = "Screen “\(screen)”, \(item.type): “\(item.text)” (\(reason))"
                findings.append(finding)
                XCTFail(finding)
            }
        }
    }

    private func collect(_ snapshot: any XCUIElementSnapshot, into texts: inout [(type: String, text: String)]) {
        // Kartenbeschriftungen stammen von Apple Maps (deutsche Ortsnamen) und sind keine App-Texte.
        if snapshot.elementType == .map || snapshot.identifier == "map.view" { return }
        if Self.collectedTypes.contains(snapshot.elementType) {
            let type = String(describing: snapshot.elementType)
            for candidate in [snapshot.label, snapshot.identifier, snapshot.placeholderValue ?? "", snapshot.value as? String ?? ""]
            where !candidate.isEmpty {
                texts.append((type, candidate))
            }
        }
        for child in snapshot.children {
            collect(child, into: &texts)
        }
    }

    /// Grund, warum ein Text als deutsch gilt – oder nil.
    static func germanReason(in text: String) -> String? {
        if allowedTexts.contains(text) { return nil }
        let tokens = text.split { !$0.isLetter }.map(String.init)
        for token in tokens where !allowedTokens.contains(token) {
            if token.unicodeScalars.contains(where: { "äöüßÄÖÜ".unicodeScalars.contains($0) }) {
                return "umlaut in “\(token)”"
            }
            if germanWords.contains(token.lowercased()) {
                return "German word “\(token)”"
            }
        }
        return nil
    }
}
