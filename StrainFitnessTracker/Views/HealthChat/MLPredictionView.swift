//
//  MLPredictionView.swift
//  StrainFitnessTracker
//
//  Upgraded with full WHOOP-style UI
//
#if canImport(CreateML)
import SwiftUI

struct MLPredictionView: View {
    /// Bumped by the refresh button / pull-to-refresh to ask the card for a new prediction.
    @State private var refreshToken = 0

    var body: some View {
        // Its own navigation container: this is a tab root, so without one the
        // title and toolbar never appear.
        NavigationStack {
            ZStack {
                Color.appBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        RecoveryPredictionCard(refreshToken: refreshToken)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
                .refreshable { refreshToken += 1 }
            }
            .navigationTitle("Prediction")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        refreshToken += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 20))
                            .foregroundColor(.secondaryText)
                    }
                    .accessibilityLabel("Refresh prediction")
                }
            }
        }
    }
}


// MARK: - Recovery Prediction Card (Upgraded WHOOP-style)

struct RecoveryPredictionCard: View {
    var refreshToken: Int = 0

    @StateObject private var trainer = OnDeviceMLTrainer.shared
    @State private var prediction: RecoveryPrediction?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {

        VStack(spacing: 20) {

            header

            if isLoading {
                loadingState
            }
            else if let p = prediction {
                predictionContent(p)
            }
            else if let error = error {
                errorState(error)
            }
            else {
                initialButton
            }

            Divider().padding(.vertical, 8)

            modelInfoFooter()
        }
        .padding()
        .background(Color.cardBackground)
        .cornerRadius(16)
        .onAppear {
            if trainer.hasTrainedModel() {
                loadPrediction()
            }
        }
        .onChange(of: refreshToken) { _, _ in
            guard !isLoading else { return }
            loadPrediction()
        }
    }
}


// MARK: Header

private extension RecoveryPredictionCard {

    var header: some View {
        HStack {
            Label("Tomorrow's Recovery", systemImage: "brain.head.profile")
                .font(.headline)

            Spacer()

            if isLoading {
                ProgressView().scaleEffect(0.8)
            }
        }
    }
}


// MARK: Loading State

private extension RecoveryPredictionCard {
    var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView().scaleEffect(1.2)
            Text(trainer.isTraining ? "Retraining model…" : "Generating Prediction…")
                .foregroundColor(.secondary)
            if trainer.isTraining {
                Text("This only happens once after an update")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 20)
    }
}


// MARK: Initial Button

private extension RecoveryPredictionCard {
    var initialButton: some View {
        Button(action: loadPrediction) {
            Text("Predict Tomorrow’s Recovery")
                .padding()
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }
}


// MARK: Error State

private extension RecoveryPredictionCard {

    func errorState(_ error: String) -> some View {
        VStack(spacing: 10) {

            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)

            Text(error)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)

            Button("Try Again", action: loadPrediction)
                .buttonStyle(.bordered)
        }
        .padding(.vertical, 20)
    }
}


// MARK: Prediction Content

private extension RecoveryPredictionCard {

    @ViewBuilder
    func predictionContent(_ p: RecoveryPrediction) -> some View {
        VStack(spacing: 24) {

            recoveryGauge(p)

            confidenceStrip(p)

            recommendationTile(p)

            driversSection(p)

            factorChips(p)

            calibrationRow
        }
    }
}


// MARK: Recovery Gauge (WHOOP-style)

private extension RecoveryPredictionCard {

    func recoveryGauge(_ p: RecoveryPrediction) -> some View {
        VStack(spacing: 4) {

            ZStack {

                Circle()
                    .stroke(Color.gray.opacity(0.15), lineWidth: 12)

                Circle()
                    .trim(from: 0, to: p.predictedRecovery / 100)
                    .stroke(
                        recoveryColor(p.predictedRecovery),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut, value: p.predictedRecovery)

                VStack {
                    Text("\(Int(p.predictedRecovery))%")
                        .font(.system(size: 42, weight: .bold))
                        .foregroundColor(recoveryColor(p.predictedRecovery))

                    Text(p.recoveryLevel)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 160, height: 160)
        }
    }

    func recoveryColor(_ value: Double) -> Color {
        switch value {
        case AppConstants.Recovery.excellentMin...: return .green
        case AppConstants.Recovery.fairMin..<AppConstants.Recovery.excellentMin: return .yellow
        default: return .red
        }
    }
}


// MARK: Confidence Strip

private extension RecoveryPredictionCard {

