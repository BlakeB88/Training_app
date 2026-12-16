//
//  WatchHeartRateMonitor.swift
//  StrainFitnessTrackerWatch Watch App
//
//  Live heart rate for the CNS morning check. Runs a short workout session for fast
//  heart rate updates and discards it afterwards, so nothing is saved to Health and
//  the check never counts towards strain.
//

import Foundation
import HealthKit
import Combine

@MainActor
final class WatchHeartRateMonitor: NSObject, ObservableObject {

    @Published private(set) var heartRate: Double?
    @Published private(set) var isRunning = false
    @Published private(set) var errorMessage: String?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// Each reading with its time, so a phase can be summarized afterwards.
    private(set) var readings: [(date: Date, bpm: Double)] = []

    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable(),
              let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return false }

        // Skip the prompt if workout write access is already granted.
        // authorizationStatus is only reliable for share (write) types, not read types.
        if healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized {
            return true
        }

        do {
            try await healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [heartRateType])
            return true
        } catch {
            errorMessage = "Health access is needed for heart rate."
            return false
        }
    }

    func start() async {
        guard !isRunning else { return }
        guard await requestAuthorization() else { return }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .mindAndBody
        configuration.locationType = .indoor

        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
            builder.delegate = self
            self.session = session
            self.builder = builder
            readings = []

            let startDate = Date()
            session.startActivity(with: startDate)
            try await builder.beginCollection(at: startDate)
            isRunning = true
        } catch {
            errorMessage = "Couldn't start heart rate: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard let session, let builder else { return }
        session.end()
        builder.endCollection(withEnd: Date()) { _, _ in
            builder.discardWorkout()
        }
        self.session = nil
        self.builder = nil
        isRunning = false
    }

    /// Average heart rate from `start` onwards.
    func averageHeartRate(since start: Date) -> Double? {
        let values = readings.filter { $0.date >= start }.map(\.bpm)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Highest heart rate from `start` onwards.
    func peakHeartRate(since start: Date) -> Double? {
        readings.filter { $0.date >= start }.map(\.bpm).max()
    }

    fileprivate func record(_ bpm: Double) {
        heartRate = bpm
        readings.append((Date(), bpm))
    }
}

extension WatchHeartRateMonitor: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(heartRateType),
              let quantity = workoutBuilder.statistics(for: heartRateType)?.mostRecentQuantity() else { return }
        let bpm = quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        Task { @MainActor in self.record(bpm) }
    }
}
