//
//  CNSDashboardCard.swift
//  StrainFitnessTracker
//
//  Tappable dashboard card summarizing CNS readiness; opens the CNS tab.
//

import SwiftUI

struct CNSDashboardCard: View {
    let record: CNSDayRecord?
    let onTap: () -> Void

    private var score: Double? { record?.score }
    private var level: CNSLevel? { score.map(CNSLevel.from) }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CNS READINESS")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondaryText)
                            .tracking(1)

                        HStack(alignment: .bottom, spacing: 8) {
                            Text(score.map { "\(Int($0.rounded()))" } ?? "--")
                                .font(.system(size: 32, weight: .bold))
                                .foregroundColor(color)

                            if let level {
                                HStack(spacing: 4) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10))
                                    Text(level.rawValue)
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundColor(color)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(color.opacity(0.15))
                                .cornerRadius(12)
                            }
                        }
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.secondaryText)
                }

                Text(level?.recommendation ?? "Wear your Apple Watch to sleep to get a score.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let score {
                    ProgressView(value: score, total: 100)
                        .tint(color)
                }

                Divider()
                    .background(Color.secondaryText.opacity(0.2))

                HStack(spacing: 0) {
                    quickStat(title: "HRV", value: record?.components?.hrvScore.map { "\(Int($0.rounded()))" } ?? "--")
                    Spacer()
                    quickStat(title: "3-Day Load", value: score == nil ? "--" : record?.components?.neuralLoad.map { String(format: "%.0f", $0) } ?? "--")
                    Spacer()
                    quickStat(title: "Watch Check", value: record?.watchCheck == nil ? "Not yet" : "Done ✓")
                }
            }
            .padding(16)
            .background(Color.cardBackground)
            .cornerRadius(20)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var color: Color {
        guard let score else { return .secondaryText }
        switch score {
        case AppConstants.Recovery.excellentMin...: return .recoveryZoneGreen
        case AppConstants.Recovery.fairMin...: return .recoveryZoneYellow
        default: return .recoveryZoneRed
        }
    }

    private func quickStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
            Text(value)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.primaryText)
        }
    }
}

#Preview {
    var record = CNSDayRecord(date: Date())
    record.score = 72
    record.components = CNSComponents(hrvScore: 70, neuralLoad: 18)
    return VStack(spacing: 16) {
        CNSDashboardCard(record: record) {}
        CNSDashboardCard(record: nil) {}
    }
    .padding()
    .background(Color.appBackground)
}
