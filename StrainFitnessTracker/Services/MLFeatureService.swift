//
//  MLFeatureService.swift
//  StrainFitnessTracker
//
//  Service for generating ML-ready features with rolling averages and trends
//

import Foundation

@MainActor
class MLFeatureService {

    static let shared = MLFeatureService()

    private let repository: MetricsRepository
    private let nutritionQuery: NutritionQuery

    /// Days of history fetched before each target date. Covers the 28-day
    /// baselines (HRV/RHR/chronic strain) that RecoveryCalculator scores against.
    private let lookbackDays = 28

    /// Strain below this counts as a rest day.
    private let restDayStrainThreshold = 5.0

    private init() {
        self.repository = MetricsRepository()
        self.nutritionQuery = NutritionQuery()
    }

    // MARK: - Generate ML Metrics

    /// Generate complete ML metrics for a date with all rolling features.
    /// - Parameter includeNutrition: nutrition needs 7 HealthKit queries per day;
    ///   pass false for bulk/training runs where the model doesn't use those fields.
    func generateMLMetrics(for date: Date, includeNutrition: Bool = true) async throws -> MLDailyMetrics {
        print("🤖 Generating ML metrics for \(date.formatted(.dateTime.month().day()))...")

        guard let simple = try repository.fetchDailyMetrics(for: date) else {
            throw MLFeatureError.missingBaseMetrics
        }

        let calendar = Calendar.current
        let day = date.startOfDay
        let lookbackStart = calendar.date(byAdding: .day, value: -lookbackDays, to: day)!
        let historical = try repository.fetchDailyMetrics(from: lookbackStart, to: day)
            .filter { $0.date.startOfDay < day }

        var mlMetrics = buildFeatures(from: simple, historical: historical)

        if includeNutrition {
            mlMetrics = await addNutritionFeatures(to: mlMetrics, date: date)
        }

        // Tomorrow's recovery if available (target variable)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        if let tomorrowMetrics = try? repository.fetchDailyMetrics(for: tomorrow) {
            mlMetrics.tomorrowRecovery = tomorrowMetrics.recovery
        }

