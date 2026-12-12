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
            sink: HealthKitHeartRateSink.shared,
            store: UserDefaultsSyncStateStore()
        )
    }

    static func runSync() async throws -> SyncReport {
        guard let token = KeychainStore.load() else { throw CoordinatorError.notConnected }
        do {
            let report = try await makeEngine().sync(token: token, options: SyncSettings.options)
            log.info("Sync OK: \(report.pointsSaved) points")
            return report
        } catch PolarAPIError.unauthorized {
            // Token unieważniony (np. użytkownik odłączył aplikację w Polar Flow).
            KeychainStore.delete()
            throw PolarAPIError.unauthorized
        }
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
