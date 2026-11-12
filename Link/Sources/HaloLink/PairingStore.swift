import Foundation
import Security

/// Where the 32-byte pairing keys live, one per peer device id. The apps inject it.
public protocol PairingStore: Sendable {
    func key(for peerID: String) throws -> Data?
    /// nil forgets the peer.
    func setKey(_ key: Data?, for peerID: String) throws
}

/// Generic-password items, readable after first unlock, never synced or restored to another device.
public struct KeychainPairingStore: PairingStore {
    public var service: String
    /// Set it to share the keys with an app extension (the iPhone's Share extension).
    public var accessGroup: String?

    public init(service: String, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func query(_ peerID: String) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: peerID]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    public func key(for peerID: String) throws -> Data? {
        var query = query(peerID)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    public func setKey(_ key: Data?, for peerID: String) throws {
        var query = query(peerID)
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }
        guard let key else { return }
        query[kSecValueData] = key
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    public struct KeychainError: Error {
        public var status: OSStatus
    }
}

/// For tests and previews.
public final class InMemoryPairingStore: PairingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: Data] = [:]

    public init() {}

    public func key(for peerID: String) -> Data? {
        lock.withLock { keys[peerID] }
    }

    public func setKey(_ key: Data?, for peerID: String) {
        lock.withLock { keys[peerID] = key }
    }
}
