import Foundation
import KeychainAccess

/// Encrypted Keychain storage for tracker OAuth tokens, refresh tokens, accounts and client secrets.
/// Backed by the `KeychainAccess` package and restricted to this device after first unlock.
enum KeychainStore {
    static let service = "app.tachianime.trackers"

    private static var keychain: Keychain {
        Keychain(service: service).accessibility(.afterFirstUnlockThisDeviceOnly)
    }

    @discardableResult
    static func save(_ data: Data, account: String) -> Bool {
        do {
            try keychain.set(data, key: account)
            return true
        } catch {
            return false
        }
    }

    static func load(account: String) -> Data? {
        try? keychain.getData(account)
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        do {
            try keychain.remove(account)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func saveString(_ string: String, account: String) -> Bool {
        do {
            try keychain.set(string, key: account)
            return true
        } catch {
            return false
        }
    }

    static func loadString(account: String) -> String? {
        try? keychain.getString(account)
    }
}
