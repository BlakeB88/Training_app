//
//  IllnessBanner.swift
//  StrainFitnessTracker
//
//  Short notice shown on Recovery and CNS when the illness warning is up for that day,
//  so a low score isn't read as "train through it".
//

import SwiftUI

struct IllnessBanner: View {
    let date: Date
    @State private var record: IllnessNightRecord?

    var body: some View {
        Group {
            if let record, let level = record.level, level >= .elevated {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: level == .high ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(level == .high ? .recoveryZoneRed : .warningOrange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(level == .high ? "Possible illness" : "Vitals off your normal")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primaryText)
                        Text(detail(record))
                            .font(.system(size: 12))
                            .foregroundColor(.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((level == .high ? Color.recoveryZoneRed : Color.warningOrange).opacity(0.12))
                .cornerRadius(14)
            }
        }
        .onAppear(perform: load)
        .onChange(of: date) { _, _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: IllnessStore.didChangeNotification)) { _ in load() }
    }

    private func load() {
        record = IllnessStore.shared.record(for: date)
    }

    private func detail(_ record: IllnessNightRecord) -> String {
        let signals = (record.contributors ?? []).prefix(2).map { "\($0.kind.title) \($0.deltaText)" }.joined(separator: ", ")
        let advice = "Hard training while getting sick tends to make it worse. Keep today easy."
        return signals.isEmpty ? advice : "\(signals). \(advice)"
    }
}
