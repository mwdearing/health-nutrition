import Foundation
import NutritionDomain
import XCTest
@testable import NutritionJournal

/// Issue #746: the shape a recipe takes in the export. All values are synthetic.
final class JournalExportRecipeTests: XCTestCase {
    func testEveryVersionSurvivesEncodingAndReadingBack() throws {
        let versions = [sampleVersion(), sampleVersion(number: 2, title: "Oat bake, richer")]
        let data = try JSONEncoder().encode(JournalExportRecipe(versions: versions.reversed()))
        let read = try JSONDecoder().decode(JournalExportRecipe.self, from: data)
        XCTAssertEqual(try read.recipeVersions(), versions)
    }

    func testATotalYieldKeepsItsUnit() throws {
        let version = sampleVersion(yield: .total(Quantity(value: dec("0.1"), unit: .kg)))
        XCTAssertEqual(try JournalExportRecipe(versions: [version]).recipeVersions(), [version])
    }

    func testABrokenVersionIsRefused() throws {
        var recipe = JournalExportRecipe(versions: [sampleVersion()])
        recipe.versions[0].yield.amount = "not a number"
        XCTAssertThrowsError(try recipe.recipeVersions())
        recipe = JournalExportRecipe(versions: [sampleVersion()])
        recipe.versions[0].title = " "
        XCTAssertThrowsError(try recipe.recipeVersions())
    }
}
