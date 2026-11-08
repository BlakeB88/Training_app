//
//  RecoveryDiagnostics.swift
//  StrainFitnessTracker
//
//  Debug sanity checks for the recovery score
//

import Foundation

/// There is no ground truth for a recovery score, so these checks look at two things:
/// how the score is spread out, and whether a high score today goes with better
/// physiology (HRV up, resting HR down vs baseline) the *next* morning. Same-day
/// correlation would be circular, since those signals are inputs to the score.
enum RecoveryDiagnostics {

    static func log(_ history: [SimpleDailyMetrics]) {
        let calendar = Calendar.current
        let days = history.sorted { $0.date < $1.date }
        let scores = days.compactMap(\.recovery)

        guard scores.count >= 7 else {
            print("🩺 Recovery diagnostics: need at least 7 scored days (have \(scores.count))")
            return
        }

        let mean = scores.reduce(0, +) / Double(scores.count)
        let sd = sqrt(scores.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(scores.count - 1))
        let green = scores.filter { $0 >= AppConstants.Recovery.excellentMin }.count
        let red = scores.filter { $0 < AppConstants.Recovery.fairMin }.count
        let changes = zip(scores, scores.dropFirst()).map { abs($1 - $0) }
        let meanChange = changes.reduce(0, +) / Double(max(changes.count, 1))

        // Each day's HRV / RHR relative to its own baseline (positive = better)
        var hrvZ: [Date: Double] = [:]
        var rhrZ: [Date: Double] = [:]
        for day in days {
            let key = day.date.startOfDay
            let baselines = RecoveryBaselines.from(history: days, before: key)
            if let hrv = day.hrvAverage, hrv > 0,
               let m = baselines.lnHRVMean, let s = baselines.lnHRVStandardDeviation {
                hrvZ[key] = (Foundation.log(hrv) - m) / s
            }
            if let rhr = day.restingHeartRate,
               let m = baselines.rhrMean, let s = baselines.rhrStandardDeviation {
                rhrZ[key] = -(rhr - m) / s
            }
        }

        var recoveryVsHRV: [(Double, Double)] = []
        var recoveryVsRHR: [(Double, Double)] = []
        var hrvVsHRV: [(Double, Double)] = []
        var rhrVsRHR: [(Double, Double)] = []
        var recoveryVsRecovery: [(Double, Double)] = []

        for (today, next) in zip(days, days.dropFirst()) {
            let d = today.date.startOfDay
            let n = next.date.startOfDay
            guard calendar.date(byAdding: .day, value: 1, to: d) == n else { continue }

            if let r = today.recovery {
                if let z = hrvZ[n] { recoveryVsHRV.append((r, z)) }
                if let z = rhrZ[n] { recoveryVsRHR.append((r, z)) }
                if let rNext = next.recovery { recoveryVsRecovery.append((r, rNext)) }
            }
            if let z0 = hrvZ[d], let z1 = hrvZ[n] { hrvVsHRV.append((z0, z1)) }
            if let z0 = rhrZ[d], let z1 = rhrZ[n] { rhrVsRHR.append((z0, z1)) }
        }

        func fmt(_ value: Double?) -> String { value.map { String(format: "%+.2f", $0) } ?? "n/a" }

        print("🩺 === RECOVERY DIAGNOSTICS (\(scores.count) days) ===")
        print("   Mean \(String(format: "%.1f", mean)) ± \(String(format: "%.1f", sd)), range \(String(format: "%.0f", scores.min()!))–\(String(format: "%.0f", scores.max()!))")
        print("   Green \(percent(green, scores.count)) | Yellow \(percent(scores.count - green - red, scores.count)) | Red \(percent(red, scores.count))")
        print("   Mean day-to-day change: \(String(format: "%.1f", meanChange)) pts")
        print("   Day-to-day carry-over (autocorrelation): \(fmt(pearson(recoveryVsRecovery)))")
        print("   Predicting next morning — score vs. ceiling (the signal predicting itself):")
        print("     HRV:  recovery \(fmt(pearson(recoveryVsHRV))) vs HRV itself \(fmt(pearson(hrvVsHRV)))  (\(recoveryVsHRV.count) pairs)")
        print("     RHR:  recovery \(fmt(pearson(recoveryVsRHR))) vs RHR itself \(fmt(pearson(rhrVsRHR)))  (\(recoveryVsRHR.count) pairs)")
        print("   (A score close to its ceiling is using most of the information the data has.)")
        print("==========================================")
    }

    private static func percent(_ count: Int, _ total: Int) -> String {
        String(format: "%.0f%%", Double(count) / Double(total) * 100)
    }

    private static func pearson(_ pairs: [(Double, Double)]) -> Double? {
        guard pairs.count >= 5 else { return nil }
        let n = Double(pairs.count)
        let meanX = pairs.reduce(0) { $0 + $1.0 } / n
        let meanY = pairs.reduce(0) { $0 + $1.1 } / n
        var covariance = 0.0, varianceX = 0.0, varianceY = 0.0
        for (x, y) in pairs {
            covariance += (x - meanX) * (y - meanY)
            varianceX += (x - meanX) * (x - meanX)
            varianceY += (y - meanY) * (y - meanY)
        }
        guard varianceX > 0, varianceY > 0 else { return nil }
        return covariance / sqrt(varianceX * varianceY)
    }
}
