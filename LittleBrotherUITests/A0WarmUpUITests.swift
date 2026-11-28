import XCTest

/// Läuft als erster UI-Test (alphabetisch vor allen anderen Klassen). Direkt nach der Installation
/// startete der erste Test die App, während iOS sie noch einrichtete („Installing…“); sie lief dann
/// ohne Startargumente (Englisch, echte Daten) und der Test schlug fehl (Gesamttest 6.11.2026).
/// Ein Start vorab wartet die Installation ab.
final class A0WarmUpUITests: XCTestCase {
    @MainActor
    func testAppIsInstalledAndLaunches() {
        let app = makeApp(["-LBFixtureMode"])
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60), "App startet nach der Installation nicht")
        _ = app.buttons["onboarding.next"].waitForExistence(timeout: 20)
        app.terminate()
    }
}
