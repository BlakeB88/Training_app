import Foundation
import Combine
import HealthKit

@MainActor
final class HunterStatsViewModel: ObservableObject {
    @Published var snapshot: HunterStatsSnapshot?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var showSwimTimeInput = false

    private let repository: MetricsRepository
    private let statsEngine = HunterStatsEngine()
    private let persistence = HunterProgressPersistence()
    private let swimPersistence = SwimTimePersistence()
    private let healthKitManager: HealthKitManager

    init(repository: MetricsRepository? = nil, healthKitManager: HealthKitManager = .shared) {
        self.repository = repository ?? MetricsRepository()
        self.healthKitManager = healthKitManager
    }

    func load() async {
        await refresh()
    }

    func refresh() async {
        isLoading = true
        errorMessage = nil
        do {
            let metrics = try repository.fetchRecentDailyMetrics(days: 30)
            let body = await buildBodyCompositionInputs()
            
            // Use manual swim times instead of workout data
            let swimEvents = buildSwimEventsFromManualInput()
            
            let baseXP = persistence.load()
            let inputs = HunterStatsInputs(
                metricsHistory: metrics,
                bodyComposition: body,
                swimEventPRs: swimEvents,
                xpState: baseXP,
                swimTimesAreSamples: swimPersistence.getAllBestTimes().isEmpty
            )
            let snapshot = statsEngine.makeSnapshot(from: inputs)
            persistence.save(snapshot.xpState, base: baseXP)
            self.snapshot = snapshot

            // Share rank with widget + Watch
            DataSharingManager.shared.saveRank(snapshot.hunterRank.displayName)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - Builders
    private func buildBodyCompositionInputs() async -> BodyCompositionInputs {
        var inputs = defaultBodyComposition()

        guard healthKitManager.isAuthorized else {
            return inputs
        }

        do {
            let snapshot = try await healthKitManager.fetchBodyCompositionSnapshot()

            if let weight = snapshot.weight {
                inputs.weight = weight
                inputs.measured.insert(.weight)
            }

            if let leanMass = snapshot.leanBodyMass {
                inputs.measured.insert(.leanMass)
                inputs.fatFreeMass = leanMass
                inputs.muscleMass = max(leanMass * 0.9, leanMass - 8)
                if inputs.weight > 0 {
                    let leanRatio = leanMass / inputs.weight
                    inputs.bodyWaterPercentage = min(75, max(45, leanRatio * 72))
                    inputs.proteinPercentage = min(30, max(12, leanRatio * 28))
                    inputs.boneMass = max(6, leanMass * 0.04)
                }
                let leanMassKg = leanMass * 0.45359237
                inputs.bmr = max(1200, round(370 + (21.6 * leanMassKg)))
            }

            if let bodyFat = snapshot.bodyFatPercentage {
                inputs.measured.insert(.bodyFat)
                inputs.bodyFatPercentage = bodyFat
                inputs.subcutaneousFatPercentage = bodyFat * 0.8
                inputs.visceralFat = max(4, (bodyFat - 8) * 0.6)
            }

            if let weight = snapshot.weight,
               let height = snapshot.height,
               height > 0 {
                let weightKg = weight * 0.45359237
                let bmi = weightKg / (height * height)
                inputs.bmi = (bmi * 10).rounded() / 10
                inputs.measured.insert(.bmi)
            }
        } catch {
            print("⚠️ Failed to fetch body composition: \(error.localizedDescription)")
        }

        return inputs
    }

    private func defaultBodyComposition() -> BodyCompositionInputs {
        return BodyCompositionInputs(
            weight: 182,
            bodyFatPercentage: 17.5,
            visceralFat: 9,
            subcutaneousFatPercentage: 14,
            muscleMass: 82,
            fatFreeMass: 150,
            bodyWaterPercentage: 58,
            boneMass: 8.5,
            bmi: 24.5,
            bmr: 1850,
            metabolicAge: 29,
            proteinPercentage: 18
        )
    }

    // NEW: Build swim events from manual user input
    private func buildSwimEventsFromManualInput() -> [SwimEventInput] {
        let manualTimes = swimPersistence.getAllBestTimes()
        
        if manualTimes.isEmpty {
            return defaultSwimEvents()
        }
        
        return manualTimes
    }

    // DEPRECATED: Old method that parsed workout data
    private func buildSwimEvents(from metrics: [SimpleDailyMetrics]) -> [SwimEventInput] {
        var bestByEvent: [Double: SwimEventInput] = [:]
        let workouts = metrics.flatMap { $0.workouts }
        for workout in workouts where workout.workoutType == .swimming {
            guard let distance = workout.distance, distance > 0 else { continue }
            guard let definition = SwimEventDefinition.closestMatch(for: distance, unit: .meters) else { continue }
            let duration = workout.duration
            if let existing = bestByEvent[definition.distance], existing.personalRecordSeconds <= duration {
                continue
            }
            bestByEvent[definition.distance] = SwimEventInput(
                definition: definition,
                personalRecordSeconds: duration,
                recordDate: workout.endDate
            )
        }

        if bestByEvent.isEmpty {
            return defaultSwimEvents()
        }

        return Array(bestByEvent.values)
    }

    private func defaultSwimEvents() -> [SwimEventInput] {
        let today = Date()
        let freestyle100 = SwimEventDefinition.expandedCatalog.first { $0.displayName == "100m Freestyle" && $0.unit == .meters }
        let freestyle200 = SwimEventDefinition.expandedCatalog.first { $0.displayName == "200m Freestyle" && $0.unit == .meters }
        let freestyle800 = SwimEventDefinition.expandedCatalog.first { $0.displayName == "800m Freestyle" && $0.unit == .meters }

        return [
            freestyle100.map { SwimEventInput(definition: $0, personalRecordSeconds: 28.5, recordDate: today.addingTimeInterval(-86400 * 3)) },
            freestyle200.map { SwimEventInput(definition: $0, personalRecordSeconds: 125.0, recordDate: today.addingTimeInterval(-86400 * 10)) },
            freestyle800.map { SwimEventInput(definition: $0, personalRecordSeconds: 520.0, recordDate: today.addingTimeInterval(-86400 * 15)) }
        ].compactMap { $0 }
    }
}

/// Stores XP so today's award is counted once, however often stats refresh.
///
/// Two states are kept: the total *including* the last award, and the total from
/// before that award ("base"). On the day of the award, refreshes recompute today's XP
/// on top of the base, replacing the earlier figure. On a later day, the last full
/// total becomes the new base.
private struct HunterProgressPersistence {
    private let levelKey = "hunter.level"
    private let xpKey = "hunter.xp"
    private let xpToNextKey = "hunter.xp.next"
    private let baseLevelKey = "hunter.base.level"
    private let baseXPKey = "hunter.base.xp"
    private let baseXPToNextKey = "hunter.base.xp.next"
    private let awardDayKey = "hunter.award.day"

    private let defaults = UserDefaults.standard

    /// The state today's XP should be added to.
    func load() -> HunterXPState {
        if let awardDay = defaults.object(forKey: awardDayKey) as? Date,
           Calendar.current.isDateInToday(awardDay) {
            return state(level: baseLevelKey, xp: baseXPKey, xpToNext: baseXPToNextKey)
        }
        return state(level: levelKey, xp: xpKey, xpToNext: xpToNextKey)
    }

    /// Saves `state` (base plus today's award) along with the base it was built on.
    func save(_ state: HunterXPState, base: HunterXPState) {
        defaults.set(state.level, forKey: levelKey)
        defaults.set(state.currentXP, forKey: xpKey)
        defaults.set(state.xpToNextLevel, forKey: xpToNextKey)
        defaults.set(base.level, forKey: baseLevelKey)
        defaults.set(base.currentXP, forKey: baseXPKey)
        defaults.set(base.xpToNextLevel, forKey: baseXPToNextKey)
        defaults.set(Date(), forKey: awardDayKey)
    }

    private func state(level levelKey: String, xp xpKey: String, xpToNext xpToNextKey: String) -> HunterXPState {
        let level = defaults.integer(forKey: levelKey)
        let storedLevel = level == 0 ? 1 : level
        let xpToNext = defaults.integer(forKey: xpToNextKey)
        let requirement = xpToNext == 0 ? HunterLevelCurve.nextRequirement(for: storedLevel) : xpToNext
        return HunterXPState(level: storedLevel, currentXP: defaults.integer(forKey: xpKey), xpToNextLevel: requirement, earnedToday: 0)
    }
}
