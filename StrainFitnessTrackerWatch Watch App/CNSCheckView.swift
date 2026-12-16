//
//  CNSCheckView.swift
//  StrainFitnessTrackerWatch Watch App
//
//  Optional ~2-minute morning check that sharpens the CNS readiness score:
//  1. Tap test — tap as fast as possible for 10 seconds (neuromuscular speed)
//  2. Stand test — lie still for 60 s, then stand for 30 s; the heart rate rise on
//     standing reflects autonomic balance
//  Results are queued to the iPhone, which scores them against your earlier checks.
//

import SwiftUI
import WatchKit
import WatchConnectivity
import Combine

struct CNSCheckView: View {

    private enum Phase {
        case intro
        case tapping
        case tapDone
        case lying
        case standing
        case done
    }

    private static let tapDuration: TimeInterval = 10
    private static let lyingDuration: TimeInterval = 60
    private static let standingDuration: TimeInterval = 30

    @Environment(\.dismiss) private var dismiss
    @StateObject private var heartRate = WatchHeartRateMonitor()

    @State private var phase: Phase = .intro
    @State private var taps = 0
    @State private var phaseStart: Date?
    @State private var remaining: TimeInterval = 0
    @State private var tapsPerSecond: Double?
    @State private var supineHR: Double?
    @State private var standingPeakHR: Double?

    private let ticker = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                switch phase {
                case .intro: intro
                case .tapping: tapping
                case .tapDone: tapDone
                case .lying: heartRatePhase(title: "Lie still", subtitle: "Relax and breathe normally")
                case .standing: heartRatePhase(title: "Stand up now", subtitle: "Stand still, arms by your side")
                case .done: done
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("CNS Check")
        .onReceive(ticker) { _ in tick() }
        .onDisappear { heartRate.stop() }
    }

    // MARK: - Phases

    private var intro: some View {
        VStack(spacing: 8) {
            Image(systemName: "bolt.fill")
                .font(.title2)
                .foregroundColor(.yellow)
            Text("Do this soon after waking, before caffeine.")
                .font(.caption2)
                .multilineTextAlignment(.center)
            Text("1. Tap test (10 s)\n2. Lie down, then stand (90 s)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.leading)
            Button("Start Tap Test") {
                taps = 0
                phaseStart = nil
                remaining = Self.tapDuration
                phase = .tapping
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .foregroundStyle(.black)
        }
    }

    private var tapping: some View {
        VStack(spacing: 6) {
            Text(phaseStart == nil ? "Tap to start" : String(format: "%.0f s", ceil(remaining)))
                .font(.caption)
                .foregroundColor(.secondary)
            Circle()
                .fill(Color.yellow.opacity(0.85))
                .frame(width: 120, height: 120)
                .overlay(
                    Text("\(taps)")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                )
                .contentShape(Circle())
                .onTapGesture {
                    if phaseStart == nil { phaseStart = Date() }
                    taps += 1
                }
        }
    }

    private var tapDone: some View {
        VStack(spacing: 8) {
            Text(String(format: "%.1f taps/s", tapsPerSecond ?? 0))
                .font(.title3.bold())
            Text("Next: lie down with the watch on, then stand when it buzzes.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Start Stand Test") {
                Task {
                    await heartRate.start()
                    phaseStart = Date()
                    remaining = Self.lyingDuration
                    phase = .lying
                }
            }
            .buttonStyle(.borderedProminent)
            Button("Skip & Finish") { finish() }
                .font(.caption)
        }
    }

    private func heartRatePhase(title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.headline)
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 4) {
                Image(systemName: "heart.fill").foregroundColor(.red)
                Text(heartRate.heartRate.map { "\(Int($0))" } ?? "--")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text("bpm").font(.caption2).foregroundColor(.secondary)
            }
            Text(String(format: "%.0f s", ceil(remaining)))
                .font(.caption)
                .foregroundColor(.secondary)
            if let error = heartRate.errorMessage {
                Text(error).font(.caption2).foregroundColor(.orange)
            }
            Button("Cancel") {
                heartRate.stop()
                finish()
            }
            .font(.caption)
        }
    }

    private var done: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title)
                .foregroundColor(.green)
            if let tapsPerSecond {
                Text(String(format: "Taps: %.1f/s", tapsPerSecond)).font(.caption)
            }
            if let supineHR, let standingPeakHR {
                Text("HR rise: +\(Int(standingPeakHR - supineHR)) bpm").font(.caption)
            }
            Text("Sent to iPhone. Your CNS score updates after it syncs.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Timing

    private func tick() {
        guard let start = phaseStart else { return }
        let elapsed = Date().timeIntervalSince(start)

        switch phase {
        case .tapping:
            remaining = max(0, Self.tapDuration - elapsed)
            if remaining == 0 {
                tapsPerSecond = Double(taps) / Self.tapDuration
                phaseStart = nil
                WKInterfaceDevice.current().play(.success)
                phase = .tapDone
            }
        case .lying:
            remaining = max(0, Self.lyingDuration - elapsed)
            if remaining == 0 {
                // Use the last 30 s lying down, once heart rate has settled
                supineHR = heartRate.averageHeartRate(since: start.addingTimeInterval(Self.lyingDuration - 30))
                phaseStart = Date()
                remaining = Self.standingDuration
                WKInterfaceDevice.current().play(.notification)
                phase = .standing
            }
        case .standing:
            remaining = max(0, Self.standingDuration - elapsed)
            if remaining == 0 {
                standingPeakHR = heartRate.peakHeartRate(since: start)
                heartRate.stop()
                WKInterfaceDevice.current().play(.success)
                finish()
            }
        default:
            break
        }
    }

    private func finish() {
        phaseStart = nil
        sendResults()
        phase = .done
    }

    private func sendResults() {
        // Keys must match CNSWatchCheck on the iPhone
        var payload: [String: Any] = [
            "cnsCheck": true,
            "cnsCheck_date": Date().timeIntervalSince1970
        ]
        if let tapsPerSecond { payload["cnsCheck_tapsPerSecond"] = tapsPerSecond }
        if let supineHR, let standingPeakHR {
            payload["cnsCheck_supineHR"] = supineHR
            payload["cnsCheck_standingPeakHR"] = standingPeakHR
        }

        if WCSession.default.activationState == .activated {
            // Send right away when the iPhone is reachable; transferUserInfo is the
            // queued backup that still arrives later if it isn't. The iPhone keys the
            // check by day, so receiving both is harmless.
            if WCSession.default.isReachable {
                WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: nil)
            }
            WCSession.default.transferUserInfo(payload)
        }
        UserDefaults.standard.set(Date(), forKey: CNSCheckView.lastCheckKey)
    }

    static let lastCheckKey = "cnsCheck_lastDate"

    static var checkedToday: Bool {
        guard let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date else { return false }
        return Calendar.current.isDateInToday(last)
    }
}
