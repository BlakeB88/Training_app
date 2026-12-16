//
//  ActivitiesEditorView.swift
//  StrainFitnessTracker
//
//  Expanded, editable list of a day's activities. Lets the user remove a workout that
//  was recorded by accident (and undo that).
//

import SwiftUI
import HealthKit

struct ActivitiesEditorView: View {
    @ObservedObject var viewModel: DashboardViewModel
    /// The day being shown on the dashboard.
    let date: Date
    /// Re-syncs the day so strain and stats reflect the change.
    let onChange: () async -> Void

    @ObservedObject private var store = RemovedWorkoutsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemoval: Activity?
    @State private var isUpdating = false

    /// The day's activities without any just removed (they drop out of the dashboard
    /// data on the next sync, but shouldn't linger here until then).
    private var activities: [Activity] {
        let removedIds = Set(store.removed.map(\.id))
        return viewModel.metrics.activities.filter { !removedIds.contains($0.id) }
    }

    private var removedOnDay: [RemovedWorkout] { store.removed(on: date) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if activities.isEmpty {
                        Text("No activities")
                            .foregroundColor(.secondaryText)
                    }
                    ForEach(activities) { activity in
                        activityRow(activity)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if isRemovable(activity) {
                                    Button(role: .destructive) {
                                        pendingRemoval = activity
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                    }
                } header: {
                    Text(Calendar.current.isDateInToday(date) ? "Today's activities" : "Activities")
                } footer: {
                    Text("Remove a workout that was recorded by accident. It comes off your strain and stats in Fit Tracker but stays in Apple Health.")
                }
                .listRowBackground(Color.cardBackground)

                if !removedOnDay.isEmpty {
                    Section {
                        ForEach(removedOnDay) { removed in
                            removedRow(removed)
                        }
                    } header: {
                        Text("Removed")
                    }
                    .listRowBackground(Color.cardBackground)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
            .navigationTitle(date.formatted(.dateTime.weekday(.wide).month().day()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isUpdating {
                        ProgressView()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                removalTitle,
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { activity in
                Button("Remove Workout", role: .destructive) {
                    remove(activity)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its strain comes off this day. You can restore it from this screen.")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Rows

    private func activityRow(_ activity: Activity) -> some View {
        HStack(spacing: 12) {
            icon(activity.type.icon, color: activity.type.color)

            VStack(alignment: .leading, spacing: 3) {
                Text(name(for: activity))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.primaryText)
                Text("\(activity.formattedDuration) • \(activity.formattedTimeRange)")
                    .font(.system(size: 12))
                    .foregroundColor(.secondaryText)
            }

            Spacer()

            if let strain = activity.strain {
                Text(String(format: "%.1f", strain))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.primaryText)
            }

            if isRemovable(activity) {
                Button {
                    pendingRemoval = activity
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15))
                        .foregroundColor(.recoveryZoneRed)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(name(for: activity))")
            }
        }
        .padding(.vertical, 2)
    }

    private func removedRow(_ removed: RemovedWorkout) -> some View {
        HStack(spacing: 12) {
            icon("xmark", color: .secondaryText)

            VStack(alignment: .leading, spacing: 3) {
                Text(removed.workoutType.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.secondaryText)
                    .strikethrough()
                Text(removed.startDate.formatted(date: .omitted, time: .shortened) + " – " +
                     removed.endDate.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 12))
                    .foregroundColor(.tertiaryText)
            }

            Spacer()

            Button("Restore") {
                store.restore(removed)
                refresh()
            }
            .font(.system(size: 14, weight: .semibold))
            .buttonStyle(.borderless)
            .tint(.accentBlue)
        }
        .padding(.vertical, 2)
    }

    private func icon(_ systemName: String, color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.15))
                .frame(width: 36, height: 36)
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(color)
        }
    }

    // MARK: - Actions

    /// Only workouts can be removed; sleep comes from the night's sleep data.
    private func isRemovable(_ activity: Activity) -> Bool {
        activity.type != .sleep && viewModel.workoutDetails[activity.id] != nil
    }

    private func name(for activity: Activity) -> String {
        if let workout = viewModel.workoutDetails[activity.id] {
            return workout.workoutType.name
        }
        return activity.type.rawValue.capitalized
    }

    private var removalTitle: String {
        guard let activity = pendingRemoval else { return "Remove workout?" }
        return "Remove \(name(for: activity))?"
    }

    private func remove(_ activity: Activity) {
        guard let workout = viewModel.workoutDetails[activity.id] else { return }
        withAnimation { store.remove(workout) }
        pendingRemoval = nil
        refresh()
    }

    private func refresh() {
        Task {
            isUpdating = true
            await onChange()
            isUpdating = false
        }
    }
}
