//
//  IllnessStore.swift
//  StrainFitnessTracker
//
//  Stores illness early-warning records in a JSON file. Kept apart from Core Data so
//  the feature needs no schema migration of existing daily metrics.
//

import Foundation

final class IllnessStore {

    static let shared = IllnessStore()

    /// Posted on the main queue whenever records change.
    static let didChangeNotification = Notification.Name("IllnessStoreDidChange")

    /// Days kept on disk.
    private static let retentionDays = 400

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [Date: IllnessNightRecord]

    init(fileURL: URL? = nil) {
        let url = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("illness_signals.json")
        self.fileURL = url

        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([IllnessNightRecord].self, from: data) {
            records = Dictionary(decoded.map { ($0.date.startOfDay, $0) }, uniquingKeysWith: { _, latest in latest })
        } else {
            records = [:]
        }
    }

    func record(for date: Date) -> IllnessNightRecord? {
        lock.withLock { records[date.startOfDay] }
    }

    /// Records from `start` to `end` inclusive, keyed by start of day.
    func records(from start: Date, to end: Date) -> [Date: IllnessNightRecord] {
        let first = start.startOfDay, last = end.startOfDay
        return lock.withLock { records.filter { $0.key >= first && $0.key <= last } }
    }

    /// The most recent night that has a score.
    func latestScored() -> IllnessNightRecord? {
        lock.withLock { records.values.filter { $0.score != nil }.max { $0.date < $1.date } }
    }

    /// Reads, changes and saves one day's record.
    func update(_ date: Date, _ change: (inout IllnessNightRecord) -> Void) {
        let day = date.startOfDay
        lock.withLock {
            var record = records[day] ?? IllnessNightRecord(date: day)
            change(&record)
            records[day] = record
        }
        save()
    }

    func deleteAll() {
        lock.withLock { records = [:] }
        save()
    }

    private func save() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.retentionDays, to: Date().startOfDay)!
        let snapshot: [IllnessNightRecord] = lock.withLock {
            records = records.filter { $0.key >= cutoff }
            return records.values.sorted { $0.date < $1.date }
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch {
            print("❌ IllnessStore save failed: \(error.localizedDescription)")
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }
}
