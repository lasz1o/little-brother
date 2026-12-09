import UIKit
import XCTest

extension XCTestCase {
    /// Läuft der Test unter iOS 26 (Mindest-Testversion 26.5)?
    var isIOS26: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
    }

    /// Hat das Gerät eine Dynamic Island? (Alle Dynamic-Island-iPhones haben im Hochformat eine
    /// obere Safe Area von mindestens 54 pt; SE hat 20 pt, Notch-Geräte 44–50 pt, Duo hat keine.)
    @MainActor
    var hasDynamicIsland: Bool {
        let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if name.contains("SE") || name.contains("17e") || name.contains("16e") || name.contains("Duo") {
            return false
        }
        let topInset = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .map(\.safeAreaInsets.top)
            .max() ?? 0
        if topInset >= 54 { return true }
        if topInset > 0 { return false }
        return true
    }

    /// Markiert genau eine bekannte Fehlerstelle als erwarteten
    /// Fehlschlag (nicht strikt, nur wenn `condition` zutrifft).
    @MainActor
    func expectKnownIssue(_ reason: String, when condition: Bool, _ block: () -> Void) {
        guard condition else {
            block()
            return
        }
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure(reason, options: options, failingBlock: block)
    }

    /// Link oder Knopf mit fester Kennung (SwiftUI-`Link` in einer Liste ist unter iOS 26 ein Button,
    /// unter iOS 27 ein Link).
    @MainActor
    func linkOrButton(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier == %@ AND (elementType == %d OR elementType == %d)",
                    identifier,
                    XCUIElement.ElementType.link.rawValue,
                    XCUIElement.ElementType.button.rawValue
                )
            )
            .firstMatch
    }

    /// Wartet auf die Kameradetails und scrollt bis zur Zeile „Kennzeichenerfassung“ (auf kurzen
    /// Bildschirmen wie dem iPhone SE liegt die Zeile erst unter dem Falz).
    @MainActor
    func assertCameraDetailShowsLicensePlateRow(
        in app: XCUIApplication,
        timeout: TimeInterval = 10,
        message: String = "Kameradetails zeigen „Kennzeichenerfassung“ nicht",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(app.staticTexts["Bauform"].waitForExistence(timeout: timeout), "Kameradetails öffnen nicht", file: file, line: line)
        let row = app.staticTexts["Kennzeichenerfassung"]
        for _ in 0..<6 where !row.exists { app.swipeUp() }
        XCTAssertTrue(row.exists, message, file: file, line: line)
    }

    /// Tippt auf den Zurück-Knopf der Navigation, auch wenn das System ihn außerhalb von
    /// `navigationBars` platziert oder als `Other` meldet (iPhone Duo).
    @MainActor
    func tapBackButton(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let previousTitle = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.identifier : nil
        let candidates: [XCUIElement] = [
            app.buttons["BackButton"].firstMatch,
            app.navigationBars.buttons.firstMatch,
            app.buttons["Zurück"].firstMatch,
            app.buttons["Back"].firstMatch,
            app.descendants(matching: .any)["BackButton"].firstMatch,
        ]
        for attempt in 0..<2 {
            if let candidate = candidates.first(where: { $0.exists && $0.isHittable })
                ?? candidates.first(where: { $0.waitForExistence(timeout: attempt == 0 ? 1 : 0.5) })
            {
                if candidate.isHittable {
                    candidate.tap()
                } else {
                    candidate.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                if let previousTitle, !previousTitle.isEmpty {
                    let gone = XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "exists == false"),
                        object: app.navigationBars[previousTitle]
                    )
                    if XCTWaiter.wait(for: [gone], timeout: 3) == .completed { return }
                } else {
                    return
                }
            }
        }
        if let previousTitle, !previousTitle.isEmpty, !app.navigationBars[previousTitle].exists {
            return
        }
        XCTFail("Zurück-Knopf nicht gefunden oder wirkungslos", file: file, line: line)
    }

    /// Scrollt eine Liste im aktuellen Sheet ein Stück nach oben, damit iPhone Duo eine beim
    /// Herunterscrollen ausgeblendete Werkzeugleiste („Fertig“/„Abbrechen“) wieder einblendet.
    @MainActor
    private func revealSheetToolbar(in app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// Tippt auf „Fertig“/„Done“ einer Sheet-Leiste (oder eine Kennung wie `report.done`),
    /// auch wenn das System die Leiste außerhalb von `navigationBars` platziert oder beim Scrollen
    /// ausblendet (iPhone Duo).
    @MainActor
    func tapDoneButton(
        in app: XCUIApplication,
        navigationBar title: String? = nil,
        identifier: String? = nil,
        label: String = "Fertig",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var candidates: [XCUIElement] = []
        if let identifier {
            candidates.append(app.buttons[identifier].firstMatch)
        }
        if let title {
            candidates.append(app.navigationBars[title].buttons[label].firstMatch)
        }
        candidates.append(app.buttons[label].firstMatch)
        candidates.append(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", label))
                .firstMatch
        )
        for attempt in 0..<4 {
            for candidate in candidates where candidate.exists && candidate.isHittable {
                candidate.tap()
                return
            }
            for candidate in candidates where candidate.waitForExistence(timeout: attempt == 0 ? 1 : 0.5) {
                if candidate.isHittable {
                    candidate.tap()
                } else {
                    candidate.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                return
            }
            if attempt < 3 { revealSheetToolbar(in: app) }
        }
        XCTFail("Knopf „\(label)“ nicht gefunden", file: file, line: line)
    }

    /// Schließt das oberste Sheet zuverlässig (über Leistenknöpfe, notfalls nach Einblenden der
    /// Duo-Werkzeugleiste oder Wischen) und wartet, bis die Navigationsleiste des Sheets verschwunden ist.
    @MainActor
    func dismissTopSheet(labels: [String], in app: XCUIApplication) {
        let bar = app.navigationBars.firstMatch
        let title = bar.exists ? bar.identifier : nil
        func isGone() -> Bool {
            guard let title, !title.isEmpty else { return true }
            let gone = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: app.navigationBars[title]
            )
            return XCTWaiter.wait(for: [gone], timeout: 3) == .completed
        }

        for attempt in 0..<3 {
            for label in labels {
                let candidates = [
                    app.buttons[label].firstMatch,
                    app.navigationBars.buttons[label].firstMatch,
                ]
                for button in candidates where button.exists {
                    if button.isHittable {
                        button.tap()
                    } else {
                        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    }
                    if isGone() {
                        Thread.sleep(forTimeInterval: 0.4)
                        return
                    }
                }
            }
            if attempt < 2 { revealSheetToolbar(in: app) }
        }
        if bar.exists {
            bar.swipeDown(velocity: .fast)
            if isGone() {
                Thread.sleep(forTimeInterval: 0.4)
                return
            }
        }
        if app.otherElements["PopoverDismissRegion"].firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
            _ = isGone()
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    /// Schließt das Bestätigungs-Popover zum Zurücksetzen gezielt (nie per blindem `app.tap()`,
    /// der auf kleineren Bildschirmen mitten im Popover landet).
    @MainActor
    func dismissConfirmationPopover(
        confirmButton: XCUIElement,
        cancelLabel: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let cancel = app.buttons[cancelLabel].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            let targetY: CGFloat = confirmButton.frame.midY > app.frame.midY * 0.6 ? 0.14 : 0.86
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: targetY)).tap()
        }
        if !confirmButton.waitForNonExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.14)).tap()
        }
        XCTAssertTrue(confirmButton.waitForNonExistence(timeout: 3), "Bestätigungs-Popover schließt nicht", file: file, line: line)
    }

    /// App-Instanz mit fester Sprache. Die Tests prüfen die deutsche Standard-UI; ohne feste Sprache
    /// folgte die App der Simulatorsprache und zeigte englische Texte.
    @MainActor
    func makeApp(_ arguments: [String] = [], language: String = "de") -> XCUIApplication {
        UITestWarmUp.ensure()
        let app = XCUIApplication()
        let locale = language == "de" ? "de_DE" : "en_US"
        // Ohne Startanimation: Sie läge sonst bei jedem Start gut zwei Sekunden über der Oberfläche.
        let splash = arguments.contains("-LBShowSplash") ? [] : ["-LBSkipSplash"]
        app.launchArguments = arguments + splash + ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        return app
    }

    /// Startet die App mit synthetischen Daten und festem Standort (kein Netz, keine Berechtigungsdialoge).
    @MainActor
    func launchFixtureApp(language: String = "de") -> XCUIApplication {
        let app = makeApp(["-LBFixtureMode"], language: language)
        app.launch()
        return app
    }

    /// Klickt die drei Einführungsseiten durch und wartet auf die Tabs.
    @MainActor
    func completeOnboarding(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 20), "Einführung erscheint nicht", file: file, line: line)
        next.tap()
        next.tap()
        let finish = app.buttons["onboarding.finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5), "Letzte Einführungsseite fehlt", file: file, line: line)
        finish.tap()
        XCTAssertTrue(tab("Karte", in: app).waitForExistence(timeout: 10), "Tabs erscheinen nicht", file: file, line: line)
    }

    /// Tab-Schaltfläche; je nach Darstellung als Tab-Bar-Button oder allgemeiner Button.
    @MainActor
    func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let tabBarButton = app.tabBars.buttons[title]
        return tabBarButton.exists ? tabBarButton : app.buttons[title].firstMatch
    }

    /// Fixture-App mit zusätzlichen Startargumenten (`FixtureOptions` in der App); auf Wunsch ohne Einführung.
    @MainActor
    func launchFixtureApp(_ arguments: [String], skipOnboarding: Bool = true, language: String = "de") -> XCUIApplication {
        let app = makeApp(["-LBFixtureMode"] + arguments + (skipOnboarding ? ["-LBFixtureSkipOnboarding"] : []), language: language)
        app.launch()
        if skipOnboarding {
            let title = language == "de" ? "Karte" : "Map"
            // Der erste Start nach der Installation dauert unter Last deutlich länger.
            if !app.buttons[title].firstMatch.waitForExistence(timeout: 40) {
                attachScreenshot(of: app, named: "fehlt-tabs")
                XCTFail("Tabs erscheinen nicht")
            }
        }
        return app
    }

    /// Element in einer Liste erreichbar machen: Listen erzeugen Zeilen erst beim Scrollen. Erst
    /// kurz warten, dann nach unten und notfalls wieder nach oben wischen.
    @MainActor
    func scrollTo(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        _ = element.waitForExistence(timeout: 3)
        for direction in [true, false] {
            for _ in 0..<8 where !(element.exists && element.isHittable) {
                if direction { app.swipeUp() } else { app.swipeDown() }
            }
        }
        // Dritter Durchgang für kurze Bildschirme (iPhone SE, iPhone Duo): Wischgesten mit Schwung
        // überspringen dort Zeilen einer langen Liste. Nach dem Zurückwischen steht die Liste am
        // Anfang; von dort in kleinen Schritten ohne Schwung nach unten.
        if !(element.exists && element.isHittable) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
            for _ in 0..<30 where !(element.exists && element.isHittable) {
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) nicht erreichbar", file: file, line: line)
    }

    /// Wie `scrollTo`, rückt das Element danach aber aus dem Bereich der Leisten: `isHittable` meldet
    /// auch Zeilen als antippbar, deren Mitte hinter der Navigationsleiste oder der schwebenden
    /// Tab-Leiste liegt; ein Tipp trifft dann die Leiste und geht verloren (Matrix 04.12.2026:
    /// iPhone SE und iPhone 18 Pro Max).
    @MainActor
    func reach(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        scrollTo(element, in: app, file: file, line: line)
        for _ in 0..<5 {
            guard element.exists else { break }
            let centerY = element.frame.midY
            let navBarBottom = app.navigationBars.allElementsBoundByIndex
                .filter(\.exists)
                .map(\.frame.maxY)
                .max() ?? 0
            // Die Tab-Schaltflächen tragen sprachunabhängig den Namen ihres Symbols. Nur eine quer am
            // unteren Rand liegende Leiste verdeckt Listenzeilen; hochkant am Rand (iPhone Duo) nicht.
            let tabFrames = ["map", "location.viewfinder", "eyeglasses", "ellipsis"]
                .map { app.buttons[$0].firstMatch }
                .filter { $0.exists && $0.isHittable }
                .map(\.frame)
            var tabBarTop = app.frame.maxY
            if let first = tabFrames.first {
                let bar = tabFrames.dropFirst().reduce(first) { $0.union($1) }
                if bar.width >= bar.height { tabBarTop = bar.minY }
            }
            let step: CGFloat
            if centerY < navBarBottom + 12 {
                step = app.frame.height * 0.18
            } else if centerY > tabBarTop - 12 {
                step = -app.frame.height * 0.18
            } else {
                break
            }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(
                forDuration: 0.05,
                thenDragTo: from.withOffset(CGVector(dx: 0, dy: step)),
                withVelocity: .slow,
                thenHoldForDuration: 0.15
            )
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) nicht erreichbar", file: file, line: line)
    }

    /// Schalter umlegen; tippt auf den Schalter selbst (rechter Rand), nicht auf die Beschriftung.
    @MainActor
    func flip(_ toggle: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // `reach` statt `scrollTo`: Mit vier Tabs reicht die schwebende Tab-Leiste auf dem iPhone SE bis an
        // den rechten Rand; ein Schalter dahinter galt als antippbar, der Tipp traf aber den Tab „Mehr“
        // und sprang zur Wurzel zurück (Matrix 04.12.2026).
        reach(toggle, in: app, file: file, line: line)
        let before = toggle.value as? String
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let changed = NSPredicate { object, _ in (object as? XCUIElement)?.value as? String != before }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: changed, object: toggle)], timeout: 3),
            .completed,
            "Schalter \(toggle) reagiert nicht",
            file: file,
            line: line
        )
    }

    /// Wartet, bis der Wert (`accessibilityValue`) eines Elements den Text enthält.
    @MainActor
    @discardableResult
    func waitForValue(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Passive Hinweise einschalten: Schalter, dann alle Erklärungen bis zur Systemfrage mit „Weiter“.
    @MainActor
    func enablePassiveHints(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.switches["warnings.passive"]
        scrollTo(toggle, in: app, file: file, line: line)
        toggle.switches.firstMatch.exists
            ? toggle.switches.firstMatch.tap()
            : toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let next = app.buttons["permissionPrimer.continue"]
        for _ in 0..<3 where next.waitForExistence(timeout: 5) {
            next.tap()
        }
        XCTAssertTrue(
            app.descendants(matching: .any)["warnings.passiveStatus"].waitForExistence(timeout: 10),
            "Passive Hinweise lassen sich nicht einschalten",
            file: file,
            line: line
        )
    }

    /// Erstes Element beliebigen Typs, dessen Label den Text enthält.
    @MainActor
    func element(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Einmaliger Aufwärmstart je Testprozess. Direkt nach der Installation startete der erste Test die
/// App, während iOS sie noch einrichtete; sie lief dann ohne Startargumente (Englisch, echte Daten)
/// und der Test schlug mit „Tabs erscheinen nicht“ fehl (Gesamttest 6.11.2026; gezielte Läufe mit
/// `-only-testing` am 30.11. und 03.12.2026, die `A0WarmUpUITests` nicht mitlaufen lassen).
/// Deshalb wartet `makeApp` vor dem ersten Start eines Prozesses die Installation einmal ab.
@MainActor
enum UITestWarmUp {
    private static var done = false

    static func ensure() {
        guard !done else { return }
        done = true
        let app = XCUIApplication()
        app.launchArguments = ["-LBFixtureMode", "-LBSkipSplash", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 60)
        app.terminate()
        _ = app.wait(for: .notRunning, timeout: 10)
    }
}
