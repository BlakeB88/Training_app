import Foundation
import HealthKit
import Testing
@testable import StrainFitnessTracker

struct StrainFitnessTrackerTests {
    private let profile = HeartRateProfile(maxHeartRate: 190, restingHeartRate: 55, age: 30)

    @Test func poolSwimWithNoisyPaceStaysModerate() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 45,
            calories: 430,
            distanceMeters: 5000,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let strain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            heartRateData: Array(repeating: 136, count: 12)
        )

        #expect(strain < 12.0)
        #expect(strain > 8.0)
    }

    @Test func longHardPoolSwimKeepsPremiumWithoutNearMaxing() async {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 90,
            calories: 950,
            distanceMeters: 4200,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let swimStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            heartRateData: Array(repeating: 152, count: 18)
        )

        let cyclingWorkout = makeWorkout(
            activityType: .cycling,
            durationMinutes: 60,
            calories: 550
        )

        let cyclingStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: cyclingWorkout,
            hrProfile: profile
        )

        #expect(swimStrain > cyclingStrain)
        #expect(swimStrain > 12.0)
        #expect(swimStrain < 17.0)
    }

    @Test func veryLongHardPoolSwimReachesHighTeens() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 129,
            calories: 839,
            distanceMeters: 4850,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let strain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 146
        )

        #expect(strain >= 17.0)
        #expect(strain < 20.0)
    }

    @Test func openWaterSwimLetsPaceMatterMoreThanPool() {
        let poolWorkout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 50,
            calories: 500,
            distanceMeters: 3800,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )
        let openWaterWorkout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 50,
            calories: 500,
            distanceMeters: 3800,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.openWater.rawValue)
            ]
        )

        let heartRateData = Array(repeating: 142, count: 16)
        let poolStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: poolWorkout,
            hrProfile: profile,
            heartRateData: heartRateData
        )
        let openWaterStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: openWaterWorkout,
            hrProfile: profile,
            heartRateData: heartRateData
        )

        #expect(openWaterStrain > poolStrain)
    }

    @Test func heartRateDrivesSwimStrainMoreThanSecondaryInputs() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 95,
            calories: 760,
            distanceMeters: 4700,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let lowerHRStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 136
        )
        let higherHRStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 150
        )

        #expect(higherHRStrain > lowerHRStrain)
        #expect(higherHRStrain - lowerHRStrain >= 2.0)
    }

    @Test func swimMinimumHeartRateOnlyAddsSmallStabilityEffect() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 75,
            calories: 640,
            distanceMeters: 3600,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let lowerMinHRStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 142,
            minHeartRateOverride: 110
        )
        let higherMinHRStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 142,
            minHeartRateOverride: 126
        )

        #expect(higherMinHRStrain > lowerMinHRStrain)
        #expect(higherMinHRStrain - lowerMinHRStrain < 0.5)
    }

    @Test func poolSwimWithoutHeartRateFallsBackWithoutInflation() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 35,
            calories: 280,
            distanceMeters: 3200,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue)
            ]
        )

        let strain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: workout,
            hrProfile: profile
        )

        #expect(strain < 9.5)
        #expect(strain > 4.0)
    }

    @Test func strokeMultiplierAddsOnlySmallPremium() {
        let freestyleWorkout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 60,
            calories: 620,
            distanceMeters: 3000,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue),
                HKMetadataKeySwimmingStrokeStyle: NSNumber(value: HKSwimmingStrokeStyle.freestyle.rawValue)
            ]
        )
        let butterflyWorkout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 60,
            calories: 620,
            distanceMeters: 3000,
            metadata: [
                HKMetadataKeySwimmingLocationType: NSNumber(value: HKWorkoutSwimmingLocationType.pool.rawValue),
                HKMetadataKeySwimmingStrokeStyle: NSNumber(value: HKSwimmingStrokeStyle.butterfly.rawValue)
            ]
        )

        let heartRateData = Array(repeating: 145, count: 14)
        let freestyleStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: freestyleWorkout,
            hrProfile: profile,
            heartRateData: heartRateData
        )
        let butterflyStrain = SwimmingStrainCalculator.calculateSwimmingStrain(
            workout: butterflyWorkout,
            hrProfile: profile,
            heartRateData: heartRateData
        )

        #expect(butterflyStrain > freestyleStrain)
        #expect(butterflyStrain <= freestyleStrain * 1.08 + 0.01)
    }

    @Test func nonSwimmingFallbackFormulaIsUnchanged() async {
        let workout = makeWorkout(
            activityType: .walking,
            durationMinutes: 60,
            calories: 300
        )

        let strain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile
        )

        let expectedIntensity = min((300.0 / 60.0) / 12.0, 1.0) * 0.7
        let expectedStrain = min(log2(expectedIntensity * 60.0 + 300.0 * 0.3 + 1.0) * 3.0, 21.0)

        #expect(abs(strain - expectedStrain) < 0.0001)
    }

    @Test func nonSwimmingHeartRateBiasBeatsCalorieOnlyDifferences() async {
        let workout = makeWorkout(
            activityType: .cycling,
            durationMinutes: 60,
            calories: 500
        )

        let lowerHRHigherCalories = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 128,
            caloriesOverride: 620
        )
        let higherHRLowerCalories = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 152,
            caloriesOverride: 460
        )

        #expect(higherHRLowerCalories > lowerHRHigherCalories)
        #expect(higherHRLowerCalories - lowerHRHigherCalories >= 1.0)
    }

    @Test func nonSwimmingMinimumHeartRateOnlySlightlyMovesIntensityAndStrain() async {
        let workout = makeWorkout(
            activityType: .cycling,
            durationMinutes: 60,
            calories: 500
        )

        let lowerMinIntensity = StrainCalculator.calculateHRIntensity(
            avgHR: 145,
            minHR: 104,
            profile: profile
        )
        let higherMinIntensity = StrainCalculator.calculateHRIntensity(
            avgHR: 145,
            minHR: 122,
            profile: profile
        )

        let lowerMinStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 145,
            minHeartRateOverride: 104
        )
        let higherMinStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 145,
            minHeartRateOverride: 122
        )

        #expect(higherMinIntensity > lowerMinIntensity)
        #expect(higherMinIntensity - lowerMinIntensity < 0.04)
        #expect(higherMinStrain > lowerMinStrain)
        #expect(higherMinStrain - lowerMinStrain < 0.35)
    }

    @Test func nonSwimmingAverageHeartRateChangesMatterMoreThanMinimumHeartRate() async {
        let workout = makeWorkout(
            activityType: .cycling,
            durationMinutes: 60,
            calories: 500
        )

        let lowerAvgIntensity = StrainCalculator.calculateHRIntensity(
            avgHR: 136,
            minHR: 118,
            profile: profile
        )
        let higherAvgIntensity = StrainCalculator.calculateHRIntensity(
            avgHR: 152,
            minHR: 118,
            profile: profile
        )

        let lowerAvgStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 136,
            minHeartRateOverride: 118
        )
        let higherAvgStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: profile,
            averageHeartRateOverride: 152,
            minHeartRateOverride: 118
        )

        #expect(higherAvgIntensity > lowerAvgIntensity)
        #expect(higherAvgIntensity - lowerAvgIntensity >= 0.12)
        #expect(higherAvgStrain > lowerAvgStrain)
        #expect(higherAvgStrain - lowerAvgStrain >= 1.0)
    }

    @Test func autoWorkoutCutoffUsesBufferedLowHeartRateStart() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 90,
            calories: 600
        )

        let samples: [(date: Date, heartRate: Double)] = [
            (workout.startDate.addingTimeInterval(45 * 60), 132),
            (workout.startDate.addingTimeInterval(60 * 60), 118),
            (workout.startDate.addingTimeInterval(65 * 60), 112),
            (workout.startDate.addingTimeInterval(70 * 60), 109)
        ]

        let effectiveEndDate = WorkoutAutoCutoff.effectiveEndDate(for: workout, heartRateSamples: samples)

        #expect(effectiveEndDate == workout.startDate.addingTimeInterval(65 * 60))
    }

    @Test func autoWorkoutCutoffIgnoresBriefLowHeartRateDip() {
        let workout = makeWorkout(
            activityType: .swimming,
            durationMinutes: 90,
            calories: 600
        )

        let samples: [(date: Date, heartRate: Double)] = [
            (workout.startDate.addingTimeInterval(55 * 60), 118),
            (workout.startDate.addingTimeInterval(62 * 60), 116),
            (workout.startDate.addingTimeInterval(63 * 60), 124),
            (workout.startDate.addingTimeInterval(74 * 60), 114)
        ]

        let effectiveEndDate = WorkoutAutoCutoff.effectiveEndDate(for: workout, heartRateSamples: samples)

        #expect(effectiveEndDate == nil)
    }

    private func makeWorkout(
        activityType: HKWorkoutActivityType,
        durationMinutes: Double,
        calories: Double,
        distanceMeters: Double? = nil,
        metadata: [String: Any] = [:]
    ) -> HKWorkout {
        let startDate = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let endDate = startDate.addingTimeInterval(durationMinutes * 60.0)
        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: calories)
        let distance = distanceMeters.map { HKQuantity(unit: .meter(), doubleValue: $0) }

        return HKWorkout(
            activityType: activityType,
            start: startDate,
            end: endDate,
            duration: durationMinutes * 60.0,
            totalEnergyBurned: energy,
            totalDistance: distance,
            metadata: metadata.isEmpty ? nil : metadata
        )
    }
}

