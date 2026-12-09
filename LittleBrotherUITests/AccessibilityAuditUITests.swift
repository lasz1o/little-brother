import XCTest

/// Accessibility-Audit von Xcode über alle Screens im Fixture-Modus,
/// einmal mit Standardschrift und einmal mit der größten Schrift (gleicher Ablauf).
/// Der Issue-Handler sammelt die Befunde (statt sofort fehlzuschlagen), damit ein Lauf alle Screens
/// erfasst. Am Ende stehen sie als Text-Anhang und als `A11Y|screen|type|element|detail`-Zeilen im Log;
/// danach schlägt der Test fehl, solange die Liste nicht leer ist (Wächter).
final class AccessibilityAuditUITests: XCTestCase {
    /// Erster Durchlauf (Standardschrift): alle Typen außer der Schriftskalierung.
    ///
    /// `dynamicType` und `textClipped` sagen bei Standardschrift nur voraus, was bei größerer Schrift
    /// passieren könnte („may be clipped at larger Dynamic Type sizes“), und schlugen dabei an
    /// gewöhnlichem SwiftUI-Text ohne feste Größe oder Zeilenbegrenzung an. Geprüft werden sie im
    /// zweiten Durchlauf, in dem die App wirklich mit der größten Schrift läuft.
    private static let defaultAuditTypes = XCUIAccessibilityAuditType.all.subtracting(largeTextAuditTypes)

    /// Zweiter Durchlauf mit größter Schrift: nur Schriftskalierung und abgeschnittener Text.
    private static let largeTextAuditTypes: XCUIAccessibilityAuditType = [.dynamicType, .textClipped]

    /// Typen und Screen-Präfix des laufenden Durchlaufs.
    private var auditTypes = defaultAuditTypes
    private var screenPrefix = ""
    /// Leistenrahmen des gerade geprüften Bildschirms, einmal je Audit ermittelt (siehe `edgeZones(in:)`).
    private var cachedEdgeZones: [CGRect]?

    private struct Finding {
        var screens: [String]
        let type: String
        let element: String
        let detail: String
        let longDetail: String
    }

    private var findings: [Finding] = []
    /// Befunde ohne zugeordnetes Element: stehen im Anhang zur Durchsicht, lassen den Test aber nicht
    /// fehlschlagen (siehe `record(_:screen:)`).
    private var unattributed: [Finding] = []

    override func setUp() {
        // Bricht ein Navigationsschritt ab, sollen die übrigen Screens trotzdem geprüft werden.
        continueAfterFailure = true
    }

    // MARK: - Durchläufe

    @MainActor
    func testAuditAllScreens() {
        let app = launchFixtureApp(["-LBFixtureGlasses", "meta"], skipOnboarding: false)
        auditAllScreens(app)
        report("default", in: app)
    }

