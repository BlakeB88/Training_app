//
//  RecoveryCalculator.swift
//  StrainFitnessTracker
//
//  Recovery score from overnight HRV, resting HR, sleep, training load and
//  respiratory rate, each scored against the user's own baselines.
//

import Foundation

// MARK: - Inputs

/// Everything measured for the day being scored.
struct RecoveryInputs {
    /// Overnight HRV (SDNN, ms) — geometric mean of readings taken during last night's sleep.
    var hrv: Double?
    /// HRV of the two nights before last night, most recent first. Used to smooth the
    /// HRV signal: Apple Watch takes only a few readings per night, so one night is noisy.
    var previousNightsHRV: [Double] = []
    var restingHeartRate: Double?
    /// Last night's sleep in hours. `nil` means no sleep was recorded, not zero sleep.
    var sleepDuration: Double?
    /// The nights before last night, most recent first.
    var previousNightsSleep: [Double] = []
    var sleepEfficiency: Double?
    var sleepConsistency: Double?
    /// Overnight respiratory rate (breaths/min).
    var respiratoryRate: Double?
    /// Strain of the day before the scored day.
    var yesterdayStrain: Double?

    init(
        hrv: Double? = nil,
        previousNightsHRV: [Double] = [],
        restingHeartRate: Double? = nil,
        sleepDuration: Double? = nil,
        previousNightsSleep: [Double] = [],
        sleepEfficiency: Double? = nil,
        sleepConsistency: Double? = nil,
        respiratoryRate: Double? = nil,
        yesterdayStrain: Double? = nil
    ) {
        self.hrv = hrv
        self.previousNightsHRV = previousNightsHRV
        self.restingHeartRate = restingHeartRate
        self.sleepDuration = sleepDuration
        self.previousNightsSleep = previousNightsSleep
        self.sleepEfficiency = sleepEfficiency
        self.sleepConsistency = sleepConsistency
        self.respiratoryRate = respiratoryRate
        self.yesterdayStrain = yesterdayStrain
    }

    /// Inputs from a stored day. Previous nights and yesterday's strain come from history.
    init(metrics: SimpleDailyMetrics, history: [SimpleDailyMetrics]) {
        let calendar = Calendar.current
        let day = metrics.date.startOfDay
        let prior = history.filter { $0.date.startOfDay < day }.sorted { $0.date > $1.date }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: day)!

        // Only the two immediately preceding nights smooth HRV — older nights would lag
        // behind real changes.
        let recentHRV = prior
            .filter { $0.date.startOfDay >= twoDaysAgo }
            .compactMap { $0.hrvAverage }

        self.init(
            hrv: metrics.hrvAverage,
            previousNightsHRV: recentHRV,
            restingHeartRate: metrics.restingHeartRate,
            sleepDuration: metrics.sleepDuration,
            previousNightsSleep: Array(prior.compactMap { $0.sleepDuration }.prefix(3)),
            sleepEfficiency: metrics.sleepEfficiency,
            sleepConsistency: metrics.sleepConsistency,
            respiratoryRate: metrics.respiratoryRate,
            yesterdayStrain: prior.first { $0.date.startOfDay == yesterday }?.strain
        )
    }
}

// MARK: - Baselines

/// Personal baselines built only from days *before* the scored day, so a day never
/// counts towards its own baseline and past days are scored against their own history.
struct RecoveryBaselines {
    static let windowDays = 28

    /// HRV is log-normally distributed, so its baseline lives in ln(ms).
    var lnHRVMean: Double?
    var lnHRVStandardDeviation: Double?
    var rhrMean: Double?
    var rhrStandardDeviation: Double?
    var respiratoryRateMean: Double?
    /// Mean strain over the 7 / 28 days before the scored day.
    var acuteStrain: Double?
    var chronicStrain: Double?
    var daysOfData: Int = 0

    var hrvMean: Double? { lnHRVMean.map(exp) }

    // Minimum spreads, so a very steady month can't turn tiny changes into big z-scores.
    private static let minimumLnHRVStandardDeviation = 0.05
    private static let minimumRHRStandardDeviation = 1.5
    // Used until there are enough days to estimate a personal spread.
    private static let defaultLnHRVStandardDeviation = 0.15
    private static let defaultRHRStandardDeviation = 3.0

    // Physiologically plausible nightly SDNN range; outside it is a sensor error.
    private static let plausibleHRV: ClosedRange<Double> = 10...250

