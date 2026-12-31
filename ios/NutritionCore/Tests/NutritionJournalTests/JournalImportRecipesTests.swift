import Foundation
import NutritionDomain
import XCTest
@testable import NutritionJournal

/// Recipes in a version 11 export (#746): exported with every version, restored only when the store does not know them.
final class JournalImportRecipesTests: XCTestCase {
    private func journal() throws -> SwiftDataJournalStore {
        let store = try SwiftDataJournalStore(url: try makeRecipeStoreURL(self).appendingPathExtension("journal"))
        addTeardownBlock { store.close() }
        return store
    }

    private func recipeStore(_ versions: [RecipeVersion] = []) throws -> SwiftDataRecipeStore {
        let store = try SwiftDataRecipeStore(url: try makeRecipeStoreURL(self))
        addTeardownBlock { store.close() }
        for version in versions { try store.saveNewVersion(version) }
        return store
    }

    private var versions: [RecipeVersion] {
        [sampleVersion(), sampleVersion(number: 2, title: "Oat bake, richer")]
    }

    private func file(_ recipes: [[RecipeVersion]]) throws -> Data {
        try JournalExporter.encode(
            JournalExport(
                exportedAt: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "test", intakes: [],
                tombstones: [], favorites: [], goals: [], recipes: recipes.map(JournalExportRecipe.init(versions:))))
    }

    @discardableResult
    private func restore(_ data: Data, into recipes: RecipeStore?) throws -> JournalImportSummary {
        try JournalImporter.importExport(data, into: try journal(), favorites: nil, recipes: recipes)
    }

    func testAnExportCarriesEveryVersionAndRestoresThem() throws {
        let document = try JournalExporter.makeExport(
            store: try journal(), goals: InMemoryGoalStore(), recipes: try recipeStore(versions), appVersion: "test",
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(document.recipes.map(\.recipeID), ["recipe-1"])
        let target = try recipeStore()
        let summary = try restore(try JournalExporter.encode(document), into: target)
        XCTAssertEqual(summary.recipes, 1)
        XCTAssertEqual(try target.versions(of: "recipe-1"), versions)
        XCTAssertEqual(try target.list().recipes.count, 1)
        XCTAssertEqual(try target.list().skippedCount, 0)
    }

    func testARecipeTheDeviceHasIsNeverMerged() throws {
        let target = try recipeStore([sampleVersion(title: "Mine")])
        let summary = try restore(try file([versions]), into: target)
        XCTAssertEqual(summary.recipes, 0)
        XCTAssertEqual(try target.versions(of: "recipe-1").map(\.title), ["Mine"])
    }

    func testADeletedRecipeIsNotBroughtBack() throws {
        let target = try recipeStore([sampleVersion()])
        try target.deleteRecipe(id: "recipe-1")
        XCTAssertEqual(try restore(try file([versions]), into: target).recipes, 0)
        XCTAssertTrue(try target.list().recipes.isEmpty)
    }

    func testRecipesInAFileWithoutARecipeStoreAreRefused() throws {
        XCTAssertThrowsError(try restore(try file([versions]), into: nil)) { error in
            guard case JournalImportError.corrupt = error else { return XCTFail("expected corrupt, got \(error)") }
        }
    }

    func testVersionsOutOfOrderRefuseTheFile() throws {
        var root = try XCTUnwrap(try JSONSerialization.jsonObject(with: try file([versions])) as? [String: Any])
        var recipes = try XCTUnwrap(root["recipes"] as? [[String: Any]])
        recipes[0]["versions"] = Array(try XCTUnwrap(recipes[0]["versions"] as? [Any]).reversed())
        root["recipes"] = recipes
        let target = try recipeStore()
        XCTAssertThrowsError(try restore(try JSONSerialization.data(withJSONObject: root), into: target))
        XCTAssertTrue(try target.list().recipes.isEmpty)
    }

    func testTheReceiptIsHiddenAndTracksWhatWasWritten() throws {
        let target = try recipeStore()
        try target.recordRecipeRestoreReceipt("digest", recipeIDs: ["recipe-1"])
        XCTAssertTrue(try target.list().recipes.isEmpty)
        XCTAssertEqual(try target.list().skippedCount, 0)
        XCTAssertThrowsError(try target.markRecipeRestoreReceiptDone("digest"))
        XCTAssertTrue(try target.writeRestoredRecipe(versions, receipt: "digest"))
        try target.markRecipeRestoreReceiptDone("digest")
        XCTAssertEqual(
            try target.recipeRestoreReceipt("digest"),
            RecipeRestoreReceipt(pending: [], written: ["recipe-1"], done: true))
        try target.removeRecipeRestoreReceipt("digest")
        XCTAssertNil(try target.recipeRestoreReceipt("digest"))
        XCTAssertEqual(try target.versions(of: "recipe-1"), versions)
    }

    func testUndoKeepsARecipeChangedSinceTheRestore() throws {
        let target = try recipeStore()
        let plan = try JournalImporter.makePlan(try JournalImporter.readDocument(try file([versions])))
        try JournalImporter.addMissingRecipes(plan, into: target, receipt: "digest")
        try target.saveNewVersion(sampleVersion(number: 3, title: "Edited"))
        XCTAssertFalse(try JournalImporter.undoRecipes(plan, in: target, receipt: "digest"))
        XCTAssertEqual(try target.versions(of: "recipe-1").count, 3)
    }
}
