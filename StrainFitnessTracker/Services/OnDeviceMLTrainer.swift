//
//  OnDeviceMLTrainer.swift
//  StrainFitnessTracker
//
//  On-device ML training that updates daily as you collect more data
//

#if canImport(CreateML)
import Foundation
import CreateML
import CoreML
import Combine
import TabularData

@MainActor
class OnDeviceMLTrainer: ObservableObject {

    static let shared = OnDeviceMLTrainer()

    // MARK: - Published Properties
    @Published var isTraining = false
    @Published var trainingProgress: Double = 0.0
    @Published var lastTrainingDate: Date?
    @Published var trainingDataCount: Int = 0
    @Published var modelVersion: Int = 0
    @Published var modelKind: ModelKind?

    /// Mean absolute error on held-out days, in recovery points.
    @Published var validationMAE: Double?
    /// Same error for the "tomorrow = your 7-day average" baseline, for comparison.
    @Published var baselineMAE: Double?
    /// Share of held-out predictions that landed within ±10 points.
    @Published var withinTenRate: Double?

    // MARK: - Private Properties
    private let repository = MetricsRepository()
    private let featureService = MLFeatureService.shared

    private let userDefaults = UserDefaults.standard
    private let lastTrainingKey = "lastMLTrainingDate"
    private let modelVersionKey = "mlModelVersion"
    private let modelKindKey = "mlModelKind"
    private let validationMAEKey = "mlValidationMAE"
    private let baselineMAEKey = "mlBaselineMAE"
    private let withinTenRateKey = "mlWithinTenRate"
    private let trainingDataCountKey = "mlTrainingDataCount"
    private let schemaVersionKey = "mlModelSchemaVersion"
    private let legacyAccuracyKey = "mlModelAccuracy"
    private let minimumDataPoints = 14 // Need at least 2 weeks

    /// Bump this whenever the training feature set changes.
    /// On first launch after a bump the stale compiled model is deleted automatically.
    private let currentSchemaVersion = 4

    /// Predictions made before this hour use a day whose strain and stress are
    /// still accumulating, unlike the completed days the model trained on.
    private let provisionalCutoffHour = 20

    private var cachedModel: (version: Int, model: MLModel)?
    private var inFlightTraining: Task<Void, Error>?

    // MARK: - Feature Schema

    /// Single source of truth for the model's input features. Training, evaluation,
    /// and prediction all iterate this list, so column names and missing-value
    /// fallbacks can never drift apart between them.
    ///
    /// Kept deliberately small: with 14-180 rows, every extra near-duplicate column
    /// is another chance to overfit. Most features are relative to the user's own
    /// baselines, so the neutral fallback for a missing value is 0 ("at baseline")
    /// rather than a population default.
    private struct FeatureSpec {
        let name: String
        let value: (MLDailyMetrics) -> Double
    }

    private static let featureSchema: [FeatureSpec] = [
        // Recovery context (the target is tomorrow's change from recovery_baseline)
        FeatureSpec(name: "recovery_baseline") { recoveryBaseline(for: $0) ?? 60.0 },
        FeatureSpec(name: "recovery_baseline_delta") { $0.recoveryBaselineDelta ?? 0.0 },
        FeatureSpec(name: "recovery_trend_3d") { $0.recoveryTrend3Day ?? 0.0 },

        // Sleep
        FeatureSpec(name: "sleep_duration") { $0.sleepDuration ?? $0.avgSleepLast7Days ?? 7.5 },
        FeatureSpec(name: "sleep_efficiency") { $0.sleepEfficiency ?? $0.avgSleepEfficiencyLast7Days ?? 85.0 },
        FeatureSpec(name: "sleep_debt") { $0.sleepDebt ?? 0.0 },
        FeatureSpec(name: "bedtime_deviation") { $0.bedtimeConsistency ?? 0.0 },

        // Physiology relative to personal baselines
        FeatureSpec(name: "hrv_zscore") { $0.hrvZScore ?? 0.0 },
        FeatureSpec(name: "hrv_vs_28d_pct") { $0.hrvBaselineDeviation ?? $0.hrvDeviation ?? 0.0 },
        FeatureSpec(name: "hrv_trend_3d") { $0.hrvTrend3Day ?? 0.0 },
        FeatureSpec(name: "rhr_zscore") { $0.rhrZScore ?? 0.0 },
        FeatureSpec(name: "rhr_vs_28d_bpm") { $0.rhrBaselineDeviation ?? $0.rhrDeviation ?? 0.0 },

        // Training load
        FeatureSpec(name: "today_strain") { $0.todayStrain },
        FeatureSpec(name: "strain_balance") { $0.strainBalance ?? 0.0 },
        FeatureSpec(name: "acute_chronic_ratio") { $0.acuteChronicStrainRatio ?? 1.0 },
        FeatureSpec(name: "days_since_rest") { Double($0.daysSinceRestDay ?? 0) },

        // Stress — the flag separates "no readings" from "calm day"
        FeatureSpec(name: "stress_load") { $0.stressLoad ?? 0.0 },
        FeatureSpec(name: "has_stress_data") { $0.averageStress == nil ? 0.0 : 1.0 },

        // Calendar
        FeatureSpec(name: "is_weekend") { $0.isWeekend ? 1.0 : 0.0 }
    ]

