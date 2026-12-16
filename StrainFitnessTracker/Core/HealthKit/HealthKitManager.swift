//
//  HealthKitManager.swift (UPDATED WITH STRESS MONITORING)
//  StrainFitnessTracker
//
//  Created by Blake Burnley on 10/1/25.
//  Updated: 10/8/25 - Added stress monitoring capabilities
//

import Foundation
import HealthKit
import Combine

class HealthKitManager: ObservableObject {
    static let shared = HealthKitManager()
    
    let healthStore = HKHealthStore()
    @Published private(set) var isAuthorized = false
    
    // MARK: - HealthKit Types
    
    private let typesToRead: Set<HKObjectType> = [
        HKObjectType.workoutType(),
        HKObjectType.quantityType(forIdentifier: .heartRate)!,
        HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!,
        HKObjectType.quantityType(forIdentifier: .restingHeartRate)!,
        HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
        HKObjectType.quantityType(forIdentifier: .distanceSwimming)!,
        HKObjectType.quantityType(forIdentifier: .respiratoryRate)!,
        HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
        HKObjectType.quantityType(forIdentifier: .stepCount)!,
        HKObjectType.quantityType(forIdentifier: .vo2Max)!,
        HKObjectType.quantityType(forIdentifier: .dietaryEnergyConsumed)!,
        HKObjectType.quantityType(forIdentifier: .dietaryProtein)!,
        HKObjectType.quantityType(forIdentifier: .dietaryCarbohydrates)!,
        HKObjectType.quantityType(forIdentifier: .dietaryFatTotal)!,
        HKObjectType.quantityType(forIdentifier: .dietaryWater)!,
        HKObjectType.quantityType(forIdentifier: .dietaryCaffeine)!,
        HKObjectType.quantityType(forIdentifier: .bodyMass)!,
        HKObjectType.quantityType(forIdentifier: .bodyFatPercentage)!,
        HKObjectType.quantityType(forIdentifier: .leanBodyMass)!,
        HKObjectType.quantityType(forIdentifier: .height)!,
        HKObjectType.characteristicType(forIdentifier: .dateOfBirth)!, // age for max HR estimate
        // CNS readiness
        HKSeriesType.heartbeat(),
        HKObjectType.quantityType(forIdentifier: .appleSleepingWristTemperature)!,
        HKObjectType.quantityType(forIdentifier: .heartRateRecoveryOneMinute)!,
        // Illness early-warning
        HKObjectType.quantityType(forIdentifier: .oxygenSaturation)!
    ]
    
    private init() {}
    
    // MARK: - Authorization
    