    func confidenceStrip(_ p: RecoveryPrediction) -> some View {
        VStack(alignment: .leading, spacing: 6) {

            Text(p.typicalError.map { "Typically within ±\(Int($0.rounded())) pts" } ?? "Prediction accuracy")
                .font(.caption)
                .foregroundColor(.secondary)

            GeometryReader { geo in
                ZStack(alignment: .leading) {

                    Capsule()
                        .fill(Color.gray.opacity(0.18))

                    let width = geo.size.width * p.confidence

                    Capsule()
                        .fill(Color.green.opacity(0.4))
                        .frame(width: width)
                }
            }
            .frame(height: 10)

            Text("\(Int(p.confidence * 100))% of recent predictions landed within ±10 pts")
                .font(.caption2)
                .foregroundColor(.secondary)

            if p.usesBaselineOnly {
                Text("Not enough signal yet to beat your 7-day average, so that's shown instead.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if p.isProvisional {
                Label("Provisional — today's strain and stress are still adding up. Check again this evening.", systemImage: "clock")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
        }
    }
}


// MARK: Recommendation Tile

private extension RecoveryPredictionCard {

    func recommendationTile(_ p: RecoveryPrediction) -> some View {
        HStack(alignment: .top, spacing: 10) {

            Image(systemName: "lightbulb.fill")
                .foregroundColor(.yellow)

            Text(p.recommendation)
                .font(.subheadline)
                .foregroundColor(.primary)

            Spacer()
        }
        .padding()
        .background(Color.secondaryCardBackground)
        .cornerRadius(10)
    }
}


// MARK: Recovery Drivers

private extension RecoveryPredictionCard {

    func driversSection(_ p: RecoveryPrediction) -> some View {
        VStack(alignment: .leading, spacing: 12) {

            Text("Why this score")
                .font(.headline)

            ForEach(p.topDrivers.prefix(4)) { driver in
                driverRow(driver)
            }
        }
    }

    func driverRow(_ driver: RecoveryDriver) -> some View {
        HStack(alignment: .top, spacing: 12) {

            ZStack {
                Circle()
                    .fill((driver.isPositive ? Color.green : Color.red).opacity(0.15))
                    .frame(width: 40, height: 40)

                Image(systemName: driver.iconSystemName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(driver.isPositive ? .green : .red)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    Text(driver.title)
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    Spacer(minLength: 8)

                    impactBadge(for: driver)
                }

                Text(driver.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)

                if let suggestion = driver.suggestion {
                    Text(suggestion)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                impactMeter(for: driver)
            }
        }
        .padding()
        .background(Color.secondaryCardBackground)
        .cornerRadius(12)
    }

    func impactBadge(for driver: RecoveryDriver) -> some View {
        Text(driver.emphasisText.uppercased())
            .font(.caption2)
            .fontWeight(.semibold)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background((driver.isPositive ? Color.green : Color.red).opacity(0.15))
            .foregroundColor(driver.isPositive ? .green : .red)
            .cornerRadius(10)
    }

    func impactMeter(for driver: RecoveryDriver) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: driver.magnitude)
                .progressViewStyle(.linear)
                .tint(driver.isPositive ? .green : .red)

            Text(driver.strengthDescription)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}


// MARK: Key Factor Chips

private extension RecoveryPredictionCard {

    func factorChips(_ p: RecoveryPrediction) -> some View {

        VStack(alignment: .leading, spacing: 8) {

            Text("Key Factors")
                .font(.headline)

            HStack {
                factorChip("Sleep", value: p.inputFeatures.sleepDuration, unit: "h")
                factorChip("HRV", value: p.inputFeatures.hrvAverage, unit: "ms")
            }

            HStack {
                factorChip("Strain", value: p.inputFeatures.todayStrain, unit: "")
                factorChip("Resting HR", value: p.inputFeatures.restingHeartRate, unit: "bpm")
            }
        }
    }

    func factorChip(_ title: String, value: Double?, unit: String) -> some View {
        VStack(spacing: 4) {

            Text(title)
                .font(.caption)

            if let value = value {
                Text("\(String(format: "%.1f", value)) \(unit)")
                    .font(.headline)
            } else {
                Text("–")
                    .font(.headline)
                    .foregroundColor(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(Color.secondaryCardBackground)
        .cornerRadius(12)
    }
}


// MARK: Calibration Indicator

private extension RecoveryPredictionCard {
    var calibrationRow: some View {
        HStack {
            Image(systemName: "tuningfork")
                .foregroundColor(.blue)

            Text("Model calibrated using last 7 days")
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer()
        }
    }
}


// MARK: Footer

private extension RecoveryPredictionCard {
    func modelInfoFooter() -> some View {
        HStack {
            Image(systemName: "cpu.fill").foregroundColor(.purple)
            Text("AI-powered Wellness Engine v1.0")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}


// MARK: Prediction Logic

private extension RecoveryPredictionCard {

    func loadPrediction() {
        Task {
            isLoading = true
            error = nil

            do {
                let pred = try await trainer.predictTomorrowRecovery()
                prediction = pred
            } catch {
                // Use the nice LocalizedError message if available
                if let mlError = error as? LocalizedError,
                   let desc = mlError.errorDescription {
                    self.error = desc
                } else {
                    self.error = error.localizedDescription
                }
            }

            isLoading = false
        }
    }
}
#endif
