import Foundation
import Observation
import PolarFlowCore

@MainActor
@Observable
final class AppModel {
    private(set) var isConnected = KeychainStore.load() != nil
    private(set) var polarUserID: Int? = KeychainStore.load()?.userID
    /// Typy danych, na których zapis Zdrowie zezwala.
    private(set) var writableKinds = AppModel.currentWritableKinds()
    /// Czy dla któregoś typu nie podjęto jeszcze decyzji o zgodzie.
    private(set) var healthNeedsPrompt = HealthKitSink.shared.needsAuthorizationPrompt

    var healthCanWrite: Bool { !writableKinds.isEmpty }
    var deniedKinds: [HealthDataKind] { HealthDataKind.allCases.filter { !writableKinds.contains($0) } }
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
            try await HealthKitSink.shared.requestAuthorization()
            self.refreshHealthStatus()
        }
    }

    func refreshHealthStatus() {
        writableKinds = Self.currentWritableKinds()
        healthNeedsPrompt = HealthKitSink.shared.needsAuthorizationPrompt
        isConnected = KeychainStore.load() != nil
        lastSync = UserDefaultsSyncStateStore().load().lastSuccessfulSync
    }

    func deleteImportedData() async {
        await perform {
            _ = try await HealthKitSink.shared.deleteAllOwnSamples()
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

    private nonisolated static func currentWritableKinds() -> Set<HealthDataKind> {
        Set(HealthDataKind.allCases.filter { HealthKitSink.shared.canWrite($0) })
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
