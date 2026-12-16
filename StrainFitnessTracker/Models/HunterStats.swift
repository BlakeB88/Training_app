import Foundation
import SwiftUI

// MARK: - Rank + Category Definitions
enum HunterRank: String, CaseIterable, Comparable, Codable {
    case E
    case D
    case C
    case B
    case A
    case S
    case SPlus
    case National

    var displayName: String {
        switch self {
        case .SPlus:
            return "S+"
        default:
            return rawValue
        }
    }
    var minimumScore: Double {
        switch self {
        case .E: return 0
        case .D: return 10
        case .C: return 25
        case .B: return 40
        case .A: return 50
        case .S: return 65
        case .SPlus: return 80
        case .National: return 90
        }
    }

    var color: Color {
        switch self {
        case .E: return Color.white
        case .D: return Color.red
        case .C: return Color.orange
        case .B: return Color.yellow
        case .A: return .recoveryGreen
        case .S: return Color.blue
        case .SPlus: return Color.purple
        case .National: return Color.indigo
        }
    }

    static func rank(for score: Double) -> HunterRank {
        if score >= HunterRank.National.minimumScore { return .National }
        if score >= HunterRank.SPlus.minimumScore { return .SPlus }
        if score >= HunterRank.S.minimumScore { return .S }
        if score >= HunterRank.A.minimumScore { return .A }
        if score >= HunterRank.B.minimumScore { return .B }
        if score >= HunterRank.C.minimumScore { return .C }
        if score >= HunterRank.D.minimumScore { return .D }
        return .E
    }

    static func < (lhs: HunterRank, rhs: HunterRank) -> Bool {
        lhs.minimumScore < rhs.minimumScore
    }

    var nextRank: HunterRank? {
        let ordered: [HunterRank] = [.E, .D, .C, .B, .A, .S, .SPlus, .National]
        guard let idx = ordered.firstIndex(of: self), idx < ordered.count - 1 else {
            return nil
        }
        return ordered[idx + 1]
    }
}

enum HunterStatCategory: String, CaseIterable, Identifiable {
    case vitality
    case strength
    case endurance
    case agility
    case physique
    case metabolicPower
    case swimMastery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vitality: return "Vitality"
        case .strength: return "Strength"
        case .endurance: return "Endurance"
        case .agility: return "Agility"
        case .physique: return "Physique"
        case .metabolicPower: return "Metabolic Power"
        case .swimMastery: return "Swim Mastery"
        }
    }

    var icon: String {
        switch self {
        case .vitality: return "heart.circle.fill"
        case .strength: return "bolt.circle.fill"
        case .endurance: return "figure.run.circle"
        case .agility: return "hare.fill"
        case .physique: return "figure.stand"
        case .metabolicPower: return "flame.fill"
        case .swimMastery: return "figure.pool.swim"
        }
    }

    var accentColor: Color {
        switch self {
        case .vitality: return .sleepBlue
        case .strength: return .strainBlue
        case .endurance: return .accentBlue
        case .agility: return .recoveryGreen
        case .physique: return .warningOrange
        case .metabolicPower: return .dangerRed
        case .swimMastery: return Color.cyan
        }
    }
}

// MARK: - Stat Models
struct HunterStat: Identifiable {
    let id = UUID()
    let category: HunterStatCategory
    let score: Double
    let rank: HunterRank
    let explanation: String
    let positives: [String]
    let negatives: [String]
    let trend: StatTrend
    let nextRankHint: String?
}

struct StatTrend {
    enum Direction {
        case up
        case down
        case flat

        var icon: String {
            switch self {
            case .up: return "arrow.up"
            case .down: return "arrow.down"
            case .flat: return "equal"
            }
        }

        var color: Color {
            switch self {
            case .up: return .trendPositive
            case .down: return .trendNegative
            case .flat: return .trendNeutral
            }
        }
    }

    let direction: Direction
    let delta: Double
}

struct DailyModifier: Identifiable {
    enum ModifierType {
        case recoveryBuff
        case strainBuff
        case sleepBuff
        case penalty
    }

