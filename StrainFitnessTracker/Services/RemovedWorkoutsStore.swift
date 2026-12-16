//
//  RemovedWorkoutsStore.swift
//  StrainFitnessTracker
//
//  Workouts the user removed from Fit Tracker, e.g. one recorded by accident.
//
//  The app only has read access to Apple Health, so a removed workout isn't deleted
//  there. Instead every workout query filters it out, which takes it off the day's
//  activities, strain, stats and predictions. Removing can be undone.
//

import Foundation
import HealthKit
import Combine

/// One removed workout, kept so it can be listed and restored.
struct RemovedWorkout: Codable, Identifiable, Equatable {
    let id: UUID
    let workoutTypeRawValue: UInt
    let startDate: Date
    let endDate: Date
    let strain: Double?

    var workoutType: HKWorkoutActivityType {
        HKWorkoutActivityType(rawValue: workoutTypeRawValue) ?? .other
    }
}

/// Thread-safe lookups used by HealthKit query callbacks, which run off the main actor.
nonisolated enum RemovedWorkoutFilter {
    static let keysDefaultsKey = "removedWorkoutKeys"

    /// A workout is matched by its HealthKit UUID, or by type + start time. The second
    /// key covers workouts stored before summaries carried the HealthKit UUID.
    static func keys(id: UUID, typeRawValue: UInt, startDate: Date) -> [String] {
        [id.uuidString, "\(typeRawValue)@\(Int(startDate.timeIntervalSince1970))"]
    }

    static func isRemoved(_ workout: HKWorkout) -> Bool {
        let removed = Set(UserDefaults.standard.stringArray(forKey: keysDefaultsKey) ?? [])
        guard !removed.isEmpty else { return false }
        return keys(
            id: workout.uuid,
            typeRawValue: workout.workoutActivityType.rawValue,
            startDate: workout.startDate
        ).contains { removed.contains($0) }
    }
}

extension Array where Element == HKWorkout {
    /// Drops workouts the user removed from Fit Tracker.
    nonisolated func excludingRemoved() -> [HKWorkout] {
        filter { !RemovedWorkoutFilter.isRemoved($0) }
    }
}

@MainActor
final class RemovedWorkoutsStore: ObservableObject {
    static let shared = RemovedWorkoutsStore()

    @Published private(set) var removed: [RemovedWorkout] = []

    private let defaults = UserDefaults.standard
    private let recordsKey = "removedWorkouts"

    private init() {
        if let data = defaults.data(forKey: recordsKey),
           let decoded = try? JSONDecoder().decode([RemovedWorkout].self, from: data) {
            removed = decoded
        }
    }

    /// Removed workouts that started on the same day as `date`, newest first.
    func removed(on date: Date) -> [RemovedWorkout] {
        removed
            .filter { Calendar.current.isDate($0.startDate, inSameDayAs: date) }
            .sorted { $0.startDate > $1.startDate }
    }

    func remove(_ workout: WorkoutSummary) {
        guard !removed.contains(where: { $0.id == workout.id }) else { return }
        removed.append(RemovedWorkout(
            id: workout.id,
            workoutTypeRawValue: workout.workoutType.rawValue,
            startDate: workout.startDate,
            endDate: workout.endDate,
            strain: workout.strain
        ))
        persist()
        WorkoutCutoffManager.shared.discardPending(forWorkout: workout.id)
    }

    func restore(_ workout: RemovedWorkout) {
        removed.removeAll { $0.id == workout.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(removed) {
            defaults.set(data, forKey: recordsKey)
        }
        let keys = removed.flatMap {
            RemovedWorkoutFilter.keys(id: $0.id, typeRawValue: $0.workoutTypeRawValue, startDate: $0.startDate)
        }
        defaults.set(keys, forKey: RemovedWorkoutFilter.keysDefaultsKey)
    }
}
