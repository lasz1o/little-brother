import LBAppCore
import SwiftUI

@main
struct LittleBrotherApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(dependencies: AppDependencies.shared)
        }
        .onChange(of: scenePhase) { _, phase in
            // Live Activities lassen sich nur im Vordergrund anfordern (z. B. nach einem Hintergrundstart).
            if phase == .active { AppDependencies.shared.liveActivity.appDidBecomeActive() }
        }
    }
}
