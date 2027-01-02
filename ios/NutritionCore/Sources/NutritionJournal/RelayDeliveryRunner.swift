import Foundation

/// A recorded pause: why delivery to the relay is waiting, and until when.
public struct RelayPause: Equatable, Sendable {
    /// The reason kept across launches. The receiver's own text is not stored.
    public enum Reason: String, Sendable {
        case tokenRejected, routesOff, otherContract, unsupportedVersion, missingFeatures
    }

    public let reason: Reason
    public let until: Date

    public init(reason: Reason, until: Date) {
        self.reason = reason
        self.until = until
    }

    /// How long a pause the receiver can be fixed out of holds before it is asked again.
    static let retryAfter: TimeInterval = 60 * 60

    /// A refused token waits for a new connect, which clears the pause. Anything else is asked again later.
    public init(_ reason: RelayNegotiation.PauseReason, now: Date) {
        switch reason {
        case .tokenRejected: self.reason = .tokenRejected
        case .routesOff: self.reason = .routesOff
        case .otherContract: self.reason = .otherContract
        case .unsupportedVersion: self.reason = .unsupportedVersion
        case .missingFeatures: self.reason = .missingFeatures
        }
        until = self.reason == .tokenRejected ? .distantFuture : now.addingTimeInterval(Self.retryAfter)
    }

    /// The reason as the connection screen reads it.
    public var negotiationReason: RelayNegotiation.PauseReason {
        switch reason {
        case .tokenRejected: return .tokenRejected
        case .routesOff: return .routesOff
        case .otherContract: return .otherContract(schema: "")
        case .unsupportedVersion: return .unsupportedVersion(supported: [])
        case .missingFeatures: return .missingFeatures([])
        }
    }
}

/// Runs one relay delivery pass with the connection the person agreed to, or does nothing.
public struct RelayDeliveryRunner: Sendable {
    /// The receiver-side name of this app. Receiver setup registers it under `--producer-id`.
    public static let producerID = "nutrition-app"

    /// The connection changed after the pass took it, so its token must not go to the address the pass has.
    struct ConnectionChanged: Error {}

    private let store: any RelayDeliveryStore
    private let link: RelayLink
    private let gate: DeliveryRunGate
    private let writerBundleID: String
    private let transport: @Sendable (RelayConnection) -> any IntakeContextTransport
    private let isBusy: @Sendable () async -> Bool
    /// One pass at a time, from the pause check to the pause it records, so a pass that waited sees what the one
    /// before it found. The installation id is also made under it.
    private let passes = DeliveryRunGate()

    public init(
        store: any RelayDeliveryStore, link: RelayLink, gate: DeliveryRunGate, writerBundleID: String,
        transport: @escaping @Sendable (RelayConnection) -> any IntakeContextTransport,
        isBusy: @escaping @Sendable () async -> Bool
    ) {
        self.store = store
        self.link = link
        self.gate = gate
        self.writerBundleID = writerBundleID
        self.transport = transport
        self.isBusy = isBusy
    }

    /// Takes everything still queued for the relay off the queue, after a disconnect. It does not wait for a
    /// pass in progress, which may be waiting on a receiver that never answers.
    public func withdrawQueued() {
        // A store that cannot be read keeps its rows; a later connect settles them unsent.
        for operation in (try? store.pendingOutbox()) ?? [] where operation.destination == .relay {
            try? store.withdraw(operationID: operation.operationID)
        }
    }

    @discardableResult
    public func run(now: Date) async -> [RelayDeliveryOutcome] {
        await passes.enter()
        let outcomes = await pass(now: now)
        await passes.leave()
        return outcomes
    }

    private func pass(now: Date) async -> [RelayDeliveryOutcome] {
        guard await !isBusy() else { return [] }
        guard let connection = try? link.activeConnection() else { return [] }
        if let pause = link.pause, pause.until > now { return [] }
        let reach = ReachabilityRecorder(transport(connection))
        let worker = RelayDeliveryWorker(
            store: store,
            transport: reach,
            encoder: IntakeContextEncoder(scope: IntakeContextProducerScope(
                producerID: Self.producerID, writerBundleID: writerBundleID,
                installationID: link.installationID())),
            token: {
                // Asked for before every request. A run may have waited on the gate while the person changed
                // receivers.
                guard try link.activeConnection() == connection else { throw ConnectionChanged() }
                return connection.token.value
            },
            gate: gate,
            accepts: { link.covers(entryLoggedAt: $0) })
        let outcomes = await worker.runOnce(now: now)
        record(outcomes, for: connection, now: now)
        // A pass that asked nothing learned nothing, so what was last seen stands.
        if let replied = await reach.replied, (try? link.activeConnection()) == connection {
            link.setUnreachable(!replied)
        }
        return outcomes
    }

    private func record(_ outcomes: [RelayDeliveryOutcome], for connection: RelayConnection, now: Date) {
        // A pause belongs to the connection that caused it, not to one made while the pass ran.
        guard (try? link.activeConnection()) == connection else { return }
        for outcome in outcomes {
            if case .paused(_, let reason) = outcome {
                link.setPause(RelayPause(reason, now: now))
                return
            }
        }
        if outcomes.contains(where: \.isResolved) { link.setPause(nil) }
    }
}

/// Notes whether the last request of a pass got a usable reply from the receiver.
private actor ReachabilityRecorder: IntakeContextTransport {
    private let base: any IntakeContextTransport
    /// Nil until a request finishes. A canceled one says nothing about the receiver.
    private(set) var replied: Bool?

    init(_ base: any IntakeContextTransport) {
        self.base = base
    }

    func capabilities(token: String) async throws -> IntakeContextTransportResponse {
        try await noting { try await base.capabilities(token: token) }
    }

    func send(batch: Data, token: String) async throws -> IntakeContextTransportResponse {
        try await noting { try await base.send(batch: batch, token: token) }
    }

    private func noting(
        _ request: () async throws -> IntakeContextTransportResponse
    ) async throws -> IntakeContextTransportResponse {
        do {
            let response = try await request()
            // A proxy answers these for a receiver that is down.
            replied = !(502...504).contains(response.statusCode)
            return response
        } catch {
            if !Task.isCancelled && !(error is CancellationError) { replied = false }
            throw error
        }
    }
}
