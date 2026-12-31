import Foundation
import NutritionDomain
@testable import NutritionJournal
import XCTest
@testable import NutritionUI

/// A journal store held in memory. `failReads` stands in for a store that cannot be read.
private final class StubStore: JournalStore, JournalTombstoneSource, @unchecked Sendable {
    struct Unsupported: Error {}
    struct ReadFailure: Error {}

    var failReads = false
    var failNextSaveForTesting = false
    var intakes: [Intake] = []
    var deleted: [Intake] = []
    var revisionsByIntake: [String: [IntakeRevision]] = [:]
    var products: [String: ProductDefinition] = [:]

    func create(
        _ intake: Intake, components: [IntakeComponent], product: ProductDefinition?, now: Date
    ) throws -> IntakeRevision { throw Unsupported() }

    func edit(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date? = nil, timeZoneIdentifier: String? = nil
    ) throws -> IntakeRevision { throw Unsupported() }

    func editRemovingUnits(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date? = nil, timeZoneIdentifier: String? = nil, unitRemovals: [String])throws -> IntakeRevision { throw Unsupported() }

    func delete(intakeID: String, now: Date) throws { throw Unsupported() }
    func activeIntakes() throws -> [Intake] { if failReads { throw ReadFailure() } else { return intakes } }
    func revisions(of intakeID: String) throws -> [IntakeRevision] { revisionsByIntake[intakeID] ?? [] }
    func projections(of intakeID: String) throws -> [DestinationProjection] { [] }
    func pendingOutbox() throws -> [OutboxOperation] { [] }
    func product(snapshotID: String) throws -> ProductDefinition? { products[snapshotID] }
    func activeIntakesFromBackground() async throws -> [Intake] { try activeIntakes() }
    func close() {}
    func deletedIntakes() throws -> [Intake] { deleted }
}

private final class StubFavorites: FavoritesStore, @unchecked Sendable {
    var items: [FavoriteTemplate] = []

    func add(_ favorite: FavoriteTemplate) throws { items.append(favorite) }
    func remove(id: String) throws { items.removeAll { $0.id == id } }
    func list() throws -> [FavoriteTemplate] { items }
    func contains(id: String) throws -> Bool { items.contains { $0.id == id } }
    func close() {}
}

