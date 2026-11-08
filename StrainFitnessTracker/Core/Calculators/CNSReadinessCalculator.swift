//
//  CNSReadinessCalculator.swift
//  StrainFitnessTracker
//
//  CNS (nervous system) readiness: how ready you are for maximal, fast or heavy work.
//
//  It differs from recovery by leaning on signals of autonomic and neuromuscular
//  fatigue rather than general recovery:
//  - parasympathetic HRV (beat-to-beat RMSSD when available, else Apple's SDNN)
//  - HRV *stability*: a rising 7-day coefficient of variation is an early sign of
//    overreaching (Plews et al.)
//  - high-intensity training load over the last 3 days, rather than total strain
//  - deep sleep relative to your own norm
//  - sleeping wrist temperature (illness or systemic stress)
//  - an optional watch check: tap speed and heart rate rise on standing
//
//  Each signal is a deviation from "normal for you" in SD units (0 = typical); the
//  weighted average is mapped to 0-100 the same way recovery is, so a typical day ≈ 60.
//

import Foundation
import HealthKit

struct CNSResult {
    let score: Double
    let components: CNSComponents
    /// False when neither HRV nor resting HR was available — no score is shown.
    let hasCoreSignals: Bool

    var level: CNSLevel { CNSLevel.from(score: score) }
}

struct CNSReadinessCalculator {

    // MARK: Weights

    private static let hrvWeight = 0.30
    private static let stabilityWeight = 0.15
    private static let restingHRWeight = 0.10
    private static let sleepWeight = 0.15
    private static let neuralLoadWeight = 0.15
    private static let temperatureWeight = 0.05
    private static let watchCheckWeight = 0.10

    /// Φ⁻¹(0.60): a typical day scores 60, matching the recovery calibration.
    private static let typicalDayOffset = 0.2533

    private static let windowDays = 28
    private static let minimumBaselineDays = 7
    private static let minimumWatchChecks = 5

    // MARK: - Entry point

    /// Score `metrics`' day. `history` should cover at least the 35 days before it;
    /// `records` holds CNS records for the same range (including the scored day);
    /// `watchChecks` are earlier watch checks used as their baseline.
    static func evaluate(
        metrics: SimpleDailyMetrics,
        history: [SimpleDailyMetrics],
        records: [Date: CNSDayRecord],
        watchChecks: [CNSWatchCheck],
        maxHeartRate: Double
    ) -> CNSResult {
        let calendar = Calendar.current
        let day = metrics.date.startOfDay
        let windowStart = calendar.date(byAdding: .day, value: -windowDays, to: day)!
        let prior = history
            .filter { $0.date.startOfDay < day && $0.date.startOfDay >= windowStart }
            .sorted { $0.date < $1.date }
        let today = records[day]

        var components = CNSComponents()
        var parts: [(z: Double, weight: Double)] = []

        // 1. HRV and its stability
        let hrv = hrvSeries(day: day, metrics: metrics, history: history, records: records)
        components.usedRMSSD = hrv.usedRMSSD
        if let hrvZ = hrvDeviation(hrv.values, day: day) {
            components.hrvScore = toScore(hrvZ)
            parts.append((hrvZ, hrvWeight))
        }
        if let stability = stabilityDeviation(hrv.values, day: day) {
            components.hrvCV = stability.cv
            components.hrvStabilityScore = toScore(stability.z)
            parts.append((stability.z, stabilityWeight))
        }

        // 2. Resting HR — lower than usual is better
        let baselines = RecoveryBaselines.from(history: history, before: day)
        var hasRestingHR = false
        if let rhr = metrics.restingHeartRate, let mean = baselines.rhrMean, let sd = baselines.rhrStandardDeviation {
            let z = (-(rhr - mean) / sd).clamped(to: -3...3)
            components.restingHRScore = toScore(z)
            parts.append((z, restingHRWeight))
            hasRestingHR = true
        }

        // 3. Sleep — duration plus deep sleep against your own norm
        if let sleepZ = sleepDeviation(metrics: metrics, today: today, prior: prior, records: records) {
            components.sleepScore = toScore(sleepZ)
            parts.append((sleepZ, sleepWeight))
        }

        // 4. High-intensity load over the 3 days before
        let load = neuralLoad(before: day, history: history, maxHeartRate: maxHeartRate)
        components.neuralLoad = load
        let loadZ = neuralLoadDeviation(load, day: day, history: history, maxHeartRate: maxHeartRate)
        components.neuralLoadScore = toScore(loadZ)
        parts.append((loadZ, neuralLoadWeight))

        // 5. Wrist temperature — only a rise above your norm counts against you
        if let temperatureZ = temperatureDeviation(today: today, day: day, records: records) {
            components.temperatureScore = toScore(temperatureZ)
            parts.append((temperatureZ, temperatureWeight))
        }

        // 6. Optional watch check
        if let check = today?.watchCheck, let checkZ = watchCheckDeviation(check, baseline: watchChecks) {
            components.watchCheckScore = toScore(checkZ)
            parts.append((checkZ, watchCheckWeight))
        }

        components.lateCaffeine = today?.lateCaffeine

        let hasCoreSignals = components.hrvScore != nil || hasRestingHR
        let totalWeight = parts.reduce(0) { $0 + $1.weight }
        let composite = totalWeight > 0 ? parts.reduce(0) { $0 + $1.z * $1.weight } / totalWeight : 0
        let score = hasCoreSignals ? toScore(composite) : 50

        return CNSResult(score: score, components: components, hasCoreSignals: hasCoreSignals)
    }

