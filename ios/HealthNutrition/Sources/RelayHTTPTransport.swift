import Foundation
import NutritionJournal
import NutritionProviders

/// The connection to one receiver, made for each delivery pass while the person has one connected.
///
/// It keeps nothing: no cache, no cookies, no stored credentials. It follows no redirect, so neither the token nor
/// intake data goes to an address other than the one given.
final class RelayHTTPTransport: IntakeContextTransport {
    /// Why nothing came back. `URLError` carries the failing address, which is private, so it is not passed on.
    enum Failure: Error, Equatable {
        case unreachable
    }

    /// Far above any capabilities document or batch result.
    static let maxResponseBytes = 1 * 1_024 * 1_024

    private let baseURL: URL
    private let session: URLSession

    init(connection: RelayConnection, configuration: URLSessionConfiguration = RelayHTTPTransport.configuration()) {
        baseURL = connection.baseURL
        session = URLSession(configuration: configuration, delegate: RelayRedirectRefuser(), delegateQueue: nil)
    }

    /// A session holds its delegate and connections until it is told to let go.
    deinit {
        session.finishTasksAndInvalidate()
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    func capabilities(token: String) async throws -> IntakeContextTransportResponse {
        try await perform(request(IntakeContextHTTP.capabilitiesPath, token: token))
    }

    func send(batch: Data, token: String) async throws -> IntakeContextTransportResponse {
        var request = request(IntakeContextHTTP.batchesPath, token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = batch
        return try await perform(request)
    }

    /// The header is fixed: a receiver does not get to name where the token goes.
    func request(_ path: String, token: String) -> URLRequest {
        var request = URLRequest(url: IntakeContextHTTP.url(base: baseURL, path: path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func perform(_ request: URLRequest) async throws -> IntakeContextTransportResponse {
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await BoundedResponseLoader.data(
                for: request, session: session, maxBytes: Self.maxResponseBytes)
        } catch {
            throw Failure.unreachable
        }
        let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap {
            IntakeContextHTTP.retryAfterSeconds($0, now: Date())
        }
        return IntakeContextTransportResponse(
            statusCode: http.statusCode, retryAfterSeconds: wait, body: data)
    }
}

/// Answers every redirect with "do not follow", so the redirect itself is the response.
final class RelayRedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
