//
//  DashboardViewModel.swift - ENHANCED VERSION
//  StrainFitnessTracker
//
//  Now with better time tracking and force refresh capability
//

import Foundation
import Combine
import HealthKit
import WidgetKit

@MainActor
class DashboardViewModel: ObservableObject {
    // MARK: - Published Properties
    @Published var metrics: DailyMetrics
    @Published var weekData: StrainRecoveryWeekData
    @Published var weekSleepData: [SleepWeekEntry] = []
    @Published var detailedMetrics: [HealthMetric] = []
    /// Exactly the 5 metrics that feed the "x/5 in range" Health Monitor score.
    @Published var healthMonitorMetrics: [HealthMetric] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var needsAuthorization: Bool = false
    @Published var workoutDetails: [UUID: WorkoutSummary] = [:]
    @Published var sleepDetails: [UUID: HealthKitManager.SleepData] = [:]
    @Published var todaysSleepData: HealthKitManager.SleepData?
    
    // MARK: - Dependencies
    private let dataSyncService: DataSyncService
    private let repository: MetricsRepository
    private let stressMonitorVM: StressMonitorViewModel
    
    private var cancellables = Set<AnyCancellable>()
    private var hasInitialized = false
    private var displayedDate = Date().startOfDay
    private var lastLoadKey: String?
    private var lastLoadAt: Date?
    
    // MARK: - Initialization
    init(
        dataSyncService: DataSyncService,
        repository: MetricsRepository,
        stressMonitorVM: StressMonitorViewModel
    ) {
        self.dataSyncService = dataSyncService
        self.repository = repository
        self.stressMonitorVM = stressMonitorVM
        
        // Placeholder until the first load replaces it; the loading view covers it
        self.metrics = DailyMetrics.sampleData
        self.weekData = StrainRecoveryWeekData(weekDays: [])
        self.detailedMetrics = Self.generateDetailedMetrics(from: SimpleDailyMetrics(date: Date()), history: [])
    }
    
    // MARK: - Computed Properties for Time Display
    
