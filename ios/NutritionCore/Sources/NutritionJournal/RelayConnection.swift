import Foundation
#if canImport(Security)
import Security
#endif

/// Why a relay connection could not be built, read or written. No case carries input, so an error that reaches a
/// log or a screen never repeats a token or an address.
public enum RelayConnectionError: Error, Equatable, Sendable {
    case invalidToken
    case invalidAddress
    case storage
}

/// The receiver's intake token: `hri_` and 43 characters of URL-safe base64.
///
/// It is not `Codable`, and every way of printing it is redacted. `value` is the one way to read it.
public struct RelayIntakeToken: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    private static let prefix = "hri_"
    private static let bodyLength = 43
    private static let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    public let value: String

    /// Accepts a pasted or scanned token, ignoring the whitespace around it.
    public init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.dropFirst(Self.prefix.count)
        guard text.hasPrefix(Self.prefix), body.count == Self.bodyLength, body.allSatisfy(Self.allowed.contains)
        else { throw RelayConnectionError.invalidToken }
        value = text
    }

    public var description: String { "RelayIntakeToken(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Where to deliver and the token to deliver with. The address is private too, so printing is redacted.
public struct RelayConnection: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let baseURL: URL
    public let token: RelayIntakeToken

    /// The address must be HTTPS with a host, and carry no user information, query or fragment.
    public init(address: String, token: RelayIntakeToken) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
            parts.query == nil, parts.fragment == nil, let url = parts.url
        else { throw RelayConnectionError.invalidAddress }
        baseURL = url
        self.token = token
    }

    public var description: String { "RelayConnection(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Where the one relay connection is kept. It is never part of the journal or its export.
public protocol RelayConnectionStore: Sendable {
    func load() throws -> RelayConnection?
    func save(_ connection: RelayConnection) throws
    /// Removes what is stored without reading it, so an unreadable item can still be removed.
    func clear() throws
}

/// Keeps the connection in memory, for tests and previews.
public final class InMemoryRelayConnectionStore: RelayConnectionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var connection: RelayConnection?

    public init(_ connection: RelayConnection? = nil) {
        self.connection = connection
    }

    public func load() throws -> RelayConnection? { lock.withLock { connection } }
    public func save(_ connection: RelayConnection) throws { lock.withLock { self.connection = connection } }
    public func clear() throws { lock.withLock { connection = nil } }
}

/// The stored form. Reading it runs the same checks as typing it in.
struct StoredRelayConnection: Codable {
    let address: String
    let token: String

    static func encode(_ connection: RelayConnection) throws -> Data {
        try JSONEncoder().encode(
            StoredRelayConnection(address: connection.baseURL.absoluteString, token: connection.token.value))
    }

    static func decode(_ data: Data) throws -> RelayConnection {
        do {
            let stored = try JSONDecoder().decode(StoredRelayConnection.self, from: data)
            return try RelayConnection(address: stored.address, token: RelayIntakeToken(stored.token))
        } catch {
            throw RelayConnectionError.storage
        }
    }
}

#if canImport(Security)
/// Keeps the connection in the Keychain as one generic password, readable only after the first unlock and only on
/// this device, so it is never copied to a backup or another device.
public struct KeychainRelayConnectionStore: RelayConnectionStore {
    private let service: String
    private let account = "connection"

    public init(service: String = "relayconnection") {
        self.service = service
    }

    public func load() throws -> RelayConnection? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return try Self.decodeLoadResult(status: status, data: item as? Data)
    }

    public func save(_ connection: RelayConnection) throws {
        let data = try StoredRelayConnection.encode(connection)
        let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // Update in place first, so a failed write cannot lose the stored connection.
        let update = SecItemUpdate(
            baseQuery() as CFDictionary,
            [kSecValueData as String: data, kSecAttrAccessible as String: accessible] as CFDictionary)
        guard try Self.needsAdd(afterUpdate: update) else { return }
        var item = baseQuery()
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessible
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw RelayConnectionError.storage }
    }

    public func clear() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        try Self.validateDeleteStatus(status)
    }

    static func decodeLoadResult(status: OSStatus, data: Data?) throws -> RelayConnection? {
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw RelayConnectionError.storage }
        return try StoredRelayConnection.decode(data)
    }

    /// Whether the item has to be added because there was none to update.
    static func needsAdd(afterUpdate status: OSStatus) throws -> Bool {
        switch status {
        case errSecSuccess: return false
        case errSecItemNotFound: return true
        default: throw RelayConnectionError.storage
        }
    }

    static func validateDeleteStatus(_ status: OSStatus) throws {
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RelayConnectionError.storage }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
#endif

/// Erase all data's eraser for the relay connection.
public final class RelayConnectionEraser: JournalErasing {
    public let erasureName = "relay connection"
    private let store: any RelayConnectionStore

    public init(store: any RelayConnectionStore) {
        self.store = store
    }

    public func eraseAll() throws {
        try store.clear()
    }
}
