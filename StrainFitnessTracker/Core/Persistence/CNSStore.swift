//
//  CNSStore.swift
//  StrainFitnessTracker
//
//  Stores CNS readiness records in a JSON file. Kept apart from Core Data so the CNS
//  score needs no schema migration of existing daily metrics.
//

import Foundation

final class CNSStore {

    static let shared = CNSStore()

    /// Posted on the main queue whenever records change.
    static let didChangeNotification = Notification.Name("CNSStoreDidChange")

    /// Days kept on disk.
    private static let retentionDays = 400

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [Date: CNSDayRecord]

    init(fileURL: URL? = nil) {
        let url = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cns_readiness.json")
        self.fileURL = url

        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([CNSDayRecord].self, from: data) {
            records = Dictionary(decoded.map { ($0.date.startOfDay, $0) }, uniquingKeysWith: { _, latest in latest })
        } else {
            records = [:]
        }
    }

    func record(for date: Date) -> CNSDayRecord? {
        lock.withLock { records[date.startOfDay] }
    }

    /// Records from `start` to `end` inclusive, keyed by start of day.
    func records(from start: Date, to end: Date) -> [Date: CNSDayRecord] {
        let first = start.startOfDay, last = end.startOfDay
        return lock.withLock { records.filter { $0.key >= first && $0.key <= last } }
    }

    /// The most recent day that has a score.
    func latestScored() -> CNSDayRecord? {
        lock.withLock { records.values.filter { $0.score != nil }.max { $0.date < $1.date } }
    }

    /// All stored watch checks before `date`, oldest first.
    func watchChecks(before date: Date) -> [CNSWatchCheck] {
        let day = date.startOfDay
        return lock.withLock {
            records.values
                .filter { $0.date < day }
                .compactMap(\.watchCheck)
                .sorted { $0.date < $1.date }
        }
    }

    /// Reads, changes and saves one day's record.
    func update(_ date: Date, _ change: (inout CNSDayRecord) -> Void) {
        let day = date.startOfDay
        lock.withLock {
            var record = records[day] ?? CNSDayRecord(date: day)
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
        let snapshot: [CNSDayRecord] = lock.withLock {
            records = records.filter { $0.key >= cutoff }
            return records.values.sorted { $0.date < $1.date }
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch {
            print("❌ CNSStore save failed: \(error.localizedDescription)")
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }
}
