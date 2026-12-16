//
//  SymptomCheckView.swift
//  StrainFitnessTrackerWatch Watch App
//
//  Quick symptom check-in: how you feel overall, then tap any symptoms you have.
//  Sent to the iPhone, which stores it next to the night's vitals.
//

import SwiftUI
import WatchKit
import WatchConnectivity

struct SymptomCheckView: View {

    // Must match IllnessFeeling / IllnessSymptom on the iPhone
    private static let feelings: [(value: Int, title: String)] = [
        (0, "Fine"), (1, "A bit off"), (2, "Unwell"), (3, "Sick")
    ]
    private static let symptoms: [(key: String, title: String, icon: String)] = [
        ("soreThroat", "Sore throat", "mouth"),
        ("congestion", "Congestion", "nose"),
        ("cough", "Cough", "wind"),
        ("fatigue", "Fatigue", "battery.25"),
        ("aches", "Body aches", "figure.walk"),
        ("feverish", "Feverish", "thermometer.medium")
    ]

    @Environment(\.dismiss) private var dismiss
    @State private var feeling: Int?
    /// Symptom key → severity (1 mild, 2 moderate). Tapping cycles none → mild → moderate.
    @State private var severities: [String: Int] = [:]
    @State private var sent = false

    var body: some View {
        if sent {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundColor(.green)
                Text("Logged")
                    .font(.headline)
                Button("Done") { dismiss() }
            }
        } else if let feeling {
            symptomList(feeling: feeling)
        } else {
            feelingList
        }
    }

    private var feelingList: some View {
        List {
            Section("How do you feel?") {
                ForEach(Self.feelings, id: \.value) { option in
                    Button(option.title) {
                        if option.value == 0 {
                            send(feeling: 0)
                        } else {
                            feeling = option.value
                        }
                    }
                }
            }
        }
        .navigationTitle("Check-in")
    }

    private func symptomList(feeling: Int) -> some View {
        List {
            Section {
                ForEach(Self.symptoms, id: \.key) { symptom in
                    Button {
                        severities[symptom.key] = ((severities[symptom.key] ?? 0) + 1) % 3
                        WKInterfaceDevice.current().play(.click)
                    } label: {
                        HStack {
                            Label(symptom.title, systemImage: symptom.icon)
                            Spacer()
                            Text(severityText(severities[symptom.key] ?? 0))
                                .font(.caption2)
                                .foregroundColor((severities[symptom.key] ?? 0) > 0 ? .orange : .secondary)
                        }
                    }
                }
            } header: {
                Text("Tap to set: mild, moderate")
            }

            Button("Save") { send(feeling: feeling) }
                .tint(.green)
        }
        .navigationTitle("Symptoms")
    }

    private func severityText(_ value: Int) -> String {
        switch value {
        case 1: return "Mild"
        case 2: return "Moderate"
        default: return "–"
        }
    }

    private func send(feeling: Int) {
        // Keys must match IllnessSymptomCheck on the iPhone
        var payload: [String: Any] = [
            "illnessCheck": true,
            "illnessCheck_date": Date().timeIntervalSince1970,
            "illnessCheck_feeling": feeling
        ]
        for (key, severity) in severities where severity > 0 {
            payload["illnessCheck_\(key)"] = severity
        }

        if WCSession.default.activationState == .activated {
            // Same delivery as the CNS check: immediate when reachable, queued backup always
            if WCSession.default.isReachable {
                WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: nil)
            }
            WCSession.default.transferUserInfo(payload)
        }
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        WKInterfaceDevice.current().play(.success)
        sent = true
    }

    static let lastCheckKey = "illnessCheck_lastDate"

    static var checkedToday: Bool {
        guard let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date else { return false }
        return Calendar.current.isDateInToday(last)
    }
}