    private static let targetColumnName = "recovery_change"

    /// What tomorrow is predicted relative to: the 7-day average, or today's score
    /// when there's no history yet. Also the fallback prediction when no model beats it.
    private static func recoveryBaseline(for metrics: MLDailyMetrics) -> Double? {
        metrics.avgRecoveryLast7Days ?? metrics.todayRecovery
    }

    // Model file paths
    private var compiledModelURL: URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsPath.appendingPathComponent("RecoveryPredictor.mlmodelc")
    }

    private init() {
        self.lastTrainingDate = userDefaults.object(forKey: lastTrainingKey) as? Date
        self.modelVersion = userDefaults.integer(forKey: modelVersionKey)
        self.trainingDataCount = userDefaults.integer(forKey: trainingDataCountKey)
        self.modelKind = userDefaults.string(forKey: modelKindKey).flatMap(ModelKind.init(rawValue:))
        self.validationMAE = userDefaults.object(forKey: validationMAEKey) as? Double
        self.baselineMAE = userDefaults.object(forKey: baselineMAEKey) as? Double
        self.withinTenRate = userDefaults.object(forKey: withinTenRateKey) as? Double

        // If the stored schema version doesn't match the current one, the compiled
        // model on disk is stale — delete it so a fresh retrain is triggered.
        let storedSchema = userDefaults.integer(forKey: schemaVersionKey)
        if storedSchema != currentSchemaVersion {
            deleteStaleModel()
            userDefaults.set(currentSchemaVersion, forKey: schemaVersionKey)
        }
    }

    private func deleteStaleModel() {
        try? FileManager.default.removeItem(at: compiledModelURL)
        cachedModel = nil
        lastTrainingDate = nil
        modelVersion = 0
        modelKind = nil
        validationMAE = nil
        baselineMAE = nil
        withinTenRate = nil
        trainingDataCount = 0
        for key in [lastTrainingKey, modelKindKey, validationMAEKey, baselineMAEKey,
                    withinTenRateKey, trainingDataCountKey, legacyAccuracyKey] {
            userDefaults.removeObject(forKey: key)
        }
        userDefaults.set(0, forKey: modelVersionKey)
        print("🗑️ Stale model deleted — schema bumped to v\(currentSchemaVersion), retrain required")
    }

    // MARK: - Main Training Function

    /// Train or retrain the model with all available data. Data collection runs on the
    /// main actor (Core Data view context); fitting and compiling run on a background task.
    /// Overlapping calls (several lifecycle hooks fire on launch) join the run in progress
    /// rather than starting a second one that races on the same model files.
    func trainModel(force: Bool = false) async throws {
        if let inFlightTraining {
            print("⏳ Training already in progress — joining it")
            return try await inFlightTraining.value
        }

        // Check if we should train today
        guard force || shouldTrainToday() else {
            print("⏭️  Skipping training - already trained today")
            return
        }

        let training = Task { try await performTraining() }
        inFlightTraining = training
        defer { inFlightTraining = nil }

        try await withTaskCancellationHandler {
            try await training.value
        } onCancel: {
            training.cancel()
        }
    }

    private func performTraining() async throws {
        print("🤖 Starting model training...")

        isTraining = true
        trainingProgress = 0.0

        defer {
            isTraining = false
        }

        do {
            // 1. Collect training data
            print("📊 Collecting training data...")
            trainingProgress = 0.1
            let trainingData = try await collectTrainingData()

            guard trainingData.count >= minimumDataPoints else {
                throw MLTrainingError.insufficientData(count: trainingData.count, required: minimumDataPoints)
            }

            let rows = trainingData.compactMap(Self.trainingRow(from:))
            let featureNames = Self.featureSchema.map(\.name)
            let destination = compiledModelURL
            let nextVersion = modelVersion + 1
            print("✅ Collected \(rows.count) training samples")

            // 2. Select, refit, and save off the main actor
            print("🏋️ Training model...")
            trainingProgress = 0.3
            let pipeline = Task.detached(priority: .utility) {
                try OnDeviceMLTrainer.runTrainingPipeline(
                    rows: rows,
                    featureNames: featureNames,
                    destination: destination,
                    version: nextVersion
                )
            }
            let outcome = try await withTaskCancellationHandler {
                try await pipeline.value
            } onCancel: {
                pipeline.cancel()
            }

            // 3. Update metadata
            trainingProgress = 0.95
            cachedModel = nil
            trainingDataCount = rows.count
            modelKind = outcome.kind
            validationMAE = outcome.validationMAE
            baselineMAE = outcome.baselineMAE
            withinTenRate = outcome.withinTenRate
            modelVersion = nextVersion
            lastTrainingDate = Date()

            userDefaults.set(lastTrainingDate, forKey: lastTrainingKey)
            userDefaults.set(modelVersion, forKey: modelVersionKey)
            userDefaults.set(trainingDataCount, forKey: trainingDataCountKey)
            userDefaults.set(outcome.kind.rawValue, forKey: modelKindKey)
            userDefaults.set(outcome.validationMAE, forKey: validationMAEKey)
            userDefaults.set(outcome.baselineMAE, forKey: baselineMAEKey)
            userDefaults.set(outcome.withinTenRate, forKey: withinTenRateKey)

            trainingProgress = 1.0
            print("✅ Model v\(modelVersion) (\(outcome.kind.rawValue)) trained — typical error ±\(String(format: "%.1f", outcome.validationMAE)) pts vs baseline ±\(String(format: "%.1f", outcome.baselineMAE))")

        } catch {
            print("❌ Training failed: \(error)")
            throw error
        }
    }

    // MARK: - Data Collection

    private func collectTrainingData() async throws -> [MLDailyMetrics] {
        // Get all available data (up to 180 days)
        let calendar = Calendar.current
        let endDate = Date()
        let startDate = calendar.date(byAdding: .day, value: -180, to: endDate)!

        print("  📅 Fetching data from \(startDate.formatted(.dateTime.month().day())) to \(endDate.formatted(.dateTime.month().day()))")

        let mlMetrics = try await featureService.generateMLMetricsBatch(
            from: startDate,
            to: endDate
        )

        // Filter to only include samples with target variable (tomorrow's recovery)
        let validSamples = mlMetrics
            .filter { $0.tomorrowRecovery != nil && $0.hasCompleteData }
            .sorted { $0.date < $1.date }

        print("  ✅ Valid samples: \(validSamples.count) / \(mlMetrics.count)")

        return validSamples
    }

    private static func trainingRow(from metrics: MLDailyMetrics) -> TrainingRow? {
        guard let target = metrics.tomorrowRecovery,
              let baseline = recoveryBaseline(for: metrics) else { return nil }
        return TrainingRow(
            features: featureSchema.map { $0.value(metrics) },
            baseline: baseline,
            actual: target
        )
    }

    // MARK: - Training Pipeline (background)

    /// Candidates tuned for small tabular data: shallow trees with a small step size
    /// and subsampling, plus ridge regressions, which often win below ~60 rows.
    private nonisolated static let candidates: [Candidate] = [
        .boostedTree(maxDepth: 2, iterations: 60),
        .boostedTree(maxDepth: 3, iterations: 60),
        .boostedTree(maxDepth: 3, iterations: 120),
        .linear(l2: 1),
        .linear(l2: 10),
        .linear(l2: 100)
    ]

    /// Scores every candidate with walk-forward validation, keeps the best one only if it
    /// beats the 7-day-average baseline, refits it on *all* rows (so the most recent days
    /// are learned from), and writes the compiled model to `destination`.
    private nonisolated static func runTrainingPipeline(
        rows: [TrainingRow],
        featureNames: [String],
        destination: URL,
        version: Int
    ) throws -> TrainingOutcome {
        let folds = walkForwardFolds(count: rows.count)
        guard !folds.isEmpty else {
            throw MLTrainingError.insufficientData(count: rows.count, required: 14)
        }

        // Baseline: predict a change of 0, i.e. tomorrow = 7-day average
        let heldOut = folds.flatMap { Array(rows[$0.validate]) }
        let baselineErrors = heldOut.map { abs(clampRecovery($0.baseline) - $0.actual) }
        let baselineMAE = meanOf(baselineErrors)
        print("  📊 Baseline (7-day avg) MAE: \(String(format: "%.2f", baselineMAE)) over \(heldOut.count) held-out days")

        var best: (candidate: Candidate, errors: [Double])?
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                var errors: [Double] = []
                for fold in folds {
                    let model = try fit(candidate, on: rows[fold.train], featureNames: featureNames)
                    let validation = rows[fold.validate]
                    let changes = try model.predictions(from: makeFrame(validation, featureNames: featureNames, includeTarget: false))
                    for (row, change) in zip(validation, changes) {
                        errors.append(abs(clampRecovery(row.baseline + change) - row.actual))
                    }
                }
                let mae = meanOf(errors)
                print("  📊 \(candidate): MAE \(String(format: "%.2f", mae))")
                if mae < best.map({ meanOf($0.errors) }) ?? .infinity {
                    best = (candidate, errors)
                }
            } catch let error as CancellationError {
                throw error
            } catch {
                print("  ⚠️ \(candidate) failed: \(error)")
            }
        }

        try Task.checkCancellation()

        // Fall back to the baseline if no model actually helps
        guard let best, meanOf(best.errors) < baselineMAE else {
            print("  ↩️ No candidate beat the baseline — predicting the 7-day average")
            try? FileManager.default.removeItem(at: destination)
            return TrainingOutcome(
                kind: .baseline,
                validationMAE: baselineMAE,
                baselineMAE: baselineMAE,
                withinTenRate: withinTen(baselineErrors)
            )
        }

        print("  🏆 Selected \(best.candidate); refitting on all \(rows.count) rows")
        let finalModel = try fit(best.candidate, on: rows[...], featureNames: featureNames)
        try save(finalModel, to: destination, version: version)

        return TrainingOutcome(
            kind: best.candidate.kind,
            validationMAE: meanOf(best.errors),
            baselineMAE: baselineMAE,
            withinTenRate: withinTen(best.errors)
        )
    }

    /// Expanding-window folds over time-ordered rows: each fold trains on everything
    /// before its validation block. Adjacent days are correlated, so random splits leak;
    /// several folds give a far steadier error estimate than one small holdout.
    private nonisolated static func walkForwardFolds(count: Int) -> [(train: Range<Int>, validate: Range<Int>)] {
        let foldSize = max(3, count / 6)
        let minimumTrainingRows = 7
        let maxFolds = 3

        var folds: [(train: Range<Int>, validate: Range<Int>)] = []
        var validationStart = count - foldSize
        while validationStart >= minimumTrainingRows && folds.count < maxFolds {
            folds.insert((0..<validationStart, validationStart..<(validationStart + foldSize)), at: 0)
            validationStart -= foldSize
        }
        return folds
    }

    private nonisolated static func fit(
        _ candidate: Candidate,
        on rows: ArraySlice<TrainingRow>,
        featureNames: [String]
    ) throws -> FittedRegressor {
        let frame = makeFrame(rows, featureNames: featureNames, includeTarget: true)
        switch candidate {
        case let .boostedTree(maxDepth, iterations):
            let parameters = MLBoostedTreeRegressor.ModelParameters(
                validation: .none,
                maxDepth: maxDepth,
                maxIterations: iterations,
                minLossReduction: 0,
                minChildWeight: 3,
                randomSeed: 42,
                stepSize: 0.1,
                rowSubsample: 0.8,
                columnSubsample: 0.8
            )
            return .boostedTree(try MLBoostedTreeRegressor(trainingData: frame, targetColumn: targetColumnName, parameters: parameters))
        case let .linear(l2):
            let parameters = MLLinearRegressor.ModelParameters(
                validation: .none,
                maxIterations: 50,
                l1Penalty: 0,
                l2Penalty: l2,
                featureRescaling: true
            )
            return .linear(try MLLinearRegressor(trainingData: frame, targetColumn: targetColumnName, parameters: parameters))
        }
    }

    private nonisolated static func makeFrame(
        _ rows: ArraySlice<TrainingRow>,
        featureNames: [String],
        includeTarget: Bool
    ) -> DataFrame {
        var frame = DataFrame()
        if includeTarget {
            frame.append(column: Column(name: targetColumnName, contents: rows.map { $0.actual - $0.baseline }))
        }
        for (index, name) in featureNames.enumerated() {
            frame.append(column: Column(name: name, contents: rows.map { $0.features[index] }))
        }
        return frame
    }

    private nonisolated static func save(_ model: FittedRegressor, to destination: URL, version: Int) throws {
        let metadata = MLModelMetadata(
            author: "StrainFitnessTracker",
            shortDescription: "Predicts tomorrow's change in recovery from the 7-day average",
            license: "Private",
            version: "\(version)"
        )

        let fileManager = FileManager.default
        let tempURL = fileManager.temporaryDirectory.appendingPathComponent("TempRecoveryPredictor.mlmodel")
        try? fileManager.removeItem(at: tempURL)
        defer { try? fileManager.removeItem(at: tempURL) }

        try model.write(to: tempURL, metadata: metadata)
        let compiledURL = try MLModel.compileModel(at: tempURL)

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: compiledURL)
        } else {
            try fileManager.moveItem(at: compiledURL, to: destination)
        }

        print("✅ Compiled MLModel saved to: \(destination.path)")
    }

    private nonisolated static func clampRecovery(_ value: Double) -> Double {
        min(max(value, 0), 100)
    }

    private nonisolated static func meanOf(_ values: [Double]) -> Double {
        values.isEmpty ? .infinity : values.reduce(0, +) / Double(values.count)
    }

    private nonisolated static func withinTen(_ errors: [Double]) -> Double {
        errors.isEmpty ? 0 : Double(errors.filter { $0 <= 10 }.count) / Double(errors.count)
    }

    // MARK: - Prediction with Trained Model

    /// Make a prediction with the latest trained model (or the 7-day-average baseline
    /// when training found that no model beats it). If the model is missing (e.g. a
    /// schema bump deleted it) or its inputs no longer match the current schema, a
    /// retrain is triggered automatically before retrying.
    func predictTomorrowRecovery() async throws -> RecoveryPrediction {
        try await predictTomorrowRecovery(isRetry: false)
    }

    private func predictTomorrowRecovery(isRetry: Bool) async throws -> RecoveryPrediction {
        print("🔮 Making recovery prediction...")

        // 1. Auto-retrain if no model exists (e.g. stale model was deleted on launch)
        if !hasTrainedModel() {
            print("🔄 No model on disk — training before prediction...")
            try await trainModel(force: true)
        }

        guard let kind = modelKind, hasTrainedModel() else {
            throw MLTrainingError.modelNotFound
        }

        // 2. Get today's features. The model doesn't use nutrition, so skip those
        //    7 HealthKit queries.
        let todayFeatures = try await featureService.generateMLMetrics(for: Date(), includeNutrition: false)
        guard let baseline = Self.recoveryBaseline(for: todayFeatures) else {
            throw MLTrainingError.missingRecoveryBaseline
        }

        var predictedValue = baseline

        if kind != .baseline {
            let mlModel = try await loadModel()

            // 3. Verify the saved model's inputs match the current feature schema.
            let expectedFeatures = Set(Self.featureSchema.map { $0.name })
            let modelFeatures = Set(mlModel.modelDescription.inputDescriptionsByName.keys)
            if modelFeatures != expectedFeatures {
                guard !isRetry else {
                    throw MLTrainingError.trainingFailed("Feature schema mismatch persists after retraining")
                }
                print("⚠️ Model inputs don't match current schema — deleting stale model and retraining...")
                deleteStaleModel()
                return try await predictTomorrowRecovery(isRetry: true)
            }

            // 4. Build input from the same schema used for training
            let inputDict = Dictionary(uniqueKeysWithValues: Self.featureSchema.map { ($0.name, $0.value(todayFeatures)) })
            let provider = try MLDictionaryFeatureProvider(dictionary: inputDict)
            let prediction = try await mlModel.prediction(from: provider)

            guard let change = prediction.featureValue(for: Self.targetColumnName)?.doubleValue else {
                throw MLTrainingError.predictionFailed
            }
            predictedValue = baseline + change
        }

        let clampedPrediction = Self.clampRecovery(predictedValue)
        let isProvisional = Calendar.current.component(.hour, from: Date()) < provisionalCutoffHour

        print("✅ Predicted tomorrow's recovery: \(String(format: "%.1f%%", clampedPrediction))\(isProvisional ? " (provisional)" : "")")

        return RecoveryPrediction(
            predictedRecovery: clampedPrediction,
            confidence: withinTenRate ?? 0,
            typicalError: validationMAE,
            usesBaselineOnly: kind == .baseline,
            isProvisional: isProvisional,
            modelVersion: modelVersion,
            predictionDate: Date(),
            inputFeatures: todayFeatures,
            drivers: generateDrivers(from: todayFeatures)
        )
    }

    /// Loads the compiled model once per version. A small tree/linear model runs
    /// fastest on the CPU — dispatching to the GPU or Neural Engine only adds overhead.
    private func loadModel() async throws -> MLModel {
        if let cachedModel, cachedModel.version == modelVersion {
            return cachedModel.model
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try await MLModel.load(contentsOf: compiledModelURL, configuration: configuration)
        cachedModel = (modelVersion, model)
        return model
    }

    // MARK: - Recovery Insights

    private func generateDrivers(from features: MLDailyMetrics) -> [RecoveryDriver] {
        var drivers: [RecoveryDriver] = []

        func addDriver(title: String, detail: String, suggestion: String? = nil, impact: Double, icon: String) {
            let clamped = clampImpact(impact)
            guard abs(clamped) > 0.05 else { return }
            drivers.append(
                RecoveryDriver(
                    title: title,
                    detail: detail,
                    suggestion: suggestion,
                    impact: clamped,
                    iconSystemName: icon
                )
            )
        }

        // Sleep duration relative to optimal target
        if let sleepDuration = features.sleepDuration {
            let optimalHours = 7.5
            let delta = sleepDuration - optimalHours
            if abs(delta) >= 0.25 {
                let detail = delta >= 0
                ? "Slept \(formatHours(abs(delta)))h more than the \(formatHours(optimalHours))h target."
                : "Slept \(formatHours(abs(delta)))h less than the \(formatHours(optimalHours))h target."
                let suggestion = delta >= 0
                ? "Keep a similar sleep window to stay charged."
                : "Aim for about \(formatHours(optimalHours))h tonight to boost recovery."
                addDriver(
                    title: "Sleep Duration",
                    detail: detail,
                    suggestion: suggestion,
                    impact: delta / 2.0,
                    icon: "bed.double.fill"
                )
            }
        }

        // Sleep debt negatively impacts recovery
        if let sleepDebt = features.sleepDebt, sleepDebt > 0.1 {
            let detail = "Carrying \(formatHours(sleepDebt))h of sleep debt."
            let suggestion = "Wind down earlier or schedule a nap to close the gap."
            addDriver(
                title: "Sleep Debt",
                detail: detail,
                suggestion: suggestion,
                impact: -sleepDebt / 1.5,
                icon: "zzz"
            )
        }

        // HRV deviation from baseline
        if let hrvDeviation = features.hrvDeviation {
            if abs(hrvDeviation) >= 2 {
                let detail = hrvDeviation >= 0
                ? "HRV is \(formatPercent(abs(hrvDeviation))) above your 7-day baseline."
                : "HRV is \(formatPercent(abs(hrvDeviation))) below your 7-day baseline."
                let suggestion = hrvDeviation >= 0
                ? "Maintain the habits that boosted HRV."
                : "Hydrate well and add breathwork to lift HRV."
                addDriver(
                    title: "Heart Rate Variability",
                    detail: detail,
                    suggestion: suggestion,
                    impact: hrvDeviation / 18.0,
                    icon: "waveform.path.ecg"
                )
            }
        } else if let hrvZ = features.hrvZScore, abs(hrvZ) >= 0.25 {
            let detail = hrvZ >= 0
            ? "HRV is \(String(format: "%.1f", hrvZ))σ above recent history."
            : "HRV is \(String(format: "%.1f", abs(hrvZ)))σ below recent history."
            let suggestion = hrvZ >= 0
            ? "Maintain the habits that boosted HRV."
            : "Use mobility work and sleep hygiene to rebound HRV."
            addDriver(
                title: "Heart Rate Variability",
                detail: detail,
                suggestion: suggestion,
                impact: hrvZ / 2.5,
                icon: "waveform.path.ecg"
            )
        }

        // Resting heart rate relative to baseline
        if let rhrDeviation = features.rhrDeviation {
            if abs(rhrDeviation) >= 1 {
                let detail = rhrDeviation <= 0
                ? "Resting HR is \(String(format: "%.1f", abs(rhrDeviation))) bpm below baseline."
                : "Resting HR is \(String(format: "%.1f", rhrDeviation)) bpm above baseline."
                let suggestion = rhrDeviation <= 0
                ? "Easy efforts and quality rest are lowering RHR—nice!"
                : "Plan lighter training and extra recovery to lower RHR."
                addDriver(
                    title: "Resting Heart Rate",
                    detail: detail,
                    suggestion: suggestion,
                    impact: -rhrDeviation / 6.0,
                    icon: "heart.fill"
                )
            }
        }

        // Training load compared to baseline
        if let strainBalance = features.strainBalance {
            if abs(strainBalance) >= 0.25 {
                let detail = strainBalance <= 0
                ? "Training load is \(String(format: "%.1f", abs(strainBalance))) below your weekly average."
                : "Training load is \(String(format: "%.1f", strainBalance)) above your weekly average."
                let suggestion = strainBalance <= 0
                ? "Balanced training load is helping you recharge—keep it steady."
                : "Dial back intensity or add more recovery modalities today."
                addDriver(
                    title: "Training Load",
                    detail: detail,
                    suggestion: suggestion,
                    impact: -strainBalance / 3.0,
                    icon: "figure.strengthtraining.traditional"
                )
            }
        }

        // Stress exposure
        if let stressLoad = features.stressLoad {
            let neutralStress = 6.0
            let delta = stressLoad - neutralStress
            if abs(delta) >= 0.5 {
                let detail = delta <= 0
                ? "Stress load stayed low at \(String(format: "%.1f", stressLoad))."
                : "Stress load elevated to \(String(format: "%.1f", stressLoad))."
                let suggestion = delta <= 0
                ? "Your stress management routine is working—keep it up."
                : "Block time for mindfulness or light movement to bleed off stress."
                addDriver(
                    title: "Stress Load",
                    detail: detail,
                    suggestion: suggestion,
                    impact: -delta / 6.0,
                    icon: "bolt.heart.fill"
                )
            }
        }

        // Bedtime consistency
        if let consistency = features.sleepConsistency {
            let delta = consistency - 80.0
            if abs(delta) >= 5 {
                let detail = delta >= 0
                ? "Sleep schedule consistency at \(formatPercent(consistency)) is helping recovery."
                : "Sleep schedule consistency at \(formatPercent(consistency)) is hurting recovery."
                let suggestion = delta >= 0
                ? "Consistent bedtimes are paying off—stay on rhythm."
                : "Keep bedtime within a 30 minute window to steady recovery."
                addDriver(
                    title: "Sleep Consistency",
                    detail: detail,
                    suggestion: suggestion,
                    impact: delta / 25.0,
                    icon: "alarm.fill"
                )
            }
        }

        // Recovery relative to baseline
        if let baselineDelta = features.recoveryBaselineDelta, abs(baselineDelta) >= 3 {
            let detail = baselineDelta >= 0
            ? "Today's recovery score is \(String(format: "%.1f", baselineDelta)) above your weekly baseline."
            : "Today's recovery score is \(String(format: "%.1f", abs(baselineDelta))) below your weekly baseline."
            let suggestion = baselineDelta >= 0
            ? "Stay consistent with these habits to keep recovery elevated."
            : "Use mobility, hydration, and quality sleep to rebound toward baseline."
            addDriver(
                title: "Recovery Trend",
                detail: detail,
                suggestion: suggestion,
                impact: baselineDelta / 18.0,
                icon: "arrow.triangle.2.circlepath"
            )
        }

        if drivers.isEmpty {
            let detail = "Core metrics are tracking close to baseline."
            drivers.append(
                RecoveryDriver(
                    title: "Stable Day",
                    detail: detail,
                    suggestion: "Keep the routine rolling—consistency keeps recovery predictable.",
                    impact: 0.1,
                    iconSystemName: "calendar"
                )
            )
        }

        return drivers.sorted { abs($0.impact) > abs($1.impact) }
    }

    private func clampImpact(_ value: Double) -> Double {
        return max(-1.0, min(1.0, value))
    }

    private static let hoursFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        return formatter
    }()

    private static let percentFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private func formatHours(_ value: Double) -> String {
        let formatter = Self.hoursFormatter
        formatter.maximumFractionDigits = value < 1 ? 2 : 1
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.1f", value)
    }

    private func formatPercent(_ value: Double) -> String {
        Self.percentFormatter.string(from: NSNumber(value: value / 100)) ?? String(format: "%.0f%%", value)
    }

    // MARK: - Helper Methods

    private func shouldTrainToday() -> Bool {
        guard let lastTraining = lastTrainingDate else {
            return true // Never trained before
        }

        // Train once per day
        return !Calendar.current.isDateInToday(lastTraining)
    }

    /// True when training has completed and its result is usable: either a compiled
    /// model on disk, or a run that chose the 7-day-average baseline.
    func hasTrainedModel() -> Bool {
        switch modelKind {
        case .none: return false
        case .baseline: return true
        case .some: return FileManager.default.fileExists(atPath: compiledModelURL.path)
        }
    }

    func getModelInfo() -> String {
        var info = "Model Version: v\(modelVersion)\n"

        if let lastTraining = lastTrainingDate {
            info += "Last Trained: \(lastTraining.formatted(.dateTime.month().day().hour().minute()))\n"
        } else {
            info += "Last Trained: Never\n"
        }

        info += "Training Samples: \(trainingDataCount)\n"

        if let kind = modelKind {
            info += "Model: \(kind.displayName)\n"
        }

        if let mae = validationMAE {
            info += "Typical Error: ±\(String(format: "%.1f", mae)) pts"
            if let baselineMAE, modelKind != .baseline {
                info += " (7-day average: ±\(String(format: "%.1f", baselineMAE)))"
            }
        } else {
            info += "Typical Error: Unknown"
        }

        return info
    }
}