// MARK: - CNS Readiness

struct CNSReadinessTests {
    private let calendar = Calendar.current
    private let today = Date().startOfDay

    // Deterministic wobble so baselines have a realistic spread
    private func wobble(_ i: Int) -> Double { [0.0, 1.0, -1.0, 0.5, -0.5, 1.5, -1.5][i % 7] }

    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: -offset, to: today)! }

    /// 35 prior days of steady data, no workouts.
    private func makeHistory() -> (history: [SimpleDailyMetrics], records: [Date: CNSDayRecord]) {
        var history: [SimpleDailyMetrics] = []
        var records: [Date: CNSDayRecord] = [:]
        for offset in 1...35 {
            let date = day(offset)
            history.append(SimpleDailyMetrics(
                date: date,
                sleepDuration: 7.5 + wobble(offset) * 0.2,
                hrvAverage: 60 + wobble(offset) * 4,
                restingHeartRate: 55 + wobble(offset)
            ))
            var record = CNSDayRecord(date: date)
            record.rmssd = 50 + wobble(offset) * 4
            record.deepSleepHours = 1.2 + wobble(offset) * 0.1
            records[date] = record
        }
        return (history, records)
    }

    private func evaluate(
        today metrics: SimpleDailyMetrics,
        todayRecord: CNSDayRecord?,
        history: [SimpleDailyMetrics],
        records: [Date: CNSDayRecord]
    ) -> CNSResult {
        var allRecords = records
        if let todayRecord { allRecords[today] = todayRecord }
        return CNSReadinessCalculator.evaluate(
            metrics: metrics,
            history: history + [metrics],
            records: allRecords,
            watchChecks: [],
            maxHeartRate: 190
        )
    }

    @Test func rmssdOfSteadyAlternatingBeats() {
        // Intervals alternate 1.00 s / 1.05 s, so every successive difference is 50 ms
        var time = 0.0
        var beats: [CNSMath.Beat] = []
        for i in 0..<60 {
            beats.append(CNSMath.Beat(time: time, precededByGap: false))
            time += i % 2 == 0 ? 1.0 : 1.05
        }
        let value = CNSMath.rmssd(beats: beats)
        #expect(value != nil)
        #expect(abs((value ?? 0) - 50) < 0.5)
    }

    @Test func rmssdIgnoresGapsAndArtifacts() {
        var time = 0.0
        var beats: [CNSMath.Beat] = []
        for i in 0..<60 {
            // A missed-beat gap and one ectopic beat in the middle
            let gap = i == 30
            beats.append(CNSMath.Beat(time: time, precededByGap: gap))
            time += i == 20 ? 0.5 : (i % 2 == 0 ? 1.0 : 1.05)
        }
        let value = CNSMath.rmssd(beats: beats)
        #expect(abs((value ?? 0) - 50) < 0.5)
    }

    @Test func rmssdNeedsEnoughBeats() {
        let beats = (0..<10).map { CNSMath.Beat(time: Double($0), precededByGap: false) }
        #expect(CNSMath.rmssd(beats: beats) == nil)
    }

    @Test func typicalDayScoresAroundSixty() {
        let (history, records) = makeHistory()
        let metrics = SimpleDailyMetrics(date: today, sleepDuration: 7.5, hrvAverage: 60, restingHeartRate: 55)
        var record = CNSDayRecord(date: today)
        record.rmssd = 50
        record.deepSleepHours = 1.2

        let result = evaluate(today: metrics, todayRecord: record, history: history, records: records)

        #expect(result.hasCoreSignals)
        #expect(result.components.usedRMSSD)
        #expect(result.components.hrvStabilityScore != nil)
        #expect(result.score > 52 && result.score < 70)
    }

    @Test func lowHRVHighRHRAndHeavyTrainingScoresFatigued() {
        var (history, records) = makeHistory()
        // Hard strength sessions on each of the last 3 days
        for offset in 1...3 {
            let date = day(offset)
            let start = calendar.date(byAdding: .hour, value: 17, to: date)!
            let workout = WorkoutSummary(
                id: UUID(),
                workoutType: .traditionalStrengthTraining,
                startDate: start,
                endDate: start.addingTimeInterval(5400),
                duration: 5400,
                calories: 700,
                maxHeartRate: 180,
                strain: 17
            )
            if let index = history.firstIndex(where: { $0.date == date }) {
                history[index].workouts = [workout]
            }
        }
        let metrics = SimpleDailyMetrics(date: today, sleepDuration: 5.5, hrvAverage: 40, restingHeartRate: 63)
        var record = CNSDayRecord(date: today)
        record.rmssd = 30
        record.deepSleepHours = 0.6

        let result = evaluate(today: metrics, todayRecord: record, history: history, records: records)

        #expect(result.level == .fatigued)
        #expect(!CNSReadinessCalculator.limitingFactors(result.components).isEmpty)
    }

    @Test func fallsBackToSDNNWithoutHeartbeatData() {
        let (history, _) = makeHistory()
        let metrics = SimpleDailyMetrics(date: today, sleepDuration: 7.5, hrvAverage: 60, restingHeartRate: 55)

        let result = evaluate(today: metrics, todayRecord: nil, history: history, records: [:])

        #expect(result.hasCoreSignals)
        #expect(!result.components.usedRMSSD)
        #expect(result.components.hrvScore != nil)
        #expect(result.components.temperatureScore == nil)
        #expect(result.components.watchCheckScore == nil)
        #expect(result.score > 50 && result.score < 72)
    }

    @Test func noHRVOrRestingHRMeansNoScore() {
        let metrics = SimpleDailyMetrics(date: today, sleepDuration: 7.5)
        let result = evaluate(today: metrics, todayRecord: nil, history: [], records: [:])
        #expect(!result.hasCoreSignals)
    }

    @Test func watchCheckNeedsFiveEarlierChecks() {
        let check = CNSWatchCheck(date: today, tapsPerSecond: 6, supineHeartRate: 55, standingPeakHeartRate: 80)
        let few = (1...3).map { CNSWatchCheck(date: day($0), tapsPerSecond: 6, supineHeartRate: 55, standingPeakHeartRate: 80) }
        #expect(CNSReadinessCalculator.watchCheckDeviation(check, baseline: few) == nil)

        let enough = (1...6).map {
            CNSWatchCheck(date: day($0), tapsPerSecond: 6 + wobble($0) * 0.2, supineHeartRate: 55, standingPeakHeartRate: 80 + wobble($0) * 2)
        }
        let slow = CNSWatchCheck(date: today, tapsPerSecond: 4.5, supineHeartRate: 55, standingPeakHeartRate: 95)
        #expect((CNSReadinessCalculator.watchCheckDeviation(slow, baseline: enough) ?? 0) < -1)
    }
}
