import Foundation
import HealthKit
import PolarFlowCore

enum HealthKitError: LocalizedError {
    case unavailable
    case notAuthorized(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Aplikacja Zdrowie nie jest dostępna na tym urządzeniu."
        case let .notAuthorized(what):
            return "Brak zgody na zapis: \(what). Włącz ją w Ustawieniach › Zdrowie › Dostęp do danych i urządzenia › PolarFlow2Health."
        }
    }
}

/// Typy danych zapisywane przez aplikację.
enum HealthDataKind: CaseIterable, Sendable {
    case heartRate
    case hrv
    case heartbeatSeries

    var sampleType: HKSampleType {
        switch self {
        case .heartRate: HKQuantityType(.heartRate)
        case .hrv: HKQuantityType(.heartRateVariabilitySDNN)
        case .heartbeatSeries: HKSeriesType.heartbeat()
        }
    }

    var displayName: String {
        switch self {
        case .heartRate: "Tętno"
        case .hrv: "Zmienność rytmu serca (HRV)"
        case .heartbeatSeries: "Odstępy RR (seria uderzeń serca)"
        }
    }
}

/// Zapisuje dane z Polar do HealthKit.
/// - tętno: serie HKQuantitySeriesSampleBuilder,
/// - RR: HKHeartbeatSeriesSample (HKHeartbeatSeriesBuilder),
/// - HRV: HKQuantitySample typu heartRateVariabilitySDNN.
/// Dzięki HKMetadataKeySyncIdentifier/SyncVersion ponowny zapis zastępuje wcześniejsze obiekty
/// zamiast tworzyć duplikaty.
// Wszystkie pola są niemutowalne, a HKHealthStore jest bezpieczny wątkowo.
struct HealthKitSink: HealthDataSink, @unchecked Sendable {
    static let shared = HealthKitSink()

    let store = HKHealthStore()
    private let bpm = HKUnit.count().unitDivided(by: .minute())
    private let milliseconds = HKUnit.secondUnit(with: .milli)

    static let sourceMetadataKey = "PolarFlow2HealthSource"
    /// Faktyczna miara HRV: "SDNN" (liczone z RR) lub "RMSSD" (Nightly Recharge).
    static let hrvMetricMetadataKey = "PolarFlow2HealthHRVMetric"
    static let hrvContextMetadataKey = "PolarFlow2HealthHRVContext"
    static let nnCountMetadataKey = "PolarFlow2HealthNNCount"
    static let rmssdMetadataKey = "PolarFlow2HealthRMSSDms"

    /// Limit uderzeń w jednej serii narzucany przez HealthKit.
    static var maxBeatsPerSeries: Int { HKHeartbeatSeriesBuilder.maximumCount }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async throws {
        guard isAvailable else { throw HealthKitError.unavailable }
        let types = Set(HealthDataKind.allCases.map(\.sampleType))
        try await store.requestAuthorization(toShare: types, read: types)
    }

    /// HealthKit ujawnia tylko status zapisu (status odczytu jest celowo ukryty).
    func canWrite(_ kind: HealthDataKind) -> Bool {
        isAvailable && store.authorizationStatus(for: kind.sampleType) == .sharingAuthorized
    }

    /// Czy dla któregoś typu użytkownik nie podjął jeszcze decyzji (wtedy warto pokazać prośbę).
    var needsAuthorizationPrompt: Bool {
        isAvailable && HealthDataKind.allCases.contains {
            store.authorizationStatus(for: $0.sampleType) == .notDetermined
        }
    }

    // MARK: Heart rate

