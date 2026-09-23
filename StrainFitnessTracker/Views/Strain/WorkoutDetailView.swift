//
//  WorkoutDetailView.swift
//  StrainFitnessTracker
//
//  Detailed workout view matching iOS Health app style
//  Place in: StrainFitnessTracker/Views/Strain/
//

import SwiftUI
import HealthKit
import Charts

struct WorkoutDetailView: View {
    let workout: WorkoutSummary
    @State private var heartRateData: [HeartRatePoint] = []
    @State private var isLoadingHeartRate = true
    @State private var showFatBurnDetail = false
    @State private var selectedHRTimestamp: Date? = nil
    // Typical time-in-zone band (fraction of total duration) per zone, derived from
    // the user's recent workouts of the same type. Empty until history loads.
    @State private var typicalZoneRanges: [Int: (low: Double, high: Double)] = [:]
    @State private var typicalSampleCount = 0
    @Environment(\.dismiss) var dismiss

    /// Cached typical-zone-range result per workout type, shared across all
    /// WorkoutDetailView instances for the process lifetime. Computing this requires
    /// fetching heart-rate samples for up to 12 historical workouts, so it's worth
    /// avoiding a full recompute every time a workout of the same type is opened.
    private static var typicalZoneRangeCache: [HKWorkoutActivityType: (ranges: [Int: (low: Double, high: Double)], sampleCount: Int)] = [:]

    // Use the user's profile max HR (set in ProfileSetupView) for accurate zone boundaries
    @AppStorage("maxHeartRate") private var storedMaxHR: Int = 190
    @AppStorage("restingHeartRate") private var storedRestingHR: Int = 60

