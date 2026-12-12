import Foundation
import Observation
import PolarFlowCore

@MainActor
@Observable
final class AppModel {
    private(set) var isConnected = KeychainStore.load() != nil
    private(set) var polarUserID: Int? = KeychainStore.load()?.userID
    private(set) var healthCanWrite = HealthKitHeartRateSink.shared.canWrite
    private(set) var isBusy = false
    private(set) var lastReport: SyncReport?
    private(set) var lastSync: Date? = UserDefaultsSyncStateStore().load().lastSuccessfulSync
    var errorMessage: String?

    let isConfigured = AppConfig.credentials.isConfigured
    private var pendingState: String?

    private var client: PolarAPIClient { PolarAPIClient(credentials: AppConfig.credentials) }

    // MARK: Polar OAuth

    /// Tworzy URL autoryzacji z losowym `state` (ochrona przed CSRF).
    func makeAuthorizationURL() -> URL {
        let state = UUID().uuidString
        pendingState = state
        return client.authorizationURL(state: state)
    }

    func completeAuthorization(callback: URL) async {
        await perform {
            guard let state = self.pendingState else { throw PolarAPIError.stateMismatch }
            self.pendingState = nil
            let code = try PolarAPIClient.authorizationCode(from: callback, expectedState: state)
            let token = try await self.client.exchangeCode(code)
            try await self.client.registerUser(token: token)
            try KeychainStore.save(token)
            self.isConnected = true
            self.polarUserID = token.userID
            SyncCoordinator.scheduleBackgroundRefresh()
        }
    }

    func disconnect() async {
        await perform {
            if let token = KeychainStore.load() {
                try? await self.client.deregisterUser(token: token)
            }
            KeychainStore.delete()
            UserDefaultsSyncStateStore().reset()
            self.isConnected = false
            self.polarUserID = nil
            self.lastSync = nil
            self.lastReport = nil
            SyncCoordinator.scheduleBackgroundRefresh() // anuluje zadanie
        }
    }

    // MARK: HealthKit

    func requestHealthAccess() async {
        await perform {
            try await HealthKitHeartRateSink.shared.requestAuthorization()
            self.healthCanWrite = HealthKitHeartRateSink.shared.canWrite
        }
    }

    func refreshHealthStatus() {
        healthCanWrite = HealthKitHeartRateSink.shared.canWrite
        isConnected = KeychainStore.load() != nil
        lastSync = UserDefaultsSyncStateStore().load().lastSuccessfulSync
    }

    func deleteImportedData() async {
        await perform {
            _ = try await HealthKitHeartRateSink.shared.deleteAllOwnSamples()
            UserDefaultsSyncStateStore().reset()
            self.lastSync = nil
            self.lastReport = nil
        }
    }

    // MARK: Sync

    func syncNow() async {
        await perform {
            let report = try await SyncCoordinator.runSync()
            self.lastReport = report
            self.lastSync = UserDefaultsSyncStateStore().load().lastSuccessfulSync
            SyncCoordinator.scheduleBackgroundRefresh()
        }
        if KeychainStore.load() == nil { isConnected = false }
    }

    private func perform(_ work: @MainActor () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await work()
        } catch is CancellationError {
            // użytkownik przerwał
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
