//
//  CNSReadiness.swift
//  StrainFitnessTracker
//
//  Data for the CNS (nervous system) readiness score: the extra overnight signals it
//  uses, the optional morning check from the watch, and the scored result.
//

import Foundation

/// Results of the optional morning check done on the watch.
struct CNSWatchCheck: Codable, Equatable {
    let date: Date
    /// Taps per second over the 10-second tap test.
    let tapsPerSecond: Double?
    /// Average heart rate while lying still.
    let supineHeartRate: Double?
    /// Highest heart rate in the 30 seconds after standing up.
    let standingPeakHeartRate: Double?

    /// How much heart rate rises on standing. A bigger rise than usual points to a
    /// stressed nervous system.
    var orthostaticRise: Double? {
        guard let supineHeartRate, let standingPeakHeartRate else { return nil }
        return standingPeakHeartRate - supineHeartRate
    }

    // WatchConnectivity payload keys, shared with the watch app (which can't import this file)
    static let payloadMarker = "cnsCheck"
    static let payloadTapRate = "cnsCheck_tapsPerSecond"
    static let payloadSupineHR = "cnsCheck_supineHR"
    static let payloadStandingHR = "cnsCheck_standingPeakHR"
    static let payloadDate = "cnsCheck_date"

    init(date: Date, tapsPerSecond: Double?, supineHeartRate: Double?, standingPeakHeartRate: Double?) {
        self.date = date
        self.tapsPerSecond = tapsPerSecond
        self.supineHeartRate = supineHeartRate
        self.standingPeakHeartRate = standingPeakHeartRate
    }

    init?(payload: [String: Any]) {
        guard payload[Self.payloadMarker] != nil else { return nil }
        let timestamp = payload[Self.payloadDate] as? Double ?? Date().timeIntervalSince1970
        self.init(
            date: Date(timeIntervalSince1970: timestamp),
            tapsPerSecond: payload[Self.payloadTapRate] as? Double,
            supineHeartRate: payload[Self.payloadSupineHR] as? Double,
            standingPeakHeartRate: payload[Self.payloadStandingHR] as? Double
        )
    }
}

/// Per-signal breakdown of a CNS score. Signal scores are on the same 0-100 scale as the
/// overall score, where a typical value for you scores 60.
struct CNSComponents: Codable, Equatable {
    var hrvScore: Double?
    var hrvStabilityScore: Double?
    var restingHRScore: Double?
    var sleepScore: Double?
    var neuralLoadScore: Double?
    var temperatureScore: Double?
    var watchCheckScore: Double?

    /// True when HRV came from beat-to-beat RMSSD rather than Apple's SDNN.
    var usedRMSSD: Bool = false
    /// 7-day coefficient of variation of ln HRV (%).
    var hrvCV: Double?
    /// Decayed high-intensity load over the 3 days before the scored day.
    var neuralLoad: Double?
    /// Caffeine logged after 2 pm the day before (mg). Shown as context only.
    var lateCaffeine: Double?
}

/// Everything stored for one day of CNS readiness.
struct CNSDayRecord: Codable, Equatable {
    let date: Date

    // Overnight signals fetched from HealthKit
    var rmssd: Double?
    var deepSleepHours: Double?
    var wristTemperature: Double?
    var heartRateRecovery: Double?
    var lateCaffeine: Double?
    /// When the HealthKit inputs were last fetched. Nil means never fetched.
    var inputsFetchedAt: Date?

    var watchCheck: CNSWatchCheck?

    // Result
    var score: Double?
    var components: CNSComponents?

    init(date: Date) {
        self.date = date.startOfDay
    }
}

/// Training guidance bands for the CNS score.
enum CNSLevel: String {
    case primed = "Primed"
    case ready = "Ready"
    case moderate = "Moderate"
    case fatigued = "Fatigued"

    static func from(score: Double) -> CNSLevel {
        switch score {
        case AppConstants.Recovery.excellentMin...: return .primed
        case AppConstants.Recovery.goodMin...: return .ready
        case AppConstants.Recovery.fairMin...: return .moderate
        default: return .fatigued
        }
    }

    var recommendation: String {
        switch self {
        case .primed:
            return "Nervous system is fresh. Good day for max lifts, sprints, jumps or race-pace work."
        case .ready:
            return "Ready to train hard. Heavy work is fine; stop sets early if speed drops."
        case .moderate:
            return "Some nervous system fatigue. Focus on technique and volume and skip true max efforts."
        case .fatigued:
            return "Nervous system is fatigued. Keep it aerobic and easy, or rest."
        }
    }
}
