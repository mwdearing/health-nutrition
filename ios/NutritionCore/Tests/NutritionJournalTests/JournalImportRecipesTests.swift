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
        XCTAssertEqual(try JournalImporter.undoRecipes(plan, in: target, receipt: "digest"), 1)
        XCTAssertEqual(try target.versions(of: "recipe-1").count, 3)
    }

    private func other() -> [RecipeVersion] {
        let base = sampleVersion()
        return [RecipeVersion(
            recipeID: "recipe-2", number: 1, title: "Soup", ingredients: base.ingredients, yield: base.yield,
            notes: "", createdAt: base.createdAt)]
    }

    func testARetryAfterAPartialUndoRestoresTheRemovedRecipe() throws {
        let target = try recipeStore()
        let plan = try JournalImporter.makePlan(try JournalImporter.readDocument(try file([versions, other()])))
        try JournalImporter.addMissingRecipes(plan, into: target, receipt: "digest")
        try target.saveNewVersion(sampleVersion(number: 3, title: "Edited"))
        XCTAssertEqual(try JournalImporter.undoRecipes(plan, in: target, receipt: "digest"), 1)
        XCTAssertTrue(try target.versions(of: "recipe-2").isEmpty)
        XCTAssertEqual(try target.recipeRestoreReceipt("digest")?.pending, ["recipe-2"])
        try JournalImporter.addMissingRecipes(plan, into: target, receipt: "digest")
        XCTAssertEqual(try target.versions(of: "recipe-2"), other())
        XCTAssertEqual(try target.versions(of: "recipe-1").count, 3)
    }

    func testReimportingTheSameFileChangesNothing() throws {
        let target = try recipeStore()
        let data = try file([versions])
        try restore(data, into: target)
        XCTAssertEqual(try restore(data, into: target).recipes, 0)
        XCTAssertEqual(try target.versions(of: "recipe-1"), versions)
    }

    func testAReceiptRowIsNeverExportedOrRead() throws {
        let target = try recipeStore(versions)
        try target.recordRecipeRestoreReceipt("digest", recipeIDs: [])
        let document = try JournalExporter.makeExport(
            store: try journal(), goals: InMemoryGoalStore(), recipes: target, appVersion: "test",
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(document.recipes.map(\.recipeID), ["recipe-1"])
        XCTAssertTrue(try target.versions(of: "restore-receipt:digest").isEmpty)
        XCTAssertNil(try target.version(recipeID: "restore-receipt:digest", number: 0))
    }

    /// A stop leaves the restore flag naming the file; importing it again finishes the recipes, whether or not the
    /// stopped run had recorded its receipt.
    func testAStopBeforeOrAfterTheReceiptIsFinishedByImportingTheSameFileAgain() throws {
        for recorded in [false, true] {
            let store = try journal()
            let target = try recipeStore()
            let data = try file([versions])
            if recorded { try target.recordRecipeRestoreReceipt(JournalImporter.fileDigest(data), recipeIDs: ["recipe-1"]) }
            try store.markRestoreInProgress(fileDigest: JournalImporter.fileDigest(data))
            // A file with no entries writes nothing to the journal, so the flag alone says a restore is unfinished.
            let summary = try JournalImporter.importExport(data, into: store, favorites: nil, recipes: target)
            XCTAssertEqual(summary.recipes, 1)
            XCTAssertEqual(try target.versions(of: "recipe-1"), versions)
            XCTAssertNil(try target.recipeRestoreReceipt(JournalImporter.fileDigest(data)))
        }
    }

    func testAnUnreadableReceiptFailsClosed() throws {
        let target = try recipeStore()
        let data = try file([versions])
        try target.insertRawRowForTesting(
            recipeID: "restore-receipt:" + JournalImporter.fileDigest(data), number: 0, title: "",
            payloadJSON: "not json", createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertThrowsError(try restore(data, into: target))
        XCTAssertTrue(try target.versions(of: "recipe-1").isEmpty)
    }

    func testAFailedSavedMealsWriteRollsTheRecipesBack() throws {
        let target = try recipeStore()
        let meal = JournalSavedMeal(
            id: "meal-1", name: "Lunch", meal: nil,
            items: [FavoriteTemplate(
                id: "item-1", displayName: "Tea", category: "other",
                components: [FavoriteComponent(componentID: "tea", name: "Tea", amountText: "200", unitSymbol: "mL")])])
        let data = try JournalExporter.encode(
            JournalExport(
                exportedAt: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "test", intakes: [],
                tombstones: [], favorites: [], savedMeals: [try JournalExportSavedMeal(savedMeal: meal)], goals: [],
                recipes: [JournalExportRecipe(versions: versions)]))
        XCTAssertThrowsError(
            try JournalImporter.importExport(
                data, into: try journal(), favorites: nil, savedMeals: RefusingSavedMeals(), recipes: target)
        ) { XCTAssertEqual($0 as? JournalImportError, .rolledBack) }
        XCTAssertTrue(try target.versions(of: "recipe-1").isEmpty)
        XCTAssertNil(try target.recipeRestoreReceipt(JournalImporter.fileDigest(data)))
    }

    func testRecipeElementsCountAgainstTheImportLimit() throws {
        let data = try file([versions])
        XCTAssertThrowsError(
            try JournalImporter.importExport(
                data, into: try journal(), favorites: nil, recipes: try recipeStore(),
                limits: JournalImportLimits(maxImportBytes: data.count, maxAggregateElements: 2))
        ) { XCTAssertEqual($0 as? JournalImportError, .tooLarge) }
    }

    func testTheShapeKeysMatchTheSchema() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("contracts/journal-export/v11.schema.json"))
        let schema = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        XCTAssertEqual(Set(try XCTUnwrap(schema["required"] as? [String])), JournalImportV11Keys.root)
        for (name, keys) in [
            ("recipe", JournalImportV11Keys.recipe), ("recipe_version", JournalImportV11Keys.version),
            ("recipe_yield", JournalImportV11Keys.yield), ("recipe_ingredient", JournalImportV11Keys.ingredient),
            ("recipe_nutrient", JournalImportV11Keys.nutrient),
        ] {
            let definition = try XCTUnwrap(definitions[name] as? [String: Any])
            XCTAssertEqual(Set(try XCTUnwrap(definition["required"] as? [String])), keys, name)
        }
    }
}

/// A saved meals store whose restore fails and writes nothing.
private final class RefusingSavedMeals: JournalSavedMealsStore, @unchecked Sendable {
    struct Refused: Error {}
    func journalSavedMeals() throws -> [JournalSavedMeal] { [] }
    func restoreJournalSavedMeals(_ meals: [JournalSavedMeal], receipt: String) throws { throw Refused() }
    func hasSavedMealsRestoreReceipt(_ receipt: String) throws -> Bool { false }
    func removeSavedMealsRestoreReceipt(_ receipt: String) throws {}
    func clearRestoredSavedMeals(_ meals: [JournalSavedMeal]) throws {}
}