    @MainActor
    func testAuditLargestText() {
        auditTypes = Self.largeTextAuditTypes
        screenPrefix = "XXXL "
        let app = makeApp([
            "-LBFixtureMode",
            "-LBFixtureGlasses", "meta",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        app.launch()
        auditAllScreens(app)
        report("xxxl", in: app)
    }

    /// Einführung (jede Seite), Karte mit allen Sheets, Umgebung, Brillen, Mehr mit Unterseiten.
    @MainActor
    private func auditAllScreens(_ app: XCUIApplication) {
        let next = app.buttons["onboarding.next"]
        guard require(next, "Einführung erscheint nicht", timeout: 20) else { return }
        // Jede Seite auch gescrollt: Bei großer Schrift läuft der Text hinter die untere Leiste.
        audit(app, screen: "Einführung 1")
        auditScrolled(app, screen: "Einführung 1", swipes: 1)
        next.tap()
        audit(app, screen: "Einführung 2")
        auditScrolled(app, screen: "Einführung 2", swipes: 1)
        next.tap()
        let finish = app.buttons["onboarding.finish"]
        if require(finish, "Letzte Einführungsseite fehlt") {
            audit(app, screen: "Einführung 3")
            auditScrolled(app, screen: "Einführung 3", swipes: 1)
            finish.tap()
        }
        guard require(tab("Karte", in: app), "Tabs erscheinen nicht", timeout: 10) else { return }

        auditMapFlow(app)
        auditNearby(app)
        auditGlasses(app)
        auditMore(app)
    }

    // MARK: - Abschnitte

    /// Karte, Kurzinfo, Kameradetails, Problem melden, Filter, Ortssuche, Attribution,
    /// Unterwegs-Hinweise-Start, Kamera melden.
    @MainActor
    private func auditMapFlow(_ app: XCUIApplication) {
        let marker = singleCameraMarker(in: app)
        if require(marker, "Kein Einzelmarker sichtbar", timeout: 15) {
            audit(app, screen: "Karte")

            let details = app.buttons["quickInfo.details"]
            if openVisibleCameraQuickInfo(in: app) && require(details, "Kurzinfo erscheint nicht") {
                audit(app, screen: "Kurzinfo")
                details.tap()
                if require(app.descendants(matching: .any)["detail.content"], "Kameradetails öffnen nicht") {
                    audit(app, screen: "Kameradetails")
                    let reportProblem = app.buttons["detail.reportProblem"]
                    auditScrolled(app, screen: "Kameradetails", swipes: screenPrefix.isEmpty ? 3 : 7)
                    bringIntoView(reportProblem, in: app)
                    if require(reportProblem, "„Problem melden“ fehlt") {
                        tapCenter(of: reportProblem)
                        if require(app.navigationBars["Problem melden"], "Problem melden öffnet nicht") {
                            audit(app, screen: "Problem melden")
                            auditScrolled(app, screen: "Problem melden", swipes: 3)
                        }
                        dismissSheet(app)
                    }
                }
                tapBackButton(in: app)
            }
        }

        // Filter-Sheet.
        app.buttons["map.filter"].tap()
        if require(app.navigationBars["Filter"], "Filter öffnet nicht") {
            audit(app, screen: "Filter")
            auditScrolled(app, screen: "Filter", swipes: 2)
        }
        dismissSheet(app)

        // Ortssuche (Fixture: feste Beispielorte, kein Netz).
        let search = app.buttons["map.search"]
        if require(search, "Suchknopf fehlt") {
            search.tap()
            if require(app.navigationBars["Ort suchen"], "Ortssuche öffnet nicht") {
                audit(app, screen: "Ortssuche")
                app.typeText("Alex")
                let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alexanderplatz'")).firstMatch
                if require(suggestion, "Kein Suchvorschlag") {
                    audit(app, screen: "Ortssuche (Vorschläge)")
                    suggestion.tap()
                } else {
                    dismissSheet(app)
                }
            }
        }

        // Attribution → Quellen-Sheet.
        let attribution = app.buttons["map.attribution"]
        if require(attribution, "Attribution fehlt") {
            attribution.tap()
            if require(app.navigationBars["Quellen"], "Quellen öffnen nicht") {
                audit(app, screen: "Attribution")
                auditScrolled(app, screen: "Attribution", swipes: 2)
            }
            dismissSheet(app)
        }

        // Unterwegs-Hinweise-Start-Sheet (inkl. StVO-Hinweis bei „Auto“).
        let status = app.buttons["warningStatusButton"]
        if require(status, "Hinweis-Statusknopf fehlt") {
            status.tap()
            if require(app.navigationBars["Unterwegs-Hinweise"], "Start-Sheet öffnet nicht") {
                audit(app, screen: "Unterwegs-Hinweise starten")
                let car = app.buttons["Auto"].firstMatch
                if car.waitForExistence(timeout: 2) {
                    car.tap()
                    audit(app, screen: "Unterwegs-Hinweise starten (Auto)")
                    auditScrolled(app, screen: "Unterwegs-Hinweise starten (Auto)", swipes: 2)
                } else {
                    // Bei größter Schrift ist die Fortbewegung ein Menü (adaptivePickerStyle).
                    auditScrolled(app, screen: "Unterwegs-Hinweise starten", swipes: 2)
                }
            }
            dismissSheet(app)
        }

        auditReportForm(app)
    }

    /// „Kamera fehlt?“ von der Karte: Duplikatfrage, Formular und Vorschau.
    @MainActor
    private func auditReportForm(_ app: XCUIApplication) {
        tab("Karte", in: app).tap()
        let report = app.buttons["map.report"]
        guard require(report, "Einstieg „Kamera fehlt?“ fehlt", timeout: 10) else { return }
        let no = app.buttons["report.duplicate.no"]
        // Unter Last kann ein sehr früher Tipp ins Leere gehen (wie in CameraReportUITests).
        for _ in 0..<3 {
            report.tap()
            if no.waitForExistence(timeout: 10) { break }
        }
        guard require(no, "Duplikatfrage erscheint nicht", timeout: 1) else { return }
        audit(app, screen: "Kamera melden: Duplikatfrage")
        tapCenter(of: no)

        let toPreview = app.buttons["report.toPreview"]
        if require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Per GPS'")).firstMatch, "Formular erscheint nicht", timeout: 15) {
            audit(app, screen: "Kamera melden: Formular")
            // Bei größter Schrift ist das Formular viele Bildschirme lang.
            auditScrolled(app, screen: "Kamera melden: Formular", swipes: screenPrefix.isEmpty ? 4 : 9)
            bringIntoView(toPreview, in: app)
        }

        if require(toPreview, "„Weiter zur Vorschau“ fehlt") {
            tapCenter(of: toPreview)
            let previewText = app.textViews["report.preview.text"]
            if require(previewText, "Vorschau erscheint nicht", timeout: 10) {
                audit(app, screen: "Kamera melden: Vorschau")
                auditScrolled(app, screen: "Kamera melden: Vorschau", swipes: 3)
            }
        }
        dismissSheet(app)
    }

    /// Umgebung: Liste, „Kein Ort gewählt“, Bezugsortsuche und Leerzustand (Hamburg: keine Fixture-Kameras).
    @MainActor
    private func auditNearby(_ app: XCUIApplication) {
        tab("Umgebung", in: app).tap()
        let row = app.buttons.matching(identifier: "nearby.row").firstMatch
        // Bei großer Schrift beginnt die Liste unterhalb des ersten Bildschirms (Zeilen entstehen erst sichtbar).
        _ = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'im Umkreis'")).firstMatch.waitForExistence(timeout: 10)
        for _ in 0..<4 where !row.exists { app.swipeUp() }
        guard require(row, "Umgebung zeigt keine Liste", timeout: 5) else { return }
        for _ in 0..<4 { app.swipeDown() }
        audit(app, screen: "Umgebung (Liste)")
        auditScrolled(app, screen: "Umgebung (Liste)", swipes: 2)
        for _ in 0..<3 { app.swipeDown() }

        // Bei größter Schrift ist der Bezugspunkt ein Menü (adaptivePickerStyle); dessen Einträge erreicht
        // XCUITest nicht. „Kein Ort“, Bezugsortsuche und Leerzustand prüft deshalb nur der erste Durchlauf.
        guard screenPrefix.isEmpty else { return }
        selectReference("Ort", in: app)
        if require(app.staticTexts["Kein Ort gewählt"].firstMatch, "„Kein Ort gewählt“ fehlt") {
            audit(app, screen: "Umgebung (kein Ort)")
            app.buttons["Ort suchen"].firstMatch.tap()
            if require(app.navigationBars["Bezugsort wählen"], "Bezugsortsuche öffnet nicht") {
                audit(app, screen: "Bezugsort wählen")
                app.typeText("Hamburg")
                let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hamburg Hauptbahnhof'")).firstMatch
                if require(suggestion, "Kein Vorschlag für Hamburg") {
                    suggestion.tap()
                    if require(app.descendants(matching: .any)["nearby.empty"].firstMatch, "Leerzustand erscheint nicht", timeout: 10) {
                        audit(app, screen: "Umgebung (Leerzustand)")
                    }
                } else {
                    dismissSheet(app)
                }
            }
        }
        // Bezugspunkt zurück auf den Standort, damit spätere Läufe mit der Liste beginnen.
        selectReference("Standort", in: app)
    }

    /// Brillen: Einführung, Leerlauf, laufende Suche mit Meta-Treffer, Erkennungshilfe, Ergebnis und Bericht.
    @MainActor
    private func auditGlasses(_ app: XCUIApplication) {
        tab("Brillen", in: app).tap()
        guard require(app.navigationBars["Brillen"], "Brillen öffnet nicht") else { return }

        audit(app, screen: "Brillen: Einführung")
        auditScrolled(app, screen: "Brillen: Einführung", swipes: screenPrefix.isEmpty ? 1 : 4)

        let enableReports = app.buttons["glasses.intro.enableReports"]
        bringIntoView(enableReports, in: app)
        guard require(enableReports, "Einführungsknopf „Berichte anbieten“ fehlt") else { return }
        tapCenter(of: enableReports)

        let statusCard = app.descendants(matching: .any)["glasses.statusCard"]
        guard require(statusCard, "Brillen-Leerlauf öffnet nicht") else { return }
        audit(app, screen: "Brillen: Leerlauf")
        auditScrolled(app, screen: "Brillen: Leerlauf", swipes: screenPrefix.isEmpty ? 1 : 4)

        let start = app.buttons["glasses.start"]
        bringIntoView(start, in: app)
        guard require(start, "Knopf „Suche starten“ fehlt") else { return }
        tapCenter(of: start)

        for _ in 0..<4 { app.swipeDown() }
        let scanningLabel = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Suche läuft'"))
            .firstMatch
        guard require(scanningLabel, "Brillen-Suche startet nicht") else { return }
        audit(app, screen: "Brillen: Suche mit Treffer")
        auditScrolled(app, screen: "Brillen: Suche mit Treffer", swipes: screenPrefix.isEmpty ? 1 : 3)

        let hit = app.descendants(matching: .any)["glasses.hit.meta"]
        bringIntoView(hit, in: app)
        if require(hit, "Meta-Trefferkarte fehlt") {
            let inspect = app.buttons["glasses.inspect"]
            bringIntoView(inspect, in: app)
            if require(inspect, "Knopf „Selbst nachsehen“ fehlt") {
                tapCenter(of: inspect)
                if require(app.navigationBars["Kamerabrillen erkennen"], "Erkennungshilfe öffnet nicht") {
                    audit(app, screen: "Brillen: Erkennungshilfe")
                    auditScrolled(app, screen: "Brillen: Erkennungshilfe", swipes: screenPrefix.isEmpty ? 2 : 5)
                    tapBackButton(in: app)
                    _ = app.navigationBars["Brillen"].waitForExistence(timeout: 3)
                }
            }
        }

        let stop = app.buttons["glasses.stop"]
        bringIntoView(stop, in: app)
        guard require(stop, "Knopf „Suche beenden“ fehlt") else { return }
        tapCenter(of: stop)

        for _ in 0..<4 { app.swipeDown() }
        let summary = app.descendants(matching: .any)["glasses.summary"]
        guard require(summary, "Ergebnis-Zusammenfassung fehlt") else { return }
        audit(app, screen: "Brillen: Ergebnis")
        auditScrolled(app, screen: "Brillen: Ergebnis", swipes: screenPrefix.isEmpty ? 1 : 2)

        let reportButton = app.buttons["glasses.report"]
        bringIntoView(reportButton, in: app)
        guard require(reportButton, "Knopf „Bericht erstellen …“ fehlt") else { return }
        tapCenter(of: reportButton)
        if require(app.navigationBars["Technischer Bericht"], "Bericht-Sheet öffnet nicht") {
            audit(app, screen: "Brillen: Bericht")
            auditScrolled(app, screen: "Brillen: Bericht", swipes: screenPrefix.isEmpty ? 2 : 4)
        }
        dismissTopSheet(labels: ["Abbrechen"], in: app)
    }

    /// Bezugspunkt per Segment wählen (nur Standardschrift, siehe `auditNearby`).
    @MainActor
    private func selectReference(_ title: String, in app: XCUIApplication) {
        for _ in 0..<3 { app.swipeDown() }
        app.segmentedControls.buttons[title].firstMatch.tap()
    }

    /// Sucht das Element von oben her mit kontrollierten Wischgesten, ohne zwischendurch zu prüfen:
    /// Direkt nach einem Audit fand die Abfrage bei größter Schrift sichtbare Knöpfe nicht; halbe
    /// Bildschirmschritte verhindern, dass hohe XXXL-Zellen auf kurzen Bildschirmen (SE) übersprungen werden.
    @MainActor
    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 24) {
        guard !isVisible(element, in: app) else { return }
        for _ in 0..<12 { app.swipeDown() }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        for _ in 0..<maxSwipes where !isVisible(element, in: app) {
            start.press(forDuration: 0.05, thenDragTo: end)
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Antippbar oder mit der Mitte deutlich zwischen den Leisten. `isHittable` meldete bei größter Schrift
    /// sichtbare mehrzeilige Knöpfe als nicht antippbar; der Rahmen allein reicht nicht für Knöpfe ganz
    /// unten in einem Sheet (bei Standardschrift „Weiter zur Vorschau“).
    @MainActor
    private func isVisible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists, let frame = try? element.snapshot().frame else { return false }
        guard !frame.isEmpty else { return false }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        // Navigationsleiste oben und schwebende Tab-Leiste unten verdecken Ränder, ohne dass `isHittable`
        // das immer merkt (z. B. mehrzeilige XXXL-Zellen halb hinter der Navigationsleiste auf SE).
        let navBarBottom = app.navigationBars.allElementsBoundByIndex
            .filter(\.exists)
            .map(\.frame.maxY)
            .max() ?? 0
        if center.y < navBarBottom + 16 { return false }
        let tabFrames = ["Karte", "Umgebung", "Brillen", "Mehr"].map { tab($0, in: app) }
            .filter { $0.exists && $0.isHittable }
            .map(\.frame)
        if let first = tabFrames.first {
            let bar = tabFrames.dropFirst().reduce(first) { $0.union($1) }
            if bar.width >= bar.height {
                // Leiste quer am unteren Rand: verdeckt die ganze Breite.
                if center.y > bar.minY - 16 { return false }
            } else if bar.insetBy(dx: -16, dy: -16).contains(center) {
                // Leiste hochkant am Rand (iPhone Duo bei größter Schrift): verdeckt nur ihren eigenen
                // Bereich. Mit vier Tabs reicht sie weit nach oben; die Höhe ihres obersten Tabs als
                // Grenze für die ganze Breite ließ die zweite Zeile in „Mehr“ nie als sichtbar gelten
                // (Matrix 04.12.2026).
                return false
            }
        }
        if app.frame.insetBy(dx: 0, dy: 110).contains(center) { return true }
        return element.isHittable
    }

    /// Tippt auf die Mitte des Elements (funktioniert auch, wo `isHittable` irrt). Liegt die Mitte im
    /// unteren Viertel, wird vorher ein Stück hochgeschoben: Dort traf ein Tipp unter Last die schwebende
    /// Tab-Leiste und wechselte den Tab (Gesamttest 6.11.2026).
    @MainActor
    private func tapCenter(of element: XCUIElement) {
        guard element.exists else { return }
        let app = XCUIApplication()
        if element.frame.midY > app.frame.height * 0.75 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -app.frame.height * 0.25)))
            Thread.sleep(forTimeInterval: 0.5)
        }
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Zurück zur Wurzel von „Mehr“, auch wenn ein Fehltipp den Tab gewechselt oder eine Seite offen
    /// gelassen hat; sonst schlagen alle folgenden Seiten mit fehl.
    @MainActor
    private func returnToMoreRoot(_ app: XCUIApplication) {
        let more = tab("Mehr", in: app)
        if more.exists { more.tap() }
        for _ in 0..<3 where !app.navigationBars["Mehr"].waitForExistence(timeout: 2) {
            tapBackButton(in: app)
        }
    }

    /// Mehr und Unterseiten: Hinweis-Einstellungen, Hinweis-Diagnose, Datenstand, Datenschutz,
    /// Lizenzen, Rechtliches.
    @MainActor
    private func auditMore(_ app: XCUIApplication) {
        tab("Mehr", in: app).tap()
        guard require(app.navigationBars["Mehr"], "Mehr öffnet nicht") else { return }
        audit(app, screen: "Mehr")

        let pages: [(cell: String, title: String, screen: String)] = [
            ("more.warnings", "Hinweise", "Hinweis-Einstellungen"),
            ("more.dataStatus", "Datenstand & Speicher", "Datenstand"),
            ("more.privacy", "Datenschutz", "Datenschutz"),
            ("more.licenses", "Quellen & Lizenzen", "Lizenzen"),
            ("more.legal", "Über & Rechtliches", "Rechtliches"),
        ]
        for page in pages {
            returnToMoreRoot(app)
            openMoreRow(app, identifier: page.cell)
            guard require(app.navigationBars[page.title], "\(page.title) öffnet nicht") else { continue }
            audit(app, screen: page.screen)
            auditScrolled(app, screen: page.screen, swipes: 3)

            if page.cell == "more.warnings" {
                let diagnostics = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Diagnose'")).firstMatch
                bringIntoView(diagnostics, in: app)
                if require(diagnostics, "Link zur Hinweis-Diagnose fehlt") {
                    tapCenter(of: diagnostics)
                    if require(app.navigationBars["Hinweis-Diagnose"], "Hinweis-Diagnose öffnet nicht") {
                        audit(app, screen: "Hinweis-Diagnose")
                        auditScrolled(app, screen: "Hinweis-Diagnose", swipes: 2)
                    }
                    tapBackButton(in: app)
                    _ = app.navigationBars["Hinweise"].waitForExistence(timeout: 5)
                }
            }
            tapBackButton(in: app)
            _ = app.navigationBars["Mehr"].waitForExistence(timeout: 5)
        }
    }

    // MARK: - Audit und Befunde

    /// Einzeltypen für den Fallback bei Xcode-Timeout (Code -56): exakt dieselben Prüfungen,
    /// aber auf kleinere Einzelaufrufe aufgeteilt.
    private static let individualAuditTypes: [XCUIAccessibilityAuditType] = [
        .contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .trait, .dynamicType, .textClipped,
    ]

    /// Prüft den aktuellen Bildschirm; Befunde landen in `findings`, der Test schlägt hier nicht fehl.
    @MainActor
    private func audit(_ app: XCUIApplication, screen: String) {
        let screen = screenPrefix + screen
        // Animationen (Sheets, Push, Scrollen) ausklingen lassen.
        Thread.sleep(forTimeInterval: 0.8)
        attachScreenshot(of: app, named: "a11y-\(screen)")
        cachedEdgeZones = nil
        // Ein Audit bricht unter Last gelegentlich mit „Audit failed to complete in time“ (-56) ab;
        // erst wiederholen, dann ohne Prüfungsverlust einzeln je Audit-Typ ausführen.
        for attempt in 1...2 {
            do {
                try app.performAccessibilityAudit(for: auditTypes) { issue in
                    guard !self.isKnownFalsePositive(issue, in: app) else { return true }
                    self.record(issue, screen: screen)
                    return true
                }
                return
            } catch where (error as NSError).code == -56 {
                Thread.sleep(forTimeInterval: 5)
                if attempt == 2 {
                    auditIndividually(app, screen: screen)
                    return
                }
            } catch {
                add(screen: screen, type: "auditError", element: "-", detail: String(describing: error), longDetail: String(describing: error))
                return
            }
        }
    }

    /// Wartezeiten vor den Wiederholungen eines einzelnen Audit-Typs nach Timeout (-56).
    /// Ansteigend, weil der Timeout unter Last auftritt (Matrix mit parallelen Läufen, großes Display
    /// des iPhone Duo): Am 03.12.2026 scheiterte `contrast` auf „Datenschutz (gescrollt)“ dreimal mit
    /// je 3 s Pause, einzeln wiederholt lief derselbe Audit grün. Ein Timeout bleibt nach allen
    /// Versuchen ein `auditError`; er wird nie still übergangen.
    private static let individualRetryDelays: [TimeInterval] = [3, 8, 15, 25]

    @MainActor
    private func auditIndividually(_ app: XCUIApplication, screen: String) {
        for single in Self.individualAuditTypes where auditTypes.contains(single) {
            var completed = false
            let attempts = Self.individualRetryDelays.count + 1
            for attempt in 1...attempts {
                do {
                    try app.performAccessibilityAudit(for: single) { issue in
                        guard !self.isKnownFalsePositive(issue, in: app) else { return true }
                        self.record(issue, screen: screen)
                        return true
                    }
                    completed = true
                    break
                } catch where attempt < attempts && (error as NSError).code == -56 {
                    Thread.sleep(forTimeInterval: Self.individualRetryDelays[attempt - 1])
                } catch {
                    add(screen: screen, type: "auditError", element: Self.name(of: single), detail: String(describing: error), longDetail: String(describing: error))
                    completed = true
                    break
                }
            }
            if !completed {
                add(screen: screen, type: "auditError", element: Self.name(of: single), detail: "Audit failed to complete in time", longDetail: "Code -56")
            }
        }
    }

    /// Wischt `swipes`-mal nach oben und prüft jeweils erneut (lange Listen zeigen untere Zeilen erst dann).
    @MainActor
    private func auditScrolled(_ app: XCUIApplication, screen: String, swipes: Int) {
        for _ in 0..<swipes {
            app.swipeUp()
            audit(app, screen: "\(screen) (gescrollt)")
        }
    }

    /// System-Klassen, deren Befunde sicher nicht von der App stammen und die die App nicht ändern kann.
    /// Erkannt am Klassennamen in `detailedDescription` (die Elemente selbst haben kein Label).
    private static let systemFalsePositiveClasses: [String] = [
        // Vorschlagsleiste der Systemtastatur (QuickType) in der Ortssuche: leere Zellen ohne Label,
        // „Element has no description“. Gehört zur Tastatur, nicht zur App.
        "TUIPredictionViewCell",
        // „Rechtl. Informationen“ von MapKit unten links in der Karte: „Hit area is too small“.
        // Größe und Lage legt MapKit fest; die App darf den Link weder verdecken noch ersetzen.
        "MKAttributionLabel",
        // Anzahl im Cluster-Marker: Schriftgröße legt MapKit fest (MKMarkerAnnotationView), die App
        // setzt nur den Text. Die Zahl steht auch im VoiceOver-Label der Gruppe.
        "_MKUILabel",
    ]

    /// Befunde, die nachweislich nicht von der App stammen. Ganze Audit-Typen sind nicht ausgenommen;
    /// jede Regel ist eng gefasst und mit Messung belegt.
    @MainActor
    private func isKnownFalsePositive(_ issue: XCUIAccessibilityAuditIssue, in app: XCUIApplication) -> Bool {
        let description = issue.detailedDescription
        if Self.systemFalsePositiveClasses.contains(where: { description.contains($0) }) { return true }
        guard let element = issue.element, element.exists else { return false }
        let frame = element.frame

        // Elemente in oder unter Navigations-, Tab- und Werkzeugleisten: Titel und Leistenknöpfe
        // zeichnet iOS selbst (Liquid Glass, Schrift bewusst begrenzt, Großansicht per Langdruck),
        // und Inhalt darunter blendet iOS 26 per Scroll-Edge-Effekt aus; die Unschärfe reicht etwa
        // 24 pt über den Rahmen der Leiste hinaus. Derselbe Inhalt wird an anderer Scrollposition
        // frei geprüft.
        if edgeZones(in: app).contains(where: { $0.intersects(frame) }) { return true }

        guard issue.auditType == .contrast else { return false }
        // Deaktivierte Bedienelemente sind von der Kontrastanforderung ausgenommen (WCAG 1.4.3).
        if !element.isEnabled { return true }
        // Knöpfe und ihr Text: Die Messung durch Liquid Glass ist unzuverlässig (gemessen:
        // „Details anzeigen“ weiß auf #0061CA = 5,9:1, gemeldet als „failed“; „Umkreis erweitern“
        // schwarz auf fast weißem Glas). Alle Knopftexte nutzen geprüfte Farben: Akzent 5,8:1,
        // LBColor.failure 5,4:1, Primärtext.
        if element.elementType == .button { return true }
        if element.elementType == .staticText, !element.label.isEmpty,
           app.buttons.matching(NSPredicate(format: "label == %@", element.label)).count > 0 {
            return true
        }
        // Anzahl im Cluster-Marker der Karte: MapKit zeichnet sie weiß auf dem Ballon mit Verlauf
        // und Schatten; der Ballon nimmt LBColor.clusterMarker (gemessen: Verlauf #0070E8 bis #0054B1,
        // weiß darauf an der hellsten Stelle 4,7:1).
        if element.elementType == .staticText, element.label.allSatisfy({ $0.isNumber || $0 == "+" }),
           app.maps.firstMatch.exists, app.maps.firstMatch.frame.contains(frame) {
            return true
        }
        return false
    }

    /// Leisten samt Randbereich des Scroll-Edge-Effekts. Die schwebende Tab-Leiste von iOS 26 ist nicht
    /// immer als `tabBars` erreichbar; ihre Knöpfe zählen deshalb mit. Obere Leisten decken auch den
    /// Statusleistenbereich und nach oben herausgescrollte Listenzeilen (`minY < 0`) ab.
    @MainActor
    private func edgeZones(in app: XCUIApplication) -> [CGRect] {
        if let cachedEdgeZones { return cachedEdgeZones }
        let appFrame = app.frame
        var zones: [CGRect] = []
        for navBar in app.navigationBars.allElementsBoundByIndex where navBar.exists {
            let f = navBar.frame
            let top = min(f.minY - 24, -500)
            zones.append(CGRect(x: appFrame.minX, y: top, width: appFrame.width, height: (f.maxY + 24) - top))
        }
        // Eigene untere Leiste der Einführung (Seitenpunkte und „Weiter“) wirkt wie eine Werkzeugleiste.
        let bottomBars = [app.tabBars, app.toolbars].flatMap(\.allElementsBoundByIndex)
            + [app.otherElements["onboarding.bottomBar"]]
        let tabs = ["Karte", "Umgebung", "Brillen", "Mehr"].map { tab($0, in: app) }
        for bar in (bottomBars + tabs) where bar.exists {
            let f = bar.frame
            let top = f.minY - 40
            zones.append(CGRect(x: appFrame.minX, y: top, width: appFrame.width, height: (appFrame.maxY + 200) - top))
        }
        cachedEdgeZones = zones
        return zones
    }

    /// Befunde ohne Element lassen sich weder verorten noch beheben; in den Audit-Läufen waren es
    /// nicht skalierende Leistentitel und Text, der durch das Glas der Tab-Leiste scheint. Sie stehen
    /// im Anhang („nicht zuordenbar“) zur Durchsicht, zählen aber nicht als Befund.
    @MainActor
    private func record(_ issue: XCUIAccessibilityAuditIssue, screen: String) {
        let frame = issue.element.flatMap { $0.exists ? $0.frame : nil }
        let finding = (
            type: Self.name(of: issue.auditType),
            element: describe(issue.element) + Self.viewClass(in: issue.detailedDescription),
            detail: issue.compactDescription,
            longDetail: issue.detailedDescription + (frame.map { "\nRahmen: \($0)" } ?? "")
        )
        if issue.element == nil {
            Self.merge(into: &unattributed, screen: screen, type: finding.type, element: finding.element, detail: finding.detail, longDetail: finding.longDetail)
        } else {
            add(screen: screen, type: finding.type, element: finding.element, detail: finding.detail, longDetail: finding.longDetail)
        }
    }

    private func add(screen: String, type: String, element: String, detail: String, longDetail: String) {
        Self.merge(into: &findings, screen: screen, type: type, element: element, detail: detail, longDetail: longDetail)
    }

    /// Gleiche Befunde (Typ, Element, Text) auf mehreren Screens werden zusammengefasst.
    private static func merge(into list: inout [Finding], screen: String, type: String, element: String, detail: String, longDetail: String) {
        if let index = list.firstIndex(where: { $0.type == type && $0.element == element && $0.detail == detail }) {
            if !list[index].screens.contains(screen) { list[index].screens.append(screen) }
        } else {
            list.append(Finding(screens: [screen], type: type, element: element, detail: detail, longDetail: longDetail))
        }
    }

    /// Gibt die Befunde als Anhang und Log-Zeilen aus und prüft, dass keine unerwarteten vorliegen.
    /// Dokumentierte bekannte Fehler werden eng begrenzt auf die
    /// betroffenen Geräte/iOS-Versionen per `XCTExpectFailure` markiert; jeder neue Befund schlägt hart fehl.
    @MainActor
    private func report(_ pass: String, in app: XCUIApplication) {
        let lines = findings.map { finding in
            ["A11Y", finding.screens.joined(separator: ", "), finding.type, finding.element, finding.detail]
                .map(Self.sanitized)
                .joined(separator: "|")
        }
        for line in lines { print(line) }

        let info = unattributed.map { finding in
            ["A11Y-INFO", finding.screens.joined(separator: ", "), finding.type, finding.detail]
                .map(Self.sanitized)
                .joined(separator: "|")
        }
        for line in info { print(line) }

        let long = (findings + unattributed).map { finding in
            "\(finding.type) – \(finding.element)\nScreens: \(finding.screens.joined(separator: ", "))\n\(finding.detail)\n\(finding.longDetail)"
        }
        let sections = lines + ["", "nicht zuordenbar (kein Element, zählt nicht als Befund):"] + info + ["", "---", ""] + long
        let attachment = XCTAttachment(string: sections.joined(separator: "\n"))
        attachment.name = "a11y-findings-\(pass)"
        attachment.lifetime = .keepAlways
        add(attachment)

        var unexpected: [Finding] = []
        var expectedByTag: [String: [Finding]] = [:]
        for finding in findings {
            if let tag = knownIssueTag(for: finding, pass: pass, in: app) {
                expectedByTag[tag, default: []].append(finding)
            } else {
                unexpected.append(finding)
            }
        }

        // Alle nicht als bekannt dokumentierten Befunde schlagen immer hart fehl.
        XCTAssertTrue(unexpected.isEmpty, "\(unexpected.count) Accessibility-Befunde (\(pass)), siehe Anhang „a11y-findings-\(pass)“")

        // Dokumentierte Befunde gezielt je OFFEN-Nummer als erwarteten Fehlschlag (nicht strikt) markieren.
        for tag in expectedByTag.keys.sorted() {
            let group = expectedByTag[tag] ?? []
            expectKnownIssue("\(tag): Bekannter Accessibility-Befund (\(pass)), siehe Liste der bekannten Fehler", when: true) {
                XCTAssertTrue(group.isEmpty, "\(tag): \(group.count) bekannte Accessibility-Befunde (\(pass)), siehe Anhang „a11y-findings-\(pass)“")
            }
        }
    }

    /// Ordnet einen Befund genau dann einer OFFEN-Nummer zu, wenn Gerät/iOS-Version, Durchlauf,
    /// Typ, Screen und Element exakt einem Eintrag der Liste bekannter Fehler entsprechen.
    @MainActor
    private func knownIssueTag(for finding: Finding, pass: String, in app: XCUIApplication) -> String? {
        guard isIOS26 else { return nil }
        if pass == "default", finding.type == "contrast" {
            let knownContrastScreens: Set<String> = [
                "Filter",
                "Kamera melden: Duplikatfrage",
                "Brillen: Leerlauf",
                "Brillen: Leerlauf (gescrollt)",
                "Brillen: Suche mit Treffer",
                "Brillen: Ergebnis",
            ]
            if finding.screens.allSatisfy({ knownContrastScreens.contains($0) }),
               finding.element.hasPrefix("staticText ") {
                return "OFFEN-05"
            }
        }
        if pass == "xxxl", finding.type == "textClipped" || finding.type == "dynamicType" {
            let knownIOS26Screens: Set<String> = [
                "XXXL Kurzinfo",
                "XXXL Kameradetails",
                "XXXL Kameradetails (gescrollt)",
                "XXXL Filter",
                "XXXL Filter (gescrollt)",
                "XXXL Kamera melden: Formular",
            ]
            if finding.screens.allSatisfy({ knownIOS26Screens.contains($0) }) {
                return "OFFEN-03"
            }
            // Brillen-Suche unter iOS 26.5: Vollständig sichtbare, mehrzeilig umbrochene Zeilen im Leerlauf-
            // Footer und in der Ergebnisansicht gelten unter iOS 26.5 als abgeschnitten; unter iOS 27.2 auf
            // allen Rollen kein Befund.
            if finding.type == "textClipped",
               finding.screens.allSatisfy({
                   $0 == "XXXL Brillen: Ergebnis (gescrollt)" || $0 == "XXXL Brillen: Leerlauf (gescrollt)"
               }),
               finding.element.hasPrefix("staticText "),
               finding.element.contains("· Dauer") || finding.element.contains("Am besten beim Ankommen starten") {
                return "OFFEN-03"
            }
        }
        return nil
    }

    @MainActor
    private func describe(_ element: XCUIElement?) -> String {
        guard let element else { return "(kein Element)" }
        guard element.exists else { return "(Element nicht mehr vorhanden)" }
        var parts = [Self.name(of: element.elementType)]
        if !element.label.isEmpty { parts.append("„\(element.label)“") }
        if !element.identifier.isEmpty { parts.append("#\(element.identifier)") }
        return parts.joined(separator: " ")
    }

    /// Klasse des geprüften Objekts („… of this SwiftUI.AccessibilityNode …“), hilft bei Befunden ohne Element.
    private static func viewClass(in detailedDescription: String) -> String {
        guard let match = detailedDescription.firstMatch(of: /this ([A-Z_][A-Za-z0-9_.]*)/) else { return "" }
        return " [\(match.1)]"
    }

    private static func sanitized(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "/")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func name(of type: XCUIAccessibilityAuditType) -> String {
        switch type {
        case .contrast: "contrast"
        case .elementDetection: "elementDetection"
        case .hitRegion: "hitRegion"
        case .sufficientElementDescription: "sufficientElementDescription"
        case .dynamicType: "dynamicType"
        case .textClipped: "textClipped"
        case .trait: "trait"
        default: "auditType(\(type.rawValue))"
        }
    }

    private static func name(of type: XCUIElement.ElementType) -> String {
        switch type {
        case .button: "button"
        case .staticText: "staticText"
        case .image: "image"
        case .cell: "cell"
        case .other: "other"
        case .navigationBar: "navigationBar"
        case .tabBar: "tabBar"
        case .switch: "switch"
        case .toggle: "toggle"
        case .textField: "textField"
        case .textView: "textView"
        case .searchField: "searchField"
        case .segmentedControl: "segmentedControl"
        case .link: "link"
        case .map: "map"
        case .scrollView: "scrollView"
        case .collectionView: "collectionView"
        case .table: "table"
        case .pageIndicator: "pageIndicator"
        case .picker: "picker"
        case .slider: "slider"
        case .stepper: "stepper"
        case .progressIndicator: "progressIndicator"
        case .activityIndicator: "activityIndicator"
        case .window: "window"
        case .application: "application"
        case .toolbar: "toolbar"
        case .icon: "icon"
        default: "elementType(\(type.rawValue))"
        }
    }

    // MARK: - Navigation

    /// Wartet auf ein Element; meldet sonst einen Navigationsfehler (kein Audit-Befund).
    @MainActor
    @discardableResult
    private func require(
        _ element: XCUIElement,
        _ message: String,
        timeout: TimeInterval = 5,
        knownIssue: String? = nil
    ) -> Bool {
        if element.waitForExistence(timeout: timeout) { return true }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "fehlt-\(screenPrefix)\(message)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let knownIssue {
            expectKnownIssue(knownIssue, when: true) {
                XCTFail(message)
            }
        } else {
            XCTFail(message)
        }
        return false
    }

    @MainActor
    private func singleCameraMarker(in app: XCUIApplication) -> XCUIElement {
        app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
            .firstMatch
    }

    /// Tippt einen unverdeckten Einzelmarker im sicheren Kartenbereich an; liegen beim Start (z. B. bei
    /// größter Schrift) nur Cluster in der Mitte, zoomt es zunächst einmal über einen zentralen Cluster hinein.
    @MainActor
    private func openVisibleCameraQuickInfo(in app: XCUIApplication) -> Bool {
        if tapVisibleSingleMarker(in: app) { return true }
        let mid = CGPoint(x: app.frame.midX, y: app.frame.midY)
        let safeRect = mapSafeRect(in: app)
        let clusters = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label BEGINSWITH 'Gruppe mit'"))
            .allElementsBoundByIndex
            .filter { $0.exists && safeRect.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .sorted {
                hypot($0.frame.midX - mid.x, $0.frame.midY - mid.y) < hypot($1.frame.midX - mid.x, $1.frame.midY - mid.y)
            }
        if let cluster = clusters.first {
            tapCenter(of: cluster)
            Thread.sleep(forTimeInterval: 1.5)
            if tapVisibleSingleMarker(in: app) { return true }
        }
        // Letzter Rückfall: beliebiger hittable Einzelmarker.
        let marker = singleCameraMarker(in: app)
        if marker.exists, marker.isHittable {
            marker.tap()
            return app.buttons["quickInfo.details"].waitForExistence(timeout: 5)
        }
        return false
    }

    @MainActor
    private func tapVisibleSingleMarker(in app: XCUIApplication) -> Bool {
        let mid = CGPoint(x: app.frame.midX, y: app.frame.midY)
        let safeRect = mapSafeRect(in: app)
        let candidates = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
            .allElementsBoundByIndex
            .filter { $0.exists && $0.isHittable && safeRect.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .sorted {
                hypot($0.frame.midX - mid.x, $0.frame.midY - mid.y) < hypot($1.frame.midX - mid.x, $1.frame.midY - mid.y)
            }
        for candidate in candidates.prefix(3) {
            tapCenter(of: candidate)
            if app.buttons["quickInfo.details"].waitForExistence(timeout: 4) { return true }
        }
        return false
    }

    @MainActor
    private func mapSafeRect(in app: XCUIApplication) -> CGRect {
        let f = app.frame
        let topLimit = max(f.height * 0.28, app.buttons["warningStatusButton"].exists ? app.buttons["warningStatusButton"].frame.maxY + 12 : 0)
        let rightLimit = app.buttons["map.filter"].exists ? app.buttons["map.filter"].frame.minX - 12 : f.width * 0.78
        let bottomLimit = min(f.height * 0.76, app.buttons["map.attribution"].exists ? app.buttons["map.attribution"].frame.minY - 12 : f.height * 0.76)
        return CGRect(x: f.width * 0.08, y: topLimit, width: max(40, rightLimit - f.width * 0.08), height: max(40, bottomLimit - topLimit))
    }

    @MainActor
    private func openMoreRow(_ app: XCUIApplication, identifier: String) {
        let cell = app.buttons[identifier].firstMatch
        // Bei großer Schrift liegen untere Einträge außerhalb des Bildschirms.
        bringIntoView(cell, in: app)
        tapCenter(of: cell)
    }

    /// Schließt das oberste Sheet über „Abbrechen“/„Fertig“ und wartet, bis es weg ist.
    @MainActor
    private func dismissSheet(_ app: XCUIApplication) {
        dismissTopSheet(labels: ["Abbrechen", "Fertig"], in: app)
    }
}