// MARK: - Training Types

nonisolated enum ModelKind: String, Sendable {
    case boostedTree
    case linear
    case baseline

    var displayName: String {
        switch self {
        case .boostedTree: return "Boosted trees"
        case .linear: return "Ridge regression"
        case .baseline: return "7-day average"
        }
    }
}

private nonisolated struct TrainingRow: Sendable {
    let features: [Double]
    /// The prediction baseline (7-day average recovery); the model learns `actual - baseline`.
    let baseline: Double
    /// Tomorrow's actual recovery.
    let actual: Double
}

private nonisolated struct TrainingOutcome: Sendable {
    let kind: ModelKind
    let validationMAE: Double
    let baselineMAE: Double
    let withinTenRate: Double
}

private nonisolated enum Candidate: Sendable, CustomStringConvertible {
    case boostedTree(maxDepth: Int, iterations: Int)
    case linear(l2: Double)

    var kind: ModelKind {
        switch self {
        case .boostedTree: return .boostedTree
        case .linear: return .linear
        }
    }

    var description: String {
        switch self {
        case let .boostedTree(maxDepth, iterations): return "trees(depth \(maxDepth), \(iterations) iters)"
        case let .linear(l2): return "ridge(l2 \(l2))"
        }
    }
}

/// CreateML's regressors share no protocol, so this wraps the two we train.
private nonisolated enum FittedRegressor {
    case boostedTree(MLBoostedTreeRegressor)
    case linear(MLLinearRegressor)

    func predictions(from frame: DataFrame) throws -> [Double] {
        let column: AnyColumn
        switch self {
        case .boostedTree(let model): column = try model.predictions(from: frame)
        case .linear(let model): column = try model.predictions(from: frame)
        }
        return column.assumingType(Double.self).map { $0 ?? 0 }
    }

    func write(to url: URL, metadata: MLModelMetadata) throws {
        switch self {
        case .boostedTree(let model): try model.write(to: url, metadata: metadata)
        case .linear(let model): try model.write(to: url, metadata: metadata)
        }
    }
}

