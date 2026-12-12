import Foundation
import BackgroundTasks
import PolarFlowCore
import os

/// Wspólny punkt wejścia synchronizacji – używany przez UI i przez zadanie w tle.
enum SyncCoordinator {
    private static let log = Logger(subsystem: "pl.polarflow2health", category: "sync")

    enum CoordinatorError: LocalizedError {
        case notConnected
        var errorDescription: String? { "Najpierw połącz konto Polar Flow." }
    }

    static func makeEngine() -> SyncEngine {
        SyncEngine(
            fetcher: PolarAPIClient(credentials: AppConfig.credentials),
            sink: HealthKitSink.shared,
            store: UserDefaultsSyncStateStore()
        )
    }

    static func runSync() async throws -> SyncReport {
        guard let token = KeychainStore.load() else { throw CoordinatorError.notConnected }
        do {
            let (options, skipped) = effectiveOptions()
            var report = try await makeEngine().sync(token: token, options: options)
            report.warnings.append(contentsOf: skipped.map {
                "Pominięto: \($0.displayName) – brak zgody na zapis w aplikacji Zdrowie."
            })
            log.info("Sync OK: \(report.pointsSaved) points")
            return report
        } catch PolarAPIError.unauthorized {
            // Token unieważniony (np. użytkownik odłączył aplikację w Polar Flow).
            KeychainStore.delete()
            throw PolarAPIError.unauthorized
        }
    }

    /// Ustawienia użytkownika ograniczone do typów, na których zapis Zdrowie zezwala.
    /// Brak zgody na RR/HRV nie blokuje synchronizacji tętna (i odwrotnie).
    static func effectiveOptions() -> (SyncOptions, [HealthDataKind]) {
        let sink = HealthKitSink.shared
        var o = SyncSettings.options
        o.maxBeatsPerSeries = max(1, HealthKitSink.maxBeatsPerSeries)
        var skipped: [HealthDataKind] = []
        if !sink.canWrite(.heartRate), o.includeContinuous || o.includeExercises {
            o.includeContinuous = false
            o.includeExercises = false
            skipped.append(.heartRate)
        }
        if !sink.canWrite(.heartbeatSeries), o.includeRRIntervals {
            o.includeRRIntervals = false
            skipped.append(.heartbeatSeries)
        }
        if !sink.canWrite(.hrv), o.includeExerciseSDNN || o.includeNightlyRMSSD {
            o.includeExerciseSDNN = false
            o.includeNightlyRMSSD = false
            skipped.append(.hrv)
        }
        return (o, skipped)
    }

    // MARK: Background refresh

    static func scheduleBackgroundRefresh() {
        guard SyncSettings.backgroundEnabled, KeychainStore.load() != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: AppConfig.backgroundTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: AppConfig.backgroundTaskID)
        // System sam decyduje o faktycznym terminie; prosimy o nie wcześniej niż za 2 h.
        request.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            log.error("Nie udało się zaplanować odświeżania w tle: \(error.localizedDescription)")
        }
    }

    static func handleBackgroundRefresh() async {
        scheduleBackgroundRefresh() // następne odświeżenie
        do {
            _ = try await runSync()
        } catch {
            log.error("Sync w tle nie powiódł się: \(error.localizedDescription)")
        }
    }
}
