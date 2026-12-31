/// Whether this build can deliver to a receiver, decided from its capabilities alone.
///
/// A receiver that cannot take what this build sends pauses delivery: the queued operations are kept, and the
/// same decision made against a later capabilities document can resume it. Nothing here enables delivery.
public enum RelayNegotiation: Sendable, Equatable {
    /// Delivery can run. `sendsLinkProjections` is false for a receiver without that optional feature.
    case ready(sendsLinkProjections: Bool)
    case paused(PauseReason)

    public enum PauseReason: Sendable, Equatable {
        /// The endpoint answered another contract's schema, so its version list says nothing about this one.
        case otherContract(schema: String)
        case unsupportedVersion(supported: [String])
        /// Features this build cannot deliver without, in the order they are listed in `requiredFeatures`.
        case missingFeatures([String])
        /// The receiver refused the token when asked what it accepts, so nothing was offered to it.
        case tokenRejected
        /// The intake routes are not there: the receiver has them turned off, or the address is wrong.
        case routesOff
    }

    /// The operations every queue can hold.
    public static let requiredFeatures = ["upsert", "delete"]
    public static let linkProjectionFeature = "link_projection"

    public init(_ capabilities: IntakeContextCapabilities) {
        let missing = Self.requiredFeatures.filter { !capabilities.features.contains($0) }
        if capabilities.schema != IntakeContextEncoder.schema {
            self = .paused(.otherContract(schema: capabilities.schema))
        } else if !capabilities.supports(schemaVersion: IntakeContextEncoder.schemaVersion) {
            self = .paused(.unsupportedVersion(supported: capabilities.supportedVersions))
        } else if !missing.isEmpty {
            self = .paused(.missingFeatures(missing))
        } else {
            self = .ready(sendsLinkProjections: capabilities.features.contains(Self.linkProjectionFeature))
        }
    }
}