    let id = UUID()
    let title: String
    let description: String
    let icon: String
    let modifierType: ModifierType
    let targetStat: HunterStatCategory
    let scoreImpact: Double
}

struct HunterXPState {
    var level: Int
    var currentXP: Int
    var xpToNextLevel: Int
    var earnedToday: Int

    var progress: Double {
        guard xpToNextLevel > 0 else { return 1.0 }
        return min(Double(currentXP) / Double(xpToNextLevel), 1.0)
    }
}

struct HunterStatsSnapshot {
    let statCards: [HunterStat]
    let hunterRank: HunterRank
    let xpState: HunterXPState
    let dailyModifiers: [DailyModifier]
    let swimPerformances: [SwimEventPerformance]
    let swimMasteryScore: Double
    let swimMasteryRank: HunterRank
    let overallPerformanceIndex: Double
    let consistencyStreak: Int
    let dailyScore: Double
    let awakenStateActive: Bool
}

// MARK: - Swim Models
struct SwimEventDefinition: Identifiable, Hashable {
    let distance: Double // meters (use decimals to differentiate strokes)
    let displayName: String
    let worldRecordSeconds: TimeInterval
    let unit: DistanceUnit

    var id: String { "\(unit.rawValue)-\(distance)" }

    init(distance: Double, displayName: String, worldRecordSeconds: TimeInterval, unit: DistanceUnit = .meters) {
        self.distance = distance
        self.displayName = displayName
        self.worldRecordSeconds = worldRecordSeconds
        self.unit = unit
    }