    private var profileMaxHR: Double { Double(storedMaxHR) }
    private var profileRestingHR: Double { Double(storedRestingHR) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerSection
                primaryMetricsSection
                heartRateSection
                zoneDetailSection
                fatBurnedSection
                workoutMETsSection
                secondaryMetricsSection
                detailsSection
                if workout.workoutType == .swimming {
                    swimmingMetricsSection
                }
            }
        }
        .background(Color.appBackground)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 2) {
                    Text(workoutName(workout.workoutType))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primaryText)

                    Text(workout.startDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.system(size: 12))
                        .foregroundColor(.secondaryText)
                }
            }
        }
        .onAppear {
            print("📊 WorkoutDetailView appeared")
            print("  Workout ID: \(workout.id)")
            print("  Average HR: \(workout.averageHeartRate ?? 0)")
            print("  Max HR: \(workout.maxHeartRate ?? 0)")
            print("  Calories: \(workout.calories)")
            print("  Distance: \(workout.distance ?? 0)")
        }
        .task {
            await loadHeartRateData()
        }
        .task {
            await loadTypicalZoneRanges()
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(workoutColor(workout.workoutType).opacity(0.15))
                    .frame(width: 80, height: 80)
                Image(systemName: workoutIcon(workout.workoutType))
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(workoutColor(workout.workoutType))
            }
            VStack(spacing: 4) {
                Text(timeRange)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.primaryText)
                Text(workout.startDate.formatted(date: .complete, time: .omitted))
                    .font(.system(size: 14))
                    .foregroundColor(.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(Color.cardBackground)
    }

    // MARK: - Primary Metrics Section

    private var primaryMetricsSection: some View {
        LazyVGrid(columns: [
            GridItem(.flexible()),
            GridItem(.flexible()),
            GridItem(.flexible())
        ], spacing: 12) {
            PrimaryMetricCard(
                title: "Duration",
                value: formatDuration(workout.duration),
                icon: "timer",
                color: .blue
            )
            PrimaryMetricCard(
                title: "Calories",
                value: "\(Int(workout.calories))",
                subtitle: "CAL",
                icon: "flame.fill",
                color: .warningOrange
            )
            if let distance = workout.distance, distance > 0 {
                PrimaryMetricCard(
                    title: "Distance",
                    value: formatDistance(distance),
                    icon: "figure.run",
                    color: .accentBlue
                )
            } else {
                PrimaryMetricCard(
                    title: "Strain",
                    value: String(format: "%.1f", workout.strain),
                    icon: "bolt.fill",
                    color: strainColor(workout.strain)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    // MARK: - Heart Rate Section

    private var heartRateSection: some View {
        let chartYMin = minHeartRate * 0.95
        let chartYMax = maxHeartRate * 1.05
        // Explicit axis dates — generated manually within the workout window.
        let axisStride = TimeInterval(xAxisStrideMinutes * 60)
        var axisValues: [Date] = []
        var tick = workout.startDate
        while tick <= workout.endDate {
            axisValues.append(tick)
            tick = tick.addingTimeInterval(axisStride)
        }

        return VStack(alignment: .leading, spacing: 16) {
            Text("HEART RATE")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            VStack(spacing: 16) {
                if #available(iOS 16.0, *), !heartRateData.isEmpty {
                    // Fixed-height callout — prevents layout shift while dragging
                    Group {
                        if let pt = selectedHRPoint {
                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pt.timestamp.formatted(date: .omitted, time: .shortened))
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondaryText)
                                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                                        Text("\(Int(pt.heartRate))")
                                            .font(.system(size: 22, weight: .bold))
                                            .foregroundColor(zoneColor(pt.zone))
                                        Text("BPM")
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondaryText)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("ZONE")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondaryText)
                                    Text("Z\(pt.zone)")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(zoneColor(pt.zone))
                                }
                            }
                            .padding(.horizontal, 16)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(height: 44)
                    .padding(.top, 4)

                    Chart {
                        // Red gradient area fill beneath the heart rate line
                        ForEach(heartRateData) { pt in
                            AreaMark(
                                x: .value("Time", pt.timestamp),
                                y: .value("BPM", pt.heartRate)
                            )
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color.red.opacity(0.35), Color.clear],
                                    startPoint: .top, endPoint: .bottom
                                )
                            )
                            .interpolationMethod(.linear)
                        }
                        // Single red line following the actual heart rate
                        ForEach(heartRateData) { pt in
                            LineMark(
                                x: .value("Time", pt.timestamp),
                                y: .value("BPM", pt.heartRate)
                            )
                            .foregroundStyle(Color.red)
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                        }
                        // Selection rule marker
                        if let pt = selectedHRPoint {
                            RuleMark(x: .value("Selected", pt.timestamp))
                                .foregroundStyle(Color.white.opacity(0.65))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        }
                    }
                    .chartYScale(domain: chartYMin ... chartYMax)
                    .chartXScale(domain: workout.startDate ... workout.endDate)
                    .chartXAxis {
                        AxisMarks(values: axisValues) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.hour().minute())
                        }
                    }
                    .chartLegend(.hidden)
                    .chartPlotStyle { plot in
                        plot.padding(.trailing, 4)
                    }
                    .chartXSelection(value: $selectedHRTimestamp)
                    .frame(height: 200)
                    .padding(.horizontal, 16)
                }

                // Time-in-zone breakdown bar
                if !heartRateData.isEmpty {
                    zoneBreakdownBar
                }

                // Avg / Max / Min stats
                HStack(spacing: 0) {
                    HeartRateStat(
                        title: "Average",
                        value: "\(Int(workout.averageHeartRate ?? 0))",
                        subtitle: "BPM"
                    )
                    Divider().frame(height: 40)
                    HeartRateStat(
                        title: "Max",
                        value: "\(Int(workout.maxHeartRate ?? 0))",
                        subtitle: "BPM"
                    )
                    Divider().frame(height: 40)
                    HeartRateStat(
                        title: "Min",
                        value: "\(Int(minHeartRate))",
                        subtitle: "BPM"
                    )
                }
                .padding(.horizontal, 16)

                Divider().padding(.horizontal, 16)

                zoneInfoGrid
            }
            .padding(.vertical, 16)
            .background(Color.cardBackground)
            .cornerRadius(16)
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
    }

    private var zoneInfoGrid: some View {
        let zones: [(zone: Int, name: String, pctLow: Double, pctHigh: Double?)] = [
            (1, "Recovery",  0.00, 0.60),
            (2, "Aerobic",   0.60, 0.70),
            (3, "Tempo",     0.70, 0.80),
            (4, "Threshold", 0.80, 0.90),
            (5, "VO2 Max",   0.90, nil),
        ]

        return VStack(alignment: .leading, spacing: 6) {
            Text("ZONE GUIDE")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            ForEach(zones, id: \.zone) { entry in
                HStack(spacing: 10) {
                    Circle()
                        .fill(zoneColor(entry.zone))
                        .frame(width: 8, height: 8)
                    Text("Z\(entry.zone)  \(entry.name)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primaryText)
                    Spacer()
                    let lo = zoneLowerBound(entry.pctLow)
                    let pctText: String = {
                        if let hi = entry.pctHigh {
                            return "\(Int(entry.pctLow * 100))–\(Int(hi * 100))%"
                        } else {
                            return ">\(Int(entry.pctLow * 100))%"
                        }
                    }()
                    let bpmText: String = {
                        if let hi = entry.pctHigh {
                            let hiVal = zoneLowerBound(hi)
                            return entry.zone == 1 ? "<\(hiVal) bpm" : "\(lo)–\(hiVal) bpm"
                        } else {
                            return ">\(lo) bpm"
                        }
                    }()
                    Text(pctText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondaryText)
                        .frame(width: 52, alignment: .trailing)
                    Text(bpmText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondaryText)
                        .frame(width: 80, alignment: .trailing)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 8)
    }

    private var zoneBreakdownBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(zoneDistribution, id: \.zone) { entry in
                        if entry.percentage > 0.01 {
                            zoneColor(entry.zone)
                                .frame(width: max(geo.size.width * entry.percentage - 2, 0))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .padding(.horizontal, 16)

            HStack(spacing: 12) {
                ForEach(zoneDistribution.filter { $0.percentage > 0.03 }, id: \.zone) { entry in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(zoneColor(entry.zone))
                            .frame(width: 6, height: 6)
                        Text("Z\(entry.zone) \(Int(entry.percentage * 100))%")
                            .font(.system(size: 10))
                            .foregroundColor(.secondaryText)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Zone Detail Section (time-in-zone with typical range)

    private var zoneDetailSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Legend row: typical-range swatch on the left, total duration on the right
            HStack {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(
                            Color.secondaryText,
                            style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5])
                        )
                        .frame(width: 20, height: 20)
                    Text("TYPICAL RANGE")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondaryText)
                        .tracking(0.3)
                }
                Spacer()
                HStack(spacing: 8) {
                    Text("DURATION")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondaryText)
                    Text(formatDuration(workout.duration))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.primaryText)
                }
            }
            .padding(.horizontal, 16)

            // Highest zone first (Z5 → Z1) to match the stacked-effort layout
            ForEach(zoneDistribution.reversed(), id: \.zone) { entry in
                zoneDetailRow(zone: entry.zone, percentage: entry.percentage)
            }

            if typicalSampleCount > 0 {
                Text("Typical range based on your last \(typicalSampleCount) \(workoutName(workout.workoutType).lowercased()) workouts.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondaryText)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 16)
    }

    private func zoneDetailRow(zone: Int, percentage: Double) -> some View {
        let pct = Int((percentage * 100).rounded())
        let pctText = (percentage > 0 && pct < 1) ? "<1%" : "\(pct)%"
        let duration = zoneDurationParts(workout.duration * percentage)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("ZONE \(zone)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.primaryText)
                Text(hrRange(forZone: zone).replacingOccurrences(of: " bpm", with: " BPM"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondaryText)
                Text(pctText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(zoneColor(zone))
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(duration.big)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.primaryText)
                    Text(":\(duration.small)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondaryText)
                }
            }
            zoneTimeBar(zone: zone, percentage: percentage)
                .frame(height: 26)
        }
        .padding(16)
        .background(Color.cardBackground)
        .cornerRadius(16)
        .padding(.horizontal, 16)
    }

    private func zoneTimeBar(zone: Int, percentage: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                // Empty track
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.06))
                // This workout's time in zone
                RoundedRectangle(cornerRadius: 6)
                    .fill(zoneColor(zone))
                    .frame(width: max(w * min(percentage, 1), percentage > 0 ? 6 : 0))
                // Typical-range overlay band from the user's history
                if let tr = typicalZoneRanges[zone] {
                    let lowX = w * min(max(tr.low, 0), 1)
                    let highX = w * min(max(tr.high, 0), 1)
                    let boxW = max(highX - lowX, 3)
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.white.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(
                                    Color.white.opacity(0.55),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                                )
                        )
                        .frame(width: boxW)
                        .offset(x: lowX)
                }
            }
        }
    }

    private func zoneDurationParts(_ seconds: Double) -> (big: String, small: String) {
        let s = max(Int(seconds.rounded()), 0)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return (String(format: "%d:%02d", h, m), String(format: "%02d", sec))
    }

    // MARK: - Fat Burned Section

    private var fatBurnedSection: some View {
        let fatFraction = min(estimatedFatCalories / max(workout.calories, 1), 1.0)

        return VStack(alignment: .leading, spacing: 16) {
            Text("FAT BURNED")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            Button { showFatBurnDetail = true } label: {
                VStack(spacing: 20) {
                    // Stats row
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("TOTAL")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondaryText)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(Int(estimatedFatGrams))")
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundColor(.primaryText)
                                Text("g")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.secondaryText)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Divider().frame(height: 44)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("ACTIVE")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondaryText)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(Int(activeFatGrams))")
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundColor(.primaryText)
                                Text("g")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.secondaryText)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)

                        Divider().frame(height: 44)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("AVG BURNING")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondaryText)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(String(format: "%.1f", avgFatBurnRate))
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundColor(.primaryText)
                                Text("g/min")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.secondaryText)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                    }
                    .padding(.horizontal, 16)

                    // Fat vs Carb bar
                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { geo in
                            HStack(spacing: 2) {
                                Color.orange
                                    .frame(width: geo.size.width * fatFraction)
                                Color(red: 0.2, green: 0.5, blue: 1.0)
                                    .frame(width: max(geo.size.width * (1 - fatFraction) - 2, 0))
                            }
                            .clipShape(Capsule())
                        }
                        .frame(height: 8)
                        HStack(spacing: 16) {
                            HStack(spacing: 4) {
                                Circle().fill(Color.orange).frame(width: 6, height: 6)
                                Text("Fat \(Int(fatFraction * 100))%")
                                    .font(.system(size: 10)).foregroundColor(.secondaryText)
                            }
                            HStack(spacing: 4) {
                                Circle().fill(Color(red: 0.2, green: 0.5, blue: 1.0)).frame(width: 6, height: 6)
                                Text("Carbs \(Int((1 - fatFraction) * 100))%")
                                    .font(.system(size: 10)).foregroundColor(.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11))
                                .foregroundColor(.secondaryText)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.vertical, 16)
                .background(Color.cardBackground)
                .cornerRadius(16)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 16)
        .sheet(isPresented: $showFatBurnDetail) {
            FatBurnDetailView(
                workout: workout,
                timeline: fatBurnTimelineData,
                zoneBreakdown: fatBurnByZone,
                totalFatGrams: estimatedFatGrams,
                activeFatGrams: activeFatGrams,
                avgFatBurnRate: avgFatBurnRate,
                fatFraction: fatFraction
            )
        }
    }

    // MARK: - Workout METs Section

    private var workoutMETsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("WORKOUT METs")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            VStack(spacing: 20) {
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text("\(Int(totalMETs))")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.primaryText)
                        Text("Total METs")
                            .font(.system(size: 12))
                            .foregroundColor(.secondaryText)
                    }
                    .frame(maxWidth: .infinity)

                    Divider().frame(height: 50)

                    VStack(spacing: 4) {
                        Text("\(Int(beneficialMETs))")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.green)
                        Text("Beneficial METs")
                            .font(.system(size: 12))
                            .foregroundColor(.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                }

                // METs timeline bar chart
                if #available(iOS 16.0, *), !metsTimelineData.isEmpty {
                    Chart(metsTimelineData) { point in
                        BarMark(
                            x: .value("Time", point.timestamp),
                            y: .value("METs", point.metValue)
                        )
                        .foregroundStyle(point.isBeneficial ? Color.green.opacity(0.75) : Color.gray.opacity(0.4))
                        .cornerRadius(2)
                    }
                    .chartYScale(domain: 0 ... 20)
                    .chartXScale(domain: workout.startDate ... workout.endDate)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .minute, count: xAxisStrideMinutes)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.hour().minute())
                        }
                    }
                    .chartLegend(.hidden)
                    .frame(height: 120)
                    .padding(.horizontal, 16)

                    HStack(spacing: 16) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.green.opacity(0.75))
                                .frame(width: 10, height: 10)
                            Text("Beneficial (Zone 2+)")
                                .font(.system(size: 10))
                                .foregroundColor(.secondaryText)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.gray.opacity(0.4))
                                .frame(width: 10, height: 10)
                            Text("Recovery (Zone 1)")
                                .font(.system(size: 10))
                                .foregroundColor(.secondaryText)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 16)
            .background(Color.cardBackground)
            .cornerRadius(16)
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
    }

    // MARK: - Secondary Metrics Section

    private var secondaryMetricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("WORKOUT METRICS")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                if let avgHR = workout.averageHeartRate {
                    MetricRow(
                        icon: "heart.fill",
                        title: "Average Heart Rate",
                        value: "\(Int(avgHR)) bpm",
                        color: .red
                    )
                    Divider().padding(.leading, 56)
                }
                if let maxHR = workout.maxHeartRate {
                    MetricRow(
                        icon: "waveform.path.ecg",
                        title: "Max Heart Rate",
                        value: "\(Int(maxHR)) bpm",
                        color: .red
                    )
                    Divider().padding(.leading, 56)
                }
                if let distance = workout.distance, distance > 0 {
                    MetricRow(
                        icon: "location.fill",
                        title: "Distance",
                        value: formatDistance(distance),
                        color: .accentBlue
                    )
                    Divider().padding(.leading, 56)
                }
                MetricRow(
                    icon: "flame.fill",
                    title: "Active Calories",
                    value: "\(Int(workout.calories)) cal",
                    color: .warningOrange
                )
                Divider().padding(.leading, 56)
                MetricRow(
                    icon: "bolt.fill",
                    title: "Strain Score",
                    value: String(format: "%.1f", workout.strain),
                    color: strainColor(workout.strain)
                )
                if let intensity = workout.heartRateIntensity {
                    Divider().padding(.leading, 56)
                    MetricRow(
                        icon: "chart.bar.fill",
                        title: "Heart Rate Intensity",
                        value: String(format: "%.1f", intensity),
                        color: .purple
                    )
                }
            }
            .background(Color.cardBackground)
            .cornerRadius(16)
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
    }

    // MARK: - Details Section

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DETAILS")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                DetailRow(
                    title: "Start Time",
                    value: workout.startDate.formatted(date: .omitted, time: .shortened)
                )
                Divider().padding(.leading, 16)
                DetailRow(
                    title: "End Time",
                    value: workout.endDate.formatted(date: .omitted, time: .shortened)
                )
                Divider().padding(.leading, 16)
                DetailRow(
                    title: "Duration",
                    value: formatDuration(workout.duration)
                )
                Divider().padding(.leading, 16)
                DetailRow(
                    title: "Workout Type",
                    value: workoutName(workout.workoutType)
                )
            }
            .background(Color.cardBackground)
            .cornerRadius(16)
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
        .padding(.bottom, 24)
    }

    // MARK: - Swimming Metrics Section

    private var swimmingMetricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SWIMMING METRICS")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                if let stroke = workout.swimmingStrokeStyle {
                    MetricRow(
                        icon: "figure.pool.swim",
                        title: "Stroke Style",
                        value: strokeName(stroke),
                        color: .accentBlue
                    )
                    Divider().padding(.leading, 56)
                }
                if let laps = workout.lapCount {
                    MetricRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: "Laps",
                        value: "\(laps)",
                        color: .cyan
                    )
                    Divider().padding(.leading, 56)
                }
                if let distance = workout.distance {
                    MetricRow(
                        icon: "ruler",
                        title: "Average Pace",
                        value: formatPace(workout.duration / distance),
                        color: .green
                    )
                }
            }
            .background(Color.cardBackground)
            .cornerRadius(16)
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
        .padding(.bottom, 24)
    }

    // MARK: - Computed Zone Data

    private var heartRateSegments: [(zone: Int, points: [HeartRatePoint])] {
        guard !heartRateData.isEmpty else { return [] }
        var segments: [(zone: Int, points: [HeartRatePoint])] = []
        var currentZone: Int? = nil
        var currentPoints: [HeartRatePoint] = []

        for point in heartRateData {
            if point.zone != currentZone {
                if let z = currentZone, !currentPoints.isEmpty {
                    currentPoints.append(point)
                    segments.append((zone: z, points: currentPoints))
                }
                currentZone = point.zone
                currentPoints = [point]
            } else {
                currentPoints.append(point)
            }
        }
        if let z = currentZone, !currentPoints.isEmpty {
            segments.append((zone: z, points: currentPoints))
        }
        return segments
    }

    private var zoneDistribution: [(zone: Int, percentage: Double)] {
        guard !heartRateData.isEmpty else { return [] }
        let total = Double(heartRateData.count)
        var counts = Array(repeating: 0, count: 5)
        for point in heartRateData {
            counts[min(point.zone - 1, 4)] += 1
        }
        return (1...5).map { zone in
            (zone: zone, percentage: Double(counts[zone - 1]) / total)
        }
    }

    private var estimatedFatCalories: Double {
        guard !heartRateData.isEmpty else { return workout.calories * 0.40 }
        let total = Double(heartRateData.count)
        let weightedFatPct = heartRateData.reduce(0.0) { $0 + fatBurnPercentage(forZone: $1.zone) }
        return workout.calories * (weightedFatPct / total)
    }

    private var estimatedFatGrams: Double { estimatedFatCalories / 9.0 }

    private var activeFatGrams: Double {
        guard !heartRateData.isEmpty else { return estimatedFatGrams * 0.70 }
        let total = Double(heartRateData.count)
        var activeWeightedFat = 0.0
        for point in heartRateData where point.zone >= 2 {
            let zoneCalFraction = 1.0 / total
            activeWeightedFat += workout.calories * zoneCalFraction * fatBurnPercentage(forZone: point.zone)
        }
        return activeWeightedFat / 9.0
    }

    private var avgFatBurnRate: Double {
        let minutes = workout.duration / 60.0
        guard minutes > 0 else { return 0 }
        return estimatedFatGrams / minutes
    }

    private var fatBurnByZone: [ZoneFatData] {
        guard !heartRateData.isEmpty else { return [] }
        let total = Double(heartRateData.count)
        var counts = Array(repeating: 0, count: 5)
        for point in heartRateData { counts[min(point.zone - 1, 4)] += 1 }

        let fatCalsPerZone = (0..<5).map { i -> Double in
            let fraction = Double(counts[i]) / total
            return workout.calories * fraction * fatBurnPercentage(forZone: i + 1)
        }
        let totalFatCals = fatCalsPerZone.reduce(0, +)
        let names = ["Recovery", "Aerobic", "Tempo", "Threshold", "VO2 Max"]

        return (0..<5).compactMap { i -> ZoneFatData? in
            guard fatCalsPerZone[i] > 0.5 else { return nil }
            return ZoneFatData(
                zone: i + 1,
                name: names[i],
                grams: fatCalsPerZone[i] / 9.0,
                percentage: totalFatCals > 0 ? fatCalsPerZone[i] / totalFatCals : 0,
                hrRange: hrRange(forZone: i + 1)
            )
        }
    }

    private var totalMETs: Double {
        guard !heartRateData.isEmpty else { return 0 }
        let minutesPerPoint = workout.duration / Double(heartRateData.count) / 60.0
        return heartRateData.reduce(0.0) { sum, point in
            sum + (1.0 + (point.heartRate / profileMaxHR) * 13.0) * minutesPerPoint
        }
    }

    private var beneficialMETs: Double {
        guard !heartRateData.isEmpty else { return 0 }
        let minutesPerPoint = workout.duration / Double(heartRateData.count) / 60.0
        return heartRateData.filter { $0.zone >= 2 }.reduce(0.0) { sum, point in
            sum + (1.0 + (point.heartRate / profileMaxHR) * 13.0) * minutesPerPoint
        }
    }

    private var metsTimelineData: [METPoint] {
        heartRateData.map { point in
            let met = 1.0 + (point.heartRate / profileMaxHR) * 13.0
            return METPoint(timestamp: point.timestamp, metValue: met, isBeneficial: point.zone >= 2)
        }
    }

    private var fatBurnTimelineData: [FatBurnPoint] {
        guard !heartRateData.isEmpty else { return [] }
        let minutesPerPoint = workout.duration / Double(heartRateData.count) / 60.0
        guard minutesPerPoint > 0 else { return [] }
        let caloriesPerPoint = workout.calories / Double(heartRateData.count)
        return heartRateData.map { point in
            let fatCals = caloriesPerPoint * fatBurnPercentage(forZone: point.zone)
            let fatGramsPerMin = (fatCals / 9.0) / minutesPerPoint
            return FatBurnPoint(
                timestamp: point.timestamp,
                fatGramsPerMin: fatGramsPerMin,
                zone: point.zone,
                heartRate: point.heartRate
            )
        }
    }

    // MARK: - Helper Properties

    private var timeRange: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return "\(formatter.string(from: workout.startDate)) - \(formatter.string(from: workout.endDate))"
    }

    private var minHeartRate: Double {
        heartRateData.map { $0.heartRate }.min() ?? 60
    }

    private var maxHeartRate: Double {
        // Fold in the workout-level peak (the source of the "Max" stat) so the
        // chart's Y-axis always reaches the displayed max, even when the sampled
        // time series never contains that exact peak.
        let sampleMax = heartRateData.map { $0.heartRate }.max() ?? 180
        return max(sampleMax, workout.maxHeartRate ?? sampleMax)
    }

    private var selectedHRPoint: HeartRatePoint? {
        guard let ts = selectedHRTimestamp else { return nil }
        return heartRateData.min(by: {
            abs($0.timestamp.timeIntervalSince(ts)) < abs($1.timestamp.timeIntervalSince(ts))
        })
    }

    // MARK: - Helper Functions

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: return .cyan
        case 2: return .green
        case 3: return .yellow
        case 4: return .orange
        case 5: return .red
        default: return .gray
        }
    }

    /// Lower BPM boundary of a zone, using the Karvonen heart-rate-reserve method
    /// (resting + reserve × %) so zones are personalized to the user's resting HR.
    private func zoneLowerBound(_ pct: Double) -> Int {
        let reserve = max(profileMaxHR - profileRestingHR, 0)
        return Int((profileRestingHR + reserve * pct).rounded())
    }

    private func zoneForHR(_ hr: Double) -> Int {
        let reserve = profileMaxHR - profileRestingHR
        guard reserve > 0 else { return 1 }
        let pct = (hr - profileRestingHR) / reserve
        switch pct {
        case ..<0.60: return 1
        case 0.60 ..< 0.70: return 2
        case 0.70 ..< 0.80: return 3
        case 0.80 ..< 0.90: return 4
        default: return 5
        }
    }

    private func fatBurnPercentage(forZone zone: Int) -> Double {
        switch zone {
        case 1: return 0.65
        case 2: return 0.50
        case 3: return 0.35
        case 4: return 0.20
        case 5: return 0.10
        default: return 0.40
        }
    }

    private func hrRange(forZone zone: Int) -> String {
        let z1 = zoneLowerBound(0.60)
        let z2 = zoneLowerBound(0.70)
        let z3 = zoneLowerBound(0.80)
        let z4 = zoneLowerBound(0.90)
        switch zone {
        case 1: return "<\(z1) bpm"
        case 2: return "\(z1)–\(z2) bpm"
        case 3: return "\(z2)–\(z3) bpm"
        case 4: return "\(z3)–\(z4) bpm"
        default: return ">\(z4) bpm"
        }
    }

    private var xAxisStrideMinutes: Int {
        let minutes = Int(workout.duration / 60)
        switch minutes {
        case ..<20:  return 5
        case 20..<45: return 10
        case 45..<90: return 15
        case 90..<180: return 20
        default: return 30
        }
    }

    // MARK: - Data Loading

    private func loadHeartRateData() async {
        isLoadingHeartRate = true
        do {
            let hrData = try await HealthKitManager.shared.fetchHeartRateData(
                from: workout.startDate,
                to: workout.endDate
            )

            // Downsample to at most 120 points so timestamps stay within the workout window
            let targetCount = min(hrData.count, 120)
            let step = hrData.count > targetCount ? hrData.count / targetCount : 1
            let sampled = stride(from: 0, to: hrData.count, by: step).map { hrData[$0] }

            let interval = sampled.count > 1 ? workout.duration / Double(sampled.count - 1) : 0
            var points: [HeartRatePoint] = []
            var currentTime = workout.startDate
            for hr in sampled {
                let zone = zoneForHR(hr)
                points.append(HeartRatePoint(timestamp: currentTime, heartRate: hr, zone: zone))
                currentTime = currentTime.addingTimeInterval(interval)
            }

            await MainActor.run {
                self.heartRateData = points
                self.isLoadingHeartRate = false
            }
        } catch {
            print("Failed to load heart rate data: \(error)")
            await MainActor.run {
                self.isLoadingHeartRate = false
            }
        }
    }

    /// Derives a "typical" time-in-zone band per zone from the user's recent
    /// workouts of the same activity type, used to draw the typical-range overlay.
    private func loadTypicalZoneRanges() async {
        if let cached = Self.typicalZoneRangeCache[workout.workoutType] {
            await MainActor.run {
                self.typicalZoneRanges = cached.ranges
                self.typicalSampleCount = cached.sampleCount
            }
            return
        }

        do {
            // Look back ~6 months for comparable workouts
            let end = Date()
            let start = Calendar.current.date(byAdding: .day, value: -180, to: end) ?? end
            let workouts = try await HealthKitManager.shared.fetchWorkouts(from: start, to: end)

            let history = workouts
                .filter { $0.workoutActivityType == workout.workoutType }
                // Exclude the workout currently being viewed
                .filter { abs($0.startDate.timeIntervalSince(workout.startDate)) > 60 }
                .sorted { $0.startDate > $1.startDate }
                .prefix(12)

            // Need a few sessions before a "typical" range is meaningful
            guard history.count >= 3 else { return }

            // Fetch heart-rate samples for all historical workouts concurrently
            // instead of one at a time — this was previously up to 12 sequential
            // HealthKit queries.
            let historyRanges = history.map { (start: $0.startDate, end: $0.endDate) }
            let heartRateSamples = await withTaskGroup(of: [Double]?.self) { group in
                for range in historyRanges {
                    group.addTask {
                        try? await HealthKitManager.shared.fetchHeartRateData(
                            from: range.start,
                            to: range.end
                        )
                    }
                }
                var results: [[Double]?] = []
                for await result in group { results.append(result) }
                return results
            }

            // Collect each historical workout's fraction of time spent in each zone
            var fractionsByZone: [Int: [Double]] = [:]
            for case let hr? in heartRateSamples where !hr.isEmpty {
                var counts = Array(repeating: 0, count: 5)
                for bpm in hr { counts[min(zoneForHR(bpm) - 1, 4)] += 1 }
                let total = Double(hr.count)
                for zone in 1...5 {
                    fractionsByZone[zone, default: []].append(Double(counts[zone - 1]) / total)
                }
            }

            // Typical range = interquartile band (25th–75th percentile) per zone
            var ranges: [Int: (low: Double, high: Double)] = [:]
            for zone in 1...5 {
                guard let values = fractionsByZone[zone], values.count >= 3 else { continue }
                let sorted = values.sorted()
                ranges[zone] = (low: percentile(sorted, 0.25), high: percentile(sorted, 0.75))
            }

            guard !ranges.isEmpty else { return }
            let sampleCount = fractionsByZone[1]?.count ?? history.count

            await MainActor.run {
                Self.typicalZoneRangeCache[workout.workoutType] = (ranges, sampleCount)
                self.typicalZoneRanges = ranges
                self.typicalSampleCount = sampleCount
            }
        } catch {
            print("Failed to load typical zone ranges: \(error)")
        }
    }

    /// Linear-interpolated percentile of a pre-sorted array.
    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        guard sorted.count > 1 else { return sorted[0] }
        let idx = p * Double(sorted.count - 1)
        let lo = Int(idx.rounded(.down))
        let hi = Int(idx.rounded(.up))
        if lo == hi { return sorted[lo] }
        let frac = idx - Double(lo)
        return sorted[lo] * (1 - frac) + sorted[hi] * frac
    }

    // MARK: - Formatting Helpers

    private func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }

    private func formatDistance(_ meters: Double) -> String {
        if workout.workoutType == .running || workout.workoutType == .cycling {
            return String(format: "%.2f mi", meters / 1609.344)
        } else {
            return String(format: "%.2f km", meters / 1000.0)
        }
    }

    private func formatPace(_ secondsPerMeter: Double) -> String {
        let secondsPer100m = secondsPerMeter * 100
        let minutes = Int(secondsPer100m) / 60
        let seconds = Int(secondsPer100m) % 60
        return String(format: "%d:%02d /100m", minutes, seconds)
    }

    private func workoutIcon(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "figure.run"
        case .cycling: return "figure.outdoor.cycle"
        case .swimming: return "figure.pool.swim"
        case .walking: return "figure.walk"
        case .hiking: return "figure.hiking"
        case .yoga: return "figure.yoga"
        case .functionalStrengthTraining, .traditionalStrengthTraining:
            return "figure.strengthtraining.traditional"
        case .elliptical: return "figure.elliptical"
        case .rowing: return "figure.rower"
        default: return "figure.mixed.cardio"
        }
    }

    private func workoutName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "Running"
        case .cycling: return "Cycling"
        case .swimming: return "Swimming"
        case .walking: return "Walking"
        case .hiking: return "Hiking"
        case .yoga: return "Yoga"
        case .functionalStrengthTraining: return "Functional Training"
        case .traditionalStrengthTraining: return "Strength Training"
        case .elliptical: return "Elliptical"
        case .rowing: return "Rowing"
        default: return "Workout"
        }
    }

    private func workoutColor(_ type: HKWorkoutActivityType) -> Color {
        switch type {
        case .running: return .orange
        case .cycling: return .green
        case .swimming: return .accentBlue
        case .walking: return .purple
        case .yoga: return .pink
        default: return .blue
        }
    }

    private func strokeName(_ style: HKSwimmingStrokeStyle) -> String {
        switch style {
        case .freestyle: return "Freestyle"
        case .backstroke: return "Backstroke"
        case .breaststroke: return "Breaststroke"
        case .butterfly: return "Butterfly"
        case .mixed: return "Mixed"
        default: return "Unknown"
        }
    }

    private func strainColor(_ strain: Double) -> Color {
        switch strain {
        case 0..<10: return Color(red: 0.2, green: 0.8, blue: 0.2)
        case 10..<14: return Color(red: 0.95, green: 0.7, blue: 0)
        case 14..<18: return Color(red: 1.0, green: 0.5, blue: 0)
        default: return Color(red: 1.0, green: 0.2, blue: 0.2)
        }
    }
}

