import Foundation
import XCTest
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
        for bad in ["", body, "hrt_" + body, "hri_" + body.dropLast(), "hri_" + body + "a",
                    "hri_" + body.dropLast() + " ", "hri_" + body.dropLast(2) + "\r\nx", "hri_" + body.dropLast() + "é"] {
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
}