    // UPDATED: Expanded catalog with all strokes and courses
    static let expandedCatalog: [SwimEventDefinition] = [
        // Freestyle (Meters)
        SwimEventDefinition(distance: 50, displayName: "50m Freestyle", worldRecordSeconds: 20.91, unit: .meters),
        SwimEventDefinition(distance: 100, displayName: "100m Freestyle", worldRecordSeconds: 46.40, unit: .meters),
        SwimEventDefinition(distance: 200, displayName: "200m Freestyle", worldRecordSeconds: 102.0, unit: .meters),
        SwimEventDefinition(distance: 400, displayName: "400m Freestyle", worldRecordSeconds: 219.96, unit: .meters),
        SwimEventDefinition(distance: 800, displayName: "800m Freestyle", worldRecordSeconds: 452.12, unit: .meters),
        SwimEventDefinition(distance: 1500, displayName: "1500m Freestyle", worldRecordSeconds: 870.67, unit: .meters),

        // Freestyle (Short Course Meters)
        SwimEventDefinition(distance: 50, displayName: "50m Freestyle (SCM)", worldRecordSeconds: 19.90, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 100, displayName: "100m Freestyle (SCM)", worldRecordSeconds: 44.84, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 200, displayName: "200m Freestyle (SCM)", worldRecordSeconds: 98.61, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 400, displayName: "400m Freestyle (SCM)", worldRecordSeconds: 212.25, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 800, displayName: "800m Freestyle (SCM)", worldRecordSeconds: 440.46, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 1500, displayName: "1500m Freestyle (SCM)", worldRecordSeconds: 846.88, unit: .shortCourseMeters),

        // Backstroke (Meters)
        SwimEventDefinition(distance: 50.1, displayName: "50m Backstroke", worldRecordSeconds: 23.55, unit: .meters),
        SwimEventDefinition(distance: 100.1, displayName: "100m Backstroke", worldRecordSeconds: 51.60, unit: .meters),
        SwimEventDefinition(distance: 200.1, displayName: "200m Backstroke", worldRecordSeconds: 111.92, unit: .meters),

        // Backstroke (Short Course Meters)
        SwimEventDefinition(distance: 50.1, displayName: "50m Backstroke (SCM)", worldRecordSeconds: 22.11, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 100.1, displayName: "100m Backstroke (SCM)", worldRecordSeconds: 48.16, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 200.1, displayName: "200m Backstroke (SCM)", worldRecordSeconds: 105.12, unit: .shortCourseMeters),

        // Breaststroke (Meters)
        SwimEventDefinition(distance: 50.2, displayName: "50m Breaststroke", worldRecordSeconds: 25.95, unit: .meters),
        SwimEventDefinition(distance: 100.2, displayName: "100m Breaststroke", worldRecordSeconds: 56.88, unit: .meters),
        SwimEventDefinition(distance: 200.2, displayName: "200m Breaststroke", worldRecordSeconds: 125.48, unit: .meters),

        // Breaststroke (Short Course Meters)
        SwimEventDefinition(distance: 50.2, displayName: "50m Breaststroke (SCM)", worldRecordSeconds: 24.95, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 100.2, displayName: "100m Breaststroke (SCM)", worldRecordSeconds: 55.28, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 200.2, displayName: "200m Breaststroke (SCM)", worldRecordSeconds: 119.52, unit: .shortCourseMeters),

        // Butterfly (Meters)
        SwimEventDefinition(distance: 50.3, displayName: "50m Butterfly", worldRecordSeconds: 22.27, unit: .meters),
        SwimEventDefinition(distance: 100.3, displayName: "100m Butterfly", worldRecordSeconds: 49.45, unit: .meters),
        SwimEventDefinition(distance: 200.3, displayName: "200m Butterfly", worldRecordSeconds: 110.34, unit: .meters),

        // Butterfly (Short Course Meters)
        SwimEventDefinition(distance: 50.3, displayName: "50m Butterfly (SCM)", worldRecordSeconds: 21.32, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 100.3, displayName: "100m Butterfly (SCM)", worldRecordSeconds: 47.68, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 200.3, displayName: "200m Butterfly (SCM)", worldRecordSeconds: 106.85, unit: .shortCourseMeters),

        // Individual Medley (Meters)
        SwimEventDefinition(distance: 200.4, displayName: "200m IM", worldRecordSeconds: 112.69, unit: .meters),
        SwimEventDefinition(distance: 400.4, displayName: "400m IM", worldRecordSeconds: 242.50, unit: .meters),

        // Individual Medley (Short Course Meters)
        SwimEventDefinition(distance: 200.4, displayName: "200m IM (SCM)", worldRecordSeconds: 108.88, unit: .shortCourseMeters),
        SwimEventDefinition(distance: 400.4, displayName: "400m IM (SCM)", worldRecordSeconds: 234.81, unit: .shortCourseMeters),

        // Freestyle (Yards - stored offset to keep identifiers unique)
        SwimEventDefinition(distance: 1050, displayName: "50y Freestyle", worldRecordSeconds: 17.63, unit: .yards),
        SwimEventDefinition(distance: 1100, displayName: "100y Freestyle", worldRecordSeconds: 39.83, unit: .yards),
        SwimEventDefinition(distance: 1200, displayName: "200y Freestyle", worldRecordSeconds: 88.33, unit: .yards),
        SwimEventDefinition(distance: 1500.5, displayName: "500y Freestyle", worldRecordSeconds: 242.31, unit: .yards),
        SwimEventDefinition(distance: 11000, displayName: "1000y Freestyle", worldRecordSeconds: 513.93, unit: .yards),
        SwimEventDefinition(distance: 11650, displayName: "1650y Freestyle", worldRecordSeconds: 852.08, unit: .yards),

        // Backstroke (Yards)
        SwimEventDefinition(distance: 1050.1, displayName: "50y Backstroke", worldRecordSeconds: 20.00, unit: .yards),
        SwimEventDefinition(distance: 1100.1, displayName: "100y Backstroke", worldRecordSeconds: 43.20, unit: .yards),
        SwimEventDefinition(distance: 1200.1, displayName: "200y Backstroke", worldRecordSeconds: 94.21, unit: .yards),

        // Breaststroke (Yards)
        SwimEventDefinition(distance: 1100.2, displayName: "100y Breaststroke", worldRecordSeconds: 49.51, unit: .yards),
        SwimEventDefinition(distance: 1200.2, displayName: "200y Breaststroke", worldRecordSeconds: 106.35, unit: .yards),

        // Butterfly (Yards)
        SwimEventDefinition(distance: 1100.3, displayName: "100y Butterfly", worldRecordSeconds: 42.80, unit: .yards),
        SwimEventDefinition(distance: 1200.3, displayName: "200y Butterfly", worldRecordSeconds: 96.41, unit: .yards),

        // Individual Medley (Yards)
        SwimEventDefinition(distance: 1200.4, displayName: "200y IM", worldRecordSeconds: 96.34, unit: .yards),
        SwimEventDefinition(distance: 1400.4, displayName: "400y IM", worldRecordSeconds: 208.82, unit: .yards)
    ]
    
