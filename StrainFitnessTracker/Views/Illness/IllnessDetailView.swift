//
//  IllnessDetailView.swift
//  StrainFitnessTracker
//
//  Illness early-warning detail: today's level, which signals are off, and 14 nights
//  of each signal against your normal.
//

import SwiftUI
import Charts

struct IllnessDetailView: View {
    @ObservedObject var viewModel: IllnessRiskViewModel
    @State private var showCheckIn = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                IllnessRiskCard(record: viewModel.today)

                if let note = viewModel.learningNote {
                    Text(note)
                        .font(.system(size: 13))
                        .foregroundColor(.secondaryText)
                }

                if let today = viewModel.today, today.priorDayStrain ?? 0 >= 14 {
                    Label("Yesterday was a hard training day, which can raise overnight heart rate on its own.",
                          systemImage: "figure.run")
                        .font(.system(size: 13))
                        .foregroundColor(.secondaryText)
                }

                symptomSection

                Text("Overnight Signals")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.primaryText)

                ForEach(IllnessSignalKind.allCases, id: \.self) { kind in
                    signalCard(kind)
                }

                Text("This compares your overnight vitals with your own normal. It can't diagnose illness and can be thrown off by alcohol, travel, late meals or your cycle. If you feel unwell, talk to a doctor.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondaryText)
                    .padding(.top, 8)
            }
            .padding(16)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("Health Signal")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await viewModel.refresh() }
        .sheet(isPresented: $showCheckIn) {
            SymptomCheckInView(existing: viewModel.today?.symptoms)
        }
    }

    // MARK: - Symptoms

    private var symptomSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("How You Feel")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.primaryText)
                Spacer()
                Button(viewModel.today?.symptoms == nil ? "Check in" : "Edit") {
                    showCheckIn = true
                }
                .font(.system(size: 14, weight: .semibold))
            }

            if let check = viewModel.today?.symptoms {
                Text(check.feeling.title + (check.reportedSymptoms.isEmpty ? ", no symptoms" : ""))
                    .font(.system(size: 14))
                    .foregroundColor(check.isSickDay ? .warningOrange : .secondaryText)
                if !check.reportedSymptoms.isEmpty {
                    Text(check.reportedSymptoms.map { "\($0.title) (\(severityTitle(check.severity($0))))" }.joined(separator: " · "))
                        .font(.system(size: 13))
                        .foregroundColor(.secondaryText)
                }
                if check.isSickDay, (viewModel.level ?? .normal) == .normal {
                    Text("Your vitals look normal so far. They often change a night or two after symptoms start.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondaryText)
                }
            } else {
                Text("Not logged today. A quick check-in, even on good days, helps tune the warning to you.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondaryText)
            }

            if viewModel.recentSickDays > 0 {
                Text("\(viewModel.recentSickDays) sick day\(viewModel.recentSickDays == 1 ? "" : "s") logged in the last 2 weeks")
                    .font(.system(size: 12))
                    .foregroundColor(.secondaryText)
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .cornerRadius(16)
    }

    private func severityTitle(_ value: Int) -> String {
        switch value {
        case 3: return "severe"
        case 2: return "moderate"
        default: return "mild"
        }
    }

    @ViewBuilder
    private func signalCard(_ kind: IllnessSignalKind) -> some View {
        let points = viewModel.points(for: kind)
        let baseline = viewModel.baseline(for: kind)
        let contributor = viewModel.contributors.first { $0.kind == kind }
        let flagged = (contributor?.z ?? 0) >= IllnessRiskCalculator.flagThreshold

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(kind.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.primaryText)
                Spacer()
                if let latest = viewModel.today?.value(for: kind) {
                    Text(format(latest, kind))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(flagged ? .warningOrange : .primaryText)
                } else {
                    Text("No data")
                        .font(.system(size: 13))
                        .foregroundColor(.secondaryText)
                }
            }

            if let baseline {
                Text("Your normal: \(format(baseline, kind))\(contributor.map { " · \($0.deltaText)" } ?? "")")
                    .font(.system(size: 12))
                    .foregroundColor(.secondaryText)
            }

            if points.count >= 2 {
                Chart {
                    if let baseline {
                        RuleMark(y: .value("Normal", baseline))
                            .foregroundStyle(Color.secondaryText.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    ForEach(points) { point in
                        LineMark(x: .value("Night", point.date, unit: .day), y: .value(kind.title, point.value))
                            .foregroundStyle(Color.recoveryGreen)
                        PointMark(x: .value("Night", point.date, unit: .day), y: .value(kind.title, point.value))
                            .foregroundStyle(Color.recoveryGreen)
                            .symbolSize(18)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .frame(height: 110)
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .cornerRadius(16)
    }

    private func format(_ value: Double, _ kind: IllnessSignalKind) -> String {
        switch kind {
        case .wristTemperature, .respiratoryRate:
            return "\(String(format: "%.1f", value)) \(kind.unit)"
        default:
            return "\(Int(value.rounded())) \(kind.unit)"
        }
    }
}

#Preview {
    NavigationStack {
        IllnessDetailView(viewModel: IllnessRiskViewModel())
    }
}
