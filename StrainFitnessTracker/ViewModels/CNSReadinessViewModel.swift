//
//  CNSReadinessViewModel.swift
//  StrainFitnessTracker
//

import Foundation
import Combine

@MainActor
final class CNSReadinessViewModel: ObservableObject {

    struct TrendPoint: Identifiable {
        let date: Date
        let score: Double
        var id: Date { date }
    }

    @Published private(set) var today: CNSDayRecord?
    @Published private(set) var todayMetrics: SimpleDailyMetrics?
    @Published private(set) var trend: [TrendPoint] = []
    @Published private(set) var heartRateRecoveryTrend: [TrendPoint] = []
    @Published private(set) var isRefreshing = false
    /// Watch checks before today, oldest first — the baseline today's check is compared with.
    @Published private(set) var previousWatchChecks: [CNSWatchCheck] = []

    private let store = CNSStore.shared
    private let repository = MetricsRepository()
    private var cancellables = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: CNSStore.didChangeNotification)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.load() }
            .store(in: &cancellables)
        load()
    }

    var score: Double? { today?.score }
    var components: CNSComponents? { today?.components }
    var level: CNSLevel? { score.map(CNSLevel.from) }
    var limitingFactors: [String] { components.map(CNSReadinessCalculator.limitingFactors) ?? [] }
    var hasWatchCheckToday: Bool { today?.watchCheck != nil }

    /// Earlier checks needed before the watch check counts towards the score.
    static let watchChecksNeeded = 5

    /// Your usual tap speed from earlier checks.
    var typicalTapsPerSecond: Double? {
        let values = previousWatchChecks.compactMap(\.tapsPerSecond)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Your usual heart rate rise on standing from earlier checks.
    var typicalOrthostaticRise: Double? {
        let values = previousWatchChecks.compactMap(\.orthostaticRise)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Baseline-building notice while there isn't enough history for every signal.
    var baselineNote: String? {
        guard let components, score != nil else { return nil }
        if components.hrvStabilityScore == nil {
            return "Still learning your normal — HRV stability needs about 3 weeks of nights."
        }
        return nil
    }

    func load() {
        let day = Date().startOfDay
        today = store.record(for: day)
        todayMetrics = try? repository.fetchDailyMetrics(for: day)
        previousWatchChecks = store.watchChecks(before: day)

        let start = Calendar.current.date(byAdding: .day, value: -13, to: day)!
        let records = store.records(from: start, to: day).values.sorted { $0.date < $1.date }
        trend = records.compactMap { record in record.score.map { TrendPoint(date: record.date, score: $0) } }

        let hrrStart = Calendar.current.date(byAdding: .day, value: -60, to: day)!
        heartRateRecoveryTrend = store.records(from: hrrStart, to: day).values
            .sorted { $0.date < $1.date }
            .compactMap { record in record.heartRateRecovery.map { TrendPoint(date: record.date, score: $0) } }
    }

    func refresh() async {
        isRefreshing = true
        await DataSyncService.shared.quickSync(forceRefresh: true)
        load()
        isRefreshing = false
    }
}