    // Keep old catalog for backward compatibility
    static let catalog: [SwimEventDefinition] = [
        SwimEventDefinition(distance: 50, displayName: "50m Freestyle", worldRecordSeconds: 20.91),
        SwimEventDefinition(distance: 100, displayName: "100m Freestyle", worldRecordSeconds: 46.86),
        SwimEventDefinition(distance: 200, displayName: "200m Freestyle", worldRecordSeconds: 102.0),
        SwimEventDefinition(distance: 400, displayName: "400m Freestyle", worldRecordSeconds: 220.07),
        SwimEventDefinition(distance: 800, displayName: "800m Freestyle", worldRecordSeconds: 452.35),
        SwimEventDefinition(distance: 1500, displayName: "1500m Freestyle", worldRecordSeconds: 870.95)
    ]

    static func closestMatch(for distance: Double, unit: DistanceUnit = .meters) -> SwimEventDefinition? {
        let candidates = expandedCatalog.filter { $0.unit == unit }
        let pool = candidates.isEmpty ? expandedCatalog : candidates
        return pool.min { lhs, rhs in
            let lhsDiff = abs(lhs.distance - distance)
            let rhsDiff = abs(rhs.distance - distance)
            if lhsDiff == rhsDiff {
                return lhs.unit.sortOrder < rhs.unit.sortOrder
            }
            return lhsDiff < rhsDiff
        }
    }
}

struct SwimEventInput {
    let definition: SwimEventDefinition
    let personalRecordSeconds: TimeInterval
    let recordDate: Date
}

struct SwimEventPerformance: Identifiable {
    let id = UUID()
    let definition: SwimEventDefinition
    let personalRecordSeconds: TimeInterval
    let performanceIndex: Double
    let rank: HunterRank
    let recordDate: Date
    let progressToNextRank: Double
    let timeToNextRank: TimeInterval?

    var displayDistance: String { definition.displayName }

    var personalRecordFormatted: String {
        personalRecordSeconds.formattedTime()
    }

    var worldRecordFormatted: String {
        definition.worldRecordSeconds.formattedTime()
    }
}

// MARK: - Body Composition Inputs
struct BodyCompositionInputs {
    var weight: Double
    var bodyFatPercentage: Double
    var visceralFat: Double
    var subcutaneousFatPercentage: Double
    var muscleMass: Double
    var fatFreeMass: Double
    var bodyWaterPercentage: Double
    var boneMass: Double
    var bmi: Double
    var bmr: Double
    var metabolicAge: Double
    var proteinPercentage: Double
    /// Which values came from Health; the rest are defaults used only for scoring.
    var measured: Set<BodyMeasurement> = []
}

enum BodyMeasurement: Hashable {
    case weight, bodyFat, leanMass, bmi
}

struct HunterStatsInputs {
    let metricsHistory: [SimpleDailyMetrics]
    let bodyComposition: BodyCompositionInputs
    let swimEventPRs: [SwimEventInput]
    let xpState: HunterXPState
    /// True when no swim times were entered and sample times stand in for them.
    var swimTimesAreSamples: Bool = false
}

// MARK: - Helpers
extension TimeInterval {
    func formattedTime() -> String {
        let secondsInt = Int(self.rounded())
        let hours = secondsInt / 3600
        let minutes = (secondsInt % 3600) / 60
        let seconds = secondsInt % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}
