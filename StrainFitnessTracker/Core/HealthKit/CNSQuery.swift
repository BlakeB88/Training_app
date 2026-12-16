//
//  CNSQuery.swift
//  StrainFitnessTracker
//
//  HealthKit reads used only by the CNS readiness score: beat-to-beat RMSSD from
//  heartbeat series, sleeping wrist temperature, heart rate recovery and late caffeine.
//

import Foundation
import HealthKit

final class CNSQuery {

    private let healthStore: HKHealthStore

    init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    // MARK: - RMSSD

    /// Overnight RMSSD (ms): geometric mean of the RMSSD of every heartbeat series Apple
    /// Watch recorded in the window. Nil when no usable series exists (e.g. older watches
    /// or the simulator).
    func fetchOvernightRMSSD(from start: Date, to end: Date) async throws -> Double? {
        let series = try await fetchHeartbeatSeries(from: start, to: end)
        var values: [Double] = []
        for sample in series {
            let beats = try await fetchBeats(for: sample)
            if let value = CNSMath.rmssd(beats: beats) {
                values.append(value)
            }
        }
        return CNSMath.geometricMean(values)
    }

    private func fetchHeartbeatSeries(from start: Date, to end: Date) async throws -> [HKHeartbeatSeriesSample] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKSeriesType.heartbeat(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (samples as? [HKHeartbeatSeriesSample]) ?? [])
                }
            }
            healthStore.execute(query)
        }
    }

    private func fetchBeats(for sample: HKHeartbeatSeriesSample) async throws -> [CNSMath.Beat] {
        try await withCheckedThrowingContinuation { continuation in
            var beats: [CNSMath.Beat] = []
            let query = HKHeartbeatSeriesQuery(heartbeatSeries: sample) { _, time, precededByGap, done, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                beats.append(CNSMath.Beat(time: time, precededByGap: precededByGap))
                if done {
                    continuation.resume(returning: beats)
                }
            }
            healthStore.execute(query)
        }
    }

    // MARK: - Other signals

    /// Sleeping wrist temperature (°C) for the night in the window.
    ///
    /// The watch writes one sample per night, usually after waking. Its start often
    /// falls a little before the first "asleep" sample, so samples starting inside the
    /// window would miss it. Instead this takes samples that overlap a widened window
    /// and keeps the one that overlaps the sleep window most.
    func fetchWristTemperature(from start: Date, to end: Date) async throws -> Double? {
        guard let type = HKQuantityType.quantityType(forIdentifier: .appleSleepingWristTemperature) else { return nil }
        let searchStart = start.addingTimeInterval(-6 * 3600)
        let searchEnd = end.addingTimeInterval(3 * 3600)
        let predicate = HKQuery.predicateForSamples(withStart: searchStart, end: searchEnd, options: [])

        let samples: [HKQuantitySample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples as? [HKQuantitySample] ?? [])
                }
            }
            healthStore.execute(query)
        }

        func overlap(_ sample: HKQuantitySample) -> TimeInterval {
            min(sample.endDate, end).timeIntervalSince(max(sample.startDate, start))
        }
        // A sample that doesn't overlap the sleep window at all belongs to another night,
        // unless it's an instant sample (start == end) inside the widened search window.
        let candidates = samples.filter { overlap($0) > 0 || $0.startDate == $0.endDate }
        guard let best = candidates.max(by: { overlap($0) < overlap($1) }) else {
            if !samples.isEmpty {
                print("  🌡️ Wrist temp: \(samples.count) sample(s) near the night, none overlapping sleep \(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))")
            }
            return nil
        }
        return best.quantity.doubleValue(for: .degreeCelsius())
    }

    /// Latest one-minute heart rate recovery (bpm drop) recorded in the range.
    func fetchHeartRateRecovery(from start: Date, to end: Date) async throws -> Double? {
        try await fetchQuantities(.heartRateRecoveryOneMinute, unit: .count().unitDivided(by: .minute()), from: start, to: end).last
    }

    /// Total caffeine (mg) logged in the range.
    func fetchCaffeine(from start: Date, to end: Date) async throws -> Double? {
        let values = try await fetchQuantities(.dietaryCaffeine, unit: .gramUnit(with: .milli), from: start, to: end)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    private func fetchQuantities(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async throws -> [Double] {
        guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    let values = (samples as? [HKQuantitySample])?.map { $0.quantity.doubleValue(for: unit) } ?? []
                    continuation.resume(returning: values)
                }
            }
            healthStore.execute(query)
        }
    }
}

// MARK: - Math

enum CNSMath {

    struct Beat {
        /// Seconds since the start of the series.
        let time: TimeInterval
        /// True when beats were missed right before this one.
        let precededByGap: Bool
    }

    /// Plausible beat-to-beat interval (30–200 bpm).
    private static let plausibleInterval: ClosedRange<Double> = 0.3...2.0
    /// Intervals that change more than this from the previous one are treated as artifacts.
    private static let maxSuccessiveChange = 0.20
    private static let minimumDifferences = 20
    private static let plausibleRMSSD: ClosedRange<Double> = 5...250

    /// RMSSD (ms) of one heartbeat series, with gaps and artifacts removed.
    static func rmssd(beats: [Beat]) -> Double? {
        guard beats.count > 2 else { return nil }

        // Beat-to-beat intervals; nil marks a break (gap or artifact) in the chain
        var intervals: [Double?] = []
        for (previous, beat) in zip(beats, beats.dropFirst()) {
            let interval = beat.time - previous.time
            if beat.precededByGap || !plausibleInterval.contains(interval) {
                intervals.append(nil)
            } else {
                intervals.append(interval)
            }
        }

        var squaredDifferences: [Double] = []
        for (a, b) in zip(intervals, intervals.dropFirst()) {
            guard let a, let b else { continue }
            guard abs(b - a) / a <= maxSuccessiveChange else { continue }
            let differenceMs = (b - a) * 1000
            squaredDifferences.append(differenceMs * differenceMs)
        }

        guard squaredDifferences.count >= minimumDifferences else { return nil }
        let value = sqrt(squaredDifferences.reduce(0, +) / Double(squaredDifferences.count))
        return plausibleRMSSD.contains(value) ? value : nil
    }

    static func geometricMean(_ values: [Double]) -> Double? {
        let positive = values.filter { $0 > 0 }
        guard !positive.isEmpty else { return nil }
        return exp(positive.map(log).reduce(0, +) / Double(positive.count))
    }
}
