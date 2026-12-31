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

    func testEraseRemovesTheConnection() throws {
        let store = InMemoryRelayConnectionStore()
        try store.save(connection())
        XCTAssertNotNil(try store.load())

        try RelayConnectionEraser(store: store).eraseAll()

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