    static func from(history: [SimpleDailyMetrics], before date: Date) -> RecoveryBaselines {
        let calendar = Calendar.current
        let day = date.startOfDay
        let windowStart = calendar.date(byAdding: .day, value: -windowDays, to: day)!
        let acuteStart = calendar.date(byAdding: .day, value: -7, to: day)!

        let window = history.filter {
            let d = $0.date.startOfDay
            return d >= windowStart && d < day
        }

        var baselines = RecoveryBaselines()
        baselines.daysOfData = window.filter { $0.hrvAverage != nil && $0.restingHeartRate != nil }.count

        // HRV in log space, dropping only implausible or truly extreme nights
        let logs = robustFilter(
            window.compactMap { $0.hrvAverage }.filter { plausibleHRV.contains($0) }.map { log($0) }
        )
        if logs.count >= 3 {
            baselines.lnHRVMean = mean(logs)
            baselines.lnHRVStandardDeviation = logs.count >= AppConstants.Baseline.minimumDaysForBaseline
                ? max(sampleStandardDeviation(logs), minimumLnHRVStandardDeviation)
                : defaultLnHRVStandardDeviation
        }

        // Resting HR
        let rhr = robustFilter(window.compactMap { $0.restingHeartRate }.filter { $0 >= 35 && $0 <= 120 })
        if rhr.count >= 3 {
            baselines.rhrMean = mean(rhr)
            baselines.rhrStandardDeviation = rhr.count >= AppConstants.Baseline.minimumDaysForBaseline
                ? max(sampleStandardDeviation(rhr), minimumRHRStandardDeviation)
                : defaultRHRStandardDeviation
        }

        // Respiratory rate — personal, never a population default
        let respiratory = window.compactMap { $0.respiratoryRate }.filter { $0 >= 6 && $0 <= 30 }
        if respiratory.count >= 5 {
            baselines.respiratoryRateMean = mean(respiratory)
        }

        // Training load
        let acute = window.filter { $0.date.startOfDay >= acuteStart }.map { $0.strain }
        if acute.count >= 3, window.count >= 7 {
            baselines.acuteStrain = mean(acute)
            baselines.chronicStrain = mean(window.map { $0.strain })
        }

        return baselines
    }

    /// Display-friendly baselines (ms / bpm) for the rest of the app.
    func asBaselineMetrics(for date: Date) -> BaselineMetrics {
        let hrvStandardDeviation: Double? = {
            guard let lnHRVMean, let lnHRVStandardDeviation else { return nil }
            // Approximate ms spread around the geometric mean
            return exp(lnHRVMean) * lnHRVStandardDeviation
        }()
        return BaselineMetrics(
            hrvBaseline: hrvMean,
            hrvStandardDeviation: hrvStandardDeviation,
            rhrBaseline: rhrMean,
            rhrStandardDeviation: rhrStandardDeviation,
            acuteStrain: acuteStrain,
            chronicStrain: chronicStrain,
            respiratoryRateBaseline: respiratoryRateMean,
            calculatedDate: date,
            daysOfData: daysOfData
        )
    }

    /// Drops values more than 3.5 robust standard deviations from the median
    /// (Iglewicz–Hoaglin). Unlike trimming at 3 SD on a skewed scale, this keeps
    /// genuinely good or bad nights and only removes glitches.
    private static func robustFilter(_ values: [Double]) -> [Double] {
        guard values.count >= 5 else { return values }
        let center = median(values)
        let mad = median(values.map { abs($0 - center) })
        guard mad > 0 else { return values }
        return values.filter { 0.6745 * abs($0 - center) / mad <= 3.5 }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func sampleStandardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        return sqrt(values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count - 1))
    }
}

// MARK: - Result

struct RecoveryResult {
    let score: Double
    let components: RecoveryComponents
    let baselines: RecoveryBaselines
    /// True when at least one of HRV, resting HR or sleep was measured.
    let hasCoreSignals: Bool
}

// MARK: - Calculator

struct RecoveryCalculator {

    // Component weights. Training load is kept small: hard training already shows up
    // in HRV and resting HR, so a large direct strain term would count it twice.
    private static let hrvWeight = 0.35
    private static let rhrWeight = 0.30
    private static let sleepWeight = 0.25
    private static let respiratoryWeight = 0.05
    private static let trainingLoadWeight = 0.05

    // MARK: Calibration
    //
    // Each component is expressed as a deviation from "normal for you" in standard-
    // deviation units (0 = typical, positive = better). The weighted average of those
    // is mapped through the normal CDF:
    //
    //     score = 100 × Φ(composite / compositeSpread + typicalDayOffset)
    //
    // A typical day (composite 0) scores 60, so days spread across the zones instead
    // of nearly every normal day landing in green.

    /// Φ⁻¹(0.60): puts a typical day at 60.
    private static let typicalDayOffset = 0.2533
    /// Scales the composite so the score's day-to-day spread is roughly ±18 points.
    private static let compositeSpread = 1.0

