//
//  DataSyncService.swift - COMPLETE ENHANCED VERSION
//  StrainFitnessTracker
//
//  Updated with force refresh capability, better stress data handling,
//  and ALWAYS calculating recovery with enhanced parameters
//

import Foundation
import HealthKit
import Combine

@MainActor
class DataSyncService: ObservableObject {
    
    static let shared = DataSyncService()
    
    @Published var isSyncing = false
    @Published var lastSyncDate: Date?
    @Published var syncError: Error?
    @Published var lastStressDataFetch: Date?
    
    private let healthKitManager: HealthKitManager
    private let repository: MetricsRepository
    private let workoutQuery: WorkoutQuery
    private let hrvQuery: HRVQuery
    private let sleepQuery: SleepQuery
    private let stressQuery: StressQuery
    private let cnsQuery: CNSQuery
    private let cnsStore = CNSStore.shared
    private let illnessStore = IllnessStore.shared

    private let userDefaults = UserDefaults.standard
    private let lastSyncKey = "lastSyncDate"
    private let lastStressFetchKey = "lastStressDataFetch"
    
    /// Bump when recovery or strain inputs change: stored history is then re-synced once
    /// so every day is scored the same way.
    /// v2: date-scoped RHR/respiratory rate, main-sleep detection, overnight HRV,
    ///     baselines from prior days, smooth log-HRV scoring.
    /// v3: strain uses the resolved max HR instead of a hard-coded 190.
    /// v4: scoring only — robust log-space baselines, smoothed HRV, recalibrated so a
    ///     typical day scores ~60.
    /// v5: scoring only — stores the smoothed HRV so factor cards can explain their score.
    /// v6: scoring only — daily strain combines workouts by adding their loads.
    static let recoveryAlgorithmVersion = 6
    /// The last version that changed what is fetched from HealthKit. History already at
    /// or past it only needs rescoring from stored data (seconds, no HealthKit queries).
    private static let lastInputChangeVersion = 3
    private let recoveryAlgorithmVersionKey = "recoveryAlgorithmVersion"
    
    /// How far back the rebuild goes — matches the prediction model's training window.
    static let historyRebuildDays = 180
    /// Last day the rebuild finished, so a rebuild interrupted by the app closing resumes.
    private let rebuildCursorKey = "recoveryRebuildCursor"
    private let rebuildCursorVersionKey = "recoveryRebuildCursorVersion"
    
    /// 0-1 while the history rebuild runs, nil otherwise.
    @Published var historyRebuildProgress: Double?
    
    var needsRecoveryHistoryRebuild: Bool {
        userDefaults.integer(forKey: recoveryAlgorithmVersionKey) < Self.recoveryAlgorithmVersion
    }
    
    // MARK: - Initialization
    
    private init() {
        self.healthKitManager = HealthKitManager.shared
        self.repository = MetricsRepository()
        
        let healthStore = HKHealthStore()
        self.workoutQuery = WorkoutQuery(healthStore: healthStore)
        self.hrvQuery = HRVQuery(healthStore: healthStore)
        self.sleepQuery = SleepQuery(healthStore: healthStore)
        self.stressQuery = StressQuery(healthStore: healthStore)
        self.cnsQuery = CNSQuery(healthStore: healthStore)

        self.lastSyncDate = userDefaults.object(forKey: lastSyncKey) as? Date
        self.lastStressDataFetch = userDefaults.object(forKey: lastStressFetchKey) as? Date
    }
    
    // MARK: - Sync Methods

    /// Quick sync - only today's data (with force refresh option)
    func quickSync(forceRefresh: Bool = false) async {
        guard !isSyncing else {
            print("⚠️ Already syncing, skipping quickSync")
            return
        }
        
        print("🔄 Starting quick sync for today... (force: \(forceRefresh))")
        isSyncing = true
        syncError = nil
        
        do {
            let today = Date().startOfDay
            print("📅 Syncing: \(today.formatted(.dateTime.month().day().year()))")
            
            let metrics = try await fetchEnhancedDailyMetrics(for: today, forceRefresh: forceRefresh)
            try repository.saveDailyMetrics(metrics)
            PhoneConnectivityManager.shared.pushToday(metrics)

            updateLastSyncDate()
            print("✅ Quick sync completed successfully")
        } catch {
            syncError = error
            print("❌ Quick sync error: \(error.localizedDescription)")
        }
        
        isSyncing = false
    }

    /// Full sync - last N days (with force refresh option). Returns true when every day synced.
    @discardableResult
    func fullSync(days: Int = 7, forceRefresh: Bool = false) async -> Bool {
        guard !isSyncing else {
            print("⚠️ Already syncing, skipping fullSync")
            return false
        }
        
        print("🔄 Starting full sync for last \(days) days... (force: \(forceRefresh))")
        isSyncing = true
        syncError = nil
        
        do {
            let endDate = Date().startOfDay
            let startDate = Calendar.current.date(byAdding: .day, value: -days, to: endDate)!
            
            var currentDate = startDate
            while currentDate <= endDate {
                print("📅 Syncing: \(currentDate.formatted(.dateTime.month().day()))")
                
                let metrics = try await fetchEnhancedDailyMetrics(for: currentDate, forceRefresh: forceRefresh)
                try repository.saveDailyMetrics(metrics)
                PhoneConnectivityManager.shared.pushToday(metrics) // ignores past days

                currentDate = Calendar.current.date(byAdding: .day, value: 1, to: currentDate)!
            }
            
            updateLastSyncDate()
            print("✅ Full sync completed successfully")
            
            #if DEBUG
            if let synced = try? repository.fetchDailyMetrics(from: startDate, to: endDate) {
                RecoveryDiagnostics.log(synced)
            }
            #endif
        } catch {
            syncError = error
            print("❌ Full sync error: \(error.localizedDescription)")
            isSyncing = false
            return false
        }
        
        isSyncing = false
        return true
    }
    
