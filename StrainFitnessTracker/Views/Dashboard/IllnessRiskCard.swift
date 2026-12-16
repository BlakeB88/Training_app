//
//  IllnessRiskCard.swift
//  StrainFitnessTracker
//
//  Dashboard card for the illness early-warning; opens the detail view.
//

import SwiftUI

struct IllnessRiskCard: View {
    let record: IllnessNightRecord?

    private var level: IllnessRiskLevel? { record?.level }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HEALTH SIGNAL")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondaryText)
                        .tracking(1)

                    HStack(spacing: 8) {
                        Image(systemName: icon)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(color)
                        Text(level?.rawValue ?? "Learning")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(color)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.secondaryText)
            }

            Text(level?.message ?? "Building your baseline from overnight vitals.")
                .font(.system(size: 13))
                .foregroundColor(.secondaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let symptoms = record?.symptoms {
                Label(
                    symptoms.reportedSymptoms.isEmpty ? "Checked in: \(symptoms.feeling.title)" : "Checked in: \(symptoms.feeling.title), \(symptoms.reportedSymptoms.count) symptom\(symptoms.reportedSymptoms.count == 1 ? "" : "s")",
                    systemImage: "checkmark.circle"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondaryText)
            }

            if let contributors = record?.contributors, !contributors.isEmpty, level != .normal {
                HStack(spacing: 8) {
                    ForEach(contributors.prefix(3), id: \.kind) { contributor in
                        Text("\(contributor.kind.title) \(contributor.deltaText)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(color)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(color.opacity(0.15))
                            .cornerRadius(10)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.cardBackground)
        .cornerRadius(20)
    }

    private var icon: String {
        switch level {
        case .high: return "exclamationmark.triangle.fill"
        case .elevated: return "exclamationmark.circle.fill"
        case .normal: return "checkmark.shield.fill"
        case nil: return "waveform.path.ecg"
        }
    }

    private var color: Color {
        switch level {
        case .high: return .recoveryZoneRed
        case .elevated: return .warningOrange
        case .normal: return .recoveryZoneGreen
        case nil: return .secondaryText
        }
    }
}

#Preview {
    var record = IllnessNightRecord(date: Date())
    record.level = .elevated
    record.score = 55
    record.contributors = [
        IllnessContributor(kind: .restingHR, value: 61, baseline: 54, z: 2.3),
        IllnessContributor(kind: .respiratoryRate, value: 16.2, baseline: 14.6, z: 2.0)
    ]
    return VStack(spacing: 16) {
        IllnessRiskCard(record: record)
        IllnessRiskCard(record: nil)
    }
    .padding()
    .background(Color.appBackground)
}
