import Foundation
import XCTest
#if canImport(Security)
import Security
#endif
@testable import NutritionJournal

final class RelayConnectionTests: XCTestCase {
    /// Obviously fake, and shaped like a real token.
    private let text = "hri_" + String(repeating: "a", count: 43)
    private let address = "https://receiver.example.invalid"

    private func connection() throws -> RelayConnection {
        try RelayConnection(address: address, token: RelayIntakeToken(text))
    }

    func testAPastedTokenIsTrimmed() throws {
        XCTAssertEqual(try RelayIntakeToken("  \(text)\n").value, text)
    }

    func testOtherTextIsNotAToken() {
        let body = String(repeating: "a", count: 43)
        let short = String(repeating: "a", count: 42)
        var others: [String] = ["", body]
        others.append("hrt_" + body)
        others.append("hri_" + short)
        others.append("hri_" + body + "a")
        others.append("hri_" + short + "é")
        others.append("hri_" + short + "+")
        others.append("hri_" + String(repeating: "a", count: 41) + "\r\nx")
        others.append("hri_" + String(repeating: "a", count: 21) + " " + String(repeating: "a", count: 21))
        for bad in others {
            XCTAssertThrowsError(try RelayIntakeToken(bad), bad) {
                XCTAssertEqual($0 as? RelayConnectionError, .invalidToken)
            }
        }
    }

    func testOnlyAPlainHTTPSAddressIsAccepted() throws {
        let token = try RelayIntakeToken(text)
        for bad in ["", "receiver.example.invalid", "http://receiver.example.invalid", "https://",
                    "https://user@receiver.example.invalid", "https://receiver.example.invalid?a=b",
                    "https://receiver.example.invalid#a"] {
            XCTAssertThrowsError(try RelayConnection(address: bad, token: token), bad) {
                XCTAssertEqual($0 as? RelayConnectionError, .invalidAddress)
            }
        }
        XCTAssertNoThrow(try RelayConnection(address: "https://receiver.example.invalid:8443/base", token: token))
    }

    func testPrintingShowsNeitherTheTokenNorTheAddress() throws {
        let connection = try connection()
        var dumped = ""
        dump(connection, to: &dumped)
        dump(connection.token, to: &dumped)
        for printed in ["\(connection)", "\(connection.token)", String(reflecting: connection),
                        String(reflecting: connection.token), "\([connection])", dumped] {
            XCTAssertFalse(printed.contains("hri_"), printed)
            XCTAssertFalse(printed.contains("example.invalid"), printed)
        }
    }

    func testTheStoredFormRoundTripsAndATamperedOneDoesNot() throws {
        let data = try StoredRelayConnection.encode(connection())
        XCTAssertEqual(try StoredRelayConnection.decode(data), try connection())
        for tampered in ["{}", "junk", "{\"address\":\"http://receiver.example.invalid\",\"token\":\"\(text)\"}",
                         "{\"address\":\"\(address)\",\"token\":\"hri_short\"}"] {
            XCTAssertThrowsError(try StoredRelayConnection.decode(Data(tampered.utf8)), tampered) {
                XCTAssertEqual($0 as? RelayConnectionError, .storage)
            }
        }
    }

    func testOnlyANewReceiverMovesTheInstantSendingStartsFrom() throws {
        let link = RelayLink(connections: InMemoryRelayConnectionStore(), consent: InMemoryRelayConsentStore())
        let first = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        XCTAssertFalse(link.covers(entryLoggedAt: later), "nothing is covered before a connect")

        try link.connect(connection(), now: first)
        XCTAssertFalse(link.covers(entryLoggedAt: first.addingTimeInterval(-1)))
        XCTAssertTrue(link.covers(entryLoggedAt: first))

        try link.connect(connection(), now: later)
        XCTAssertTrue(link.covers(entryLoggedAt: first), "a new token for the same receiver keeps the start")

        let other = try RelayConnection(address: "https://other.example.invalid", token: RelayIntakeToken(text))
        try link.connect(other, now: later)
        XCTAssertFalse(link.covers(entryLoggedAt: first), "another receiver gets nothing logged before it")

        try link.disconnect()
        try link.connect(other, now: later.addingTimeInterval(1))
        XCTAssertFalse(link.covers(entryLoggedAt: later), "a disconnect ends the start too")
    }

    func testADeliveryNeedsBothTheConnectionAndConsent() throws {
        let store = InMemoryRelayConnectionStore()
        let consent = InMemoryRelayConsentStore()
        let link = RelayLink(connections: store, consent: consent)
        try store.save(connection())
        XCTAssertNil(try link.activeConnection(), "a stored item alone, as after a reinstall, stays off")
        XCTAssertNotNil(try store.load(), "and is not removed")

        try link.connect(connection())
        XCTAssertEqual(try link.activeConnection(), try connection())

        try link.disconnect()
        XCTAssertFalse(consent.isGranted)
        XCTAssertNil(try store.load())
    }

    func testAFailedStoreLeavesDeliveryOff() throws {
        let consent = InMemoryRelayConsentStore(granted: true)
        let link = RelayLink(connections: FailingRelayConnectionStore(), consent: consent)

        XCTAssertThrowsError(try link.connect(connection()))
        XCTAssertFalse(consent.isGranted)
        consent.grant(since: Date())
        XCTAssertThrowsError(try link.disconnect())
        XCTAssertFalse(consent.isGranted)
    }

    func testConsentIsKeptUnderItsOwnDefaultsKey() throws {
        let suite = "relay-consent-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = UserDefaultsRelayConsentStore(defaults: defaults)
        XCTAssertFalse(consent.isGranted)
        consent.grant(since: Date())
        XCTAssertNotNil(defaults.object(forKey: "relay.consentSince"))
        consent.revoke()
        XCTAssertNil(defaults.object(forKey: "relay.consentSince"))
    }

    func testEraseRemovesTheConnection() throws {
        let store = InMemoryRelayConnectionStore()
        try store.save(connection())
        XCTAssertNotNil(try store.load())

        try RelayConnectionEraser(store: store, consent: InMemoryRelayConsentStore(granted: true)).eraseAll()

        XCTAssertNil(try store.load())
    }

#if canImport(Security)
    func testKeychainStatusesMapWithoutTouchingTheKeychain() throws {
        typealias Store = KeychainRelayConnectionStore
        XCTAssertNil(try Store.decodeLoadResult(status: errSecItemNotFound, data: nil))
        XCTAssertThrowsError(try Store.decodeLoadResult(status: errSecSuccess, data: nil))
        XCTAssertThrowsError(try Store.decodeLoadResult(status: errSecInteractionNotAllowed, data: nil))
        let data = try StoredRelayConnection.encode(connection())
        XCTAssertEqual(try Store.decodeLoadResult(status: errSecSuccess, data: data), try connection())
        XCTAssertFalse(try Store.needsAdd(afterUpdate: errSecSuccess))
        XCTAssertTrue(try Store.needsAdd(afterUpdate: errSecItemNotFound))
        XCTAssertThrowsError(try Store.needsAdd(afterUpdate: errSecInteractionNotAllowed))
        XCTAssertNoThrow(try Store.validateDeleteStatus(errSecItemNotFound))
        XCTAssertThrowsError(try Store.validateDeleteStatus(errSecInteractionNotAllowed))
    }
#endif
}

private struct FailingRelayConnectionStore: RelayConnectionStore {
    func load() throws -> RelayConnection? { throw RelayConnectionError.storage }
    func save(_ connection: RelayConnection) throws { throw RelayConnectionError.storage }
    func clear() throws { throw RelayConnectionError.storage }
}
