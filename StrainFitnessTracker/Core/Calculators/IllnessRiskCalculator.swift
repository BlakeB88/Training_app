//
//  IllnessRiskCalculator.swift
//  StrainFitnessTracker
//
//  Illness early-warning: compares last night's vitals with your own normal and flags
//  nights where several of them move the way they do when you're getting sick.
//
//  - Each signal becomes a z-score in its "sick" direction only (HR, breathing rate and
//    temperature up; HRV and blood oxygen down). Better-than-normal values count as 0,
//    so a great HRV night can't hide a fever.
//  - The baseline is the 28 nights before the last two, so an illness that started
//    yesterday doesn't pull your normal towards it.
//  - At least two signals must be clearly off (z ≥ 1.5) before the level can leave
//    Normal: one odd reading is common, several together is not.
//  - A very hard training day before the night dampens the score, since it raises
//    overnight HR on its own. A second off night in a row boosts it.
//
//  Pure: no HealthKit, so it can be tested with synthetic nights.
//

import Foundation

struct IllnessResult {
    /// Nil when there isn't enough baseline yet.
    let score: Double?
    let level: IllnessRiskLevel?
    /// Signals worse than normal, most off first.
    let contributors: [IllnessContributor]
    let signalsUsed: Int
    let flaggedSignals: Int
    let strainDampened: Bool
}

struct IllnessRiskCalculator {

    static let weights: [IllnessSignalKind: Double] = [
        .restingHR: 0.25,
        .sleepingHR: 0.10,
        .respiratoryRate: 0.20,
        .wristTemperature: 0.25,
        .hrv: 0.15,
        .spo2: 0.05
    ]

    static let baselineNights = 28
    /// Most recent nights left out of the baseline.
    static let baselineGapNights = 2
    static let minimumBaselineNights = 7
    static let minimumSignals = 3
    static let flagThreshold = 1.5
    static let minimumFlagged = 2

    // MARK: - Entry point

    /// Scores `today` against `history`, which should hold the ~31 nights before it.
    static func evaluate(today: IllnessNightRecord, history: [IllnessNightRecord]) -> IllnessResult {
        let calendar = Calendar.current
        let day = today.date.startOfDay
        let baselineEnd = calendar.date(byAdding: .day, value: -baselineGapNights, to: day)!
        let baselineStart = calendar.date(byAdding: .day, value: -(baselineNights + baselineGapNights), to: day)!
        let baseline = history.filter { $0.date >= baselineStart && $0.date < baselineEnd }

        var contributors: [IllnessContributor] = []
        var weighted = 0.0
        var totalWeight = 0.0
        var signalsUsed = 0

        for kind in IllnessSignalKind.allCases {
            guard let value = today.value(for: kind),
                  let z = deviation(kind, value: value, baseline: baseline) else { continue }
            signalsUsed += 1
            let weight = weights[kind] ?? 0
            weighted += weight * z.z
            totalWeight += weight
            if z.z > 0.5 {
                contributors.append(IllnessContributor(kind: kind, value: value, baseline: z.baseline, z: z.z))
            }
        }

        let flagged = contributors.filter { $0.z >= flagThreshold }.count
        contributors.sort { $0.z > $1.z }

        guard signalsUsed >= minimumSignals, totalWeight > 0 else {
            return IllnessResult(score: nil, level: nil, contributors: contributors, signalsUsed: signalsUsed,
                                 flaggedSignals: flagged, strainDampened: false)
        }

        var combined = weighted / totalWeight

        // A second off night in a row is more telling than one
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        if let previous = history.first(where: { $0.date.startOfDay == yesterday }),
           let level = previous.level, level >= .elevated {
            combined *= 1.15
        }

        // A very hard day raises overnight HR without any illness
        let dampened = isHardTrainingDay(today.priorDayStrain, baseline: baseline)
        if dampened { combined *= 0.75 }

        var score = toScore(combined)
        if flagged < minimumFlagged {
            score = min(score, IllnessRiskLevel.elevatedMin - 1)
        }

        return IllnessResult(
            score: score,
            level: IllnessRiskLevel.from(score: score),
            contributors: contributors,
            signalsUsed: signalsUsed,
            flaggedSignals: flagged,
            strainDampened: dampened
        )
    }

    // MARK: - Signals

    /// Deviation in the sick direction (≥ 0) and the baseline it was measured from.
    static func deviation(
        _ kind: IllnessSignalKind,
        value: Double,
        baseline: [IllnessNightRecord]
    ) -> (z: Double, baseline: Double)? {
        let raw = baseline.compactMap { $0.value(for: kind) }.filter { isPlausible($0, kind) }
        guard isPlausible(value, kind) else { return nil }
        let values = RecoveryBaselines.robustFilter(kind == .hrv ? raw.map(log) : raw)
        guard values.count >= minimumBaselineNights else { return nil }

        let mean = Stats.mean(values)
        let sd = max(Stats.sampleSD(values), sdFloor(kind))

        let z: Double
        let baselineValue: Double
        switch kind {
        case .wristTemperature:
            // Absolute rise matters more than its SD: nightly wrist temperature is very
            // stable, so a small SD would turn a 0.2 °C wobble into a big z.
            z = interpolate(value - mean, temperatureCurve)
            baselineValue = mean
        case .hrv:
            z = (mean - log(value)) / sd
            baselineValue = exp(mean)
        case .spo2:
            z = (mean - value) / sd
            baselineValue = mean
        case .restingHR, .sleepingHR, .respiratoryRate:
            z = (value - mean) / sd
            baselineValue = mean
        }
        return (z.clamped(to: 0...4), baselineValue)
    }

    private static func sdFloor(_ kind: IllnessSignalKind) -> Double {
        switch kind {
        case .restingHR: return 1.5
        case .sleepingHR: return 2.0
        case .respiratoryRate: return 0.4
        case .wristTemperature: return 0.1
        case .hrv: return 0.05
        case .spo2: return 0.8
        }
    }

    private static func isPlausible(_ value: Double, _ kind: IllnessSignalKind) -> Bool {
        switch kind {
        case .restingHR, .sleepingHR: return (30...140).contains(value)
        case .respiratoryRate: return (6...35).contains(value)
        // Absolute °C, or a deviation if a source writes it that way. Only rises against
        // the same series are scored, so either works as long as it's consistent.
        case .wristTemperature: return (25...42).contains(value) || (-3...3).contains(value)
        case .hrv: return (5...300).contains(value)
        case .spo2: return (80...100).contains(value)
        }
    }

    /// Rise above normal (°C) → z-equivalent. 0.5 °C counts as clearly off.
    private static let temperatureCurve: [(Double, Double)] = [
        (0.15, 0), (0.3, 0.8), (0.5, 1.5), (0.8, 2.3), (1.2, 3.2), (1.6, 4.0)
    ]

    /// Yesterday's strain is in the top 10% of the baseline window and hard in absolute terms.
    private static func isHardTrainingDay(_ strain: Double?, baseline: [IllnessNightRecord]) -> Bool {
        guard let strain, strain >= 14 else { return false }
        let strains = baseline.compactMap(\.priorDayStrain).sorted()
        guard strains.count >= minimumBaselineNights else { return strain >= 18 }
        let index = Int((Double(strains.count - 1) * 0.9).rounded())
        return strain >= strains[index]
    }

    // MARK: - Helpers

    /// Combined deviation → 0-100. 0.9 SD (two signals at +2) ≈ 53, 1.5 SD ≈ 71.
    static func toScore(_ combined: Double) -> Double {
        (100 * (1 - exp(-max(combined, 0) / 1.2))).clamped(to: 0...100)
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
}
