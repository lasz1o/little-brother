import AppIntents
import Foundation

// Gehört zu App **und** Widget-Extension (Ordner `LiveActivityShared`, in beiden Targets). Die
// Extension braucht den Typ nur für `Button(intent:)`; ausgeführt wird er als `LiveActivityIntent`
// im App-Prozess – iOS startet die App dafür bei Bedarf im Hintergrund, ohne sie zu öffnen. Die
// App-Intents-Metadaten entstehen so in beiden Bundles aus derselben Quelle.

/// Verbindung vom Knopf „Beenden“ zur App. Ein statischer Platz, weil iOS den Intent selbst erzeugt.
/// Gesetzt im `AppDelegate`; in der Extension und in Vorschauen bleibt er leer, der Intent tut dann nichts.
@MainActor
enum WarningActivityCommands {
    static var endSession: ((Date) async -> Void)?
}

/// „Beenden“ in der Live Activity: beendet die Unterwegs-Sitzung, zu der die Activity gehört.
struct EndWarningSessionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Unterwegs-Hinweise beenden"
    static let description = IntentDescription("Beendet die laufende Unterwegs-Sitzung von LittleBrother.")
    /// Nur aus der Live Activity, nicht als Kurzbefehl.
    static let isDiscoverable = false

    /// Sitzungsbeginn als Sekunden seit dem Referenzdatum (`WarningActivityAttributes.sessionStartedAt`).
    @Parameter(title: "Sitzungsbeginn")
    var sessionStartedAt: Double

    init() {}

    init(sessionStartedAt: Date) {
        self.sessionStartedAt = sessionStartedAt.timeIntervalSinceReferenceDate
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await WarningActivityCommands.endSession?(Date(timeIntervalSinceReferenceDate: sessionStartedAt))
        return .result()
    }
}
