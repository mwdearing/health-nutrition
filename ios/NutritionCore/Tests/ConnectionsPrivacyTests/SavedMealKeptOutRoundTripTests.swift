import Foundation
import NutritionJournal
import NutritionUI
import XCTest

/// A saved-meal item kept out of Library stays kept out across a real export and import (#414).
final class SavedMealKeptOutRoundTripTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "SavedMealKeptOut-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func item(_ id: String) -> FavoriteTemplate {
        FavoriteTemplate(
            id: id, displayName: "Example \(id)", category: "food",
            components: [FavoriteComponent(componentID: "c-\(id)", name: "Example", amountText: "1", unitSymbol: "g")])
    }

    func testAKeptSavedMealItemSurvivesAnExportAndImportAndTheOtherDoesNot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let source = try SwiftDataJournalStore(url: directory.appendingPathComponent("source.store"))
        let sourceMeals = UserDefaultsSavedMealStore(defaults: makeDefaults())
        try sourceMeals.restoreJournalSavedMeals(
            [JournalSavedMeal(id: "meal", name: "Example meal", meal: nil, items: [item("kept"), item("saved")])],
            receipt: "seed")
        try source.keepFavoriteOutOfLibrary(favoriteID: "kept")

        let export = try JournalExporter.makeExport(
            store: source, savedMeals: sourceMeals, goals: InMemoryGoalStore(),
            appVersion: "test", exportedAt: Date(timeIntervalSince1970: 1_777_000_000))
        let data = try JournalExporter.encode(export)

        let target = try SwiftDataJournalStore(url: directory.appendingPathComponent("target.store"))
        let targetMeals = UserDefaultsSavedMealStore(defaults: makeDefaults())
        _ = try JournalImporter.importExport(data, into: target, favorites: nil, savedMeals: targetMeals)

        XCTAssertEqual(try targetMeals.journalSavedMeals().flatMap(\.items).map(\.id), ["kept", "saved"])
        XCTAssertEqual(try target.favoriteIDsNotSavedToLibrary(), ["kept"])
    }
}
