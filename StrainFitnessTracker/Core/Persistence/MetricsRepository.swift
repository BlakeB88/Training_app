//
//  MetricsRepository.swift
//  StrainFitnessTracker
//
//  Created by Blake Burnley on 10/7/25.
//  Updated: 10/10/25 - Added stress metrics support
//

import Foundation
import CoreData
import HealthKit

/// Repository for managing DailyMetrics and WorkoutRecord persistence
class MetricsRepository {
    
    // MARK: - Properties
    private let coreDataStack: CoreDataStack
    
    // MARK: - Initialization
    init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
    }
    
    // MARK: - Daily Metrics Operations
    
    /// Save or update daily metrics
    func saveDailyMetrics(_ metrics: SimpleDailyMetrics) throws {
        let context = coreDataStack.viewContext
        
        // Check if entity already exists
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.predicate = NSPredicate(format: "date == %@", metrics.date.startOfDay as NSDate)
        
        let entity: DailyMetricsEntity
        if let existing = try context.fetch(fetchRequest).first {
            entity = existing
        } else {
            entity = DailyMetricsEntity(context: context)
            entity.id = metrics.id
            entity.date = metrics.date.startOfDay
        }
        
        // Update existing properties
        entity.strain = metrics.strain
        entity.recovery = metrics.recovery ?? 0
        entity.sleepDuration = metrics.sleepDuration ?? 0
        entity.sleepStart = metrics.sleepStart ?? metrics.date
        entity.sleepEnd = metrics.sleepEnd
        entity.hrvAverage = metrics.hrvAverage ?? 0
        entity.restingHeartRate = metrics.restingHeartRate ?? 0
        entity.lastUpdated = metrics.lastUpdated
        entity.recoveryComponentsData = metrics.recoveryComponents.flatMap { try? JSONEncoder().encode($0) }
        
        // Save new health metrics
        entity.timeInBed = metrics.timeInBed ?? 0
        entity.sleepEfficiency = metrics.sleepEfficiency ?? 0
        entity.restorativeSleepPercentage = metrics.restorativeSleepPercentage ?? 0
        entity.sleepDebt = metrics.sleepDebt ?? 0
        entity.sleepConsistency = metrics.sleepConsistency ?? 0
        entity.respiratoryRate = metrics.respiratoryRate ?? 0
        entity.vo2Max = metrics.vo2Max ?? 0
        entity.steps = Int32(metrics.steps ?? 0)
        entity.activeCalories = metrics.activeCalories ?? 0
        entity.averageHeartRate = metrics.averageHeartRate ?? 0
        
        // ✨ NEW: Save stress metrics
        entity.averageStress = metrics.averageStress ?? 0
        entity.maxStress = metrics.maxStress ?? 0
        entity.timeInHighStress = metrics.timeInHighStress ?? 0
        entity.timeInMediumStress = metrics.timeInMediumStress ?? 0
        entity.timeInLowStress = metrics.timeInLowStress ?? 0
        
        // ✨ NEW: Save stress readings as JSON
        if let readings = metrics.stressReadings {
            entity.stressReadingsData = try? JSONEncoder().encode(readings)
        } else {
            entity.stressReadingsData = nil
        }
        
        // Delete existing workouts and recreate
        if let existingWorkouts = entity.workouts as? Set<WorkoutRecordEntity> {
            existingWorkouts.forEach { context.delete($0) }
        }
        
        // Add workouts
        for workout in metrics.workouts {
            let workoutEntity = WorkoutRecordEntity(context: context)
            workoutEntity.id = workout.id
            workoutEntity.workoutTypeRawValue = Int64(workout.workoutType.rawValue)
            workoutEntity.startDate = workout.startDate
            workoutEntity.endDate = workout.endDate
            workoutEntity.duration = workout.duration
            workoutEntity.distance = workout.distance ?? 0
            workoutEntity.calories = workout.calories
            workoutEntity.averageHeartRate = workout.averageHeartRate ?? 0
            workoutEntity.maxHeartRate = workout.maxHeartRate ?? 0
            workoutEntity.strain = workout.strain
            workoutEntity.heartRateIntensity = workout.heartRateIntensity ?? 0
            
            if let strokeStyle = workout.swimmingStrokeStyle {
                workoutEntity.swimmingStrokeStyleRawValue = Int32(strokeStyle.rawValue)
            }
            if let lapCount = workout.lapCount {
                workoutEntity.lapCount = Int32(lapCount)
            }
            
            workoutEntity.dailyMetrics = entity
        }
        
        coreDataStack.saveContext()
    }
    
    /// Fetch daily metrics for a specific date
    func fetchDailyMetrics(for date: Date) throws -> SimpleDailyMetrics? {
        let context = coreDataStack.viewContext
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.predicate = NSPredicate(format: "date == %@", date.startOfDay as NSDate)
        // If duplicate rows exist for the day, deterministically use the newest.
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "lastUpdated", ascending: false)]

        guard let entity = try context.fetch(fetchRequest).first else {
            return nil
        }

        return convertToSimpleDailyMetrics(entity)
    }
    
    /// Fetch daily metrics for a date range
    func fetchDailyMetrics(from startDate: Date, to endDate: Date) throws -> [SimpleDailyMetrics] {
        let context = coreDataStack.viewContext
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.predicate = NSPredicate(
            format: "date >= %@ AND date <= %@",
            startDate.startOfDay as NSDate,
            endDate.startOfDay as NSDate
        )
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]

        let entities = try context.fetch(fetchRequest)

        // Deduplicate to a single entity per calendar day. Concurrent saves across
        // Core Data contexts can leave more than one row for the same day, which would
        // otherwise render as multiple points per day in the weekly charts (stacked
        // recovery bars, a self-crossing HRV line, overlapping sleep labels). Keep the
        // most recently updated row for each day.
        var byDay: [Date: DailyMetricsEntity] = [:]
        for entity in entities {
            guard let day = entity.date?.startOfDay else { continue }
            if let existing = byDay[day] {
                let existingStamp = existing.lastUpdated ?? .distantPast
                let candidateStamp = entity.lastUpdated ?? .distantPast
                if candidateStamp >= existingStamp { byDay[day] = entity }
            } else {
                byDay[day] = entity
            }
        }

        return byDay.keys.sorted()
            .compactMap { byDay[$0] }
            .compactMap { convertToSimpleDailyMetrics($0) }
    }

    /// Fetch all daily metrics
    func fetchAllDailyMetrics() throws -> [SimpleDailyMetrics] {
        let context = coreDataStack.viewContext
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        
        let entities = try context.fetch(fetchRequest)
        return entities.compactMap { convertToSimpleDailyMetrics($0) }
    }
    
    /// Fetch recent daily metrics (last N days)
    func fetchRecentDailyMetrics(days: Int) throws -> [SimpleDailyMetrics] {
        let endDate = Date().startOfDay
        let startDate = Calendar.current.date(byAdding: .day, value: -days, to: endDate)!
        return try fetchDailyMetrics(from: startDate, to: endDate)
    }
    
    /// Delete daily metrics for a specific date
    func deleteDailyMetrics(for date: Date) throws {
        let context = coreDataStack.viewContext
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.predicate = NSPredicate(format: "date == %@", date.startOfDay as NSDate)
        
        if let entity = try context.fetch(fetchRequest).first {
            context.delete(entity)
            coreDataStack.saveContext()
        }
    }
    
    /// Delete all daily metrics
    func deleteAllDailyMetrics() throws {
        try coreDataStack.deleteAllData()
    }
    
    // MARK: - Workout Operations
    
    /// Fetch workouts for a specific date
    func fetchWorkouts(for date: Date) throws -> [WorkoutSummary] {
        guard let dailyMetrics = try fetchDailyMetrics(for: date) else {
            return []
        }
        return dailyMetrics.workouts
    }
    
    /// Fetch workouts for a date range
    func fetchWorkouts(from startDate: Date, to endDate: Date) throws -> [WorkoutSummary] {
        let dailyMetrics = try fetchDailyMetrics(from: startDate, to: endDate)
        return dailyMetrics.flatMap { $0.workouts }
    }
    
    /// Fetch workouts by type
    func fetchWorkouts(ofType type: HKWorkoutActivityType, from startDate: Date, to endDate: Date) throws -> [WorkoutSummary] {
        let workouts = try fetchWorkouts(from: startDate, to: endDate)
        return workouts.filter { $0.workoutType == type }
    }
    
    // MARK: - ✨ NEW: Stress Operations
    
    /// Fetch stress data for a specific date
    func fetchStressData(for date: Date) throws -> (average: Double?, max: Double?, readings: [StressReading]?) {
        guard let metrics = try fetchDailyMetrics(for: date) else {
            return (nil, nil, nil)
        }
        return (metrics.averageStress, metrics.maxStress, metrics.stressReadings)
    }
    
    /// Fetch stress data for a date range
    func fetchStressData(from startDate: Date, to endDate: Date) throws -> [(date: Date, average: Double, max: Double)] {
        let metrics = try fetchDailyMetrics(from: startDate, to: endDate)
        return metrics.compactMap { metric in
            guard let avg = metric.averageStress, let max = metric.maxStress else { return nil }
            return (metric.date, avg, max)
        }
    }
    
    /// Calculate average stress over a period
    func calculateAverageStress(from startDate: Date, to endDate: Date) throws -> Double? {
        let stressData = try fetchStressData(from: startDate, to: endDate)
        guard !stressData.isEmpty else { return nil }
        
        let totalStress = stressData.reduce(0.0) { $0 + $1.average }
        return totalStress / Double(stressData.count)
    }
    
    /// Get days with high stress (avg >= 2.0)
    func getHighStressDays(from startDate: Date, to endDate: Date) throws -> [Date] {
        let stressData = try fetchStressData(from: startDate, to: endDate)
        return stressData.filter { $0.average >= 2.0 }.map { $0.date }
    }
    
    // MARK: - Statistics Operations
    
    /// Calculate average strain over a period
    func calculateAverageStrain(from startDate: Date, to endDate: Date) throws -> Double? {
        let metrics = try fetchDailyMetrics(from: startDate, to: endDate)
        guard !metrics.isEmpty else { return nil }
        
        let totalStrain = metrics.reduce(0.0) { $0 + $1.strain }
        return totalStrain / Double(metrics.count)
    }
    
    /// Calculate average recovery over a period
    func calculateAverageRecovery(from startDate: Date, to endDate: Date) throws -> Double? {
        let metrics = try fetchDailyMetrics(from: startDate, to: endDate)
        let metricsWithRecovery = metrics.compactMap { $0.recovery }
        guard !metricsWithRecovery.isEmpty else { return nil }
        
        let totalRecovery = metricsWithRecovery.reduce(0.0, +)
        return totalRecovery / Double(metricsWithRecovery.count)
    }
    
    /// Get total workout count for a period
    func getTotalWorkoutCount(from startDate: Date, to endDate: Date) throws -> Int {
        let workouts = try fetchWorkouts(from: startDate, to: endDate)
        return workouts.count
    }
    
    /// Get total calories burned for a period
    func getTotalCalories(from startDate: Date, to endDate: Date) throws -> Double {
        let workouts = try fetchWorkouts(from: startDate, to: endDate)
        return workouts.reduce(0.0) { $0 + $1.calories }
    }
    
    /// Get total distance for a period
    func getTotalDistance(from startDate: Date, to endDate: Date) throws -> Double {
        let workouts = try fetchWorkouts(from: startDate, to: endDate)
        return workouts.compactMap { $0.distance }.reduce(0.0, +)
    }
    
    /// Get workout breakdown by type
    func getWorkoutBreakdown(from startDate: Date, to endDate: Date) throws -> [(type: String, count: Int, totalStrain: Double)] {
        let workouts = try fetchWorkouts(from: startDate, to: endDate)
        let grouped = Dictionary(grouping: workouts) { $0.workoutType }
        
        return grouped.map { type, workouts in
            let totalStrain = workouts.reduce(0.0) { $0 + $1.strain }
            return (type.name, workouts.count, totalStrain)
        }.sorted { $0.totalStrain > $1.totalStrain }
    }
    
    // MARK: - Batch Operations
    
    /// Save multiple daily metrics
    func saveDailyMetrics(_ metricsArray: [SimpleDailyMetrics]) throws {
        for metrics in metricsArray {
            try saveDailyMetrics(metrics)
        }
    }
    
    /// Update strain for a specific date
    func updateStrain(_ strain: Double, for date: Date) throws {
        guard let metrics = try fetchDailyMetrics(for: date) else {
            throw RepositoryError.metricsNotFound
        }
        
        let updatedMetrics = SimpleDailyMetrics(
            id: metrics.id,
            date: metrics.date,
            strain: strain,
            recovery: metrics.recovery,
            recoveryComponents: metrics.recoveryComponents,
            workouts: metrics.workouts,
            sleepDuration: metrics.sleepDuration,
            sleepStart: metrics.sleepStart,
            sleepEnd: metrics.sleepEnd,
            timeInBed: metrics.timeInBed,
            sleepEfficiency: metrics.sleepEfficiency,
            restorativeSleepPercentage: metrics.restorativeSleepPercentage,
            restorativeSleepDuration: metrics.restorativeSleepDuration,
            sleepDebt: metrics.sleepDebt,
            sleepConsistency: metrics.sleepConsistency,
            hrvAverage: metrics.hrvAverage,
            restingHeartRate: metrics.restingHeartRate,
            respiratoryRate: metrics.respiratoryRate,
            vo2Max: metrics.vo2Max,
            steps: metrics.steps,
            activeCalories: metrics.activeCalories,
            averageHeartRate: metrics.averageHeartRate,
            averageStress: metrics.averageStress,
            maxStress: metrics.maxStress,
            stressReadings: metrics.stressReadings,
            timeInHighStress: metrics.timeInHighStress,
            timeInMediumStress: metrics.timeInMediumStress,
            timeInLowStress: metrics.timeInLowStress,
            baselineMetrics: metrics.baselineMetrics,
            lastUpdated: Date()
        )
        
        try saveDailyMetrics(updatedMetrics)
    }
    
    /// Update recovery for a specific date
    func updateRecovery(_ recovery: Double, components: RecoveryComponents, for date: Date) throws {
        guard let metrics = try fetchDailyMetrics(for: date) else {
            throw RepositoryError.metricsNotFound
        }
        
        let updatedMetrics = metrics.withUpdatedRecovery(recovery, components: components)
        try saveDailyMetrics(updatedMetrics)
    }
    
    /// Rewrites only the recovery score and its breakdown for many days in a single save,
    /// leaving every other column (sleep, workouts, stress…) untouched. A nil score clears it.
    func updateRecoveryScores(_ updates: [(date: Date, recovery: Double?, components: RecoveryComponents?)]) throws {
        guard let first = updates.map(\.date).min(), let last = updates.map(\.date).max() else { return }

        let context = coreDataStack.viewContext
        let fetchRequest = NSFetchRequest<DailyMetricsEntity>(entityName: "DailyMetricsEntity")
        fetchRequest.predicate = NSPredicate(
            format: "date >= %@ AND date <= %@",
            first.startOfDay as NSDate,
            last.startOfDay as NSDate
        )
        let entitiesByDay = Dictionary(grouping: try context.fetch(fetchRequest)) { $0.date?.startOfDay }

        let encoder = JSONEncoder()
        for update in updates {
            // Includes any duplicate rows for the day, so whichever one is read back agrees
            for entity in entitiesByDay[update.date.startOfDay] ?? [] {
                entity.recovery = update.recovery ?? 0
                entity.recoveryComponentsData = update.components.flatMap { try? encoder.encode($0) }
            }
        }

        coreDataStack.saveContext()
    }

    // MARK: - Helper Methods

    private func convertToSimpleDailyMetrics(_ entity: DailyMetricsEntity) -> SimpleDailyMetrics? {
        guard let id = entity.id, let date = entity.date else {
            return nil
        }
        
        // Convert workouts
        let workoutEntities = (entity.workouts as? Set<WorkoutRecordEntity>) ?? []
        let workouts = workoutEntities.compactMap { convertToWorkoutSummary($0) }
            .sorted { $0.startDate < $1.startDate }
        
        // ✨ NEW: Decode stress readings
        var stressReadings: [StressReading]?
        if let data = entity.stressReadingsData {
            stressReadings = try? JSONDecoder().decode([StressReading].self, from: data)
        }
        
        let recoveryComponents = entity.recoveryComponentsData
            .flatMap { try? JSONDecoder().decode(RecoveryComponents.self, from: $0) }
        
        // sleepStart is a required column, so days without sleep are saved with the
        // day's midnight as a placeholder. Don't surface that as a real bedtime.
        let sleepStart = (entity.sleepEnd == nil && entity.sleepStart == date) ? nil : entity.sleepStart
        
        return SimpleDailyMetrics(
            id: id,
            date: date,
            strain: entity.strain,
            recovery: entity.recovery > 0 ? entity.recovery : nil,
            recoveryComponents: recoveryComponents,
            workouts: workouts,
            
            // Sleep metrics
            sleepDuration: entity.sleepDuration > 0 ? entity.sleepDuration : nil,
            sleepStart: sleepStart,
            sleepEnd: entity.sleepEnd,
            timeInBed: entity.timeInBed > 0 ? entity.timeInBed : nil,
            sleepEfficiency: entity.sleepEfficiency > 0 ? entity.sleepEfficiency : nil,
            restorativeSleepPercentage: entity.restorativeSleepPercentage > 0 ? entity.restorativeSleepPercentage : nil,
            restorativeSleepDuration: nil,
            sleepDebt: entity.sleepDebt > 0 ? entity.sleepDebt : nil,
            sleepConsistency: entity.sleepConsistency > 0 ? entity.sleepConsistency : nil,
            
            // Physiological metrics
            hrvAverage: entity.hrvAverage > 0 ? entity.hrvAverage : nil,
            restingHeartRate: entity.restingHeartRate > 0 ? entity.restingHeartRate : nil,
            respiratoryRate: entity.respiratoryRate > 0 ? entity.respiratoryRate : nil,
            vo2Max: entity.vo2Max > 0 ? entity.vo2Max : nil,
            
            // Activity metrics
            steps: entity.steps > 0 ? Int(entity.steps) : nil,
            activeCalories: entity.activeCalories > 0 ? entity.activeCalories : nil,
            averageHeartRate: entity.averageHeartRate > 0 ? entity.averageHeartRate : nil,
            
            // ✨ NEW: Stress metrics
            averageStress: entity.averageStress > 0 ? entity.averageStress : nil,
            maxStress: entity.maxStress > 0 ? entity.maxStress : nil,
            stressReadings: stressReadings,
            timeInHighStress: entity.timeInHighStress > 0 ? entity.timeInHighStress : nil,
            timeInMediumStress: entity.timeInMediumStress > 0 ? entity.timeInMediumStress : nil,
            timeInLowStress: entity.timeInLowStress > 0 ? entity.timeInLowStress : nil,
            
            baselineMetrics: nil,
            lastUpdated: entity.lastUpdated ?? Date()
        )
    }
    
    private func convertToWorkoutSummary(_ entity: WorkoutRecordEntity) -> WorkoutSummary? {
        guard let id = entity.id,
              let startDate = entity.startDate,
              let endDate = entity.endDate else {
            return nil
        }
        
        let workoutType = HKWorkoutActivityType(rawValue: UInt(entity.workoutTypeRawValue)) ?? .other
        
        var swimmingStroke: HKSwimmingStrokeStyle?
        if entity.swimmingStrokeStyleRawValue > 0 {
            swimmingStroke = HKSwimmingStrokeStyle(rawValue: Int(entity.swimmingStrokeStyleRawValue))
        }
        
        return WorkoutSummary(
            id: id,
            workoutType: workoutType,
            startDate: startDate,
            endDate: endDate,
            duration: entity.duration,
            distance: entity.distance > 0 ? entity.distance : nil,
            calories: entity.calories,
            averageHeartRate: entity.averageHeartRate > 0 ? entity.averageHeartRate : nil,
            maxHeartRate: entity.maxHeartRate > 0 ? entity.maxHeartRate : nil,
            swimmingStrokeStyle: swimmingStroke,
            lapCount: entity.lapCount > 0 ? Int(entity.lapCount) : nil,
            strain: entity.strain,
            heartRateIntensity: entity.heartRateIntensity > 0 ? entity.heartRateIntensity : nil
        )
    }
}

// MARK: - Repository Error
enum RepositoryError: Error {
    case metricsNotFound
    case invalidData
    case saveFailed
    
    var localizedDescription: String {
        switch self {
        case .metricsNotFound:
            return "Daily metrics not found for the specified date"
        case .invalidData:
            return "Invalid data provided"
        case .saveFailed:
            return "Failed to save data"
        }
    }
}

// MARK: - Async/Await Support
extension MetricsRepository {
    
    /// Async version of saveDailyMetrics
    func saveDailyMetricsAsync(_ metrics: SimpleDailyMetrics) async throws {
        try await withCheckedThrowingContinuation { continuation in
            coreDataStack.performBackgroundTask { _ in
                do {
                    try self.saveDailyMetrics(metrics)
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
            coreDataStack.performBackgroundTask { _ in
                do {
                    let metrics = try self.fetchDailyMetrics(for: date)
                    continuation.resume(returning: metrics)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
