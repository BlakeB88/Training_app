import SwiftUI
import Combine

struct WatchDashboardView: View {
    @State private var metrics: MetricsSnapshot?
    @State private var hasLoaded = false
    /// Nil when the iPhone had no recovery score for today.
    @State private var recovery: Int?
    /// Strain on the same 0–21 scale the iPhone shows.
    @State private var strainRaw: Double?
    @State private var cnsScore: Int?
    @State private var showCNSCheck = false
    @State private var showSymptomCheck = false

    // 5-minute fallback timer
    private let refreshTimer = Timer.publish(every: 300, on: .main, in: .common).autoconnect()

    private static let groupID = "group.com.blake.StrainFitnessTracker"

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let metrics {
                    Text("Updated \(timeAgo(metrics.lastUpdate))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    WatchMetricCard(
                        title: "Recovery",
                        valueText: recovery.map { "\($0)%" } ?? "--",
                        progress: recovery.map { Double($0) / 100 },
                        icon: "arrow.clockwise.circle.fill",
                        color: .green
                    )

                    WatchMetricCard(
                        title: "Strain",
                        valueText: strainRaw.map { String(format: "%.1f", $0) } ?? "--",
                        progress: strainRaw.map { min($0 / 21, 1) },
                        icon: "bolt.fill",
                        color: .purple
                    )

                    if let cns = cnsScore {
                        WatchMetricCard(
                            title: "CNS Readiness",
                            valueText: "\(cns)",
                            progress: Double(cns) / 100,
                            icon: "bolt.circle.fill",
                            color: .yellow
                        )
                    }

                    if let exertion = metrics.exertionPercentage {
                        WatchMetricCard(
                            title: "Exertion",
                            valueText: "\(exertion)%",
                            progress: Double(exertion) / 100,
                            icon: "flame.fill",
                            color: .orange
                        )
                    }

                    cnsCheckButton
                    symptomCheckButton
                    ringSummary
                } else if !hasLoaded {
                    ProgressView()
                        .padding()
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "iphone.and.arrow.forward")
                            .font(.title2)
                            .foregroundColor(.secondary)

                        Text("No Data Yet")
                            .font(.headline)

                        Text("Open Fit Tracker on your iPhone to sync.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)

                        Button("Retry") {
                            WatchConnectivityManager.shared.requestMetrics()
                            loadMetrics()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical)

                    // The morning check works without synced metrics
                    cnsCheckButton
                    symptomCheckButton
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Fit Tracker")
        .sheet(isPresented: $showCNSCheck) {
            NavigationStack { CNSCheckView() }
        }
        .sheet(isPresented: $showSymptomCheck) {
            NavigationStack { SymptomCheckView() }
        }
        .onAppear { loadMetrics() }
        // A push often arrives twice (message + context); reload once per burst
        .onReceive(
            NotificationCenter.default.publisher(for: .watchMetricsDidUpdate)
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
        ) { _ in
            loadMetrics()
        }
        // Fallback: re-read App Group every 5 minutes
        .onReceive(refreshTimer) { _ in loadMetrics() }
    }

    private var cnsCheckButton: some View {
        Button {
            showCNSCheck = true
        } label: {
            Label(
                CNSCheckView.checkedToday ? "Redo CNS Check" : "Morning CNS Check",
                systemImage: "hand.tap.fill"
            )
            .font(.caption)
        }
        .tint(.yellow)
    }

    private var symptomCheckButton: some View {
        Button {
            showSymptomCheck = true
        } label: {
            Label(
                SymptomCheckView.checkedToday ? "Update How You Feel" : "How Do You Feel?",
                systemImage: "stethoscope"
            )
            .font(.caption)
        }
        .tint(.teal)
    }

    /// Recovery (outer) and strain (inner) rings, with tracks so empty rings still show.
    private var ringSummary: some View {
        ZStack {
            Circle()
                .stroke(Color.green.opacity(0.2), lineWidth: 12)
            Circle()
                .trim(from: 0, to: CGFloat(recovery ?? 0) / 100)
                .stroke(
                    LinearGradient(colors: [.cyan, .green], startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: 12, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Group {
                Circle()
                    .stroke(Color.purple.opacity(0.2), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: CGFloat(min((strainRaw ?? 0) / 21, 1)))
                    .stroke(
                        LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
            .padding(16)

            VStack(spacing: 2) {
                Text(strainRaw.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Strain")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .frame(height: 120)
        .padding(.vertical, 8)
    }

    private func loadMetrics() {
        defer { hasLoaded = true }
        guard let shared = UserDefaults(suiteName: Self.groupID) else {
            print("❌ [Watch] App Group not accessible")
            return
        }

        metrics = DataSharingManager.shared.getLatestMetrics()

        // Older iPhone builds don't send the flag; treat that as having a score
        let hasRecovery = shared.object(forKey: "shared_has_recovery") as? Bool ?? true
        recovery = metrics != nil && hasRecovery ? metrics?.recoveryPercentage : nil
        strainRaw = shared.object(forKey: "shared_strain_raw") != nil
            ? shared.double(forKey: "shared_strain_raw")
            : nil

        // CNS score is only shown on the day it was scored
        if let cnsDate = shared.object(forKey: "shared_cns_date") as? Date,
           Calendar.current.isDateInToday(cnsDate),
           shared.object(forKey: "shared_cns") != nil {
            cnsScore = Int(shared.double(forKey: "shared_cns").rounded())
        } else {
            cnsScore = nil
        }
    }

    private func timeAgo(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)

        if interval < 60 {
            return "just now"
        } else if interval < 3600 {
            return "\(Int(interval / 60))m ago"
        } else if interval < 86400 {
            return "\(Int(interval / 3600))h ago"
        } else {
            return "\(Int(interval / 86400))d ago"
        }
    }
}

struct WatchMetricCard: View {
    let title: String
    let valueText: String
    /// 0–1, or nil when there's no value.
    let progress: Double?
    let icon: String
    let color: Color

    var body: some View {
        HStack {
            Image(systemName: icon)
                .font(.title2)
                .foregroundColor(color)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text(valueText)
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundColor(progress == nil ? .secondary : color)
            }

            Spacer()

            ZStack {
                Circle()
                    .stroke(Color.gray.opacity(0.3), lineWidth: 4)

                Circle()
                    .trim(from: 0, to: CGFloat(progress ?? 0))
                    .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 32, height: 32)
        }
        .padding()
        .background(Color.gray.opacity(0.1))
        .cornerRadius(12)
    }
}

#Preview {
    NavigationStack { WatchDashboardView() }
}
