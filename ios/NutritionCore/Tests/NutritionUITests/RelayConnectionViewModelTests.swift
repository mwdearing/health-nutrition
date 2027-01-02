import Foundation
import XCTest
@testable import NutritionJournal
@testable import NutritionUI

@MainActor
final class RelayConnectionViewModelTests: XCTestCase {
    private let token = "hri_" + String(repeating: "a", count: 43)
    private let address = "https://receiver.example"

    private final class FailingStore: RelayConnectionStore, @unchecked Sendable {
        let inner = InMemoryRelayConnectionStore()
        var failsLoad = false
        var failsSave = false
        var failsClear = false

        func load() throws -> RelayConnection? {
            if failsLoad { throw RelayConnectionError.storage }
            return try inner.load()
        }
        func save(_ connection: RelayConnection) throws {
            if failsSave { throw RelayConnectionError.storage }
            try inner.save(connection)
        }
        func clear() throws {
            if failsClear { throw RelayConnectionError.storage }
            try inner.clear()
        }
    }

    private func makeModel(
        store: FailingStore, consent: InMemoryRelayConsentStore, gate: DeliveryRunGate = DeliveryRunGate(),
        pauseReason: @escaping () -> RelayNegotiation.PauseReason? = { nil }
    ) -> RelayConnectionViewModel {
        let model = RelayConnectionViewModel(
            link: RelayLink(connections: store, consent: consent), gate: gate, waitSeconds: 0.05,
            pauseReason: pauseReason)
        model.addressInput = address
        model.tokenInput = token
        return model
    }