@MainActor
final class ConnectionsPrivacyViewModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_705_313_700)

    private func filledStore() -> StubStore {
        let store = StubStore()
        let id = "1f0c9d2a-6b3e-4a7f-9c5d-0e2b6f8a1d33"
        store.intakes = [
            Intake(
                id: id, category: "food", occurredAt: Date(timeIntervalSince1970: 1_705_264_200),
                timeZoneIdentifier: "Europe/Berlin", meal: "breakfast")
        ]
        store.revisionsByIntake[id] = [
            IntakeRevision(
                intakeID: id, number: 1,
                components: [IntakeComponent(componentID: "oats", name: "Oats", amount: Decimal(string: "37.5")!, unit: .g)],
                productSnapshotID: nil, changeReason: "created", createdAt: Date(timeIntervalSince1970: 1_705_264_200))
        ]
        return store
    }

    private func favorites() -> StubFavorites {
        let favorites = StubFavorites()
        favorites.items = [FavoriteTemplate(
            id: "fav-tea-1", displayName: "Sample tea", category: "drink",
            components: [FavoriteComponent(componentID: "tea", name: "Tea", amountText: "250", unitSymbol: "mL")])]
        return favorites
    }

    func testScreenStartsIdleWithNothingExportedAndNothingSent() {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites(), appVersion: "0.1.0")
        XCTAssertEqual(model.exportState, .idle)
        XCTAssertNil(model.exportFileURL)
        XCTAssertNil(model.exportFileName)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.entryCount, 0)
        XCTAssertFalse(model.appleHealthEnabled)
        XCTAssertFalse(model.healthRelayEnabled)
    }

    func testBothConnectionsAreListedButUnavailableAndSwitchingThemOnStaysOff() {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore())
        let connections = model.connections
        XCTAssertEqual(connections.map(\.title), ["Apple Health", "HealthRelay"])
        XCTAssertTrue(connections.allSatisfy { !$0.isAvailable })
        XCTAssertTrue(connections.allSatisfy { !$0.isEnabled })
        XCTAssertTrue(connections.allSatisfy { !$0.arrivingNote.isEmpty })
        XCTAssertFalse(ConnectionsPrivacyViewModel.appleHealthAvailable)
        XCTAssertFalse(ConnectionsPrivacyViewModel.healthRelayAvailable)
        // Even if a switch were moved, an unavailable connection stays off.
        model.appleHealthEnabled = true
        model.healthRelayEnabled = true
        XCTAssertTrue(model.connections.allSatisfy { !$0.isEnabled })
    }

    func testPrivacyTextExplainsAccountLookupAndSharingBoundaries() {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore())
        let text = model.privacyText.lowercased()
        XCTAssertTrue(text.contains("stays on this device"))
        XCTAssertTrue(
            model.privacyText.contains(
                "Your journal stays on this device and in your own iCloud or device backups, and is not uploaded as a whole."))
        XCTAssertTrue(text.contains("open food facts"))
        XCTAssertTrue(text.contains("community catalog"))
        // A barcode is looked up in the community catalog only, and only when signed in; Open Food Facts is named
        // for name search, never for a barcode.
        XCTAssertTrue(model.privacyText.contains("barcode to the community catalog, and only when you are signed in."))
        XCTAssertFalse(text.contains("barcode to open food facts"))
        XCTAssertTrue(text.contains("share products with the community off"))
        XCTAssertFalse(text.contains("share labels"))
        // The Health and search sentences match what the app reads and sends (PRIVACY.md).
        XCTAssertTrue(text.contains("other apps"))
        XCTAssertTrue(text.contains("height"))
        XCTAssertTrue(text.contains("nothing read from health is uploaded"))
        XCTAssertTrue(text.contains("paired apple watch"))
        XCTAssertFalse(text.contains("leaves the device"))
        XCTAssertTrue(text.contains("usda fooddata central"))
        XCTAssertFalse(text.contains("reads back only its own samples"))
        XCTAssertTrue(text.contains("does not disable barcode lookup"))
        XCTAssertTrue(text.contains("hcaptcha"))
        XCTAssertTrue(text.contains("export"))
        XCTAssertFalse(text.contains("nothing is uploaded"))
    }

    func testExportSaysHowManyRecipeVersionsItCouldNotRead() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let recipes = try SwiftDataRecipeStore(url: directory.appendingPathComponent("recipes.store"))
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(),
            store: filledStore(), favorites: favorites(), recipes: recipes, appVersion: "0.1.0")

        XCTAssertTrue(model.export(now: now))
        XCTAssertNil(model.errorMessage, "a clean store says nothing")

        try recipes.insertRawRowForTesting(
            recipeID: "broken", number: 1, title: "Broken", payloadJSON: "{not json", createdAt: now)
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(model.exportState, .ready)
        XCTAssertEqual(
            model.errorMessage, "Exported, but 1 recipe version could not be read and is not in this file.")

        try recipes.insertRawRowForTesting(
            recipeID: "broken", number: 2, title: "Broken", payloadJSON: "{not json", createdAt: now)
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(
            model.errorMessage, "Exported, but 2 recipe versions could not be read and are not in this file.")
        let url = try XCTUnwrap(model.exportFileURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    }

    func testExportWritesALocalFileThatDecodesAsTheCurrentVersion() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(),
            store: filledStore(), favorites: favorites(), appVersion: "0.1.0")
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(model.exportState, .ready)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.entryCount, 1)
        let url = try XCTUnwrap(model.exportFileURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.lastPathComponent, "journal-export-2024-01-15-101500.json")
        let document = try JournalExporter.decode(try Data(contentsOf: url))
        XCTAssertEqual(document.schemaVersion, JournalExport.currentSchemaVersion)
        XCTAssertEqual(document.appVersion, "0.1.0")
        XCTAssertEqual(document.intakes.count, 1)
        XCTAssertEqual(document.intakes.first?.revisions.first?.components.first?.amount, "37.5")
        XCTAssertEqual(document.favorites.first?.displayName, "Sample tea")
    }

    func testExportDoesNothingUntilItIsAskedFor() {
        let store = filledStore()
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: store, favorites: favorites())
        XCTAssertNil(model.exportFileURL)
        XCTAssertEqual(model.exportState, .idle)
        XCTAssertTrue(model.export(now: now))
        let url = model.exportFileURL
        // Exporting twice just rewrites the same local file; it is not queued or sent anywhere.
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(model.exportFileURL, url)
    }

    func testAFailedExportExplainsItselfAndClearsTheFile() throws {
        let store = filledStore()
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: store, favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let firstURL = try XCTUnwrap(model.exportFileURL)
        store.failReads = true
        XCTAssertFalse(model.export(now: now))
        XCTAssertEqual(model.exportState, .failed)
        XCTAssertEqual(model.errorMessage, ConnectionsPrivacyViewModel.exportFailedMessage)
        XCTAssertNil(model.exportFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
    }

    func testExportingAgainInALaterSecondReplacesTheFileInsteadOfLeavingTheOldOne() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let firstURL = try XCTUnwrap(model.exportFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))
        addTeardownBlock { try? FileManager.default.removeItem(at: firstURL) }
        // A second later the file name changes, so the first copy would otherwise stay in the temporary
        // directory with nothing left able to delete it.
        let later = now.addingTimeInterval(1)
        XCTAssertTrue(model.export(now: later))
        let secondURL = try XCTUnwrap(model.exportFileURL)
        XCTAssertNotEqual(secondURL, firstURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
        // Only the current copy is left for clearExport() to remove.
        model.clearExport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondURL.path))
    }

    func testExportingTwiceInTheSameSecondKeepsTheSingleFile() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let url = try XCTUnwrap(model.exportFileURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(model.exportFileURL, url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testTheExportedFileIsWrittenCompleteOnlyAndInOneStep() throws {
        // The file holds the whole journal, so it must be written complete-only and atomically. Reading the
        // file afterwards cannot prove that: on macOS the protection attribute comes back as
        // complete-until-first-authentication whatever was asked for, so the options themselves are checked.
        var seen: (url: URL, options: Data.WritingOptions)?
        var written: Data?
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(),
            store: filledStore(), favorites: favorites(), appVersion: "0.1.0",
            writer: { data, url, options in
                seen = (url, options)
                written = data
            })
        XCTAssertTrue(model.export(now: now))
        let recorded = try XCTUnwrap(seen)
        XCTAssertEqual(recorded.url, model.exportFileURL)
        XCTAssertTrue(recorded.options.contains(.completeFileProtection), "\(recorded.options)")
        XCTAssertTrue(recorded.options.contains(.atomic), "\(recorded.options)")
        let document = try JournalExporter.decode(try XCTUnwrap(written))
        XCTAssertEqual(document.schemaVersion, JournalExport.currentSchemaVersion)
        XCTAssertEqual(document.intakes.count, 1)
        XCTAssertEqual(ConnectionsPrivacyViewModel.exportWriteOptions, [.atomic, .completeFileProtection])
    }

func testTheRealWriterLeavesADecodableFileBehind() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let url = try XCTUnwrap(model.exportFileURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let document = try JournalExporter.decode(try Data(contentsOf: url))
        XCTAssertEqual(document.schemaVersion, JournalExport.currentSchemaVersion)
    }

func testClearingTheExportWhenTheScreenGoesAwayLeavesNothingOnDisk() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let url = try XCTUnwrap(model.exportFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        // What the screen's `onDisappear` calls.
        model.clearExport()
        XCTAssertEqual(model.exportState, .idle)
        XCTAssertNil(model.exportFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // Leaving and coming back to the screen must not resurrect the old file or its state.
        XCTAssertNil(model.exportFileName)
        XCTAssertEqual(model.entryCount, 0)
        XCTAssertNil(model.errorMessage)
    }

func testTheExportActionStaysAvailableAfterAFailureSoItCanBeTriedAgain() {
        let store = filledStore()
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: store, favorites: favorites())
        store.failReads = true
        XCTAssertFalse(model.export(now: now))
        XCTAssertEqual(model.exportState, .failed)
        XCTAssertNotNil(model.errorMessage)
        // The only way out of a failure is another tap on the same button.
        XCTAssertTrue(model.canExport)
        store.failReads = false
        XCTAssertTrue(model.export(now: now))
        XCTAssertEqual(model.exportState, .ready)
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.exportFileURL)
    }

    func testClearExportReturnsTheScreenToItsEmptyStateAndRemovesTheFile() throws {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let url = try XCTUnwrap(model.exportFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        model.clearExport()
        XCTAssertEqual(model.exportState, .idle)
        XCTAssertNil(model.exportFileURL)
        XCTAssertNil(model.exportFileName)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.entryCount, 0)
        // The journal JSON holds the whole history, so forgetting it must delete it too.
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testClearingWithoutAnExportIsHarmlessAndReportsNothing() {
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: filledStore(), favorites: favorites())
        model.clearExport()
        XCTAssertEqual(model.exportState, .idle)
        XCTAssertNil(model.exportFileURL)
        XCTAssertNil(model.errorMessage)
    }

    func testTombstonesOfDeletedEntriesTravelWithTheExport() throws {
        let store = filledStore()
        let deletedID = "7d4a1c55-9e2b-4f60-8a3d-5c1b0f7e2a94"
        store.deleted = [
            Intake(
                id: deletedID, category: "food", occurredAt: Date(timeIntervalSince1970: 1_705_180_000),
                timeZoneIdentifier: "Europe/Berlin", lifecycle: .deleted)
        ]
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: store, favorites: favorites())
        XCTAssertTrue(model.export(now: now))
        let document = try JournalExporter.decode(try Data(contentsOf: try XCTUnwrap(model.exportFileURL)))
        XCTAssertEqual(document.tombstones.map(\.intakeID), [deletedID])
        XCTAssertEqual(model.entryCount, 1)
    }

    /// A store that cannot clear the restore flag refuses the erase before any store is touched, and offers Retry.
    func testAStoreWithoutTheRestoreFlagErasesNothingAndOffersRetry() async {
        let eraser = CountingEraser()
        let model = ConnectionsPrivacyViewModel(goals: InMemoryGoalStore(), store: StubStore(), erasers: [eraser])

        let erased = await model.eraseAllData()

        XCTAssertFalse(erased)
        XCTAssertEqual(eraser.eraseCount, 0)
        XCTAssertEqual(model.errorMessage, ConnectionsPrivacyViewModel.eraseNothingErasedMessage)
        XCTAssertTrue(model.eraseRetryAvailable)
    }
}

/// Counts erases, so a test can show that an eraser did or did not run.
private final class CountingEraser: JournalErasing, @unchecked Sendable {
    var eraseCount = 0
    let erasureName = "counting"

    func eraseAll() throws {
        eraseCount += 1
    }
}
