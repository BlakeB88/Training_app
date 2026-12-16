//
//  IllnessSignal.swift
//  StrainFitnessTracker
//
//  Data for the illness early-warning: the overnight vitals it watches and the scored
//  result. Infection usually raises resting and sleeping heart rate, breathing rate and
//  temperature, and lowers HRV, a day or two before symptoms appear. One night off is
//  common; several signals moving together is not.
//
//  This is a heads-up, not a diagnosis.
//

import Foundation

enum IllnessRiskLevel: String, Codable, Comparable {
    case normal = "Normal"
    case elevated = "Elevated"
    case high = "High"

    static let elevatedMin = 40.0
    static let highMin = 70.0

    static func from(score: Double) -> IllnessRiskLevel {
        switch score {
        case highMin...: return .high
        case elevatedMin...: return .elevated
        default: return .normal
        }
    }

    private var rank: Int {
        switch self {
        case .normal: return 0
        case .elevated: return 1
        case .high: return 2
        }
    }

    static func < (lhs: IllnessRiskLevel, rhs: IllnessRiskLevel) -> Bool { lhs.rank < rhs.rank }

    var message: String {
        switch self {
        case .normal:
            return "Your overnight vitals look normal for you."
        case .elevated:
            return "Several overnight vitals are off your normal. Consider an easier day and extra sleep."
        case .high:
            return "Your vitals look like your body may be fighting something. Prioritise rest and watch for symptoms."
        }
    }
}

enum IllnessSignalKind: String, Codable, CaseIterable {
    case restingHR
    case sleepingHR
    case respiratoryRate
    case wristTemperature
    case hrv
    case spo2

    var title: String {
        switch self {
        case .restingHR: return "Resting HR"
        case .sleepingHR: return "Sleeping HR"
        case .respiratoryRate: return "Respiratory Rate"
        case .wristTemperature: return "Wrist Temp"
        case .hrv: return "HRV"
        case .spo2: return "Blood Oxygen"
        }
    }

    var unit: String {
        switch self {
        case .restingHR, .sleepingHR: return "bpm"
        case .respiratoryRate: return "br/min"
        case .wristTemperature: return "°C"
        case .hrv: return "ms"
        case .spo2: return "%"
        }
    }
}

/// One signal's deviation from your normal, in the "sick" direction.
struct IllnessContributor: Codable, Equatable {
    let kind: IllnessSignalKind
    let value: Double
    let baseline: Double
    /// Standard deviations in the sick direction (positive = worse). For temperature this
    /// is an equivalent derived from the rise in °C.
    let z: Double

    /// Change from baseline in the signal's own units, e.g. "+6 bpm".
    var deltaText: String {
        let delta = value - baseline
        let sign = delta >= 0 ? "+" : "−"
        switch kind {
        case .wristTemperature, .respiratoryRate:
            return "\(sign)\(String(format: "%.1f", abs(delta))) \(kind.unit)"
        default:
            return "\(sign)\(Int(abs(delta).rounded())) \(kind.unit)"
        }
    }
}

// MARK: - Symptoms

enum IllnessSymptom: String, Codable, CaseIterable, Identifiable {
    case soreThroat
    case congestion
    case cough
    case fatigue
    case aches
    case feverish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .soreThroat: return "Sore throat"
        case .congestion: return "Congestion"
        case .cough: return "Cough"
        case .fatigue: return "Fatigue"
        case .aches: return "Body aches"
        case .feverish: return "Feverish / chills"
        }
    }

    var icon: String {
        switch self {
        case .soreThroat: return "mouth"
        case .congestion: return "nose"
        case .cough: return "wind"
        case .fatigue: return "battery.25"
        case .aches: return "figure.walk"
        case .feverish: return "thermometer.medium"
        }
    }
}

/// How you feel overall, from the symptom check-in.
enum IllnessFeeling: Int, Codable, CaseIterable, Identifiable {
    case fine = 0
    case off = 1
    case unwell = 2
    case sick = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .fine: return "Fine"
        case .off: return "A bit off"
        case .unwell: return "Unwell"
        case .sick: return "Sick"
        }
    }
}