        print("✅ ML metrics generated successfully")
        return mlMetrics
    }

    /// Generate ML metrics for multiple dates (batch processing).
    /// Fetches the entire range (plus lookback) in one query and builds features
    /// in memory with a sliding window — no per-day store round-trips and no
    /// nutrition queries.
    func generateMLMetricsBatch(from startDate: Date, to endDate: Date) async throws -> [MLDailyMetrics] {
        let calendar = Calendar.current
        let start = startDate.startOfDay
        let end = endDate.startOfDay

        let lookbackStart = calendar.date(byAdding: .day, value: -lookbackDays, to: start)!
        let dayAfterEnd = calendar.date(byAdding: .day, value: 1, to: end)!

        // Repository returns one row per day, ascending
        let allMetrics = try repository.fetchDailyMetrics(from: lookbackStart, to: dayAfterEnd)
        let days = allMetrics.map { $0.date.startOfDay }

        var results: [MLDailyMetrics] = []
        var windowLow = 0

        for index in days.indices where days[index] >= start && days[index] <= end {
            let day = days[index]
            let windowStart = calendar.date(byAdding: .day, value: -lookbackDays, to: day)!
            while days[windowLow] < windowStart { windowLow += 1 }

            var mlMetrics = buildFeatures(from: allMetrics[index], historical: Array(allMetrics[windowLow..<index]))

            let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
            if index + 1 < days.count, days[index + 1] == tomorrow {
                mlMetrics.tomorrowRecovery = allMetrics[index + 1].recovery
            }

            results.append(mlMetrics)
        }

        let totalDays = (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
        print("📊 Generated \(results.count) ML metric records (skipped \(totalDays - results.count) days without data)")
        return results
    }

    // MARK: - Feature Building

    /// Build all derived features from a day's base metrics and its history.
    /// `historical` must contain only days strictly before the target date, ascending.
    private func buildFeatures(from simple: SimpleDailyMetrics, historical: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var mlMetrics = MLDailyMetrics(from: simple)

        let date = mlMetrics.date
        let last28Days = window(historical, endingBefore: date, days: 28)
        let last7Days = window(historical, endingBefore: date, days: 7)
        let last3Days = window(historical, endingBefore: date, days: 3)

        mlMetrics = addRollingAverages(to: mlMetrics, last7Days: last7Days)
        mlMetrics = addLongBaselines(to: mlMetrics, last28Days: last28Days)
        mlMetrics = addTrends(to: mlMetrics, last3Days: last3Days)
        mlMetrics = addDeviations(to: mlMetrics, last7Days: last7Days)
        mlMetrics = addStrainFeatures(to: mlMetrics, historical: historical, last28Days: last28Days, last7Days: last7Days, last3Days: last3Days)
        mlMetrics = addCircadianFeatures(to: mlMetrics, last7Days: last7Days)
        mlMetrics = addDerivedBalanceFeatures(to: mlMetrics, last7Days: last7Days)

        return mlMetrics
    }

    /// Days within `days` before `date` (exclusive of `date` itself).
    private func window(_ historical: [SimpleDailyMetrics], endingBefore date: Date, days: Int) -> [SimpleDailyMetrics] {
        let calendar = Calendar.current
        guard let windowStart = calendar.date(byAdding: .day, value: -days, to: date) else { return [] }
        return historical.filter {
            let d = $0.date.startOfDay
            return d >= windowStart && d < date
        }
    }

    // MARK: - Rolling Averages

    private func addRollingAverages(to metrics: MLDailyMetrics, last7Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        updated.avgRecoveryLast7Days = mean(last7Days.compactMap { $0.recovery })
        updated.avgHRVLast7Days = mean(last7Days.compactMap { $0.hrvAverage })
        updated.avgRHRLast7Days = mean(last7Days.compactMap { $0.restingHeartRate })
        updated.avgSleepEfficiencyLast7Days = mean(last7Days.compactMap { $0.sleepEfficiency })
        updated.avgSleepLast7Days = mean(last7Days.compactMap { $0.sleepDuration })
        updated.avgStressLast7Days = mean(last7Days.compactMap { $0.averageStress })

        return updated
    }

    // MARK: - Long Baselines

    private func addLongBaselines(to metrics: MLDailyMetrics, last28Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        updated.avgHRVLast28Days = mean(last28Days.compactMap { $0.hrvAverage })
        updated.avgRHRLast28Days = mean(last28Days.compactMap { $0.restingHeartRate })

        if let hrv = metrics.hrvAverage, let baseline = updated.avgHRVLast28Days, baseline > 0 {
            updated.hrvBaselineDeviation = ((hrv - baseline) / baseline) * 100
        }
        if let rhr = metrics.restingHeartRate, let baseline = updated.avgRHRLast28Days {
            updated.rhrBaselineDeviation = rhr - baseline
        }

        return updated
    }

    // MARK: - Trends

    private func addTrends(to metrics: MLDailyMetrics, last3Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        guard last3Days.count >= 2 else { return updated }

        // Slopes use the actual day offset as x so gaps in the data
        // don't get treated as adjacent days.
        updated.recoveryTrend3Day = slope(of: last3Days, relativeTo: metrics.date) { $0.recovery }
        updated.sleepTrend3Day = slope(of: last3Days, relativeTo: metrics.date) { $0.sleepDuration }
        updated.hrvTrend3Day = slope(of: last3Days, relativeTo: metrics.date) { $0.hrvAverage }

        return updated
    }

    // MARK: - Deviations

    private func addDeviations(to metrics: MLDailyMetrics, last7Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        // HRV deviation (percentage)
        if let currentHRV = metrics.hrvAverage,
           let avg = mean(last7Days.compactMap { $0.hrvAverage }), avg > 0 {
            updated.hrvDeviation = ((currentHRV - avg) / avg) * 100
        }

        // RHR deviation (absolute bpm)
        if let currentRHR = metrics.restingHeartRate,
           let avg = mean(last7Days.compactMap { $0.restingHeartRate }) {
            updated.rhrDeviation = currentRHR - avg
        }

        return updated
    }

    // MARK: - Strain Features

    private func addStrainFeatures(
        to metrics: MLDailyMetrics,
        historical: [SimpleDailyMetrics],
        last28Days: [SimpleDailyMetrics],
        last7Days: [SimpleDailyMetrics],
        last3Days: [SimpleDailyMetrics]
    ) -> MLDailyMetrics {
        var updated = metrics
        let calendar = Calendar.current

        // Consecutive training days ending today. Stops at the first rest day
        // or the first missing day — a gap is unknown, not a training day.
        var daysSinceRest = 0
        if metrics.todayStrain >= restDayStrainThreshold {
            daysSinceRest = 1
            var expected = calendar.date(byAdding: .day, value: -1, to: metrics.date)!
            for dayMetrics in historical.reversed() {
                guard dayMetrics.date.startOfDay == expected,
                      dayMetrics.strain >= restDayStrainThreshold else { break }
                daysSinceRest += 1
                expected = calendar.date(byAdding: .day, value: -1, to: expected)!
            }
        }
        updated.daysSinceRestDay = daysSinceRest

        let strainValues = last7Days.map { $0.strain }
        updated.avgStrainLast7Days = mean(strainValues)
        updated.avgStrainLast3Days = mean(last3Days.map { $0.strain })
        updated.cumulativeStrainLast7Days = strainValues.reduce(0, +)
        updated.avgStrainLast28Days = mean(last28Days.map { $0.strain })

        // Acute:chronic load as of tomorrow morning — both windows include today,
        // matching the baselines tomorrow's recovery score will be computed with.
        let acute = mean(last7Days.suffix(6).map { $0.strain } + [metrics.todayStrain])
        let chronic = mean(last28Days.suffix(27).map { $0.strain } + [metrics.todayStrain])
        if let acute, let chronic, chronic > 0.5, last28Days.count >= 7 {
            updated.acuteChronicStrainRatio = acute / chronic
        }

        updated.isRestDay = metrics.todayStrain < restDayStrainThreshold

        return updated
    }

    // MARK: - Circadian Features

    private func addCircadianFeatures(to metrics: MLDailyMetrics, last7Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        // Deviation from average bedtime, in hours (higher = less consistent)
        let bedtimes = last7Days.compactMap { $0.sleepStart }.map(bedtimeSeconds)
        if let avgBedtime = mean(bedtimes), let currentBedtime = metrics.bedtime {
            updated.bedtimeConsistency = abs(bedtimeSeconds(currentBedtime) - avgBedtime) / 3600
        }

        // Deviation from average wake time, in hours (higher = less consistent)
        let wakeTimes = last7Days.compactMap { $0.sleepEnd }.map(secondsIntoDay)
        if let avgWakeTime = mean(wakeTimes), let currentWakeTime = metrics.wakeTime {
            updated.wakeTimeConsistency = circularDistance(secondsIntoDay(currentWakeTime), avgWakeTime) / 3600
        }

        return updated
    }

    // MARK: - Nutrition Features

    private func addNutritionFeatures(to metrics: MLDailyMetrics, date: Date) async -> MLDailyMetrics {
        var updated = metrics

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!

        do {
            async let caloriesTask = nutritionQuery.fetchCaloriesConsumed(from: startOfDay, to: endOfDay)
            async let proteinTask = nutritionQuery.fetchProtein(from: startOfDay, to: endOfDay)
            async let carbsTask = nutritionQuery.fetchCarbohydrates(from: startOfDay, to: endOfDay)
            async let fatTask = nutritionQuery.fetchFat(from: startOfDay, to: endOfDay)
            async let waterTask = nutritionQuery.fetchWaterIntake(from: startOfDay, to: endOfDay)
            async let caffeineTask = nutritionQuery.fetchCaffeine(from: startOfDay, to: endOfDay)
            async let lastCaffeineTask = nutritionQuery.fetchLastCaffeineTime(for: date)

            let (calories, protein, carbs, fat, water, caffeine, lastCaffeine) = try await (
                caloriesTask, proteinTask, carbsTask, fatTask, waterTask, caffeineTask, lastCaffeineTask
            )

            updated.caloriesConsumed = calories
            updated.protein = protein
            updated.carbohydrates = carbs
            updated.fat = fat
            updated.waterIntake = water
            updated.caffeine = caffeine

            // Positive = ate more than burned (surplus), negative = deficit
            if let consumed = calories, let burned = metrics.activeCalories {
                updated.calorieDeficit = consumed - burned
            }

            // Measure relative to the end of the metric's own day so historical
            // days don't get "hours since now" garbage values.
            if let lastCaffeineTime = lastCaffeine {
                let reference = min(endOfDay, Date())
                updated.hoursSinceLastCaffeine = reference.timeIntervalSince(lastCaffeineTime) / 3600
            }

        } catch {
            print("⚠️ Nutrition features failed for \(date.formatted(.dateTime.month().day())): \(error)")
            // Continue with nutrition fields empty
        }

        return updated
    }

    // MARK: - Derived Balance Features

    private func addDerivedBalanceFeatures(to metrics: MLDailyMetrics, last7Days: [SimpleDailyMetrics]) -> MLDailyMetrics {
        var updated = metrics

        // Z-score normalized sleep duration
        if let sleepDuration = metrics.sleepDuration {
            let history = last7Days.compactMap { $0.sleepDuration }
            updated.sleepDurationZScore = calculateZScore(current: sleepDuration, history: history)
        }

        // Z-score normalized HRV
        if let hrv = metrics.hrvAverage {
            let history = last7Days.compactMap { $0.hrvAverage }
            updated.hrvZScore = calculateZScore(current: hrv, history: history)
        }

        // Z-score normalized resting heart rate (lower is better)
        if let rhr = metrics.restingHeartRate {
            let history = last7Days.compactMap { $0.restingHeartRate }
            if let zScore = calculateZScore(current: rhr, history: history) {
                // Invert so higher score still means better recovery readiness
                updated.rhrZScore = -zScore
            }
        }

        // Recovery compared to rolling baseline
        if let todayRecovery = metrics.todayRecovery, let baseline = metrics.avgRecoveryLast7Days {
            updated.recoveryBaselineDelta = todayRecovery - baseline
        }

        // Strain vs baseline
        if let baseline = metrics.avgStrainLast7Days {
            updated.strainBalance = metrics.todayStrain - baseline
        }

        // Sleep vs strain relationship
        if let sleep = metrics.sleepDuration {
            let denominator = max(metrics.todayStrain, 1.0)
            updated.sleepToStrainRatio = sleep / denominator
        }

        if let hrv = metrics.hrvAverage {
            let denominator = max(metrics.todayStrain, 1.0)
            updated.hrvToStrainRatio = hrv / denominator
        }

        // Composite stress load score. Intentionally independent of how many
        // readings the sensor happened to take that day.
        if let averageStress = metrics.averageStress {
            let highStressHours = metrics.timeInHighStress ?? 0
            let maxStress = metrics.maxStress ?? averageStress
            updated.stressLoad = averageStress * (1 + highStressHours) + maxStress * 0.25
        }

        return updated
    }


    // MARK: - Helper Methods

    private func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Least-squares slope of `value` over the days in `window`, with x measured in
    /// days relative to `date` so missing days keep their true spacing.
    private func slope(
        of window: [SimpleDailyMetrics],
        relativeTo date: Date,
        value: (SimpleDailyMetrics) -> Double?
    ) -> Double? {
        let calendar = Calendar.current
        let points: [(x: Double, y: Double)] = window.compactMap { day in
            guard let y = value(day) else { return nil }
            let offset = calendar.dateComponents([.day], from: day.date.startOfDay, to: date).day ?? 0
            return (x: Double(-offset), y: y)
        }

        guard points.count >= 2 else { return nil }

        let n = Double(points.count)
        let sumX = points.reduce(0) { $0 + $1.x }
        let sumY = points.reduce(0) { $0 + $1.y }
        let sumXY = points.reduce(0) { $0 + $1.x * $1.y }
        let sumXX = points.reduce(0) { $0 + $1.x * $1.x }

        let denominator = n * sumXX - sumX * sumX
        guard denominator != 0 else { return nil }

        return (n * sumXY - sumX * sumY) / denominator
    }

    /// Seconds since local midnight, ignoring the calendar date.
    private func secondsIntoDay(_ time: Date) -> Double {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: time)
        let hours: Int = components.hour ?? 0
        let minutes: Int = components.minute ?? 0
        let seconds: Int = components.second ?? 0
        return Double(hours * 3600 + minutes * 60 + seconds)
    }

    /// Bedtime as seconds on a noon-to-noon clock, so times that straddle midnight
    /// (11:30 PM and 12:30 AM) sit next to each other and average to midnight.
    private func bedtimeSeconds(_ time: Date) -> Double {
        let seconds = secondsIntoDay(time)
        return seconds < 12 * 3600 ? seconds + 86400 : seconds
    }

    /// Shortest distance between two times of day, in seconds (wraps at midnight).
    private func circularDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 86400)
        return min(d, 86400 - d)
    }

    /// Z-score against recent history, clamped to ±3. Needs at least 4 points, and the
    /// standard deviation is floored at 2% of the mean so a flat week can't turn a tiny
    /// change into an extreme score.
    private func calculateZScore(current: Double, history: [Double]) -> Double? {
        guard history.count >= 4 else { return nil }

        let mean = history.reduce(0, +) / Double(history.count)
        let variance = history.reduce(0) { partial, value in
            let delta = value - mean
            return partial + (delta * delta)
        } / Double(history.count - 1)

        let standardDeviation = max(sqrt(variance), abs(mean) * 0.02, 1e-6)
        let z = (current - mean) / standardDeviation
        return min(max(z, -3), 3)
    }
}

// MARK: - Errors

enum MLFeatureError: LocalizedError {
    case missingBaseMetrics
    case insufficientHistoricalData

    var errorDescription: String? {
        switch self {
        case .missingBaseMetrics:
            return "Today's metrics haven't synced yet. Try again after the next sync."
        case .insufficientHistoricalData:
            return "Not enough historical data to calculate features"
        }
    }
}
