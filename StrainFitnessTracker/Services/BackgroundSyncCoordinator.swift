//
//  BackgroundSyncCoordinator.swift
//  StrainFitnessTracker
//
//  Keeps today's numbers (and so the watch face) current without the app open.
//  HealthKit wakes the app when the watch writes a workout, sleep, HRV or resting
//  heart rate; this syncs today and pushes the result to the watch before iOS
//  suspends the app again.
//

import Foundation
import HealthKit

@MainActor
final class BackgroundSyncCoordinator {

    static let shared = BackgroundSyncCoordinator()

    /// HealthKit often reports several types at once (e.g. sleep, HRV and resting HR
    /// after waking), so syncs closer together than this are merged.
    private let minimumInterval: TimeInterval = 120

    private let healthStore = HealthKitManager.shared.healthStore
    private var started = false
    private var lastSync: Date?
    private var syncTask: Task<Void, Never>?

    private init() {}

    /// Starts the observers. Must run at every launch, including background launches,
    /// so HealthKit has something to deliver to.
    func start() {
        guard !started, HKHealthStore.isHealthDataAvailable() else { return }
        started = true

        var types: [HKSampleType] = [HKObjectType.workoutType()]
        if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) { types.append(sleep) }
        for identifier in [HKQuantityTypeIdentifier.heartRateVariabilitySDNN, .restingHeartRate] {
            if let type = HKQuantityType.quantityType(forIdentifier: identifier) { types.append(type) }
        }

        for type in types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completionHandler, error in
                guard error == nil else {
                    completionHandler()
                    return
                }
                Task { @MainActor in
                    await BackgroundSyncCoordinator.shared.syncForNewData(type: type.identifier)
                    // Telling HealthKit we're done lets iOS suspend the app again
                    completionHandler()
                }
            }
            healthStore.execute(query)
            healthStore.enableBackgroundDelivery(for: type, frequency: .immediate) { success, error in
                if !success {
                    print("⚠️ Background delivery not enabled for \(type.identifier): \(error?.localizedDescription ?? "unknown")")
                }
            }
        }
        print("🛰️ Background sync observers started (\(types.count) types)")
    }

    private func syncForNewData(type: String) async {
        // Join a sync that's already running instead of starting another
        if let syncTask {
            await syncTask.value
            return
        }
        if let lastSync, Date().timeIntervalSince(lastSync) < minimumInterval {
            return
        }

        let task = Task { @MainActor in
            print("🛰️ New \(type) in HealthKit — syncing today")
            lastSync = Date()
            await DataSyncService.shared.quickSync(forceRefresh: true)
            // quickSync pushes to the watch; give that transfer a moment to leave
            await PhoneConnectivityManager.shared.waitForPendingTransfers()
        }
        syncTask = task
        await task.value
        syncTask = nil
    }
}
