import Foundation

/// The parts of the HTTP exchange that need no connection: the two addresses and the capabilities document.
public enum IntakeContextHTTP {
    public static let capabilitiesPath = "v1/intake-context/capabilities"
    public static let batchesPath = "v1/intake-context/batches"

    /// The route under the receiver's address, which may carry a base path and a trailing slash.
    public static func url(base: URL, path: String) -> URL {
        var text = base.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        // `text` is an absolute address that already parsed, and `path` is one of the constants above.
        return URL(string: text + "/" + path) ?? base.appendingPathComponent(path)
    }

    public struct MalformedCapabilities: Error, Equatable {
        public init() {}
    }

    /// Reads a capabilities document. Every field is required, and both limits must be above zero.
    public static func decodeCapabilities(_ data: Data) throws -> IntakeContextCapabilities {
        struct Document: Decodable {
            struct Authentication: Decodable {
                let scheme: String
                let header: String
                let token_type: String
            }
            let schema: String
            let supported_versions: [String]
            let max_body_bytes: Int
            let max_operations: Int
            let authentication: Authentication
            let features: [String]
        }
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
            document.max_body_bytes > 0, document.max_operations > 0
        else { throw MalformedCapabilities() }
        return IntakeContextCapabilities(
            schema: document.schema, supportedVersions: document.supported_versions,
            maxBodyBytes: document.max_body_bytes, maxOperations: document.max_operations,
            authentication: IntakeContextAuthentication(
                scheme: document.authentication.scheme, header: document.authentication.header,
                tokenType: document.authentication.token_type),
            features: document.features)
    }
}
