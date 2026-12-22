import Foundation
import NutritionDomain
@testable import NutritionJournal
import XCTest

/// A favorite starred from an entry kept out of Library carries `kept_out_of_library` from version 10. A version 9
/// favorite has no such key, so it reads as saved to Library, and a favorite saved to Library writes no key at all.
final class JournalFavoriteExclusionExportTests: XCTestCase {
    private func favorite(keptOutOfLibrary: Bool) -> JournalExportFavorite {
        JournalExportFavorite(
            id: "0F000000-0000-4000-8000-000000000001", displayName: "Example oats", category: "food",
            meal: nil, productSnapshotID: nil, components: [])
            .with(keptOutOfLibrary: keptOutOfLibrary)
    }

    private func json(_ value: JournalExportFavorite) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(value)) as? [String: Any])
    }

    func testAVersion9FavoriteReadsAsSavedToLibrary() throws {
        let data = Data("""
        {"id":"0F000000-0000-4000-8000-000000000001","display_name":"Example oats","category":"food","components":[]}
        """.utf8)
        let decoded = try JSONDecoder().decode(JournalExportFavorite.self, from: data)

        XCTAssertFalse(decoded.keptOutOfLibrary)
    }

    func testAKeptFavoriteWritesTheVersion10KeyAndReadsItBack() throws {
        let kept = favorite(keptOutOfLibrary: true)

        XCTAssertEqual(try json(kept)["kept_out_of_library"] as? Bool, true)
        let decoded = try JSONDecoder().decode(JournalExportFavorite.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(decoded, kept)
        XCTAssertTrue(decoded.keptOutOfLibrary)
    }

    func testAFavoriteSavedToLibraryWritesNoKey() throws {
        XCTAssertNil(try json(favorite(keptOutOfLibrary: false))["kept_out_of_library"])
    }
}

private extension JournalExportFavorite {
    func with(keptOutOfLibrary: Bool) -> JournalExportFavorite {
        var copy = self
        copy.keptOutOfLibrary = keptOutOfLibrary
        return copy
    }
}
