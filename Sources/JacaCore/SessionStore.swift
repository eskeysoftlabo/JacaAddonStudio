import Foundation
import Security

public struct BnetSession: Codable, Sendable, Equatable {
    public var username: String
    public var token: String
    public var buid: String
    /// End of the refresh window, in seconds since 1970.
    public var refreshTime: Double
    public init(username: String, token: String, buid: String, refreshTime: Double) {
        self.username = username; self.token = token; self.buid = buid; self.refreshTime = refreshTime
    }
}

public protocol SessionStoring: Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ data: Data?)
}

/// Session, device fingerprint and (only if asked) the password, in the login keychain.
public struct KeychainStore: SessionStoring {
    let service: String
    public init(service: String = "net.eskeysoft.JacaAddonStudio") { self.service = service }

    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    public func read(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    public func write(_ key: String, _ data: Data?) {
        guard let data else { SecItemDelete(query(key) as CFDictionary); return }
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(key)
            q[kSecValueData] = data
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}

public final class MemoryStore: SessionStoring, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(_ key: String) -> Data? { lock.withLock { values[key] } }
    public func write(_ key: String, _ data: Data?) { lock.withLock { values[key] = data } }
}