    func save(_ batch: HeartRateBatch, version: Int) async throws {
        guard canWrite(.heartRate) else { throw HealthKitError.notAuthorized(HealthDataKind.heartRate.displayName) }
        guard let start = batch.startDate, let end = batch.endDate else { return }

        let builder = HKQuantitySeriesSampleBuilder(
            healthStore: store,
            quantityType: HKQuantityType(.heartRate),
            startDate: start,
            device: device(named: batch.deviceName)
        )
        for point in batch.points {
            try builder.insert(HKQuantity(unit: bpm, doubleValue: point.bpm), at: point.date)
        }

        let motion: HKHeartRateMotionContext = batch.kind == .exercise ? .active : .notSet
        var metadata = baseMetadata(syncIdentifier: batch.syncIdentifier, version: version, source: batch.kind.rawValue)
        metadata[HKMetadataKeyHeartRateMotionContext] = NSNumber(value: motion.rawValue)
        _ = try await builder.finishSeries(metadata: metadata, endDate: end)
    }

    // MARK: RR intervals

    func saveHeartbeats(_ batch: HeartbeatBatch, version: Int) async throws {
        guard canWrite(.heartbeatSeries) else {
            throw HealthKitError.notAuthorized(HealthDataKind.heartbeatSeries.displayName)
        }
        let device = device(named: batch.deviceName)
        for series in batch.series where !series.beats.isEmpty {
            try Task.checkCancellation()
            let builder = HKHeartbeatSeriesBuilder(healthStore: store, device: device, start: series.startDate)
            for beat in series.beats {
                try await builder.addHeartbeatWithTimeInterval(
                    sinceSeriesStartDate: beat.offset,
                    precededByGap: beat.precededByGap
                )
            }
            try await builder.addMetadata(
                baseMetadata(syncIdentifier: series.syncIdentifier, version: version, source: "exercise-rr")
            )
            _ = try await builder.finishSeries()
        }
    }

    // MARK: HRV

    func saveHRV(_ batch: HRVBatch, version: Int) async throws {
        guard canWrite(.hrv) else { throw HealthKitError.notAuthorized(HealthDataKind.hrv.displayName) }
        let type = HKQuantityType(.heartRateVariabilitySDNN)
        let device = device(named: batch.deviceName)
        let samples: [HKQuantitySample] = batch.samples.map { sample in
            var metadata = baseMetadata(syncIdentifier: sample.syncIdentifier, version: version,
                                        source: "hrv-\(sample.context.rawValue)")
            metadata[Self.hrvMetricMetadataKey] = sample.metric.rawValue
            metadata[Self.hrvContextMetadataKey] = sample.context.rawValue
            if let n = sample.nnCount { metadata[Self.nnCountMetadataKey] = NSNumber(value: n) }
            if let r = sample.rmssdMilliseconds { metadata[Self.rmssdMetadataKey] = NSNumber(value: r) }
            return HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: milliseconds, doubleValue: sample.milliseconds),
                start: sample.startDate,
                end: sample.endDate,
                device: device,
                metadata: metadata
            )
        }
        guard !samples.isEmpty else { return }
        try await store.save(samples)
    }

    // MARK: Deletion

    /// Usuwa wszystkie dane zapisane przez tę aplikację (tylko jej własne – HealthKit
    /// nie pozwala usuwać danych innych źródeł). Pomija typy bez zgody na zapis.
    func deleteAllOwnSamples() async throws -> Int {
        let predicate = HKQuery.predicateForObjects(from: .default())
        var total = 0
        for kind in HealthDataKind.allCases where canWrite(kind) {
            total += try await withCheckedThrowingContinuation { continuation in
                store.deleteObjects(of: kind.sampleType, predicate: predicate) { _, count, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: count) }
                }
            }
        }
        return total
    }

    // MARK: Helpers

    private func device(named name: String?) -> HKDevice {
        HKDevice(
            name: name ?? "Polar",
            manufacturer: "Polar Electro",
            model: name,
            hardwareVersion: nil,
            firmwareVersion: nil,
            softwareVersion: nil,
            localIdentifier: nil,
            udiDeviceIdentifier: nil
        )
    }

    private func baseMetadata(syncIdentifier: String, version: Int, source: String) -> [String: Any] {
        [
            HKMetadataKeySyncIdentifier: syncIdentifier,
            HKMetadataKeySyncVersion: NSNumber(value: version),
            HKMetadataKeyWasUserEntered: false,
            Self.sourceMetadataKey: source,
        ]
    }
}