/// A symptom check-in from the phone or the watch. Severities are 0 (none) to 3 (severe).
/// Kept as labels for the vitals: later, nights before a logged sick day can tell the
/// warning which of your signals move first.
struct IllnessSymptomCheck: Codable, Equatable {
    let date: Date
    var feeling: IllnessFeeling
    var severities: [IllnessSymptom: Int]
    var source: String

    static let maxSeverity = 3

    init(date: Date = Date(), feeling: IllnessFeeling, severities: [IllnessSymptom: Int] = [:], source: String = "phone") {
        self.date = date
        self.feeling = feeling
        self.severities = severities.filter { $0.value > 0 }.mapValues { min($0, Self.maxSeverity) }
        self.source = source
    }

    func severity(_ symptom: IllnessSymptom) -> Int { severities[symptom] ?? 0 }

    var reportedSymptoms: [IllnessSymptom] {
        IllnessSymptom.allCases.filter { severity($0) > 0 }
    }

    /// A day you'd count as sick: you said so, or several symptoms are moderate or worse.
    var isSickDay: Bool {
        feeling >= .unwell || severities.values.filter { $0 >= 2 }.count >= 2
    }

    // WatchConnectivity payload keys, shared with the watch app (which can't import this file)
    static let payloadMarker = "illnessCheck"
    static let payloadDate = "illnessCheck_date"
    static let payloadFeeling = "illnessCheck_feeling"
    static func payloadKey(_ symptom: IllnessSymptom) -> String { "illnessCheck_\(symptom.rawValue)" }

    init?(payload: [String: Any]) {
        guard payload[Self.payloadMarker] != nil,
              let raw = payload[Self.payloadFeeling] as? Int,
              let feeling = IllnessFeeling(rawValue: raw) else { return nil }
        let timestamp = payload[Self.payloadDate] as? Double ?? Date().timeIntervalSince1970
        var severities: [IllnessSymptom: Int] = [:]
        for symptom in IllnessSymptom.allCases {
            if let value = payload[Self.payloadKey(symptom)] as? Int { severities[symptom] = value }
        }
        self.init(date: Date(timeIntervalSince1970: timestamp), feeling: feeling, severities: severities, source: "watch")
    }
}

// Encode symptom severities as a keyed object rather than a flat array
extension IllnessSymptom: CodingKeyRepresentable {}

extension IllnessFeeling: Comparable {
    static func < (lhs: IllnessFeeling, rhs: IllnessFeeling) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Everything stored for one night.
struct IllnessNightRecord: Codable, Equatable {
    let date: Date

    // Overnight signals
    var restingHR: Double?
    var sleepingHRMean: Double?
    var sleepingHRMin: Double?
    var respiratoryRate: Double?
    var wristTemperature: Double?
    var hrv: Double?
    /// Mean SpO2 as a fraction (0-1), as HealthKit stores it.
    var spo2Mean: Double?
    var spo2Min: Double?
    var sleepEfficiency: Double?
    var awakeMinutes: Double?
    /// Strain of the day before the night. Hard days raise overnight HR on their own.
    var priorDayStrain: Double?
    var inputsFetchedAt: Date?

    // Result
    var score: Double?
    var level: IllnessRiskLevel?
    var contributors: [IllnessContributor]?
    /// Signals available for scoring tonight (out of all kinds).
    var signalsUsed: Int?

    /// Symptom check-in for this day, if you logged one.
    var symptoms: IllnessSymptomCheck?

    init(date: Date) {
        self.date = date.startOfDay
    }

    func value(for kind: IllnessSignalKind) -> Double? {
        switch kind {
        case .restingHR: return restingHR
        case .sleepingHR: return sleepingHRMean
        case .respiratoryRate: return respiratoryRate
        case .wristTemperature: return wristTemperature
        case .hrv: return hrv
        case .spo2: return spo2Mean.map { $0 * 100 }
        }
    }
}
