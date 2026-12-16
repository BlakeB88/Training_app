import WatchConnectivity
import SwiftUI
import Combine
import WidgetKit

/// Receives data sent from the Watch app via WatchConnectivity.
/// Currently used for Watch battery level display on the dashboard.
@MainActor
class PhoneConnectivityManager: NSObject, ObservableObject {
    static let shared = PhoneConnectivityManager()

    /// Battery level 0.0–1.0, or -1 if not yet received from Watch.
    @Published var watchBatteryLevel: Float = -1
    @Published var watchIsCharging: Bool = false

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else {
            print("⌚️ WCSession not supported on this device")
            return
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
        print("⌚️ WCSession activating…")
    }

    // MARK: - Send metrics to Watch

    /// Shares today's numbers with the iPhone widget and the watch. Called after every
    /// sync of today, including background syncs, so the watch face doesn't wait for
    /// the dashboard to be opened.
    func pushToday(_ metrics: SimpleDailyMetrics) {
        guard Calendar.current.isDateInToday(metrics.date) else { return }

        let sleepScore = SleepScoreCalculator.score(for: metrics)
        let strainPercentage = min((metrics.strain / 21.0) * 100.0, 100.0)
        DataSharingManager.shared.saveMetrics(recovery: metrics.recovery ?? 0, strain: strainPercentage, exertion: nil)
        if let sleepHours = metrics.sleepDuration, sleepHours > 0 {
            DataSharingManager.shared.saveSleep(sleepHours)
        }
        DataSharingManager.shared.saveSleepScore(sleepScore)
        DataSharingManager.shared.saveStrainRaw(metrics.strain)
        WidgetCenter.shared.reloadAllTimelines()

        sendMetricsToWatch(
            recovery: metrics.recovery,
            strainRaw: metrics.strain,
            sleepScore: sleepScore,
            rank: DataSharingManager.shared.getRank() ?? "E"
        )
    }

    /// Last payload sent, so identical pushes in quick succession (several dashboard
    /// loads at launch) aren't each sent to the watch.
    private var lastPayloadSignature: String?
    private var lastPayloadSent: Date?
    static let hasRecoveryKey = "watch_hasRecovery"
    /// The last values sent as a complication transfer. Those wake the watch app right
    /// away but are limited to ~50 a day, so they're only spent when values change.
    private static let complicationSignatureKey = "watch_lastComplicationSignature"

    func sendMetricsToWatch(recovery: Double?, strainRaw: Double, sleepScore: Double, rank: String) {
        guard WCSession.default.activationState == .activated else {
            print("⌚️ WCSession not activated — cannot send metrics to Watch")
            return
        }

        UserDefaults.standard.set(recovery != nil, forKey: Self.hasRecoveryKey)
        var payload: [String: Any] = [
            "metric_recovery":    recovery ?? 0,
            "metric_hasRecovery": recovery != nil,
            "metric_strainRaw":   strainRaw,
            "metric_sleepScore":  Int(sleepScore.rounded()),
            "metric_rank":        rank
        ]
        if let cns = Self.todayCNSScore() {
            payload["metric_cns"] = cns
        }

        let signature = payload.keys.sorted().map { "\($0)=\(payload[$0]!)" }.joined(separator: "&")
        if signature == lastPayloadSignature, let sent = lastPayloadSent, Date().timeIntervalSince(sent) < 30 {
            return
        }
        lastPayloadSignature = signature
        lastPayloadSent = Date()

        // updateApplicationContext delivers even when Watch isn't reachable, but the
        // watch may hold it until its app next runs
        do {
            try WCSession.default.updateApplicationContext(payload)
            print("⌚️ Sent metrics context to Watch — R:\(recovery.map { "\(Int($0))%" } ?? "--") S:\(String(format:"%.1f",strainRaw)) rank:\(rank)")
        } catch {
            print("⌚️ updateApplicationContext failed: \(error)")
        }

        // With the complication on the active watch face, this wakes the watch app in
        // the background right away so the face updates without opening anything
        let defaults = UserDefaults.standard
        if WCSession.default.isComplicationEnabled,
           WCSession.default.remainingComplicationUserInfoTransfers > 0,
           signature != defaults.string(forKey: Self.complicationSignatureKey) {
            WCSession.default.transferCurrentComplicationUserInfo(payload)
            defaults.set(signature, forKey: Self.complicationSignatureKey)
            print("⌚️ Sent complication update (\(WCSession.default.remainingComplicationUserInfoTransfers) left today)")
        }

        // Also fire a real-time message if Watch is reachable (foreground)
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: { err in
                print("⌚️ sendMessage failed: \(err)")
            })
        }
    }

    /// Pushes an updated CNS score on its own, e.g. right after a watch check is scored.
    func sendCNSToWatch(_ score: Double) {
        guard WCSession.default.activationState == .activated else { return }
        var context = WCSession.default.applicationContext
        context["metric_cns"] = score
        try? WCSession.default.updateApplicationContext(context)
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(["metric_cns": score], replyHandler: nil, errorHandler: nil)
        }
    }

    /// Lets queued background work (a HealthKit wake-up) finish sending before iOS
    /// suspends the app again.
    func waitForPendingTransfers(timeout: TimeInterval = 10) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !WCSession.default.outstandingUserInfoTransfers.isEmpty, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Today's CNS score, or nil when today isn't scored yet.
    static func todayCNSScore() -> Double? {
        CNSStore.shared.record(for: Date())?.score
    }

    // MARK: - Helpers

    private func applyContext(_ dict: [String: Any]) {
        if let level = dict["watchBattery"] as? Float {
            watchBatteryLevel = level
            print("⌚️ Watch battery updated: \(Int(level * 100))%")
        }
        if let charging = dict["watchCharging"] as? Bool {
            watchIsCharging = charging
        }
    }

    // MARK: - Formatted display

    var watchBatteryText: String {
        guard watchBatteryLevel >= 0 else { return "--" }
        return "\(Int(watchBatteryLevel * 100))%"
    }

    var watchBatteryColor: Color {
        guard watchBatteryLevel >= 0 else { return .secondary }
        if watchIsCharging { return .green }
        if watchBatteryLevel > 0.5 { return .green }
        if watchBatteryLevel > 0.2 { return .yellow }
        return .red
    }
}