    /// Re-syncs stored history once after a recovery/strain algorithm change, oldest first,
    /// so each day's baselines come from already-corrected days. Runs one day at a time
    /// and releases `isSyncing` between days, so normal syncs can interleave. Past days
    /// reuse their stored stress. Returns true when the rebuild completed.
    @discardableResult
    func rebuildRecoveryHistoryIfNeeded() async -> Bool {
        guard needsRecoveryHistoryRebuild, historyRebuildProgress == nil else { return false }
        
        // Scoring-only change: rescore stored days instead of re-syncing from HealthKit
        if userDefaults.integer(forKey: recoveryAlgorithmVersionKey) >= Self.lastInputChangeVersion {
            return rescoreStoredHistory()
        }
        
        let calendar = Calendar.current
        let today = Date().startOfDay
        let firstDay = calendar.date(byAdding: .day, value: -Self.historyRebuildDays, to: today)!
        // Older than the normal backfill window, only days that already exist are rebuilt —
        // creating empty rows for days before the watch was worn would add noise.
        let backfillStart = calendar.date(byAdding: .day, value: -RecoveryBaselines.windowDays, to: today)!
        let existingDays = Set(((try? repository.fetchDailyMetrics(from: firstDay, to: today)) ?? []).map { $0.date.startOfDay })
        
        var day = firstDay
        if userDefaults.integer(forKey: rebuildCursorVersionKey) == Self.recoveryAlgorithmVersion,
           let cursor = userDefaults.object(forKey: rebuildCursorKey) as? Date, cursor >= firstDay {
            day = calendar.date(byAdding: .day, value: 1, to: cursor.startOfDay)!
            print("🔁 Resuming history rebuild from \(day.formatted(.dateTime.month().day()))")
        } else {
            print("🔁 Recovery algorithm v\(Self.recoveryAlgorithmVersion) — rebuilding \(Self.historyRebuildDays) days of history...")
        }
        
        HeartRateProfileService.shared.refreshIfNeeded(force: true)
        let totalDays = Double(Self.historyRebuildDays + 1)
        historyRebuildProgress = Double(calendar.dateComponents([.day], from: firstDay, to: day).day ?? 0) / totalDays
        defer { historyRebuildProgress = nil }
        
        while day <= today {
            if existingDays.contains(day) || day >= backfillStart {
                while isSyncing { try? await Task.sleep(for: .milliseconds(250)) }
                isSyncing = true
                do {
                    let metrics = try await fetchEnhancedDailyMetrics(
                        for: day,
                        forceRefresh: true,
                        reuseStoredStress: day < today
                    )
                    try repository.saveDailyMetrics(metrics)
                } catch {
                    // Skip rather than stop: a day that always fails would otherwise
                    // block the rebuild from ever completing. It keeps its old data.
                    print("⚠️ History rebuild skipped \(day.formatted(.dateTime.month().day())): \(error.localizedDescription)")
                }
                isSyncing = false
            }
            
            userDefaults.set(day, forKey: rebuildCursorKey)
            userDefaults.set(Self.recoveryAlgorithmVersion, forKey: rebuildCursorVersionKey)
            day = calendar.date(byAdding: .day, value: 1, to: day)!
            historyRebuildProgress = min(1, (historyRebuildProgress ?? 0) + 1 / totalDays)
        }
        
        markRecoveryHistoryCurrent()
        userDefaults.removeObject(forKey: rebuildCursorKey)
        updateLastSyncDate() // observers reload from the repository
        print("✅ History rebuild complete")
        
        #if DEBUG
        if let rebuilt = try? repository.fetchDailyMetrics(from: firstDay, to: today) {
            RecoveryDiagnostics.log(rebuilt)
        }
        #endif
        return true
    }
    
    /// Recomputes recovery for every stored day in the rebuild window from the metrics
    /// already saved, without touching HealthKit. Used when only scoring changed.
    private func rescoreStoredHistory() -> Bool {
        let calendar = Calendar.current
        let today = Date().startOfDay
        let firstDay = calendar.date(byAdding: .day, value: -Self.historyRebuildDays, to: today)!
        let historyStart = calendar.date(byAdding: .day, value: -RecoveryBaselines.windowDays, to: firstDay)!
        
        print("🔁 Recovery scoring v\(Self.recoveryAlgorithmVersion) — rescoring stored history...")
        recombineStoredStrain(from: historyStart, to: today)
        guard let history = try? repository.fetchDailyMetrics(from: historyStart, to: today) else { return false }
        
        let updates = history
            .filter { $0.date.startOfDay >= firstDay }
            .map { day -> (date: Date, recovery: Double?, components: RecoveryComponents?) in
                let result = RecoveryCalculator.evaluate(metrics: day, history: history)
                return (day.date, result.hasCoreSignals ? result.score : nil, result.components)
            }
        
        do {
            try repository.updateRecoveryScores(updates)
        } catch {
            print("❌ Rescoring failed: \(error.localizedDescription)")
            return false
        }
        
        markRecoveryHistoryCurrent()
        updateLastSyncDate() // observers reload from the repository
        print("✅ Rescored \(updates.count) days")
        
        #if DEBUG
        logRecoveryDiagnostics()
        #endif
        return true
    }
    
    /// Recomputes each stored day's total strain from its saved workout strains, so a
    /// change to how workouts combine applies to history without re-reading HealthKit.
    private func recombineStoredStrain(from startDate: Date, to endDate: Date) {
        guard let days = try? repository.fetchDailyMetrics(from: startDate, to: endDate) else { return }
        var updated = 0
        for day in days where !day.workouts.isEmpty {
            let strain = StrainCalculator.combineWorkoutStrains(day.workouts.map(\.strain))
            guard abs(strain - day.strain) > 0.001 else { continue }
            var recombined = day
            recombined.strain = strain
            do {
                try repository.saveDailyMetrics(recombined)
                updated += 1
            } catch {
                print("⚠️ Couldn't update strain for \(day.date.formatted(.dateTime.month().day())): \(error.localizedDescription)")
            }
        }
        print("🔁 Recombined strain for \(updated) days")
    }

    /// Prints the rebuild status and recovery diagnostics for stored history.
    func logRecoveryDiagnostics() {
        let today = Date().startOfDay
        let start = Calendar.current.date(byAdding: .day, value: -Self.historyRebuildDays, to: today)!
        print(needsRecoveryHistoryRebuild
              ? "🔁 History rebuild: pending for v\(Self.recoveryAlgorithmVersion)"
              : "🔁 History rebuild: up to date (v\(Self.recoveryAlgorithmVersion))")
        if let history = try? repository.fetchDailyMetrics(from: start, to: today) {
            RecoveryDiagnostics.log(history)
        }
    }
    
    /// Record that stored history was produced by the current recovery algorithm.
    func markRecoveryHistoryCurrent() {
        userDefaults.set(Self.recoveryAlgorithmVersion, forKey: recoveryAlgorithmVersionKey)
    }

    /// Sync specific date (with force refresh option)
    func syncDate(_ date: Date, forceRefresh: Bool = false) async {
        guard !isSyncing else { return }
        
        isSyncing = true
        syncError = nil
        
        do {
            print("🔄 Syncing data for \(date.formatted())... (force: \(forceRefresh))")
            
            let metrics = try await fetchEnhancedDailyMetrics(for: date, forceRefresh: forceRefresh)
            try repository.saveDailyMetrics(metrics)
            PhoneConnectivityManager.shared.pushToday(metrics) // ignores past days

            lastSyncDate = Date()
            print("✅ Sync completed successfully")
            
        } catch {
            print("❌ Sync failed: \(error)")
            syncError = error
        }
        
        isSyncing = false
    }
    
