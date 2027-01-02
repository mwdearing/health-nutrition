import Combine
import Foundation
import NutritionJournal

/// Connect, replace the token, status and disconnect for the relay receiver.
///
/// No message, state or error carries the token or the address; only `receiverHost` names the receiver. A typed
/// token is cleared once it is saved, and kept after a failed save so the person can try again.
@MainActor
public final class RelayConnectionViewModel: ObservableObject {
    public enum State: Equatable, Sendable {
        case notConnected
        case connected
        case paused(RelayNegotiation.PauseReason)
        /// The stored connection could not be read, which says nothing about whether there is one.
        case unreadable
    }

    static let invalidTokenMessage = "That is not a receiver token. Copy the whole token and try again."
    static let invalidAddressMessage = "Enter the receiver's address. It has to start with https://."
    static let busyMessage = "Your data is being erased or restored. Try again when that finishes."
    static let sendRunningMessage = "Data is being sent right now, so nothing was changed. Try again."
    static let saveFailedMessage = "The connection could not be saved. Sending is off."
    static let removeFailedMessage = "Sending is off, but the token is still on this phone. Try again."
    static let replaceFailedMessage = "The new token could not be saved. The old one is still in use."

    @Published public var addressInput = ""
    @Published public var tokenInput = ""
    @Published public private(set) var state = State.notConnected
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isWorking = false
    /// A removal failed, so Disconnect stays on offer although sending is already off.
    @Published public private(set) var tokenMayRemain = false

    /// The receiver's host, while a connection is in use.
    @Published public private(set) var receiverHost: String?

    /// The last request to the receiver got no usable reply.
    @Published public private(set) var isUnreachable = false

    /// Runs after a connection is saved, so what is queued goes without waiting for the next app event.
    public var didConnect: @MainActor () async -> Void = {}

    /// Runs after a disconnect, even one that could not remove the token: sending is off either way.
    public var didDisconnect: @MainActor () async -> Void = {}

    /// True while Erase all data or a restore runs. Set by the app once the model that knows is built.
    public var isBusy: @MainActor () -> Bool = { false }

    private let link: RelayLink
    private let gate: DeliveryRunGate
    private let waitSeconds: TimeInterval
    private let pauseReason: () -> RelayNegotiation.PauseReason?

    public init(
        link: RelayLink, gate: DeliveryRunGate,
        waitSeconds: TimeInterval = ConnectionsPrivacyViewModel.eraseWaitsForImportSeconds,
        pauseReason: @escaping () -> RelayNegotiation.PauseReason? = { nil }
    ) {
        self.link = link
        self.gate = gate
        self.waitSeconds = waitSeconds
        self.pauseReason = pauseReason
    }

    public var statusMessage: String {
        switch state {
        case .notConnected:
            return tokenMayRemain ? "Sending is off. The token is still on this phone." : "Not connected."
        case .connected:
            return isUnreachable
                ? "On, but the last try got no usable answer from your receiver. The app will try again."
                : "On. New entries are sent to your receiver."
        case .unreadable: return "The saved connection can't be read right now. Try again."
        case .paused(.tokenRejected):
            return "Paused. The receiver refused the token. Enter a new one, and check that the receiver was set up "
                + "for the producer id \(RelayDeliveryRunner.producerID)."
        case .paused(.routesOff):
            return "Paused. The receiver is not accepting meal data. Check the address and the receiver's settings."
        case .paused(.otherContract): return "Paused. The receiver uses a different data format."
        case .paused(.unsupportedVersion): return "Paused. The receiver does not accept this app's data version."
        case .paused(.missingFeatures): return "Paused. The receiver is missing something this app needs."
        }
    }

    public func refresh() {
        receiverHost = nil
        isUnreachable = link.isUnreachable
        // A token left on the phone without consent is still offered for removal.
        tokenMayRemain = link.holdsUnusedConnection
        do {
            guard try link.activeConnection() != nil else {
                state = .notConnected
                return
            }
            receiverHost = (try? link.storedAddress())?.host
            state = pauseReason().map(State.paused) ?? .connected
        } catch {
            state = .unreadable
        }
    }

    /// After Erase all data reached the stores, whether or not all of them erased: nothing typed or reported
    /// before it stays on screen, and a connection the erase could not remove is still offered for removal.
    public func afterErase(leftBehind: [String]) {
        addressInput = ""
        tokenInput = ""
        errorMessage = nil
        refresh()
        // The erase said it could not remove it, which a look at the store may not show.
        if leftBehind.contains(RelayConnectionEraser.name) { tokenMayRemain = true }
    }

    public func connect() async {
        let connection: RelayConnection
        do {
            connection = try RelayConnection(address: addressInput, token: RelayIntakeToken(tokenInput))
        } catch RelayConnectionError.invalidToken {
            errorMessage = Self.invalidTokenMessage
            return
        } catch {
            errorMessage = Self.invalidAddressMessage
            return
        }
        await save(connection, failure: Self.saveFailedMessage)
    }

    /// Saves a new token for the receiver in use. A connection that cannot be read is left as it is.
    public func replaceToken() async {
        let token: RelayIntakeToken
        do {
            token = try RelayIntakeToken(tokenInput)
        } catch {
            errorMessage = Self.invalidTokenMessage
            return
        }
        guard let url = try? link.storedAddress(),
            let connection = try? RelayConnection(address: url.absoluteString, token: token)
        else {
            refresh()
            errorMessage = Self.replaceFailedMessage
            return
        }
        await save(connection, failure: Self.replaceFailedMessage)
    }

    private func save(_ connection: RelayConnection, failure: String) async {
        var saved = false
        await change(failure: failure) {
            try link.connect(connection)
            tokenInput = ""
            addressInput = ""
            tokenMayRemain = false
            saved = true
        }
        guard saved else { return }
        await didConnect()
        refresh()
    }

    /// Takes consent back at once, without waiting for a send in progress: a receiver that never answers must
    /// not keep sending on. What that send already put on the wire cannot be recalled.
    public func disconnect() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try link.disconnect()
            tokenMayRemain = false
            errorMessage = nil
        } catch {
            tokenMayRemain = true
            errorMessage = Self.removeFailedMessage
        }
        // The screen reads off at once; `isWorking` holds a reconnect back until the queue is cleared.
        refresh()
        await didDisconnect()
    }

    /// Changes the stored connection while holding the relay gate, so no run is using it. A run still going
    /// after the wait leaves everything as it was.
    private func change(failure: String, _ write: () throws -> Void) async {
        guard !isWorking else { return }
        guard !isBusy() else {
            errorMessage = Self.busyMessage
            return
        }
        isWorking = true
        defer { isWorking = false }
        guard let hold = await gate.pause(upTo: waitSeconds) else {
            errorMessage = Self.sendRunningMessage
            return
        }
        // Asked again: an erase or a restore may have started during the wait.
        if isBusy() {
            errorMessage = Self.busyMessage
        } else {
            do {
                try write()
                errorMessage = nil
            } catch {
                errorMessage = failure
            }
            refresh()
        }
        await gate.resume(hold)
    }
}