// MARK: - Supporting Types

struct RecoveryPrediction: Codable {
    let predictedRecovery: Double
    /// Share of held-out predictions that landed within ±10 points (0-1).
    let confidence: Double
    /// Mean absolute error on held-out days, in recovery points.
    let typicalError: Double?
    /// True when no trained model beat the 7-day average, so that average is shown.
    let usesBaselineOnly: Bool
    /// True when made before the day is complete (strain/stress still accumulating).
    let isProvisional: Bool
    let modelVersion: Int
    let predictionDate: Date
    let inputFeatures: MLDailyMetrics
    let drivers: [RecoveryDriver]

    var recoveryLevel: String {
        RecoveryLevel.from(score: predictedRecovery).rawValue
    }

    var recommendation: String {
        switch RecoveryLevel.from(score: predictedRecovery) {
        case .excellent:
            return "You're ready to push hard! Great day for high-intensity training."
        case .good:
            return "Good recovery. Moderate to hard training recommended."
        case .fair:
            return "Fair recovery. Consider moderate intensity or skill work."
        case .poor:
            return "Low recovery predicted. Rest day or active recovery recommended."
        }
    }

    var topDrivers: [RecoveryDriver] {
        return drivers.sorted { abs($0.impact) > abs($1.impact) }
    }
}

