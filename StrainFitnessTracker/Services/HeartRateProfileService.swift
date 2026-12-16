//
//  HeartRateProfileService.swift
//  StrainFitnessTracker
//
//  Resolves the max heart rate and age used for strain and heart rate zones
//

import Foundation
import HealthKit

/// Max HR drives strain (heart rate reserve) and the zones on workout screens.
///
/// Automatic mode (the default) uses the higher of:
/// - an age estimate, 208 − 0.7 × age (Tanaka), which is more accurate than 220 − age,
///   especially past ~40
/// - the highest max HR recorded in a workout over the past year, ignoring readings far
///   above the age estimate (sensor spikes)
///
/// Manual mode uses the value set on the Profile screen.
@MainActor
final class HeartRateProfileService {

    static let shared = HeartRateProfileService()

    // UserDefaults keys, shared with @AppStorage on the Profile and workout screens
    static let maxHeartRateKey = "maxHeartRate"
    static let automaticMaxHeartRateKey = "maxHeartRateAutomatic"
    static let userAgeKey = "userAge"

    static let fallbackMaxHeartRate = 190.0

    /// Workout peaks more than this far above the age estimate are treated as artifacts.
    private let maximumPeakAboveEstimate = 25.0
    private let refreshInterval: TimeInterval = 3600

    private let defaults = UserDefaults.standard
    private let repository = MetricsRepository()
    private var lastRefresh: Date?

    private init() {}

    var isAutomatic: Bool {
        defaults.object(forKey: Self.automaticMaxHeartRateKey) as? Bool ?? true
    }

    /// Max HR in bpm. Sync paths call `refreshIfNeeded()` first so automatic mode is current.
    var maxHeartRate: Double {
        let stored = defaults.integer(forKey: Self.maxHeartRateKey)
        return stored > 0 ? Double(stored) : Self.fallbackMaxHeartRate
    }

    /// Age entered on the Profile screen, otherwise from the Health app's date of birth.
    var age: Int? {
        if defaults.object(forKey: Self.userAgeKey) != nil {
            return defaults.integer(forKey: Self.userAgeKey)
        }
        return ageFromHealthKit()
    }

    func makeProfile(restingHeartRate: Double) -> HeartRateProfile {
        refreshIfNeeded()
        return HeartRateProfile(maxHeartRate: maxHeartRate, restingHeartRate: restingHeartRate, age: age)
    }

    // MARK: - Per-workout profiles

    private static let workoutSnapshotsKey = "workoutHeartRateProfileSnapshots"
    private let snapshotRetention: TimeInterval = 400 * 24 * 3600

    /// The profile a workout is scored with, saved the first time the workout is seen.
    /// Without this, a workout's strain drifts between syncs: the day's resting HR is an
    /// average that changes as Health writes new readings, and automatic max HR rises
    /// when a new workout peak is recorded. In manual mode the max HR you set is used,
    /// so changing it on the Profile screen still updates past workouts.
    func profile(forWorkout id: UUID, restingHeartRate: Double) -> HeartRateProfile {
        refreshIfNeeded()
        var snapshots = defaults.dictionary(forKey: Self.workoutSnapshotsKey) as? [String: [String: Double]] ?? [:]
        let key = id.uuidString

        let savedRestingHR: Double
        let savedMaxHR: Double
        if let saved = snapshots[key], let rhr = saved["rhr"], let max = saved["max"] {
            savedRestingHR = rhr
            savedMaxHR = max
        } else {
            let now = Date().timeIntervalSince1970
            savedRestingHR = restingHeartRate
            savedMaxHR = maxHeartRate
            snapshots = snapshots.filter { now - ($0.value["t"] ?? now) < snapshotRetention }
            snapshots[key] = ["rhr": savedRestingHR, "max": savedMaxHR, "t": now]
            defaults.set(snapshots, forKey: Self.workoutSnapshotsKey)
        }

        return HeartRateProfile(
            maxHeartRate: isAutomatic ? savedMaxHR : maxHeartRate,
            restingHeartRate: savedRestingHR,
            age: age
        )
    }

    /// Recomputes the automatic max HR at most once an hour (or immediately with `force`).
    func refreshIfNeeded(force: Bool = false) {
        guard isAutomatic else { return }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < refreshInterval { return }
        lastRefresh = Date()

        let estimate = automaticEstimate()
        let rounded = Int(estimate.value.rounded())
        if defaults.integer(forKey: Self.maxHeartRateKey) != rounded {
            defaults.set(rounded, forKey: Self.maxHeartRateKey)
            print("❤️ Max HR set to \(rounded) bpm (age estimate: \(estimate.ageBased.map { String(format: "%.0f", $0) } ?? "–"), workout peak: \(estimate.observedPeak.map { String(format: "%.0f", $0) } ?? "–"))")
        }
    }

    /// The automatic value and what it was derived from.
    func automaticEstimate() -> (value: Double, ageBased: Double?, observedPeak: Double?) {
        let ageBased = age.map { 208 - 0.7 * Double($0) }
        let reference = ageBased ?? Self.fallbackMaxHeartRate
        let observedPeak = highestWorkoutPeak(below: reference + maximumPeakAboveEstimate)
        return (max(reference, observedPeak ?? 0), ageBased, observedPeak)
    }

    private func highestWorkoutPeak(below ceiling: Double) -> Double? {
        let end = Date().startOfDay
        let start = Calendar.current.date(byAdding: .year, value: -1, to: end)!
        let days = (try? repository.fetchDailyMetrics(from: start, to: end)) ?? []
        return days
            .flatMap { $0.workouts.compactMap(\.maxHeartRate) }
            .filter { $0 >= 100 && $0 <= min(ceiling, 230) }
            .max()
    }

    private func ageFromHealthKit() -> Int? {
        guard let birthday = try? HealthKitManager.shared.healthStore.dateOfBirthComponents(),
              let birthDate = Calendar.current.date(from: birthday) else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year
    }
}
