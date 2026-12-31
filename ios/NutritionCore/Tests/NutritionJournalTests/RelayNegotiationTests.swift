import XCTest

@testable import NutritionJournal

final class RelayNegotiationTests: XCTestCase {
    private func negotiate(
        schema: String = IntakeContextEncoder.schema,
        versions: [String] = [IntakeContextEncoder.schemaVersion],
        features: [String] = ["upsert", "delete", "link_projection"]
    ) -> RelayNegotiation {
        RelayNegotiation(
            IntakeContextCapabilities(
                schema: schema, supportedVersions: versions, maxBodyBytes: 1_000, maxOperations: 10,
                authentication: RelayDeliveryWorkerTests.capabilities().authentication, features: features))
    }

    func testAFullReceiverIsReady() {
        XCTAssertEqual(negotiate(), .ready(sendsLinkProjections: true))
    }

    func testLinkProjectionIsOptional() {
        XCTAssertEqual(negotiate(features: ["upsert", "delete"]), .ready(sendsLinkProjections: false))
    }

    func testAnotherContractPausesBeforeItsVersionsAreRead() {
        XCTAssertEqual(negotiate(schema: "other", versions: []), .paused(.otherContract(schema: "other")))
    }

    func testAnUnknownVersionPauses() {
        XCTAssertEqual(negotiate(versions: ["9.0"]), .paused(.unsupportedVersion(supported: ["9.0"])))
    }

    func testADisappearedRequiredFeaturePauses() {
        XCTAssertEqual(negotiate(features: ["upsert"]), .paused(.missingFeatures(["delete"])))
        XCTAssertEqual(negotiate(features: []), .paused(.missingFeatures(["upsert", "delete"])))
    }
}
