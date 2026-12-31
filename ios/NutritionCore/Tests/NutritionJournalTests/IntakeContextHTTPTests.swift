import Foundation
import XCTest
@testable import NutritionJournal

final class IntakeContextHTTPTests: XCTestCase {
    private let document = """
        {"schema":"healthrelay.intake-context","supported_versions":["1.0"],"max_body_bytes":1024,
        "max_operations":5,"authentication":{"scheme":"bearer","header":"Authorization","token_type":"intake"},
        "features":["upsert","delete"]}
        """

    func testARouteSitsUnderTheAddressWithOrWithoutASlashOrABasePath() throws {
        for (base, expected) in [
            ("https://host.example", "https://host.example/v1/intake-context/batches"),
            ("https://host.example/", "https://host.example/v1/intake-context/batches"),
            ("https://host.example/base", "https://host.example/base/v1/intake-context/batches"),
        ] {
            let url = IntakeContextHTTP.url(base: try XCTUnwrap(URL(string: base)), path: IntakeContextHTTP.batchesPath)
            XCTAssertEqual(url.absoluteString, expected)
        }
    }

    func testAStatedWaitIsHeldToADay() {
        for (stated, held) in [(Int.max, 86_400), (-5, 0), (900, 900)] {
            XCTAssertEqual(
                IntakeContextTransportResponse(statusCode: 429, retryAfterSeconds: stated).retryAfterSeconds, held)
        }
    }

    func testRetryAfterIsSecondsOrAnHTTPDate() {
        let now = Date(timeIntervalSince1970: 784_111_777)
        XCTAssertEqual(IntakeContextHTTP.retryAfterSeconds("120", now: now), 120)
        XCTAssertEqual(IntakeContextHTTP.retryAfterSeconds("Sun, 06 Nov 1994 08:59:37 GMT", now: now), 600)
        XCTAssertEqual(IntakeContextHTTP.retryAfterSeconds("Sun, 06 Nov 1994 08:00:00 GMT", now: now), 0)
        XCTAssertNil(IntakeContextHTTP.retryAfterSeconds("soon", now: now))
    }

    func testACapabilitiesDocumentIsRead() throws {
        let capabilities = try IntakeContextHTTP.decodeCapabilities(Data(document.utf8))
        XCTAssertEqual(capabilities.schema, "healthrelay.intake-context")
        XCTAssertEqual(capabilities.maxOperations, 5)
        XCTAssertEqual(capabilities.maxBodyBytes, 1024)
        XCTAssertEqual(capabilities.features, ["upsert", "delete"])
    }

    func testADocumentMissingFeaturesOrWithoutALimitIsRefused() {
        for bad in [
            document.replacingOccurrences(of: ",\n\"features\":[\"upsert\",\"delete\"]", with: ""),
            document.replacingOccurrences(of: "\"max_operations\":5", with: "\"max_operations\":0"),
            document.replacingOccurrences(of: "\"max_body_bytes\":1024", with: "\"max_body_bytes\":-1"),
            "[]",
        ] {
            XCTAssertNotEqual(bad, document)
            XCTAssertThrowsError(try IntakeContextHTTP.decodeCapabilities(Data(bad.utf8)), bad)
        }
    }
}
