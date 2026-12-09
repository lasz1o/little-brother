import Foundation

/// Datenschutz-Reset über alle lokalen Feature-Modelle:
/// löscht Einstellungen, Filter, gewählten Ort, Hinweiszustand und Cooldowns. Kameradaten und
/// der Spam-Meldezähler bleiben erhalten; danach erscheint die Einführung erneut.
@MainActor
public enum LocalStateReset {
    public static func perform(
        preferences: PreferencesStore,
        warnings: WarningController,
        map: MapModel,
        nearby: NearbyModel,
        app: AppModel,
        glasses: GlassesScanModel? = nil,
        onResetNavigation: () -> Void = {}
    ) async {
        preferences.resetAll()
        await warnings.resetLocalState()
        map.clearSelection()
        map.reloadPreferences()
        nearby.reloadPreferences()
        glasses?.resetLocalState()
        onResetNavigation()
        app.reloadPreferences()
    }
}