struct RecoveryDriver: Codable, Identifiable {
    let id: UUID
    let title: String
    let detail: String
    let suggestion: String?
    let impact: Double // -1 (hurts) ... +1 (helps)
    let iconSystemName: String

    init(id: UUID = UUID(), title: String, detail: String, suggestion: String? = nil, impact: Double, iconSystemName: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
        self.impact = impact
        self.iconSystemName = iconSystemName
    }

    var isPositive: Bool { impact >= 0 }

    var magnitude: Double { min(1.0, max(0.0, abs(impact))) }

    var emphasisText: String { isPositive ? "Helping" : "Hurting" }

    var strengthDescription: String {
        switch magnitude {
        case 0..<0.25: return "Low impact"
        case 0.25..<0.6: return "Moderate impact"
        default: return "High impact"
        }
    }
}

enum MLTrainingError: LocalizedError {
    case insufficientData(count: Int, required: Int)
    case modelNotFound
    case predictionFailed
    case missingRecoveryBaseline
    case trainingFailed(String)

    var errorDescription: String? {
        switch self {
        case .insufficientData(let count, let required):
            return "Need at least \(required) days of data (have \(count))"
        case .modelNotFound:
            return "No trained model found. Train model first."
        case .predictionFailed:
            return "Failed to make prediction"
        case .missingRecoveryBaseline:
            return "Need today's recovery score before predicting tomorrow's."
        case .trainingFailed(let reason):
            return "Training failed: \(reason)"
        }
    }
}
#endif // canImport(CreateML)
