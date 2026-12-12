import Foundation
import HealthKit
import PolarFlowCore

enum HealthKitError: LocalizedError {
    case unavailable
    case notAuthorized

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Aplikacja Zdrowie nie jest dostępna na tym urządzeniu."
        case .notAuthorized:
            return "Brak zgody na zapis tętna. Włącz ją w Ustawieniach › Zdrowie › Dostęp do danych i urządzenia › PolarFlow2Health."
        }
    }
}

/// Zapisuje tętno z Polar do HealthKit jako serie (HKQuantitySeriesSampleBuilder).
/// Dzięki HKMetadataKeySyncIdentifier/SyncVersion ponowny zapis tego samego dnia
/// lub treningu zastępuje wcześniejszą serię zamiast tworzyć duplikaty.
// Wszystkie pola są niemutowalne, a HKHealthStore jest bezpieczny wątkowo.
struct HealthKitHeartRateSink: HeartRateSink, @unchecked Sendable {
    static let shared = HealthKitHeartRateSink()

    let store = HKHealthStore()
    private let heartRateType = HKQuantityType(.heartRate)
    private let bpm = HKUnit.count().unitDivided(by: .minute())

    static let sourceMetadataKey = "PolarFlow2HealthSource"

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async throws {
        guard isAvailable else { throw HealthKitError.unavailable }
        try await store.requestAuthorization(toShare: [heartRateType], read: [heartRateType])
    }

    /// HealthKit ujawnia tylko status zapisu (status odczytu jest celowo ukryty).
    var canWrite: Bool {
        isAvailable && store.authorizationStatus(for: heartRateType) == .sharingAuthorized
    }

    func save(_ batch: HeartRateBatch, version: Int) async throws {
        guard canWrite else { throw HealthKitError.notAuthorized }
        guard let start = batch.startDate, let end = batch.endDate else { return }

        let device = HKDevice(
            name: batch.deviceName ?? "Polar",
            manufacturer: "Polar Electro",
            model: batch.deviceName,
            hardwareVersion: nil,
            firmwareVersion: nil,
            softwareVersion: nil,
            localIdentifier: nil,
            udiDeviceIdentifier: nil
        )

        let builder = HKQuantitySeriesSampleBuilder(
            healthStore: store,
            quantityType: heartRateType,
            startDate: start,
            device: device
        )
        for point in batch.points {
            try builder.insert(HKQuantity(unit: bpm, doubleValue: point.bpm), at: point.date)
        }

        let motion: HKHeartRateMotionContext = batch.kind == .exercise ? .active : .notSet
        let metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: batch.syncIdentifier,
            HKMetadataKeySyncVersion: NSNumber(value: version),
            HKMetadataKeyHeartRateMotionContext: NSNumber(value: motion.rawValue),
            HKMetadataKeyWasUserEntered: false,
            Self.sourceMetadataKey: batch.kind.rawValue,
        ]
        _ = try await builder.finishSeries(metadata: metadata, endDate: end)
    }

    /// Usuwa wszystkie próbki tętna zapisane przez tę aplikację (tylko jej własne – HealthKit
    /// nie pozwala usuwać danych innych źródeł).
    func deleteAllOwnSamples() async throws -> Int {
        guard canWrite else { throw HealthKitError.notAuthorized }
        let predicate = HKQuery.predicateForObjects(from: .default())
        return try await withCheckedThrowingContinuation { continuation in
            store.deleteObjects(of: heartRateType, predicate: predicate) { _, count, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: count) }
            }
        }
    }
}
