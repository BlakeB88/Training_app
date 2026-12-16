import SwiftUI

struct SettingsView: View {
    // Defaults match ProfileSetupView so both screens show the same values
    @AppStorage("userAge") private var userAge: Int = 30
    @AppStorage("userWeight") private var userWeight: Double = 70.0
    @AppStorage("userGender") private var userGender: String = "Male"
    @ObservedObject private var syncService = DataSyncService.shared
    @State private var syncMessage: String?

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? "1"))"
    }

    var body: some View {
        Form {
            // Profile Section
            Section {
                NavigationLink {
                    ProfileSetupView()
                } label: {
                    HStack {
                        Image(systemName: "person.circle.fill")
                            .foregroundColor(.blue)
                            .font(.title2)
                        
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Profile")
                                .font(.headline)
                            // Weight is saved in kg; shown in pounds
                            Text("\(userAge) years • \(Int((userWeight * 2.20462).rounded())) lb • \(userGender)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } header: {
                Text("User Profile")
            }
            
            // Permissions Section
            Section {
                NavigationLink {
                    PermissionsView()
                } label: {
                    HStack {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(.green)
                        Text("Health Permissions")
                    }
                }
            } header: {
                Text("Privacy")
            }
            
            // Notifications Section
            Section {
                NavigationLink {
                    NotificationSettingsView()
                } label: {
                    HStack {
                        Image(systemName: "bell.fill")
                            .foregroundColor(.orange)
                        Text("Notifications")
                    }
                }
            } header: {
                Text("Notifications")
            }

            // Data Section
            Section {
                Button {
                    Task {
                        syncMessage = nil
                        let success = await syncService.fullSync(days: 7, forceRefresh: true)
                        syncMessage = success ? "Synced the last 7 days" : "Sync didn't finish. Try again."
                    }
                } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundColor(.blue)
                        Text("Sync Last 7 Days")
                        Spacer()
                        if syncService.isSyncing {
                            ProgressView()
                        }
                    }
                }
                .disabled(syncService.isSyncing)
            } header: {
                Text("Data Management")
            } footer: {
                if let syncMessage {
                    Text(syncMessage)
                }
            }

            // About Section
            Section {
                LabeledContent("Version", value: version)
            } header: {
                Text("About")
            }
        }
        .navigationTitle("Settings")
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
}
