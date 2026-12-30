import Foundation
import NutritionDomain
import NutritionProviders
import NutritionUI
import XCTest

@testable import HealthNutrition

/// Issue #81: a drink from the USDA database is stated per 100 mL, not per 100 g. All values are synthetic.
@MainActor
final class FoodDatabaseSearchMappingTests: XCTestCase {
    private struct FixedTransport: OpenFoodFactsTransport {
        let body: Data

        func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (body, response)
        }
    }

    private func product(unit: String) async throws -> LookedUpProduct {
        let data = Data("""
        {"foods": [{"fdcId": 7, "description": "Synthetic drink", "dataType": "Branded", "servingSize": 240,
          "servingSizeUnit": "\(unit)",
          "foodNutrients": [{"nutrientId": 1008, "nutrientNumber": "208", "value": 45}]}]}
        """.utf8)
        let client = USDAFoodDataClient(apiKey: "synthetic-key", transport: FixedTransport(body: data))
        guard case .results(let foods) = await client.search(query: "synthetic") else {
            XCTFail("the synthetic reply was not read")
            throw CancellationError()
        }
        return USDAProductNameSearch.product(from: try XCTUnwrap(foods.first))
    }

    func testADrinkIsPer100MillilitersWithAVolumeServingAndUnchangedValues() async throws {
        let product = try await product(unit: "ml")
        XCTAssertEqual(product.basis, .per100ml)
        XCTAssertEqual(product.serving?.quantity, 240)
        XCTAssertEqual(product.serving?.unit, .mL)
        XCTAssertEqual(product.nutrients["energyKcal"], .known(45, .kcal))
    }

    func testASolidStaysPer100Grams() async throws {
        let product = try await product(unit: "g")
        XCTAssertEqual(product.basis, .per100g)
        XCTAssertEqual(product.serving?.unit, .g)
    }
}