// MARK: - WCSessionDelegate

extension PhoneConnectivityManager: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith state: WCSessionActivationState,
        error: Error?
    ) {
        print("⌚️ WCSession activated: \(state.rawValue), error: \(error?.localizedDescription ?? "none")")
        // Pull latest context immediately after activation
        Task { @MainActor in
            applyContext(session.receivedApplicationContext)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Re-activate after Watch switch
        WCSession.default.activate()
    }

    // Real-time message — no reply expected (battery updates from Watch)
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let check = CNSWatchCheck(payload: message)
        let symptoms = IllnessSymptomCheck(payload: message)
        Task { @MainActor in
            if let check {
                DataSyncService.shared.applyWatchCNSCheck(check)
            } else if let symptoms {
                DataSyncService.shared.applySymptomCheck(symptoms)
            } else {
                applyContext(message)
            }
        }
    }

    // Real-time message WITH reply — Watch is requesting a metrics push
    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        Task { @MainActor in
            applyContext(message) // handle battery keys if present

            guard message["requestMetrics"] != nil else {
                replyHandler([:])
                return
            }

            let recovery  = Double(DataSharingManager.shared.getRecovery() ?? 0)
            let strainRaw = DataSharingManager.shared.getStrainRaw()   ?? 0
            let sleepScore = DataSharingManager.shared.getSleepScore() ?? 0
            let rank       = DataSharingManager.shared.getRank()       ?? "E"

            let hasRecovery = UserDefaults.standard.object(forKey: Self.hasRecoveryKey) as? Bool ?? true
            var response: [String: Any] = [
                "metric_recovery":   recovery,
                "metric_hasRecovery": hasRecovery,
                "metric_strainRaw":  strainRaw,
                "metric_sleepScore": sleepScore,
                "metric_rank":       rank
            ]
            if let cns = Self.todayCNSScore() {
                response["metric_cns"] = cns
            }
            print("⌚️ Replying to Watch metrics request — R:\(Int(recovery))% S:\(String(format:"%.1f",strainRaw)) rank:\(rank)")
            replyHandler(response)
        }
    }

    // Queued transfer — the watch sends CNS morning checks this way so none are lost
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let symptoms = IllnessSymptomCheck(payload: userInfo) {
            // Keyed by day, so the message and its queued copy just overwrite each other
            Task { @MainActor in DataSyncService.shared.applySymptomCheck(symptoms) }
            return
        }
        guard let check = CNSWatchCheck(payload: userInfo) else { return }
        Task { @MainActor in
            DataSyncService.shared.applyWatchCNSCheck(check)
        }
    }

    // Background context (Watch app sent while iPhone wasn't reachable)
    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        Task { @MainActor in applyContext(applicationContext) }
    }
}
