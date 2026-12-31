import Foundation
import XCTest

@testable import NutritionProviders

/// Issue #1221 item 18: only the auth server's own refusal ends the session. All values are synthetic.
final class CommunityRefreshRefusalTests: XCTestCase {
    private struct FixedTransport: CommunityTransport {
        let status: Int
        let body: String

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }

    private func refresh(status: Int, body: String) async throws -> (CommunityError?, CommunitySession?) {
        let store = MemorySessionStore(testSession(expiresAt: testNow.addingTimeInterval(10)))
        let auth = CommunityAuth(
            config: try makeConfig(), transport: FixedTransport(status: status, body: body), store: store,
            now: { testNow })
        do {
            _ = try await auth.validSession()
            return (nil, store.load())
        } catch let error as CommunityError {
            return (error, store.load())
        }
    }

    func testAForbiddenPageWithoutAnAuthErrorKeepsTheSession() async throws {
        for body in ["<html>Blocked</html>", "{}", #"{"error":"forbidden"}"#] {
            let (error, session) = try await refresh(status: 403, body: body)
            XCTAssertEqual(error, .permissionDenied)
            XCTAssertNotNil(session)
        }
    }

    func testAForbiddenReplyFromTheAuthServerEndsTheSession() async throws {
        let (error, session) = try await refresh(status: 403, body: #"{"code":403,"error_code":"user_banned"}"#)
        XCTAssertEqual(error, .signedOut)
        XCTAssertNil(session)
    }

    func testARejectedRefreshTokenStillEndsTheSession() async throws {
        for status in [400, 401] {
            let (error, session) = try await refresh(status: status, body: "{}")
            XCTAssertEqual(error, .signedOut)
            XCTAssertNil(session)
        }
    }
}

private final class MemorySessionStore: CommunitySessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: CommunitySession?

    init(_ session: CommunitySession?) { self.session = session }
    func load() -> CommunitySession? { lock.withLock { session } }
    func save(_ session: CommunitySession) throws { lock.withLock { self.session = session } }
    func clear() throws { lock.withLock { session = nil } }
}