    /// Force refresh stress data only (lightweight refresh)
    func refreshStressData() async {
        print("🔄 Force refreshing stress data...")
        
        do {
            let today = Date().startOfDay
            let now = Date()
            
            let stressData = try await calculateDailyStress(
                for: today,
                startOfDay: today,
                endOfDay: now,
                forceRefresh: true
            )
            
            if var metrics = try? repository.fetchDailyMetrics(for: today) {
                metrics.averageStress = stressData.average
                metrics.maxStress = stressData.max
                metrics.stressReadings = stressData.readings
                metrics.timeInHighStress = stressData.timeInHigh
                metrics.timeInMediumStress = stressData.timeInMedium
                metrics.timeInLowStress = stressData.timeInLow
                metrics.lastUpdated = Date()
                
                try repository.saveDailyMetrics(metrics)
                
                lastStressDataFetch = Date()
                userDefaults.set(lastStressDataFetch, forKey: lastStressFetchKey)
                
                print("✅ Stress data refreshed: \(stressData.readings.count) readings")
            }
            
        } catch {
            print("❌ Failed to refresh stress data: \(error)")
        }
    }
        
    // MARK: - Enhanced Metrics Fetching with Stress

    /// Fetch all daily metrics including stress data.
    /// - Parameter reuseStoredStress: keep a past day's stored stress instead of recomputing
    ///   it. Used by the history rebuild: stress isn't affected and is the slowest step.
    private func fetchEnhancedDailyMetrics(
        for date: Date,
        forceRefresh: Bool = false,
        reuseStoredStress: Bool = false
    ) async throws -> SimpleDailyMetrics {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        print("📊 Fetching enhanced metrics for \(date.formatted())... (force: \(forceRefresh))")
        
        // 1. Get existing metrics or create new
        let previousMetrics = try? repository.fetchDailyMetrics(for: date)
        var metrics = previousMetrics ?? SimpleDailyMetrics(date: date)
        
        // Check if we should skip fetching (unless force refresh)
        if !forceRefresh {
            let timeSinceUpdate = Date().timeIntervalSince(metrics.lastUpdated)
            if timeSinceUpdate < 60 {
                print("  ⭐️ Skipping - data recently updated (\(Int(timeSinceUpdate))s ago)")
                return metrics
            }
        }
        
        // 2. Fetch workouts and calculate strain
        print("  🏋️ Fetching workouts...")
        let hkWorkouts = try await healthKitManager.fetchWorkouts(from: startOfDay, to: endOfDay)
        
        // Get heart rate profile for strain calculation
        let restingHR = try await healthKitManager.fetchRestingHeartRate(for: date) ?? 60.0

        // Create workout summaries. Each workout keeps the profile it was first scored
        // with, so its strain only changes when the workout's own data changes.
        var workoutSummaries: [WorkoutSummary] = []
        for hkWorkout in hkWorkouts {
            let hrProfile = HeartRateProfileService.shared.profile(forWorkout: hkWorkout.uuid, restingHeartRate: restingHR)
            let summary = try await createWorkoutSummary(hkWorkout, hrProfile: hrProfile)
            workoutSummaries.append(summary)
        }

        // Calculate daily strain from the effective workout summaries so auto-cutoff
        // is reflected consistently in both totals and detail screens.
        let strain = StrainCalculator.combineWorkoutStrains(workoutSummaries.map(\.strain))
        
        // 3. Fetch last night's main sleep session (naps and tonight's sleep excluded)
        print("  😴 Fetching detailed sleep data...")
        let sleepData = try await healthKitManager.fetchMainSleep(for: date)
        let hasSleep = sleepData.totalSleepDuration > 0
        let sleepHours: Double? = hasSleep ? sleepData.totalSleepDuration / 3600 : nil
        
        // Nights before last night, most recent first
        let recentSleepDurations = try await fetchMultiNightSleepData(for: date, numberOfNights: 3)
        
        // 4. Fetch physiological metrics for this date (overnight where it matters)
        print("  ❤️ Fetching physiological metrics...")
        let overnightWindow = overnightWindow(for: date, sleepData: sleepData)
        async let hrvTask = calculateOvernightHRV(for: date, window: overnightWindow)
        async let rhrTask = healthKitManager.fetchRestingHeartRate(for: date)
        async let respRateTask = healthKitManager.fetchRespiratoryRate(from: overnightWindow.start, to: overnightWindow.end)
        async let vo2MaxTask = healthKitManager.fetchLatestVO2Max()
        
        let (hrv, rhr, respiratoryRate, vo2Max) = try await (hrvTask, rhrTask, respRateTask, vo2MaxTask)
        
        // 5. Fetch activity metrics
        print("  🚶 Fetching activity metrics...")
        async let stepsTask = healthKitManager.fetchStepCount(from: startOfDay, to: endOfDay)
        async let avgHRTask = calculateAverageHeartRate(for: date)
        
        let (steps, averageHR) = try await (stepsTask, avgHRTask)
        
        // 6. Calculate stress metrics
        var stressData: (average: Double, max: Double, readings: [StressReading], timeInHigh: Double, timeInMedium: Double, timeInLow: Double)?
        if reuseStoredStress, previousMetrics?.averageStress != nil {
            print("  😰 Reusing stored stress metrics")
        } else {
            print("  😰 Calculating stress metrics... (force: \(forceRefresh))")
            let computed = try await calculateDailyStress(
                for: date,
                startOfDay: startOfDay,
                endOfDay: endOfDay,
                forceRefresh: forceRefresh
            )
            stressData = (computed.average, computed.max, computed.readings, computed.timeInHigh, computed.timeInMedium, computed.timeInLow)
        }
        
        // 7. Calculate sleep metrics
        print("  📊 Calculating sleep metrics...")
        let sleepDebt = try await calculateSleepDebt(for: date, currentSleep: sleepHours)
        let sleepConsistency = try await calculateSleepConsistency(for: date)
        
        // 9. Update all metrics
        print("  💾 Updating metrics...")
        
        // Strain & Workouts
        metrics.strain = strain
        metrics.workouts = workoutSummaries
        
        // Sleep metrics — cleared when no sleep was recorded, so a re-sync never
        // leaves stale values from an earlier (possibly wrong) fetch behind.
        if hasSleep {
            metrics.sleepDuration = sleepHours
            metrics.sleepStart = sleepData.sleepStart
            metrics.sleepEnd = sleepData.sleepEnd
            metrics.timeInBed = sleepData.timeInBed / 3600
            metrics.sleepEfficiency = sleepData.sleepEfficiency
            metrics.restorativeSleepPercentage = sleepData.restorativeSleepPercentage
            metrics.restorativeSleepDuration = sleepData.restorativeSleepDuration / 3600
            metrics.sleepDebt = sleepDebt
            metrics.sleepConsistency = sleepConsistency
            metrics.recentSleepDurations = recentSleepDurations
        } else {
            metrics.sleepDuration = nil
            metrics.sleepStart = nil
            metrics.sleepEnd = nil
            metrics.timeInBed = nil
            metrics.sleepEfficiency = nil
            metrics.restorativeSleepPercentage = nil
            metrics.restorativeSleepDuration = nil
            metrics.sleepDebt = sleepDebt
            metrics.sleepConsistency = nil
            metrics.recentSleepDurations = recentSleepDurations
        }
        
        // Physiological metrics
        metrics.hrvAverage = hrv
        metrics.restingHeartRate = rhr
        metrics.respiratoryRate = respiratoryRate
        metrics.vo2Max = vo2Max
        
        // Activity metrics
        metrics.steps = steps
        metrics.activeCalories = workoutSummaries.reduce(0.0) { $0 + $1.calories }
        metrics.averageHeartRate = averageHR
        
        // ✅ Stress metrics (left as stored when reused)
        if let stressData {
            metrics.averageStress = stressData.average
            metrics.maxStress = stressData.max
            metrics.stressReadings = stressData.readings
            metrics.timeInHighStress = stressData.timeInHigh
            metrics.timeInMediumStress = stressData.timeInMedium
            metrics.timeInLowStress = stressData.timeInLow
        }
        
        // 10. Recovery — scored last, from the fields above, against the 28 days before `date`
        let recoveryResult = calculateRecovery(for: metrics)
        // A day with no HRV, RHR or sleep has no recovery, rather than a placeholder 50
        metrics.recovery = recoveryResult.hasCoreSignals ? recoveryResult.score : nil
        metrics.recoveryComponents = recoveryResult.components
        metrics.baselineMetrics = recoveryResult.baselines.asBaselineMetrics(for: date)

        // 11. CNS readiness — its own signals are stored in CNSStore, not Core Data
        await fetchCNSInputsIfNeeded(
            for: date,
            window: overnightWindow,
            deepSleepHours: hasSleep ? sleepData.deepSleepDuration / 3600 : nil,
            hasSleep: hasSleep
        )
        scoreCNS(for: metrics)

        // 12. Illness early-warning — also kept in its own store
        await fetchIllnessInputs(
            for: metrics,
            window: overnightWindow,
            awakeMinutes: hasSleep ? sleepData.awakeDuration / 60 : nil,
            hasSleep: hasSleep
        )
        let illnessResult = scoreIllness(for: date)

        metrics.lastUpdated = Date()

        print("✅ Enhanced metrics fetched successfully")
        print("   Recovery: \(String(format: "%.1f", recoveryResult.score))")
        print("   Stress: Avg=\(String(format: "%.1f", metrics.averageStress ?? 0)), Max=\(String(format: "%.1f", metrics.maxStress ?? 0))")

        sendActivityNotificationsIfNeeded(
            previousMetrics: previousMetrics,
            updatedMetrics: metrics
        )
        sendIllnessNotificationIfNeeded(illnessResult, for: date, sleepEnd: metrics.sleepEnd)

        return metrics
    }

