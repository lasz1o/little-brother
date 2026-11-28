import SwiftUI
import WidgetKit

/// Widget-Extension der App: enthält nur die Live Activity der Unterwegs-Sitzung.
@main
struct LittleBrotherLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        WarningLiveActivity()
    }
}