    /// Shows when the data was last synced from HealthKit
    var lastSyncTime: String {
        if let syncDate = dataSyncService.lastSyncDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: syncDate)
        }
        return "Never"
    }
    
    /// Shows the timestamp of the most recent stress reading
    var lastStressReadingTime: String {
        if let lastReading = metrics.stressHistory.last {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: lastReading.timestamp)
        }
        return "No data"
    }
    
    /// Combined display showing both reading time and sync time
    var lastStressUpdate: String {
        if let lastReading = metrics.stressHistory.last {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            let readingTime = formatter.string(from: lastReading.timestamp)
            
            // Show sync time if significantly different from reading time
            if let syncDate = dataSyncService.lastSyncDate,
               abs(syncDate.timeIntervalSince(lastReading.timestamp)) > 60 { // More than 1 min difference
                let syncTime = formatter.string(from: syncDate)
                return "\(readingTime) (synced \(syncTime))"
            }
            
            return readingTime
        }
        
        // If no readings, show when we last tried to sync
        if let syncDate = dataSyncService.lastSyncDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return "Synced \(formatter.string(from: syncDate))"
        }
        
        return "No data"
    }
    
    /// True when the day has stress readings. Without them the stored stress is 0, which
    /// must not be shown as "low stress".
    var hasStressData: Bool { !metrics.stressHistory.isEmpty }

    /// Simple display for cards - just the reading time
    var lastStressUpdateSimple: String {
        if let lastReading = metrics.stressHistory.last {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: lastReading.timestamp)
        }
        return ""
    }
    
    // MARK: - Public Methods
    
    /// Initialize the dashboard - request authorization and load data
    func initialize() async {
        guard !hasInitialized else { return }
        hasInitialized = true
        
        // Setup observers now that we're initialized
        setupObservers()
        
        isLoading = true
        errorMessage = nil
        
        // Check if HealthKit is available
        guard HKHealthStore.isHealthDataAvailable() else {
            errorMessage = "HealthKit is not available on this device"
            isLoading = false
            return
        }
        
        // Request authorization if needed
        if !HealthKitManager.shared.isAuthorized {
            do {
                try await HealthKitManager.shared.requestAuthorization()
                needsAuthorization = false
            } catch {
                errorMessage = "Please grant HealthKit access in Settings to use this app"
                needsAuthorization = true
                isLoading = false
                return
            }
        }
        
        // Initialize stress monitoring (for real-time updates)
        await stressMonitorVM.initialize()
        
        // Try to load data from repository first (might have cached data)
        await loadFromRepository()

        if dataSyncService.lastSyncDate == nil {
            // First ever launch — pull 28 days so the baseline calculator has
            // enough HRV + RHR history to work with immediately.
            print("📅 First launch — performing 28-day historical backfill for baseline...")
            if await dataSyncService.fullSync(days: 28, forceRefresh: true) {
                dataSyncService.markRecoveryHistoryCurrent()
            }
            await loadFromRepository()
        } else if needsBaselineBackfill() {
            // App has been used before but HRV/RHR baselines still aren't established
            // (e.g. sync window was too short, or some days lacked Apple Watch data).
            // Backfill silently — no loading spinner, data already showing.
            print("📅 Baseline not yet established — backfilling 28 days of history...")
            await dataSyncService.fullSync(days: 28, forceRefresh: false)
            await loadFromRepository()
        } else {
            // Normal refresh path.
            let shouldForceRefresh = shouldRefreshData()
            if metrics.date != Date().startOfDay || shouldForceRefresh {
                await refreshData(forceRefresh: shouldForceRefresh)
            }
        }

        isLoading = false

        // Recovery/strain algorithm changed — rescore stored history in the background
        // (today is already fresh above), then retrain the prediction model on it.
        #if DEBUG
        dataSyncService.logRecoveryDiagnostics()
        #endif

        Task {
            await dataSyncService.backfillCNSHistoryIfNeeded()
            // After CNS: illness reads wrist temperature from the CNS store
            await dataSyncService.backfillIllnessHistoryIfNeeded()
        }

        if dataSyncService.needsRecoveryHistoryRebuild {
            Task {
                guard await dataSyncService.rebuildRecoveryHistoryIfNeeded() else { return }
                #if canImport(CreateML)
                try? await OnDeviceMLTrainer.shared.trainModel(force: true)
                #endif
            }
        }
    }
    
    /// Refresh all dashboard data (triggers HealthKit sync)
    func refreshData(forceRefresh: Bool = true) async {
        // Don't sync if not authorized
        guard HealthKitManager.shared.isAuthorized else {
            errorMessage = "HealthKit access required"
            needsAuthorization = true
            return
        }
        
        isLoading = true
        errorMessage = nil
        
        print("🔄 Dashboard refresh requested (force: \(forceRefresh))")
        
        // Keep refreshes scoped to the day currently shown in the dashboard.
        if Calendar.current.isDateInToday(displayedDate) {
            await dataSyncService.quickSync(forceRefresh: forceRefresh)
        } else {
            await dataSyncService.syncDate(displayedDate, forceRefresh: forceRefresh)
        }
        
        // 2. Check for errors
        if let syncError = dataSyncService.syncError {
            // Don't show error if it's just "no data yet"
            if syncError.localizedDescription.contains("No data") {
                print("ℹ️ No data available yet")
            } else {
                errorMessage = syncError.localizedDescription
                print("❌ Dashboard refresh error: \(syncError)")
            }
        }
        
        // 3. Load synced data from repository
        await loadFromRepository()
        
        isLoading = false
        
        print("✅ Dashboard refresh completed")
    }
    
    /// Quick refresh of just stress data (lightweight)
    func refreshStressData() async {
        print("🔄 Refreshing stress data only...")
        
        await dataSyncService.refreshStressData()
        await loadFromRepository()
        
        print("✅ Stress data refresh completed")
    }
    
    /// Load data for a specific date
    /// - Parameter showsLoading: false re-syncs in place, keeping the dashboard on screen
    ///   (and its scroll position) instead of swapping it for the loading spinner.
    func loadData(for date: Date, forceRefresh: Bool = false, showsLoading: Bool = true) async {
        guard HealthKitManager.shared.isAuthorized else {
            errorMessage = "HealthKit access required"
            needsAuthorization = true
            return
        }

        displayedDate = date.startOfDay
        
        if showsLoading { isLoading = true }
        errorMessage = nil
        
        // Sync that specific date
        await dataSyncService.syncDate(displayedDate, forceRefresh: forceRefresh)
        
        // Check for sync errors
        if let syncError = dataSyncService.syncError {
            if !syncError.localizedDescription.contains("No data") {
                errorMessage = syncError.localizedDescription
            }
        }
        
        // Load from repository
        await loadFromRepository(for: displayedDate)
        
        if showsLoading { isLoading = false }
    }
    
    /// Sync with HealthKit (full sync with force refresh)
    func syncHealthKit() async {
        isLoading = true
        
        // Request authorization if needed
        if !HealthKitManager.shared.isAuthorized {
            do {
                try await HealthKitManager.shared.requestAuthorization()
                needsAuthorization = false
            } catch {
                errorMessage = "Failed to authorize HealthKit"
                needsAuthorization = true
                isLoading = false
                return
            }
        }
        
        // Sync last 28 days so the baseline calculator always has enough HRV/RHR history.
        await dataSyncService.fullSync(days: 28, forceRefresh: true)
        
        // Load fresh data
        await loadFromRepository(for: displayedDate)
        
        isLoading = false
    }
    
    // MARK: - Private Methods
    
    /// Returns true when the CoreData history doesn't have enough days with both
    /// HRV and RHR to establish a personal baseline (requires 7 valid days).
    private func needsBaselineBackfill() -> Bool {
        guard let recentMetrics = try? repository.fetchRecentDailyMetrics(days: 28) else {
            return true
        }
        let validDays = recentMetrics.filter {
            $0.hrvAverage != nil && $0.restingHeartRate != nil
        }.count
        let needed = AppConstants.Baseline.minimumDaysForBaseline
        if validDays < needed {
            print("📊 Baseline check: \(validDays)/\(needed) valid HRV+RHR days — backfill needed")
            return true
        }
        print("📊 Baseline check: \(validDays)/\(needed) valid days — baseline OK")
        return false
    }

    /// Check if we should force refresh data
    private func shouldRefreshData() -> Bool {
        // Force refresh if no sync yet
        guard let lastSync = dataSyncService.lastSyncDate else {
            print("  ⚠️ No previous sync - will force refresh")
            return true
        }
        
        // Force refresh if last sync was more than 5 minutes ago
        let minutesSinceSync = Date().timeIntervalSince(lastSync) / 60
        if minutesSinceSync > 5 {
            print("  ⚠️ Last sync was \(Int(minutesSinceSync)) minutes ago - will force refresh")
            return true
        }
        
        // Force refresh if we have no stress data
        if metrics.stressHistory.isEmpty {
            print("  ⚠️ No stress history - will force refresh")
            return true
        }
        
        // Check if stress data is stale (last reading > 15 minutes ago)
        if let lastReading = metrics.stressHistory.last {
            let minutesSinceReading = Date().timeIntervalSince(lastReading.timestamp) / 60
            if minutesSinceReading > 15 {
                print("  ⚠️ Last stress reading was \(Int(minutesSinceReading)) minutes ago - will force refresh")
                return true
            }
        }
        
        return false
    }
    
    private func loadFromRepository(for date: Date = Date()) async {
        let normalizedDate = date.startOfDay
        displayedDate = normalizedDate
        print("📂 Loading from repository for \(normalizedDate.formatted())...")
        
        // Load the day's metrics. A day with nothing stored shows as empty ("--"), rather
        // than keeping whatever day was on screen before.
        let stored = try? repository.fetchDailyMetrics(for: normalizedDate)
        if stored == nil {
            print("⚠️ No data in repository for \(normalizedDate.formatted())")
        }

        // Several callers (explicit reloads plus the sync observer) can ask for the same
        // reload moments apart. Skip it when nothing stored has changed since.
        let loadKey = "\(normalizedDate.timeIntervalSince1970)-\(stored?.lastUpdated.timeIntervalSince1970 ?? 0)"
        if loadKey == lastLoadKey, let lastLoadAt, Date().timeIntervalSince(lastLoadAt) < 2 {
            return
        }
        lastLoadKey = loadKey
        lastLoadAt = Date()
        var simpleDailyMetrics = stored ?? SimpleDailyMetrics(date: normalizedDate)

        // BaselineMetrics is intentionally never persisted to CoreData (no schema field for it).
        // Recompute it fresh from the stored per-day HRV + RHR rows on every load.
        // This is cheap — it's just an average over in-memory CoreData records.
        // Same baselines the recovery score used: the 28 days before this date.
        let baselineStart = Calendar.current.date(byAdding: .day, value: -RecoveryBaselines.windowDays, to: normalizedDate)!
        let historicalForBaseline = (try? repository.fetchDailyMetrics(from: baselineStart, to: normalizedDate)) ?? []
        let baselines = RecoveryBaselines.from(history: historicalForBaseline, before: normalizedDate)
        simpleDailyMetrics.baselineMetrics = baselines.lnHRVMean == nil && baselines.rhrMean == nil
            ? nil
            : baselines.asBaselineMetrics(for: normalizedDate)
        if let b = simpleDailyMetrics.baselineMetrics {
            print("  ✅ Baseline recomputed: HRV=\(String(format: "%.1f", b.hrvBaseline ?? 0)) ms, RHR=\(String(format: "%.1f", b.rhrBaseline ?? 0)) bpm (\(b.daysOfData) days)")
        } else {
            print("  ⚠️ Baseline unavailable — need \(AppConstants.Baseline.minimumDaysForBaseline) days with HRV+RHR data (have \(historicalForBaseline.filter { $0.hrvAverage != nil && $0.restingHeartRate != nil }.count))")
        }

        print("✅ Found metrics in repository:")
        print("  Date: \(simpleDailyMetrics.date.formatted())")
        print("  Sleep Duration: \(simpleDailyMetrics.sleepDuration ?? 0) hours")
        print("  Steps: \(simpleDailyMetrics.steps ?? 0)")
        print("  Calories: \(simpleDailyMetrics.activeCalories ?? 0)")
        print("  Strain: \(simpleDailyMetrics.strain)")
        print("  Recovery: \(simpleDailyMetrics.recovery ?? 0)")
        
        // ✨ Detailed stress logging
        print("  📊 STRESS METRICS:")
        print("    Average Stress: \(simpleDailyMetrics.averageStress ?? 0)")
        print("    Max Stress: \(simpleDailyMetrics.maxStress ?? 0)")
        print("    Stress Readings: \(simpleDailyMetrics.stressReadings?.count ?? 0)")
        print("    Time in High Stress: \(simpleDailyMetrics.timeInHighStress ?? 0)h")
        print("    Time in Medium Stress: \(simpleDailyMetrics.timeInMediumStress ?? 0)h")
        print("    Time in Low Stress: \(simpleDailyMetrics.timeInLowStress ?? 0)h")
        
        let lastUpdated = simpleDailyMetrics.lastUpdated
        let minutesAgo = Int(Date().timeIntervalSince(lastUpdated) / 60)
        print("    Last Updated: \(lastUpdated.formatted(date: .omitted, time: .shortened)) (\(minutesAgo) min ago)")
        
        // Load week data
        let weekStart = Calendar.current.date(byAdding: .day, value: -6, to: normalizedDate)!
        let weekMetrics = (try? repository.fetchDailyMetrics(from: weekStart, to: normalizedDate)) ?? []
        print("  📊 Loaded \(weekMetrics.count) days of week data")
        
        // Convert to UI models
        let uiMetrics    = convertToUIMetrics(simpleDailyMetrics)
        let uiWeekData   = convertToWeekData(weekMetrics, endingOn: normalizedDate)
        let uiSleepData  = buildSleepWeekData(weekMetrics)

        // Update UI
        self.metrics       = uiMetrics
        self.weekData      = uiWeekData
        self.weekSleepData = uiSleepData
        self.detailedMetrics = Self.generateDetailedMetrics(
            from: simpleDailyMetrics,
            history: historicalForBaseline.filter { $0.date.startOfDay < normalizedDate }
        )
        self.healthMonitorMetrics = Self.generateHealthMonitorMetrics(from: simpleDailyMetrics)
        
        print("✅ Dashboard UI updated with real data")
        // Trigger widget/complication refresh
        WidgetCenter.shared.reloadAllTimelines()
        print("  UI Stress History Count: \(self.metrics.stressHistory.count)")
        print("  UI Current Stress: \(self.metrics.currentStress)")
        
        // Debug data freshness
        debugStressDataFreshness()
        
        // ✅ FIXED: Fetch sleep data AFTER updating self.metrics
        if let sleepStart = simpleDailyMetrics.sleepStart,
           let sleepEnd = simpleDailyMetrics.sleepEnd {
            Task { @MainActor in
                do {
                    let sleepData = try await HealthKitManager.shared.fetchDetailedSleepData(
                        from: sleepStart,
                        to: sleepEnd
                    )
                    self.todaysSleepData = sleepData
                    print("✅ Loaded detailed sleep data")
                } catch {
                    print("Failed to fetch sleep data: \(error)")
                }
            }
        }
    }
    
    private func setupObservers() {
        // Observe sync completion. Syncs often finish in bursts (quick sync, then full
        // sync), so wait for the burst to end and reload once.
        dataSyncService.$lastSyncDate
            .dropFirst()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    await self.loadFromRepository(for: self.displayedDate)
                }
            }
            .store(in: &cancellables)
        
        // ✨ Only use real-time stress for current reading updates
        // Historical stress comes from repository now
        stressMonitorVM.$currentStress
            .compactMap { $0 }
            .sink { [weak self] stress in
                // Only update current stress value, not history
                self?.metrics.currentStress = stress.stressLevel
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Conversion Methods
    
    private func convertToUIMetrics(_ simple: SimpleDailyMetrics) -> DailyMetrics {
        print("🔄 Converting SimpleDailyMetrics to DailyMetrics...")
        
        // Calculate sleep score
        let sleepScore = calculateSleepScore(simple)
        
        // Convert workouts to activities
        let activities = convertWorkoutsToActivities(simple.workouts)
        
        // Add sleep activity if available
        var allActivities = activities
        if let sleepDuration = simple.sleepDuration,
           sleepDuration > 0,
           let sleepStart = simple.sleepStart {
            
            let sleepEnd = simple.sleepEnd ?? sleepStart.addingTimeInterval(sleepDuration * 3600)
            
            let sleepActivity = Activity(
                type: .sleep,  // Use default initializer for sleep
                startTime: sleepStart,
                endTime: sleepEnd,
                strain: nil,
                duration: sleepDuration * 3600
            )
            allActivities.insert(sleepActivity, at: 0)
        }
        
        // ✨ Convert stress readings from persisted data
        let stressHistory = convertStressReadings(simple.stressReadings ?? [], activities: allActivities)
        
        // ✨ Use persisted stress or fall back to real-time
        let currentStress = simple.averageStress ?? stressMonitorVM.currentStressLevel
        
        print("  📊 Converted stress data:")
        print("    Stress history points: \(stressHistory.count)")
        print("    Current stress: \(currentStress)")
        
        let healthCounts = calculateMetricsInRange(simple)

        let metrics = DailyMetrics(
            date: simple.date,
            sleepScore: sleepScore,
            recoveryScore: simple.recovery ?? 0,
            strainScore: simple.strain,

            // Sleep Metrics
            sleepDuration: (simple.sleepDuration ?? 0) * 3600,
            restorativeSleepPercentage: simple.restorativeSleepPercentage ?? 0,
            sleepEfficiency: simple.sleepEfficiency ?? 0,
            sleepConsistency: simple.sleepConsistency ?? 0,
            timeInBed: (simple.timeInBed ?? 0) * 3600,
            sleepDebt: (simple.sleepDebt ?? 0) * 3600,
            respiratoryRate: simple.respiratoryRate ?? simple.baselineMetrics?.respiratoryRateBaseline ?? 14.0,

            // Activity Metrics
            calories: Int(simple.activeCalories ?? 0),
            steps: simple.steps ?? 0,
            averageHeartRate: Int(simple.averageHeartRate ?? simple.restingHeartRate ?? 60),
            restingHeartRate: Int(simple.restingHeartRate ?? 60),
            vo2Max: simple.vo2Max ?? 0,

            // ✨ Stress Metrics (from persisted data!)
            currentStress: currentStress,
            stressHistory: stressHistory,

            // Activities
            activities: allActivities,

            // Health Monitor — total is dynamic; HRV/RHR only counted once baselines exist
            healthMetricsInRange: healthCounts.inRange,
            totalHealthMetrics: healthCounts.total
        )
        
        // Only today's numbers go to the widget and watch. Browsing a past day on the
        // dashboard must not overwrite them.
        if Calendar.current.isDateInToday(simple.date) {
            shareToWidgetAndWatch(simple, sleepScore: sleepScore)
        }

        return metrics
    }

    private func shareToWidgetAndWatch(_ simple: SimpleDailyMetrics, sleepScore: Double) {
        // Same path every sync uses; identical pushes moments apart are skipped there
        PhoneConnectivityManager.shared.pushToday(simple)
    }

    /// ✨ Convert persisted StressReading objects to StressDataPoint for UI
    private func convertStressReadings(_ readings: [StressReading], activities: [Activity]) -> [StressDataPoint] {
        return readings.map { reading in
            // Try to match with an activity
            let matchingActivity = activities.first { activity in
                reading.timestamp >= activity.startTime &&
                reading.timestamp <= activity.endTime
            }
            
            return StressDataPoint(
                timestamp: reading.timestamp,
                value: reading.stressLevel,
                activity: matchingActivity
            )
        }
    }

    /// Improved sleep score calculation using multiple factors
    private func calculateSleepScore(_ metrics: SimpleDailyMetrics) -> Double {
        SleepScoreCalculator.score(for: metrics)
    }

    /// Returns (inRange, total) where `total` only includes metrics that can actually be
    /// evaluated right now.  HRV and RHR require a personal baseline; they are excluded
    /// from the denominator until enough historical data exists (typically 7+ days).
    private func calculateMetricsInRange(_ metrics: SimpleDailyMetrics) -> (inRange: Int, total: Int) {
        var inRange = 0
        var total = 0  // Only metrics that were actually measured count

        // 1. HRV — higher is always better; only out of range if > 15% BELOW baseline.
        //    Requires a personal baseline; skip entirely when none exists yet.
        if let hrv = metrics.hrvAverage,
           let baseline = metrics.baselineMetrics?.hrvBaseline {
            total += 1
            if Self.hrvInRange(hrv, baseline: baseline) { inRange += 1 }
        }

        // 2. RHR — lower is always fine; only out of range when elevated.
        //    Requires a personal baseline; skip entirely when none exists yet.
        if let rhr = metrics.restingHeartRate,
           let baseline = metrics.baselineMetrics?.rhrBaseline {
            total += 1
            if Self.restingHRInRange(rhr, baseline: baseline) { inRange += 1 }
        }

        // 3. Sleep Duration (7+ hours)
        if let sleep = metrics.sleepDuration, sleep > 0 {
            total += 1
            if sleep >= 7 { inRange += 1 }
        }

        // 4. Recovery (green zone)
        if let recovery = metrics.recovery {
            total += 1
            if recovery >= AppConstants.Recovery.excellentMin { inRange += 1 }
        }

        // 5. Strain (below the high-load limit) — only on days the watch recorded something
        if Self.hasWearData(metrics) {
            total += 1
            if metrics.strain < Self.highStrainLimit { inRange += 1 }
        }

        return (inRange, total)
    }
    
    private func convertWorkoutsToActivities(_ workouts: [WorkoutSummary]) -> [Activity] {
        return workouts.map { workout in
            // Create activity with workout's ID so we can map them
            let activity = Activity(
                id: workout.id, // Use workout ID
                type: mapWorkoutType(workout.workoutType),
                startTime: workout.startDate,
                endTime: workout.endDate,
                strain: workout.strain,
                duration: workout.duration
            )
            
            // Store workout details using the same ID
            workoutDetails[workout.id] = workout
            
            // Add this in convertWorkoutsToActivities to debug
            print("📍 Created activity with ID: \(workout.id)")
            print("📍 Stored workout: HR=\(workout.averageHeartRate ?? 0), Cal=\(workout.calories)")
            
            return activity
        }
    }
    
    private func mapWorkoutType(_ hkType: HKWorkoutActivityType) -> Activity.ActivityType {
        switch hkType {
        case .swimming: return .swimming
        case .running: return .running
        case .cycling: return .cycling
        case .walking: return .walking
        default: return .workout
        }
    }
    
    /// Always 7 days ending on `endDate`; days with nothing stored are left empty so the
    /// chart shows a gap instead of skipping or zeroing them.
    private func convertToWeekData(_ weekMetrics: [SimpleDailyMetrics], endingOn endDate: Date) -> StrainRecoveryWeekData {
        let byDay = Dictionary(weekMetrics.map { ($0.date.startOfDay, $0) }, uniquingKeysWith: { first, _ in first })
        let dayData = (0..<7).reversed().map { offset -> StrainRecoveryWeekData.DayData in
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: endDate.startOfDay)!
            let metrics = byDay[date]
            return StrainRecoveryWeekData.DayData(
                date: date,
                strain: metrics?.strain,
                recovery: metrics?.recovery
            )
        }

        return StrainRecoveryWeekData(weekDays: dayData)
    }

    private func buildSleepWeekData(_ weekMetrics: [SimpleDailyMetrics]) -> [SleepWeekEntry] {
        weekMetrics.compactMap { m in
            guard let slept = m.sleepDuration, slept > 0 else { return nil }
            return SleepWeekEntry(
                date: m.date,
                hoursSlept: slept,
                hoursNeeded: SleepWeekEntry.sleepNeeded(debt: m.sleepDebt ?? 0, strain: m.strain)
            )
        }
    }
    
    /// "My Dashboard" rows: the day's value next to your average over the stored days
    /// before it (up to 4 weeks). Missing values show "--" rather than a made-up number.
    private static func generateDetailedMetrics(from day: SimpleDailyMetrics, history: [SimpleDailyMetrics]) -> [HealthMetric] {
        func average(_ value: (SimpleDailyMetrics) -> Double?) -> Double? {
            let values = history.compactMap(value)
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        func positive(_ value: Double?) -> Double? { value.flatMap { $0 > 0 ? $0 : nil } }
        // Sleep fields only mean something on days with recorded sleep
        func sleepField(_ m: SimpleDailyMetrics, _ value: Double?) -> Double? {
            (m.sleepDuration ?? 0) > 0 ? value : nil
        }

        let integer: (Double) -> String = { "\(Int($0.rounded()))" }
        let oneDecimal: (Double) -> String = { String(format: "%.1f", $0) }
        let percent: (Double) -> String = { "\(Int($0.rounded()))%" }
        let hoursMinutes: (Double) -> String = { hours in
            let totalMinutes = Int((hours * 60).rounded())
            return "\(totalMinutes / 60):\(String(format: "%02d", totalMinutes % 60))"
        }

        typealias Field = (SimpleDailyMetrics) -> Double?
        let rows: [(name: String, icon: String, field: Field, format: (Double) -> String, higherIsBetter: Bool)] = [
            ("Steps", "figure.walk", { $0.steps.map(Double.init) }, integer, true),
            ("Resting Heart Rate", "heart.circle.fill", { positive($0.restingHeartRate) }, integer, false),
            ("Calories", "flame.fill", { $0.activeCalories }, integer, true),
            ("Hours of Sleep", "moon.stars.fill", { positive($0.sleepDuration) }, hoursMinutes, true),
            ("Restorative Sleep (%)", "moon.circle.fill", { sleepField($0, $0.restorativeSleepPercentage) }, percent, true),
            ("Respiratory Rate", "lungs.fill", { positive($0.respiratoryRate) }, oneDecimal, false),
            ("Sleep Efficiency", "chart.bar.fill", { sleepField($0, $0.sleepEfficiency) }, percent, true),
            ("Sleep Consistency", "circle.hexagonpath.fill", { sleepField($0, $0.sleepConsistency) }, percent, true),
            ("Time in Bed", "bed.double.fill", { sleepField($0, $0.timeInBed) }, hoursMinutes, true),
            ("Sleep Debt", "moon.zzz.fill", { $0.sleepDebt }, hoursMinutes, false),
            ("VO₂ Max", "wind", { positive($0.vo2Max) }, integer, true),
            ("Average Heart Rate", "heart.fill", { positive($0.averageHeartRate) }, integer, false)
        ]

        return rows.map { row in
            let value = row.field(day)
            let baseline = average(row.field)
            var trend: HealthMetric.Trend = .stable
            if let value, let baseline, baseline > 0 {
                let change = (value - baseline) / baseline
                if change > 0.02 {
                    trend = .up(isPositive: row.higherIsBetter)
                } else if change < -0.02 {
                    trend = .down(isPositive: !row.higherIsBetter)
                }
            }
            return HealthMetric(
                name: row.name,
                value: value.map(row.format) ?? "--",
                comparisonValue: baseline.map(row.format) ?? "",
                trend: trend,
                icon: row.icon
            )
        }
    }
    
    /// Builds exactly the 5 `HealthMetric` rows that mirror `calculateMetricsInRange`.
    ///
    /// Rules that MUST match `calculateMetricsInRange` exactly:
    ///  - HRV/RHR: only evaluated when a real baseline exists (no fallback constants).
    ///    If baseline is absent, the row shows neutral (.stable) — identical to how
    ///    calculateMetricsInRange skips the metric via `if let baseline`.
    ///  - HRV is one-sided: above baseline is always good; only flag if > 15% BELOW.
    ///  - Sleep ≥ 7 h, Recovery in the green zone, Strain below `highStrainLimit` need no baseline.
    private static func generateHealthMonitorMetrics(from simple: SimpleDailyMetrics) -> [HealthMetric] {
        var result: [HealthMetric] = []

        // 1. HRV Average
        //    Higher is always better — only out of range if significantly below baseline.
        //    Requires a real baseline; shows neutral when none is available yet.
        if let hrv = simple.hrvAverage, hrv > 0 {
            if let baseline = simple.baselineMetrics?.hrvBaseline {
                result.append(HealthMetric(
                    name: "HRV Average",
                    value: "\(Int(hrv.rounded())) ms",
                    comparisonValue: "/ \(Int(baseline.rounded())) ms",
                    trend: monitorTrend(value: hrv, baseline: baseline, inRange: hrvInRange(hrv, baseline: baseline)),
                    icon: "waveform.path.ecg"
                ))
            } else {
                result.append(HealthMetric(
                    name: "HRV Average",
                    value: "\(Int(hrv)) ms",
                    comparisonValue: "no baseline yet",
                    trend: .stable,
                    icon: "waveform.path.ecg"
                ))
            }
        } else {
            result.append(HealthMetric(
                name: "HRV Average",
                value: "--",
                comparisonValue: "No data",
                trend: .stable,
                icon: "waveform.path.ecg"
            ))
        }

        // 2. Resting Heart Rate — lower is fine; only flagged when elevated.
        //    Requires a real baseline; shows neutral when none is available yet.
        if let rhr = simple.restingHeartRate, rhr > 0 {
            if let baseline = simple.baselineMetrics?.rhrBaseline {
                result.append(HealthMetric(
                    name: "Resting Heart Rate",
                    value: "\(Int(rhr.rounded())) bpm",
                    comparisonValue: "/ \(Int(baseline.rounded())) bpm",
                    trend: monitorTrend(value: rhr, baseline: baseline, inRange: restingHRInRange(rhr, baseline: baseline)),
                    icon: "heart.circle.fill"
                ))
            } else {
                result.append(HealthMetric(
                    name: "Resting Heart Rate",
                    value: "\(Int(rhr)) bpm",
                    comparisonValue: "no baseline yet",
                    trend: .stable,
                    icon: "heart.circle.fill"
                ))
            }
        } else {
            result.append(HealthMetric(
                name: "Resting Heart Rate",
                value: "--",
                comparisonValue: "No data",
                trend: .stable,
                icon: "heart.circle.fill"
            ))
        }

        // 3. Sleep Duration — 7+ hours (no baseline needed)
        if let sleepHours = simple.sleepDuration, sleepHours > 0 {
            let sleepH = Int(sleepHours)
            let sleepM = Int((sleepHours - Double(sleepH)) * 60)
            result.append(HealthMetric(
                name: "Sleep Duration",
                value: "\(sleepH):\(String(format: "%02d", sleepM))",
                comparisonValue: "/ 7:00 h",
                trend: sleepHours >= 7 ? .up(isPositive: true) : .down(isPositive: false),
                icon: "moon.stars.fill"
            ))
        } else {
            result.append(HealthMetric(name: "Sleep Duration", value: "--", comparisonValue: "No data", trend: .stable, icon: "moon.stars.fill"))
        }

        // 4. Recovery Score — green zone (no baseline needed)
        let recoveryTarget = AppConstants.Recovery.excellentMin
        if let recovery = simple.recovery {
            result.append(HealthMetric(
                name: "Recovery Score",
                value: "\(Int(recovery))%",
                comparisonValue: "/ \(Int(recoveryTarget))%",
                trend: recovery >= recoveryTarget ? .up(isPositive: true) : .down(isPositive: false),
                icon: "bolt.heart.fill"
            ))
        } else {
            result.append(HealthMetric(name: "Recovery Score", value: "--", comparisonValue: "No data", trend: .stable, icon: "bolt.heart.fill"))
        }

        // 5. Daily Strain — below the high-load limit (no baseline needed)
        if hasWearData(simple) {
            let strain = simple.strain
            result.append(HealthMetric(
                name: "Daily Strain",
                value: String(format: "%.1f", strain),
                comparisonValue: "< \(Int(highStrainLimit))",
                // Arrow is relative to the limit: below it (good) or above it (high load)
                trend: strain < highStrainLimit ? .down(isPositive: true) : .up(isPositive: false),
                icon: "flame.fill"
            ))
        } else {
            result.append(HealthMetric(name: "Daily Strain", value: "--", comparisonValue: "No data", trend: .stable, icon: "flame.fill"))
        }

        return result
    }

    /// Daily strain at or above this counts as a high training load in the Health Monitor.
    static let highStrainLimit: Double = 15

    /// HRV is only a concern when it drops: out of range more than 15% below your average.
    static func hrvInRange(_ hrv: Double, baseline: Double) -> Bool {
        hrv >= baseline * 0.85
    }

    /// Resting HR is only a concern when it rises: a lower rate than usual is good, so
    /// it's out of range only when more than 5% (about 3 bpm) above your average.
    static func restingHRInRange(_ rhr: Double, baseline: Double) -> Bool {
        rhr <= baseline * 1.05
    }

    /// The arrow points the way the value actually moved; its color says whether that's
    /// in range. Values within 1% of the average show no arrow.
    private static func monitorTrend(value: Double, baseline: Double, inRange: Bool) -> HealthMetric.Trend {
        guard baseline > 0, abs(value - baseline) / baseline >= 0.01 else {
            return inRange ? .stable : .up(isPositive: false)
        }
        return value > baseline ? .up(isPositive: inRange) : .down(isPositive: inRange)
    }

    /// True when the watch recorded anything for the day. Strain is 0 both on a rest day
    /// and when there's no data at all, so it only counts when something else exists.
    private static func hasWearData(_ metrics: SimpleDailyMetrics) -> Bool {
        metrics.sleepDuration != nil || metrics.recovery != nil || metrics.hrvAverage != nil
            || metrics.restingHeartRate != nil || !metrics.workouts.isEmpty
    }

    // MARK: - Debug Methods
    
    /// Debug info about stress data freshness
    func debugStressDataFreshness() {
        print("\n🕐 === STRESS DATA FRESHNESS ===")
        print("Current time: \(Date().formatted(date: .omitted, time: .shortened))")
        
        if let syncDate = dataSyncService.lastSyncDate {
            let minutesAgo = Int(Date().timeIntervalSince(syncDate) / 60)
            print("Last sync: \(syncDate.formatted(date: .omitted, time: .shortened)) (\(minutesAgo) min ago)")
        } else {
            print("Last sync: Never")
        }
        
        if let stressFetch = dataSyncService.lastStressDataFetch {
            let minutesAgo = Int(Date().timeIntervalSince(stressFetch) / 60)
            print("Last stress fetch: \(stressFetch.formatted(date: .omitted, time: .shortened)) (\(minutesAgo) min ago)")
        } else {
            print("Last stress fetch: Never")
        }
        
        if let lastReading = metrics.stressHistory.last {
            let minutesAgo = Int(Date().timeIntervalSince(lastReading.timestamp) / 60)
            print("Last stress reading: \(lastReading.timestamp.formatted(date: .omitted, time: .shortened)) (\(minutesAgo) min ago)")
            print("Reading value: \(String(format: "%.2f", lastReading.value))")
        } else {
            print("Last stress reading: None")
        }
        
        print("Total readings today: \(metrics.stressHistory.count)")
        
        // Check if we have recent readings
        let recentReadings = metrics.stressHistory.filter {
            Date().timeIntervalSince($0.timestamp) < 15 * 60 // Last 15 minutes
        }
        print("Readings in last 15 min: \(recentReadings.count)")
        
        print("================================\n")
    }
}