    // MARK: - HRV

    /// Daily ln HRV values (oldest first) for the 35 days up to and including `day`.
    /// Uses RMSSD when at least `minimumBaselineDays` prior nights have it, so the
    /// baseline and today are always the same measure.
    static func hrvSeries(
        day: Date,
        metrics: SimpleDailyMetrics,
        history: [SimpleDailyMetrics],
        records: [Date: CNSDayRecord]
    ) -> (values: [(date: Date, ln: Double)], usedRMSSD: Bool) {
        let start = Calendar.current.date(byAdding: .day, value: -(windowDays + 7), to: day)!
        let rmssd = records.values
            .filter { $0.date >= start && $0.date <= day }
            .compactMap { record in record.rmssd.map { (date: record.date, ln: log($0)) } }
            .sorted { $0.date < $1.date }

        let hasTodayRMSSD = rmssd.last?.date == day
        if hasTodayRMSSD && rmssd.count - 1 >= minimumBaselineDays {
            return (rmssd, true)
        }

        var days = history.filter { $0.date.startOfDay >= start && $0.date.startOfDay < day }
        days.append(metrics)
        let sdnn = days
            .compactMap { m in m.hrvAverage.flatMap { $0 > 0 ? (date: m.date.startOfDay, ln: log($0)) : nil } }
            .sorted { $0.date < $1.date }
        return (sdnn, false)
    }

    /// Today's ln HRV (blended 60/40 with the 7-day rolling mean) against the 28 days before.
    private static func hrvDeviation(_ values: [(date: Date, ln: Double)], day: Date) -> Double? {
        guard let today = values.last, today.date == day else { return nil }
        let windowStart = Calendar.current.date(byAdding: .day, value: -windowDays, to: day)!
        let baseline = values.filter { $0.date >= windowStart && $0.date < day }.map(\.ln)
        guard baseline.count >= 3 else { return nil }

        let mean = Stats.mean(baseline)
        let sd = baseline.count >= minimumBaselineDays ? max(Stats.sampleSD(baseline), 0.05) : 0.15
        let weekStart = Calendar.current.date(byAdding: .day, value: -6, to: day)!
        let rolling = Stats.mean(values.filter { $0.date >= weekStart }.map(\.ln))
        let blended = today.ln * 0.6 + rolling * 0.4
        return ((blended - mean) / sd).clamped(to: -3...3)
    }

    /// 7-day coefficient of variation of ln HRV, compared with the rolling CVs of the
    /// previous 3 weeks. Higher variability than usual scores worse.
    private static func stabilityDeviation(_ values: [(date: Date, ln: Double)], day: Date) -> (cv: Double, z: Double)? {
        let calendar = Calendar.current
        func cv(endingOn end: Date) -> Double? {
            let start = calendar.date(byAdding: .day, value: -6, to: end)!
            let week = values.filter { $0.date >= start && $0.date <= end }.map(\.ln)
            guard week.count >= 5 else { return nil }
            let mean = Stats.mean(week)
            return mean > 0 ? Stats.sampleSD(week) / mean * 100 : nil
        }

        guard let todayCV = cv(endingOn: day) else { return nil }
        let earlier = (7...windowDays).compactMap { offset in
            cv(endingOn: calendar.date(byAdding: .day, value: -offset, to: day)!)
        }
        guard earlier.count >= 7 else { return nil }
        let z = (-(todayCV - Stats.mean(earlier)) / max(Stats.sampleSD(earlier), 0.5)).clamped(to: -3...2)
        return (todayCV, z)
    }