    // MARK: - Activity Notifications

    private func sendActivityNotificationsIfNeeded(
        previousMetrics: SimpleDailyMetrics?,
        updatedMetrics: SimpleDailyMetrics
    ) {
        // Only today's activity is news. Re-syncing past days (backfills, history
        // rebuilds) must not replay sleep or workout notifications.
        guard Calendar.current.isDateInToday(updatedMetrics.date) else { return }
        let notificationService = NotificationService.shared

        // Sleep score notification when new sleep is detected
        if let sleepEnd = updatedMetrics.sleepEnd,
           let sleepDuration = updatedMetrics.sleepDuration,
           sleepDuration > 0 {

            let previousSleepEnd = previousMetrics?.sleepEnd
            let isNewSleepSession: Bool

            if let previousSleepEnd {
                isNewSleepSession = abs(sleepEnd.timeIntervalSince(previousSleepEnd)) > 60
            } else {
                isNewSleepSession = true
            }

            if isNewSleepSession {
                let sleepScore = calculateSleepScore(for: updatedMetrics)
                notificationService.notifySleepScore(
                    score: sleepScore,
                    durationHours: sleepDuration
                )
            }
        }

        // Workout notification for newly synced activities
        let previousWorkoutStartDates = Set(previousMetrics?.workouts.map { $0.startDate } ?? [])
        let newWorkouts = updatedMetrics.workouts.filter { workout in
            !previousWorkoutStartDates.contains(workout.startDate)
        }

        if let latestWorkout = newWorkouts.sorted(by: { $0.startDate < $1.startDate }).last {
            notificationService.notifyWorkoutCompletion(
                workout: latestWorkout,
                totalStrain: updatedMetrics.strain
            )
        }
    }

    /// Mirror the UI sleep score calculation so notifications match the dashboard
    private func calculateSleepScore(for metrics: SimpleDailyMetrics) -> Double {
        SleepScoreCalculator.score(for: metrics)
    }
    
    // MARK: - Recovery Calculation

    /// Scores `metrics` with the shared RecoveryCalculator path. History is fetched
    /// relative to the metrics' own date, so past days use their own baselines.
    private func calculateRecovery(for metrics: SimpleDailyMetrics) -> RecoveryResult {
        print("  🔋 Calculating recovery...")

        let day = metrics.date.startOfDay
        let historyStart = Calendar.current.date(byAdding: .day, value: -RecoveryBaselines.windowDays, to: day)!
        let history = (try? repository.fetchDailyMetrics(from: historyStart, to: day)) ?? []

        let result = RecoveryCalculator.evaluate(metrics: metrics, history: history)
        let c = result.components

        print("  ✅ Recovery calculated: \(String(format: "%.1f", result.score)) (baseline days: \(result.baselines.daysOfData))")
        func fmt(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "–" }
        print("    HRV: \(fmt(c.hrvScore)) | RHR: \(fmt(c.restingHRScore)) | Sleep: \(fmt(c.sleepScore)) | Load: \(fmt(c.trainingLoadScore)) | Resp: \(fmt(c.respiratoryRateScore))")

        return result
    }

    // MARK: - CNS Readiness

