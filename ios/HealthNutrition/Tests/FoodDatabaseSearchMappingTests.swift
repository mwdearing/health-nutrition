import Foundation
import NutritionDomain
import NutritionProviders
import NutritionUI
import XCTest

@testable import HealthNutrition

/// Issue #81: a drink from the USDA database is stated per 100 mL, not per 100 g. All values are synthetic.
@MainActor
final class FoodDatabaseSearchMappingTests: XCTestCase {
    private func product(unit: String) throws -> LookedUpProduct {
        let data = Data("""
        {"foods": [{"fdcId": 7, "description": "Synthetic drink", "dataType": "Branded", "servingSize": 240,
          "servingSizeUnit": "\(unit)",
          "foodNutrients": [{"nutrientId": 1008, "nutrientNumber": "208", "value": 45}]}]}
        """.utf8)
        let food = try XCTUnwrap(USDAFoodDataClient.parse(data).first)
        return FoodDatabaseSearch.product(from: food)
    }

    func testADrinkIsPer100MillilitersWithAVolumeServingAndUnchangedValues() throws {
        let product = try product(unit: "ml")
        XCTAssertEqual(product.basis, .per100ml)
        XCTAssertEqual(product.serving?.quantity, 240)
        XCTAssertEqual(product.serving?.unit, .mL)
        XCTAssertEqual(product.nutrients["energy"], .known(45, .kcal))
    }

    func testASolidStaysPer100Grams() throws {
        let product = try product(unit: "g")
        XCTAssertEqual(product.basis, .per100g)
        XCTAssertEqual(product.serving?.unit, .g)
    }
}
