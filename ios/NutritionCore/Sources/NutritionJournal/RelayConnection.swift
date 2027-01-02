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

/// The person's yes to delivering to the relay, and since when. It is kept in the app's defaults, apart from the
/// Keychain item: deleting the app removes it and leaves the item, so a reinstall stays off.
public protocol RelayConsentStore: Sendable {
    /// When the yes was given for the receiver now in use, or nil without one. Only entries logged from this
    /// instant on are ever sent.
    var grantedSince: Date? { get }
    func grant(since: Date)
    /// Takes the yes back, and any pause recorded for the connection it was given for.
    func revoke()
    /// Why delivery is waiting, if it is.
    var pause: RelayPause? { get }
    func setPause(_ pause: RelayPause?)
    /// Whether the last request to the receiver got no reply at all.
    var isUnreachable: Bool { get }
    func setUnreachable(_ unreachable: Bool)
    /// The id this installation sends as its provenance, made on first use.
    func installationID() -> String
    func forgetInstallation()
}

extension RelayConsentStore {
    public var isGranted: Bool { grantedSince != nil }

    /// Whether an entry first logged at `loggedAt` may be sent.
    public func covers(entryLoggedAt loggedAt: Date) -> Bool {
        grantedSince.map { loggedAt >= $0 } ?? false
    }
}

/// Keeps consent in memory, for tests and previews.
public final class InMemoryRelayConsentStore: RelayConsentStore, @unchecked Sendable {
    private let lock = NSLock()
    private var since: Date?
    private var held: RelayPause?
    private var installation: String?
    private var unreachable = false

    public init(granted: Bool = false) {
        since = granted ? .distantPast : nil
    }

    public var grantedSince: Date? { lock.withLock { since } }
    public func grant(since date: Date) { lock.withLock { since = date } }
    public func revoke() {
        lock.withLock {
            since = nil
            held = nil
            unreachable = false
        }
    }
    public var pause: RelayPause? { lock.withLock { held } }
    public func setPause(_ pause: RelayPause?) { lock.withLock { held = pause } }
    public var isUnreachable: Bool { lock.withLock { unreachable } }
    public func setUnreachable(_ value: Bool) { lock.withLock { unreachable = value } }
    public func installationID() -> String {
        lock.withLock {
            let id = installation ?? UUID().uuidString.lowercased()
            installation = id
            return id
        }
    }
    public func forgetInstallation() { lock.withLock { installation = nil } }
}

/// Consent in a defaults domain, under one key.
public final class UserDefaultsRelayConsentStore: RelayConsentStore, @unchecked Sendable {
    static let key = "relay.consentSince"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var grantedSince: Date? { defaults.object(forKey: Self.key) as? Date }
    public func grant(since: Date) { defaults.set(since, forKey: Self.key) }
    public func revoke() {
        defaults.removeObject(forKey: Self.key)
        setPause(nil)
        setUnreachable(false)
    }

    static let pauseKey = "relay.pauseReason"
    static let pauseUntilKey = "relay.pauseUntil"
    static let installationKey = "relay.installationID"
    static let unreachableKey = "relay.unreachable"

    public var isUnreachable: Bool { defaults.bool(forKey: Self.unreachableKey) }

    public func setUnreachable(_ unreachable: Bool) {
        if unreachable {
            defaults.set(true, forKey: Self.unreachableKey)
        } else {
            defaults.removeObject(forKey: Self.unreachableKey)
        }
    }

    public var pause: RelayPause? {
        guard let code = defaults.string(forKey: Self.pauseKey),
            let reason = RelayPause.Reason(rawValue: code),
            let until = defaults.object(forKey: Self.pauseUntilKey) as? Date
        else { return nil }
        return RelayPause(reason: reason, until: until)
    }

    public func setPause(_ pause: RelayPause?) {
        guard let pause else {
            defaults.removeObject(forKey: Self.pauseKey)
            defaults.removeObject(forKey: Self.pauseUntilKey)
            return
        }
        defaults.set(pause.reason.rawValue, forKey: Self.pauseKey)
        defaults.set(pause.until, forKey: Self.pauseUntilKey)
    }

    public func installationID() -> String {
        if let id = defaults.string(forKey: Self.installationKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.installationKey)
        return id
    }

    public func forgetInstallation() { defaults.removeObject(forKey: Self.installationKey) }
}

/// The relay connection together with the consent to use it. Delivery is allowed only when both exist.
public struct RelayLink: Sendable {
    private let connections: any RelayConnectionStore
    private let consent: any RelayConsentStore

    public init(connections: any RelayConnectionStore, consent: any RelayConsentStore) {
        self.connections = connections
        self.consent = consent
    }

    /// The connection to deliver with, or nil. Without consent the stored item is neither read nor removed:
    /// defaults can be unreadable before the first unlock, and removing it then would lose a valid connection.
    public func activeConnection() throws -> RelayConnection? {
        guard consent.isGranted else { return nil }
        return try connections.load()
    }

    /// Consent is given last, so a failed save leaves delivery off.
    ///
    /// A new token for the receiver already in use keeps the instant consent was given, so what is queued for it
    /// still goes. Any other connect starts from `now`: nothing logged earlier is sent to it.
    public func connect(_ connection: RelayConnection, now: Date = Date()) throws {
        let earlier = consent.grantedSince
        if earlier != nil, (try? connections.load())?.baseURL == connection.baseURL {
            // A failed save keeps the old token, so nothing about the consent changes. A saved one ends
            // any pause, so the receiver is asked again.
            try connections.save(connection)
            consent.setPause(nil)
            consent.setUnreachable(false)
            return
        }
        consent.revoke()
        try connections.save(connection)
        consent.grant(since: now)
    }

    /// The address of the stored connection, with or without consent.
    public func storedAddress() throws -> URL? {
        try connections.load()?.baseURL
    }

    /// Whether the phone holds a connection that is not in use, as after a reinstall. One that cannot be read
    /// counts, so it can still be removed.
    public var holdsUnusedConnection: Bool {
        guard !consent.isGranted else { return false }
        do { return try connections.load() != nil } catch { return true }
    }

    /// Whether an entry first logged at `loggedAt` is one the current connection may be sent.
    public func covers(entryLoggedAt loggedAt: Date) -> Bool {
        consent.covers(entryLoggedAt: loggedAt)
    }

    /// Consent goes first, so delivery stays off even when the item cannot be removed.
    public func disconnect() throws {
        consent.revoke()
        consent.forgetInstallation()
        try connections.clear()
    }

    public var pause: RelayPause? { consent.pause }
    public func setPause(_ pause: RelayPause?) { consent.setPause(pause) }
    public var isUnreachable: Bool { consent.isUnreachable }
    public func setUnreachable(_ unreachable: Bool) { consent.setUnreachable(unreachable) }
    public func installationID() -> String { consent.installationID() }
}

/// Erase all data's eraser for the relay connection.
public final class RelayConnectionEraser: JournalErasing {
    public static let name = "relay connection"
    public let erasureName = RelayConnectionEraser.name
    private let link: RelayLink

    public init(link: RelayLink) {
        self.link = link
    }

    public convenience init(store: any RelayConnectionStore, consent: any RelayConsentStore) {
        self.init(link: RelayLink(connections: store, consent: consent))
    }

    public func eraseAll() throws {
        try link.disconnect()
    }
}