    /// Smoothing weights for last night's HRV and the two nights before (log space).
    private static let hrvSmoothingWeights = [0.6, 0.25, 0.15]

    /// Score the day described by `metrics`, using `history` (any range that includes
    /// the 28 days before it) for baselines. This is the single scoring path — sync,
    /// history rescoring and manual recalculation all go through it.
    static func evaluate(metrics: SimpleDailyMetrics, history: [SimpleDailyMetrics]) -> RecoveryResult {
        let baselines = RecoveryBaselines.from(history: history, before: metrics.date)
        let inputs = RecoveryInputs(metrics: metrics, history: history)
        return calculate(inputs: inputs, baselines: baselines, date: metrics.date)
    }

    static func calculate(inputs: RecoveryInputs, baselines: RecoveryBaselines, date: Date) -> RecoveryResult {
        // 1. HRV — smoothed over recent nights, z-score in log space
        var hrvZ: Double?
        var smoothedHRV: Double?
        if let hrv = inputs.hrv, hrv > 0,
           let mean = baselines.lnHRVMean, let sd = baselines.lnHRVStandardDeviation {
            let nights = [hrv] + inputs.previousNightsHRV.filter { $0 > 0 }.prefix(2)
            let weights = hrvSmoothingWeights.prefix(nights.count)
            let smoothedLn = zip(nights, weights).reduce(0) { $0 + log($1.0) * $1.1 } / weights.reduce(0, +)
            smoothedHRV = exp(smoothedLn)
            hrvZ = ((smoothedLn - mean) / sd).clamped(to: -3...3)
        }

        // 2. Resting HR — lower than usual is better
        var rhrZ: Double?
        if let rhr = inputs.restingHeartRate,
           let mean = baselines.rhrMean, let sd = baselines.rhrStandardDeviation {
            rhrZ = (-(rhr - mean) / sd).clamped(to: -3...3)
        }

        // 3. Sleep — nil when no sleep was recorded
        var sleepZ: Double?
        if let duration = inputs.sleepDuration, duration > 0 {
            sleepZ = sleepDeviation(
                lastNight: duration,
                previousNights: inputs.previousNightsSleep,
                efficiency: inputs.sleepEfficiency,
                consistency: inputs.sleepConsistency
            )
        }

        // 4. Training load
        var loadZ: Double?
        if let strain = inputs.yesterdayStrain {
            var z = interpolate(strain, Curves.yesterdayStrain)
            if let acute = baselines.acuteStrain, let chronic = baselines.chronicStrain, chronic > 0.5 {
                z = z * 0.6 + interpolate(acute / chronic, Curves.acuteChronicRatio) * 0.4
            }
            loadZ = z
        }

        // 5. Respiratory rate — deviation from the personal baseline in either direction
        var respiratoryZ: Double?
        if let rate = inputs.respiratoryRate, let baseline = baselines.respiratoryRateMean {
            respiratoryZ = interpolate(abs(rate - baseline), Curves.respiratoryDeviation)
        }

        // A missing core signal counts as a typical day (0); optional ones are left out
        var parts: [(z: Double, weight: Double)] = [
            (hrvZ ?? 0, hrvWeight),
            (rhrZ ?? 0, rhrWeight),
            (sleepZ ?? 0, sleepWeight)
        ]
        if let loadZ { parts.append((loadZ, trainingLoadWeight)) }
        if let respiratoryZ { parts.append((respiratoryZ, respiratoryWeight)) }

        let composite = parts.reduce(0) { $0 + $1.z * $1.weight } / parts.reduce(0) { $0 + $1.weight }
        let hasCoreSignals = hrvZ != nil || rhrZ != nil || sleepZ != nil
        let score = hasCoreSignals ? toScore(composite / compositeSpread) : 50

        let recoveryComponents = RecoveryComponents(
            hrvScore: hrvZ.map(toScore),
            restingHRScore: rhrZ.map(toScore),
            sleepScore: sleepZ.map(toScore),
            respiratoryRateScore: respiratoryZ.map(toScore),
            trainingLoadScore: loadZ.map(toScore),
            recoveryScore: score,
            hrvValue: inputs.hrv,
            hrvSmoothed: smoothedHRV,
            restingHRValue: inputs.restingHeartRate,
            sleepDuration: inputs.sleepDuration,
            respiratoryRateValue: inputs.respiratoryRate,
            hrvBaseline: baselines.hrvMean,
            rhrBaseline: baselines.rhrMean,
            date: date.startOfDay
        )

        return RecoveryResult(score: score, components: recoveryComponents, baselines: baselines, hasCoreSignals: hasCoreSignals)
    }