    func testConnectSavesGivesConsentAndClearsTheToken() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)

        await model.connect()

        XCTAssertEqual(model.state, .connected)
        XCTAssertEqual(model.statusMessage, "On. New entries are sent to your receiver.")
        XCTAssertTrue(consent.isGranted)
        XCTAssertEqual(model.tokenInput, "")
        XCTAssertNil(model.errorMessage)
    }

    func testAnUnansweredReceiverIsStated() async {
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: FailingStore(), consent: consent)
        await model.connect()
        consent.setUnreachable(true)

        model.refresh()

        XCTAssertEqual(
            model.statusMessage,
            "On, but the last try got no usable answer from your receiver. The app will try again.")
    }

    func testBadInputIsRefusedWithoutEchoingIt() async {
        let store = FailingStore()
        let model = makeModel(store: store, consent: InMemoryRelayConsentStore())

        model.tokenInput = "nope"
        await model.connect()
        XCTAssertEqual(model.errorMessage, "That is not a receiver token. Copy the whole token and try again.")

        model.tokenInput = token
        model.addressInput = "http://receiver.example"
        await model.connect()
        XCTAssertEqual(model.errorMessage, "Enter the receiver's address. It has to start with https://.")
        XCTAssertEqual(model.state, .notConnected)
        XCTAssertNil(try store.inner.load())
    }

    func testARunStillSendingLeavesEverythingAsItWas() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let gate = DeliveryRunGate()
        let model = makeModel(store: store, consent: consent, gate: gate)
        await gate.enter()

        await model.connect()

        XCTAssertEqual(model.errorMessage, "Data is being sent right now, so nothing was changed. Try again.")
        XCTAssertFalse(consent.isGranted)
        XCTAssertNil(try store.inner.load())
        XCTAssertEqual(model.tokenInput, token, "kept, so the person can try again")
        await gate.leave()
    }

    func testADisconnectDoesNotWaitForARunThatIsStillSending() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let gate = DeliveryRunGate()
        let model = makeModel(store: store, consent: consent, gate: gate)
        await model.connect()
        var withdrawn = 0
        model.didDisconnect = { withdrawn += 1 }
        await gate.enter()

        await model.disconnect()

        XCTAssertFalse(consent.isGranted)
        XCTAssertNil(try store.inner.load())
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.state, .notConnected)
        XCTAssertEqual(withdrawn, 1)
        await gate.leave()
    }

    func testAnEraseInProgressRefusesAConnect() async {
        let store = FailingStore()
        let model = makeModel(store: store, consent: InMemoryRelayConsentStore())
        model.isBusy = { true }

        await model.connect()

        XCTAssertEqual(model.errorMessage, "Your data is being erased or restored. Try again when that finishes.")
        XCTAssertNil(try store.inner.load())
    }

    func testAnEraseThatStartsDuringTheWaitAlsoRefusesAConnect() async {
        let store = FailingStore()
        let model = makeModel(store: store, consent: InMemoryRelayConsentStore())
        var asked = 0
        model.isBusy = {
            asked += 1
            return asked > 1
        }

        await model.connect()

        XCTAssertEqual(model.errorMessage, "Your data is being erased or restored. Try again when that finishes.")
        XCTAssertNil(try store.inner.load())
    }

    func testAFailedSaveSaysSendingIsOff() async {
        let store = FailingStore()
        store.failsSave = true
        let consent = InMemoryRelayConsentStore(granted: true)
        let model = makeModel(store: store, consent: consent)

        await model.connect()

        XCTAssertEqual(model.errorMessage, "The connection could not be saved. Sending is off.")
        XCTAssertEqual(model.state, .notConnected)
        XCTAssertFalse(consent.isGranted)
    }

    func testAFailedRemovalKeepsDisconnectOnOffer() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)
        await model.connect()
        store.failsClear = true

        await model.disconnect()

        XCTAssertEqual(model.errorMessage, "Sending is off, but the token is still on this phone. Try again.")
        XCTAssertTrue(model.tokenMayRemain)
        XCTAssertEqual(model.statusMessage, "Sending is off. The token is still on this phone.")
        XCTAssertFalse(consent.isGranted)

        store.failsClear = false
        await model.disconnect()
        XCTAssertFalse(model.tokenMayRemain)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(try store.inner.load())
    }

    func testAnUnreadableConnectionIsNotShownAsNotConnected() {
        let store = FailingStore()
        store.failsLoad = true
        let model = makeModel(store: store, consent: InMemoryRelayConsentStore(granted: true))

        model.refresh()

        XCTAssertEqual(model.state, .unreadable)
        XCTAssertEqual(model.statusMessage, "The saved connection can't be read right now. Try again.")
    }

    func testEveryPauseReasonHasItsOwnSentence() async {
        let expected: [(RelayNegotiation.PauseReason, String)] = [
            (.tokenRejected,
             "Paused. The receiver refused the token. Enter a new one, and check that the receiver was set up "
                 + "for the producer id nutrition-app."),
            (.routesOff,
             "Paused. The receiver is not accepting meal data. Check the address and the receiver's settings."),
            (.otherContract(schema: "other"), "Paused. The receiver uses a different data format."),
            (.unsupportedVersion(supported: []), "Paused. The receiver does not accept this app's data version."),
            (.missingFeatures(["upsert"]), "Paused. The receiver is missing something this app needs."),
        ]
        for (reason, sentence) in expected {
            let model = makeModel(
                store: FailingStore(), consent: InMemoryRelayConsentStore(), pauseReason: { reason })
            await model.connect()
            XCTAssertEqual(model.state, .paused(reason))
            XCTAssertEqual(model.statusMessage, sentence)
        }
    }

    func testAFailedTokenReplaceKeepsTheOldConnectionInUse() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)
        await model.connect()
        store.failsSave = true
        model.tokenInput = token

        await model.replaceToken()

        XCTAssertEqual(model.errorMessage, "The new token could not be saved. The old one is still in use.")
        XCTAssertEqual(model.state, .connected)
        XCTAssertTrue(consent.isGranted)
    }

    func testAReplacedTokenKeepsTheAddressAndStartsAPass() async throws {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)
        await model.connect()
        let since = consent.grantedSince
        var passes = 0
        model.didConnect = { passes += 1 }
        let next = "hri_" + String(repeating: "b", count: 43)
        model.tokenInput = next

        await model.replaceToken()

        let stored = try XCTUnwrap(try store.inner.load())
        XCTAssertEqual(stored.baseURL.absoluteString, address)
        XCTAssertEqual(stored.token.value, next)
        XCTAssertEqual(model.receiverHost, "receiver.example")
        XCTAssertEqual(passes, 1)
        XCTAssertEqual(consent.grantedSince, since, "older entries stay unsent")
    }

    func testAnUnreadableConnectionIsNotReplaced() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)
        await model.connect()
        store.failsLoad = true
        model.tokenInput = token

        await model.replaceToken()

        XCTAssertEqual(model.state, .unreadable)
        XCTAssertTrue(consent.isGranted)
    }

    func testATokenLeftWithoutConsentIsOfferedForRemoval() async throws {
        let store = FailingStore()
        try store.inner.save(RelayConnection(address: address, token: RelayIntakeToken(token)))
        let model = makeModel(store: store, consent: InMemoryRelayConsentStore())

        model.refresh()

        XCTAssertEqual(model.state, .notConnected)
        XCTAssertTrue(model.tokenMayRemain)
        await model.disconnect()
        XCTAssertFalse(model.tokenMayRemain)
        XCTAssertNil(try store.inner.load())
    }

    func testTheScreenSaysWhatIsSentAndWhatStays() {
        XCTAssertEqual(
            RelayConnectionView.sentText,
            "Each entry you log after connecting is sent to your receiver: its name and item names, category, "
                + "serving, nutrients and amounts, time and time zone, the ids of the Apple Health samples written "
                + "for it, and ids for this app and installation. Later edits and deletes of those entries are sent too.")
        XCTAssertEqual(
            RelayConnectionView.limitsText,
            "Entries logged before you connected are not sent. Disconnect stops sending and removes the token from "
                + "this phone. What was already sent stays on your receiver, and later changes to it are not sent.")
    }

    func testAfterAnEraseTheStatusAndTheTypedInputAreCurrent() async {
        let store = FailingStore()
        let consent = InMemoryRelayConsentStore()
        let model = makeModel(store: store, consent: consent)
        await model.connect()
        // The erase removed the connection, and another store failed.
        try? RelayConnectionEraser(store: store, consent: consent).eraseAll()
        model.tokenInput = token

        model.afterErase(leftBehind: ["favorites"])

        XCTAssertEqual(model.state, .notConnected)
        XCTAssertEqual(model.tokenInput, "")
        XCTAssertEqual(model.addressInput, "")
        XCTAssertFalse(model.tokenMayRemain)
    }

    func testARefreshDropsTheRemovalOfferOnceNothingIsLeft() {
        let model = makeModel(store: FailingStore(), consent: InMemoryRelayConsentStore())
        model.afterErase(leftBehind: ["relay connection"])

        model.refresh()

        XCTAssertFalse(model.tokenMayRemain)
    }

    func testAnEraseThatCouldNotRemoveTheConnectionSaysSo() {
        let model = makeModel(store: FailingStore(), consent: InMemoryRelayConsentStore())

        model.afterErase(leftBehind: ["relay connection"])

        XCTAssertTrue(model.tokenMayRemain)
        XCTAssertEqual(model.statusMessage, "Sending is off. The token is still on this phone.")
    }
}
