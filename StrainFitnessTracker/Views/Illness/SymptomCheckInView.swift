//
//  SymptomCheckInView.swift
//  StrainFitnessTracker
//
//  Quick "how do you feel?" check-in. Saved next to the night's vitals.
//

import SwiftUI

struct SymptomCheckInView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var feeling: IllnessFeeling
    @State private var severities: [IllnessSymptom: Int]

    init(existing: IllnessSymptomCheck? = nil) {
        _feeling = State(initialValue: existing?.feeling ?? .fine)
        _severities = State(initialValue: existing?.severities ?? [:])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("How do you feel today?") {
                    Picker("Overall", selection: $feeling) {
                        ForEach(IllnessFeeling.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    ForEach(IllnessSymptom.allCases) { symptom in
                        VStack(alignment: .leading, spacing: 8) {
                            Label(symptom.title, systemImage: symptom.icon)
                                .font(.system(size: 15, weight: .medium))
                            Picker(symptom.title, selection: binding(for: symptom)) {
                                Text("None").tag(0)
                                Text("Mild").tag(1)
                                Text("Moderate").tag(2)
                                Text("Severe").tag(3)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Symptoms")
                } footer: {
                    Text("Logging how you feel, even on good days, helps the app learn which of your vitals change before you get sick.")
                }
            }
            .navigationTitle("Symptom Check-in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        DataSyncService.shared.applySymptomCheck(
                            IllnessSymptomCheck(feeling: feeling, severities: severities, source: "phone")
                        )
                        dismiss()
                    }
                }
            }
        }
    }

    private func binding(for symptom: IllnessSymptom) -> Binding<Int> {
        Binding(
            get: { severities[symptom] ?? 0 },
            set: { severities[symptom] = $0 }
        )
    }
}

#Preview {
    SymptomCheckInView()
}
