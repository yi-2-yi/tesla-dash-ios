import SwiftUI
import UIKit

@main
struct VoltDashApp: App {
    @StateObject private var coordinator = DashboardCoordinator()

    var body: some Scene {
        WindowGroup {
            RootDashboardView(coordinator: coordinator)
                .preferredColorScheme(coordinator.themePreference.colorScheme)
                .onAppear {
                    // Never dim or lock the iPhone screen while acting as a driving instrument cluster
                    UIApplication.shared.isIdleTimerDisabled = true
                    coordinator.bootstrap()
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
        }
    }
}
