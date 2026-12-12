import Foundation
import Security
import PolarFlowCore

/// Przechowuje token Polar w pęku kluczy. Dostępność "AfterFirstUnlockThisDeviceOnly",
/// aby zadanie w tle mogło go odczytać, a token nie trafiał do kopii zapasowych na inne urządzenia.
enum KeychainStore {
    private static let service = "pl.polarflow2health.polar-token"
    private static let account = "default"

    static func save(_ token: PolarToken) throws {
        let data = try JSONEncoder().encode(token)
        let query = baseQuery()
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func load() -> PolarToken? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(PolarToken.self, from: data)
    }

    static func delete() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Stan synchronizacji w UserDefaults (nie zawiera danych zdrowotnych – tylko identyfikatory i liczniki).
struct UserDefaultsSyncStateStore: SyncStateStore {
    private let key = "sync.state.v1"

    func load() -> SyncState {
        guard let data = UserDefaults.standard.data(forKey: key),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else { return SyncState() }
        return state
    }

    func save(_ state: SyncState) {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
