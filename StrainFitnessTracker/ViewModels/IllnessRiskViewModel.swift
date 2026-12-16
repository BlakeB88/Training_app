//
//  IllnessRiskViewModel.swift
//  StrainFitnessTracker
//

import Foundation
import Combine

@MainActor
final class IllnessRiskViewModel: ObservableObject {

    struct SignalPoint: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    @Published private(set) var today: IllnessNightRecord?
    /// Last 14 nights, oldest first.
    @Published private(set) var recent: [IllnessNightRecord] = []
    @Published private(set) var isRefreshing = false

    private let store = IllnessStore.shared
    private var cancellables = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: IllnessStore.didChangeNotification)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.load() }
            .store(in: &cancellables)
        load()
    }

    var level: IllnessRiskLevel? { today?.level }
    var contributors: [IllnessContributor] { today?.contributors ?? [] }
    var recentSickDays: Int { recent.filter { $0.symptoms?.isSickDay == true }.count }

    /// Signals the watch can't measure on this device, or that need more nights.
    var learningNote: String? {
        guard let today else { return nil }
        if today.score == nil {
            return "Learning your normal — the warning needs about a week of nights with your watch on."
        }
        if (today.signalsUsed ?? 0) < IllnessSignalKind.allCases.count {
            return "Using \(today.signalsUsed ?? 0) of \(IllnessSignalKind.allCases.count) signals. Wrist temperature and blood oxygen need Apple Watch Series 8 or later."
        }
        return nil
    }

    func points(for kind: IllnessSignalKind) -> [SignalPoint] {
        recent.compactMap { record in record.value(for: kind).map { SignalPoint(date: record.date, value: $0) } }
    }

    /// Typical value for `kind` over the 28 nights before the last two.
    func baseline(for kind: IllnessSignalKind) -> Double? {
        if let contributor = contributors.first(where: { $0.kind == kind }) { return contributor.baseline }
        let day = Date().startOfDay
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: -IllnessRiskCalculator.baselineGapNights, to: day)!
        let start = calendar.date(byAdding: .day, value: -(IllnessRiskCalculator.baselineNights + IllnessRiskCalculator.baselineGapNights), to: day)!
        let values = store.records(from: start, to: end).values
            .filter { $0.date < end }
            .compactMap { $0.value(for: kind) }
        guard values.count >= IllnessRiskCalculator.minimumBaselineNights else { return nil }
        return Stats.mean(values)
    }

    func load() {
        let day = Date().startOfDay
        today = store.record(for: day)
        let start = Calendar.current.date(byAdding: .day, value: -13, to: day)!
        recent = store.records(from: start, to: day).values.sorted { $0.date < $1.date }
    }

    func refresh() async {
        isRefreshing = true
        await DataSyncService.shared.quickSync(forceRefresh: true)
        load()
        isRefreshing = false
    }
}
