import WidgetKit
import SwiftUI


struct StrainComplicationProvider: TimelineProvider {
    // ✅ FIX: Direct UserDefaults access for complications
    private let groupID = "group.com.blake.StrainFitnessTracker"
    
    func placeholder(in context: Context) -> StrainComplicationEntry {
        print("🟡 [Complication] placeholder() called — family: \(context.family)")
        return StrainComplicationEntry(date: Date(), recovery: 75, strain: 60, strainRaw: 12.7, exertion: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (StrainComplicationEntry) -> Void) {
        print("🟡 [Complication] getSnapshot() called — family: \(context.family), isPreview: \(context.isPreview)")
        let entry: StrainComplicationEntry
        if context.isPreview {
            entry = StrainComplicationEntry(date: Date(), recovery: 75, strain: 60, strainRaw: 12.7, exertion: nil)
        } else {
            entry = getCurrentEntry()
        }
        print("🟡 [Complication] getSnapshot() returning: hasData=\(entry.hasData) R=\(entry.recovery ?? -1) S=\(entry.strainRaw ?? -1)")
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StrainComplicationEntry>) -> Void) {
        print("🟡 [Complication] getTimeline() called — family: \(context.family)")
        let now = Date()
        let currentEntry = getCurrentEntry(at: now)
        print("🟡 [Complication] getTimeline() entry: hasData=\(currentEntry.hasData) R=\(currentEntry.recovery ?? -1) S=\(currentEntry.strainRaw ?? -1)")

        // Today's numbers are only today's: at midnight switch to "--" until the new day
        // syncs, rather than showing yesterday's recovery as today's.
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 3600))
        let entries = [currentEntry, noDataEntry(at: midnight)]

        // The watch app reloads the timeline as soon as new data arrives; this is only a
        // fallback in case a delivery is missed.
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 30, to: now)!
        completion(Timeline(entries: entries, policy: .after(min(nextUpdate, midnight))))
    }

    private func getCurrentEntry(at now: Date = Date()) -> StrainComplicationEntry {
        guard let sharedDefaults = UserDefaults(suiteName: groupID) else {
            print("⚠️ [Complication] Failed to access shared UserDefaults")
            return noDataEntry(at: now)
        }

        // Only data synced today counts
        guard let lastUpdate = sharedDefaults.object(forKey: "shared_last_update") as? Date,
              Calendar.current.isDate(lastUpdate, inSameDayAs: now) else {
            print("⚠️ [Complication] No data synced today")
            return noDataEntry(at: now)
        }

        // 0 strain is a real value (nothing done yet today), not missing data
        let strainRaw = sharedDefaults.double(forKey: "shared_strain_raw") // 0–21
        let strainPercent = sharedDefaults.double(forKey: "shared_strain") // 0–100
        // Older iPhone builds don't send the flag; fall back to "recovery above 0"
        let recovery = sharedDefaults.double(forKey: "shared_recovery")
        let hasRecovery = sharedDefaults.object(forKey: "shared_has_recovery") as? Bool ?? (recovery > 0)

        print("📊 [Complication] R=\(hasRecovery ? "\(recovery)" : "--") S_raw=\(strainRaw) (updated \(lastUpdate.formatted(date: .omitted, time: .shortened)))")

        return StrainComplicationEntry(
            date: now,
            recovery: hasRecovery ? Int(recovery.rounded()) : nil,
            strain: Int(strainPercent.rounded()),
            strainRaw: strainRaw,
            exertion: nil
        )
    }

    private func noDataEntry(at date: Date = Date()) -> StrainComplicationEntry {
        StrainComplicationEntry(date: date, recovery: nil, strain: nil, strainRaw: nil, exertion: nil)
    }
}

struct StrainComplicationEntry: TimelineEntry {
    let date: Date
    let recovery: Int?
    let strain: Int?       // 0–100 percentage (used to fill the ring arc)
    let strainRaw: Double? // 0–21 raw value (displayed as text, e.g. "12.7")
    let exertion: Int?

    /// True once today has synced. Recovery can still be nil (no score yet) while
    /// strain is known.
    var hasData: Bool {
        strainRaw != nil || recovery != nil
    }

    var recoveryText: String { recovery.map { "\($0)%" } ?? "--" }
}
