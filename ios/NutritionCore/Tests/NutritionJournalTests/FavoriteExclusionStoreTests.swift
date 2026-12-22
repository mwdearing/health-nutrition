import Foundation
@testable import NutritionJournal
import XCTest

/// The journal store records which favorites repeat with their product kept out of Library (#414).
final class FavoriteExclusionStoreTests: XCTestCase {
    private func makeStore() throws -> SwiftDataJournalStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try SwiftDataJournalStore(url: directory.appendingPathComponent("journal.store"))
    }

    func testAFavoriteKeptOutOfLibraryIsListedOnceAndOthersAreNot() throws {
        let store = try makeStore()

        try store.keepFavoriteOutOfLibrary(favoriteID: "favorite-a")
        try store.keepFavoriteOutOfLibrary(favoriteID: "favorite-a")

        XCTAssertEqual(try store.favoriteIDsNotSavedToLibrary(), ["favorite-a"])
    }

    func testNoFavoritesAreKeptOutByDefault() throws {
        XCTAssertEqual(try makeStore().favoriteIDsNotSavedToLibrary(), [])
    }
}