    // MARK: - Sleep

    private static func sleepDeviation(
        metrics: SimpleDailyMetrics,
        today: CNSDayRecord?,
        prior: [SimpleDailyMetrics],
        records: [Date: CNSDayRecord]
    ) -> Double? {
        guard let duration = metrics.sleepDuration, duration > 0 else { return nil }
        var parts: [(z: Double, weight: Double)] = [(interpolate(duration, sleepHoursCurve), 0.6)]

        let priorDeep = prior.compactMap { records[$0.date.startOfDay]?.deepSleepHours }.filter { $0 > 0 }
        if let deep = today?.deepSleepHours, deep > 0, priorDeep.count >= minimumBaselineDays {
            let z = ((deep - Stats.mean(priorDeep)) / max(Stats.sampleSD(priorDeep), 0.15)).clamped(to: -3...2)
            parts.append((z, 0.4))
        }
        return parts.reduce(0) { $0 + $1.z * $1.weight } / parts.reduce(0) { $0 + $1.weight }
    }

    private static let sleepHoursCurve: [(Double, Double)] = [
        (4.0, -2.5), (5.0, -1.75), (6.0, -1.0), (6.5, -0.6), (7.0, -0.2), (7.5, 0), (8.0, 0.35), (8.5, 0.6), (9.5, 0.75)
    ]

    // MARK: - Neural load

    /// Decayed high-intensity load from workouts on the 3 days before `day`. Today's own
    /// workouts are excluded: the score describes readiness on waking.
    static func neuralLoad(before day: Date, history: [SimpleDailyMetrics], maxHeartRate: Double) -> Double {
        let calendar = Calendar.current
        let decay = [1: 1.0, 2: 0.6, 3: 0.35]
        var load = 0.0
        for (offset, factor) in decay {
            let target = calendar.date(byAdding: .day, value: -offset, to: day.startOfDay)!
            guard let metrics = history.first(where: { $0.date.startOfDay == target }) else { continue }
            load += metrics.workouts.reduce(0) { $0 + workoutLoad($1, maxHeartRate: maxHeartRate) } * factor
        }
        return load
    }

    /// Strain weighted by how neurally demanding the session type is, with extra weight
    /// when heart rate got close to max.
    static func workoutLoad(_ workout: WorkoutSummary, maxHeartRate: Double) -> Double {
        var load = workout.strain * typeMultiplier(workout.workoutType)
        if let peak = workout.maxHeartRate, maxHeartRate > 0, peak >= 0.9 * maxHeartRate {
            load *= 1.2
        }
        return load
    }

    private static func typeMultiplier(_ type: HKWorkoutActivityType) -> Double {
        switch type {
        case .traditionalStrengthTraining, .functionalStrengthTraining, .highIntensityIntervalTraining,
             .crossTraining, .trackAndField, .boxing, .martialArts, .kickboxing, .jumpRope, .climbing:
            return 1.3
        case .running, .swimming, .rowing, .cycling, .soccer, .basketball, .tennis, .americanFootball,
             .hockey, .rugby, .volleyball, .squash, .badminton, .handball, .lacrosse:
            return 1.0
        case .coreTraining, .elliptical, .stairClimbing, .hiking, .paddleSports:
            return 0.7
        case .walking, .yoga, .pilates, .flexibility, .mindAndBody, .cooldown, .preparationAndRecovery:
            return 0.3
        default:
            return 0.8
        }
    }

