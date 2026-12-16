import Foundation
import Testing
@testable import StrainFitnessTracker

struct IllnessRiskCalculatorTests {
    private let today = Date().startOfDay

    /// 30 nights of normal, slightly noisy vitals before `today`.
    private func history(withTemperature: Bool = true, withSpO2: Bool = true) -> [IllnessNightRecord] {
        (1...30).map { offset in
            var record = IllnessNightRecord(date: Calendar.current.date(byAdding: .day, value: -offset, to: today)!)
            let wobble = Double(offset % 5) - 2 // -2...2
            record.restingHR = 54 + wobble * 0.75
            record.sleepingHRMean = 58 + wobble
            record.respiratoryRate = 14.5 + wobble * 0.2
            record.hrv = 60 + wobble * 3
            if withTemperature { record.wristTemperature = 35.5 + wobble * 0.05 }
            if withSpO2 { record.spo2Mean = 0.965 + wobble * 0.002 }
            record.priorDayStrain = 9 + wobble
            return record
        }
    }

    private func normalNight() -> IllnessNightRecord {
        var record = IllnessNightRecord(date: today)
        record.restingHR = 54
        record.sleepingHRMean = 58
        record.respiratoryRate = 14.5
        record.hrv = 60
        record.wristTemperature = 35.5
        record.spo2Mean = 0.965
        record.priorDayStrain = 9
        return record
    }

    @Test func normalNightIsNormal() {
        let result = IllnessRiskCalculator.evaluate(today: normalNight(), history: history())
        #expect(result.level == .normal)
        #expect(result.signalsUsed == 6)
    }

    @Test func heartRateAndBreathingUpIsElevated() {
        var night = normalNight()
        night.restingHR = 54 + 2 * 1.6
        night.respiratoryRate = 14.5 + 2 * 0.45
        let result = IllnessRiskCalculator.evaluate(today: night, history: history())
        #expect(result.level == .elevated)
        #expect(result.flaggedSignals == 2)
    }

    @Test func addingFeverIsHigh() {
        var night = normalNight()
        night.restingHR = 54 + 2 * 1.6
        night.respiratoryRate = 14.5 + 2 * 0.45
        night.wristTemperature = 36.3
        let result = IllnessRiskCalculator.evaluate(today: night, history: history())
        #expect(result.level == .high)
        #expect(result.contributors.first?.kind == .wristTemperature)
    }

    @Test func singleSpikeStaysNormal() {
        var night = normalNight()
        night.restingHR = 66
        let result = IllnessRiskCalculator.evaluate(today: night, history: history())
        #expect(result.level == .normal)
        #expect(result.contributors.first?.kind == .restingHR)
    }

    @Test func hardTrainingDayIsDampened() {
        var night = normalNight()
        night.restingHR = 54 + 2 * 1.6
        night.respiratoryRate = 14.5 + 2 * 0.45
        let base = IllnessRiskCalculator.evaluate(today: night, history: history())
        night.priorDayStrain = 19
        let dampened = IllnessRiskCalculator.evaluate(today: night, history: history())
        #expect(dampened.strainDampened)
        #expect((dampened.score ?? 0) < (base.score ?? 0))
    }

    @Test func missingSignalsAreRenormalized() {
        var night = normalNight()
        night.wristTemperature = nil
        night.spo2Mean = nil
        night.restingHR = 54 + 2 * 1.6
        night.respiratoryRate = 14.5 + 2 * 0.45
        let result = IllnessRiskCalculator.evaluate(today: night, history: history(withTemperature: false, withSpO2: false))
        #expect(result.signalsUsed == 4)
        #expect((result.level ?? .normal) >= .elevated)
    }

    @Test func noBaselineMeansNoScore() {
        let result = IllnessRiskCalculator.evaluate(today: normalNight(), history: Array(history().prefix(5)))
        #expect(result.score == nil)
    }

    @Test func betterThanNormalDoesNotCount() {
        var night = normalNight()
        night.hrv = 120
        night.restingHR = 48
        let result = IllnessRiskCalculator.evaluate(today: night, history: history())
        #expect(result.contributors.isEmpty)
        #expect((result.score ?? 100) < 10)
        #expect(result.level == .normal)
    }

    // MARK: - Symptom check-in

    @Test func watchPayloadParses() {
        let payload: [String: Any] = [
            "illnessCheck": true,
            "illnessCheck_date": today.timeIntervalSince1970,
            "illnessCheck_feeling": 2,
            "illnessCheck_soreThroat": 2,
            "illnessCheck_cough": 1
        ]
        let check = IllnessSymptomCheck(payload: payload)
        #expect(check?.feeling == .unwell)
        #expect(check?.severity(.soreThroat) == 2)
        #expect(check?.reportedSymptoms == [.soreThroat, .cough])
        #expect(check?.source == "watch")
        #expect(check?.isSickDay == true)
    }

    @Test func otherPayloadsAreIgnored() {
        #expect(IllnessSymptomCheck(payload: ["cnsCheck": true]) == nil)
    }

    @Test func sickDayNeedsFeelingOrSeveralSymptoms() {
        #expect(IllnessSymptomCheck(feeling: .off, severities: [.cough: 2]).isSickDay == false)
        #expect(IllnessSymptomCheck(feeling: .off, severities: [.cough: 2, .aches: 2]).isSickDay == true)
    }

    @Test func symptomsRoundTripThroughJSON() throws {
        var record = IllnessNightRecord(date: today)
        record.symptoms = IllnessSymptomCheck(date: today, feeling: .sick, severities: [.feverish: 3, .fatigue: 0])
        let decoded = try JSONDecoder().decode(IllnessNightRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.symptoms == record.symptoms)
        #expect(decoded.symptoms?.reportedSymptoms == [.feverish])
    }

    @Test func oldRecordsWithoutSymptomsStillDecode() throws {
        let json = #"{"date":0,"restingHR":55}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(IllnessNightRecord.self, from: json)
        #expect(decoded.symptoms == nil)
    }
}
