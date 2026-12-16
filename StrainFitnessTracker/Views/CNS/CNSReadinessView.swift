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
                        IllnessBanner(date: Date())
                        if let check = viewModel.today?.watchCheck {
                            CNSWatchCheckCard(
                                check: check,
                                checkScore: viewModel.components?.watchCheckScore,
                                previousChecks: viewModel.previousWatchChecks.count,
                                checksNeeded: CNSReadinessViewModel.watchChecksNeeded,
                                typicalTapsPerSecond: viewModel.typicalTapsPerSecond,
                                typicalRise: viewModel.typicalOrthostaticRise
                            )
                        } else {
                            watchCheckPrompt
                        }
                        if let components = viewModel.components, viewModel.score != nil {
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
                    .padding(.bottom, 8)
                }
                .refreshable { await viewModel.refresh() }

                // Scrolled content fades out under the status bar instead of
                // running into the clock (this screen hides the navigation bar)
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        Color.appBackground
                            .frame(height: geometry.safeAreaInsets.top)
                        LinearGradient(
                            colors: [Color.appBackground, Color.appBackground.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 16)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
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
            CNSBodyGauge(score: viewModel.score, color: scoreColor(viewModel.score))
                .frame(height: 340)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity)

            Text(viewModel.level?.rawValue.uppercased() ?? "NO DATA YET")
                .font(.system(size: 15, weight: .bold))
                .tracking(2)
                .foregroundColor(scoreColor(viewModel.score))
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
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - Watch Check Card

/// Shows that this morning's watch check reached the phone, with its results next to
/// your usual values.
struct CNSWatchCheckCard: View {
    let check: CNSWatchCheck
    /// Nil until there are enough earlier checks to compare against.
    let checkScore: Double?
    let previousChecks: Int
    let checksNeeded: Int
    let typicalTapsPerSecond: Double?
    let typicalRise: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundColor(.recoveryZoneGreen)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watch Check Received")
                        .font(.headline)
                        .foregroundColor(.primaryText)
                    Text("Today at \(check.date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundColor(.secondaryText)
                }
                Spacer()
                Image(systemName: "applewatch")
                    .font(.title3)
                    .foregroundColor(.yellow)
            }

            HStack(spacing: 10) {
                stat(
                    title: "Tap Speed",
                    value: check.tapsPerSecond.map { String(format: "%.1f/s", $0) },
                    typical: typicalTapsPerSecond.map { String(format: "usual %.1f/s", $0) }
                )
                stat(
                    title: "Lying HR",
                    value: check.supineHeartRate.map { "\(Int($0.rounded())) bpm" },
                    typical: nil
                )
                stat(
                    title: "Stand Rise",
                    value: check.orthostaticRise.map { "+\(Int($0.rounded())) bpm" },
                    typical: typicalRise.map { "usual +\(Int($0.rounded()))" }
                )
            }

            Divider().background(Color.secondaryText.opacity(0.2))

            statusRow
        }
        .padding(16)
        .background(Color.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.recoveryZoneGreen.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(16)
    }

    @ViewBuilder
    private var statusRow: some View {
        if let checkScore {
            HStack(alignment: .firstTextBaseline) {
                Text("Counted in today's score")
                    .font(.caption)
                    .foregroundColor(.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(Int(checkScore.rounded()))")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(color(for: checkScore))
                Text(comparison(for: checkScore))
                    .font(.caption)
                    .foregroundColor(.secondaryText)
                    .lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Building your baseline: \(min(previousChecks, checksNeeded)) of \(checksNeeded) earlier checks. It counts towards the score after that.")
                    .font(.caption)
                    .foregroundColor(.secondaryText)
                ProgressView(value: Double(min(previousChecks, checksNeeded)), total: Double(checksNeeded))
                    .tint(.yellow)
            }
        }
    }

    private func stat(title: String, value: String?, typical: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value ?? "--")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(value == nil ? .secondaryText : .primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(typical ?? (value == nil ? "skipped" : " "))
                .font(.system(size: 10))
                .foregroundColor(.tertiaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondaryCardBackground)
        .cornerRadius(10)
    }

    private func color(for score: Double) -> Color {
        switch score {
        case AppConstants.Recovery.excellentMin...: return .recoveryZoneGreen
        case AppConstants.Recovery.fairMin...: return .recoveryZoneYellow
        default: return .recoveryZoneRed
        }
    }

    /// 60 is a typical check for you.
    private func comparison(for score: Double) -> String {
        switch score {
        case AppConstants.Recovery.excellentMin...: return "better than usual"
        case RecoveryComponents.belowTypicalThreshold...: return "about usual"
        default: return "below usual"
        }
    }
}

#Preview {
    CNSReadinessView()
}

#Preview("Watch check card") {
    VStack(spacing: 16) {
        CNSWatchCheckCard(
            check: CNSWatchCheck(date: Date(), tapsPerSecond: 6.4, supineHeartRate: 54, standingPeakHeartRate: 78),
            checkScore: 68, previousChecks: 9, checksNeeded: 5,
            typicalTapsPerSecond: 6.1, typicalRise: 26
        )
        CNSWatchCheckCard(
            check: CNSWatchCheck(date: Date(), tapsPerSecond: 6.0, supineHeartRate: nil, standingPeakHeartRate: nil),
            checkScore: nil, previousChecks: 2, checksNeeded: 5,
            typicalTapsPerSecond: 5.8, typicalRise: nil
        )
    }
    .padding()
    .background(Color.appBackground)
}