    /// Deviation (SD units) → 0-100 on the same scale as the recovery score, so a
    /// component at its typical value shows 60.
    private static func toScore(_ deviation: Double) -> Double {
        100 * normalCDF(deviation + typicalDayOffset)
    }

    private static func normalCDF(_ x: Double) -> Double {
        0.5 * erfc(-x / 2.0.squareRoot())
    }

    // MARK: - Sleep

    /// Sleep isn't personal-baseline scored: 7.5 h at ~88% efficiency with a regular
    /// schedule counts as typical (0); shorter, broken or irregular sleep goes negative.
    private static func sleepDeviation(
        lastNight: Double,
        previousNights: [Double],
        efficiency: Double?,
        consistency: Double?
    ) -> Double {
        var parts: [(z: Double, weight: Double)] = []

        // Duration, smoothed with the nights before (60% last night, 40% recent average)
        let smoothed = previousNights.isEmpty
            ? lastNight
            : lastNight * 0.6 + (previousNights.reduce(0, +) / Double(previousNights.count)) * 0.4
        parts.append((interpolate(smoothed, Curves.sleepHours), 0.50))

        if let efficiency, efficiency > 0 {
            parts.append((interpolate(efficiency, Curves.sleepEfficiency), 0.30))
        }
        if let consistency, consistency > 0 {
            parts.append((((consistency - 80) / 15).clamped(to: -2...1), 0.20))
        }

        return parts.reduce(0) { $0 + $1.z * $1.weight } / parts.reduce(0) { $0 + $1.weight }
    }

    // MARK: - Deviation Curves (SD-like units, 0 = typical)

    private enum Curves {
        static let sleepHours: [(Double, Double)] = [
            (4.0, -2.5), (5.0, -1.75), (6.0, -1.0), (6.5, -0.6), (7.0, -0.2), (7.5, 0), (8.0, 0.35), (8.5, 0.6), (9.5, 0.75)
        ]
        static let sleepEfficiency: [(Double, Double)] = [
            (70, -2.0), (75, -1.25), (80, -0.6), (85, -0.1), (88, 0.15), (92, 0.5), (95, 0.7)
        ]
        static let yesterdayStrain: [(Double, Double)] = [
            (4, 0.3), (8, 0.15), (11, 0), (14, -0.35), (17, -0.8), (20, -1.4)
        ]
        static let acuteChronicRatio: [(Double, Double)] = [
            (0.6, -0.1), (0.8, 0.1), (1.0, 0.1), (1.2, 0), (1.4, -0.5), (1.6, -1.0), (2.0, -2.0)
        ]
        static let respiratoryDeviation: [(Double, Double)] = [
            (0.5, 0), (1.0, -0.4), (1.5, -0.9), (2.0, -1.4), (3.0, -2.5)
        ]
    }

    /// Linear interpolation over ascending `points`, clamped to the end values.
    private static func interpolate(_ x: Double, _ points: [(Double, Double)]) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for (lower, upper) in zip(points, points.dropFirst()) where x <= upper.0 {
            let t = (x - lower.0) / (upper.0 - lower.0)
            return lower.1 + t * (upper.1 - lower.1)
        }
        return last.1
    }

    // MARK: - Recommendations

    static func recoveryRecommendation(for level: RecoveryLevel) -> String {
        switch level {
        case .excellent:
            return "You're well recovered! Great day for a hard workout."
        case .good:
            return "Good recovery. You can train normally today."
        case .fair:
            return "Moderate recovery. Consider a lighter workout or active recovery."
        case .poor:
            return "Low recovery. Rest or very light activity recommended."
        }
    }

    /// Enhanced recommendation with personalized context
    static func detailedRecoveryRecommendation(
        score: Double,
        hrvZScore: Double?,
        rhrZScore: Double?,
        sleepHours: Double,
        recentStrain: Double?
    ) -> String {
        let level = RecoveryLevel.from(score: score)
        var recommendation = recoveryRecommendation(for: level)

        // Add specific guidance based on limiting factors
        var limitingFactors: [String] = []

        if let hrvZ = hrvZScore, hrvZ < -1.0 {
            limitingFactors.append("HRV is significantly below your baseline")
        }
        if let rhrZ = rhrZScore, rhrZ > 1.0 {
            limitingFactors.append("Resting heart rate is elevated")
        }
        if sleepHours < 6.5 {
            limitingFactors.append("Sleep duration was insufficient")
        }
        if let strain = recentStrain, strain > 14 {
            limitingFactors.append("Yesterday's training was intense")
        }

        if !limitingFactors.isEmpty {
            recommendation += "\n\nKey factors: " + limitingFactors.joined(separator: ", ") + "."
        }

        return recommendation
    }
}
