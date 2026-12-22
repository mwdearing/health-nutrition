import Foundation
import NutritionDomain
@testable import NutritionJournal
import XCTest

/// A version 10 export carries which favorites repeat with their product kept out of Library, and the importer
/// restores exactly those. Runs the real export and import through real stores (#414).
final class JournalFavoriteExclusionRoundTripTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func favorite(_ id: String) -> FavoriteTemplate {
        FavoriteTemplate(id: id, displayName: "Example \(id)", category: "food", components: [])
    }

    func testAKeptFavoriteSurvivesAnExportAndImportAndAnotherDoesNot() throws {
        let directory = try makeDirectory()
        let source = try SwiftDataJournalStore(url: directory.appendingPathComponent("source.store"))
        let sourceFavorites = try SwiftDataFavoritesStore(url: directory.appendingPathComponent("source-favorites.store"))
        try sourceFavorites.add(favorite("kept"))
        try sourceFavorites.add(favorite("saved"))
        try source.keepFavoriteOutOfLibrary(favoriteID: "kept")

        let export = try JournalExporter.makeExport(
            store: source, favorites: sourceFavorites, goals: InMemoryGoalStore(),
            appVersion: "test", exportedAt: Date(timeIntervalSince1970: 1_777_000_000))
        let data = try JournalExporter.encode(export)

        let target = try SwiftDataJournalStore(url: directory.appendingPathComponent("target.store"))
        let targetFavorites = try SwiftDataFavoritesStore(url: directory.appendingPathComponent("target-favorites.store"))
        _ = try JournalImporter.importExport(data, into: target, favorites: targetFavorites)

        XCTAssertEqual(Set(try targetFavorites.list().map(\.id)), ["kept", "saved"])
        XCTAssertEqual(try target.favoriteIDsNotSavedToLibrary(), ["kept"])
    }
}