// MARK: - Supporting Views

struct PrimaryMetricCard: View {
    let title: String
    let value: String
    var subtitle: String = ""
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundColor(color)
            Text(value)
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.primaryText)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondaryText)
            }
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(Color.cardBackground)
        .cornerRadius(12)
    }
}

struct HeartRateStat: View {
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.primaryText)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundColor(.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct MetricRow: View {
    let icon: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(color)
                .frame(width: 32)
            Text(title)
                .font(.system(size: 15))
                .foregroundColor(.primaryText)
            Spacer()
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.secondaryText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct DetailRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 15))
                .foregroundColor(.primaryText)
            Spacer()
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.secondaryText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Data Models

struct HeartRatePoint: Identifiable {
    let id = UUID()
    let timestamp: Date
    let heartRate: Double
    let zone: Int
}

struct METPoint: Identifiable {
    let id = UUID()
    let timestamp: Date
    let metValue: Double
    let isBeneficial: Bool
}

struct ZoneFatData: Identifiable {
    var id: Int { zone }
    let zone: Int
    let name: String
    let grams: Double
    let percentage: Double
    let hrRange: String
}

struct FatBurnPoint: Identifiable {
    let id = UUID()
    let timestamp: Date
    let fatGramsPerMin: Double
    let zone: Int
    let heartRate: Double
}