    /// Bump to refetch CNS inputs for recent history (e.g. after adding a signal).
    private static let cnsBackfillVersion = 2  // v2: wrist temperature query fixed
    private let cnsBackfillVersionKey = "cnsBackfillVersion"
    /// Enough history for 28-day baselines plus the 7-day HRV stability window.
    private static let cnsHistoryDays = 35

    /// Fetches the HealthKit signals only the CNS score uses. Past days are fetched once;
    /// the last 3 days are refetched because late-syncing watch data can still arrive.
    private func fetchCNSInputsIfNeeded(
        for date: Date,
        window: (start: Date, end: Date),
        deepSleepHours: Double?,
        hasSleep: Bool,
        force: Bool = false
    ) async {
        let calendar = Calendar.current
        let day = date.startOfDay
        let recentCutoff = calendar.date(byAdding: .day, value: -3, to: Date().startOfDay)!
        guard force || cnsStore.record(for: day)?.inputsFetchedAt == nil || day >= recentCutoff else { return }

        // RMSSD and temperature only make sense inside a real sleep window
        let rmssd = hasSleep ? ((try? await cnsQuery.fetchOvernightRMSSD(from: window.start, to: window.end)) ?? nil) : nil
        let temperature = hasSleep ? ((try? await cnsQuery.fetchWristTemperature(from: window.start, to: window.end)) ?? nil) : nil

        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: day)!
        let heartRateRecovery = (try? await cnsQuery.fetchHeartRateRecovery(from: yesterday, to: dayEnd)) ?? nil

        // Caffeine from 2 pm the day before until bedtime
        let caffeineStart = calendar.date(byAdding: .hour, value: 14, to: yesterday)!
        let caffeineEnd = hasSleep ? window.start : day
        let caffeine = caffeineEnd > caffeineStart
            ? ((try? await cnsQuery.fetchCaffeine(from: caffeineStart, to: caffeineEnd)) ?? nil)
            : nil

