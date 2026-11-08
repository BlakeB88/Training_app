//
//  CNSReadinessView.swift
//  StrainFitnessTracker
//
//  The CNS tab: today's nervous system readiness, what's driving it, and recent trends.
//

import SwiftUI
import Charts

struct CNSReadinessView: View {

    @StateObject private var viewModel = CNSReadinessViewModel()
    @State private var showInfo = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.appBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header
                        scoreSection
                        if !viewModel.hasWatchCheckToday {
                            watchCheckPrompt
                        }
                        if let components = viewModel.components {
                            factorsSection(components)
                        }
                        if viewModel.trend.count >= 2 {
                            trendSection
                        }
                        if viewModel.heartRateRecoveryTrend.count >= 2 {
                            heartRateRecoverySection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 100) // room for the tab bar
                }
                .refreshable { await viewModel.refresh() }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showInfo) { infoSheet }
            .onAppear { viewModel.load() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("CNS Readiness")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.primaryText)
                Text("Readiness for heavy, fast and maximal work")
                    .font(.caption)
                    .foregroundColor(.secondaryText)
            }
            Spacer()
            Button { showInfo = true } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundColor(.secondaryText)
            }
        }
    }

    // MARK: - Score

    private var scoreSection: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .stroke(Color.cardBackground, lineWidth: 14)
                Circle()
                    .trim(from: 0, to: (viewModel.score ?? 0) / 100)
                    .stroke(scoreColor(viewModel.score), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut, value: viewModel.score)
                VStack(spacing: 2) {
                    Text(viewModel.score.map { "\(Int($0.rounded()))" } ?? "--")
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .foregroundColor(.primaryText)
                    Text(viewModel.level?.rawValue ?? "No data yet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(scoreColor(viewModel.score))
                }
            }
            .frame(width: 170, height: 170)
            .frame(maxWidth: .infinity)

            if let level = viewModel.level {
                Text(level.recommendation)
                    .font(.subheadline)
                    .foregroundColor(.primaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            } else {
                Text("Wear your Apple Watch to sleep. The score appears after the next sync.")
                    .font(.subheadline)
                    .foregroundColor(.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            if !viewModel.limitingFactors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(viewModel.limitingFactors, id: \.self) { factor in
                        Label(factor, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.warningOrange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.cardBackground)
                .cornerRadius(12)
            }

            if let note = viewModel.baselineNote {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var watchCheckPrompt: some View {
        HStack(spacing: 12) {
            Image(systemName: "applewatch")
                .font(.title2)
                .foregroundColor(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("Do the morning check on your watch")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primaryText)
                Text("A 10-second tap test and a stand-up heart rate test make the score more accurate. Open Fit Tracker on your watch and tap Morning CNS Check.")
                    .font(.caption)
                    .foregroundColor(.secondaryText)
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .cornerRadius(12)
    }

    // MARK: - Factors

    private func factorsSection(_ c: CNSComponents) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What's Driving It")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.primaryText)
                Text("Compared with your own normal — 60 is a typical day for you")
                    .font(.caption)
                    .foregroundColor(.secondaryText)
            }

            if let s = c.hrvScore {
                factor("Parasympathetic HRV", hrvSubtitle(c), s, "waveform.path.ecg")
            }
            if let s = c.hrvStabilityScore {
                factor("HRV Stability", c.hrvCV.map { String(format: "7-day variation %.1f%%", $0) } ?? "Week-to-week steadiness", s, "chart.line.flattrend.xyaxis")
            }
            if let s = c.restingHRScore {
                factor("Resting Heart Rate", viewModel.todayMetrics?.restingHeartRate.map { "\(Int($0.rounded())) bpm" } ?? "Overnight", s, "heart.fill")
            }
            if let s = c.sleepScore {
                factor("Sleep & Deep Sleep", sleepSubtitle(), s, "bed.double.fill")
            }
            if let s = c.neuralLoadScore {
                factor("High-Intensity Load", c.neuralLoad.map { String(format: "Last 3 days: %.0f", $0) } ?? "Last 3 days", s, "flame.fill")
            }
            if let s = c.temperatureScore {
                factor("Wrist Temperature", "Overnight vs your normal", s, "thermometer.medium")
            }
            if let s = c.watchCheckScore {
                factor("Watch Check", watchCheckSubtitle(), s, "hand.tap.fill")
            }
        }
    }

    private func factor(_ title: String, _ subtitle: String, _ score: Double, _ icon: String) -> some View {
        RecoveryFactorCard(title: title, subtitle: subtitle, score: score, icon: icon, color: scoreColor(score))
    }

    private func hrvSubtitle(_ c: CNSComponents) -> String {
        if c.usedRMSSD, let rmssd = viewModel.today?.rmssd {
            return "RMSSD \(Int(rmssd.rounded())) ms (beat-to-beat)"
        }
        if let sdnn = viewModel.todayMetrics?.hrvAverage {
            return "SDNN \(Int(sdnn.rounded())) ms"
        }
        return "Overnight"
    }

    private func sleepSubtitle() -> String {
        var parts: [String] = []
        if let hours = viewModel.todayMetrics?.sleepDuration {
            parts.append(String(format: "%dh %02dm", Int(hours), Int((hours - Double(Int(hours))) * 60)))
        }
        if let deep = viewModel.today?.deepSleepHours {
            parts.append("\(Int((deep * 60).rounded()))m deep")
        }
        return parts.isEmpty ? "Last night" : parts.joined(separator: " · ")
    }

    private func watchCheckSubtitle() -> String {
        guard let check = viewModel.today?.watchCheck else { return "This morning" }
        var parts: [String] = []
        if let taps = check.tapsPerSecond { parts.append(String(format: "%.1f taps/s", taps)) }
        if let rise = check.orthostaticRise { parts.append("+\(Int(rise.rounded())) bpm standing") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Trends

    private var trendSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Last 14 Days")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.primaryText)
            Chart(viewModel.trend) { point in
                BarMark(
                    x: .value("Day", point.date, unit: .day),
                    y: .value("CNS", point.score)
                )
                .foregroundStyle(scoreColor(point.score))
                .cornerRadius(3)
            }
            .chartYScale(domain: 0...100)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .frame(height: 160)
            .padding(12)
            .background(Color.cardBackground)
            .cornerRadius(12)
        }
    }

    private var heartRateRecoverySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Heart Rate Recovery")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.primaryText)
            Text("How fast your heart rate drops in the minute after a workout. A rising trend means better fitness and autonomic recovery.")
                .font(.caption)
                .foregroundColor(.secondaryText)
            Chart(viewModel.heartRateRecoveryTrend) { point in
                LineMark(x: .value("Day", point.date, unit: .day), y: .value("bpm", point.score))
                    .foregroundStyle(Color.accentBlue)
                PointMark(x: .value("Day", point.date, unit: .day), y: .value("bpm", point.score))
                    .foregroundStyle(Color.accentBlue)
            }
            .frame(height: 140)
            .padding(12)
            .background(Color.cardBackground)
            .cornerRadius(12)
        }
    }

    // MARK: - Info

    private var infoSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Recovery tells you how recovered your body is overall. CNS readiness focuses on your nervous system: how ready you are for heavy lifts, sprints, jumps and other maximal efforts.")
                    Text("It uses:")
                        .font(.headline)
                    Text("• **Parasympathetic HRV.** Beat-to-beat RMSSD from your watch's overnight heartbeat data when available, otherwise Apple's HRV.\n• **HRV stability.** A week of unusually up-and-down HRV is an early sign of overreaching.\n• **Resting heart rate.**\n• **Sleep and deep sleep** compared with your own normal.\n• **High-intensity load.** Strength, HIIT and near-max efforts from the last 3 days count most.\n• **Wrist temperature.** A rise can mean illness or systemic stress.\n• **Watch check (optional).** Tap speed and how much your heart rate rises when you stand.")
                    Text("A typical day for you scores about 60. This is a training guide, not a medical measurement.")
                        .foregroundColor(.secondary)
                }
                .padding()
            }
            .navigationTitle("About CNS Readiness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showInfo = false }
                }
            }
        }
    }

    private func scoreColor(_ score: Double?) -> Color {
        guard let score else { return .secondaryText }
        switch score {
        case AppConstants.Recovery.excellentMin...: return .recoveryZoneGreen
        case AppConstants.Recovery.fairMin...: return .recoveryZoneYellow
        default: return .recoveryZoneRed
        }
    }
}

#Preview {
    CNSReadinessView()
}
