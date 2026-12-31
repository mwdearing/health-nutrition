import Foundation
import NutritionJournal
import XCTest
@testable import HealthNutrition

final class RelayHTTPTransportTests: XCTestCase {
    private let address = "https://receiver.example.invalid"

    private func transport() throws -> RelayHTTPTransport {
        RelayHTTPTransport(connection: try RelayConnection(
            address: address, token: RelayIntakeToken("hri_" + String(repeating: "a", count: 43))))
    }

    func testTheSessionKeepsNothing() {
        let configuration = RelayHTTPTransport.configuration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
    }

    func testTheTokenGoesInTheAuthorizationHeader() throws {
        let request = try transport().request(IntakeContextHTTP.capabilitiesPath, token: "synthetic-test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-test-token")
        XCTAssertEqual(request.url?.absoluteString, address + "/v1/intake-context/capabilities")
    }

    func testARedirectIsNotFollowed() throws {
        let url = try XCTUnwrap(URL(string: address))
        let redirect = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let followed = expectation(description: "answered")
        RelayRedirectRefuser().urlSession(
            .shared, task: URLSession.shared.dataTask(with: url), willPerformHTTPRedirection: redirect,
            newRequest: URLRequest(url: url)
        ) { request in
            XCTAssertNil(request)
            followed.fulfill()
        }
        wait(for: [followed], timeout: 1)
    }
}
