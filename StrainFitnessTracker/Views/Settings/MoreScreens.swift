//
//  MoreScreens.swift
//  StrainFitnessTracker
//
//  Notifications, Help and About screens reached from the More tab.
//

import SwiftUI
import UserNotifications

// MARK: - Notifications

struct NotificationSettingsView: View {
    @State private var status: UNAuthorizationStatus = .notDetermined
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: statusIcon)
                        .foregroundColor(statusColor)
                    Text(statusText)
                }

                switch status {
                case .notDetermined:
                    Button("Allow Notifications") {
                        Task {
                            try? await NotificationService.shared.requestAuthorization()
                            await refresh()
                        }
                    }
                case .denied:
                    Button("Open iPhone Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                default:
                    EmptyView()
                }
            } header: {
                Text("Permission")
            } footer: {
                if status == .denied {
                    Text("Notifications are turned off for Fit Tracker in iPhone Settings.")
                }
            }

            Section {
                notificationRow("Sleep score", "When last night's sleep has synced", "moon.zzz.fill", .sleepBlue)
                notificationRow("Workout complete", "Strain for each new workout", "figure.run", .strainBlue)
            } header: {
                Text("What you'll get")
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    private func notificationRow(_ title: String, _ subtitle: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func refresh() async {
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private var statusText: String {
        switch status {
        case .authorized, .provisional, .ephemeral: return "Notifications are on"
        case .denied: return "Notifications are off"
        default: return "Not set up yet"
        }
    }

    private var statusIcon: String {
        switch status {
        case .authorized, .provisional, .ephemeral: return "checkmark.circle.fill"
        case .denied: return "xmark.circle.fill"
        default: return "bell.badge"
        }
    }

    private var statusColor: Color {
        switch status {
        case .authorized, .provisional, .ephemeral: return .recoveryZoneGreen
        case .denied: return .recoveryZoneRed
        default: return .warningOrange
        }
    }
}

// MARK: - Help

struct HelpView: View {
    var body: some View {
        List {
            Section {
                helpRow(
                    "Recovery",
                    "How ready your body is today, from overnight HRV, resting heart rate, sleep and recent training. 60 is a typical day for you.",
                    "arrow.clockwise.circle.fill", .recoveryGreen
                )
                helpRow(
                    "Strain",
                    "How hard your day was, from 0 to 21, based on time spent at high heart rate.",
                    "bolt.fill", .strainBlue
                )
                helpRow(
                    "CNS Readiness",
                    "How ready your nervous system is for heavy, fast or maximal work. The optional morning check on your watch makes it more accurate.",
                    "bolt.circle.fill", .yellow
                )
                helpRow(
                    "Stress",
                    "Heart rate and HRV compared with your resting baseline through the day, from 0 (calm) to 3 (high).",
                    "heart.fill", .warningOrange
                )
            } header: {
                Text("How the scores work")
            }

            Section {
                helpRow(
                    "Scores show \"--\"",
                    "Wear your Apple Watch to sleep. Scores appear once a night of data has synced, and get more personal after about a week.",
                    "applewatch", .secondaryText
                )
                NavigationLink {
                    PermissionsView()
                } label: {
                    Label("Check Health permissions", systemImage: "lock.shield.fill")
                }
            } header: {
                Text("Troubleshooting")
            }
        }
        .navigationTitle("Help & Support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func helpRow(_ title: String, _ text: String, _ icon: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - About

struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "bolt.heart.fill")
                        .font(.system(size: 44))
                        .foregroundColor(.accentBlue)
                    Text("Fit Tracker")
                        .font(.title2.bold())
                    Text("Strain, recovery and readiness from your Apple Watch.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                LabeledContent("Version", value: version)
                LabeledContent("Data", value: "Stored on this iPhone")
            }

            Section {
                Text("Fit Tracker is a training guide, not a medical device. Scores are estimates and shouldn't be used to diagnose or treat any condition.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Notifications") { NavigationStack { NotificationSettingsView() } }
#Preview("Help") { NavigationStack { HelpView() } }
#Preview("About") { NavigationStack { AboutView() } }
