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

    func testAResponseOverTheSizeLimitIsRefused() async throws {
        let configuration = RelayHTTPTransport.configuration()
        configuration.protocolClasses = [OversizedResponse.self]
        let transport = RelayHTTPTransport(connection: try RelayConnection(
            address: address, token: RelayIntakeToken("hri_" + String(repeating: "a", count: 43))),
            configuration: configuration)

        do {
            _ = try await transport.capabilities(token: "synthetic-test-token")
            XCTFail("an oversized body must not be buffered")
        } catch {
            XCTAssertEqual(error as? RelayHTTPTransport.Failure, .unreachable)
        }
    }

    private final class OversizedResponse: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url,
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(count: RelayHTTPTransport.maxResponseBytes + 1))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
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