struct FatBurnSegment: Identifiable {
    let id: Int
    let zone: Int
    let points: [FatBurnPoint]
}

// MARK: - Fat Burn Detail Sheet

struct FatBurnDetailView: View {
    let workout: WorkoutSummary
    let timeline: [FatBurnPoint]
    let zoneBreakdown: [ZoneFatData]
    let totalFatGrams: Double
    let activeFatGrams: Double
    let avgFatBurnRate: Double
    let fatFraction: Double

    @State private var selectedTimestamp: Date? = nil
    // Cached on appear — never recomputed during drag, preventing color flicker
    @State private var cachedSmoothed: [FatBurnPoint] = []
    @State private var cachedSegments: [FatBurnSegment] = []
    @Environment(\.dismiss) var dismiss

    private var selectedPoint: FatBurnPoint? {
        guard let ts = selectedTimestamp else { return nil }
        return timeline.min(by: {
            abs($0.timestamp.timeIntervalSince(ts)) < abs($1.timestamp.timeIntervalSince(ts))
        })
    }

    private func buildSmoothedTimeline() -> [FatBurnPoint] {
        guard timeline.count > 4 else { return timeline }
        let half = 6
        return timeline.enumerated().map { i, point in
            let lo = max(0, i - half)
            let hi = min(timeline.count - 1, i + half)
            let window = timeline[lo...hi]
            let avgRate = window.map(\.fatGramsPerMin).reduce(0, +) / Double(window.count)
            // Keep the actual zone from the raw point — only smooth the Y value, not the color
            return FatBurnPoint(
                timestamp: point.timestamp,
                fatGramsPerMin: avgRate,
                zone: point.zone,
                heartRate: point.heartRate
            )
        }
    }

