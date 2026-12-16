//
//  StrainRecoveryChartView.swift
//  StrainFitnessTracker
//
//  Weekly Strain & Recovery trend chart: strain (0–21) on the left axis, recovery (%)
//  on the right, recovery zones shaded behind. Days without data leave a gap.
//

import SwiftUI

struct StrainRecoveryChartView: View {
    let weekData: StrainRecoveryWeekData

    private let plotHeight: CGFloat = 170
    private let axisWidth: CGFloat = 30
    private let maxStrain: Double = 21.0
    @State private var showInfo = false

    /// The day being viewed — the last day in the week.
    private var focusDay: StrainRecoveryWeekData.DayData? { weekData.weekDays.last }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if weekData.weekDays.allSatisfy({ $0.strain == nil && $0.recovery == nil }) {
                Text("Not enough data yet")
                    .font(.subheadline)
                    .foregroundColor(.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: plotHeight)
            } else {
                HStack(alignment: .top, spacing: 6) {
                    axisLabels(["21", "14", "7", "0"], color: .strainBlue, alignment: .trailing)
                    plot
                    axisLabels(["100%", "67%", "34%", "0%"], color: .secondaryText, alignment: .leading)
                }
                dayLabels
            }
        }
        .padding(20)
        .background(Color.cardBackground)
        .cornerRadius(20)
        .alert("Strain & Recovery", isPresented: $showInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Blue shows daily strain (0–21, left axis). Colored dots show recovery (right axis): green 67%+, yellow 34–66%, red below 34%. Gaps are days without data.")
        }
    }

    private var header: some View {
        HStack {
            Text("STRAIN & RECOVERY")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(1)
            Spacer()
            if let day = focusDay {
                HStack(spacing: 10) {
                    legendValue(color: .strainBlue, text: day.strain.map { String(format: "%.1f", $0) } ?? "--")
                    legendValue(color: day.recovery == nil ? .secondaryText : day.recoveryZone.color,
                                text: day.recovery.map { "\(Int($0.rounded()))%" } ?? "--")
                }
            }
            Button { showInfo = true } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 14))
                    .foregroundColor(.secondaryText)
            }
            .buttonStyle(.plain)
        }
    }

    private func legendValue(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.primaryText)
        }
    }

    private func axisLabels(_ labels: [String], color: Color, alignment: Alignment) -> some View {
        ZStack(alignment: .top) {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(color.opacity(0.8))
                    .frame(width: axisWidth, alignment: alignment)
                    .offset(y: plotHeight * CGFloat(index) / 3 - 6)
            }
        }
        .frame(width: axisWidth, height: plotHeight, alignment: .top)
    }

    private var plot: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let count = max(weekData.weekDays.count, 1)
            let step = width / CGFloat(count)
            let x: (Int) -> CGFloat = { step * (CGFloat($0) + 0.5) }
            let strainY: (Double) -> CGFloat = { plotHeight * (1 - CGFloat(min($0, maxStrain) / maxStrain)) }
            let recoveryY: (Double) -> CGFloat = { plotHeight * (1 - CGFloat(min(max($0, 0), 100) / 100)) }

            ZStack(alignment: .topLeading) {
                // Recovery zones
                VStack(spacing: 0) {
                    Color.recoveryZoneGreen.opacity(0.10).frame(height: plotHeight * 0.33)
                    Color.recoveryZoneYellow.opacity(0.10).frame(height: plotHeight * 0.33)
                    Color.recoveryZoneRed.opacity(0.10).frame(height: plotHeight * 0.34)
                }
                .cornerRadius(6)

                // Grid lines at each axis label
                ForEach(0..<4, id: \.self) { index in
                    Rectangle()
                        .fill(Color.chartGrid.opacity(0.4))
                        .frame(width: width, height: 0.5)
                        .offset(y: plotHeight * CGFloat(index) / 3)
                }

                // Highlight the day being viewed
                if count > 0 {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: step * 0.8, height: plotHeight)
                        .offset(x: x(count - 1) - step * 0.4)
                }

                // Lines connect consecutive days that both have values
                segments(values: weekData.weekDays.map(\.strain), x: x, y: strainY)
                    .stroke(Color.strainBlue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                segments(values: weekData.weekDays.map(\.recovery), x: x, y: recoveryY)
                    .stroke(Color.chartSecondaryLine, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(Array(weekData.weekDays.enumerated()), id: \.element.id) { index, day in
                    if let strain = day.strain {
                        dot(color: .strainBlue).position(x: x(index), y: strainY(strain))
                    }
                    if let recovery = day.recovery {
                        dot(color: day.recoveryZone.color).position(x: x(index), y: recoveryY(recovery))
                    }
                }
            }
        }
        .frame(height: plotHeight)
    }

    private var dayLabels: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: axisWidth, height: 1)
            HStack(spacing: 0) {
                ForEach(Array(weekData.weekDays.enumerated()), id: \.element.id) { index, day in
                    let isFocus = index == weekData.weekDays.count - 1
                    Text(day.dayLabel)
                        .font(.system(size: 9, weight: isFocus ? .bold : .regular))
                        .foregroundColor(isFocus ? .primaryText : .tertiaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
            }
            Color.clear.frame(width: axisWidth, height: 1)
        }
    }

    private func dot(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay(Circle().stroke(Color.cardBackground, lineWidth: 2))
    }

    private func segments(values: [Double?], x: (Int) -> CGFloat, y: (Double) -> CGFloat) -> Path {
        var path = Path()
        for index in values.indices.dropFirst() {
            guard let previous = values[index - 1], let current = values[index] else { continue }
            path.move(to: CGPoint(x: x(index - 1), y: y(previous)))
            path.addLine(to: CGPoint(x: x(index), y: y(current)))
        }
        return path
    }
}

// MARK: - Sample Data
extension StrainRecoveryWeekData {
    static var sampleData: StrainRecoveryWeekData {
        let calendar = Calendar.current
        let today = Date()

        let days: [StrainRecoveryWeekData.DayData] = [
            .init(date: calendar.date(byAdding: .day, value: -6, to: today)!, strain: 18.8, recovery: 78),
            .init(date: calendar.date(byAdding: .day, value: -5, to: today)!, strain: 15.6, recovery: 56),
            .init(date: calendar.date(byAdding: .day, value: -4, to: today)!, strain: nil, recovery: nil),
            .init(date: calendar.date(byAdding: .day, value: -3, to: today)!, strain: 8.3, recovery: 47),
            .init(date: calendar.date(byAdding: .day, value: -2, to: today)!, strain: 12.1, recovery: 65),
            .init(date: calendar.date(byAdding: .day, value: -1, to: today)!, strain: 14.5, recovery: 21),
            .init(date: today, strain: 10.2, recovery: 82)
        ]

        return StrainRecoveryWeekData(weekDays: days)
    }
}

// MARK: - Preview
struct StrainRecoveryChartView_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()

            ScrollView {
                StrainRecoveryChartView(weekData: .sampleData)
                    .padding()
            }
        }
    }
}
