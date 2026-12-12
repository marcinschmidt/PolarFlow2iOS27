import SwiftUI

@main
struct PolarFlow2HealthApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        SyncSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                SyncCoordinator.scheduleBackgroundRefresh()
            case .active:
                model.refreshHealthStatus()
            default:
                break
            }
        }
        // Identyfikator musi być wpisany w Info.plist › BGTaskSchedulerPermittedIdentifiers.
        .backgroundTask(.appRefresh(AppConfig.backgroundTaskID)) {
            await SyncCoordinator.handleBackgroundRefresh()
        }
    }
}