    private func buildSegments(from smoothed: [FatBurnPoint]) -> [FatBurnSegment] {
        var result: [FatBurnSegment] = []
        var currentZone: Int? = nil
        var currentPoints: [FatBurnPoint] = []
        for point in smoothed {
            if point.zone != currentZone {
                if let z = currentZone, !currentPoints.isEmpty {
                    currentPoints.append(point)
                    result.append(FatBurnSegment(id: result.count, zone: z, points: currentPoints))
                }
                currentZone = point.zone
                currentPoints = [point]
            } else {
                currentPoints.append(point)
            }
        }
        if let z = currentZone, !currentPoints.isEmpty {
            result.append(FatBurnSegment(id: result.count, zone: z, points: currentPoints))
        }
        return result
    }

    private var xAxisStride: Int {
        let minutes = Int(workout.duration / 60)
        switch minutes {
        case ..<20: return 5
        case 20..<45: return 10
        case 45..<90: return 15
        case 90..<180: return 20
        default: return 30
        }
    }

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: return .cyan
        case 2: return .green
        case 3: return .yellow
        case 4: return .orange
        case 5: return .red
        default: return .gray
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    summaryCard
                    chartCard
                    zoneTable
                }
            }
            .background(Color.appBackground)
            .navigationTitle("Fat Burned")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                let smoothed = buildSmoothedTimeline()
                cachedSmoothed = smoothed
                cachedSegments = buildSegments(from: smoothed)
            }
        }
    }

    // Summary card mirrors the tappable card on the main page
    private var summaryCard: some View {
        VStack(spacing: 20) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TOTAL")
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondaryText)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(Int(totalFatGrams))")
                            .font(.system(size: 28, weight: .bold)).foregroundColor(.primaryText)
                        Text("g").font(.system(size: 14, weight: .medium)).foregroundColor(.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider().frame(height: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text("ACTIVE")
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondaryText)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(Int(activeFatGrams))")
                            .font(.system(size: 28, weight: .bold)).foregroundColor(.primaryText)
                        Text("g").font(.system(size: 14, weight: .medium)).foregroundColor(.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)

                Divider().frame(height: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text("AVG BURNING")
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondaryText)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(String(format: "%.1f", avgFatBurnRate))
                            .font(.system(size: 22, weight: .bold)).foregroundColor(.primaryText)
                        Text("g/min").font(.system(size: 12, weight: .medium)).foregroundColor(.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)
            }
            .padding(.horizontal, 16)

            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        Color.orange.frame(width: geo.size.width * fatFraction)
                        Color(red: 0.2, green: 0.5, blue: 1.0)
                            .frame(width: max(geo.size.width * (1 - fatFraction) - 2, 0))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                HStack(spacing: 16) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                        Text("Fat \(Int(fatFraction * 100))%").font(.system(size: 10)).foregroundColor(.secondaryText)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(Color(red: 0.2, green: 0.5, blue: 1.0)).frame(width: 6, height: 6)
                        Text("Carbs \(Int((1 - fatFraction) * 100))%").font(.system(size: 10)).foregroundColor(.secondaryText)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 16)
        .background(Color.cardBackground)
        .cornerRadius(16)
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    // Interactive zone-colored line curve chart
    private var chartCard: some View {
        let smoothed = cachedSmoothed.isEmpty ? timeline : cachedSmoothed
        let segments = cachedSegments
        let maxRate = smoothed.map(\.fatGramsPerMin).max() ?? 1.0

        return VStack(alignment: .leading, spacing: 0) {
            Text("FAT BURN RATE")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondaryText)
                .tracking(0.5)
                .padding(.horizontal, 16)
                .padding(.top, 16)

            // Fixed-height callout area prevents layout shift while dragging
            Group {
                if let pt = selectedPoint {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pt.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 11)).foregroundColor(.secondaryText)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(String(format: "%.2f", pt.fatGramsPerMin))
                                    .font(.system(size: 22, weight: .bold)).foregroundColor(.orange)
                                Text("g/min").font(.system(size: 12)).foregroundColor(.secondaryText)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("HR").font(.system(size: 11)).foregroundColor(.secondaryText)
                            Text("\(Int(pt.heartRate)) bpm")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(zoneColor(pt.zone))
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    Color.clear
                }
            }
            .frame(height: 48)
            .padding(.top, 8)

            Chart {
                // Zone-colored smooth line segments (uses stable cached data)
                ForEach(segments) { segment in
                    ForEach(segment.points) { point in
                        LineMark(
                            x: .value("Time", point.timestamp),
                            y: .value("g/min", point.fatGramsPerMin),
                            series: .value("s", "seg\(segment.id)")
                        )
                        .foregroundStyle(zoneColor(segment.zone))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                    }
                }

                // Subtle area fill using smoothed data
                ForEach(smoothed) { point in
                    AreaMark(
                        x: .value("Time", point.timestamp),
                        y: .value("g/min", point.fatGramsPerMin)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.12), Color.clear],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.catmullRom)
                }

                // Selection rule
                if let pt = selectedPoint {
                    RuleMark(x: .value("Selected", pt.timestamp))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .chartYScale(domain: 0 ... maxRate * 1.15)
            .chartXScale(domain: workout.startDate ... workout.endDate)
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute, count: xAxisStride)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    if let g = value.as(Double.self) {
                        AxisValueLabel {
                            Text(String(format: "%.1f", g)).font(.system(size: 9))
                        }
                    }
                }
            }
            .chartLegend(.hidden)
            .chartXSelection(value: $selectedTimestamp)
            .frame(height: 200)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(Color.cardBackground)
        .cornerRadius(16)
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    // Zone breakdown table
    private var zoneTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ZONE").frame(maxWidth: .infinity, alignment: .leading)
                Text("FAT").frame(width: 44, alignment: .trailing)
                Text("SHARE").frame(width: 44, alignment: .trailing)
                Text("HR RANGE").frame(width: 90, alignment: .trailing)
            }
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(.secondaryText)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().padding(.horizontal, 16)

            ForEach(zoneBreakdown) { data in
                HStack {
                    Text(data.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(zoneColor(data.zone))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%.1fg", data.grams))
                        .font(.system(size: 13, weight: .medium)).foregroundColor(.primaryText)
                        .frame(width: 44, alignment: .trailing)
                    Text("\(Int(data.percentage * 100))%")
                        .font(.system(size: 13)).foregroundColor(.secondaryText)
                        .frame(width: 44, alignment: .trailing)
                    Text(data.hrRange)
                        .font(.system(size: 12)).foregroundColor(.secondaryText)
                        .frame(width: 90, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider().padding(.horizontal, 16)
            }
        }
        .background(Color.cardBackground)
        .cornerRadius(16)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 32)
    }
}

#Preview {
    NavigationStack {
        WorkoutDetailView(workout: WorkoutSummary(
            id: UUID(),
            workoutType: .swimming,
            startDate: Date().addingTimeInterval(-5400),
            endDate: Date(),
            duration: 5400,
            distance: 3175,
            calories: 720,
            averageHeartRate: 141,
            maxHeartRate: 185,
            swimmingStrokeStyle: .freestyle,
            lapCount: 127,
            strain: 10.1,
            heartRateIntensity: 2.5
        ))
    }
}