        cnsStore.update(day) { record in
            record.rmssd = rmssd
            record.deepSleepHours = (deepSleepHours ?? 0) > 0 ? deepSleepHours : nil
            record.wristTemperature = temperature
            record.heartRateRecovery = heartRateRecovery
            record.lateCaffeine = caffeine
            record.inputsFetchedAt = Date()
        }
        print("  🧠 CNS inputs: RMSSD \(rmssd.map { String(format: "%.0f", $0) } ?? "–") ms, deep \(deepSleepHours.map { String(format: "%.1f", $0) } ?? "–") h, wrist temp \(temperature.map { String(format: "%.2f °C", $0) } ?? "–")")
    }

    /// Scores the CNS readiness of `metrics`' day and stores the result.
    @discardableResult
    private func scoreCNS(for metrics: SimpleDailyMetrics) -> CNSResult {
        let day = metrics.date.startOfDay
        let start = Calendar.current.date(byAdding: .day, value: -Self.cnsHistoryDays, to: day)!
        var history = (try? repository.fetchDailyMetrics(from: start, to: day)) ?? []
        history.removeAll { $0.date.startOfDay == day }
        history.append(metrics)

        let result = CNSReadinessCalculator.evaluate(
            metrics: metrics,
            history: history,
            records: cnsStore.records(from: start, to: day),
            watchChecks: cnsStore.watchChecks(before: day),
            maxHeartRate: HeartRateProfileService.shared.maxHeartRate
        )
        cnsStore.update(day) { record in
            record.score = result.hasCoreSignals ? result.score : nil
            record.components = result.components
        }
        print("  🧠 CNS readiness: \(result.hasCoreSignals ? String(format: "%.0f", result.score) : "–")")
        return result
    }

    /// Rescores a stored day, e.g. after a watch check arrives.
    @discardableResult
    func rescoreCNS(for date: Date) -> CNSResult? {
        guard let metrics = try? repository.fetchDailyMetrics(for: date) else { return nil }
        return scoreCNS(for: metrics)
    }

    /// Stores a morning check from the watch and rescores that day.
    func applyWatchCNSCheck(_ check: CNSWatchCheck) {
        cnsStore.update(check.date) { $0.watchCheck = check }
        let result = rescoreCNS(for: check.date)
        print("🧠 Watch CNS check stored — taps \(check.tapsPerSecond.map { String(format: "%.1f/s", $0) } ?? "–"), HR rise \(check.orthostaticRise.map { String(format: "%.0f", $0) } ?? "–")")
        if let result, result.hasCoreSignals, Calendar.current.isDateInToday(check.date) {
            PhoneConnectivityManager.shared.sendCNSToWatch(result.score)
        }
    }

    /// One-time fetch of CNS inputs for the last 35 stored days, so baselines exist from
    /// the first day the feature is used. Days are then scored oldest first.
    func backfillCNSHistoryIfNeeded() async {
        guard userDefaults.integer(forKey: cnsBackfillVersionKey) < Self.cnsBackfillVersion else { return }
        let today = Date().startOfDay
        let start = Calendar.current.date(byAdding: .day, value: -Self.cnsHistoryDays, to: today)!
        guard let stored = try? repository.fetchDailyMetrics(from: start, to: today), !stored.isEmpty else { return }

        print("🧠 Backfilling CNS inputs for \(stored.count) days...")
        let days = stored.sorted { $0.date < $1.date }
        for metrics in days {
            let sleepData = try? await healthKitManager.fetchMainSleep(for: metrics.date)
            let hasSleep = (sleepData?.totalSleepDuration ?? 0) > 0
            let window = sleepData.map { overnightWindow(for: metrics.date, sleepData: $0) }
                ?? (metrics.date.startOfDay, Calendar.current.date(byAdding: .hour, value: 12, to: metrics.date.startOfDay)!)
            await fetchCNSInputsIfNeeded(
                for: metrics.date,
                window: window,
                deepSleepHours: hasSleep ? (sleepData?.deepSleepDuration ?? 0) / 3600 : nil,
                hasSleep: hasSleep,
                force: true
            )
        }
        for metrics in days {
            scoreCNS(for: metrics)
        }
        userDefaults.set(Self.cnsBackfillVersion, forKey: cnsBackfillVersionKey)
        print("✅ CNS backfill complete")
    }

    // MARK: - Illness Early-Warning

    /// Bump to refetch illness inputs for recent history (e.g. after adding a signal).
    private static let illnessBackfillVersion = 2  // v2: wrist temperature query fixed
    private let illnessBackfillVersionKey = "illnessBackfillVersion"
    private let illnessNotifiedDayKey = "illnessNotifiedDay"
    private let illnessNotifiedLevelKey = "illnessNotifiedLevel"
    /// 28-night baseline plus the 2-night gap and a little slack.
    private static let illnessHistoryDays = 32

    /// Stores the night's illness signals. Vitals already on `metrics` are copied every
    /// sync; the extra HealthKit queries (sleeping HR, SpO2) run once for past days and
    /// again for the last 3 days, since late-syncing watch data can still arrive.
    private func fetchIllnessInputs(
        for metrics: SimpleDailyMetrics,
        window: (start: Date, end: Date),
        awakeMinutes: Double?,
        hasSleep: Bool,
        force: Bool = false
    ) async {
        let calendar = Calendar.current
        let day = metrics.date.startOfDay
        let recentCutoff = calendar.date(byAdding: .day, value: -3, to: Date().startOfDay)!
        let existing = illnessStore.record(for: day)
        let needsFetch = force || existing?.inputsFetchedAt == nil || day >= recentCutoff

        var sleepingHR: (mean: Double, min: Double)?
        var spo2: (mean: Double, min: Double)?
        if needsFetch && hasSleep {
            if let samples = try? await healthKitManager.fetchContinuousHeartRate(from: window.start, to: window.end),
               !samples.isEmpty {
                let rates = samples.map(\.heartRate).sorted()
                // Lowest 10% average rather than a single minimum, which is often a glitch
                let low = rates.prefix(max(1, rates.count / 10))
                sleepingHR = (rates.reduce(0, +) / Double(rates.count), low.reduce(0, +) / Double(low.count))
            }
            spo2 = (try? await healthKitManager.fetchOxygenSaturation(from: window.start, to: window.end)) ?? nil
        }

        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        let priorStrain = (try? repository.fetchDailyMetrics(for: yesterday))?.strain

        illnessStore.update(day) { record in
            record.restingHR = metrics.restingHeartRate
            record.hrv = metrics.hrvAverage
            record.respiratoryRate = hasSleep ? metrics.respiratoryRate : nil
            record.wristTemperature = cnsStore.record(for: day)?.wristTemperature
            record.sleepEfficiency = metrics.sleepEfficiency
            record.awakeMinutes = awakeMinutes
            record.priorDayStrain = priorStrain
            if needsFetch {
                record.sleepingHRMean = sleepingHR?.mean
                record.sleepingHRMin = sleepingHR?.min
                record.spo2Mean = spo2?.mean
                record.spo2Min = spo2?.min
                record.inputsFetchedAt = Date()
            }
        }
    }

    /// Scores the illness risk of `date`'s night and stores the result.
    @discardableResult
    private func scoreIllness(for date: Date) -> IllnessResult? {
        let day = date.startOfDay
        guard let today = illnessStore.record(for: day) else { return nil }
        let start = Calendar.current.date(byAdding: .day, value: -Self.illnessHistoryDays, to: day)!
        let history = illnessStore.records(from: start, to: day).values.filter { $0.date < day }

        let result = IllnessRiskCalculator.evaluate(today: today, history: Array(history))
        illnessStore.update(day) { record in
            record.score = result.score
            record.level = result.level
            record.contributors = result.contributors
            record.signalsUsed = result.signalsUsed
        }
        let top = result.contributors.prefix(3).map { "\($0.kind.title) \($0.deltaText)" }.joined(separator: ", ")
        let temp = today.wristTemperature.map { String(format: "%.2f °C", $0) } ?? "–"
        print("  🤒 Illness risk \(day.formatted(.dateTime.month().day())): \(result.score.map { String(format: "%.0f", $0) } ?? "–") (\(result.level?.rawValue ?? "no baseline"), \(result.signalsUsed)/\(IllnessSignalKind.allCases.count) signals, temp \(temp)) \(top)")
        return result
    }

    /// Notifies once per day, only for today, after waking, and only when the level
    /// rises to Elevated or High (a later rise from Elevated to High notifies again).
    private func sendIllnessNotificationIfNeeded(_ result: IllnessResult?, for date: Date, sleepEnd: Date?) {
        guard Calendar.current.isDateInToday(date),
              let result, let level = result.level, level >= .elevated,
              let sleepEnd, sleepEnd <= Date() else { return }

        let today = Date().startOfDay
        let notifiedDay = userDefaults.object(forKey: illnessNotifiedDayKey) as? Date
        let notifiedLevel = (userDefaults.string(forKey: illnessNotifiedLevelKey)).flatMap(IllnessRiskLevel.init(rawValue:))
        if notifiedDay == today, let notifiedLevel, notifiedLevel >= level { return }

        userDefaults.set(today, forKey: illnessNotifiedDayKey)
        userDefaults.set(level.rawValue, forKey: illnessNotifiedLevelKey)
        NotificationService.shared.notifyIllnessRisk(level: level, contributors: result.contributors)
    }

    /// Stores a symptom check-in from the phone or the watch. Symptoms don't change the
    /// vitals score; they're shown next to it and kept as labels for later tuning.
    func applySymptomCheck(_ check: IllnessSymptomCheck) {
        illnessStore.update(check.date) { $0.symptoms = check }
        let reported = check.reportedSymptoms.map(\.title).joined(separator: ", ")
        print("🤒 Symptom check (\(check.source)) stored — \(check.feeling.title)\(reported.isEmpty ? "" : ": \(reported)")")
    }

    /// One-time fetch of illness inputs for stored history, so a baseline exists from the
    /// first day the feature is used. Nights are then scored oldest first.
    func backfillIllnessHistoryIfNeeded() async {
        guard userDefaults.integer(forKey: illnessBackfillVersionKey) < Self.illnessBackfillVersion else { return }
        let today = Date().startOfDay
        let start = Calendar.current.date(byAdding: .day, value: -Self.illnessHistoryDays, to: today)!
        guard let stored = try? repository.fetchDailyMetrics(from: start, to: today), !stored.isEmpty else { return }

        print("🤒 Backfilling illness inputs for \(stored.count) days...")
        let days = stored.sorted { $0.date < $1.date }
        for metrics in days {
            let sleepData = try? await healthKitManager.fetchMainSleep(for: metrics.date)
            let hasSleep = (sleepData?.totalSleepDuration ?? 0) > 0
            let window = sleepData.map { overnightWindow(for: metrics.date, sleepData: $0) }
                ?? (metrics.date.startOfDay, Calendar.current.date(byAdding: .hour, value: 12, to: metrics.date.startOfDay)!)
            await fetchIllnessInputs(
                for: metrics,
                window: window,
                awakeMinutes: hasSleep ? (sleepData?.awakeDuration ?? 0) / 60 : nil,
                hasSleep: hasSleep,
                force: true
            )
        }
        for metrics in days {
            scoreIllness(for: metrics.date)
        }
        userDefaults.set(Self.illnessBackfillVersion, forKey: illnessBackfillVersionKey)
        print("✅ Illness backfill complete")
    }

    // MARK: - ✅ NEW: Multi-Night Sleep Fetching

    /// Fetch sleep duration for the last N nights
    private func fetchMultiNightSleepData(for date: Date, numberOfNights: Int) async throws -> [Double] {
        let calendar = Calendar.current
        var sleepDurations: [Double] = []
        
        // Start at 1: last night itself is scored separately
        for i in 1...numberOfNights {
            let targetDate = calendar.date(byAdding: .day, value: -i, to: date)!
            
            if let metrics = try? repository.fetchDailyMetrics(for: targetDate),
               let duration = metrics.sleepDuration {
                sleepDurations.append(duration)
            }
        }
        
        print("  📊 Retrieved \(sleepDurations.count) nights of sleep data")
        return sleepDurations
    }
    
    // MARK: - Stress Calculation Methods

    /// Calculate all stress metrics for a day
    private func calculateDailyStress(
        for date: Date,
        startOfDay: Date,
        endOfDay: Date,
        forceRefresh: Bool = false
    ) async throws -> (average: Double, max: Double, readings: [StressReading], timeInHigh: Double, timeInMedium: Double, timeInLow: Double) {
        
        do {
            print("  📊 Fetching stress context data from HealthKit...")
            
            let now = Date()
            let queryEndTime = Calendar.current.isDateInToday(date) ? now : endOfDay
            print("    Time range: \(startOfDay.formatted(date: .omitted, time: .shortened)) to \(queryEndTime.formatted(date: .omitted, time: .shortened))")
            
            let contextData = try await stressQuery.fetchStressContextData(from: startOfDay, to: queryEndTime)
            
            print("    HRV samples: \(contextData.hrvReadings.count)")
            print("    Baseline RHR: \(contextData.baselineRestingHeartRate ?? 0)")
            print("    Baseline HRV: \(contextData.baselineHRV ?? 0)")
            
            guard contextData.baselineRestingHeartRate != nil else {
                print("  ⚠️ No baseline heart rate available for stress calculation")
                return (0, 0, [], 0, 0, 0)
            }
            
            let stressMetrics = StressCalculator.calculateDailyStress(
                from: contextData,
                date: date
            )
            
            print("    Raw stress metrics calculated: \(stressMetrics.count)")
            
            let nonExerciseMetrics = stressMetrics.filter { !$0.isExerciseRelated }
            
            print("    Non-exercise metrics: \(nonExerciseMetrics.count)")
            
            guard !nonExerciseMetrics.isEmpty else {
                print("  ℹ️ No valid stress readings for this day")
                return (0, 0, [], 0, 0, 0)
            }
            
            let avgStress = nonExerciseMetrics.reduce(0.0) { $0 + $1.stressLevel } / Double(nonExerciseMetrics.count)
            let maxStress = nonExerciseMetrics.map { $0.stressLevel }.max() ?? 0
            
            let highStressReadings = nonExerciseMetrics.filter { $0.stressLevel >= 2.0 }
            let mediumStressReadings = nonExerciseMetrics.filter { $0.stressLevel >= 1.0 && $0.stressLevel < 2.0 }
            let lowStressReadings = nonExerciseMetrics.filter { $0.stressLevel < 1.0 }
            
            let timeInHigh = Double(highStressReadings.count * 5) / 60.0
            let timeInMedium = Double(mediumStressReadings.count * 5) / 60.0
            let timeInLow = Double(lowStressReadings.count * 5) / 60.0
            
            let readings = nonExerciseMetrics.map { StressReading(from: $0) }
            
            if let firstReading = readings.first, let lastReading = readings.last {
                print("    Reading time range: \(firstReading.timestamp.formatted(date: .omitted, time: .shortened)) to \(lastReading.timestamp.formatted(date: .omitted, time: .shortened))")
            }
            
            print("  ✅ Stress calculated: avg=\(String(format: "%.1f", avgStress)), max=\(String(format: "%.1f", maxStress))")
            print("    Distribution - Low: \(String(format: "%.1f", timeInLow))h, Med: \(String(format: "%.1f", timeInMedium))h, High: \(String(format: "%.1f", timeInHigh))h")
            
            lastStressDataFetch = Date()
            userDefaults.set(lastStressDataFetch, forKey: lastStressFetchKey)
            
            return (avgStress, maxStress, readings, timeInHigh, timeInMedium, timeInLow)
            
        } catch {
            print("  ⚠️ Error calculating stress: \(error.localizedDescription)")
            return (0, 0, [], 0, 0, 0)
        }
    }

    // MARK: - Helper Methods for Other Metrics

    /// Calculate average HRV for a day
    /// The overnight window used for HRV and respiratory rate: last night's sleep when
    /// recorded, otherwise midnight to noon.
    private func overnightWindow(for date: Date, sleepData: HealthKitManager.SleepData) -> (start: Date, end: Date) {
        if let start = sleepData.sleepStart, let end = sleepData.sleepEnd, end > start {
            return (start, end)
        }
        let dayStart = Calendar.current.startOfDay(for: date)
        return (dayStart, Calendar.current.date(byAdding: .hour, value: 12, to: dayStart)!)
    }

    /// Overnight HRV: geometric mean of every SDNN reading in the overnight window. A single
    /// ~1-minute reading is very noisy; averaging in log space matches how HRV is scored.
    /// Falls back to the whole day's readings when none were taken overnight.
    private func calculateOvernightHRV(for date: Date, window: (start: Date, end: Date)) async throws -> Double? {
        var readings = try await hrvQuery.fetchHRVReadings(from: window.start, to: window.end)
        var label = "overnight"

        if readings.isEmpty {
            let dayStart = Calendar.current.startOfDay(for: date)
            let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)!
            readings = try await hrvQuery.fetchHRVReadings(from: dayStart, to: dayEnd)
            label = "all-day"
        }

        let valid = readings.filter { $0 > 0 }
        guard !valid.isEmpty else {
            print("  ⚠️ No HRV readings found for \(date.formatted(.dateTime.month().day()))")
            return nil
        }

        let geometricMean = exp(valid.map { log($0) }.reduce(0, +) / Double(valid.count))
        print("  ✅ HRV (\(label), \(valid.count) readings) for \(date.formatted(.dateTime.month().day())): \(String(format: "%.1f", geometricMean)) ms")
        return geometricMean
    }

    /// Calculate average heart rate for the entire day
    private func calculateAverageHeartRate(for date: Date) async throws -> Double? {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        let heartRateData = try await healthKitManager.fetchContinuousHeartRate(from: startOfDay, to: endOfDay)
        
        guard !heartRateData.isEmpty else { return nil }
        
        let sum = heartRateData.reduce(0.0) { $0 + $1.heartRate }
        return sum / Double(heartRateData.count)
    }

    /// Calculate cumulative sleep debt over the last 7 days
    private func calculateSleepDebt(for date: Date, currentSleep: Double?) async throws -> Double {
        let optimalSleep = 8.0
        
        let calendar = Calendar.current
        // Previous 6 nights + tonight = a 7-night total. Today's stored row is
        // excluded so a re-sync doesn't count today's deficit twice.
        let sixDaysAgo = calendar.date(byAdding: .day, value: -6, to: date)!
        let weekMetrics = ((try? repository.fetchDailyMetrics(from: sixDaysAgo, to: date)) ?? [])
            .filter { $0.date.startOfDay < date.startOfDay }

        var totalDebt = 0.0
        for dayMetrics in weekMetrics {
            if let sleep = dayMetrics.sleepDuration {
                let dailyDebt = max(0, optimalSleep - sleep)
                totalDebt += dailyDebt
            }
        }
        
        // No recorded sleep is unknown, not a full night's deficit
        if let currentSleep {
            totalDebt += max(0, optimalSleep - currentSleep)
        }
        
        return totalDebt
    }

    /// Calculate sleep consistency score based on bedtime variance
    private func calculateSleepConsistency(for date: Date) async throws -> Double {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: date)!
        let weekMetrics = (try? repository.fetchDailyMetrics(from: weekAgo, to: date)) ?? []
        
        let sleepTimes = weekMetrics.compactMap { $0.sleepStart }
        
        guard sleepTimes.count >= 3 else {
            print("  ⚠️ Not enough sleep data for consistency calculation")
            return 0
        }
        
        let avgTime = sleepTimes.reduce(0.0) { sum, time in
            let hour = Double(calendar.component(.hour, from: time))
            let minute = Double(calendar.component(.minute, from: time))
            return sum + (hour + minute / 60.0)
        } / Double(sleepTimes.count)
        
        let variance = sleepTimes.reduce(0.0) { sum, time in
            let hour = Double(calendar.component(.hour, from: time))
            let minute = Double(calendar.component(.minute, from: time))
            let timeValue = hour + minute / 60.0
            let diff = abs(timeValue - avgTime)
            return sum + (diff * diff)
        } / Double(sleepTimes.count)
        
        let standardDeviation = sqrt(variance)
        
        let maxStdDev = 2.0
        let consistency = max(0, min(100, (1 - standardDeviation / maxStdDev) * 100))
        
        print("  📊 Sleep consistency: \(Int(consistency))%")
        
        return consistency
    }
    
    // MARK: - Workout Summary Creation

    private func createWorkoutSummary(_ workout: HKWorkout, hrProfile: HeartRateProfile) async throws -> WorkoutSummary {
        let heartRateSamples = try await workoutQuery.fetchHeartRateSamples(for: workout)
        let manager = WorkoutCutoffManager.shared   // both are @MainActor — no await needed

        // Determine the effective end date based on cutoff detection + user decisions.
        let effectiveEndDate: Date
        if let detection = WorkoutAutoCutoff.detectCutoff(for: workout, heartRateSamples: heartRateSamples) {
            if manager.isAccepted(workout.uuid) {
                // User already confirmed the trim — apply it.
                effectiveEndDate = detection.suggestedEndDate
            } else if manager.isRejected(workout.uuid) {
                // User explicitly said "keep the full workout" — honour that.
                effectiveEndDate = workout.endDate
            } else {
                // First time we're seeing this cutoff — queue it for user review
                // and use the original end date for now so nothing is lost.
                let pending = PendingWorkoutCutoff(
                    id: UUID(),
                    workoutId: workout.uuid,
                    workoutTypeRaw: workout.workoutActivityType.rawValue,
                    startDate: workout.startDate,
                    originalEndDate: workout.endDate,
                    suggestedEndDate: detection.suggestedEndDate,
                    lowHRStartDate: detection.lowHRStartDate
                )
                manager.add(pending)
                effectiveEndDate = workout.endDate
            }
        } else {
            effectiveEndDate = workout.endDate
        }

        let trimmedHeartRateSamples = heartRateSamples.filter { $0.date <= effectiveEndDate }
        let heartRateData = trimmedHeartRateSamples.map(\.heartRate)
        let effectiveDuration = max(0, effectiveEndDate.timeIntervalSince(workout.startDate))
        let averageHeartRate = heartRateData.isEmpty ? nil : heartRateData.reduce(0.0, +) / Double(heartRateData.count)
        let minHeartRate = heartRateData.min()

        let workoutStrain = await StrainCalculator.calculateWorkoutStrain(
            workout: workout,
            hrProfile: hrProfile,
            heartRateData: heartRateData,
            durationOverride: effectiveDuration,
            averageHeartRateOverride: averageHeartRate,
            minHeartRateOverride: minHeartRate,
            distanceOverride: workout.totalDistance?.doubleValue(for: .meter())
        )
        let avgHR = averageHeartRate
        let maxHR = heartRateData.max()
        
        let intensity = avgHR.map {
            StrainCalculator.calculateHRIntensity(
                avgHR: $0,
                minHR: minHeartRate,
                profile: hrProfile
            )
        }
        
        let calories: Double
        if let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
           let energyStats = workout.statistics(for: energyType),
           let energySum = energyStats.sumQuantity() {
            calories = energySum.doubleValue(for: .kilocalorie())
        } else {
            calories = 0
        }
        
        return WorkoutSummary(
            // The HealthKit UUID, so a stored summary can be traced back to its workout
            // (e.g. to remove one recorded by accident)
            id: workout.uuid,
            workoutType: workout.workoutActivityType,
            startDate: workout.startDate,
            endDate: effectiveEndDate,
            duration: effectiveDuration,
            distance: workout.totalDistance?.doubleValue(for: .meter()),
            calories: calories,
            averageHeartRate: avgHR,
            maxHeartRate: maxHR,
            swimmingStrokeStyle: nil,
            lapCount: nil,
            strain: workoutStrain,
            heartRateIntensity: intensity
        )
    }
    
    private func updateLastSyncDate() {
        lastSyncDate = Date()
        userDefaults.set(lastSyncDate, forKey: lastSyncKey)
    }
    
}

// MARK: - Async/Await Support
extension DataSyncService {
    
    /// Async version of saveDailyMetrics
    func saveDailyMetricsAsync(_ metrics: SimpleDailyMetrics) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    try self.repository.saveDailyMetrics(metrics)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    
    /// Async version of fetchDailyMetrics
    func fetchDailyMetricsAsync(for date: Date) async throws -> SimpleDailyMetrics? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    let metrics = try self.repository.fetchDailyMetrics(for: date)
                    continuation.resume(returning: metrics)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
