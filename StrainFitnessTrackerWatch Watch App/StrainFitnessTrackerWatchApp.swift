import SwiftUI
import WatchKit

@main
struct StrainFitnessTrackerWatch: App {
    init() {
        print("🟢 [Watch] App launched successfully on watchOS \(WKInterfaceDevice.current().systemVersion)")
        WatchConnectivityManager.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            // A navigation stack gives the screen a real title bar, so scrolled
            // content no longer overlaps the clock
            NavigationStack {
                WatchDashboardView()
            }
        }
        // Background deliveries from the iPhone (including complication transfers)
        .backgroundTask(.watchConnectivity) {
            await WatchConnectivityManager.shared.handleBackgroundDelivery()
        }
    }
}