    /// Load against your own pattern over the last 4 weeks; an absolute curve until
    /// there is enough history.
    private static func neuralLoadDeviation(_ load: Double, day: Date, history: [SimpleDailyMetrics], maxHeartRate: Double) -> Double {
        let calendar = Calendar.current
        let earliest = history.map { $0.date.startOfDay }.min() ?? day
        let pastLoads = (1...windowDays).compactMap { offset -> Double? in
            let past = calendar.date(byAdding: .day, value: -offset, to: day)!
            // Needs the 3 days before `past` to be in history
            guard calendar.date(byAdding: .day, value: -3, to: past)! >= earliest else { return nil }
            return neuralLoad(before: past, history: history, maxHeartRate: maxHeartRate)
        }

        let absolute = interpolate(load, loadCurve)
        guard pastLoads.count >= 14 else { return absolute }
        let relative = (-(load - Stats.mean(pastLoads)) / max(Stats.sampleSD(pastLoads), 3)).clamped(to: -3...1)
        // Blend so someone who always trains hard still sees heavy days count
        return (relative * 0.6 + absolute * 0.4).clamped(to: -3...1)
    }

    private static let loadCurve: [(Double, Double)] = [
        (0, 0.3), (8, 0.1), (15, 0), (22, -0.4), (30, -0.9), (40, -1.5), (55, -2.2)
    ]

    // MARK: - Temperature

    private static func temperatureDeviation(today: CNSDayRecord?, day: Date, records: [Date: CNSDayRecord]) -> Double? {
        guard let temperature = today?.wristTemperature else { return nil }
        let windowStart = Calendar.current.date(byAdding: .day, value: -windowDays, to: day)!
        let baseline = records.values
            .filter { $0.date >= windowStart && $0.date < day }
            .compactMap(\.wristTemperature)
        guard baseline.count >= minimumBaselineDays else { return nil }
        let rise = temperature - Stats.mean(baseline)
        return interpolate(rise, temperatureCurve)
    }

    private static let temperatureCurve: [(Double, Double)] = [
        (0.2, 0), (0.4, -0.4), (0.7, -1.2), (1.0, -2.0), (1.5, -3.0)
    ]

    // MARK: - Watch check

    /// Tap speed (higher is better) and heart rate rise on standing (lower is better),
    /// each against your previous checks. Needs a few checks before it counts.
    static func watchCheckDeviation(_ check: CNSWatchCheck, baseline: [CNSWatchCheck]) -> Double? {
        var parts: [Double] = []

        let taps = baseline.compactMap(\.tapsPerSecond)
        if let rate = check.tapsPerSecond, taps.count >= minimumWatchChecks {
            parts.append(((rate - Stats.mean(taps)) / max(Stats.sampleSD(taps), 0.2)).clamped(to: -3...2))
        }

        let rises = baseline.compactMap(\.orthostaticRise)
        if let rise = check.orthostaticRise, rises.count >= minimumWatchChecks {
            parts.append((-(rise - Stats.mean(rises)) / max(Stats.sampleSD(rises), 3)).clamped(to: -3...2))
        }

        return parts.isEmpty ? nil : Stats.mean(parts)
    }

    // MARK: - Helpers

    private static func toScore(_ deviation: Double) -> Double {
        100 * 0.5 * erfc(-(deviation + typicalDayOffset) / 2.0.squareRoot())
    }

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

    /// Plain-language reasons the score is held back, worst first.
    static func limitingFactors(_ components: CNSComponents) -> [String] {
        let threshold = RecoveryComponents.belowTypicalThreshold
        var factors: [(score: Double, text: String)] = []
        if let s = components.hrvScore, s < threshold { factors.append((s, "HRV is below your normal")) }
        if let s = components.hrvStabilityScore, s < threshold { factors.append((s, "HRV has been unusually up and down this week")) }
        if let s = components.restingHRScore, s < threshold { factors.append((s, "Resting heart rate is elevated")) }
        if let s = components.sleepScore, s < threshold { factors.append((s, "Short or light sleep")) }
        if let s = components.neuralLoadScore, s < threshold { factors.append((s, "Heavy high-intensity training in the last 3 days")) }
        if let s = components.temperatureScore, s < threshold { factors.append((s, "Wrist temperature is above your normal")) }
        if let s = components.watchCheckScore, s < threshold { factors.append((s, "Morning check was slower than usual")) }
        if let caffeine = components.lateCaffeine, caffeine >= 100 {
            factors.append((100, "\(Int(caffeine)) mg caffeine after 2 pm may have affected sleep"))
        }
        return factors.sorted { $0.score < $1.score }.map(\.text)
    }
}

// MARK: - Stats

enum Stats {
    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    static func sampleSD(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        return sqrt(values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count - 1))
    }
}