    func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthKitError.notAvailable
        }
        
        try await healthStore.requestAuthorization(toShare: [], read: typesToRead)
        await MainActor.run {
            isAuthorized = true
        }
    }
    
    // Completion-based version for compatibility
    func requestAuthorization(completion: @escaping (Bool, Error?) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion(false, HealthKitError.notAvailable)
            return
        }
        
        healthStore.requestAuthorization(toShare: [], read: typesToRead) { [weak self] success, error in
            DispatchQueue.main.async {
                self?.isAuthorized = success
                completion(success, error)
            }
        }
    }
    
    // MARK: - Workout Queries
    
    func fetchTodaysWorkouts() async throws -> [HKWorkout] {
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        
        let predicate = HKQuery.predicateForSamples(
            withStart: today,
            end: tomorrow,
            options: .strictStartDate
        )
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let workouts = (samples as? [HKWorkout] ?? []).excludingRemoved()
                continuation.resume(returning: workouts)
            }
            
            healthStore.execute(query)
        }
    }
    
    func fetchWorkouts(from startDate: Date, to endDate: Date) async throws -> [HKWorkout] {
        let predicate = HKQuery.predicateForSamples(
            withStart: startDate,
            end: endDate,
            options: .strictStartDate
        )
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let workouts = (samples as? [HKWorkout] ?? []).excludingRemoved()
                continuation.resume(returning: workouts)
            }
            
            healthStore.execute(query)
        }
    }
    
    // MARK: - HRV Queries
    
    func fetchLatestHRV() async throws -> Double? {
        let hrvType = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: hrvType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                
                let hrv = sample.quantity.doubleValue(for: HKUnit.secondUnit(with: .milli))
                continuation.resume(returning: hrv)
            }
            
            healthStore.execute(query)
        }
    }
    
    func fetchHRVReadings(from startDate: Date, to endDate: Date) async throws -> [Double] {
        let hrvType = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: hrvType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let readings = (samples as? [HKQuantitySample])?.map {
                    $0.quantity.doubleValue(for: HKUnit.secondUnit(with: .milli))
                } ?? []
                
                continuation.resume(returning: readings)
            }
            
            healthStore.execute(query)
        }
    }

    // MARK: - Body Composition Queries

    struct BodyCompositionSnapshot {
        let weight: Double?
        let bodyFatPercentage: Double?
        let leanBodyMass: Double?
        let height: Double?
    }

    func fetchBodyCompositionSnapshot() async throws -> BodyCompositionSnapshot {
        async let weightTask = fetchLatestQuantity(for: .bodyMass, unit: HKUnit.pound())
        async let fatTask = fetchLatestQuantity(for: .bodyFatPercentage, unit: HKUnit.percent())
        async let leanTask = fetchLatestQuantity(for: .leanBodyMass, unit: HKUnit.pound())
        async let heightTask = fetchLatestQuantity(for: .height, unit: HKUnit.meterUnit(with: .none))

        let (weight, bodyFatRaw, leanMass, height) = try await (weightTask, fatTask, leanTask, heightTask)
        let bodyFatPercentage = bodyFatRaw.map { $0 * 100 }

        return BodyCompositionSnapshot(
            weight: weight,
            bodyFatPercentage: bodyFatPercentage,
            leanBodyMass: leanMass,
            height: height
        )
    }

    private func fetchLatestQuantity(for identifier: HKQuantityTypeIdentifier, unit: HKUnit) async throws -> Double? {
        guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else {
            return nil
        }

        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }

                continuation.resume(returning: sample.quantity.doubleValue(for: unit))
            }

            healthStore.execute(query)
        }
    }

    // MARK: - Heart Rate Queries
    
    func fetchRestingHeartRate() async throws -> Double? {
        let rhrType = HKQuantityType.quantityType(forIdentifier: .restingHeartRate)!
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: rhrType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                
                let rhr = sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                continuation.resume(returning: rhr)
            }
            
            healthStore.execute(query)
        }
    }
    
    /// Resting HR for a specific day: the mean of that day's samples. Today's value often
    /// isn't written until later in the day, so today falls back to the most recent sample
    /// from the previous 36 hours. Past days never borrow another day's value.
    func fetchRestingHeartRate(for date: Date) async throws -> Double? {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let dayStart = Calendar.current.startOfDay(for: date)
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)!

        let values = try await fetchQuantityValues(.restingHeartRate, unit: bpm, from: dayStart, to: dayEnd)
        if !values.isEmpty {
            return values.reduce(0, +) / Double(values.count)
        }

        guard Calendar.current.isDateInToday(date) else { return nil }
        let fallbackStart = Calendar.current.date(byAdding: .hour, value: -36, to: dayStart)!
        return try await fetchQuantityValues(.restingHeartRate, unit: bpm, from: fallbackStart, to: dayStart).last
    }

    /// Mean respiratory rate between two dates (Apple Watch records it during sleep).
    func fetchRespiratoryRate(from startDate: Date, to endDate: Date) async throws -> Double? {
        let values = try await fetchQuantityValues(
            .respiratoryRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            from: startDate,
            to: endDate
        )
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Blood oxygen between two dates as fractions (0-1): mean and lowest reading.
    func fetchOxygenSaturation(from startDate: Date, to endDate: Date) async throws -> (mean: Double, min: Double)? {
        let values = try await fetchQuantityValues(.oxygenSaturation, unit: .percent(), from: startDate, to: endDate)
        guard let lowest = values.min() else { return nil }
        return (values.reduce(0, +) / Double(values.count), lowest)
    }

    /// Values of a quantity type whose samples start in the range, oldest first.
    private func fetchQuantityValues(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from startDate: Date,
        to endDate: Date
    ) async throws -> [Double] {
        let type = HKQuantityType.quantityType(forIdentifier: identifier)!
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                let values = (samples as? [HKQuantitySample])?.map { $0.quantity.doubleValue(for: unit) } ?? []
                continuation.resume(returning: values)
            }

            healthStore.execute(query)
        }
    }

    func fetchHeartRateData(for workout: HKWorkout) async throws -> [Double] {
        try await fetchHeartRateData(from: workout.startDate, to: workout.endDate)
    }

    func fetchHeartRateData(from startDate: Date, to endDate: Date) async throws -> [Double] {
        let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let predicate = HKQuery.predicateForSamples(
            withStart: startDate,
            end: endDate,
            options: .strictStartDate
        )

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: heartRateType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let heartRates = (samples as? [HKQuantitySample])?.map {
                    $0.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                } ?? []
                
                continuation.resume(returning: heartRates)
            }
            
            healthStore.execute(query)
        }
    }
    
    // MARK: - NEW: Stress Monitoring Heart Rate Queries
    
    /// Fetch continuous heart rate data for stress monitoring
    func fetchContinuousHeartRate(from startDate: Date, to endDate: Date) async throws -> [(timestamp: Date, heartRate: Double)] {
        let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: heartRateType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let heartRateData = (samples as? [HKQuantitySample])?.map { sample in
                    (
                        timestamp: sample.startDate,
                        heartRate: sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                    )
                } ?? []
                
                continuation.resume(returning: heartRateData)
            }
            
            healthStore.execute(query)
        }
    }
    
    /// Fetch the most recent heart rate reading
    func fetchLatestHeartRate() async throws -> (timestamp: Date, heartRate: Double)? {
        let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: heartRateType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                
                let result = (
                    timestamp: sample.startDate,
                    heartRate: sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                )
                
                continuation.resume(returning: result)
            }
            
            healthStore.execute(query)
        }
    }
    
    // MARK: - Sleep Queries
    
    func fetchLastNightSleep() async throws -> HKCategorySample? {
        let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!
        
        // Get sleep from yesterday evening to this morning
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let yesterdayEvening = calendar.date(byAdding: .hour, value: -12, to: startOfToday)!
        
        let predicate = HKQuery.predicateForSamples(
            withStart: yesterdayEvening,
            end: now,
            options: .strictStartDate
        )
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let sleepSample = (samples as? [HKCategorySample])?.first {
                    $0.value == HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepCore.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepDeep.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepREM.rawValue
                }
                
                continuation.resume(returning: sleepSample)
            }
            
            healthStore.execute(query)
        }
    }
    
    func fetchSleepDuration(from startDate: Date, to endDate: Date) async throws -> Double {
        let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let sleepSamples = (samples as? [HKCategorySample])?.filter {
                    $0.value == HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepCore.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepDeep.rawValue ||
                    $0.value == HKCategoryValueSleepAnalysis.asleepREM.rawValue
                } ?? []
                
                let totalDuration = sleepSamples.reduce(0.0) { sum, sample in
                    sum + sample.endDate.timeIntervalSince(sample.startDate)
                }
                
                continuation.resume(returning: totalDuration / 3600.0) // Convert to hours
            }
            
            healthStore.execute(query)
        }
    }
    
    // MARK: - Respiratory Rate
    
    func fetchRespiratoryRate() async throws -> Double? {
        let respType = HKQuantityType.quantityType(forIdentifier: .respiratoryRate)!
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: respType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                
                let rate = sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                continuation.resume(returning: rate)
            }
            
            healthStore.execute(query)
        }
    }
    
    //
    // Add these new query methods to your HealthKitManager.swift file
    // Insert them after the existing query methods
    //

    // MARK: - Steps Queries

    /// Fetch step count for a specific date range
    func fetchStepCount(from startDate: Date, to endDate: Date) async throws -> Int {
        guard let stepsType = HKQuantityType.quantityType(forIdentifier: .stepCount) else {
            throw HealthKitError.notAvailable
        }
        
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: stepsType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, result, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let steps = result?.sumQuantity()?.doubleValue(for: HKUnit.count()) ?? 0
                continuation.resume(returning: Int(steps))
            }
            
            healthStore.execute(query)
        }
    }

    /// Fetch today's step count
    func fetchTodaySteps() async throws -> Int {
        let today = Calendar.current.startOfDay(for: Date())
        let now = Date()
        return try await fetchStepCount(from: today, to: now)
    }

    // MARK: - VO2 Max Queries

    /// Fetch the latest VO2 Max reading
    func fetchLatestVO2Max() async throws -> Double? {
        guard let vo2MaxType = HKQuantityType.quantityType(forIdentifier: .vo2Max) else {
            throw HealthKitError.notAvailable
        }
        
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: vo2MaxType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                
                let vo2Max = sample.quantity.doubleValue(for: HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute())))
                continuation.resume(returning: vo2Max)
            }
            
            healthStore.execute(query)
        }
    }

    // MARK: - Enhanced Sleep Queries

    /// Fetch detailed sleep data including time in bed
    func fetchDetailedSleepData(from startDate: Date, to endDate: Date) async throws -> SleepData {
        let samples = try await fetchSleepSamples(from: startDate, to: endDate)
        return Self.summarizeSleep(samples)
    }

    /// The main sleep session that ended on the morning of `date`. Samples from noon the
    /// day before to 6 PM on `date` are split into sessions at gaps over 90 minutes; the
    /// session with the most sleep that *started* before noon on `date` wins. That keeps
    /// afternoon naps and tonight's sleep out of last night's numbers.
    func fetchMainSleep(for date: Date) async throws -> SleepData {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let windowStart = calendar.date(byAdding: .hour, value: -12, to: dayStart)!
        let windowEnd = calendar.date(byAdding: .hour, value: 18, to: dayStart)!
        let latestSessionStart = calendar.date(byAdding: .hour, value: 12, to: dayStart)!

        let samples = try await fetchSleepSamples(from: windowStart, to: windowEnd)
        let mainSession = Self.splitIntoSessions(samples)
            .filter { ($0.first?.startDate ?? .distantFuture) < latestSessionStart }
            .max { Self.asleepDuration(of: $0) < Self.asleepDuration(of: $1) }

        return Self.summarizeSleep(mainSession ?? [])
    }

    private func fetchSleepSamples(from startDate: Date, to endDate: Date) async throws -> [HKCategorySample] {
        let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: (samples as? [HKCategorySample]) ?? [])
            }

            healthStore.execute(query)
        }
    }

    private static let asleepValues: Set<Int> = [
        HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
        HKCategoryValueSleepAnalysis.asleepCore.rawValue,
        HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
    ]

    private static let stagedValues: Set<Int> = [
        HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
        HKCategoryValueSleepAnalysis.asleepCore.rawValue
    ]

    /// Groups start-sorted samples into sessions separated by gaps of more than 90 minutes.
    private static func splitIntoSessions(_ samples: [HKCategorySample]) -> [[HKCategorySample]] {
        let maximumGap: TimeInterval = 90 * 60
        var sessions: [[HKCategorySample]] = []
        var current: [HKCategorySample] = []
        var currentEnd = Date.distantPast

        for sample in samples.sorted(by: { $0.startDate < $1.startDate }) {
            if !current.isEmpty && sample.startDate.timeIntervalSince(currentEnd) > maximumGap {
                sessions.append(current)
                current = []
            }
            current.append(sample)
            currentEnd = max(currentEnd, sample.endDate)
        }
        if !current.isEmpty { sessions.append(current) }
        return sessions
    }

    private static func asleepDuration(of samples: [HKCategorySample]) -> TimeInterval {
        mergedDuration(samples.filter { asleepValues.contains($0.value) })
    }

    /// Total time covered by the samples, counting overlapping stretches once.
    private static func mergedDuration(_ samples: [HKCategorySample]) -> TimeInterval {
        var total: TimeInterval = 0
        var runStart: Date?
        var runEnd = Date.distantPast
        for sample in samples.sorted(by: { $0.startDate < $1.startDate }) {
            if let start = runStart, sample.startDate <= runEnd {
                runEnd = max(runEnd, sample.endDate)
                runStart = start
            } else {
                if let start = runStart { total += runEnd.timeIntervalSince(start) }
                runStart = sample.startDate
                runEnd = sample.endDate
            }
        }
        if let start = runStart { total += runEnd.timeIntervalSince(start) }
        return total
    }

    /// Summarizes one night using a single source. When a Watch, the iPhone and a
    /// third-party app all write sleep, their samples overlap and summing them
    /// double-counts. Prefer the source with sleep stages, then the one with the most sleep.
    private static func summarizeSleep(_ samples: [HKCategorySample]) -> SleepData {
        let bySource = Dictionary(grouping: samples) { $0.sourceRevision.source.bundleIdentifier }
        let primary = bySource.values.max { lhs, rhs in
            let lhsStaged = lhs.contains { stagedValues.contains($0.value) }
            let rhsStaged = rhs.contains { stagedValues.contains($0.value) }
            if lhsStaged != rhsStaged { return !lhsStaged }
            return asleepDuration(of: lhs) < asleepDuration(of: rhs)
        } ?? []

        guard let firstSample = primary.min(by: { $0.startDate < $1.startDate }),
              let lastSample = primary.max(by: { $0.endDate < $1.endDate }) else {
            return SleepData(
                totalSleepDuration: 0,
                timeInBed: 0,
                sleepStart: nil,
                sleepEnd: nil,
                restorativeSleepDuration: 0,
                remSleepDuration: 0,
                deepSleepDuration: 0,
                coreSleepDuration: 0,
                awakeDuration: 0
            )
        }

        func duration(_ value: HKCategoryValueSleepAnalysis) -> TimeInterval {
            mergedDuration(primary.filter { $0.value == value.rawValue })
        }

        let remSleep = duration(.asleepREM)
        let deepSleep = duration(.asleepDeep)

        return SleepData(
            totalSleepDuration: asleepDuration(of: primary),
            timeInBed: lastSample.endDate.timeIntervalSince(firstSample.startDate),
            sleepStart: firstSample.startDate,
            sleepEnd: lastSample.endDate,
            restorativeSleepDuration: remSleep + deepSleep, // Restorative = REM + Deep
            remSleepDuration: remSleep,
            deepSleepDuration: deepSleep,
            coreSleepDuration: duration(.asleepCore),
            awakeDuration: duration(.awake)
        )
    }

    /// Fetch last night's detailed sleep data
    func fetchLastNightDetailedSleep() async throws -> SleepData {
        try await fetchMainSleep(for: Date())
    }

    // MARK: - Sleep Data Model

    struct SleepData {
        let totalSleepDuration: TimeInterval // Actual sleep time
        let timeInBed: TimeInterval // From first to last sample
        let sleepStart: Date?
        let sleepEnd: Date?
        let restorativeSleepDuration: TimeInterval // REM + Deep
        let remSleepDuration: TimeInterval
        let deepSleepDuration: TimeInterval
        let coreSleepDuration: TimeInterval
        let awakeDuration: TimeInterval
        
        // Calculated properties
        var sleepEfficiency: Double {
            guard timeInBed > 0 else { return 0 }
            return (totalSleepDuration / timeInBed) * 100
        }
        
        var restorativeSleepPercentage: Double {
            guard totalSleepDuration > 0 else { return 0 }
            return (restorativeSleepDuration / totalSleepDuration) * 100
        }
    }
    
    // MARK: - Observers
    
    func startObservingWorkouts(handler: @escaping () -> Void) {
        let workoutType = HKObjectType.workoutType()
        
        let query = HKObserverQuery(sampleType: workoutType, predicate: nil) { _, completionHandler, error in
            if error != nil {
                completionHandler()
                return
            }
            
            DispatchQueue.main.async {
                handler()
            }
            completionHandler()
        }
        
        healthStore.execute(query)
        healthStore.enableBackgroundDelivery(for: workoutType, frequency: .immediate) { _, _ in }
    }
    
    func startObservingRecoveryMetrics(handler: @escaping () -> Void) {
        let types: [HKQuantityTypeIdentifier] = [
            .heartRateVariabilitySDNN,
            .restingHeartRate,
            .respiratoryRate
        ]
        
        for typeIdentifier in types {
            guard let quantityType = HKQuantityType.quantityType(forIdentifier: typeIdentifier) else { continue }
            
            let query = HKObserverQuery(sampleType: quantityType, predicate: nil) { _, completionHandler, error in
                if error != nil {
                    completionHandler()
                    return
                }
                
                DispatchQueue.main.async {
                    handler()
                }
                completionHandler()
            }
            
            healthStore.execute(query)
            healthStore.enableBackgroundDelivery(for: quantityType, frequency: .immediate) { _, _ in }
        }
    }
    
    // MARK: - NEW: Stress Monitoring Observer
    
    /// Start observing heart rate changes for real-time stress monitoring
    func startObservingHeartRate(handler: @escaping () -> Void) {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        
        let query = HKObserverQuery(sampleType: heartRateType, predicate: nil) { _, completionHandler, error in
            if error != nil {
                completionHandler()
                return
            }
            
            DispatchQueue.main.async {
                handler()
            }
            completionHandler()
        }
        
        healthStore.execute(query)
        healthStore.enableBackgroundDelivery(for: heartRateType, frequency: .immediate) { _, _ in }
    }
}

// MARK: - Errors

enum HealthKitError: LocalizedError {
    case notAvailable
    case authorizationDenied
    case insufficientData
    case baselineNotEstablished
    
    var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "HealthKit is not available on this device"
        case .authorizationDenied:
            return "HealthKit authorization was denied. Please enable in Settings."
        case .insufficientData:
            return "Not enough data available to calculate metrics"
        case .baselineNotEstablished:
            return "Baseline metrics need at least 7 days of data"
        }
    }
}


