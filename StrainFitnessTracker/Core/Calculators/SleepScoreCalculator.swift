//
//  SleepScoreCalculator.swift
//  StrainFitnessTracker
//
//  The single 0-100 sleep score used by the dashboard ring, sleep notifications
//  and the sleep detail badge
//

import Foundation

/// Absolute sleep quality for one night (not relative to personal baselines — that's
/// what recovery's sleep factor does).
///
/// Each part is graded on a curve rather than taken at face value: the old formula
/// gave 6 hours 86% of full duration credit and scored 85% efficiency as 85 points,
/// so almost every night landed between 80 and 100.
enum SleepScoreCalculator {

    // Duration matters most; very high efficiency or stage percentages shouldn't be
    // able to make up for a short night.
    private static let durationWeight = 0.50
    private static let efficiencyWeight = 0.25
    private static let restorativeWeight = 0.15
    private static let consistencyWeight = 0.10

    /// Hours asleep → points. Full marks at 8 h (typical adult need); gently lower past 9.5 h.
    private static let durationCurve: [(Double, Double)] = [
        (4, 15), (5, 35), (6, 60), (6.5, 74), (7, 84), (7.5, 93), (8, 100), (9.5, 100), (11, 85)
    ]
    /// Time asleep ÷ time in bed → points. 85% is fine but not great; 95%+ is full marks.
    private static let efficiencyCurve: [(Double, Double)] = [
        (70, 30), (75, 45), (80, 60), (85, 75), (90, 90), (95, 100)
    ]
    /// REM + deep as a share of sleep → points. Adults typically get 35-45%.
    private static let restorativeCurve: [(Double, Double)] = [
        (15, 30), (25, 60), (33, 85), (40, 100)
    ]

    /// Score bands for labels, shared by every screen that shows a sleep rating.
    static let optimalMin = 90.0
    static let goodMin = 75.0

    static func score(for metrics: SimpleDailyMetrics) -> Double {
        score(
            durationHours: metrics.sleepDuration,
            efficiency: metrics.sleepEfficiency,
            restorativePercentage: metrics.restorativeSleepPercentage,
            consistency: metrics.sleepConsistency
        )
    }

    /// 0-100. Returns 0 when no sleep was recorded. Missing optional parts are left out
    /// and the rest re-weighted, instead of being filled with made-up defaults.
    static func score(
        durationHours: Double?,
        efficiency: Double?,
        restorativePercentage: Double?,
        consistency: Double?
    ) -> Double {
        guard let durationHours, durationHours > 0 else { return 0 }

        var parts: [(points: Double, weight: Double)] = [
            (interpolate(durationHours, durationCurve), durationWeight)
        ]
        if let efficiency, efficiency > 0 {
            parts.append((interpolate(efficiency, efficiencyCurve), efficiencyWeight))
        }
        if let restorativePercentage, restorativePercentage > 0 {
            parts.append((interpolate(restorativePercentage, restorativeCurve), restorativeWeight))
        }
        if let consistency, consistency > 0 {
            parts.append((min(consistency, 100), consistencyWeight))
        }

        let total = parts.reduce(0) { $0 + $1.points * $1.weight } / parts.reduce(0) { $0 + $1.weight }
        return min(100, max(0, total))
    }

    static func label(for score: Double) -> String {
        switch score {
        case optimalMin...: return "Optimal"
        case goodMin..<optimalMin: return "Good"
        default: return "Poor"
        }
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
}
